// KMEP — a from-scratch YouTube extraction library for Dart.
// Copyright (C) 2026 dipodev20
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;

import 'client_configs.dart';
import '../models/kmep_models.dart';

/// Тонкая обёртка вокруг одного InnerTube-клиента: собирает тело запроса,
/// шлёт его, отдаёт распарсенный JSON. Ничего не знает про Orchestrator —
/// он выше по стеку и решает, к кому идти и в каком порядке.
class InnerTubeClient {
  final InnerTubeClientConfig config;
  final http.Client _http;
  final Duration timeout;

  InnerTubeClient(this.config,
      {http.Client? httpClient, this.timeout = const Duration(seconds: 8)})
      : _http = httpClient ?? http.Client();

  Future<Map<String, dynamic>> fetchPlayer(
    String videoId, {
    String? poToken,
    int? signatureTimestamp,
    String? visitorData,
    String hl = 'en',
    String gl = 'US',
  }) async {
    final body = {
      'context': config.buildContext(visitorData: visitorData, hl: hl, gl: gl),
      'videoId': videoId,
      'contentCheckOk': true,
      'racyCheckOk': true,
      // WEB и другие browser-клиенты без STS отдают UNPLAYABLE.
      if (signatureTimestamp != null)
        'playbackContext': {
          'contentPlaybackContext': {'signatureTimestamp': signatureTimestamp},
        },
      if (poToken != null) 'serviceIntegrityDimensions': {'poToken': poToken},
    };
    return _post(
      config.playerEndpoint(),
      body,
      'player',
      visitorData: visitorData,
    );
  }

  Future<Map<String, dynamic>> fetchNext(String videoId,
      {String? continuation, String hl = 'en', String gl = 'US'}) async {
    final body = {
      'context': config.buildContext(hl: hl, gl: gl),
      if (continuation != null)
        'continuation': continuation
      else
        'videoId': videoId,
    };
    return _post(config.nextEndpoint(), body, 'next');
  }

  Future<Map<String, dynamic>> fetchBrowse(String browseId,
      {String? params,
      String? continuation,
      String hl = 'en',
      String gl = 'US'}) async {
    final body = {
      'context': config.buildContext(hl: hl, gl: gl),
      if (continuation != null)
        'continuation': continuation
      else
        'browseId': browseId,
      if (params != null) 'params': params,
    };
    return _post(config.browseEndpoint(), body, 'browse');
  }

  /// One `live_chat/get_live_chat` request. [continuation] comes from
  /// `/next` (`liveChatRenderer`) or a previous chat response.
  Future<Map<String, dynamic>> fetchLiveChat(String continuation,
      {String hl = 'en', String gl = 'US'}) async {
    final body = {
      'context': config.buildContext(hl: hl, gl: gl),
      'continuation': continuation,
    };
    return _post(config.liveChatEndpoint(), body, 'live_chat');
  }

  /// Свайп-лента Shorts: seed по [videoId] или [continuation] с прошлой
  /// страницы. Ответ содержит entries с reelWatchEndpoint и continuation.
  Future<Map<String, dynamic>> fetchReelWatchSequence({
    String? videoId,
    String? continuation,
    String hl = 'en',
    String gl = 'US',
  }) async {
    final body = {
      'context': config.buildContext(hl: hl, gl: gl),
      if (continuation != null)
        'continuation': continuation
      else
        'videoId': videoId,
    };
    return _post(config.reelWatchSequenceEndpoint(), body, 'reel_watch_sequence');
  }

  /// [params] — InnerTube-фильтры поиска в protobuf-base64 (например
  /// 'EgIQCQ==' = только шортсы, как чип «Shorts» в поиске YouTube).
  Future<Map<String, dynamic>> fetchSearch(String query,
      {String? continuation,
      String? params,
      String hl = 'en',
      String gl = 'US'}) async {
    final body = {
      'context': config.buildContext(hl: hl, gl: gl),
      if (continuation != null)
        'continuation': continuation
      else ...{
        'query': query,
        if (params != null) 'params': params,
      },
    };
    return _post(config.searchEndpoint(), body, 'search');
  }

  /// Fetches a plain page (e.g. the live_chat popout HTML that carries the
  /// "Live chat" / unfiltered continuation token).
  Future<String> fetchText(Uri uri) async {
    try {
      final resp = await _http.get(
        uri,
        headers: {'User-Agent': config.userAgent},
      ).timeout(timeout);
      if (resp.statusCode == 429) {
        throw KMEPException(
            KMEPErrorCode.rateLimited, 'YouTube rate-limited GET (HTTP 429)',
            clientId: config.id);
      }
      if (resp.statusCode == 403) {
        throw KMEPException(KMEPErrorCode.http403, 'HTTP 403 on GET',
            clientId: config.id);
      }
      if (resp.statusCode != 200) {
        throw KMEPException(
          KMEPErrorCode.networkError,
          'HTTP ${resp.statusCode} on GET',
          clientId: config.id,
        );
      }
      return resp.body;
    } on KMEPException {
      rethrow;
    } on TimeoutException catch (e) {
      throw KMEPException(KMEPErrorCode.timeout, 'Request timed out on GET',
          clientId: config.id, cause: e);
    } catch (e) {
      throw KMEPException(KMEPErrorCode.networkError, 'GET failed: $e',
          clientId: config.id, cause: e);
    }
  }

  Future<Map<String, dynamic>> _post(
    Uri uri,
    Map<String, dynamic> body,
    String op, {
    String? visitorData,
  }) async {
    try {
      final resp = await _http
          .post(
            uri,
            headers: config.buildHeaders(visitorData: visitorData),
            body: jsonEncode(body),
          )
          .timeout(timeout);

      if (resp.statusCode == 429) {
        throw KMEPException(
            KMEPErrorCode.rateLimited,
            'YouTube rate-limited $op (HTTP 429)',
            clientId: config.id);
      }
      if (resp.statusCode == 403) {
        throw KMEPException(KMEPErrorCode.http403, 'HTTP 403 on $op',
            clientId: config.id);
      }
      if (resp.statusCode != 200) {
        throw KMEPException(
          KMEPErrorCode.networkError,
          'HTTP ${resp.statusCode} on $op',
          clientId: config.id,
        );
      }
      return jsonDecode(resp.body) as Map<String, dynamic>;
    } on KMEPException {
      rethrow;
    } on TimeoutException catch (e) {
      throw KMEPException(KMEPErrorCode.timeout, 'Request timed out on $op',
          clientId: config.id, cause: e);
    } on FormatException catch (e) {
      throw KMEPException(
          KMEPErrorCode.parseError, 'Invalid JSON on $op: ${e.message}',
          clientId: config.id, cause: e);
    } catch (e) {
      if (e is TimeoutException) {
        throw KMEPException(KMEPErrorCode.timeout, 'Request timed out on $op',
            clientId: config.id, cause: e);
      }
      throw KMEPException(KMEPErrorCode.networkError, 'Request failed: $e',
          clientId: config.id, cause: e);
    }
  }

  void close() => _http.close();
}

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

import 'dart:convert';
import 'dart:io';

import '../parsers/player_parser.dart';
import 'avatar_url.dart';

/// Метаданные watch-страницы, нужные для cipher-резолва и сессионных
/// полей: signatureTimestamp (STS) для browser-клиентов, URL player.js
/// для StreamResolver, visitorData (ytcfg VISITOR_DATA) для клиентов,
/// которым она требуется (TV; та же строка потом привязывает PO token).
class WatchPageMeta {
  final int? signatureTimestamp;
  final String? playerJsUrl;
  final String? visitorData;

  /// Нормализованный URL аватарки владельца видео из ytInitialData.
  final String? channelAvatar;

  /// `microformat.playerMicroformatRenderer.isShortsEligible` из
  /// ytInitialPlayerResponse. null = неизвестно (нет данных: bot-check,
  /// отсутствует microformat), а не false.
  final bool? isShortsEligible;

  /// `microformat.playerMicroformatRenderer.isFamilySafe`; false —
  /// возрастное/взрослое ограничение, такие Shorts пропускаются.
  final bool? isFamilySafe;

  /// Возрастное ограничение по playabilityStatus или isFamilySafe=false.
  final bool isAgeRestricted;

  const WatchPageMeta(
      {this.signatureTimestamp,
      this.playerJsUrl,
      this.visitorData,
      this.channelAvatar,
      this.isShortsEligible,
      this.isFamilySafe,
      this.isAgeRestricted = false});
}

/// Абстракция над получением WatchPageMeta — оркестратор зависит только
/// от неё, чтобы оставаться тестируемым без сети.
abstract class WatchPageMetaProvider {
  Future<WatchPageMeta?> fetch(String videoId);
}

/// Parses Shorts-related flags from `ytInitialPlayerResponse` embedded in
/// a watch page HTML. Pure function, exposed for tests/reuse.
WatchPageMeta parseWatchPageMetadata(String html) {
  final json = _extractAssignedJson(html, 'ytInitialPlayerResponse');
  if (json == null) return const WatchPageMeta();
  try {
    final decoded = jsonDecode(json);
    if (decoded is! Map) return const WatchPageMeta();
    final mf = (decoded['microformat'] as Map?)?['playerMicroformatRenderer'];
    bool? shorts;
    bool? familySafe;
    if (mf is Map) {
      if (mf['isShortsEligible'] is bool) {
        shorts = mf['isShortsEligible'] as bool;
      }
      if (mf['isFamilySafe'] is bool) {
        familySafe = mf['isFamilySafe'] as bool;
      }
    }
    final ageRestricted =
        PlayerParser.isAgeRestrictedResponse(decoded.cast<String, dynamic>()) ||
            familySafe == false;
    return WatchPageMeta(
      isShortsEligible: shorts,
      isFamilySafe: familySafe,
      isAgeRestricted: ageRestricted,
    );
  } catch (_) {
    return const WatchPageMeta();
  }
}

String? _extractAssignedJson(String html, String variableName) {
  final marker = RegExp('(?:var\\s+|window\\[\\")${RegExp.escape(variableName)}'
      '(?:\\"\\]\\s*=|\\s*=)\\s*');
  final match = marker.firstMatch(html);
  if (match == null) return null;
  var i = match.end;
  while (i < html.length &&
      (html[i] == ' ' ||
          html[i] == '\n' ||
          html[i] == '\r' ||
          html[i] == '\t')) {
    i++;
  }
  if (i >= html.length || html[i] != '{') return null;
  final start = i;
  var depth = 0;
  var inString = false;
  var escaped = false;
  for (; i < html.length; i++) {
    final ch = html[i];
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (ch == '\\') {
        escaped = true;
      } else if (ch == '"') {
        inString = false;
      }
      continue;
    }
    if (ch == '"') {
      inString = true;
    } else if (ch == '{') {
      depth++;
    } else if (ch == '}') {
      depth--;
      if (depth == 0) return html.substring(start, i + 1);
    }
  }
  return null;
}

/// Реальная реализация через GET watch-страницы.
///
/// Регэкспы те же, что в tool/e2e_live_test.dart — держим синхронно.
/// Любая ошибка сети/парса -> null (оркестратор продолжит без meta,
/// cipher-форматы в этом случае не резолвятся и клиент считается неудачей).
class HttpWatchPageMetaProvider implements WatchPageMetaProvider {
  final String watchUrlTemplate;
  final Duration timeout;

  HttpWatchPageMetaProvider({
    this.watchUrlTemplate = 'https://www.youtube.com/watch?v=%s&hl=en&gl=US',
    this.timeout = const Duration(seconds: 8),
  });

  @override
  Future<WatchPageMeta?> fetch(String videoId) async {
    try {
      final client = HttpClient();
      try {
        final req = await client
            .getUrl(Uri.parse(watchUrlTemplate.replaceAll('%s', videoId)))
            .timeout(timeout);
        req.headers.set('User-Agent',
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36');
        final resp = await req.close().timeout(timeout);
        final html = await resp.transform(utf8.decoder).join().timeout(timeout);

        final stsStr = RegExp(r'"STS":(\d+)').firstMatch(html)?.group(1);
        String? jsUrl;
        final m = RegExp(r'"jsUrl":"([^"]+base\.js)"').firstMatch(html) ??
            RegExp(r'src="(/s/player/[^"]+base\.js)"').firstMatch(html);
        if (m != null) {
          final p = m.group(1)!.replaceAll(r'\/', '/');
          jsUrl = p.startsWith('http') ? p : 'https://www.youtube.com$p';
        }
        // ytcfg VISITOR_DATA — JSON-строка с экранированием, раскодируем.
        String? visitorData;
        final vdRaw = RegExp(r'"VISITOR_DATA":"((?:[^"\\]|\\.)*)"')
            .firstMatch(html)
            ?.group(1);
        if (vdRaw != null) {
          try {
            visitorData = jsonDecode('"$vdRaw"') as String;
          } catch (_) {}
        }
        final avatar = channelAvatarFromWatchHtml(html);
        final parsed = parseWatchPageMetadata(html);
        return WatchPageMeta(
          signatureTimestamp: stsStr == null ? null : int.parse(stsStr),
          playerJsUrl: jsUrl,
          visitorData: visitorData,
          channelAvatar: avatar.isEmpty ? null : avatar,
          isShortsEligible: parsed.isShortsEligible,
          isFamilySafe: parsed.isFamilySafe,
          isAgeRestricted: parsed.isAgeRestricted,
        );
      } finally {
        client.close();
      }
    } catch (_) {
      return null;
    }
  }
}

/// Caches watch-page metadata per video for [ttl] (default 10 minutes).
/// [ExtractionOrchestrator] already caches within a single video fetch,
/// but PO token providers commonly need the same metadata again (e.g.
/// for `visitorData` binding) — wrap your real provider in this so the
/// watch page is only fetched once per video across both call sites.
class CachedWatchPageMetaProvider implements WatchPageMetaProvider {
  final WatchPageMetaProvider _inner;
  final Duration ttl;
  final _cache = <String, _CachedMeta>{};

  CachedWatchPageMetaProvider(this._inner,
      {this.ttl = const Duration(minutes: 10)});

  @override
  Future<WatchPageMeta?> fetch(String videoId) async {
    final cached = _cache[videoId];
    if (cached != null && !cached.isExpired) return cached.value;
    final meta = await _inner.fetch(videoId);
    _cache[videoId] = _CachedMeta(meta, DateTime.now().add(ttl));
    return meta;
  }

  /// Drops all cached entries (e.g. on a "hard refresh" action).
  void clear() => _cache.clear();

  /// Drops just one video's metadata (used to rotate visitorData after
  /// bot-check/403).
  void invalidate(String videoId) => _cache.remove(videoId);
}

class _CachedMeta {
  final WatchPageMeta? value;
  final DateTime expiresAt;
  _CachedMeta(this.value, this.expiresAt);
  bool get isExpired => DateTime.now().isAfter(expiresAt);
}

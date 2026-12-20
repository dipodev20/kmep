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

import 'package:http/http.dart' as http;

import '../clients/client_configs.dart';
import '../clients/innertube_client.dart';
import '../models/kmep_models.dart';
import '../parsers/player_parser.dart';
import '../resolvers/stream_resolver.dart';
import 'avatar_url.dart';
import 'cache_manager.dart';
import 'po_token.dart';
import 'remote_config.dart';
import 'watch_page_meta.dart';

typedef BackendFallback = Future<VideoInfo> Function(String videoId);

/// Фабрика http-клиента для InnerTube-запросов (инъекция для тестов).
typedef InnerTubeHttpClientFactory = http.Client Function();

/// Центральный диспетчер (EO из спецификации): обходит клиентов по
/// приоритету из RemoteConfig, на каждом шаге пытается получить streams,
/// и только если ВСЕ клиенты пусты/недоступны — падает в backend.
///
/// Cipher-резолв: если клиент отдал форматы с signatureCipher, оркестратор
/// лениво (один раз на видео) достаёт метаданные watch-страницы — STS для
/// browser-клиентов (needsSignatureTimestamp) и player.js URL для
/// StreamResolver — и прогоняет форматы через резолвер. Провайдер может
/// вернуть null (сеть/парс) — тогда клиент с cipher-форматами считается
/// неудачей и идём к следующему по приоритету.
class ExtractionOrchestrator {
  final RemoteConfig config;
  final CacheManager cache;
  final StreamResolver streamResolver;
  final WatchPageMetaProvider? watchPageMetaProvider;
  final PoTokenProvider? poTokenProvider;
  final BackendFallback? backendFallback;
  final InnerTubeHttpClientFactory? httpClientFactory;
  final Map<String, InnerTubeClient> _clients = {};
  final Map<String, WatchPageMeta?> _metaCache = {};
  final Map<String, String?> _poTokenCache = {};

  /// Сколько раз все клиенты исчерпаны и понадобился бы backend-фолбэк.
  /// Backend остаётся в коде, но не деплоится: по этому счётчику владелец
  /// видит реальную потребность в хостинге (логировать/отдавать метрикой).
  int wouldUseBackendCount = 0;

  /// Последние причины срабатывания would-use-backend (кольцо на 20 записей).
  final List<String> wouldUseBackendReasons = [];

  ExtractionOrchestrator({
    required this.config,
    required this.cache,
    required this.streamResolver,
    this.watchPageMetaProvider,
    this.poTokenProvider,
    this.backendFallback,
    this.httpClientFactory,
  });

  InnerTubeClient _clientFor(String id) => _clients.putIfAbsent(
      id,
      () => InnerTubeClient(
          ClientRegistry.resolved(id, overrides: config.clientOverrides),
          httpClient: httpClientFactory?.call()));

  Future<WatchPageMeta?> _watchMeta(String videoId) async {
    if (_metaCache.containsKey(videoId)) return _metaCache[videoId];
    final provider = watchPageMetaProvider;
    WatchPageMeta? meta;
    if (provider != null) {
      try {
        meta = await provider.fetch(videoId);
      } catch (_) {
        // Провайдер не обязан быть надёжным: нет meta -> STS/player.js нет,
        // соответствующие клиенты отработают как неудачные.
        meta = null;
      }
    }
    _metaCache[videoId] = meta;
    return meta;
  }

  /// Токен запрашивается один раз на видео. Провайдер сам решает, для каких
  /// видео имеет смысл выдавать токен; может кинуть — трактуем как null.
  Future<String?> _poToken(String videoId) async {
    if (_poTokenCache.containsKey(videoId)) return _poTokenCache[videoId];
    String? token;
    final provider = poTokenProvider;
    if (provider != null) {
      try {
        token = await provider.tokenFor(videoId);
      } catch (_) {
        token = null;
      }
    }
    _poTokenCache[videoId] = token;
    return token;
  }

  /// hl/gl — язык и регион контента (пробрасываются во все InnerTube-тела).
  Future<VideoInfo> fetchVideo(
    String videoId, {
    String hl = 'en',
    String gl = 'US',
  }) async {
    final cached = await cache.getVideo(videoId);
    if (cached != null) return cached;

    VideoInfo? best;
    final errors = <String, KMEPException>{};

    for (final clientId in config.clientPriority) {
      if (config.emergencyMode) break;

      for (var attempt = 0; attempt <= config.maxRetriesPerClient; attempt++) {
        try {
          final clientConfig = ClientRegistry.resolved(clientId,
              overrides: config.clientOverrides);
          final client = _clientFor(clientId);

          // PO token: нужен requiresPoToken-клиентам (IOS/WEB на части IP).
          final poToken =
              clientConfig.requiresPoToken ? await _poToken(videoId) : null;

          // Watch-мета теперь для ВСЕХ клиентов: visitorData уходит в
          // запрос (X-Goog-Visitor-Id + context.client.visitorData) —
          // паритет с yt-dlp. Без него GVS-токен, забинденный на visitor,
          // не совпадает с анонимным контекстом запроса, и player/CDN
          // отвечает бот-чеком/403. Кэш провайдера делает fetch
          // одноразовым на видео.
          final meta = await _watchMeta(videoId);
          final sts = clientConfig.needsSignatureTimestamp
              ? meta?.signatureTimestamp
              : null;
          final visitorData = meta?.visitorData;
          final raw = await client.fetchPlayer(
            videoId,
            poToken: poToken,
            signatureTimestamp: sts,
            visitorData: visitorData,
            hl: hl,
            gl: gl,
          );
          var video = PlayerParser.parse(raw, fallbackVideoId: videoId);

          final rawFormats = PlayerParser.rawFormats(raw);
          // Резолв нужен в двух случаях:
          //   1) cipher-формат (signatureCipher) — дешифровка + n;
          //   2) ПРЯМОЙ url с параметром n — WEB+POT отдаёт именно такие
          //      (itag18 с сырым n): без трансформации CDN отвечает 403.
          //      Это дало 74% отказов в метриках 2026-08-22, пока условие
          //      покрывало только cipher.
          final needsCipherResolve = rawFormats.any((f) {
            final url = f['url'] as String?;
            if (url == null) {
              return f['signatureCipher'] != null || f['cipher'] != null;
            }
            return Uri.parse(url).queryParameters.containsKey('n');
          });

          if (needsCipherResolve && !video.isLive) {
            final playerJsUrl = meta?.playerJsUrl;
            if (playerJsUrl == null) {
              // Нельзя отдавать плееру сырые URL с n/signatureCipher:
              // CDN ответит 403/ExoPlayer Source error. Честно роняем
              // клиента, чтобы сработал следующий по приоритету.
              throw KMEPException(
                KMEPErrorCode.partial,
                '$clientId: stream URLs need player.js resolution, '
                'but watch meta/player.js is unavailable',
                clientId: clientId,
              );
            }
            final resolvedStreams = await streamResolver.resolve(rawFormats,
                playerJsUrl: playerJsUrl);
            video = _withStreams(
                video,
                _applyPoToken(_sanitizeStreams(resolvedStreams), poToken));
          } else if (!video.isLive) {
            video = _withStreams(
                video,
                _applyPoToken(_sanitizeStreams(video.streams), poToken));
          } else {
            video = _withStreams(video, _sanitizeStreams(video.streams));
          }

          final avatar = normalizeHttpUrl(meta?.channelAvatar);
          if (avatar.isNotEmpty &&
              (video.channelAvatar == null || video.channelAvatar!.isEmpty)) {
            video = _withChannelAvatar(video, avatar);
          }

          final hasPlayable = video.streams.isNotEmpty ||
              (video.hlsManifestUrl != null &&
                  _isPlayableUrl(video.hlsManifestUrl!));
          if (!hasPlayable) {
            throw KMEPException(
                KMEPErrorCode.partial, 'No valid streams from $clientId',
                clientId: clientId);
          }

          if (best == null || _isBetter(video, best)) best = video;
          if (_meetsTarget(best)) {
            await cache.putVideo(videoId, best);
            return best;
          }
          break;
        } on KMEPException catch (e) {
          errors[clientId] = e;
          if (e.code == KMEPErrorCode.rateLimited) {
            await Future.delayed(Duration(milliseconds: 300 * (attempt + 1)));
            continue;
          }
          break;
        }
      }
    }

    if (best != null) {
      await cache.putVideo(videoId, best);
      return best;
    }

    // Backend не деплоится (решение владельца), но факт потребности
    // фиксируем — это данные для решения о хостинге в будущем.
    wouldUseBackendCount++;
    wouldUseBackendReasons.add(
        '$videoId: ${errors.entries.map((e) => '${e.key}=${e.value.code.name}').join(', ')}');
    if (wouldUseBackendReasons.length > 20) wouldUseBackendReasons.removeAt(0);

    if (config.enableEmbeddedYtdlp && backendFallback != null) {
      try {
        final video = await backendFallback!(videoId);
        await cache.putVideo(videoId, video);
        return video;
      } catch (e) {
        throw KMEPException(KMEPErrorCode.unavailable,
            'All clients and backend failed: $errors / $e');
      }
    }

    throw KMEPException(
        KMEPErrorCode.unavailable, 'All extraction methods exhausted: $errors');
  }

  /// Отбрасывает пустые/относительные/не-HTTP(S) ссылки: такие потоки
  /// ExoPlayer не сможет открыть (Source error).
  List<KMEPStream> _sanitizeStreams(List<KMEPStream> streams) =>
      streams.where((s) => _isPlayableUrl(s.url)).toList();

  bool _isPlayableUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }

  /// Добавляет pot= к googlevideo-URL, если токен есть. Для не-gv хостов
  /// (HLS-плейлисты и пр.) токен не предназначен — не трогаем. Повторно
  /// не дублируем параметр, если он уже пришёл от клиента.
  List<KMEPStream> _applyPoToken(
      List<KMEPStream> streams, String? poToken) {
    if (poToken == null || poToken.isEmpty) return streams;
    return [
      for (final s in streams)
        _isGooglevideo(s.url) && !_hasQueryParam(s.url, 'pot')
            ? KMEPStream(
                url: '${s.url}${s.url.contains('?') ? '&' : '?'}pot=$poToken',
                quality: s.quality,
                codec: s.codec,
                type: s.type,
                itag: s.itag,
                width: s.width,
                height: s.height,
                bitrate: s.bitrate,
                mimeType: s.mimeType,
                isLive: s.isLive,
              )
            : s
    ];
  }

  bool _isGooglevideo(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    return host == 'googlevideo.com' || host.endsWith('.googlevideo.com');
  }

  bool _hasQueryParam(String url, String name) {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    return uri.queryParameters.containsKey(name);
  }

  bool _meetsTarget(VideoInfo v) {
    if (v.isLive) return v.hlsManifestUrl != null;
    final maxHeight =
        v.streams.map((s) => s.height ?? 0).fold(0, (a, b) => a > b ? a : b);
    return maxHeight >= config.targetMinHeight;
  }

  bool _isBetter(VideoInfo a, VideoInfo b) {
    int maxH(VideoInfo v) =>
        v.streams.map((s) => s.height ?? 0).fold(0, (x, y) => x > y ? x : y);
    return maxH(a) > maxH(b);
  }

  VideoInfo _withStreams(VideoInfo v, List<KMEPStream> streams) => VideoInfo(
        videoId: v.videoId,
        title: v.title,
        description: v.description,
        durationSeconds: v.durationSeconds,
        viewCount: v.viewCount,
        publishDate: v.publishDate,
        channelId: v.channelId,
        channelName: v.channelName,
        channelAvatar: v.channelAvatar,
        thumbnails: v.thumbnails,
        tags: v.tags,
        category: v.category,
        likes: v.likes,
        isLive: v.isLive,
        streams: streams,
        hlsManifestUrl: v.hlsManifestUrl,
      );

  VideoInfo _withChannelAvatar(VideoInfo v, String avatar) => VideoInfo(
        videoId: v.videoId,
        title: v.title,
        description: v.description,
        durationSeconds: v.durationSeconds,
        viewCount: v.viewCount,
        publishDate: v.publishDate,
        channelId: v.channelId,
        channelName: v.channelName,
        channelAvatar: avatar,
        thumbnails: v.thumbnails,
        tags: v.tags,
        category: v.category,
        likes: v.likes,
        isLive: v.isLive,
        streams: v.streams,
        hlsManifestUrl: v.hlsManifestUrl,
      );

  void dispose() {
    for (final c in _clients.values) {
      c.close();
    }
  }
}

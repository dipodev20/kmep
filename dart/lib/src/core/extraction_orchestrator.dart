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
import 'botguard_pot_provider.dart';
import 'cache_manager.dart';
import 'cache_store.dart';
import 'client_health.dart';
import 'po_token.dart';
import 'remote_config.dart';
import 'stream_bundle_extractor.dart';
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
  final ClientHealthTracker clientHealth;
  final ExtractionCache resultCache;
  final Map<String, InnerTubeClient> _clients = {};
  final Map<String, WatchPageMeta?> _metaCache = {};
  final Map<String, String?> _poTokenCache = {};
  final Map<String, Future<WatchPageMeta?>> _metaInFlight = {};
  final Map<String, Future<String?>> _poInFlight = {};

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
    ClientHealthTracker? clientHealth,
    ExtractionCache? resultCache,
  })  : clientHealth = clientHealth ??
            ClientHealthTracker(
              failureThreshold: config.circuitBreakerThreshold,
              cooldown: Duration(milliseconds: config.circuitBreakerCooldownMs),
            ),
        resultCache = resultCache ?? ExtractionCache(config);

  InnerTubeClient _clientFor(String id) => _clients.putIfAbsent(
      id,
      () => InnerTubeClient(
          ClientRegistry.resolved(id, overrides: config.clientOverrides),
          httpClient: httpClientFactory?.call()));

  Future<WatchPageMeta?> _watchMeta(String videoId) {
    if (_metaCache.containsKey(videoId)) {
      return Future.value(_metaCache[videoId]);
    }
    final inFlight = _metaInFlight[videoId];
    if (inFlight != null) return inFlight;
    final future = () async {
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
      _metaInFlight.remove(videoId);
      return meta;
    }();
    _metaInFlight[videoId] = future;
    return future;
  }

  /// Токен запрашивается один раз на видео. Провайдер сам решает, для каких
  /// видео имеет смысл выдавать токен; может кинуть — трактуем как null.
  Future<String?> _poToken(String videoId) {
    if (_poTokenCache.containsKey(videoId)) {
      return Future.value(_poTokenCache[videoId]);
    }
    final inFlight = _poInFlight[videoId];
    if (inFlight != null) return inFlight;
    final future = () async {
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
      _poInFlight.remove(videoId);
      return token;
    }();
    _poInFlight[videoId] = future;
    return future;
  }

  Future<void> _invalidateSession(String videoId) async {
    _metaCache.remove(videoId);
    _metaInFlight.remove(videoId);
    _poTokenCache.remove(videoId);
    _poInFlight.remove(videoId);
    final metaProvider = watchPageMetaProvider;
    if (metaProvider is CachedWatchPageMetaProvider) {
      metaProvider.invalidate(videoId);
    }
    final poProvider = poTokenProvider;
    if (poProvider is BotGuardJsPoTokenProvider) {
      poProvider.clearSession();
    }
  }

  /// Clears result/metadata/session caches; used by hard refresh paths
  /// (e.g. retry after ExoPlayer Source error) so a new visitorData can be
  /// picked up and a fresh stream issuance requested.
  void clearAllCaches() {
    resultCache.clear();
    _metaCache.clear();
    _metaInFlight.clear();
    _poTokenCache.clear();
    _poInFlight.clear();
    final metaProvider = watchPageMetaProvider;
    if (metaProvider is CachedWatchPageMetaProvider) {
      metaProvider.clear();
    }
    final poProvider = poTokenProvider;
    if (poProvider is BotGuardJsPoTokenProvider) {
      poProvider.clearSession();
    }
  }

  Future<WatchPageMeta?> _refreshMeta(String videoId) {
    _metaCache.remove(videoId);
    _metaInFlight.remove(videoId);
    final metaProvider = watchPageMetaProvider;
    if (metaProvider is CachedWatchPageMetaProvider) {
      metaProvider.invalidate(videoId);
    }
    return _watchMeta(videoId);
  }

  /// Background warmup for app start: prefetches watch metadata
  /// (visitorData / player.js URL), bootstraps player.js in the session
  /// resolver cache and pre-mints a PO token when a provider is configured.
  Future<void> warmup({String videoId = 'dQw4w9WgXcQ'}) async {
    try {
      final meta = await _watchMeta(videoId);
      final playerJsUrl = meta?.playerJsUrl;
      if (playerJsUrl != null) {
        try {
          await streamResolver.warmup(playerJsUrl);
        } catch (_) {}
      }
      await _poToken(videoId);
    } catch (_) {}
  }

  /// hl/gl — язык и регион контента (пробрасываются во все InnerTube-тела).
  Future<VideoInfo> fetchVideo(
    String videoId, {
    String hl = 'en',
    String gl = 'US',
  }) async {
    final cached = await cache.getVideo(videoId);
    if (cached != null) return cached;

    final negativeKey = 'video_fail:$videoId:$hl:$gl';
    final negative = resultCache.negativeFor(negativeKey);
    if (negative != null) throw negative;

    VideoInfo? best;
    final errors = <String, KMEPException>{};

    final baseOrder = config.clientPriority;
    final ranked = config.featureEnabled('circuit_breaker')
        ? clientHealth.rankClients(baseOrder)
        : baseOrder;
    final fallbackOrder =
        config.fallbackNoPoClients.where((id) => !ranked.contains(id)).toList();
    final clientOrder = [...ranked, ...fallbackOrder];
    var visionosFailed = false;

    for (var ci = 0; ci < clientOrder.length; ci++) {
      final clientId = clientOrder[ci];
      if (config.emergencyMode) break;
      // No-PO fallback clients are only tried after all primary clients
      // failed to produce anything.
      if (ci >= ranked.length && best != null) break;

      for (var attempt = 0; attempt <= config.maxRetriesPerClient; attempt++) {
        final clientStopwatch = Stopwatch()..start();
        try {
          final clientConfig = ClientRegistry.resolved(clientId,
              overrides: config.clientOverrides);
          final client = _clientFor(clientId);

          // PO token: нужен requiresPoToken-клиентам (IOS/WEB на части IP).
          // After VISIONOS returns no streams / bot-check, always enable it
          // for IOS even if a remote override disabled requiresPoToken.
          final needsPoToken = clientConfig.requiresPoToken ||
              (clientId == 'IOS' && visionosFailed);
          final poToken = needsPoToken ? await _poToken(videoId) : null;

          // Watch-мета теперь для ВСЕХ клиентов: visitorData уходит в
          // запрос (X-Goog-Visitor-Id + context.client.visitorData) —
          // паритет с yt-dlp. Без него GVS-токен, забинденный на visitor,
          // не совпадает с анонимным контекстом запроса, и player/CDN
          // отвечает бот-чеком/403. Кэш провайдера делает fetch
          // одноразовым на видео.
          var meta = await _watchMeta(videoId);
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
            List<KMEPStream> resolvedStreams;
            try {
              resolvedStreams = await streamResolver.resolve(rawFormats,
                  playerJsUrl: playerJsUrl);
            } on KMEPException catch (e) {
              if (e.code == KMEPErrorCode.nsigFail &&
                  config.featureEnabled('player_js_retry')) {
                streamResolver.invalidateSessionCache();
                meta = await _refreshMeta(videoId) ?? meta;
                resolvedStreams = await streamResolver.resolve(rawFormats,
                    playerJsUrl: meta?.playerJsUrl ?? playerJsUrl);
              } else {
                rethrow;
              }
            }
            video = _withStreams(video,
                _applyPoToken(_sanitizeStreams(resolvedStreams), poToken));
          } else if (!video.isLive) {
            video = _withStreams(
                video, _applyPoToken(_sanitizeStreams(video.streams), poToken));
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

          clientHealth.recordSuccess(clientId, clientStopwatch.elapsed);
          if (best == null || _isBetter(video, best)) best = video;
          if (_meetsTarget(best)) {
            resultCache.removeNegative(negativeKey);
            await cache.putVideo(videoId, best,
                ttl: Duration(minutes: config.metadataCacheTtlMinutes));
            return best;
          }
          break;
        } on KMEPException catch (e) {
          clientHealth.recordFailure(clientId,
              latency: clientStopwatch.elapsed);
          errors[clientId] = e;
          if (clientId == 'VISIONOS' &&
              (e.code == KMEPErrorCode.noStreams ||
                  e.code == KMEPErrorCode.partial ||
                  e.code == KMEPErrorCode.botCheck ||
                  e.code == KMEPErrorCode.http403 ||
                  e.code == KMEPErrorCode.potFail)) {
            visionosFailed = true;
          }
          if (e.code == KMEPErrorCode.botCheck ||
              e.code == KMEPErrorCode.http403 ||
              e.code == KMEPErrorCode.potFail) {
            await _invalidateSession(videoId);
            break;
          }
          if (e.code == KMEPErrorCode.rateLimited) {
            await Future.delayed(Duration(milliseconds: 300 * (attempt + 1)));
            continue;
          }
          break;
        }
      }
    }

    if (best != null) {
      resultCache.removeNegative(negativeKey);
      await cache.putVideo(videoId, best,
          ttl: Duration(minutes: config.metadataCacheTtlMinutes));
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
        resultCache.removeNegative(negativeKey);
        await cache.putVideo(videoId, video,
            ttl: Duration(minutes: config.metadataCacheTtlMinutes));
        return video;
      } catch (e) {
        final failure = KMEPException(KMEPErrorCode.unavailable,
            'All clients and backend failed: $errors / $e');
        resultCache.putNegative(negativeKey, failure);
        throw failure;
      }
    }

    final failure = KMEPException(
        KMEPErrorCode.unavailable, 'All extraction methods exhausted: $errors');
    resultCache.putNegative(negativeKey, failure);
    throw failure;
  }

  /// New parallel stream-bundle extraction. Keeps [fetchVideo] untouched
  /// for backwards compatibility.
  Future<StreamBundle> fetchStreamBundle(
    String videoId, {
    bool validateRange = true,
    String hl = 'en',
    String gl = 'US',
  }) {
    final key = 'bundle:$videoId:$hl:$gl:$validateRange';
    final negativeKey = 'bundle_fail:$videoId:$hl:$gl:$validateRange';

    Future<StreamBundle> attempt() {
      final extractor = StreamBundleExtractor(
        config: config,
        streamResolver: streamResolver,
        clientFor: _clientFor,
        metaFor: _watchMeta,
        poTokenFor: _poToken,
        httpClientFactory: httpClientFactory,
        health: config.featureEnabled('circuit_breaker') ? clientHealth : null,
        invalidateSessionFor: _invalidateSession,
        refreshMetaFor: _refreshMeta,
      );
      return extractor.extract(
        videoId,
        validateRange: validateRange,
        hl: hl,
        gl: gl,
      );
    }

    Future<StreamBundle> run() async {
      try {
        return await attempt();
      } on KMEPException catch (e) {
        if (e.code != KMEPErrorCode.timeout) rethrow;
        // One cold retry on TIMEOUT: drop cached bundle/metadata/session/PO
        // for this video so the second attempt starts without stale state.
        resultCache.remove(key, negativeKey: negativeKey);
        await _invalidateSession(videoId);
        streamResolver.invalidateSessionCache();
        return attempt();
      }
    }

    if (!config.featureEnabled('cache_bundles')) return run();
    return resultCache.memo(
      key,
      run,
      ttl: Duration(minutes: config.bundleCacheTtlMinutes),
      negativeKey: negativeKey,
    );
  }

  Future<StreamBundle> getPlayableStreams(
    String videoId, {
    bool validateRange = true,
    String hl = 'en',
    String gl = 'US',
  }) =>
      fetchStreamBundle(
        videoId,
        validateRange: validateRange,
        hl: hl,
        gl: gl,
      );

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
  List<KMEPStream> _applyPoToken(List<KMEPStream> streams, String? poToken) {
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
                contentLength: s.contentLength,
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

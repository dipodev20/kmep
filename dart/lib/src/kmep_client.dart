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

import 'channel/channel_client.dart';
import 'comments/comment_client.dart';
import 'core/botguard_pot_provider.dart';
import 'core/cache_manager.dart';
import 'core/extraction_orchestrator.dart';
import 'core/po_token.dart';
import 'core/remote_config.dart';
import 'core/watch_page_meta.dart';
import 'models/kmep_models.dart';
import 'resolvers/stream_resolver.dart';
import 'search/search_client.dart';

/// The single entry point for KMEP.
///
/// KMEP needs two things from the host platform that plain Dart can't
/// provide on its own:
///
///  1. A [JsRuntime] — something that can execute YouTube's `player.js`
///     to reverse the `n`/signature transforms on stream URLs. On
///     Flutter, use `WebViewJsRuntime` from the `flutter_integration`
///     package (recommended — QuickJS-based runtimes are known to choke
///     on `player.js`); on a plain Dart/server target, use
///     `NodeProcessJsRuntime` if a `node` binary is available.
///  2. A way to fetch arbitrary URLs as text ([fetchText]) — kept
///     pluggable so you can reuse whatever HTTP client/interceptors
///     your app already has (retry policy, proxy, logging, ...).
///
/// Everything else — client fallback order, caching, PO tokens, search —
/// has sane defaults and can be overridden via the named parameters.
///
/// ```dart
/// final kmep = Kmep(jsRuntime: myRuntime, fetchText: myHttpGetText);
/// final video = await kmep.getVideo('dQw4w9WgXcQ');
/// final results = await kmep.search('lofi hip hop');
/// ```
class Kmep {
  final ExtractionOrchestrator _orchestrator;
  final String hl;
  final String gl;

  /// Diagnostics: the reason the last PO token request failed, if any.
  /// Handy for a debug/settings screen ("last extractor error: ...").
  String? get lastPoTokenError =>
      _poTokenDiagnostics is BotGuardJsPoTokenProvider
          ? (_poTokenDiagnostics as BotGuardJsPoTokenProvider).lastError
          : null;
  final PoTokenProvider? _poTokenDiagnostics;

  factory Kmep({
    required JsRuntime jsRuntime,
    required Future<String> Function(String url) fetchText,
    String hl = 'en',
    String gl = 'US',
    RemoteConfig config = const RemoteConfig(),
    CacheManager? cache,
    PoTokenProvider? poTokenProvider,
    WatchPageMetaProvider? watchPageMetaProvider,
    InnerTubeHttpClientFactory? httpClientFactory,
  }) {
    final metaProvider = CachedWatchPageMetaProvider(
      watchPageMetaProvider ?? HttpWatchPageMetaProvider(),
      ttl: Duration(minutes: config.metadataCacheTtlMinutes),
    );
    final orchestrator = ExtractionOrchestrator(
      config: config,
      cache: cache ?? InMemoryCacheManager(),
      poTokenProvider: poTokenProvider ?? const NoOpPoTokenProvider(),
      streamResolver:
          StreamResolver(jsRuntime: jsRuntime, fetchPlayerJs: fetchText),
      watchPageMetaProvider: metaProvider,
      httpClientFactory: httpClientFactory,
    );
    return Kmep._(orchestrator, poTokenProvider, hl, gl);
  }

  Kmep._(this._orchestrator, this._poTokenDiagnostics, this.hl, this.gl);

  /// Convenience factory that wires up on-device PO token generation
  /// (BotGuard, no external server needed) and shares one cached
  /// watch-page metadata provider between the orchestrator and the
  /// token provider's `visitorData` binding — avoids fetching the same
  /// watch page twice per video.
  ///
  /// [potJsRuntime] should be a *separate* [JsRuntime] instance from
  /// the one passed for stream resolution — running BotGuard and
  /// `player.js` in the same JS globals has caused cross-contamination
  /// in testing.
  factory Kmep.withOnDevicePoToken({
    required JsRuntime jsRuntime,
    required JsRuntime potJsRuntime,
    required Future<String> Function(String url) fetchText,
    String hl = 'en',
    String gl = 'US',
    RemoteConfig config = const RemoteConfig(),
    CacheManager? cache,
    InnerTubeHttpClientFactory? httpClientFactory,
  }) {
    final metaProvider = CachedWatchPageMetaProvider(
      HttpWatchPageMetaProvider(),
      ttl: Duration(minutes: config.metadataCacheTtlMinutes),
    );
    final poTokenProvider = BotGuardJsPoTokenProvider(
      jsRuntime: potJsRuntime,
      fetchText: fetchText,
      bindingFor: (videoId) async =>
          (await metaProvider.fetch(videoId))?.visitorData,
    );
    return Kmep(
      jsRuntime: jsRuntime,
      fetchText: fetchText,
      hl: hl,
      gl: gl,
      config: config,
      cache: cache,
      poTokenProvider: poTokenProvider,
      watchPageMetaProvider: metaProvider,
      httpClientFactory: httpClientFactory,
    );
  }

  /// Resolves a video's metadata and playable stream URLs. Tries
  /// clients in [RemoteConfig.clientPriority] order and falls back
  /// automatically; throws [KMEPException] only if every client fails.
  Future<VideoInfo> getVideo(String videoId) =>
      _orchestrator.fetchVideo(videoId, hl: hl, gl: gl);

  /// Background warmup for app start: prefetches visitorData/watch meta,
  /// bootstraps player.js into the session cache and pre-mints a PO token
  /// when a provider is configured. Never throws.
  Future<void> warmup({String videoId = 'dQw4w9WgXcQ'}) =>
      _orchestrator.warmup(videoId: videoId);

  /// New parallel extraction pipeline: queries top-priority InnerTube
  /// clients concurrently, aggregates muxed/adaptive tracks, and (when
  /// [validateRange] is true) probes each candidate with a short
  /// `Range: bytes=0-1023` request. Dead tracks of a video+audio pair are
  /// replaced from another client without restarting extraction.
  Future<StreamBundle> getPlayableStreams(
    String videoId, {
    bool validateRange = true,
  }) =>
      _orchestrator.fetchStreamBundle(
        videoId,
        validateRange: validateRange,
        hl: hl,
        gl: gl,
      );

  RemoteConfig get _config => _orchestrator.config;

  Future<T> _cached<T>(
    String key,
    Future<T> Function() loader, {
    required Duration ttl,
    required bool enabled,
  }) {
    if (!enabled) return loader();
    return _orchestrator.resultCache.memo(key, loader, ttl: ttl);
  }

  /// Regular YouTube search. Supports pagination with [continuation] and
  /// optional InnerTube [params] filters (e.g. [kLiveSearchParams]).
  Future<SearchResultPage> search(
    String query, {
    String? continuation,
    String? params,
  }) {
    final cfg = _config;
    return _cached(
      'search:$hl:$gl:$params:${continuation ?? ''}:$query',
      () {
        final client = SearchClient(hl: hl, gl: gl);
        return client
            .search(query, continuation: continuation, params: params)
            .whenComplete(client.close);
      },
      ttl: Duration(minutes: cfg.searchCacheTtlMinutes),
      enabled: cfg.featureEnabled('cache_search'),
    );
  }

  /// One page of a Shorts-only feed for [query]. Supports [continuation].
  Future<ShortsFeedPage> shortsFeed(
      {required String query, String? continuation}) {
    final cfg = _config;
    return _cached(
      'shorts:$hl:$gl:$query:${continuation ?? ''}',
      () {
        final client = SearchClient(hl: hl, gl: gl);
        return client
            .shortsFeed(query: query, continuation: continuation)
            .whenComplete(client.close);
      },
      ttl: Duration(minutes: cfg.searchCacheTtlMinutes),
      enabled: cfg.featureEnabled('cache_search'),
    );
  }

  /// One batch of the Shorts swipe sequence. Seed with [videoId], then
  /// pass [continuation]. Pass the same [seenVideoIds] set across calls
  /// to filter duplicates (when provided the batch bypasses the result
  /// cache so the dedupe state stays authoritative).
  ///
  /// Variable YouTube batches (1 or 8–10 items) are smoothed: duplicate-only
  /// pages are skipped automatically, and up to [maxRequests] requests are
  /// made until [minItems] fresh items are collected or continuation ends.
  Future<ShortsSequencePage> shortsSequence({
    String? videoId,
    String? continuation,
    Set<String>? seenVideoIds,
    int minItems = 1,
    int maxRequests = 4,
  }) {
    final cfg = _config;
    Future<ShortsSequencePage> load() {
      final client = SearchClient(hl: hl, gl: gl);
      return client
          .shortsSequence(
            videoId: videoId,
            continuation: continuation,
            seenVideoIds: seenVideoIds,
            minItems: minItems,
            maxRequests: maxRequests,
          )
          .whenComplete(client.close);
    }

    if (seenVideoIds != null) return load();
    return _cached(
      'shorts_seq:$hl:$gl:${videoId ?? ''}:${continuation ?? ''}:$minItems:$maxRequests',
      load,
      ttl: Duration(minutes: cfg.searchCacheTtlMinutes),
      enabled: cfg.featureEnabled('cache_search'),
    );
  }

  /// Full channel metadata (title, handle, avatar, banner, subscriber /
  /// video counts, description, social links, available tabs).
  Future<ChannelInfo> getChannel(String channelId) {
    final cfg = _config;
    return _cached(
      'channel:$hl:$gl:$channelId',
      () {
        final client = ChannelClient(hl: hl, gl: gl);
        return client.getChannel(channelId).whenComplete(client.close);
      },
      ttl: Duration(minutes: cfg.metadataCacheTtlMinutes),
      enabled: cfg.featureEnabled('cache_metadata'),
    );
  }

  /// One page of a channel's Videos tab. Supports [continuation].
  Future<ChannelVideosPage> getChannelVideos(
    String channelId, {
    String? continuation,
    String params = kChannelVideosTabNewest,
  }) {
    final cfg = _config;
    return _cached(
      'channel_videos:$hl:$gl:$channelId:$params:${continuation ?? ''}',
      () {
        final client = ChannelClient(hl: hl, gl: gl);
        return client
            .getChannelVideos(
              channelId,
              continuation: continuation,
              params: params,
            )
            .whenComplete(client.close);
      },
      ttl: Duration(minutes: cfg.metadataCacheTtlMinutes),
      enabled: cfg.featureEnabled('cache_metadata'),
    );
  }

  /// A playlist's metadata plus its first page of videos.
  Future<PlaylistInfo> getPlaylist(String playlistId) {
    final cfg = _config;
    return _cached(
      'playlist:$hl:$gl:$playlistId',
      () {
        final client = ChannelClient(hl: hl, gl: gl);
        return client.getPlaylist(playlistId).whenComplete(client.close);
      },
      ttl: Duration(minutes: cfg.metadataCacheTtlMinutes),
      enabled: cfg.featureEnabled('cache_metadata'),
    );
  }

  /// Next page of a playlist's videos.
  Future<PlaylistVideosPage> getPlaylistVideos(
      String playlistId, String continuation) {
    final cfg = _config;
    return _cached(
      'playlist_videos:$hl:$gl:$playlistId:$continuation',
      () {
        final client = ChannelClient(hl: hl, gl: gl);
        return client
            .getPlaylistVideos(playlistId, continuation)
            .whenComplete(client.close);
      },
      ttl: Duration(minutes: cfg.metadataCacheTtlMinutes),
      enabled: cfg.featureEnabled('cache_metadata'),
    );
  }

  /// Related videos / recommendations for [videoId], with pagination.
  Future<SearchResultPage> getRelatedVideos(
    String videoId, {
    String? continuation,
  }) {
    final cfg = _config;
    return _cached(
      'related:$hl:$gl:$videoId:${continuation ?? ''}',
      () {
        final client = ChannelClient(hl: hl, gl: gl);
        return client
            .getRelatedVideos(videoId, continuation: continuation)
            .whenComplete(client.close);
      },
      ttl: Duration(minutes: cfg.metadataCacheTtlMinutes),
      enabled: cfg.featureEnabled('cache_metadata') &&
          cfg.featureEnabled('related_videos'),
    );
  }

  /// Alias for [getRelatedVideos].
  Future<SearchResultPage> getRecommendations(
    String videoId, {
    String? continuation,
  }) =>
      getRelatedVideos(videoId, continuation: continuation);

  /// Alias for [getRelatedVideos].
  Future<SearchResultPage> getRelated(
    String videoId, {
    String? continuation,
  }) =>
      getRelatedVideos(videoId, continuation: continuation);

  /// First page of comments for a video (top/newest), supports pagination
  /// via [getCommentsByContinuation].
  Future<CommentsPage> getComments(String videoId,
      {CommentSort sort = CommentSort.top}) {
    final cfg = _config;
    return _cached(
      'comments:$hl:$gl:$videoId:${sort.name}',
      () {
        final client = CommentClient(hl: hl, gl: gl);
        return client
            .getComments(videoId, sort: sort)
            .whenComplete(client.close);
      },
      ttl: Duration(minutes: cfg.commentsCacheTtlMinutes),
      enabled: cfg.featureEnabled('cache_comments'),
    );
  }

  /// Next page of comments (continuation from a previous [CommentsPage]).
  Future<CommentsPage> getCommentsByContinuation(String continuation) {
    final cfg = _config;
    return _cached(
      'comments_cont:$hl:$gl:$continuation',
      () {
        final client = CommentClient(hl: hl, gl: gl);
        return client
            .getCommentsByContinuation(continuation)
            .whenComplete(client.close);
      },
      ttl: Duration(minutes: cfg.commentsCacheTtlMinutes),
      enabled: cfg.featureEnabled('cache_comments'),
    );
  }

  /// Replies for one comment thread, with pagination continuation.
  Future<CommentsPage> getCommentReplies(String repliesContinuation) {
    final cfg = _config;
    return _cached(
      'replies:$hl:$gl:$repliesContinuation',
      () {
        final client = CommentClient(hl: hl, gl: gl);
        return client
            .getReplies(repliesContinuation)
            .whenComplete(client.close);
      },
      ttl: Duration(minutes: cfg.commentsCacheTtlMinutes),
      enabled: cfg.featureEnabled('cache_comments'),
    );
  }

  /// Direct playable download URLs for video and audio, derived from the
  /// validated [StreamBundle]. Prefers a muxed URL when available and
  /// exposes the best separate video-only / audio-only tracks too.
  Future<DownloadLinks> getDownloadLinks(
    String videoId, {
    bool validateRange = true,
  }) async {
    final bundle =
        await getPlayableStreams(videoId, validateRange: validateRange);
    StreamTrack? muxed;
    StreamTrack? video;
    StreamTrack? audio;
    for (final c in bundle.candidates) {
      muxed ??= c.muxed;
      final v = c.video;
      if (v != null && _isBetterVideo(v, video)) video = v;
      final a = c.audio;
      if (a != null && _isBetterAudio(a, audio)) audio = a;
    }
    return DownloadLinks(
      videoId: bundle.videoId,
      bundle: bundle,
      muxed: muxed,
      video: video,
      audio: audio,
    );
  }

  /// Alias for [getDownloadLinks].
  Future<DownloadLinks> getDownloadUrls(
    String videoId, {
    bool validateRange = true,
  }) =>
      getDownloadLinks(videoId, validateRange: validateRange);

  /// Flat list of direct download tracks (muxed + best video + best audio).
  Future<List<StreamTrack>> getDownloadStreams(
    String videoId, {
    bool validateRange = true,
  }) async {
    final links = await getDownloadLinks(videoId, validateRange: validateRange);
    return [
      if (links.muxed != null) links.muxed!,
      if (links.video != null) links.video!,
      if (links.audio != null) links.audio!,
    ];
  }

  bool _isBetterVideo(StreamTrack candidate, StreamTrack? current) {
    if (current == null) return true;
    final ch = candidate.height ?? 0;
    final curH = current.height ?? 0;
    if (ch != curH) return ch > curH;
    return (candidate.bitrate ?? 0) > (current.bitrate ?? 0);
  }

  bool _isBetterAudio(StreamTrack candidate, StreamTrack? current) {
    if (current == null) return true;
    int rank(StreamTrack t) {
      const preferred = {
        140: 100,
        251: 98,
        141: 95,
        250: 90,
        249: 85,
        139: 80,
      };
      return preferred[t.itag] ?? 50;
    }

    final r = rank(candidate);
    final cr = rank(current);
    if (r != cr) return r > cr;
    return (candidate.bitrate ?? 0) > (current.bitrate ?? 0);
  }

  /// Clears all in-memory response/bundle/negative/metadata/session caches.
  void clearCache() => _orchestrator.clearAllCaches();
}

/// Convenience alias for consumers referring to the facade as KmepClient.
typedef KmepClient = Kmep;

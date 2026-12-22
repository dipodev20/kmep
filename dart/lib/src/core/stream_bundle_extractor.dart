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

import '../clients/client_configs.dart';
import '../clients/innertube_client.dart';
import '../models/kmep_models.dart';
import '../parsers/player_parser.dart';
import '../resolvers/stream_resolver.dart';
import 'client_health.dart';
import 'remote_config.dart';
import 'watch_page_meta.dart';

/// New stream extraction pipeline: races top-priority InnerTube clients in
/// parallel, aggregates all tracks, builds muxed/adaptive candidates and
/// validates them with a short `Range: bytes=0-1023` probe. If one track of
/// an adaptive pair is dead, it is replaced from another client's pool
/// without restarting extraction.
class StreamBundleExtractor {
  final RemoteConfig config;
  final StreamResolver streamResolver;
  final InnerTubeClient Function(String clientId) clientFor;
  final Future<WatchPageMeta?> Function(String videoId) metaFor;
  final Future<String?> Function(String videoId) poTokenFor;
  final http.Client Function()? httpClientFactory;
  final ClientHealthTracker? health;
  final Future<void> Function(String videoId)? invalidateSessionFor;
  final Future<WatchPageMeta?> Function(String videoId)? refreshMetaFor;

  StreamBundleExtractor({
    required this.config,
    required this.streamResolver,
    required this.clientFor,
    required this.metaFor,
    required this.poTokenFor,
    this.httpClientFactory,
    this.health,
    this.invalidateSessionFor,
    this.refreshMetaFor,
  });

  Future<StreamBundle> extract(
    String videoId, {
    bool validateRange = true,
    String hl = 'en',
    String gl = 'US',
  }) async {
    final baseClientIds = config.clientPriority.isNotEmpty
        ? config.clientPriority
        : const ['VISIONOS', 'ANDROID_VR', 'WEB'];
    final ranked = (config.featureEnabled('circuit_breaker') && health != null)
        ? health!.rankClients(baseClientIds)
        : baseClientIds;
    final fallbackOnly = config.fallbackNoPoClients
        .where((id) => !ranked.contains(id))
        .toList();

    final desiredParallel = config.parallelClientCount.clamp(2, 3).toInt();
    final initialCount =
        desiredParallel > ranked.length ? ranked.length : desiredParallel;
    final initialIds = ranked.take(initialCount).toList();
    // Remaining priority clients first; no-PO fallbacks only after them.
    final restIds = [
      ...ranked.skip(initialCount),
      ...fallbackOnly,
    ];

    WatchPageMeta? meta;
    try {
      meta = await metaFor(videoId);
    } catch (_) {
      meta = null;
    }

    final perClientTimeout = Duration(milliseconds: config.clientTimeoutMs);
    final totalBudget = Duration(milliseconds: config.totalBudgetMs);
    final stopwatch = Stopwatch()..start();
    final errors = <String, String>{};
    final active = <_ClientExtraction>[];
    var sessionInvalidated = false;

    Future<List<_ClientExtraction>> runClients(
      List<String> ids,
      Duration timeout,
    ) async {
      final futures = ids.map((id) async {
        final started = Stopwatch()..start();
        try {
          final result = await _extractClient(
            id,
            videoId,
            meta: meta,
            refreshMetaFor: refreshMetaFor,
            hl: hl,
            gl: gl,
          ).timeout(timeout);
          if (result.tracks.isNotEmpty) {
            health?.recordSuccess(id, started.elapsed);
            return result;
          }
          health?.recordFailure(id, latency: started.elapsed);
          errors[id] = KMEPErrorCode.noStreams.name;
          return null;
        } on TimeoutException {
          health?.recordFailure(id, latency: started.elapsed);
          errors[id] = KMEPErrorCode.timeout.name;
          return null;
        } catch (e) {
          health?.recordFailure(id, latency: started.elapsed);
          errors[id] = e is KMEPException ? e.code.name : e.toString();
          if (e is KMEPException &&
              (e.code == KMEPErrorCode.botCheck ||
                  e.code == KMEPErrorCode.http403)) {
            if (!sessionInvalidated) {
              sessionInvalidated = true;
              try {
                await invalidateSessionFor?.call(videoId);
              } catch (_) {}
            }
          }
          return null;
        }
      }).toList();
      final results = await Future.wait(futures);
      return results.whereType<_ClientExtraction>().toList();
    }

    active.addAll(await runClients(initialIds, perClientTimeout));

    var restFetched = false;
    Future<void> fetchRest() async {
      if (restFetched || restIds.isEmpty) return;
      restFetched = true;
      if (sessionInvalidated) {
        try {
          meta = await refreshMetaFor?.call(videoId) ?? meta;
        } catch (_) {}
        sessionInvalidated = false;
      }
      final remaining = totalBudget - stopwatch.elapsed;
      if (remaining <= Duration.zero) return;
      final timeout =
          remaining < perClientTimeout ? remaining : perClientTimeout;
      active.addAll(await runClients(restIds, timeout));
    }

    final checker = _RangeChecker(
      config,
      httpClientFactory,
      Duration(milliseconds: config.rangeTimeoutMs),
    );

    try {
      for (var round = 0; round < 2; round++) {
        final drafts = _buildCandidates(active);
        final valid = <StreamBundleCandidate>[];
        var needRest = false;

        for (final draft in drafts) {
          final canRequestRest =
              valid.isEmpty && !restFetched && restIds.isNotEmpty;
          final outcome = await _validateDraft(
            draft,
            active: active,
            checker: checker,
            visitorData: meta?.visitorData,
            validateRange: validateRange,
            canRequestRest: canRequestRest,
          );
          if (outcome.needRest) {
            needRest = true;
            break;
          }
          if (outcome.candidate != null) {
            valid.add(outcome.candidate!);
          }
        }

        if (needRest && !restFetched) {
          await fetchRest();
          continue;
        }

        if (valid.isEmpty && !restFetched && restIds.isNotEmpty) {
          await fetchRest();
          continue;
        }

        if (valid.isEmpty) {
          throw KMEPException(
            KMEPErrorCode.unavailable,
            'No Range-validated stream candidates: $errors',
          );
        }

        return _buildBundle(videoId, valid, active, errors);
      }

      throw KMEPException(
        KMEPErrorCode.unavailable,
        'All extraction methods exhausted: $errors',
      );
    } finally {
      checker.close();
    }
  }

  StreamBundle _buildBundle(
    String videoId,
    List<StreamBundleCandidate> valid,
    List<_ClientExtraction> active,
    Map<String, String> errors,
  ) {
    final best = valid.first;
    final servedBy =
        best.muxed?.client ?? best.video?.client ?? best.audio?.client;
    _ClientExtraction? metaSource;
    for (final r in active) {
      if (r.clientId == servedBy) {
        metaSource = r;
        break;
      }
    }
    metaSource ??= active.isNotEmpty ? active.first : null;

    final video = metaSource?.video;
    final metadata = <String, dynamic>{
      'clients': active.map((r) => r.clientId).toList(),
      if (metaSource != null) ...{
        'videoId': video!.videoId,
        'title': video.title,
        'description': video.description,
        'durationSeconds': video.durationSeconds,
        'viewCount': video.viewCount,
        'channelId': video.channelId,
        'channelName': video.channelName,
        'channelAvatar': video.channelAvatar,
        'thumbnails': video.thumbnails,
        'tags': video.tags,
        'category': video.category,
        'publishDate': video.publishDate,
        'isLive': video.isLive,
        'videoDetails': metaSource.raw['videoDetails'],
        'microformat': metaSource.raw['microformat'],
      },
      'errors': errors,
    };

    return StreamBundle(
      videoId: video?.videoId ?? videoId,
      title: video?.title ?? '',
      channelName: video?.channelName ?? '',
      duration: video?.durationSeconds ?? 0,
      isLive: video?.isLive ?? false,
      candidates: valid,
      metadata: metadata,
      servedBy: servedBy,
    );
  }

  Future<_ClientExtraction> _extractClient(
    String clientId,
    String videoId, {
    WatchPageMeta? meta,
    Future<WatchPageMeta?> Function(String videoId)? refreshMetaFor,
    required String hl,
    required String gl,
  }) async {
    final clientConfig = ClientRegistry.resolved(
      clientId,
      overrides: config.clientOverrides,
    );
    final client = clientFor(clientId);

    String? poToken;
    if (clientConfig.requiresPoToken) {
      try {
        poToken = await poTokenFor(videoId);
      } catch (_) {
        poToken = null;
      }
    }

    final sts =
        clientConfig.needsSignatureTimestamp ? meta?.signatureTimestamp : null;
    final visitorData = meta?.visitorData;
    final raw = await client.fetchPlayer(
      videoId,
      poToken: poToken,
      signatureTimestamp: sts,
      visitorData: visitorData,
      hl: hl,
      gl: gl,
    );
    final video = PlayerParser.parse(raw, fallbackVideoId: videoId);
    final rawFormats = PlayerParser.rawFormats(raw);

    final needsResolve = rawFormats.any((f) {
      final url = f['url'] as String?;
      if (url == null) {
        return f['signatureCipher'] != null || f['cipher'] != null;
      }
      return Uri.tryParse(url)?.queryParameters.containsKey('n') ?? false;
    });

    List<KMEPStream> streams;
    if (needsResolve && !video.isLive) {
      final playerJsUrl = meta?.playerJsUrl;
      if (playerJsUrl == null) {
        throw KMEPException(
          KMEPErrorCode.partial,
          '$clientId: stream URLs need player.js resolution, '
          'but watch meta/player.js is unavailable',
          clientId: clientId,
        );
      }
      try {
        streams = await streamResolver.resolve(
          rawFormats,
          playerJsUrl: playerJsUrl,
        );
      } on KMEPException catch (e) {
        if ((e.code == KMEPErrorCode.nsigFail ||
                e.code == KMEPErrorCode.jsError) &&
            config.featureEnabled('player_js_retry')) {
          streamResolver.invalidateSessionCache();
          WatchPageMeta? fresh = meta;
          if (refreshMetaFor != null) {
            try {
              fresh = await refreshMetaFor(videoId) ?? fresh;
            } catch (_) {}
          }
          streams = await streamResolver.resolve(
            rawFormats,
            playerJsUrl: fresh?.playerJsUrl ?? playerJsUrl,
          );
        } else {
          rethrow;
        }
      }
    } else {
      streams = video.streams;
    }

    final readyStreams =
        video.isLive ? streams : _applyPoToken(streams, poToken);
    final tracks = _tracksFromStreams(
      readyStreams,
      clientId,
      video,
      rawFormats,
    );

    return _ClientExtraction(
      clientId: clientId,
      video: video,
      tracks: tracks,
      raw: raw,
    );
  }

  List<_TrackRef> _tracksFromStreams(
    List<KMEPStream> streams,
    String clientId,
    VideoInfo video,
    List<Map<String, dynamic>> rawFormats,
  ) {
    final approxByItag = <int, int?>{};
    for (final fmt in rawFormats) {
      final itag = (fmt['itag'] as num?)?.toInt() ?? 0;
      final ms = int.tryParse(fmt['approxDurationMs']?.toString() ?? '');
      if (!approxByItag.containsKey(itag) || approxByItag[itag] == null) {
        approxByItag[itag] = ms;
      }
    }

    final tracks = <_TrackRef>[];
    final seen = <String>{};

    void addTrack(
      String url, {
      required int itag,
      required String mimeType,
      int? bitrate,
      int? width,
      int? height,
      required bool hasVideo,
      required bool hasAudio,
      required int? contentLength,
      int? approxMs,
    }) {
      if (!_isHttpUrl(url)) return;
      final key = '$itag|$url';
      if (!seen.add(key)) return;
      final track = StreamTrack(
        url: url,
        client: clientId,
        itag: itag,
        mimeType: mimeType,
        bitrate: bitrate,
        width: width,
        height: height,
        hasVideo: hasVideo,
        hasAudio: hasAudio,
        isMuxed: hasVideo && hasAudio,
        contentLength: contentLength,
      );
      tracks.add(_TrackRef(
        track,
        durationSeconds: video.durationSeconds,
        approxDurationMs: approxMs,
      ));
    }

    for (final s in streams) {
      if (video.isLive) {
        if (s.type == 'hls' ||
            (video.hlsManifestUrl != null && s.url == video.hlsManifestUrl)) {
          addTrack(
            s.url,
            itag: s.itag,
            mimeType: s.mimeType,
            bitrate: s.bitrate,
            width: s.width,
            height: s.height,
            hasVideo: true,
            hasAudio: true,
            contentLength: s.contentLength,
          );
        }
        continue;
      }

      // Never mix live/HLS with progressive/DASH tracks.
      if (s.type == 'hls' || s.isLive) continue;

      final mime = s.mimeType.toLowerCase();
      final hasVideo = mime.startsWith('video/');
      final hasAudio = mime.startsWith('audio/') || _mimeHasAudioCodec(mime);
      if (!hasVideo && !hasAudio) continue;

      addTrack(
        s.url,
        itag: s.itag,
        mimeType: s.mimeType,
        bitrate: s.bitrate,
        width: s.width,
        height: s.height,
        hasVideo: hasVideo,
        hasAudio: hasAudio,
        contentLength: s.contentLength,
        approxMs: approxByItag[s.itag],
      );
    }

    if (video.isLive &&
        video.hlsManifestUrl != null &&
        !tracks.any((t) => t.track.url == video.hlsManifestUrl)) {
      addTrack(
        video.hlsManifestUrl!,
        itag: 0,
        mimeType: 'application/x-mpegURL',
        hasVideo: true,
        hasAudio: true,
        contentLength: null,
      );
    }

    return tracks;
  }

  List<_CandidateDraft> _buildCandidates(List<_ClientExtraction> active) {
    final all = <_TrackRef>[
      for (final r in active) ...r.tracks,
    ];

    final muxed = all.where((t) => t.track.isMuxed).toList()
      ..sort(_compareMuxed);
    final videos = all
        .where((t) => t.track.hasVideo && !t.track.hasAudio)
        .toList()
      ..sort(_compareVideo);
    final audios = all
        .where((t) => t.track.hasAudio && !t.track.hasVideo)
        .toList()
      ..sort(_compareAudio);

    final drafts = <_CandidateDraft>[];
    final usedPairs = <String>{};
    var priority = 1;

    if (muxed.isNotEmpty) {
      drafts.add(_CandidateDraft(
        muxed: muxed.first,
        priority: priority++,
      ));
    }

    final bestPair = _pickBestPair(videos, audios);
    if (bestPair != null) {
      final key = _pairKey(bestPair);
      if (usedPairs.add(key)) {
        drafts.add(bestPair.copyWithPriority(priority++));
      }
    }

    for (final m in muxed.skip(1)) {
      drafts.add(_CandidateDraft(muxed: m, priority: priority++));
    }

    for (final v in videos) {
      final pair = _pickPairForVideo(v, audios);
      if (pair == null) continue;
      final key = _pairKey(pair);
      if (!usedPairs.add(key)) continue;
      drafts.add(pair.copyWithPriority(priority++));
    }

    return drafts;
  }

  _CandidateDraft? _pickBestPair(
    List<_TrackRef> videos,
    List<_TrackRef> audios,
  ) {
    for (final v in videos) {
      final pair = _pickPairForVideo(v, audios);
      if (pair != null) return pair;
    }
    return null;
  }

  _CandidateDraft? _pickPairForVideo(
    _TrackRef video,
    List<_TrackRef> audios,
  ) {
    final compatible =
        audios.where((a) => _durationsCompatible(video, a)).toList();
    if (compatible.isEmpty) return null;
    compatible.sort((a, b) {
      final sameA = a.track.client == video.track.client ? 0 : 1;
      final sameB = b.track.client == video.track.client ? 0 : 1;
      if (sameA != sameB) return sameA - sameB;
      return _compareAudio(a, b);
    });
    return _CandidateDraft(video: video, audio: compatible.first, priority: 0);
  }

  String _pairKey(_CandidateDraft d) =>
      '${d.video!.track.client}|${d.video!.track.url}|'
      '${d.audio!.track.client}|${d.audio!.track.url}';

  Future<_CandidateOutcome> _validateDraft(
    _CandidateDraft draft, {
    required List<_ClientExtraction> active,
    required _RangeChecker checker,
    required String? visitorData,
    required bool validateRange,
    required bool canRequestRest,
  }) async {
    if (!validateRange) {
      return _CandidateOutcome(candidate: draft.candidate);
    }

    if (draft.muxed != null) {
      final ok = await checker.check(draft.muxed!.track, visitorData);
      return ok
          ? _CandidateOutcome(candidate: draft.candidate)
          : const _CandidateOutcome();
    }

    if (draft.video == null || draft.audio == null) {
      return const _CandidateOutcome();
    }

    var video = draft.video!;
    var audio = draft.audio!;

    final checks = await Future.wait([
      checker.check(video.track, visitorData),
      checker.check(audio.track, visitorData),
    ]);
    var videoOk = checks[0];
    var audioOk = checks[1];

    if (videoOk && audioOk) {
      return _CandidateOutcome(candidate: draft.candidate);
    }
    if (!videoOk && !audioOk) {
      return const _CandidateOutcome();
    }

    if (!videoOk) {
      final replacement = await _findReplacement(
        needVideo: true,
        failed: video,
        counterpart: audio,
        active: active,
        checker: checker,
        visitorData: visitorData,
      );
      if (replacement != null) {
        video = replacement;
        videoOk = true;
      }
    } else if (!audioOk) {
      final replacement = await _findReplacement(
        needVideo: false,
        failed: audio,
        counterpart: video,
        active: active,
        checker: checker,
        visitorData: visitorData,
      );
      if (replacement != null) {
        audio = replacement;
        audioOk = true;
      }
    }

    if (videoOk && audioOk) {
      return _CandidateOutcome(
        candidate: StreamBundleCandidate(
          video: video.track,
          audio: audio.track,
          priority: draft.priority,
        ),
      );
    }

    if (canRequestRest) {
      return const _CandidateOutcome(needRest: true);
    }
    return const _CandidateOutcome();
  }

  Future<_TrackRef?> _findReplacement({
    required bool needVideo,
    required _TrackRef failed,
    required _TrackRef counterpart,
    required List<_ClientExtraction> active,
    required _RangeChecker checker,
    required String? visitorData,
  }) async {
    final pool = <_TrackRef>[
      for (final r in active)
        for (final t in r.tracks)
          if (needVideo
              ? (t.track.hasVideo && !t.track.hasAudio && !t.track.isMuxed)
              : (t.track.hasAudio && !t.track.hasVideo && !t.track.isMuxed))
            if (t.track.client != failed.track.client &&
                t.track.url != failed.track.url &&
                _durationsCompatible(t, counterpart))
              t,
    ];

    pool.sort((a, b) {
      final sameA = a.track.client == counterpart.track.client ? 0 : 1;
      final sameB = b.track.client == counterpart.track.client ? 0 : 1;
      if (sameA != sameB) return sameA - sameB;
      return needVideo ? _compareVideo(a, b) : _compareAudio(a, b);
    });

    for (final alt in pool) {
      if (await checker.check(alt.track, visitorData)) {
        return alt;
      }
    }
    return null;
  }

  static bool _durationsCompatible(_TrackRef a, _TrackRef b) {
    final am = a.approxDurationMs;
    final bm = b.approxDurationMs;
    if (am != null && bm != null && am > 0 && bm > 0) {
      final diff = (am - bm).abs();
      final max = am > bm ? am : bm;
      final tolerance = max ~/ 50 > 2000 ? max ~/ 50 : 2000;
      return diff <= tolerance;
    }
    final as = a.durationSeconds;
    final bs = b.durationSeconds;
    if (as > 0 && bs > 0) {
      return (as - bs).abs() <= 1;
    }
    return true;
  }

  static int _compareMuxed(_TrackRef a, _TrackRef b) {
    var c = _cmpNullableDesc(a.track.height, b.track.height);
    if (c != 0) return c;
    c = _cmpNullableDesc(a.track.width, b.track.width);
    if (c != 0) return c;
    c = _cmpNullableDesc(a.track.bitrate, b.track.bitrate);
    if (c != 0) return c;
    return a.track.itag.compareTo(b.track.itag);
  }

  static int _compareVideo(_TrackRef a, _TrackRef b) {
    var c = _cmpNullableDesc(a.track.height, b.track.height);
    if (c != 0) return c;
    c = _cmpNullableDesc(a.track.width, b.track.width);
    if (c != 0) return c;
    c = _cmpNullableDesc(a.track.bitrate, b.track.bitrate);
    if (c != 0) return c;
    return a.track.itag.compareTo(b.track.itag);
  }

  static int _compareAudio(_TrackRef a, _TrackRef b) {
    final ra = _audioRank(a.track);
    final rb = _audioRank(b.track);
    if (ra != rb) return rb.compareTo(ra);
    final c = _cmpNullableDesc(a.track.bitrate, b.track.bitrate);
    if (c != 0) return c;
    return a.track.itag.compareTo(b.track.itag);
  }

  static int _audioRank(StreamTrack track) {
    const preferred = {
      140: 100,
      141: 95,
      251: 98,
      250: 90,
      249: 85,
      139: 80,
      234: 75,
      233: 70,
      599: 60,
    };
    final byItag = preferred[track.itag];
    if (byItag != null) return byItag;
    final mime = track.mimeType.toLowerCase();
    if (mime.contains('mp4a') || mime.contains('audio/mp4')) return 65;
    if (mime.contains('opus') || mime.contains('webm')) return 64;
    return 50;
  }

  static int _cmpNullableDesc(int? a, int? b) {
    final av = a ?? 0;
    final bv = b ?? 0;
    return bv.compareTo(av);
  }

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
            : s,
    ];
  }

  static bool _isGooglevideo(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    return host == 'googlevideo.com' || host.endsWith('.googlevideo.com');
  }

  static bool _hasQueryParam(String url, String name) {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    return uri.queryParameters.containsKey(name);
  }

  static bool _isHttpUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }

  static bool _mimeHasAudioCodec(String lowerMime) {
    final codecs =
        RegExp('codecs="([^"]*)"').firstMatch(lowerMime)?.group(1) ?? lowerMime;
    return RegExp(r'(mp4a|opus|vorbis|ac-3|ec-3|flac|mp3|aac)')
        .hasMatch(codecs);
  }
}

class _ClientExtraction {
  final String clientId;
  final VideoInfo video;
  final List<_TrackRef> tracks;
  final Map<String, dynamic> raw;

  const _ClientExtraction({
    required this.clientId,
    required this.video,
    required this.tracks,
    required this.raw,
  });
}

class _TrackRef {
  final StreamTrack track;
  final int durationSeconds;
  final int? approxDurationMs;

  const _TrackRef(
    this.track, {
    required this.durationSeconds,
    this.approxDurationMs,
  });
}

class _CandidateDraft {
  final _TrackRef? muxed;
  final _TrackRef? video;
  final _TrackRef? audio;
  final int priority;

  const _CandidateDraft({
    this.muxed,
    this.video,
    this.audio,
    required this.priority,
  });

  StreamBundleCandidate get candidate => StreamBundleCandidate(
        muxed: muxed?.track,
        video: video?.track,
        audio: audio?.track,
        priority: priority,
      );

  _CandidateDraft copyWithPriority(int newPriority) => _CandidateDraft(
        muxed: muxed,
        video: video,
        audio: audio,
        priority: newPriority,
      );
}

class _CandidateOutcome {
  final StreamBundleCandidate? candidate;
  final bool needRest;

  const _CandidateOutcome({this.candidate, this.needRest = false});
}

class _RangeChecker {
  final RemoteConfig config;
  final http.Client _client;
  final bool _ownsClient;
  final Duration timeout;
  final Map<String, Future<bool>> _cache = {};

  _RangeChecker(this.config, http.Client Function()? factory, this.timeout)
      : _ownsClient = factory == null,
        _client = factory != null ? factory() : http.Client();

  Future<bool> check(StreamTrack track, String? visitorData) {
    final key = '${track.client}|${track.url}';
    return _cache.putIfAbsent(key, () => _doCheck(track, visitorData));
  }

  Future<bool> _doCheck(StreamTrack track, String? visitorData) async {
    final uri = Uri.tryParse(track.url);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return false;
    }
    final cfg = ClientRegistry.resolved(
      track.client,
      overrides: config.clientOverrides,
    );
    final request = http.Request('GET', uri);
    request.headers.addAll({
      'User-Agent': cfg.userAgent,
      'Origin': 'https://www.youtube.com',
      'Referer': 'https://www.youtube.com/',
      'Range': 'bytes=0-1023',
      'Accept': '*/*',
    });
    if (cfg.headerClientName != null) {
      request.headers['X-YouTube-Client-Name'] = cfg.headerClientName!;
      request.headers['X-YouTube-Client-Version'] = cfg.clientVersion;
    }
    if (visitorData != null && visitorData.isNotEmpty) {
      request.headers['X-Goog-Visitor-Id'] = visitorData;
    }

    http.StreamedResponse resp;
    try {
      resp = await _client.send(request).timeout(timeout);
    } catch (_) {
      return false;
    }

    try {
      final Uri? finalUri = resp is http.BaseResponseWithUrl
          ? (resp as http.BaseResponseWithUrl).url
          : resp.request?.url;
      if (finalUri != null && _isConsent(finalUri.toString())) {
        await _discard(resp);
        return false;
      }
      if (resp.statusCode == 403) {
        await _discard(resp);
        return false;
      }
      if (resp.statusCode != 200 && resp.statusCode != 206) {
        await _discard(resp);
        return false;
      }
      final contentType = (resp.headers['content-type'] ?? '').toLowerCase();
      if (contentType.contains('text/html') ||
          contentType.contains('application/xhtml')) {
        await _discard(resp);
        return false;
      }
      final location = resp.headers['location'];
      if (location != null && _isConsent(location)) {
        await _discard(resp);
        return false;
      }

      final prefix = await _readPrefix(resp);
      if (prefix != null) {
        final lower = prefix.trimLeft().toLowerCase();
        if (lower.startsWith('<') ||
            lower.contains('<!doctype html') ||
            lower.contains('<html') ||
            _isConsent(lower)) {
          return false;
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<String?> _readPrefix(http.StreamedResponse resp) async {
    if (resp.contentLength == 0) {
      await _discard(resp);
      return null;
    }
    try {
      final bytes = await resp.stream.first.timeout(timeout);
      final limited = bytes.length > 1024 ? bytes.sublist(0, 1024) : bytes;
      return utf8.decode(limited, allowMalformed: true);
    } on StateError {
      return null;
    }
  }

  static bool _isConsent(String value) {
    final lower = value.toLowerCase();
    return lower.contains('consent.youtube.com') ||
        lower.contains('consent.google.com') ||
        lower.contains('/consent?') ||
        lower.contains('/consent/') ||
        lower.endsWith('/consent');
  }

  Future<void> _discard(http.StreamedResponse resp) async {
    try {
      final sub = resp.stream.listen((_) {});
      await sub.cancel();
    } catch (_) {}
  }

  void close() {
    if (_ownsClient) _client.close();
  }
}

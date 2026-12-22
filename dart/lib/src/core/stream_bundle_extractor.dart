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
import 'dart:collection';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../clients/client_configs.dart';
import '../clients/innertube_client.dart';
import '../models/kmep_models.dart';
import '../parsers/player_parser.dart';
import '../resolvers/stream_resolver.dart';
import 'avatar_url.dart';
import 'client_health.dart';
import 'remote_config.dart';
import 'watch_page_meta.dart';

/// New stream extraction pipeline: races top-priority InnerTube clients in
/// parallel, aggregates all tracks, builds muxed/adaptive candidates and
/// validates them with a `Range: bytes=0-1048575` probe plus a
/// `bytes=1048576-1049599` tail-middle probe (rejects streams that die
/// after ~1 MiB, e.g. ANDROID_VR). If one track of
/// an adaptive pair is dead, it is replaced from another client's pool
/// without restarting extraction.
class StreamBundleExtractor {
  static const Duration _hardTotalBudget = Duration(seconds: 15);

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

  Duration _effectiveTotalBudget() {
    final configured = Duration(milliseconds: config.totalBudgetMs);
    if (configured <= Duration.zero) return _hardTotalBudget;
    return configured > _hardTotalBudget ? _hardTotalBudget : configured;
  }

  Future<StreamBundle> extract(
    String videoId, {
    bool validateRange = true,
    String hl = 'en',
    String gl = 'US',
  }) async {
    final budget = _effectiveTotalBudget();
    final deadline = DateTime.now().add(budget);
    final checker = _RangeChecker(
      config,
      httpClientFactory,
      Duration(milliseconds: config.rangeTimeoutMs),
    );
    final holder = _BestBundleHolder();
    final inner = _extractInternal(
      videoId,
      validateRange: validateRange,
      hl: hl,
      gl: gl,
      deadline: deadline,
      checker: checker,
      holder: holder,
    );
    try {
      return await inner.timeout(budget, onTimeout: () {
        checker.close();
        final best = holder.best;
        if (best != null) return best;
        throw KMEPException(
          KMEPErrorCode.timeout,
          'Stream extraction timed out after ${budget.inMilliseconds} ms',
        );
      });
    } finally {
      checker.close();
    }
  }

  Future<StreamBundle> _extractInternal(
    String videoId, {
    required bool validateRange,
    required String hl,
    required String gl,
    required DateTime deadline,
    required _RangeChecker checker,
    required _BestBundleHolder holder,
  }) async {
    final baseClientIds = config.clientPriority.isNotEmpty
        ? config.clientPriority
        : const ['VISIONOS', 'IOS', 'WEB'];
    final ranked = (config.featureEnabled('circuit_breaker') && health != null)
        ? health!.rankClients(baseClientIds)
        : baseClientIds;
    final fallbackOnly =
        config.fallbackNoPoClients.where((id) => !ranked.contains(id)).toList();

    final desiredParallel = config.parallelClientCount.clamp(2, 3).toInt();
    final initialCount =
        desiredParallel > ranked.length ? ranked.length : desiredParallel;
    final initialIds = ranked.take(initialCount).toList();
    // Remaining priority clients first; no-PO fallbacks only after them.
    final restIds = [
      ...ranked.skip(initialCount),
      ...fallbackOnly,
    ];

    Duration remaining() {
      final left = deadline.difference(DateTime.now());
      return left.isNegative ? Duration.zero : left;
    }

    WatchPageMeta? meta;
    final metaRemaining = remaining();
    if (metaRemaining > Duration.zero) {
      try {
        meta = await metaFor(videoId).timeout(metaRemaining);
      } catch (_) {
        meta = null;
      }
    }

    final perClientTimeout = Duration(milliseconds: config.clientTimeoutMs);
    final errors = <String, String>{};
    final active = <_ClientExtraction>[];
    var sessionInvalidated = false;

    Future<List<_ClientExtraction>> runClients(
      List<String> ids,
      Duration maxTimeout,
    ) async {
      if (ids.isEmpty) return const [];
      final left = remaining();
      if (left <= Duration.zero) return const [];
      final timeout = left < maxTimeout ? left : maxTimeout;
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
    if (remaining() <= Duration.zero) {
      throw KMEPException(
        KMEPErrorCode.timeout,
        'Stream extraction budget exhausted while contacting clients',
      );
    }

    var restFetched = false;
    Future<void> fetchRest() async {
      if (restFetched || restIds.isEmpty) return;
      restFetched = true;
      if (sessionInvalidated) {
        final left = remaining();
        if (left > Duration.zero && refreshMetaFor != null) {
          try {
            meta = await refreshMetaFor!(videoId).timeout(left) ?? meta;
          } catch (_) {}
        }
        sessionInvalidated = false;
      }
      final left = remaining();
      if (left <= Duration.zero) return;
      final timeout = left < perClientTimeout ? left : perClientTimeout;
      active.addAll(await runClients(restIds, timeout));
    }

    try {
      for (var round = 0; round < 2; round++) {
        if (remaining() <= Duration.zero) {
          throw KMEPException(
            KMEPErrorCode.timeout,
            'Stream extraction budget exhausted',
          );
        }
        final drafts = _buildCandidates(active);
        if (drafts.isEmpty) {
          if (!restFetched && restIds.isNotEmpty) {
            await fetchRest();
            if (remaining() <= Duration.zero) {
              throw KMEPException(
                KMEPErrorCode.timeout,
                'Stream extraction budget exhausted',
              );
            }
            continue;
          }
          throw KMEPException(
            KMEPErrorCode.noStreams,
            'No stream candidates: $errors',
          );
        }

        var restarted = false;
        const batchSize = 2;
        for (var start = 0; start < drafts.length; start += batchSize) {
          if (remaining() <= Duration.zero) {
            throw KMEPException(
              KMEPErrorCode.timeout,
              'Stream extraction budget exhausted during Range checks',
            );
          }
          final end = start + batchSize > drafts.length
              ? drafts.length
              : start + batchSize;
          final batch = drafts.sublist(start, end);
          final canRequestRest = !restFetched && restIds.isNotEmpty;
          final outcomes = List<_CandidateOutcome?>.filled(batch.length, null);
          final firstValid = Completer<void>();
          final tasks = <Future<void>>[];
          for (var bi = 0; bi < batch.length; bi++) {
            final draft = batch[bi];
            tasks.add(() async {
              try {
                final outcome = await _validateDraft(
                  draft,
                  active: active,
                  checker: checker,
                  visitorData: meta?.visitorData,
                  validateRange: validateRange,
                  canRequestRest: canRequestRest,
                );
                outcomes[bi] = outcome;
                if (outcome.candidate != null && !firstValid.isCompleted) {
                  firstValid.complete();
                }
              } catch (_) {
                outcomes[bi] = const _CandidateOutcome();
              }
            }());
          }

          final waitAll = Future.wait(tasks);
          await Future.any<void>([
            waitAll,
            firstValid.future,
          ]);

          final valid = <StreamBundleCandidate>[];
          if (firstValid.isCompleted) {
            // Give already-resolving siblings a chance to land so callers
            // still receive alternate candidates from the same batch, then
            // abort anything still in flight.
            await Future<void>.delayed(const Duration(milliseconds: 1));
            checker.close();
            for (final outcome in outcomes) {
              final candidate = outcome?.candidate;
              if (candidate != null) valid.add(candidate);
            }
            if (valid.isNotEmpty) {
              return await _finalize(
                videoId,
                valid,
                active,
                errors,
                meta: meta,
                hl: hl,
                gl: gl,
                deadline: deadline,
                holder: holder,
              );
            }
          } else {
            for (final outcome in outcomes) {
              final candidate = outcome?.candidate;
              if (candidate != null) valid.add(candidate);
            }
            if (valid.isNotEmpty) {
              checker.close();
              return await _finalize(
                videoId,
                valid,
                active,
                errors,
                meta: meta,
                hl: hl,
                gl: gl,
                deadline: deadline,
                holder: holder,
              );
            }
            final needRest = outcomes.any((o) => o?.needRest ?? false);
            if (canRequestRest && needRest) {
              await fetchRest();
              if (remaining() <= Duration.zero) {
                throw KMEPException(
                  KMEPErrorCode.timeout,
                  'Stream extraction budget exhausted',
                );
              }
              restarted = true;
              break;
            }
          }
        }
        if (restarted) continue;

        if (!restFetched && restIds.isNotEmpty) {
          await fetchRest();
          if (remaining() <= Duration.zero) {
            throw KMEPException(
              KMEPErrorCode.timeout,
              'Stream extraction budget exhausted',
            );
          }
          continue;
        }

        throw KMEPException(
          KMEPErrorCode.noStreams,
          'No Range-validated stream candidates: $errors',
        );
      }

      throw KMEPException(
        KMEPErrorCode.noStreams,
        'All stream candidates exhausted: $errors',
      );
    } catch (e) {
      if (e is KMEPException) rethrow;
      throw KMEPException(
        KMEPErrorCode.noStreams,
        'Stream extraction failed: $e',
      );
    }
  }

  Future<StreamBundle> _finalize(
    String videoId,
    List<StreamBundleCandidate> valid,
    List<_ClientExtraction> active,
    Map<String, String> errors, {
    required WatchPageMeta? meta,
    required String hl,
    required String gl,
    required DateTime deadline,
    required _BestBundleHolder holder,
  }) async {
    final bundle = await _buildBundle(
      videoId,
      valid,
      active,
      errors,
      meta: meta,
      hl: hl,
      gl: gl,
      deadline: deadline,
      holder: holder,
    );
    holder.best = bundle;
    return bundle;
  }

  Future<StreamBundle> _buildBundle(
    String videoId,
    List<StreamBundleCandidate> valid,
    List<_ClientExtraction> active,
    Map<String, String> errors, {
    required WatchPageMeta? meta,
    required String hl,
    required String gl,
    required DateTime deadline,
    required _BestBundleHolder holder,
  }) async {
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
    var thumbnail = metaSource?.thumbnailUrl ?? '';
    if (thumbnail.isEmpty && metaSource != null) {
      thumbnail = thumbnailUrlFromInnerTubeResponse(metaSource.raw);
    }
    var authorAvatar = metaSource?.authorAvatarUrl ?? '';
    final playerHasAvatar = authorAvatar.isNotEmpty;
    if (authorAvatar.isEmpty && metaSource != null) {
      authorAvatar = authorAvatarUrlFromInnerTubeResponse(metaSource.raw);
    }
    final videoAvatar = normalizeHttpUrl(video?.channelAvatar);
    final watchAvatar = normalizeHttpUrl(meta?.channelAvatar);
    final fallbackAvatar = videoAvatar.isNotEmpty ? videoAvatar : watchAvatar;

    Map<String, dynamic> buildMetadata() => <String, dynamic>{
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
          'thumbnailUrl': thumbnail.isEmpty ? null : thumbnail,
          'authorAvatarUrl': authorAvatar.isNotEmpty
              ? authorAvatar
              : (fallbackAvatar.isEmpty ? null : fallbackAvatar),
          'errors': errors,
        };

    StreamBundle build() => StreamBundle(
          videoId: video?.videoId ?? videoId,
          title: video?.title ?? '',
          channelName: video?.channelName ?? '',
          duration: video?.durationSeconds ?? 0,
          isLive: video?.isLive ?? false,
          candidates: valid,
          metadata: buildMetadata(),
          servedBy: servedBy,
        );

    var bundle = build();
    holder.best = bundle;

    // Next/player are the primary source for cover/avatar metadata; when
    // the player response lacks the owner avatar (typical), ask /next.
    if (metaSource != null && (thumbnail.isEmpty || !playerHasAvatar)) {
      final left = deadline.difference(DateTime.now());
      if (left > Duration.zero) {
        final nextTimeout = left < const Duration(seconds: 2)
            ? left
            : const Duration(seconds: 2);
        try {
          final nextClient = clientFor(metaSource.clientId);
          final next = await nextClient
              .fetchNext(videoId, hl: hl, gl: gl)
              .timeout(nextTimeout);
          if (thumbnail.isEmpty) {
            thumbnail = thumbnailUrlFromInnerTubeResponse(next);
          }
          if (authorAvatar.isEmpty) {
            authorAvatar = authorAvatarUrlFromInnerTubeResponse(next);
          }
          bundle = build();
          holder.best = bundle;
        } catch (_) {}
      }
    }
    return bundle;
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
      thumbnailUrl: thumbnailUrlFromInnerTubeResponse(raw),
      authorAvatarUrl: authorAvatarUrlFromInnerTubeResponse(raw),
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

    const replacementBatch = 2;
    for (var start = 0; start < pool.length; start += replacementBatch) {
      final end = start + replacementBatch > pool.length
          ? pool.length
          : start + replacementBatch;
      final batch = pool.sublist(start, end);
      final results = await Future.wait([
        for (final alt in batch) checker.check(alt.track, visitorData),
      ]);
      for (var i = 0; i < batch.length; i++) {
        if (results[i]) return batch[i];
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

class _BestBundleHolder {
  StreamBundle? best;
}

class _ClientExtraction {
  final String clientId;
  final VideoInfo video;
  final List<_TrackRef> tracks;
  final Map<String, dynamic> raw;
  final String thumbnailUrl;
  final String authorAvatarUrl;

  const _ClientExtraction({
    required this.clientId,
    required this.video,
    required this.tracks,
    required this.raw,
    this.thumbnailUrl = '',
    this.authorAvatarUrl = '',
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

class _Cancelled {
  const _Cancelled();
}

class _TimedOut {
  const _TimedOut();
}

class _ActiveRange {
  final String key;
  final Completer<void> _cancel = Completer<void>();
  StreamSubscription<List<int>>? sub;

  _ActiveRange(this.key);

  Future<void> get cancelled => _cancel.future;
  bool get isCancelled => _cancel.isCompleted;

  void cancel() {
    if (!_cancel.isCompleted) _cancel.complete();
    final activeSub = sub;
    sub = null;
    if (activeSub != null) {
      try {
        activeSub.cancel();
      } catch (_) {}
    }
  }
}

class _RangeChecker {
  static const int maxConcurrent = 4;

  final RemoteConfig config;
  final http.Client _client;
  final bool _ownsClient;
  final Duration timeout;
  final Map<String, Future<bool>> _cache = {};
  final Set<_ActiveRange> _active = {};
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();
  int _running = 0;
  int _generation = 0;
  bool _closed = false;

  _RangeChecker(this.config, http.Client Function()? factory, this.timeout)
      : _ownsClient = factory == null,
        _client = factory != null ? factory() : http.Client();

  Future<bool> check(StreamTrack track, String? visitorData) {
    if (_closed) return Future.value(false);
    final key = '${track.client}|${track.url}';
    return _cache.putIfAbsent(key, () => _runQueued(track, visitorData, key));
  }

  Future<bool> _runQueued(
      StreamTrack track, String? visitorData, String key) async {
    final generation = _generation;
    final acquired = await _acquire(generation);
    if (!acquired) return false;
    try {
      final handle = _ActiveRange(key);
      _active.add(handle);
      try {
        return await _doCheck(track, visitorData, handle);
      } finally {
        _active.remove(handle);
      }
    } finally {
      _release();
    }
  }

  Future<bool> _acquire(int generation) async {
    while (true) {
      if (_closed || generation != _generation) return false;
      if (_running < maxConcurrent) {
        _running++;
        return true;
      }
      final waiter = Completer<void>();
      _waiters.add(waiter);
      await waiter.future;
    }
  }

  void _release() {
    if (_running > 0) _running--;
    if (_waiters.isNotEmpty) {
      final waiter = _waiters.removeFirst();
      if (!waiter.isCompleted) waiter.complete();
    }
  }

  Future<bool> _doCheck(
      StreamTrack track, String? visitorData, _ActiveRange handle) async {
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

    // First MiB: catches streams that reject/redirect/403 on a 1 MiB range.
    final firstOk = await _probeRange(
      uri,
      cfg,
      visitorData,
      handle,
      rangeHeader: 'bytes=0-1048575',
      validatePrefix: true,
      allow416: false,
    );
    if (!firstOk) return false;

    final mime = track.mimeType.toLowerCase();
    final lowerUrl = track.url.toLowerCase();
    final isHls = mime.contains('mpegurl') ||
        lowerUrl.contains('.m3u8') ||
        lowerUrl.contains('m3u8');
    if (isHls) return true;

    // Second MiB: catches streams (ANDROID_VR) that serve ~1 MiB then 403.
    // Skip only when metadata proves the file is <= 1 MiB.
    final knownSize = track.contentLength;
    if (knownSize != null && knownSize > 0 && knownSize <= 1048576) {
      return true;
    }
    return _probeRange(
      uri,
      cfg,
      visitorData,
      handle,
      rangeHeader: 'bytes=1048576-1049599',
      validatePrefix: false,
      allow416: true,
    );
  }

  Future<bool> _probeRange(
    Uri uri,
    InnerTubeClientConfig cfg,
    String? visitorData,
    _ActiveRange handle, {
    required String rangeHeader,
    required bool validatePrefix,
    required bool allow416,
  }) async {
    final request = http.AbortableRequest(
      'GET',
      uri,
      abortTrigger: handle.cancelled,
    );
    request.headers.addAll({
      'User-Agent': cfg.userAgent,
      'Origin': 'https://www.youtube.com',
      'Referer': 'https://www.youtube.com/',
      'Range': rangeHeader,
      'Accept': '*/*',
    });
    if (cfg.headerClientName != null) {
      request.headers['X-YouTube-Client-Name'] = cfg.headerClientName!;
      request.headers['X-YouTube-Client-Version'] = cfg.clientVersion;
    }
    if (visitorData != null && visitorData.isNotEmpty) {
      request.headers['X-Goog-Visitor-Id'] = visitorData;
    }

    Object? result;
    try {
      result = await Future.any<Object?>([
        _client.send(request),
        handle.cancelled.then((_) => const _Cancelled()),
      ]).timeout(timeout, onTimeout: () {
        handle.cancel();
        return const _TimedOut();
      });
    } catch (_) {
      handle.cancel();
      return false;
    }
    if (result is! http.StreamedResponse) return false;
    final resp = result;

    try {
      final Uri? finalUri = resp is http.BaseResponseWithUrl
          ? (resp as http.BaseResponseWithUrl).url
          : resp.request?.url;
      if (finalUri != null && _isConsent(finalUri.toString())) {
        await _discard(resp);
        return false;
      }
      if (allow416 && resp.statusCode == 416) {
        await _discard(resp);
        return true;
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

      final prefix = await _readPrefix(resp, handle);
      if (handle.isCancelled) return false;
      if (validatePrefix && prefix != null) {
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

  Future<String?> _readPrefix(
      http.StreamedResponse resp, _ActiveRange handle) async {
    if (resp.contentLength == 0) {
      await _discard(resp);
      return null;
    }
    final completer = Completer<String?>();
    late StreamSubscription<List<int>> subscription;
    void finish(String? value) {
      if (!completer.isCompleted) completer.complete(value);
    }

    subscription = resp.stream.listen((chunk) {
      final limited = chunk.length > 1024 ? chunk.sublist(0, 1024) : chunk;
      finish(utf8.decode(limited, allowMalformed: true));
      subscription.cancel();
    }, onError: (_, __) {
      finish(null);
    }, onDone: () {
      finish(null);
    }, cancelOnError: true);
    handle.sub = subscription;

    try {
      final result = await Future.any<Object?>([
        completer.future,
        handle.cancelled.then((_) => const _Cancelled()),
      ]).timeout(timeout, onTimeout: () {
        handle.cancel();
        return const _TimedOut();
      });
      if (result is _Cancelled || result is _TimedOut) return null;
      return result as String?;
    } catch (_) {
      return null;
    } finally {
      handle.sub = null;
      try {
        await subscription.cancel();
      } catch (_) {}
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

  void cancelAll() {
    _generation++;
    for (final handle in List<_ActiveRange>.of(_active)) {
      handle.cancel();
    }
    _active.clear();
    while (_waiters.isNotEmpty) {
      final waiter = _waiters.removeFirst();
      if (!waiter.isCompleted) waiter.complete();
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    cancelAll();
    if (_ownsClient) {
      try {
        _client.close();
      } catch (_) {}
    }
  }
}

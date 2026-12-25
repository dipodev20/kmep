import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kmep/kmep.dart';
import 'package:test/test.dart';

void main() {
  group('error classification', () {
    test('player parser maps bot/age/geo reasons', () {
      KMEPErrorCode codeFor(String reason) {
        try {
          PlayerParser.parse({
            'playabilityStatus': {'status': 'LOGIN_REQUIRED', 'reason': reason},
          }, fallbackVideoId: 'x');
        } on KMEPException catch (e) {
          return e.code;
        }
        return KMEPErrorCode.ok;
      }

      expect(codeFor('Sign in to confirm you are not a bot'),
          KMEPErrorCode.botCheck);
      expect(codeFor('Sign in to confirm your age'), KMEPErrorCode.age);
      expect(codeFor('Войдите в аккаунт, чтобы подтвердить, что вы не бот'),
          KMEPErrorCode.botCheck);
      expect(codeFor('This video may be inappropriate for some users.'),
          KMEPErrorCode.age);
      expect(codeFor('Видео недоступно в вашей стране'), KMEPErrorCode.geo);
      expect(
          codeFor(
              'The uploader has not made this video available in your country'),
          KMEPErrorCode.geo);
      expect(codeFor('Видео недоступно'), KMEPErrorCode.unavailable);
      expect(KMEPErrorCode.botCheck.reasonCode, 'BOT_CHECK');
      expect(KMEPErrorCode.http403.reasonCode, 'HTTP_403');
      expect(KMEPErrorCode.nsigFail.reasonCode, 'JS_ERROR');
      expect(KMEPErrorCode.parseError.reasonCode, 'PARSE_ERROR');
      expect(KMEPErrorCode.timeout.reasonCode, 'TIMEOUT');
    });

    test('localized age gate with desktopLegacyAgeGateReason is AGE', () {
      try {
        PlayerParser.parse({
          'playabilityStatus': {
            'status': 'LOGIN_REQUIRED',
            'reason': 'Войдите в свой аккаунт',
            'desktopLegacyAgeGateReason': 1,
          },
        }, fallbackVideoId: 'x');
        fail('expected KMEPException');
      } on KMEPException catch (e) {
        expect(e.code, KMEPErrorCode.age);
      }
    });
  });

  group('ClientHealthTracker', () {
    test('ranks successful/fast clients first and opens circuit', () {
      var now = DateTime(2026, 1, 1);
      final health = ClientHealthTracker(
        failureThreshold: 3,
        cooldown: const Duration(minutes: 7),
        clock: () => now,
      );

      health.recordSuccess('ANDROID_VR', const Duration(milliseconds: 200));
      health.recordSuccess('ANDROID_VR', const Duration(milliseconds: 250));
      health.recordFailure('WEB');
      health.recordFailure('WEB');
      expect(
        health.rankClients(const ['WEB', 'ANDROID_VR']).first,
        'ANDROID_VR',
      );

      health.recordFailure('WEB');
      expect(health.isCircuitOpen('WEB'), isTrue);
      expect(health.rankClients(const ['WEB', 'ANDROID_VR']), ['ANDROID_VR']);

      now = now.add(const Duration(minutes: 8));
      expect(health.isCircuitOpen('WEB'), isFalse);
      expect(health.rankClients(const ['WEB', 'ANDROID_VR']), hasLength(2));
    });
  });

  group('RemoteConfig defaults', () {
    test('VISIONOS primary, IOS_PRODUCER second; WEB/TV not in race', () {
      const cfg = RemoteConfig();
      expect(cfg.clientPriority, ['VISIONOS', 'IOS_PRODUCER']);
      expect(cfg.clientPriority, isNot(contains('ANDROID_VR')));
      expect(cfg.clientPriority, isNot(contains('WEB')));
      expect(cfg.clientPriority, isNot(contains('WEB_SAFARI')));
      expect(cfg.clientPriority, isNot(contains('TV')));
      expect(cfg.parallelClientCount, 2);
      expect(cfg.fallbackNoPoClients, ['IOS_PRODUCER']);
      final fromJson = RemoteConfig.fromJson(const {});
      expect(fromJson.clientPriority, ['VISIONOS', 'IOS_PRODUCER']);
      expect(fromJson.clientPriority.first, 'VISIONOS');
    });
  });

  group('RemoteConfigLoader TTL and fallback', () {
    test('uses local cache within TTL, refreshes after, falls back on error',
        () async {
      var now = DateTime(2026, 1, 1, 12);
      var remoteCalls = 0;
      String? stored;

      final loader = RemoteConfigLoader(
        ttl: const Duration(hours: 1),
        clock: () => now,
        fetchRemoteJson: () async {
          remoteCalls++;
          return jsonEncode({
            'client_priority': ['ANDROID_VR'],
            'feature_flags': {'related_videos': false},
          });
        },
        persistLocally: (json) async => stored = json,
        readLocal: () async => stored,
      );

      final first = await loader.load();
      expect(first.clientPriority, ['ANDROID_VR']);
      expect(first.featureEnabled('related_videos'), isFalse);
      expect(remoteCalls, 1);

      // Stored JSON still exposes config keys at top level (+ timestamp).
      expect(jsonDecode(stored!)['client_priority'], ['ANDROID_VR']);

      final second = await loader.load();
      expect(second.clientPriority, ['ANDROID_VR']);
      expect(remoteCalls, 1);

      now = now.add(const Duration(hours: 2));
      await loader.load();
      expect(remoteCalls, 2);

      // Remote failure falls back to stale local config.
      final failing = RemoteConfigLoader(
        fetchRemoteJson: () async => throw StateError('offline'),
        persistLocally: (_) async {},
        readLocal: () async => stored,
      );
      final fallback = await failing.load();
      expect(fallback.clientPriority, ['ANDROID_VR']);

      // No local + remote failure -> built-in defaults.
      final defaults = await RemoteConfigLoader(
        fetchRemoteJson: () async => null,
        persistLocally: (_) async {},
        readLocal: () async => null,
      ).load();
      expect(defaults.clientPriority, contains('VISIONOS'));
      expect(defaults.negativeCacheTtlSeconds, inInclusiveRange(30, 60));
    });
  });

  group('StreamResolver session cache', () {
    const fakePlayerJs = '(function(g){})(_yt_player);';

    test('warmup caches bootstrap; invalidate forces fresh player.js fetch',
        () async {
      final js = _FakeJs();
      var fetches = 0;
      final resolver = StreamResolver(
        jsRuntime: js,
        fetchPlayerJs: (url) async {
          fetches++;
          return fakePlayerJs;
        },
      );

      await resolver.warmup('https://example/base.js');
      expect(fetches, 1);
      expect(js.bootstrapCount, 1);
      expect(resolver.isBootstrapped, isTrue);

      await resolver.resolve([], playerJsUrl: 'https://example/base.js');
      expect(fetches, 1);

      resolver.invalidateSessionCache();
      expect(resolver.isBootstrapped, isFalse);
      await resolver.resolve([], playerJsUrl: 'https://example/base.js');
      expect(fetches, 2);
      expect(js.bootstrapCount, 2);
    });
  });

  group('warmup + caches', () {
    test('warmup prefetches meta, player.js and PO token', () async {
      var metaCalls = 0;
      final js = _FakeJs();
      final po = _CountingPoTokenProvider();
      final orchestrator = ExtractionOrchestrator(
        config: const RemoteConfig(clientPriority: ['VISIONOS']),
        cache: InMemoryCacheManager(),
        streamResolver: StreamResolver(
          jsRuntime: js,
          fetchPlayerJs: (_) async => '(function(g){})(_yt_player);',
        ),
        watchPageMetaProvider: _Meta(() async {
          metaCalls++;
          return const WatchPageMeta(
            signatureTimestamp: 1,
            visitorData: 'VISITOR',
            playerJsUrl: 'https://example/base.js',
          );
        }),
        poTokenProvider: po,
        httpClientFactory: () => MockClient((req) async {
          return http.Response('{}', 200);
        }),
      );

      await orchestrator.warmup(videoId: 'warm1');
      expect(metaCalls, 1);
      expect(js.bootstrapCount, 1);
      expect(po.calls, 1);
      orchestrator.dispose();
    });

    test('StreamBundle is cached by videoId and failures use negative cache',
        () async {
      var playerCalls = 0;
      var rangeCalls = 0;
      final mock = MockClient((req) async {
        if (req.method == 'GET') {
          rangeCalls++;
          return http.Response.bytes([1, 2, 3], 206);
        }
        if (req.url.path.endsWith('/player')) playerCalls++;
        return http.Response(
          jsonEncode({
            'playabilityStatus': {'status': 'OK'},
            'videoDetails': {
              'videoId': 'vidcache',
              'title': 'Cached',
              'author': 'Ch',
              'lengthSeconds': '10',
              'isLive': false,
              'thumbnail': {'thumbnails': []},
            },
            'streamingData': {
              'formats': [
                {
                  'itag': 18,
                  'url': 'https://gv.example/mux',
                  'mimeType': 'video/mp4; codecs="avc1.4, mp4a.4"',
                  'height': 360,
                  'contentLength': '12345',
                }
              ],
            },
          }),
          200,
        );
      });
      final orchestrator = ExtractionOrchestrator(
        config: const RemoteConfig(clientPriority: ['VISIONOS']),
        cache: InMemoryCacheManager(),
        streamResolver: StreamResolver(
          jsRuntime: _FakeJs(),
          fetchPlayerJs: (_) async => '(function(g){})(_yt_player);',
        ),
        watchPageMetaProvider: _Meta(() async => const WatchPageMeta()),
        httpClientFactory: () => mock,
      );

      final first = await orchestrator.getPlayableStreams('vidcache');
      final second = await orchestrator.getPlayableStreams('vidcache');
      expect(second.candidates, hasLength(first.candidates.length));
      expect(playerCalls, 1);
      // Open-ended bytes=0- probe + bounded first-MiB probe.
      expect(rangeCalls, 2);
      orchestrator.dispose();
    });

    test('related videos parser collects cards + continuation', () {
      final page = parseRelatedVideos({
        'contents': {
          'twoColumnWatchNextResults': {
            'secondaryResults': {
              'secondaryResults': {
                'results': [
                  {
                    'compactVideoRenderer': {
                      'videoId': 'rel1',
                      'title': {'simpleText': 'Related one'},
                      'longBylineText': {
                        'runs': [
                          {'text': 'Channel'},
                        ],
                      },
                      'lengthText': {'simpleText': '2:00'},
                      'viewCountText': {'simpleText': '100 views'},
                    },
                  },
                  {
                    'continuationItemRenderer': {
                      'continuationEndpoint': {
                        'continuationCommand': {'token': 'NEXT_TOKEN'},
                      },
                    },
                  },
                ],
              },
            },
          },
        },
      });
      expect(page.results.map((e) => e.videoId), contains('rel1'));
      expect(page.continuation, 'NEXT_TOKEN');
    });
  });
}

class _FakeJs implements JsRuntime {
  int bootstrapCount = 0;
  @override
  Future<void> bootstrap(String script) => bootstrapParts([script]);
  @override
  Future<void> bootstrapParts(List<String> parts) async {
    bootstrapCount++;
  }

  @override
  Future<String> call(String expression) async => '';
}

class _Meta implements WatchPageMetaProvider {
  final Future<WatchPageMeta?> Function() fetchFn;
  _Meta(this.fetchFn);
  @override
  Future<WatchPageMeta?> fetch(String videoId) => fetchFn();
}

class _CountingPoTokenProvider implements PoTokenProvider {
  int calls = 0;
  @override
  Future<String?> tokenFor(String videoId) async {
    calls++;
    return 'TOK';
  }
}

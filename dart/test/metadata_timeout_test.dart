import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kmep/kmep.dart';
import 'package:test/test.dart';

void main() {
  ExtractionOrchestrator build({
    required List<String> priority,
    required Future<http.Response> Function(http.Request req) handler,
    int totalBudgetMs = 15000,
    int rangeTimeoutMs = 4000,
    WatchPageMetaProvider? metaProvider,
    List<String> fallbackNoPoClients = const ['IOS_PRODUCER'],
  }) {
    final mock = MockClient(handler);
    return ExtractionOrchestrator(
      config: RemoteConfig(
        clientPriority: priority,
        totalBudgetMs: totalBudgetMs,
        rangeTimeoutMs: rangeTimeoutMs,
        fallbackNoPoClients: fallbackNoPoClients,
      ),
      cache: InMemoryCacheManager(),
      streamResolver: StreamResolver(
        jsRuntime: _NoopJs(),
        fetchPlayerJs: (_) async => '(function(g){})(_yt_player);',
      ),
      watchPageMetaProvider: metaProvider ?? _Meta(),
      httpClientFactory: () => mock,
    );
  }

  Map<String, dynamic> playerResponse({bool withThumbnail = true}) => {
        'playabilityStatus': {'status': 'OK'},
        'videoDetails': {
          'videoId': 'vid1',
          'title': 'Title',
          'author': 'Channel',
          'lengthSeconds': '120',
          'isLive': false,
          if (withThumbnail)
            'thumbnail': {
              'thumbnails': [
                {
                  'url': 'https://i.example/small.jpg',
                  'width': 320,
                  'height': 180
                },
                {
                  'url': 'https://i.example/max.jpg',
                  'width': 1280,
                  'height': 720
                },
                {
                  'url': 'https://i.example/mid.jpg',
                  'width': 640,
                  'height': 360
                },
              ],
            },
        },
        'streamingData': {
          'formats': [
            {
              'itag': 18,
              'url': 'https://gv.example/mux',
              'mimeType': 'video/mp4; codecs="avc1.4, mp4a.4"',
              'height': 360,
            }
          ],
        },
      };

  Map<String, dynamic> nextResponse() => {
        'contents': {
          'twoColumnWatchNextResults': {
            'results': {
              'results': {
                'contents': [
                  {
                    'videoPrimaryInfoRenderer': {
                      'thumbnail': {
                        'thumbnails': [
                          {
                            'url': 'https://i.example/next-max.jpg',
                            'width': 1920,
                            'height': 1080,
                          }
                        ],
                      },
                    },
                  },
                  {
                    'videoSecondaryInfoRenderer': {
                      'owner': {
                        'videoOwnerRenderer': {
                          'thumbnail': {
                            'thumbnails': [
                              {
                                'url': 'https://yt3.example/avatar.jpg',
                                'width': 88,
                                'height': 88,
                              }
                            ],
                          },
                        },
                      },
                    },
                  },
                ],
              },
            },
          },
        },
      };

  test('metadata thumbnailUrl/authorAvatarUrl populated for all clients',
      () async {
    for (final clientId in const [
      'ANDROID_VR',
      'VISIONOS',
      'IOS',
      'TV',
      'WEB',
    ]) {
      final orchestrator = build(
        priority: [clientId],
        handler: (req) async {
          if (req.method == 'GET') {
            return http.Response.bytes(List.filled(16, 1), 206,
                headers: {'content-type': 'video/mp4'});
          }
          if (req.url.path.endsWith('/next')) {
            return http.Response(jsonEncode(nextResponse()), 200);
          }
          return http.Response(jsonEncode(playerResponse()), 200);
        },
      );

      final bundle = await orchestrator.getPlayableStreams('vid1');
      expect(bundle.metadata['thumbnailUrl'], 'https://i.example/max.jpg',
          reason: clientId);
      expect(
          bundle.metadata['authorAvatarUrl'], 'https://yt3.example/avatar.jpg',
          reason: clientId);
      expect(bundle.thumbnailUrl, 'https://i.example/max.jpg',
          reason: clientId);
      expect(bundle.authorAvatarUrl, 'https://yt3.example/avatar.jpg',
          reason: clientId);
      orchestrator.dispose();
    }
  });

  test('thumbnail falls back to next response when player has none', () async {
    final orchestrator = build(
      priority: const ['ANDROID_VR'],
      handler: (req) async {
        if (req.method == 'GET') {
          return http.Response.bytes(List.filled(16, 1), 206);
        }
        if (req.url.path.endsWith('/next')) {
          return http.Response(jsonEncode(nextResponse()), 200);
        }
        return http.Response(
            jsonEncode(playerResponse(withThumbnail: false)), 200);
      },
    );

    final bundle = await orchestrator.getPlayableStreams('vid1');
    expect(bundle.metadata['thumbnailUrl'], 'https://i.example/next-max.jpg');
    expect(
        bundle.metadata['authorAvatarUrl'], 'https://yt3.example/avatar.jpg');
    orchestrator.dispose();
  });

  test('hard total budget returns TIMEOUT instead of hanging forever',
      () async {
    final never = Completer<http.Response>();
    final orchestrator = build(
      priority: const ['ANDROID_VR'],
      totalBudgetMs: 200,
      rangeTimeoutMs: 5000,
      handler: (req) async {
        if (req.method == 'GET') return never.future;
        return http.Response(jsonEncode(playerResponse()), 200);
      },
    );

    final sw = Stopwatch()..start();
    await expectLater(
      orchestrator.getPlayableStreams('vid1'),
      throwsA(isA<KMEPException>()
          .having((e) => e.code, 'code', KMEPErrorCode.timeout)),
    );
    sw.stop();
    expect(sw.elapsed, lessThan(const Duration(seconds: 3)));
    orchestrator.dispose();
  });

  test('TIMEOUT retries once without cache and succeeds', () async {
    var playerCalls = 0;
    final meta = _CountingMeta();
    final orchestrator = build(
      priority: const ['ANDROID_VR'],
      totalBudgetMs: 200,
      rangeTimeoutMs: 5000,
      metaProvider: meta,
      fallbackNoPoClients: const [],
      handler: (req) async {
        if (req.method == 'GET') {
          return http.Response.bytes(List.filled(16, 1), 206,
              headers: {'content-type': 'video/mp4'});
        }
        if (req.url.path.endsWith('/player')) {
          playerCalls++;
          if (playerCalls == 1) return Completer<http.Response>().future;
        }
        return http.Response(jsonEncode(playerResponse()), 200);
      },
    );

    final bundle = await orchestrator.getPlayableStreams('vid1');
    expect(bundle.videoId, 'vid1');
    expect(playerCalls, 2);
    expect(meta.calls, 2);
    orchestrator.dispose();
  });

  test('TIMEOUT is retried only once then throws', () async {
    var playerCalls = 0;
    final meta = _CountingMeta();
    final orchestrator = build(
      priority: const ['ANDROID_VR'],
      totalBudgetMs: 150,
      rangeTimeoutMs: 5000,
      metaProvider: meta,
      fallbackNoPoClients: const [],
      handler: (req) async {
        if (req.method == 'GET') {
          return http.Response.bytes(List.filled(16, 1), 206);
        }
        if (req.url.path.endsWith('/player')) playerCalls++;
        return Completer<http.Response>().future;
      },
    );

    await expectLater(
      orchestrator.getPlayableStreams('vid1'),
      throwsA(isA<KMEPException>()
          .having((e) => e.code, 'code', KMEPErrorCode.timeout)),
    );
    expect(playerCalls, 2);
    expect(meta.calls, 2);
    orchestrator.dispose();
  });

  test('all candidates dead -> NO_STREAMS error', () async {
    final orchestrator = build(
      priority: const ['ANDROID_VR'],
      handler: (req) async {
        if (req.method == 'GET') {
          return http.Response('forbidden', 403);
        }
        return http.Response(jsonEncode(playerResponse()), 200);
      },
    );

    await expectLater(
      orchestrator.getPlayableStreams('vid1'),
      throwsA(isA<KMEPException>()
          .having((e) => e.code, 'code', KMEPErrorCode.noStreams)),
    );
    orchestrator.dispose();
  });

  test('no formats from any client -> NO_STREAMS error', () async {
    final orchestrator = build(
      priority: const ['ANDROID_VR'],
      handler: (req) async {
        if (req.method == 'GET') {
          return http.Response.bytes(List.filled(16, 1), 206);
        }
        return http.Response(
          jsonEncode({
            'playabilityStatus': {'status': 'OK'},
            'videoDetails': {
              'videoId': 'vid1',
              'title': 'Title',
              'author': 'Channel',
              'lengthSeconds': '120',
              'isLive': false,
            },
            'streamingData': {},
          }),
          200,
        );
      },
    );

    await expectLater(
      orchestrator.getPlayableStreams('vid1'),
      throwsA(isA<KMEPException>()
          .having((e) => e.code, 'code', KMEPErrorCode.noStreams)),
    );
    orchestrator.dispose();
  });
}

class _NoopJs implements JsRuntime {
  @override
  Future<void> bootstrap(String script) async {}
  @override
  Future<void> bootstrapParts(List<String> parts) async {}
  @override
  Future<String> call(String expression) async => '';
}

class _Meta implements WatchPageMetaProvider {
  @override
  Future<WatchPageMeta?> fetch(String videoId) async => const WatchPageMeta(
        signatureTimestamp: 20000,
        playerJsUrl: 'https://example/base.js',
        visitorData: 'VISITOR',
      );
}

class _CountingMeta implements WatchPageMetaProvider {
  int calls = 0;

  @override
  Future<WatchPageMeta?> fetch(String videoId) async {
    calls++;
    return const WatchPageMeta(
      signatureTimestamp: 20000,
      playerJsUrl: 'https://example/base.js',
      visitorData: 'VISITOR',
    );
  }
}

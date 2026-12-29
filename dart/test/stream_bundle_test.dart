import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kmep/kmep.dart';
import 'package:test/test.dart';

void main() {
  ExtractionOrchestrator build({
    required List<String> priority,
    Map<String, dynamic> Function(String clientName)? player,
    required Future<http.Response> Function(http.Request req) range,
    int parallelClientCount = 3,
    PoTokenProvider? poTokenProvider,
    WatchPageMetaProvider? metaProvider,
    Map<String, Map<String, dynamic>> clientOverrides = const {},
    Map<String, dynamic> Function(String clientName, Map<String, dynamic> body)?
        playerWithBody,
  }) {
    final mock = MockClient((req) async {
      if (req.method == 'GET') return range(req);
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      final name = body['context']['client']['clientName'] as String;
      final payload =
          playerWithBody != null ? playerWithBody(name, body) : player!(name);
      return http.Response(
        jsonEncode(payload),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    return ExtractionOrchestrator(
      config: RemoteConfig(
        clientPriority: priority,
        parallelClientCount: parallelClientCount,
        clientOverrides: clientOverrides,
      ),
      cache: InMemoryCacheManager(),
      streamResolver: StreamResolver(
        jsRuntime: _NoopJs(),
        fetchPlayerJs: (_) async => '(function(g){})(_yt_player);',
      ),
      watchPageMetaProvider: metaProvider ?? _Meta(),
      poTokenProvider: poTokenProvider,
      httpClientFactory: () => mock,
    );
  }

  test('parallel race: best adaptive first, muxed itag18 last', () async {
    final orchestrator = build(
      priority: const ['VISIONOS', 'ANDROID_VR', 'WEB'],
      player: (name) => switch (name) {
        'VISIONOS' => _response(formats: [
            _fmt(18, 'https://gv.example/mux',
                'video/mp4; codecs="avc1.4, mp4a.4"',
                height: 360, bitrate: 500000),
          ]),
        'ANDROID_VR' => _response(adaptive: [
            _fmt(137, 'https://gv.example/v1080',
                'video/mp4; codecs="avc1.640028"',
                height: 1080, width: 1920, bitrate: 4000000),
            _fmt(
                140, 'https://gv.example/a140', 'audio/mp4; codecs="mp4a.40.2"',
                bitrate: 128000),
          ]),
        _ => _response(adaptive: [
            _fmt(136, 'https://gv.example/v720',
                'video/mp4; codecs="avc1.4d401f"',
                height: 720, width: 1280, bitrate: 2000000),
          ]),
      },
      range: (req) async => http.Response.bytes(List.filled(16, 1), 206,
          headers: {'content-type': 'video/mp4'}),
    );

    final bundle = await orchestrator.getPlayableStreams('vid1');
    expect(bundle.videoId, 'vid1');
    expect(bundle.title, 'Title');
    expect(bundle.duration, 120);
    expect(bundle.servedBy, 'ANDROID_VR');
    final pair = bundle.candidates.first;
    expect(pair.video?.height, 1080);
    expect(pair.video?.client, 'ANDROID_VR');
    expect(pair.audio?.itag, 140);
    expect(bundle.candidates.last.muxed?.client, 'VISIONOS');
    expect(bundle.candidates.last.muxed?.itag, 18);
    expect(bundle.metadata['title'], 'Title');
    expect(bundle.metadata['clients'], containsAll(['VISIONOS', 'ANDROID_VR']));
    orchestrator.dispose();
  });

  test('bundle returns 2160p, 1080p and 720p H.264 candidates in order',
      () async {
    final checkedUrls = <String>{};
    final orchestrator = build(
      priority: const ['VISIONOS'],
      player: (_) => _response(
        formats: [
          _fmt(18, 'https://gv.example/mux18',
              'video/mp4; codecs="avc1.4, mp4a.4"',
              height: 360, width: 640, bitrate: 500000),
        ],
        adaptive: [
          _fmt(401, 'https://gv.example/avc1_2160',
              'video/mp4; codecs="avc1.640033"',
              height: 2160, width: 3840, bitrate: 8000000),
          _fmt(248, 'https://gv.example/vp9_1080', 'video/webm; codecs="vp9"',
              height: 1080, width: 1920, bitrate: 4000000),
          _fmt(136, 'https://gv.example/avc1_720',
              'video/mp4; codecs="avc1.4d401f"',
              height: 720, width: 1280, bitrate: 2000000),
          _fmt(397, 'https://gv.example/avc1_480',
              'video/mp4; codecs="avc1.4d401e"',
              height: 480, width: 854, bitrate: 1000000),
          _fmt(140, 'https://gv.example/aac_140',
              'audio/mp4; codecs="mp4a.40.2"',
              bitrate: 128000),
          _fmt(251, 'https://gv.example/opus_251', 'audio/webm; codecs="opus"',
              bitrate: 160000),
        ],
      ),
      range: (req) async {
        checkedUrls.add(req.url.toString());
        return http.Response.bytes(List.filled(16, 1), 206,
            headers: {'content-type': 'video/mp4'});
      },
    );

    final bundle = await orchestrator.getPlayableStreams('vid1');
    expect(bundle.candidates, hasLength(3));
    expect(bundle.candidates[0].video?.url, 'https://gv.example/avc1_2160');
    expect(bundle.candidates[0].audio?.itag, 140);
    expect(bundle.candidates[1].video?.url, 'https://gv.example/vp9_1080');
    expect(bundle.candidates[1].audio?.itag, 140);
    expect(bundle.candidates[2].video?.url, 'https://gv.example/avc1_720');
    expect(bundle.candidates[2].audio?.itag, 140);
    for (final c in bundle.candidates) {
      for (final t in [c.muxed, c.video, c.audio]) {
        if (t != null) expect(checkedUrls, contains(t.url));
      }
    }
    final allTracks = (bundle.metadata['allTracks'] as List?) ?? const [];
    final urls = allTracks
        .whereType<Map>()
        .map((t) => t['url']?.toString() ?? '')
        .toSet();
    expect(urls, contains('https://gv.example/avc1_480'));
    expect(urls, contains('https://gv.example/mux18'));
    orchestrator.dispose();
  });

  test('bundle stops at available validated candidates when fewer than 3',
      () async {
    final orchestrator = build(
      priority: const ['VISIONOS'],
      player: (_) => _response(adaptive: [
        _fmt(248, 'https://gv.example/vp9_1080', 'video/webm; codecs="vp9"',
            height: 1080, width: 1920, bitrate: 4000000),
        _fmt(136, 'https://gv.example/avc1_720',
            'video/mp4; codecs="avc1.4d401f"',
            height: 720, width: 1280, bitrate: 2000000),
        _fmt(140, 'https://gv.example/aac_140', 'audio/mp4; codecs="mp4a.40.2"',
            bitrate: 128000),
      ]),
      range: (req) async => http.Response.bytes(List.filled(16, 1), 206,
          headers: {'content-type': 'video/mp4'}),
    );

    final bundle = await orchestrator.getPlayableStreams('vid1');
    expect(bundle.candidates, hasLength(2));
    expect(bundle.candidates[0].video?.height, 1080);
    expect(bundle.candidates[1].video?.height, 720);
    orchestrator.dispose();
  });

  test('range replacement: dead audio is replaced from another client',
      () async {
    final orchestrator = build(
      priority: const ['ANDROID_VR', 'WEB'],
      parallelClientCount: 2,
      player: (name) => switch (name) {
        'ANDROID_VR' => _response(adaptive: [
            _fmt(137, 'https://gv.example/videoA',
                'video/mp4; codecs="avc1.640028"',
                height: 1080, width: 1920, bitrate: 4000000),
            _fmt(140, 'https://gv.example/audioA403',
                'audio/mp4; codecs="mp4a.40.2"',
                bitrate: 128000),
          ]),
        _ => _response(adaptive: [
            _fmt(136, 'https://gv.example/videoB',
                'video/mp4; codecs="avc1.4d401f"',
                height: 720, width: 1280, bitrate: 1000000),
            _fmt(251, 'https://gv.example/audioB', 'audio/webm; codecs="opus"',
                bitrate: 160000),
          ]),
      },
      range: (req) async {
        if (req.url.toString().contains('audioA403')) {
          return http.Response('forbidden', 403);
        }
        expect(
          req.headers['range'],
          anyOf('bytes=0-', 'bytes=0-1048575', 'bytes=1048576-1049599'),
        );
        expect(req.headers['origin'], 'https://www.youtube.com');
        expect(req.headers['referer'], 'https://www.youtube.com/');
        expect(req.headers['x-goog-visitor-id'], 'VISITOR');
        return http.Response.bytes(List.filled(16, 1), 206,
            headers: {'content-type': 'video/mp4'});
      },
    );

    final bundle = await orchestrator.getPlayableStreams('vid1');
    final candidate = bundle.candidates.first;
    expect(candidate.video?.url, 'https://gv.example/videoA');
    expect(candidate.audio?.url, 'https://gv.example/audioB');
    expect(candidate.audio?.client, 'WEB');
    expect(bundle.servedBy, 'ANDROID_VR');
    orchestrator.dispose();
  });

  test('range rejects HTML muxed and falls back to adaptive pair', () async {
    final orchestrator = build(
      priority: const ['ANDROID_VR'],
      player: (_) => _response(
        formats: [
          _fmt(18, 'https://gv.example/htmlMux',
              'video/mp4; codecs="avc1.4, mp4a.4"',
              height: 360, bitrate: 500000),
        ],
        adaptive: [
          _fmt(137, 'https://gv.example/video',
              'video/mp4; codecs="avc1.640028"',
              height: 1080, width: 1920, bitrate: 4000000),
          _fmt(140, 'https://gv.example/audio', 'audio/mp4; codecs="mp4a.40.2"',
              bitrate: 128000),
        ],
      ),
      range: (req) async {
        if (req.url.toString().contains('htmlMux')) {
          return http.Response('<html><body>consent</body></html>', 200,
              headers: {'content-type': 'text/html'});
        }
        return http.Response.bytes(List.filled(16, 1), 206,
            headers: {'content-type': 'video/mp4'});
      },
    );

    final bundle = await orchestrator.getPlayableStreams('vid1');
    expect(
        bundle.candidates
            .every((c) => c.muxed?.url != 'https://gv.example/htmlMux'),
        isTrue);
    expect(bundle.candidates.first.video?.height, 1080);
    expect(bundle.candidates.first.audio?.itag, 140);
    orchestrator.dispose();
  });

  test('live HLS is not mixed with DASH tracks', () async {
    final orchestrator = build(
      priority: const ['ANDROID_VR'],
      player: (_) => {
        'playabilityStatus': {'status': 'OK'},
        'videoDetails': {
          'videoId': 'vid1',
          'title': 'Live',
          'author': 'Ch',
          'isLive': true,
          'lengthSeconds': '0',
          'thumbnail': {'thumbnails': []},
        },
        'streamingData': {
          'hlsManifestUrl': 'https://gv.example/live.m3u8',
          'adaptiveFormats': [
            _fmt(137, 'https://gv.example/video',
                'video/mp4; codecs="avc1.640028"',
                height: 1080),
            _fmt(140, 'https://gv.example/audio',
                'audio/mp4; codecs="mp4a.40.2"',
                bitrate: 128000),
          ],
        },
      },
      range: (req) async => http.Response.bytes(List.filled(16, 1), 206,
          headers: {'content-type': 'application/vnd.apple.mpegurl'}),
    );

    final bundle = await orchestrator.getPlayableStreams('vid1');
    expect(bundle.isLive, isTrue);
    expect(bundle.candidates, hasLength(1));
    expect(bundle.candidates.single.muxed?.url, 'https://gv.example/live.m3u8');
    expect(bundle.candidates.single.video, isNull);
    orchestrator.dispose();
  });

  test('mid-file Range probe rejects ANDROID_VR-like stream dying after 1 MiB',
      () async {
    final ranges = <String>[];
    final orchestrator = build(
      priority: const ['ANDROID_VR'],
      player: (_) => {
        'playabilityStatus': {'status': 'OK'},
        'videoDetails': {
          'videoId': 'vid1',
          'title': 'Title',
          'author': 'Channel',
          'lengthSeconds': '120',
          'isLive': false,
        },
        'streamingData': {
          'formats': [
            {
              'itag': 18,
              'url': 'https://gv.example/androidvr',
              'mimeType': 'video/mp4; codecs="avc1.4, mp4a.4"',
              'height': 360,
              'contentLength': '5000000',
            }
          ],
        },
      },
      range: (req) async {
        final range = req.headers['range'] ?? '';
        ranges.add(range);
        if (range == 'bytes=1048576-1049599') {
          return http.Response('forbidden', 403);
        }
        return http.Response.bytes(List.filled(16, 1), 206,
            headers: {'content-type': 'video/mp4'});
      },
    );

    await expectLater(
      orchestrator.getPlayableStreams('vid1'),
      throwsA(isA<KMEPException>()
          .having((e) => e.code, 'code', KMEPErrorCode.noStreams)),
    );
    expect(
        ranges,
        containsAll([
          'bytes=0-1048575',
          'bytes=1048576-1049599',
        ]));
    orchestrator.dispose();
  });

  test('large stream must pass both 1 MiB and second MiB Range probes',
      () async {
    final ranges = <String>[];
    final orchestrator = build(
      priority: const ['VISIONOS'],
      player: (_) => {
        'playabilityStatus': {'status': 'OK'},
        'videoDetails': {
          'videoId': 'vid1',
          'title': 'Title',
          'author': 'Channel',
          'lengthSeconds': '120',
          'isLive': false,
        },
        'streamingData': {
          'formats': [
            {
              'itag': 18,
              'url': 'https://gv.example/visionos',
              'mimeType': 'video/mp4; codecs="avc1.4, mp4a.4"',
              'height': 360,
              'contentLength': '5000000',
            }
          ],
        },
      },
      range: (req) async {
        ranges.add(req.headers['range'] ?? '');
        return http.Response.bytes(List.filled(16, 1), 206,
            headers: {'content-type': 'video/mp4'});
      },
    );

    final bundle = await orchestrator.getPlayableStreams('vid1');
    expect(bundle.servedBy, 'VISIONOS');
    expect(ranges, [
      'bytes=0-',
      'bytes=0-1048575',
      'bytes=1048576-1049599',
    ]);
    orchestrator.dispose();
  });

  test('VISIONOS bot-check falls back to IOS with PO token', () async {
    final tokenProvider = _TokenProvider('BG_TOKEN');
    final orchestrator = build(
      priority: const ['VISIONOS', 'WEB', 'IOS'],
      parallelClientCount: 2,
      poTokenProvider: tokenProvider,
      player: (name) {
        if (name == 'VISIONOS') {
          return {
            'playabilityStatus': {
              'status': 'LOGIN_REQUIRED',
              'reason': 'Sign in to confirm you are not a bot',
            },
          };
        }
        if (name == 'IOS') {
          return {
            'playabilityStatus': {'status': 'OK'},
            'videoDetails': {
              'videoId': 'vid1',
              'title': 'Title',
              'author': 'Channel',
              'lengthSeconds': '120',
              'isLive': false,
            },
            'streamingData': {
              'formats': [
                {
                  'itag': 18,
                  'url': 'https://gv.example/ios',
                  'mimeType': 'video/mp4; codecs="avc1.4, mp4a.4"',
                  'height': 360,
                  'contentLength': '12345',
                }
              ],
            },
          };
        }
        return {
          'playabilityStatus': {'status': 'OK'},
          'videoDetails': {
            'videoId': 'vid1',
            'title': 'Title',
            'author': 'Channel',
            'lengthSeconds': '120',
            'isLive': false,
          },
          'streamingData': {},
        };
      },
      range: (req) async => http.Response.bytes(List.filled(16, 1), 206,
          headers: {'content-type': 'video/mp4'}),
    );

    final bundle =
        await orchestrator.getPlayableStreams('vid1', validateRange: true);
    expect(bundle.servedBy, 'IOS');
    expect(bundle.candidates.first.muxed?.url, 'https://gv.example/ios');
    expect(tokenProvider.calls, greaterThanOrEqualTo(1));
    orchestrator.dispose();
  });

  test('dead VISIONOS direct links fall back to HLS master from same response',
      () async {
    final orchestrator = build(
      priority: const ['VISIONOS'],
      playerWithBody: (name, body) {
        if (name != 'VISIONOS') return _response();
        return _response(
          adaptive: [
            _fmt(137, 'https://gv.example/visionos-direct-video',
                'video/mp4; codecs="avc1.640028"',
                height: 1080, width: 1920, bitrate: 4000000),
            _fmt(140, 'https://gv.example/visionos-direct-audio',
                'audio/mp4; codecs="mp4a.40.2"',
                bitrate: 128000),
          ],
          hlsManifestUrl: 'https://gv.example/visionos-master.m3u8',
        );
      },
      range: (req) async {
        final url = req.url.toString();
        if (url.contains('visionos-master.m3u8')) {
          return http.Response('#EXTM3U\n', 206, headers: {
            'content-type': 'application/vnd.apple.mpegurl',
            'content-range': 'bytes 0-6/7',
          });
        }
        if (url.contains('visionos-direct')) {
          return http.Response('forbidden', 403);
        }
        return http.Response.bytes([1], 206,
            headers: {'content-type': 'video/mp4'});
      },
    );

    final bundle = await orchestrator.getPlayableStreams('vid1');
    expect(bundle.servedBy, 'VISIONOS');
    expect(bundle.candidates, isNotEmpty);
    final first = bundle.candidates.first;
    expect(first.muxed?.url, 'https://gv.example/visionos-master.m3u8');
    expect(first.muxed?.mimeType.toLowerCase(), contains('mpegurl'));
    expect(
      bundle.candidates.any((c) =>
          (c.muxed?.url ?? '').contains('visionos-direct') ||
          (c.video?.url ?? '').contains('visionos-direct') ||
          (c.audio?.url ?? '').contains('visionos-direct')),
      isFalse,
    );
    final allTracks = (bundle.metadata['allTracks'] as List?) ?? const [];
    expect(
      allTracks.toString().contains('visionos-direct'),
      isFalse,
    );
    orchestrator.dispose();
  });

  test('dead HLS -> IOS_PRODUCER fallback without retrying VISIONOS', () async {
    var visionosPlayers = 0;
    var iosProducers = 0;
    var metaCalls = 0;
    final orchestrator = build(
      priority: const ['VISIONOS', 'IOS_PRODUCER'],
      parallelClientCount: 2,
      metaProvider: _VisitingMeta(() {
        metaCalls++;
        return 'VISITOR';
      }),
      playerWithBody: (name, body) {
        if (name == 'VISIONOS') {
          if (body.containsKey('contentCheckOk')) visionosPlayers++;
          return _response(
            adaptive: [
              _fmt(137, 'https://gv.example/visionos-direct-dead',
                  'video/mp4; codecs="avc1.640028"',
                  height: 1080, width: 1920, bitrate: 4000000),
              _fmt(140, 'https://gv.example/visionos-audio-dead',
                  'audio/mp4; codecs="mp4a.40.2"',
                  bitrate: 128000),
            ],
            hlsManifestUrl: 'https://gv.example/visionos-hls-dead.m3u8',
          );
        }
        if (name == 'IOS_PRODUCER') {
          if (body.containsKey('contentCheckOk')) iosProducers++;
          return _response(formats: [
            _fmt(18, 'https://gv.example/ios-producer-mux',
                'video/mp4; codecs="avc1.4, mp4a.4"',
                height: 360, bitrate: 500000),
          ]);
        }
        return _response();
      },
      range: (req) async {
        final url = req.url.toString();
        if (url.contains('dead')) {
          return http.Response('forbidden', 403);
        }
        if (url.contains('ios-producer-mux')) {
          return http.Response.bytes([1, 2, 3], 206,
              headers: {
                'content-type': 'video/mp4',
                'content-range': 'bytes 0-2/3',
              });
        }
        return http.Response.bytes([1], 206,
            headers: {'content-type': 'video/mp4'});
      },
    );

    final bundle = await orchestrator.getPlayableStreams('vid1');
    expect(bundle.servedBy, 'IOS_PRODUCER');
    expect(bundle.candidates.first.muxed?.url,
        'https://gv.example/ios-producer-mux');
    expect(visionosPlayers, 1);
    expect(iosProducers, 1);
    expect(metaCalls, 1);
    orchestrator.dispose();
  });

  test('IOS_PRODUCER second client works without PO token', () async {
    final tokenProvider = _TokenProvider('BG_TOKEN');
    final orchestrator = build(
      priority: const ['VISIONOS', 'IOS_PRODUCER'],
      parallelClientCount: 2,
      poTokenProvider: tokenProvider,
      playerWithBody: (name, body) {
        if (name == 'VISIONOS') return _response();
        if (name == 'IOS_PRODUCER') {
          return _response(formats: [
            _fmt(18, 'https://gv.example/ios-producer',
                'video/mp4; codecs="avc1.4, mp4a.4"',
                height: 360, bitrate: 500000),
          ]);
        }
        return _response();
      },
      range: (req) async => http.Response.bytes([1, 2, 3], 206,
          headers: {
            'content-type': 'video/mp4',
            'content-range': 'bytes 0-2/3',
          }),
    );

    final bundle = await orchestrator.getPlayableStreams('vid1');
    expect(bundle.servedBy, 'IOS_PRODUCER');
    expect(
        bundle.candidates.first.muxed?.url, 'https://gv.example/ios-producer');
    expect(tokenProvider.calls, 0);
    orchestrator.dispose();
  });

  test('HTTP 200 without Accept-Ranges marks stream suspicious and ranks lower',
      () async {
    final orchestrator = build(
      priority: const ['VISIONOS'],
      player: (_) => _response(formats: [
        _fmt(22, 'https://gv.example/suspicious',
            'video/mp4; codecs="avc1.640028, mp4a.40.2"',
            height: 1080, width: 1920, bitrate: 4000000),
        _fmt(18, 'https://gv.example/clean',
            'video/mp4; codecs="avc1.4, mp4a.4"',
            height: 720, width: 1280, bitrate: 2000000),
      ]),
      range: (req) async {
        final range = req.headers['range'] ?? '';
        if (req.url.toString().contains('suspicious')) {
          return http.Response.bytes(List.filled(16, 1), 200,
              headers: {'content-type': 'video/mp4'});
        }
        if (range == 'bytes=0-') {
          return http.Response.bytes(List.filled(16, 1), 206, headers: {
            'content-type': 'video/mp4',
            'accept-ranges': 'bytes',
            'content-range': 'bytes 0-4999999/5000000',
          });
        }
        final startEnd = range.replaceFirst('bytes=', '').split('-');
        final start = int.parse(startEnd[0]);
        final end = int.parse(startEnd[1]);
        return http.Response.bytes(List.filled(16, 1), 206, headers: {
          'content-type': 'video/mp4',
          'accept-ranges': 'bytes',
          'content-range': 'bytes $start-$end/5000000',
          'content-length': '${end - start + 1}',
        });
      },
    );

    final bundle = await orchestrator.getPlayableStreams('vid1');
    final first = bundle.candidates.first;
    expect(first.muxed?.url, 'https://gv.example/clean');
    expect(first.muxed?.suspicious, isFalse);
    for (final c in bundle.candidates.skip(1)) {
      expect(c.muxed?.url, 'https://gv.example/suspicious');
      expect(c.muxed?.suspicious, isTrue);
    }
    orchestrator.dispose();
  });

  test('VISIONOS bytes=0- 403 is rejected even when bounded Range returns 206',
      () async {
    final ranges = <String>[];
    final orchestrator = build(
      priority: const ['VISIONOS'],
      player: (_) => _response(formats: [
        _fmt(18, 'https://gv.example/open-dead',
            'video/mp4; codecs="avc1.4, mp4a.4"',
            height: 360, bitrate: 500000),
      ]),
      range: (req) async {
        final range = req.headers['range'] ?? '';
        ranges.add(range);
        if (range == 'bytes=0-') {
          return http.Response('forbidden', 403);
        }
        final startEnd = range.replaceFirst('bytes=', '').split('-');
        final start = int.parse(startEnd[0]);
        final end = int.parse(startEnd[1]);
        return http.Response.bytes(List.filled(16, 1), 206, headers: {
          'content-type': 'video/mp4',
          'accept-ranges': 'bytes',
          'content-range': 'bytes $start-$end/5000000',
          'content-length': '${end - start + 1}',
        });
      },
    );

    await expectLater(
      orchestrator.getPlayableStreams('vid1'),
      throwsA(isA<KMEPException>()
          .having((e) => e.code, 'code', KMEPErrorCode.noStreams)),
    );
    expect(ranges, contains('bytes=0-'));
    orchestrator.dispose();
  });

  test('VISIONOS 403 on bytes=0- rotates visitorData and recovers itself',
      () async {
    var metaFetches = 0;
    final visionosVisitors = <String?>[];
    final orchestrator = build(
      priority: const ['VISIONOS'],
      metaProvider: _VisitingMeta(() {
        metaFetches++;
        return metaFetches == 1 ? 'VISITOR_OLD' : 'VISITOR_NEW';
      }),
      playerWithBody: (name, body) {
        if (name != 'VISIONOS') return _response();
        final visitor = body['context']['client']['visitorData'] as String?;
        visionosVisitors.add(visitor);
        if (visitor == 'VISITOR_NEW') {
          return _response(formats: [
            _fmt(18, 'https://gv.example/visionos-new',
                'video/mp4; codecs="avc1.4, mp4a.4"',
                height: 360, bitrate: 500000),
          ]);
        }
        return _response(formats: [
          _fmt(18, 'https://gv.example/visionos-old',
              'video/mp4; codecs="avc1.4, mp4a.4"',
              height: 360, bitrate: 500000),
        ]);
      },
      range: (req) async {
        if (req.headers['range'] == 'bytes=0-' &&
            req.url.toString().contains('visionos-old')) {
          return http.Response('forbidden', 403);
        }
        final range = req.headers['range'] ?? '';
        if (range == 'bytes=0-') {
          return http.Response.bytes(List.filled(16, 1), 206, headers: {
            'content-type': 'video/mp4',
            'accept-ranges': 'bytes',
            'content-range': 'bytes 0-4999999/5000000',
          });
        }
        final startEnd = range.replaceFirst('bytes=', '').split('-');
        final start = int.parse(startEnd[0]);
        final end = int.parse(startEnd[1]);
        return http.Response.bytes(List.filled(16, 1), 206, headers: {
          'content-type': 'video/mp4',
          'accept-ranges': 'bytes',
          'content-range': 'bytes $start-$end/5000000',
          'content-length': '${end - start + 1}',
        });
      },
    );

    final bundle = await orchestrator.getPlayableStreams('vid1');
    expect(bundle.servedBy, 'VISIONOS');
    expect(
        bundle.candidates.first.muxed?.url, 'https://gv.example/visionos-new');
    expect(metaFetches, greaterThanOrEqualTo(2));
    expect(visionosVisitors.first, 'VISITOR_OLD');
    expect(visionosVisitors, contains('VISITOR_NEW'));
    orchestrator.dispose();
  });

  test(
      'suspicious stream is still returned but flagged when it is the only one',
      () async {
    final orchestrator = build(
      priority: const ['VISIONOS'],
      player: (_) => _response(formats: [
        _fmt(18, 'https://gv.example/only200',
            'video/mp4; codecs="avc1.4, mp4a.4"',
            height: 360, bitrate: 500000),
      ]),
      range: (req) async => http.Response.bytes(List.filled(16, 1), 200,
          headers: {'content-type': 'video/mp4'}),
    );

    final bundle = await orchestrator.getPlayableStreams('vid1');
    expect(bundle.candidates.first.muxed?.url, 'https://gv.example/only200');
    expect(bundle.candidates.first.muxed?.suspicious, isTrue);
    orchestrator.dispose();
  });

  test('all clients age-gated propagates AGE instead of NO_STREAMS', () async {
    final orchestrator = build(
      priority: const ['VISIONOS', 'IOS_PRODUCER'],
      player: (_) => {
        'playabilityStatus': {
          'status': 'LOGIN_REQUIRED',
          'reason': 'Войдите в свой аккаунт',
          'desktopLegacyAgeGateReason': 1,
        },
      },
      range: (req) async => http.Response('forbidden', 403),
    );

    await expectLater(
      orchestrator.getPlayableStreams('vid1'),
      throwsA(isA<KMEPException>()
          .having((e) => e.code, 'code', KMEPErrorCode.age)
          .having((e) => e.message, 'message', contains('age'))),
    );
    orchestrator.dispose();
  });

  test('bundle metadata carries isShortsEligible/isFamilySafe from watch meta',
      () async {
    final orchestrator = build(
      priority: const ['VISIONOS'],
      player: (_) => _response(
        formats: [
          _fmt(18, 'https://gv.example/mux18',
              'video/mp4; codecs="avc1.4, mp4a.4"',
              height: 360),
        ],
      ),
      metaProvider: _ShortsMeta(),
      range: (req) async => http.Response.bytes(List.filled(16, 1), 206,
          headers: {'content-type': 'video/mp4'}),
    );
    final bundle = await orchestrator.getPlayableStreams('vid1');
    expect(bundle.isShortsEligible, isTrue);
    expect(bundle.isFamilySafe, isTrue);
    expect(bundle.metadata['isShortsEligible'], isTrue);
    expect(bundle.metadata['isFamilySafe'], isTrue);
    orchestrator.dispose();
  });

  test('age-restricted watch metadata stops extraction with AGE', () async {
    final orchestrator = build(
      priority: const ['VISIONOS'],
      player: (_) => _response(),
      metaProvider: _AgeMeta(),
      range: (req) async => http.Response('forbidden', 403),
    );
    await expectLater(
      orchestrator.getPlayableStreams('vid1'),
      throwsA(isA<KMEPException>()
          .having((e) => e.code, 'code', KMEPErrorCode.age)),
    );
    orchestrator.dispose();
  });

  test('bot-check/missing microformat keeps isShortsEligible unknown (null)',
      () async {
    final orchestrator = build(
      priority: const ['VISIONOS'],
      player: (_) => _response(
        formats: [
          _fmt(18, 'https://gv.example/mux18',
              'video/mp4; codecs="avc1.4, mp4a.4"',
              height: 360),
        ],
      ),
      metaProvider: _UnknownFlagsMeta(),
      range: (req) async => http.Response.bytes(List.filled(16, 1), 206,
          headers: {'content-type': 'video/mp4'}),
    );
    final bundle = await orchestrator.getPlayableStreams('vid1');
    expect(bundle.isShortsEligible, isNull);
    expect(bundle.isFamilySafe, isNull);
    expect(bundle.metadata['isShortsEligible'], isNull);
    expect(bundle.metadata['isFamilySafe'], isNull);
    orchestrator.dispose();
  });
}

Map<String, dynamic> _response({
  List<Map<String, dynamic>> formats = const [],
  List<Map<String, dynamic>> adaptive = const [],
  String? hlsManifestUrl,
}) =>
    {
      'playabilityStatus': {'status': 'OK'},
      'videoDetails': {
        'videoId': 'vid1',
        'title': 'Title',
        'author': 'Channel',
        'lengthSeconds': '120',
        'isLive': false,
        'thumbnail': {'thumbnails': []},
      },
      'streamingData': {
        if (formats.isNotEmpty) 'formats': formats,
        if (adaptive.isNotEmpty) 'adaptiveFormats': adaptive,
        if (hlsManifestUrl != null) 'hlsManifestUrl': hlsManifestUrl,
      },
    };

Map<String, dynamic> _fmt(
  int itag,
  String url,
  String mimeType, {
  int? bitrate,
  int? width,
  int? height,
}) =>
    {
      'itag': itag,
      'url': url,
      'mimeType': mimeType,
      if (bitrate != null) 'bitrate': bitrate,
      if (width != null) 'width': width,
      if (height != null) 'height': height,
      'contentLength': '12345',
    };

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

class _VisitingMeta implements WatchPageMetaProvider {
  final String Function() nextVisitor;
  _VisitingMeta(this.nextVisitor);

  @override
  Future<WatchPageMeta?> fetch(String videoId) async => WatchPageMeta(
        signatureTimestamp: 20000,
        playerJsUrl: 'https://example/base.js',
        visitorData: nextVisitor(),
      );
}

class _TokenProvider implements PoTokenProvider {
  final String token;
  int calls = 0;
  _TokenProvider(this.token);
  @override
  Future<String?> tokenFor(String videoId) async {
    calls++;
    return token;
  }
}

class _ShortsMeta implements WatchPageMetaProvider {
  @override
  Future<WatchPageMeta?> fetch(String videoId) async => const WatchPageMeta(
        signatureTimestamp: 20000,
        playerJsUrl: 'https://example/base.js',
        visitorData: 'VISITOR',
        isShortsEligible: true,
        isFamilySafe: true,
      );
}

class _AgeMeta implements WatchPageMetaProvider {
  @override
  Future<WatchPageMeta?> fetch(String videoId) async => const WatchPageMeta(
        signatureTimestamp: 20000,
        playerJsUrl: 'https://example/base.js',
        visitorData: 'VISITOR',
        isFamilySafe: false,
        isAgeRestricted: true,
      );
}

class _UnknownFlagsMeta implements WatchPageMetaProvider {
  @override
  Future<WatchPageMeta?> fetch(String videoId) async => const WatchPageMeta(
        signatureTimestamp: 20000,
        playerJsUrl: 'https://example/base.js',
        visitorData: 'VISITOR',
      );
}

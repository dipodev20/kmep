import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kmep/kmep.dart';
import 'package:test/test.dart';

void main() {
  ExtractionOrchestrator build({
    required List<String> priority,
    required Map<String, dynamic> Function(String clientName) player,
    required Future<http.Response> Function(http.Request req) range,
    int parallelClientCount = 3,
    PoTokenProvider? poTokenProvider,
  }) {
    final mock = MockClient((req) async {
      if (req.method == 'GET') return range(req);
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      final name = body['context']['client']['clientName'] as String;
      return http.Response(
        jsonEncode(player(name)),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    return ExtractionOrchestrator(
      config: RemoteConfig(
        clientPriority: priority,
        parallelClientCount: parallelClientCount,
      ),
      cache: InMemoryCacheManager(),
      streamResolver: StreamResolver(
        jsRuntime: _NoopJs(),
        fetchPlayerJs: (_) async => '(function(g){})(_yt_player);',
      ),
      watchPageMetaProvider: _Meta(),
      poTokenProvider: poTokenProvider,
      httpClientFactory: () => mock,
    );
  }

  test('parallel race: muxed first, best video+audio second', () async {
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
    expect(bundle.servedBy, 'VISIONOS');
    expect(bundle.candidates.first.muxed?.client, 'VISIONOS');
    final pair = bundle.candidates[1];
    expect(pair.video?.height, 1080);
    expect(pair.video?.client, 'ANDROID_VR');
    expect(pair.audio?.itag, 140);
    expect(bundle.metadata['title'], 'Title');
    expect(bundle.metadata['clients'], containsAll(['VISIONOS', 'ANDROID_VR']));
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
        expect(req.headers['range'], 'bytes=0-1048575');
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
}

Map<String, dynamic> _response({
  List<Map<String, dynamic>> formats = const [],
  List<Map<String, dynamic>> adaptive = const [],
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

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

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:kmep/kmep.dart';
import 'package:kmep/src/search/search_client.dart';

void main() {
  group('lengthToSeconds', () {
    test('parses mm:ss', () => expect(lengthToSeconds('12:34'), 754));
    test('parses h:mm:ss', () => expect(lengthToSeconds('1:02:03'), 3723));
    test('rejects garbage shape', () => expect(lengthToSeconds('1:2:3:4'), 0));
  });

  group('viewsFromText', () {
    test('strips non-digits',
        () => expect(viewsFromText('1,234,567 views'), 1234567));
    test('empty on no digits', () => expect(viewsFromText('no views yet'), 0));
  });

  group('parseSearchResults', () {
    test('collects videoRenderer nodes and dedupes by id', () {
      final response = {
        'contents': {
          'items': [
            {
              'videoRenderer': {
                'videoId': 'abc123',
                'title': {
                  'runs': [
                    {'text': 'A great video'}
                  ]
                },
                'ownerText': {
                  'runs': [
                    {'text': 'Some Channel'}
                  ]
                },
                'lengthText': {'simpleText': '3:21'},
                'viewCountText': {'simpleText': '4,321 views'},
                'thumbnail': {
                  'thumbnails': [
                    {'url': '//i.ytimg.com/vi/abc123/small.jpg'},
                    {'url': '//i.ytimg.com/vi/abc123/large.jpg'},
                  ],
                },
                'channelThumbnailSupportedRenderers': {
                  'channelThumbnailWithLinkRenderer': {
                    'thumbnail': {
                      'thumbnails': [
                        {'url': '//yt3.ggpht.com/channel-avatar=s88'},
                      ],
                    },
                  },
                },
              },
            },
            // Duplicate of the same video via a different renderer shape —
            // should not produce a second entry.
            {
              'gridVideoRenderer': {'videoId': 'abc123', 'title': {}},
            },
          ],
        },
      };

      final results = parseSearchResults(response);
      expect(results, hasLength(1));
      final r = results.single;
      expect(r.videoId, 'abc123');
      expect(r.title, 'A great video');
      expect(r.channelName, 'Some Channel');
      expect(r.durationSeconds, 201);
      expect(r.viewCount, 4321);
      expect(r.thumbnailUrl, 'https://i.ytimg.com/vi/abc123/large.jpg');
      expect(r.channelAvatar, 'https://yt3.ggpht.com/channel-avatar=s88');
    });

    test('берёт аватар из avatar.decoratedAvatarViewModel', () {
      final response = {
        'videoRenderer': {
          'videoId': 'av1',
          'title': {'simpleText': 't'},
          'avatar': {
            'decoratedAvatarViewModel': {
              'avatar': {
                'avatarViewModel': {
                  'image': {
                    'sources': [
                      {'url': 'http://yt3.ggpht.com/avatar=s88'}
                    ],
                  },
                },
              },
            },
          },
        },
      };
      final results = parseSearchResults(response);
      expect(results.single.channelAvatar, 'https://yt3.ggpht.com/avatar=s88');
    });

    test('skips renderers with no videoId', () {
      final response = {
        'videoRenderer': {'title': 'no id here'},
      };
      expect(parseSearchResults(response), isEmpty);
    });

    test('extracts continuation token and estimated result count', () {
      final response = {
        'estimatedResults': '123456',
        'contents': {
          'twoColumnSearchResultsRenderer': {
            'primaryContents': {
              'sectionListRenderer': {
                'contents': [
                  {
                    'itemSectionRenderer': {
                      'contents': [
                        {
                          'videoRenderer': {
                            'videoId': 'vid1',
                            'title': {'simpleText': 'First'},
                          },
                        },
                      ],
                    },
                  },
                  {
                    'continuationItemRenderer': {
                      'continuationEndpoint': {
                        'continuationCommand': {'token': 'NEXT_PAGE_TOKEN'},
                      },
                    },
                  },
                ],
              },
            },
          },
        },
        'header': {
          'searchHeaderRenderer': {
            'chipBar': {
              'chipCloudRenderer': {
                'chips': [
                  {
                    'chipCloudChipRenderer': {
                      'navigationEndpoint': {
                        'continuationCommand': {'token': 'CHIP_TOKEN'},
                      },
                    },
                  },
                ],
              },
            },
          },
        },
      };

      final page = parseSearchResultPage(response);
      expect(page.results.map((r) => r.videoId), ['vid1']);
      expect(page.continuation, 'NEXT_PAGE_TOKEN');
      expect(page.estimatedResults, 123456);
    });

    test('returns null continuation when there is no next page', () {
      final response = {
        'videoRenderer': {
          'videoId': 'only',
          'title': {'simpleText': 'x'}
        },
      };
      final page = parseSearchResultPage(response);
      expect(page.results, hasLength(1));
      expect(page.continuation, isNull);
      expect(page.estimatedResults, isNull);
    });
  });

  group('SearchClient requests', () {
    test('sends hl/gl context and continuation token', () async {
      final bodies = <Map<String, dynamic>>[];
      final mock = MockClient((req) async {
        bodies.add(jsonDecode(req.body) as Map<String, dynamic>);
        return http.Response(
          jsonEncode({
            'videoRenderer': {
              'videoId': 'v1',
              'title': {'simpleText': 'One'},
            },
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final client = SearchClient(hl: 'ru', gl: 'RU', httpClient: mock);
      final first = await client.search('music');
      expect(first.results.single.videoId, 'v1');
      final next = await client.search('music', continuation: 'TOKEN');
      expect(next.results, hasLength(1));

      final ctx = bodies[0]['context']['client'] as Map;
      expect(ctx['hl'], 'ru');
      expect(ctx['gl'], 'RU');
      expect(bodies[0]['query'], 'music');

      expect(bodies[1]['continuation'], 'TOKEN');
      expect(bodies[1].containsKey('query'), isFalse);
      expect((bodies[1]['context']['client'] as Map)['gl'], 'RU');
    });

    test('sends different gl for US region', () async {
      Map<String, dynamic>? body;
      final mock = MockClient((req) async {
        body = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response('{}', 200,
            headers: {'content-type': 'application/json'});
      });
      final client = SearchClient(hl: 'en', gl: 'US', httpClient: mock);
      await client.search('music');
      expect((body!['context']['client'] as Map)['hl'], 'en');
      expect((body!['context']['client'] as Map)['gl'], 'US');
    });
  });

  group('CachedWatchPageMetaProvider', () {
    test('only calls the inner provider once within the TTL', () async {
      var calls = 0;
      final inner = _FakeMetaProvider(() {
        calls++;
        return const WatchPageMeta(signatureTimestamp: 1);
      });
      final cached =
          CachedWatchPageMetaProvider(inner, ttl: const Duration(minutes: 5));

      await cached.fetch('vid1');
      await cached.fetch('vid1');
      await cached.fetch('vid1');
      expect(calls, 1);

      // A different video is a cache miss.
      await cached.fetch('vid2');
      expect(calls, 2);
    });

    test('clear() forces a re-fetch', () async {
      var calls = 0;
      final inner = _FakeMetaProvider(() {
        calls++;
        return const WatchPageMeta(signatureTimestamp: 1);
      });
      final cached = CachedWatchPageMetaProvider(inner);

      await cached.fetch('vid1');
      cached.clear();
      await cached.fetch('vid1');
      expect(calls, 2);
    });
  });

  streamSearchTests();
}

class _FakeMetaProvider implements WatchPageMetaProvider {
  final WatchPageMeta? Function() _build;
  _FakeMetaProvider(this._build);

  @override
  Future<WatchPageMeta?> fetch(String videoId) async => _build();
}

// Appended stream regression tests.
void streamSearchTests() {
  group('stream search classification', () {
    test('live badge + viewer count, recorded marker, regular video', () {
      final response = {
        'contents': {
          'items': [
            {
              'videoRenderer': {
                'videoId': 'live1',
                'title': {
                  'runs': [
                    {'text': 'News'}
                  ]
                },
                'ownerText': {
                  'runs': [
                    {'text': 'Channel'}
                  ]
                },
                'badges': [
                  {
                    'metadataBadgeRenderer': {
                      'style': 'BADGE_STYLE_TYPE_LIVE_NOW',
                      'icon': {'iconType': 'LIVE'},
                    },
                  },
                ],
                'viewCountText': {'simpleText': '765 зрителей'},
              },
            },
            {
              'videoRenderer': {
                'videoId': 'rec1',
                'title': {
                  'runs': [
                    {'text': 'Past stream'}
                  ]
                },
                'publishedTimeText': {
                  'simpleText': 'Трансляция закончилась 2 часа назад',
                },
                'lengthText': {'simpleText': '11:02:30'},
                'viewCountText': {'simpleText': '53 163 просмотра'},
              },
            },
            {
              'videoRenderer': {
                'videoId': 'vid1',
                'title': {
                  'runs': [
                    {'text': 'Regular'}
                  ]
                },
                'publishedTimeText': {'simpleText': '1 месяц назад'},
                'lengthText': {'simpleText': '0:30'},
                'viewCountText': {'simpleText': '80 203 просмотра'},
              },
            },
          ],
        },
      };
      final items = parseSearchResults(response);
      expect(items[0].isLive, isTrue);
      expect(items[0].liveViewerCount, 765);
      expect(items[0].isStreamRecording, isFalse);
      expect(items[0].durationSeconds, 0);
      expect(items[1].isLive, isFalse);
      expect(items[1].isStreamRecording, isTrue);
      expect(items[1].durationSeconds, 39750);
      expect(items[2].isLive, isFalse);
      expect(items[2].isStreamRecording, isFalse);
    });

    test('parseCountFromText handles multipliers', () {
      expect(parseCountFromText('4,7 тыс. зрителей'), 4700);
      expect(parseCountFromText('1.2M views'), 1200000);
      expect(parseCountFromText('4,321 views'), 4321);
    });

    test('SearchClient sends params filter and keeps it on continuation',
        () async {
      final bodies = <Map<String, dynamic>>[];
      final mock = MockClient((req) async {
        bodies.add(jsonDecode(req.body) as Map<String, dynamic>);
        return http.Response('{}', 200,
            headers: {'content-type': 'application/json'});
      });
      final client = SearchClient(hl: 'ru', gl: 'RU', httpClient: mock);
      await client.search('прямой эфир', params: kLiveSearchParams);
      expect(bodies[0]['params'], kLiveSearchParams);
      expect((bodies[0]['context']['client'] as Map)['hl'], 'ru');
      expect((bodies[0]['context']['client'] as Map)['gl'], 'RU');
    });
  });
}

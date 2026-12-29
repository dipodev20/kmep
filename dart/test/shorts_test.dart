// KMEP — a from-scratch YouTube extraction library for Dart.
// Copyright (C) 2026 dipodev20
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kmep/kmep.dart';
import 'package:kmep/src/search/search_client.dart';
import 'package:test/test.dart';

Map<String, dynamic> _loadJson(String name) =>
    jsonDecode(File('test/fixtures/$name').readAsStringSync())
        as Map<String, dynamic>;

void main() {
  group('Shorts fixtures (trimmed live InnerTube responses)', () {
    test('shorts-only search RU/US fixtures have lockups and continuation', () {
      for (final name in ['shorts_search_ru.json', 'shorts_search_us.json']) {
        final resp = _loadJson(name);
        final sections = resp['contents']['twoColumnSearchResultsRenderer']
            ['primaryContents']['sectionListRenderer']['contents'] as List;
        final items = sections.first['itemSectionRenderer']['contents'] as List;
        expect(items, isNotEmpty, reason: name);
        expect(
            (items.first as Map).containsKey('shortsLockupViewModel'), isTrue);
        final cont = sections[1]['continuationItemRenderer']
            ['continuationEndpoint']['continuationCommand']['token'];
        expect(cont, isA<String>());
      }
    });

    test('sequence fixtures carry prefetch metadata and a duplicate', () {
      final seed = _loadJson('shorts_sequence_seed_ru.json');
      final page2 = _loadJson('shorts_sequence_page2_ru.json');
      expect(seed['entries'], isNotEmpty);
      expect(page2['entries'] as List, hasLength(4));
      final ids = (page2['entries'] as List)
          .map((e) => e['command']['reelWatchEndpoint']['videoId'] as String)
          .toList();
      expect(ids.first, ids.last, reason: 'duplicate kept for dedupe tests');
      final prefetch = page2['entries'].first['command']['reelWatchEndpoint']
          ['unserializedPrefetchData']['playerResponse'];
      expect(
          prefetch['microformat']['playerMicroformatRenderer']
              ['isShortsEligible'],
          isTrue);
      expect(
          prefetch['microformat']['playerMicroformatRenderer']['isFamilySafe'],
          isTrue);
    });

    test('channel Shorts and watch/age fixtures are present', () {
      final channel = _loadJson('channel_shorts.json');
      final tabs =
          channel['contents']['twoColumnBrowseResultsRenderer']['tabs'] as List;
      expect(
          tabs.first['tabRenderer']['content']['richGridRenderer']['contents'],
          isNotEmpty);
      expect(File('test/fixtures/watch_short.html').readAsStringSync(),
          contains('"isShortsEligible": true'));
      final age = _loadJson('player_age_restricted.json');
      expect(age['playabilityStatus']['status'], 'LOGIN_REQUIRED');
      final ageSeq = _loadJson('shorts_sequence_age_restricted.json');
      expect(
          ageSeq['entries'][0]['command']['reelWatchEndpoint']
                  ['unserializedPrefetchData']['playerResponse']['microformat']
              ['playerMicroformatRenderer']['isFamilySafe'],
          isFalse);
    });
  });
  group('Shorts filter request', () {
    test(
        'uses live Shorts chip filter on first page, continuation only on next',
        () async {
      expect(kShortsSearchParams, 'EgIQCQ==');
      final bodies = <Map<String, dynamic>>[];
      final mock = MockClient((req) async {
        bodies.add(jsonDecode(req.body) as Map<String, dynamic>);
        final name = bodies.length == 1
            ? 'shorts_search_ru.json'
            : 'shorts_search_us.json';
        return http.Response(
          File('test/fixtures/$name').readAsStringSync(),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final client = SearchClient(hl: 'ru', gl: 'RU', httpClient: mock);
      final first = await client.shortsFeed(query: 'музыка');
      expect(first.items, isNotEmpty);
      expect(bodies[0]['params'], 'EgIQCQ==');
      expect((bodies[0]['context']['client'] as Map)['hl'], 'ru');
      expect((bodies[0]['context']['client'] as Map)['gl'], 'RU');

      final next = await client.shortsFeed(
          query: 'музыка', continuation: first.continuation);
      expect(next.items, isNotEmpty);
      expect(bodies[1].containsKey('params'), isFalse);
      expect(bodies[1]['continuation'], first.continuation);
    });
  });

  group('shortsLockupViewModel parsing', () {
    test('parseSearchResultPage includes Shorts lockups with isShort', () {
      final resp = _loadJson('shorts_search_ru.json');
      final page = parseSearchResultPage(resp);
      expect(page.results, hasLength(3));
      expect(page.results.every((r) => r.isShort), isTrue);
      expect(page.results.first.videoId, isNotEmpty);
      expect(page.results.first.title, isNotEmpty);
      expect(page.results.first.thumbnailUrl, startsWith('https://'));
      expect(page.continuation, isNotNull);
    });

    test('shortsFeed returns only lockups, ignoring regular videoRenderer', () {
      final resp = _loadJson('shorts_search_ru.json');
      final sections = resp['contents']['twoColumnSearchResultsRenderer']
          ['primaryContents']['sectionListRenderer']['contents'] as List;
      (sections.first['itemSectionRenderer']['contents'] as List).insert(
        0,
        {
          'videoRenderer': {
            'videoId': 'regular1',
            'title': {'simpleText': 'Regular'},
            'lengthText': {'simpleText': '10:00'},
          }
        },
      );
      final page = parseSearchResultPage(resp);
      expect(page.results.where((r) => r.videoId == 'regular1').single.isShort,
          isFalse);
      expect(page.results.where((r) => r.isShort), hasLength(3));
    });

    test('reelItemRenderer is marked as Short by data', () {
      final page = parseSearchResultPage({
        'reelItemRenderer': {
          'videoId': 'reel1',
          'headline': {'simpleText': 'Reel'},
        },
      });
      expect(page.results.single.videoId, 'reel1');
      expect(page.results.single.isShort, isTrue);
    });
  });

  group('empty Shorts pages', () {
    test('shortsFeed returns empty page instead of throwing', () async {
      final mock = MockClient((req) async => http.Response(
            jsonEncode({'contents': {}}),
            200,
            headers: {'content-type': 'application/json'},
          ));
      final client = SearchClient(hl: 'en', gl: 'US', httpClient: mock);
      final page = await client.shortsFeed(query: 'news');
      expect(page.items, isEmpty);
      expect(page.continuation, isNull);
    });

    test('shortsFeed keeps continuation on an empty page', () async {
      final mock = MockClient((req) async => http.Response(
            jsonEncode({
              'continuationItemRenderer': {
                'continuationEndpoint': {
                  'continuationCommand': {'token': 'NEXT'}
                }
              }
            }),
            200,
            headers: {'content-type': 'application/json'},
          ));
      final client = SearchClient(httpClient: mock);
      final page = await client.shortsFeed(query: 'news');
      expect(page.items, isEmpty);
      expect(page.continuation, 'NEXT');
    });
  });

  group('shortsLockupViewModel views/date', () {
    test('parses RU live overlay secondRow metadataParts', () {
      final resp = _loadJson('shorts_search_ru.json');
      final r = parseSearchResultPage(resp).results.first;
      expect(r.viewCount, 26000);
      expect(r.uploadDate, contains('18'));
      expect(r.viewCount, greaterThan(0));
    });

    test('parses US live overlay secondRow metadataParts', () {
      final resp = _loadJson('shorts_search_us.json');
      final r = parseSearchResultPage(resp).results.first;
      expect(r.viewCount, 22000000);
      expect(r.uploadDate.toLowerCase(), contains('1mo'));
    });

    test('legacy secondaryText still works', () {
      final item = parseShortsLockup({
        'onTap': {
          'innertubeCommand': {
            'reelWatchEndpoint': {'videoId': 'old1'}
          }
        },
        'overlayMetadata': {
          'primaryText': {'content': 'Legacy'},
          'secondaryText': {'content': '1.5K views'},
        },
      });
      expect(item, isNotNull);
      expect(item!.viewCount, 1500);
      expect(item.title, 'Legacy');
    });
  });

  group('reel_watch_sequence', () {
    test('parses seed page with prefetch metadata', () {
      final page =
          parseShortsSequence(_loadJson('shorts_sequence_seed_ru.json'));
      expect(page.items, hasLength(1));
      final r = page.items.single;
      expect(r.videoId, 'h7RWRSTO720');
      expect(r.title, isNotEmpty);
      expect(r.channelName, isNotEmpty);
      expect(r.durationSeconds, greaterThan(0));
      expect(r.viewCount, greaterThan(0));
      expect(r.thumbnailUrl, startsWith('https://'));
      expect(r.isShort, isTrue);
      expect(page.continuation, isNotNull);
    });

    test('dedupes within a page and against seenVideoIds across pages', () {
      final seen = <String>{};
      final p1 = parseShortsSequence(_loadJson('shorts_sequence_seed_ru.json'),
          seenVideoIds: seen);
      expect(p1.items, hasLength(1));
      final p2 = parseShortsSequence(_loadJson('shorts_sequence_page2_ru.json'),
          seenVideoIds: seen);
      expect(p2.items.map((e) => e.videoId).toList(),
          ['nlensqCrw8U', '40PW_tbJtn4', 'noPrefetch1']);
      expect(seen, containsAll(['h7RWRSTO720', 'nlensqCrw8U', '40PW_tbJtn4']));
      // Entry without prefetch still yields a usable card.
      final noPrefetch = p2.items.last;
      expect(noPrefetch.thumbnailUrl, startsWith('https://'));
      expect(noPrefetch.isShort, isTrue);
    });

    test('SearchClient sends seed and continuation to reel endpoint', () async {
      final urls = <Uri>[];
      final bodies = <Map<String, dynamic>>[];
      final mock = MockClient((req) async {
        urls.add(req.url);
        bodies.add(jsonDecode(req.body) as Map<String, dynamic>);
        final name = bodies.length == 1
            ? 'shorts_sequence_seed_ru.json'
            : 'shorts_sequence_page2_ru.json';
        return http.Response(
          File('test/fixtures/$name').readAsStringSync(),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final client = SearchClient(hl: 'ru', gl: 'RU', httpClient: mock);
      final seen = <String>{};
      final p1 = await client.shortsSequence(
          videoId: 'YVNSdsZ2xKU', seenVideoIds: seen);
      expect(
          urls.single.path, endsWith('/youtubei/v1/reel/reel_watch_sequence'));
      expect(bodies[0]['videoId'], 'YVNSdsZ2xKU');
      final p2 = await client.shortsSequence(
          continuation: p1.continuation, seenVideoIds: seen);
      expect(bodies[1]['continuation'], p1.continuation);
      expect(bodies[1].containsKey('videoId'), isFalse);
      expect(p2.items, isNotEmpty);
    });

    test('requires seed or continuation', () async {
      final client = SearchClient(httpClient: MockClient((_) async {
        throw StateError('no request expected');
      }));
      expect(() => client.shortsSequence(), throwsArgumentError);
    });
  });

  group('isShortsEligible data flag', () {
    test('PlayerParser sets VideoInfo.isShort from microformat', () {
      final shortVideo = PlayerParser.parse({
        'playabilityStatus': {'status': 'OK'},
        'videoDetails': {
          'videoId': 's1',
          'title': 'Short',
          'lengthSeconds': '42',
        },
        'microformat': {
          'playerMicroformatRenderer': {
            'isShortsEligible': true,
            'isFamilySafe': true,
          }
        },
        'streamingData': {
          'formats': [
            {
              'itag': 18,
              'url': 'https://gv.example/mux',
              'mimeType': 'video/mp4; codecs="avc1.4"',
            }
          ]
        },
      }, fallbackVideoId: 's1');
      expect(shortVideo.isShort, isTrue);
      final normal = PlayerParser.parse({
        'playabilityStatus': {'status': 'OK'},
        'videoDetails': {'videoId': 'v1', 'title': 'Video'},
        'microformat': {
          'playerMicroformatRenderer': {'isShortsEligible': false}
        },
      }, fallbackVideoId: 'v1');
      expect(normal.isShort, isFalse);
      final unknown = PlayerParser.parse({
        'playabilityStatus': {'status': 'OK'},
        'videoDetails': {'videoId': 'u1', 'title': 'Unknown'},
      }, fallbackVideoId: 'u1')
          .isShort;
      expect(unknown, isNull);
    });

    test('bot-check without microformat returns unknown (null), not false', () {
      final botPlayer = {
        'playabilityStatus': {
          'status': 'LOGIN_REQUIRED',
          'reason': 'Sign in to confirm you\u2019re not a bot',
        },
        'videoDetails': {'videoId': 'bot1', 'title': 'Bot check'},
      };
      expect(PlayerParser.isShortsEligibleResponse(botPlayer), isNull);
      final html =
          File('test/fixtures/watch_bot_check.html').readAsStringSync();
      final meta = parseWatchPageMetadata(html);
      expect(meta.isShortsEligible, isNull);
      expect(meta.isFamilySafe, isNull);
      expect(meta.isAgeRestricted, isFalse);
    });

    test('parseWatchPageMetadata reads live watch HTML fixture', () {
      final html = File('test/fixtures/watch_short.html').readAsStringSync();
      final meta = parseWatchPageMetadata(html);
      expect(meta.isShortsEligible, isTrue);
      expect(meta.isFamilySafe, isTrue);
      // Sanity: unrelated braces inside JSON strings do not break extraction.
      final tricky = parseWatchPageMetadata(
          '<script>var ytInitialPlayerResponse = {"x":"} not end {",'
          '"microformat":{"playerMicroformatRenderer":'
          '{"isShortsEligible":true,"isFamilySafe":false}}};</script>');
      expect(tricky.isShortsEligible, isTrue);
      expect(tricky.isFamilySafe, isFalse);
    });
  });

  group('channel Shorts tab', () {
    test('parses live channel Shorts lockups and continuation', () {
      final client = ChannelClient(hl: 'ru', gl: 'RU');
      final page =
          client.testParseChannelVideos(_loadJson('channel_shorts.json'));
      client.close();
      expect(page.videos, hasLength(3));
      expect(page.videos.every((v) => v.isShort), isTrue);
      expect(page.videos.first.videoId, 'bten5KajPFM');
      expect(page.videos.first.title, isNotEmpty);
      expect(page.videos.first.viewCount, greaterThan(0));
      expect(page.continuation, isNotNull);
    });

    test('empty channel Shorts page returns empty list without error', () {
      final client = ChannelClient();
      final page = client.testParseChannelVideos({'contents': {}});
      client.close();
      expect(page.videos, isEmpty);
      expect(page.continuation, isNull);
    });
  });

  group('age restrictions', () {
    test('sequence skips age-restricted entry from prefetch flags', () {
      final seen = <String>{};
      final page = parseShortsSequence(
          _loadJson('shorts_sequence_age_restricted.json'),
          seenVideoIds: seen);
      expect(page.items.map((e) => e.videoId).toList(), ['okShort1']);
      expect(seen, contains('ageShort1'));
      expect(page.items.every((e) => !e.isAgeRestricted), isTrue);
    });

    test('PlayerParser detects age gate fixture', () {
      expect(
          PlayerParser.isAgeRestrictedResponse(
              _loadJson('player_age_restricted.json')),
          isTrue);
      expect(
          PlayerParser.isAgeRestrictedResponse({
            'playabilityStatus': {'status': 'OK'},
          }),
          isFalse);
    });

    test('watch metadata marks age gate and keeps normal short clean', () {
      final normal = parseWatchPageMetadata(
          File('test/fixtures/watch_short.html').readAsStringSync());
      expect(normal.isAgeRestricted, isFalse);
      final agePayload = _loadJson('player_age_restricted.json');
      final html = '<script>var ytInitialPlayerResponse = '
          '${jsonEncode(agePayload)};</script>';
      final age = parseWatchPageMetadata(html);
      expect(age.isAgeRestricted, isTrue);
      expect(age.isFamilySafe, isFalse);
    });

    test('lockup explicit age flag is preserved', () {
      final item = parseShortsLockup({
        'isAgeRestricted': true,
        'onTap': {
          'innertubeCommand': {
            'reelWatchEndpoint': {'videoId': 'ageLock1'}
          }
        },
        'overlayMetadata': {
          'primaryText': {'content': 'Age'},
        },
      });
      expect(item, isNotNull);
      expect(item!.isAgeRestricted, isTrue);
    });

    test('bot-check errorScreen with webPageType is BOT_CHECK, not AGE', () {
      expect(
          PlayerParser.isAgeRestrictedResponse({
            'playabilityStatus': {
              'status': 'LOGIN_REQUIRED',
              'reason': 'Войдите в аккаунт, чтобы подтвердить, что вы не бот',
              'errorScreen': {
                'playerInterstitialRenderer': {
                  'webPageType': 'WEB_PAGE_TYPE_UNKNOWN',
                  'message': 'sign in',
                }
              }
            }
          }),
          isFalse);
      try {
        PlayerParser.parse({
          'playabilityStatus': {
            'status': 'LOGIN_REQUIRED',
            'reason': 'Войдите в аккаунт, чтобы подтвердить, что вы не бот',
            'errorScreen': {
              'playerInterstitialRenderer': {
                'webPageType': 'WEB_PAGE_TYPE_UNKNOWN',
              }
            }
          }
        }, fallbackVideoId: 'x');
        fail('expected KMEPException');
      } on KMEPException catch (e) {
        expect(e.code, KMEPErrorCode.botCheck);
      }
    });
  });

  group('Shorts continuation end and rate-limit errors', () {
    test('shortsFeed returns empty end page after pagination', () async {
      var call = 0;
      final mock = MockClient((req) async {
        call++;
        if (call == 1) {
          return http.Response(
            File('test/fixtures/shorts_search_ru.json').readAsStringSync(),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response(
          jsonEncode({'contents': {}}),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final client = SearchClient(hl: 'ru', gl: 'RU', httpClient: mock);
      final first = await client.shortsFeed(query: 'музыка');
      expect(first.items, isNotEmpty);
      expect(first.continuation, isNotNull);
      final end = await client.shortsFeed(
          query: 'музыка', continuation: first.continuation);
      expect(end.items, isEmpty);
      expect(end.continuation, isNull);
      expect(call, 2);
    });

    test('shortsSequence returns empty end page without error', () async {
      var call = 0;
      final mock = MockClient((req) async {
        call++;
        if (call == 1) {
          return http.Response(
            File('test/fixtures/shorts_sequence_seed_ru.json')
                .readAsStringSync(),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response(
          jsonEncode({'entries': []}),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final client = SearchClient(hl: 'ru', gl: 'RU', httpClient: mock);
      final first = await client.shortsSequence(videoId: 'YVNSdsZ2xKU');
      expect(first.items, hasLength(1));
      expect(first.continuation, isNotNull);
      final end = await client.shortsSequence(continuation: first.continuation);
      expect(end.items, isEmpty);
      expect(end.continuation, isNull);
    });

    test('parseShortsSequence handles missing continuationEndpoint', () {
      final page = parseShortsSequence({'entries': []});
      expect(page.items, isEmpty);
      expect(page.continuation, isNull);
    });

    test('shortsFeed rate-limit gives clear RATE_LIMITED error', () async {
      final mock =
          MockClient((req) async => http.Response('Too Many Requests', 429));
      final client = SearchClient(hl: 'ru', gl: 'RU', httpClient: mock);
      await expectLater(
        client.shortsFeed(query: 'музыка'),
        throwsA(isA<KMEPException>()
            .having((e) => e.code, 'code', KMEPErrorCode.rateLimited)
            .having((e) => e.code.reasonCode, 'reasonCode', 'RATE_LIMITED')
            .having(
                (e) => e.message, 'message', contains('rate-limited search'))
            .having((e) => e.message, 'message', contains('HTTP 429'))
            .having((e) => e.clientId, 'clientId', 'WEB')),
      );
    });

    test('shortsSequence rate-limit names reel_watch_sequence', () async {
      final mock = MockClient((req) async => http.Response('', 429));
      final client = SearchClient(hl: 'en', gl: 'US', httpClient: mock);
      await expectLater(
        client.shortsSequence(videoId: 'YVNSdsZ2xKU'),
        throwsA(isA<KMEPException>()
            .having((e) => e.code, 'code', KMEPErrorCode.rateLimited)
            .having((e) => e.message, 'message',
                contains('rate-limited reel_watch_sequence'))
            .having((e) => e.message, 'message', contains('HTTP 429'))),
      );
    });
  });

  group('sequence variable batches (1 or 8–10) load smoothly', () {
    test('merges seed 1 + duplicate-only page + 8-item batch without gaps',
        () async {
      final bodies = <Map<String, dynamic>>[];
      var call = 0;
      final responses = [
        _seqResponse(['a1'], 'c1'),
        _seqResponse(['a1'], 'c2'), // duplicate-only page
        _seqResponse(['b1', 'b2', 'b3', 'b4', 'b5', 'b6', 'b7', 'b8'], 'c3'),
      ];
      final mock = MockClient((req) async {
        bodies.add(jsonDecode(req.body) as Map<String, dynamic>);
        return http.Response(
          jsonEncode(responses[call++]),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final client = SearchClient(hl: 'ru', gl: 'RU', httpClient: mock);
      final seen = <String>{};
      final batch = await client.shortsSequence(
        videoId: 'seed',
        seenVideoIds: seen,
        minItems: 8,
        maxRequests: 4,
      );
      final ids = batch.items.map((e) => e.videoId).toList();
      expect(ids, ['a1', 'b1', 'b2', 'b3', 'b4', 'b5', 'b6', 'b7', 'b8']);
      expect(ids.toSet(), hasLength(ids.length));
      expect(batch.continuation, 'c3');
      expect(call, 3);
      expect(bodies[0]['videoId'], 'seed');
      expect(bodies[1]['continuation'], 'c1');
      expect(bodies[2]['continuation'], 'c2');
    });

    test('multiple 1-item pages are fetched in one call until minItems',
        () async {
      var call = 0;
      final responses = [
        _seqResponse(['one'], 'c1'),
        _seqResponse(['two'], 'c2'),
        _seqResponse(['three'], 'c3'),
      ];
      final mock = MockClient((req) async => http.Response(
            jsonEncode(responses[call++]),
            200,
            headers: {'content-type': 'application/json'},
          ));
      final client = SearchClient(httpClient: mock);
      final batch = await client.shortsSequence(
          videoId: 'seed', minItems: 3, maxRequests: 4);
      expect(
          batch.items.map((e) => e.videoId).toList(), ['one', 'two', 'three']);
      expect(batch.continuation, 'c3');
      expect(call, 3);
    });

    test('default call skips duplicate-only page instead of returning pause',
        () async {
      var call = 0;
      final responses = [
        _seqResponse(['a1'], 'c1'),
        _seqResponse(['a1'], 'c2'),
        _seqResponse(['b1'], 'c3'),
      ];
      final mock = MockClient((req) async => http.Response(
            jsonEncode(responses[call++]),
            200,
            headers: {'content-type': 'application/json'},
          ));
      final client = SearchClient(httpClient: mock);
      final seen = <String>{};
      final first = await client.shortsSequence(
          videoId: 'seed', seenVideoIds: seen, minItems: 1);
      expect(first.items.single.videoId, 'a1');
      expect(first.continuation, 'c1');

      final second = await client.shortsSequence(
          continuation: first.continuation, seenVideoIds: seen, minItems: 1);
      expect(second.items.single.videoId, 'b1');
      expect(second.continuation, 'c3');
      expect(call, 3);
    });

    test('maxRequests bounds duplicate storm without losing continuation',
        () async {
      var call = 0;
      final mock = MockClient((req) async => http.Response(
            jsonEncode(_seqResponse(['same'], 'c${call++}')),
            200,
            headers: {'content-type': 'application/json'},
          ));
      final client = SearchClient(httpClient: mock);
      final seen = <String>{};
      final first = await client.shortsSequence(
          videoId: 'seed', seenVideoIds: seen, minItems: 3, maxRequests: 2);
      expect(first.items.single.videoId, 'same');
      expect(first.continuation, 'c1');
      expect(call, 2);
      final second = await client.shortsSequence(
          continuation: first.continuation,
          seenVideoIds: seen,
          minItems: 1,
          maxRequests: 1);
      expect(second.items, isEmpty); // duplicate and bounded to 1 request
      expect(second.continuation, 'c2');
    });

    test('validates minItems/maxRequests', () async {
      final client = SearchClient(httpClient: MockClient((_) async {
        throw StateError('no request expected');
      }));
      expect(() => client.shortsSequence(videoId: 'seed', minItems: 0),
          throwsArgumentError);
      expect(() => client.shortsSequence(videoId: 'seed', maxRequests: 0),
          throwsArgumentError);
    });
  });
}

Map<String, dynamic> _seqResponse(List<String> ids, String? continuation) => {
      'entries': [
        for (final id in ids)
          {
            'command': {
              'reelWatchEndpoint': {
                'videoId': id,
                'thumbnail': {
                  'thumbnails': [
                    {
                      'url': 'https://i.ytimg.com/vi/$id/frame0.jpg',
                      'width': 1080,
                      'height': 1920,
                    }
                  ]
                },
              }
            }
          }
      ],
      if (continuation != null)
        'continuationEndpoint': {
          'continuationCommand': {'token': continuation}
        },
    };

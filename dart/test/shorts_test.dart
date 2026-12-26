// KMEP — a from-scratch YouTube extraction library for Dart.
// Copyright (C) 2026 dipodev20
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.

import 'dart:convert';
import 'dart:io';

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
        expect((items.first as Map).containsKey('shortsLockupViewModel'), isTrue);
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
          .map((e) =>
              e['command']['reelWatchEndpoint']['videoId'] as String)
          .toList();
      expect(ids.first, ids.last, reason: 'duplicate kept for dedupe tests');
      final prefetch = page2['entries'].first['command']['reelWatchEndpoint']
          ['unserializedPrefetchData']['playerResponse'];
      expect(prefetch['microformat']['playerMicroformatRenderer']
          ['isShortsEligible'], isTrue);
      expect(prefetch['microformat']['playerMicroformatRenderer']
          ['isFamilySafe'], isTrue);
    });

    test('channel Shorts and watch/age fixtures are present', () {
      final channel = _loadJson('channel_shorts.json');
      final tabs = channel['contents']['twoColumnBrowseResultsRenderer']
          ['tabs'] as List;
      expect(tabs.first['tabRenderer']['content']['richGridRenderer']
          ['contents'], isNotEmpty);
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
}

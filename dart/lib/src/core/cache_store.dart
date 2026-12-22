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

import 'dart:collection';

import 'remote_config.dart';

/// Small LRU cache with per-entry TTL (or a default TTL).
class LruTtlCache<K, V> {
  final int maxEntries;
  final Duration defaultTtl;
  final DateTime Function() clock;
  final LinkedHashMap<K, _CacheEntry<V>> _entries = LinkedHashMap();

  LruTtlCache({
    this.maxEntries = 128,
    this.defaultTtl = const Duration(minutes: 10),
    this.clock = DateTime.now,
  });

  V? get(K key) {
    final entry = _entries.remove(key);
    if (entry == null) return null;
    if (clock().isAfter(entry.expiresAt)) return null;
    _entries[key] = entry;
    return entry.value;
  }

  void put(K key, V value, {Duration? ttl}) {
    _entries.remove(key);
    _entries[key] = _CacheEntry(
      value,
      clock().add(ttl ?? defaultTtl),
    );
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }

  bool containsKey(K key) => get(key) != null;

  void remove(K key) => _entries.remove(key);
  void clear() => _entries.clear();
  int get length => _entries.length;
}

class _CacheEntry<V> {
  final V value;
  final DateTime expiresAt;
  _CacheEntry(this.value, this.expiresAt);
}

/// Positive + short negative cache shared by extraction, search, metadata
/// and comments calls. Successful values carry their own TTL; failures are
/// cached briefly (default 30-60 s) so the UI doesn't hammer a broken
/// endpoint or a bot-checked video.
class ExtractionCache {
  final RemoteConfig config;
  final LruTtlCache<String, Object> _responses;
  final LruTtlCache<String, Object> _negative;
  final DateTime Function() clock;

  ExtractionCache(this.config, {this.clock = DateTime.now})
      : _responses = LruTtlCache(
          maxEntries: config.cacheMaxEntries,
          defaultTtl: Duration(minutes: config.bundleCacheTtlMinutes),
          clock: clock,
        ),
        _negative = LruTtlCache(
          maxEntries: config.cacheMaxEntries,
          defaultTtl: Duration(seconds: config.negativeCacheTtlSeconds),
          clock: clock,
        );

  T? peek<T>(String key) {
    final value = _responses.get(key);
    return value is T ? value : null;
  }

  void put<T>(String key, T value, {required Duration ttl}) {
    _responses.put(key, value as Object, ttl: ttl);
  }

  Object? negativeFor(String key) => _negative.get(key);

  void putNegative(String key, Object error) {
    _negative.put(
      key,
      error,
      ttl: Duration(seconds: config.negativeCacheTtlSeconds),
    );
  }

  /// Returns a cached value, or runs [loader] and caches both success and
  /// failure (under [negativeKey], which defaults to [key]).
  Future<T> memo<T>(
    String key,
    Future<T> Function() loader, {
    required Duration ttl,
    String? negativeKey,
  }) async {
    final cached = peek<T>(key);
    if (cached != null) return cached;

    final nk = negativeKey ?? key;
    final negative = negativeFor(nk);
    if (negative != null) {
      throw negative;
    }

    try {
      final value = await loader();
      put(key, value, ttl: ttl);
      return value;
    } catch (e) {
      putNegative(nk, e);
      rethrow;
    }
  }

  void remove(String key, {String? negativeKey}) {
    _responses.remove(key);
    _negative.remove(negativeKey ?? key);
  }

  void removeNegative(String key) => _negative.remove(key);

  void clear() {
    _responses.clear();
    _negative.clear();
  }
}

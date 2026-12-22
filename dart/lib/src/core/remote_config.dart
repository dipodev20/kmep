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

class RemoteConfig {
  final String kmepVersion;
  final List<String> clientPriority;
  final bool enableEmbeddedYtdlp;
  final String? backendEndpoint;
  final int backendTimeoutMs;
  final int nsigCacheTtlHours;
  final bool poTokenRequired;
  final bool emergencyMode;
  final int maxRetriesPerClient;
  final bool parallelFetch;
  final int targetMinHeight;

  /// Stream-bundle pipeline tuning: how many top-priority clients are
  /// queried in parallel first, per-client race timeout, total extraction
  /// budget and the Range-check timeout.
  final int parallelClientCount;
  final int clientTimeoutMs;
  final int totalBudgetMs;
  final int rangeTimeoutMs;

  /// Clients that can be tried as a last resort even when the PO-token
  /// flow is broken (bot-check / HTTP 403 / pot failure).
  final List<String> fallbackNoPoClients;

  /// Circuit breaker: number of consecutive failures before a client is
  /// temporarily excluded, and the cooldown duration.
  final int circuitBreakerThreshold;
  final int circuitBreakerCooldownMs;

  /// TTL / LRU cache tuning.
  final int bundleCacheTtlMinutes;
  final int metadataCacheTtlMinutes;
  final int searchCacheTtlMinutes;
  final int commentsCacheTtlMinutes;
  final int negativeCacheTtlSeconds;
  final int cacheMaxEntries;

  /// Feature flags from the remote config (e.g. related_videos, cache_search).
  final Map<String, bool> featureFlags;

  /// Хотфиксы конфигураций InnerTube-клиентов без релиза приложения:
  /// {"IOS": {"clientVersion": "19.45.4", "userAgent": "..."}, ...}.
  /// Ключи верхнего уровня — id клиента из ClientRegistry; известные поля
  /// применяются поверх дефолтов, неизвестные игнорируются.
  final Map<String, Map<String, dynamic>> clientOverrides;

  const RemoteConfig({
    this.kmepVersion = '0.4.0',
    this.clientPriority = const [
      'VISIONOS',
      'ANDROID_VR',
      'WEB',
      'IOS',
      'WEB_SAFARI',
      'TV'
    ],
    this.enableEmbeddedYtdlp = true,
    this.backendEndpoint,
    this.backendTimeoutMs = 5000,
    this.nsigCacheTtlHours = 24,
    this.poTokenRequired = false,
    this.emergencyMode = false,
    this.maxRetriesPerClient = 2,
    this.parallelFetch = false,
    this.targetMinHeight = 1080,
    this.parallelClientCount = 3,
    this.clientTimeoutMs = 5000,
    this.totalBudgetMs = 18000,
    this.rangeTimeoutMs = 4000,
    this.fallbackNoPoClients = const ['ANDROID_VR', 'IOS', 'TV'],
    this.circuitBreakerThreshold = 3,
    this.circuitBreakerCooldownMs = 420000,
    this.bundleCacheTtlMinutes = 45,
    this.metadataCacheTtlMinutes = 60,
    this.searchCacheTtlMinutes = 10,
    this.commentsCacheTtlMinutes = 5,
    this.negativeCacheTtlSeconds = 45,
    this.cacheMaxEntries = 256,
    this.featureFlags = const {
      'related_videos': true,
      'download_links': true,
      'range_validation': true,
      'parallel_race': true,
      'cache_bundles': true,
      'cache_metadata': true,
      'cache_search': true,
      'cache_comments': true,
      'circuit_breaker': true,
      'player_js_retry': true,
    },
    this.clientOverrides = const {},
  });

  bool featureEnabled(String name, {bool defaultValue = true}) =>
      featureFlags[name] ?? defaultValue;

  factory RemoteConfig.fromJson(Map<String, dynamic> json) => RemoteConfig(
        kmepVersion: json['kmep_version'] as String? ?? '0.4.0',
        clientPriority: (json['client_priority'] as List?)?.cast<String>() ??
            const ['VISIONOS', 'ANDROID_VR', 'WEB', 'IOS', 'WEB_SAFARI', 'TV'],
        enableEmbeddedYtdlp: json['enable_embedded_ytdlp'] as bool? ?? true,
        backendEndpoint: json['backend_endpoint'] as String?,
        backendTimeoutMs: (json['backend_timeout_ms'] as num?)?.toInt() ?? 5000,
        nsigCacheTtlHours:
            (json['nsig_cache_ttl_hours'] as num?)?.toInt() ?? 24,
        poTokenRequired: json['po_token_required'] as bool? ?? false,
        emergencyMode: json['emergency_mode'] as bool? ?? false,
        maxRetriesPerClient:
            (json['max_retries_per_client'] as num?)?.toInt() ?? 2,
        parallelFetch: json['parallel_fetch'] as bool? ?? false,
        targetMinHeight: (json['target_min_height'] as num?)?.toInt() ?? 1080,
        parallelClientCount:
            (json['parallel_client_count'] as num?)?.toInt() ?? 3,
        clientTimeoutMs: (json['client_timeout_ms'] as num?)?.toInt() ?? 5000,
        totalBudgetMs: (json['total_budget_ms'] as num?)?.toInt() ?? 18000,
        rangeTimeoutMs: (json['range_timeout_ms'] as num?)?.toInt() ?? 4000,
        fallbackNoPoClients:
            (json['fallback_no_pot_clients'] as List?)?.cast<String>() ??
                const ['ANDROID_VR', 'IOS', 'TV'],
        circuitBreakerThreshold:
            (json['circuit_breaker_threshold'] as num?)?.toInt() ?? 3,
        circuitBreakerCooldownMs:
            (json['circuit_breaker_cooldown_ms'] as num?)?.toInt() ?? 420000,
        bundleCacheTtlMinutes:
            (json['bundle_cache_ttl_minutes'] as num?)?.toInt() ?? 45,
        metadataCacheTtlMinutes:
            (json['metadata_cache_ttl_minutes'] as num?)?.toInt() ?? 60,
        searchCacheTtlMinutes:
            (json['search_cache_ttl_minutes'] as num?)?.toInt() ?? 10,
        commentsCacheTtlMinutes:
            (json['comments_cache_ttl_minutes'] as num?)?.toInt() ?? 5,
        negativeCacheTtlSeconds:
            (json['negative_cache_ttl_seconds'] as num?)?.toInt() ?? 45,
        cacheMaxEntries: (json['cache_max_entries'] as num?)?.toInt() ?? 256,
        featureFlags: _parseFeatureFlags(json['feature_flags']),
        clientOverrides:
            (json['client_overrides'] as Map<String, dynamic>?)?.map(
                  (k, v) =>
                      MapEntry(k, (v as Map<String, dynamic>?) ?? const {}),
                ) ??
                const {},
      );

  static Map<String, bool> _parseFeatureFlags(dynamic raw) {
    const defaults = <String, bool>{
      'related_videos': true,
      'download_links': true,
      'range_validation': true,
      'parallel_race': true,
      'cache_bundles': true,
      'cache_metadata': true,
      'cache_search': true,
      'cache_comments': true,
      'circuit_breaker': true,
      'player_js_retry': true,
    };
    if (raw is! Map) return defaults;
    final out = Map<String, bool>.from(defaults);
    raw.forEach((k, v) {
      if (v is bool) out[k.toString()] = v;
    });
    return out;
  }

  Map<String, dynamic> toJson() => {
        'kmep_version': kmepVersion,
        'client_priority': clientPriority,
        'enable_embedded_ytdlp': enableEmbeddedYtdlp,
        'backend_endpoint': backendEndpoint,
        'backend_timeout_ms': backendTimeoutMs,
        'nsig_cache_ttl_hours': nsigCacheTtlHours,
        'po_token_required': poTokenRequired,
        'emergency_mode': emergencyMode,
        'max_retries_per_client': maxRetriesPerClient,
        'parallel_fetch': parallelFetch,
        'target_min_height': targetMinHeight,
        'parallel_client_count': parallelClientCount,
        'client_timeout_ms': clientTimeoutMs,
        'total_budget_ms': totalBudgetMs,
        'range_timeout_ms': rangeTimeoutMs,
        'fallback_no_pot_clients': fallbackNoPoClients,
        'circuit_breaker_threshold': circuitBreakerThreshold,
        'circuit_breaker_cooldown_ms': circuitBreakerCooldownMs,
        'bundle_cache_ttl_minutes': bundleCacheTtlMinutes,
        'metadata_cache_ttl_minutes': metadataCacheTtlMinutes,
        'search_cache_ttl_minutes': searchCacheTtlMinutes,
        'comments_cache_ttl_minutes': commentsCacheTtlMinutes,
        'negative_cache_ttl_seconds': negativeCacheTtlSeconds,
        'cache_max_entries': cacheMaxEntries,
        'feature_flags': featureFlags,
        'client_overrides': clientOverrides,
      };
}

/// Loads a remote `config/clients.json` with a TTL and fallback chain:
/// fresh local cache -> remote -> stale local -> built-in defaults.
class RemoteConfigLoader {
  final Future<String?> Function() fetchRemoteJson;
  final Future<void> Function(String json) persistLocally;
  final Future<String?> Function() readLocal;
  final Duration ttl;
  final DateTime Function() clock;

  RemoteConfig? _memoryConfig;
  DateTime? _memoryFetchedAt;

  RemoteConfigLoader({
    required this.fetchRemoteJson,
    required this.persistLocally,
    required this.readLocal,
    this.ttl = const Duration(hours: 6),
    this.clock = DateTime.now,
  });

  Future<RemoteConfig> load() async {
    final now = clock();

    RemoteConfig? localConfig;
    DateTime? localFetchedAt;
    try {
      final local = await readLocal();
      if (local != null) {
        final parsed = _parseEnvelope(local);
        localConfig = parsed.config;
        localFetchedAt = parsed.fetchedAt;
      }
    } catch (_) {}

    if (localConfig != null &&
        localFetchedAt != null &&
        now.difference(localFetchedAt) < ttl) {
      _memoryConfig = localConfig;
      _memoryFetchedAt = localFetchedAt;
      return localConfig;
    }

    if (_memoryConfig != null &&
        _memoryFetchedAt != null &&
        now.difference(_memoryFetchedAt!) < ttl) {
      return _memoryConfig!;
    }

    try {
      final remote = await fetchRemoteJson();
      if (remote != null) {
        final cfg = RemoteConfig.fromJson(_decode(remote));
        _memoryConfig = cfg;
        _memoryFetchedAt = now;
        final remoteMap = jsonDecode(remote) as Map<String, dynamic>;
        final envelope = jsonEncode({
          ...remoteMap,
          '_kmep_fetched_at': now.toIso8601String(),
        });
        try {
          await persistLocally(envelope);
        } catch (_) {
          try {
            await persistLocally(remote);
          } catch (_) {}
        }
        return cfg;
      }
    } catch (_) {}

    if (localConfig != null) {
      _memoryConfig = localConfig;
      return localConfig;
    }

    return const RemoteConfig();
  }

  ({RemoteConfig config, DateTime? fetchedAt}) _parseEnvelope(String raw) {
    final decoded = _decode(raw);
    DateTime? at;
    final ts = decoded['_kmep_fetched_at'];
    if (ts is String) at = DateTime.tryParse(ts);
    final maybeConfig = decoded['config'];
    if (maybeConfig is Map) {
      return (
        config:
            RemoteConfig.fromJson(maybeConfig.cast<String, dynamic>()),
        fetchedAt: at,
      );
    }
    return (config: RemoteConfig.fromJson(decoded), fetchedAt: at);
  }

  Map<String, dynamic> _decode(String json) =>
      jsonDecode(json) as Map<String, dynamic>;
}

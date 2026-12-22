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

/// Per-client health snapshot exposed for diagnostics/tests.
class ClientHealthSnapshot {
  final String clientId;
  final int successes;
  final int failures;
  final double ewmaLatencyMs;
  final int consecutiveFailures;
  final DateTime? circuitOpenUntil;

  const ClientHealthSnapshot({
    required this.clientId,
    required this.successes,
    required this.failures,
    required this.ewmaLatencyMs,
    required this.consecutiveFailures,
    this.circuitOpenUntil,
  });

  bool isCircuitOpen(DateTime now) =>
      circuitOpenUntil != null && now.isBefore(circuitOpenUntil!);
}

/// Adaptive client ordering + circuit breaker.
///
/// Every response updates an EWMA of latency and a success ratio. Ranking
/// puts stable/fast clients first while preserving the configured priority
/// for clients without history. After [failureThreshold] consecutive
/// failures a client's circuit opens for [cooldown] (default 7 min) and it
/// is excluded from races until the cooldown expires.
class ClientHealthTracker {
  final int failureThreshold;
  final Duration cooldown;
  final double alpha;
  final DateTime Function() clock;
  final Map<String, _ClientState> _states = {};

  ClientHealthTracker({
    this.failureThreshold = 3,
    this.cooldown = const Duration(minutes: 7),
    this.alpha = 0.3,
    this.clock = DateTime.now,
  });

  _ClientState _state(String clientId) =>
      _states.putIfAbsent(clientId, () => _ClientState());

  void recordSuccess(String clientId, Duration latency) {
    final s = _state(clientId);
    final ms = latency.inMicroseconds / 1000.0;
    s.successes++;
    s.consecutiveFailures = 0;
    s.circuitOpenUntil = null;
    if (s.ewmaLatencyMs <= 0) {
      s.ewmaLatencyMs = ms;
    } else {
      s.ewmaLatencyMs = alpha * ms + (1 - alpha) * s.ewmaLatencyMs;
    }
  }

  void recordFailure(String clientId, {Duration? latency}) {
    final s = _state(clientId);
    s.failures++;
    s.consecutiveFailures++;
    if (latency != null) {
      final ms = latency.inMicroseconds / 1000.0;
      if (s.ewmaLatencyMs <= 0) {
        s.ewmaLatencyMs = ms;
      } else {
        s.ewmaLatencyMs = alpha * ms + (1 - alpha) * s.ewmaLatencyMs;
      }
    }
    if (s.consecutiveFailures >= failureThreshold) {
      s.circuitOpenUntil = clock().add(cooldown);
    }
  }

  bool isCircuitOpen(String clientId) {
    final s = _states[clientId];
    if (s == null || s.circuitOpenUntil == null) return false;
    if (clock().isBefore(s.circuitOpenUntil!)) return true;
    // Cooldown elapsed: half-open with a reset streak so one more failure
    // re-opens immediately.
    s.circuitOpenUntil = null;
    s.consecutiveFailures = failureThreshold - 1;
    return false;
  }

  double score(String clientId) {
    final s = _states[clientId];
    if (s == null) return 0.5;
    final attempts = s.successes + s.failures;
    final rate = (s.successes + 1.0) / (attempts + 2.0);
    final latencyPenalty = 1.0 / (1.0 + (s.ewmaLatencyMs / 1000.0));
    return rate * (0.75 + 0.25 * latencyPenalty);
  }

  /// Orders [basePriority] by health, excluding open circuits while at
  /// least one healthy client remains. If all circuits are open, returns
  /// the configured order (better to try than to fail unconditionally).
  List<String> rankClients(List<String> basePriority) {
    final indexed = <(int, String)>[];
    for (var i = 0; i < basePriority.length; i++) {
      indexed.add((i, basePriority[i]));
    }
    final healthy = indexed.where((e) => !isCircuitOpen(e.$2)).toList();
    final pool = healthy.isNotEmpty ? healthy : indexed;
    pool.sort((a, b) {
      final sb = score(b.$2);
      final sa = score(a.$2);
      if (sb != sa) return sb.compareTo(sa);
      return a.$1.compareTo(b.$1);
    });
    return pool.map((e) => e.$2).toList();
  }

  ClientHealthSnapshot snapshot(String clientId) {
    final s = _states[clientId];
    if (s == null) {
      return ClientHealthSnapshot(
        clientId: clientId,
        successes: 0,
        failures: 0,
        ewmaLatencyMs: 0,
        consecutiveFailures: 0,
      );
    }
    return ClientHealthSnapshot(
      clientId: clientId,
      successes: s.successes,
      failures: s.failures,
      ewmaLatencyMs: s.ewmaLatencyMs,
      consecutiveFailures: s.consecutiveFailures,
      circuitOpenUntil: s.circuitOpenUntil,
    );
  }

  void resetClient(String clientId) => _states.remove(clientId);
  void resetAll() => _states.clear();
}

class _ClientState {
  int successes = 0;
  int failures = 0;
  double ewmaLatencyMs = 0;
  int consecutiveFailures = 0;
  DateTime? circuitOpenUntil;
}

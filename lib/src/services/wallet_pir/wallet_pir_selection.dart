import 'dart:async';

import 'wallet_pir_latency.dart';

typedef PirFailures = ({int count, bool incompatible});
const noPirFailures = (count: 0, incompatible: false);

/// In-memory evidence for a single network route and user preference. The
/// caller replaces this object on cancellation, so late replies cannot
/// satisfy a new choice. No height or compatibility proof survives restart.
class WalletPirSelection {
  WalletPirSelection({
    required this.probe,
    required this.clock,
    required this.tor,
    DateTime? installed,
  }) : _installed = installed;

  final WalletPirServerProbe probe;
  final DateTime Function() clock;
  final bool tor;
  Completer<void>? _round;
  bool _cancelled = false;
  final _blocked = <String, DateTime>{};
  final samples = <String, WalletPirPingSample>{};
  final _behind = <String, DateTime>{};
  DateTime? _installed;
  DateTime? _compared;
  DateTime? _nextCheck;
  DateTime? _primarySuccess;
  DateTime? _lastFailure;

  bool get cancelled => _cancelled;
  void cancel() {
    _cancelled = true;
    final round = _round;
    if (round != null && !round.isCompleted) round.complete();
  }

  bool get due => _nextCheck == null || !clock().isBefore(_nextCheck!);

  void applied() {
    _installed = clock();
    _lastFailure = null;
    _primarySuccess = null;
  }

  static const residence = Duration(minutes: 15);
  static const retry = Duration(minutes: 1);
  static const validation = Duration(minutes: 5);

  bool _eligible(String url, DateTime now) =>
      !(_blocked[url]?.isAfter(now) ?? false);

  void _exclude(String url, WalletPirPingSample result, DateTime now) {
    samples[url] = result;
    _blocked[url] = now.add(
      result.status == WalletPirPingStatus.incompatible ? validation : retry,
    );
  }

  /// Each candidate costs four bounded requests. Limit server fanout even
  /// when the published list grows. A stalled candidate cannot delay a cold
  /// start indefinitely.
  Future<Map<String, WalletPirPingSample>> _measure(
    List<String> targets,
  ) async {
    final batch = <String, WalletPirPingSample>{};
    if (targets.isEmpty) return batch;
    final done = _round = Completer<void>();
    void stop() {
      if (!done.isCompleted) done.complete();
    }

    final deadline = Timer(Duration(seconds: tor ? 25 : 11), stop);
    final queue = targets.iterator;
    Future<void> worker() async {
      while (!cancelled && !done.isCompleted && queue.moveNext()) {
        final url = queue.current;
        try {
          batch[url] = await probe(url, done.future);
        } catch (_) {
          batch[url] = const WalletPirPingSample.unavailable();
        }
      }
    }

    try {
      await Future.any([
        Future.wait([for (var i = 0; i < (tor ? 2 : 4); i++) worker()]),
        done.future,
      ]);
      return Map.of(batch);
    } finally {
      _round = null;
      deadline.cancel();
      stop();
    }
  }

  /// Ignore a small publication gap. A large gap must persist over two
  /// samples, and an alternative must dominate across all three products.
  void _checkLag(Map<String, WalletPirPingSample> batch, DateTime now) {
    if (batch.length < 2) return;
    for (final url in batch.keys.toList()) {
      final a = batch[url]!.heights;
      final lag =
          a.isNotEmpty &&
          batch.values.any((other) {
            final b = other.heights;
            if (b.length != a.length) return false;
            var ahead = false;
            for (var i = 0; i < a.length; i++) {
              if (b[i] < a[i]) return false;
              if (b[i] - a[i] > 10) ahead = true;
            }
            return ahead;
          });
      if (!lag) {
        _behind.remove(url);
      } else if (now.difference(_behind.putIfAbsent(url, () => now)) >= retry) {
        batch[url] = const WalletPirPingSample.stale();
      }
    }
  }

  Future<String?> choose({
    required List<String> offered,
    required String? active,
    required String? primary,
    required bool automatic,
    required bool custom,
    required bool Function() idle,
    String? hint,
    PirFailures failures = noPirFailures,
  }) async {
    final now = clock();
    final pool = custom ? [?primary] : offered;
    final current = pool.contains(active) ? active : null;
    final preferred = pool.contains(primary) ? primary : null;
    final onBackup =
        !automatic && !custom && current != null && current != primary;
    final compare =
        automatic &&
        (_installed == null || now.difference(_installed!) >= residence) &&
        (_compared == null || now.difference(_compared!) >= residence);
    _nextCheck = now.add(onBackup ? retry : validation);
    if (current != null && (failures.incompatible || failures.count > 0)) {
      final repeated =
          failures.count > 1 ||
          (_lastFailure != null && now.difference(_lastFailure!) < retry);
      _lastFailure = now;
      if (failures.incompatible || repeated) {
        _exclude(
          current,
          failures.incompatible
              ? const WalletPirPingSample.incompatible()
              : const WalletPirPingSample.unavailable(),
          now,
        );
      }
    }

    // A saved URL is a hint, never permission to skip a live preflight.
    final first = current == null ? (automatic ? hint : preferred) : null;
    final batch = <String, WalletPirPingSample>{};
    if (first != null && pool.contains(first) && _eligible(first, now)) {
      batch.addAll(await _measure([first]));
      if (batch[first]?.usable == true) {
        samples.addAll(batch);
        return first;
      }
    }
    if (cancelled) return null;
    // Most checks need just the current server. When on a backup, check
    // the preferred server alongside it so recovery costs no full sweep.
    if (!compare && current != null && _eligible(current, now)) {
      batch.addAll(
        await _measure([
          current,
          if (onBackup && preferred != null && _eligible(preferred, now))
            preferred,
        ]),
      );
      if (cancelled) return null;
    }
    if (batch[current]?.usable != true) {
      final candidates = pool
          .where((u) => !batch.containsKey(u) && _eligible(u, now))
          .toList();
      if (current != null && candidates.remove(current)) {
        candidates.insert(0, current);
      }
      if (onBackup && preferred != null && candidates.remove(preferred)) {
        candidates.insert(0, preferred);
      }
      batch.addAll(await _measure(candidates));
      if (cancelled) return null;
    }
    _checkLag(batch, now);
    samples.addAll(batch);
    for (final entry in batch.entries) {
      if (!entry.value.usable) _exclude(entry.key, entry.value, now);
    }
    final usable = pool.where((url) => batch[url]?.usable == true);
    final best = usable.isEmpty
        ? null
        : usable.reduce(
            (a, b) => batch[a]!.latency! <= batch[b]!.latency! ? a : b,
          );
    if (best == null) {
      _primarySuccess = null;
      _nextCheck = now.add(retry);
      // A transient outage doesn't invalidate an already installed server.
      // Revocation and confirmed incompatibility do.
      return current != null &&
              samples[current]?.status != WalletPirPingStatus.incompatible
          ? current
          : null;
    }
    if (compare) _compared = now;
    if (current == null || !usable.contains(current)) {
      _primarySuccess = null;
      if (!automatic) _nextCheck = now.add(retry);
      return automatic ? best : usable.first;
    }
    if (onBackup) {
      if (preferred == null || !usable.contains(preferred)) {
        _primarySuccess = null;
      } else if (_primarySuccess != null &&
          now.difference(_primarySuccess!) >= retry &&
          idle()) {
        return preferred;
      } else {
        _primarySuccess ??= now;
      }
    }
    if (!compare || best == current || !idle()) {
      return current;
    }
    final old = batch[current]!.latency!;
    final next = batch[best]!.latency!;
    final margin = Duration(milliseconds: tor ? 150 : 100);
    return old - next >= margin &&
            next.inMicroseconds * 10 <= old.inMicroseconds * 7
        ? best
        : current;
  }
}

import 'dart:async';

import 'wallet_pir_latency.dart';

/// Only product bits and a receipt leave Rust. Multiple requests in a
/// recovery round cannot add multiple strikes for the same service.
class PirHealth {
  const PirHealth({
    required this.receipt,
    this.outage = false,
    this.incompatible = false,
    this.refused = 0,
    this.succeeded = 0,
    this.behind = 0,
  });
  final int receipt;
  final bool outage;
  final bool incompatible;
  final int refused;
  final int succeeded;
  final int behind;
  bool get successOnly =>
      !outage && !incompatible && refused == 0 && behind == 0;
}

/// Query evidence survives list refreshes and pause/resume. A public
/// metadata response is never proof that a real query succeeded.
class WalletPirEvidence {
  final incompatibleUntil = <String, DateTime>{};
  int _refused = 0;
  int _behind = 0;
  int _lastReceipt = 0;
  bool _failed = false;
  bool _checkCoverage = false;

  void resetRequests() {
    _refused = 0;
    _behind = 0;
    _lastReceipt = 0;
    _failed = false;
    _checkCoverage = false;
  }

  void record(String active, PirHealth event, DateTime now) {
    if (event.receipt == _lastReceipt) return;
    _lastReceipt = event.receipt;
    _refused &= ~event.succeeded;
    _behind &= ~event.succeeded;
    _failed = event.outage || (_refused & event.refused) != 0;
    _checkCoverage = (_behind & event.behind) != 0;
    _refused |= event.refused;
    _behind |= event.behind;
    if (event.incompatible) {
      incompatibleUntil.removeWhere((_, until) => !until.isAfter(now));
      incompatibleUntil[active] = now.add(const Duration(minutes: 30));
    }
  }
}

/// In-memory evidence for a single network route and user preference. The
/// caller replaces this object on cancellation, so late replies cannot
/// satisfy a new choice. No height or compatibility proof survives restart.
class WalletPirSelection {
  WalletPirSelection({
    required this.probe,
    required this.clock,
    required this.tor,
    required this.evidence,
    DateTime? installed,
    DateTime? compared,
  }) : _installed = installed,
       _compared = compared;

  final WalletPirEvidence evidence;

  final WalletPirServerProbe probe;
  final DateTime Function() clock;
  final bool tor;
  Completer<void>? _round;
  bool _cancelled = false;
  final _blocked = <String, DateTime>{};
  final samples = <String, WalletPirPingSample>{};
  final _stalled = <int, ({int height, DateTime since})>{};
  final _lag = <int, DateTime>{};
  String? _pending;
  bool _requiresIdle = false;

  // Storage can yield long enough for another sync to start. Confirm
  // again immediately before the applier takes its synchronous pause.
  bool deferIfBusy(String? target, bool Function() idle) {
    if (!_requiresIdle || idle()) return false;
    _pending = target;
    return true;
  }

  DateTime? get compared => _compared;
  String? _warmBase;
  DateTime? _installed;
  DateTime? _compared;
  DateTime? _nextCheck;
  DateTime? _primarySuccess;

  bool get cancelled => _cancelled;
  void cancel() {
    _cancelled = true;
    final round = _round;
    if (round != null && !round.isCompleted) round.complete();
  }

  bool due(bool Function() idle) {
    final now = clock();
    return _nextCheck == null ||
        !now.isBefore(_nextCheck!) ||
        (_pending != null && _canMove(now) && idle());
  }

  bool _canMove(DateTime now) =>
      _warmBase != null ||
      _installed == null ||
      now.difference(_installed!) >= residence;

  void applied(String? active) {
    _installed = clock();
    if (active != _warmBase) _warmBase = null;
    _requiresIdle = false;
    _primarySuccess = null;
    _pending = null;
    _stalled.clear();
    _lag.clear();
    final sample = samples[active];
    if (sample != null) _stopped(sample, clock());
  }

  static const residence = Duration(minutes: 15);
  static const retry = Duration(minutes: 1);
  static const validation = Duration(minutes: 5);
  static const maxHintAge = Duration(hours: 12);

  bool _eligible(String url, DateTime now) {
    if (evidence.incompatibleUntil[url]?.isAfter(now) ?? false) {
      samples[url] = const WalletPirPingSample.incompatible();
      return false;
    }
    return !(_blocked[url]?.isAfter(now) ?? false);
  }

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

  // Heights are ordered Enhance, Status, Receiver, Transparent. Zero means
  // unknown. Compare a service only against its counterpart on another base.
  bool _stopped(WalletPirPingSample sample, DateTime now) {
    var stalled = false;
    for (var i = 0; i < sample.heights.length; i++) {
      final height = sample.heights[i];
      if (height == 0) continue;
      final old = _stalled[i];
      if (old == null || old.height != height) {
        _stalled[i] = (height: height, since: now);
      } else if (now.difference(old.since) >= validation) {
        stalled = true;
      }
    }
    return stalled;
  }

  Set<int> _gaps(
    WalletPirPingSample? current,
    WalletPirPingSample? alternative,
  ) {
    final a = current?.heights ?? const <int>[];
    final b = alternative?.heights ?? const <int>[];
    return {
      for (var i = 0; i < a.length && i < b.length; i++)
        if (a[i] != 0 && b[i] - a[i] > 10) i,
    };
  }

  bool _checkLag(
    String current,
    Map<String, WalletPirPingSample> batch,
    DateTime now,
  ) {
    final gaps = <int>{};
    for (final sample in batch.values) {
      gaps.addAll(_gaps(batch[current], sample));
    }
    _lag.removeWhere((product, _) => !gaps.contains(product));
    for (final product in gaps) {
      _lag.putIfAbsent(product, () => now);
    }
    if (_lag.isNotEmpty) _nextCheck = now.add(retry);
    return _lag.values.any((since) => now.difference(since) >= retry);
  }

  Future<String?> choose({
    required List<String> offered,
    required String? active,
    required String? primary,
    required bool automatic,
    required bool custom,
    required bool Function() idle,
    String? hint,
    PirHealth? event,
  }) async {
    final now = clock();
    _requiresIdle = false;
    final pool = custom ? [?primary] : offered;
    final current = pool.contains(active) ? active : null;
    final preferred = pool.contains(primary) ? primary : null;
    final onBackup =
        !automatic && !custom && current != null && current != primary;
    _nextCheck = now.add(onBackup ? retry : validation);
    if (automatic && _compared != null) {
      final deadline = _compared!.add(residence);
      if (deadline.isAfter(now) && deadline.isBefore(_nextCheck!)) {
        _nextCheck = deadline;
      }
    }
    if (current != null && event != null) {
      evidence.record(current, event, now);
      if (evidence._failed && !event.incompatible) {
        _exclude(current, const WalletPirPingSample.unavailable(), now);
      }
    }

    final batch = <String, WalletPirPingSample>{};
    final first = current == null
        ? (automatic ? (_compared == null ? null : hint) : preferred)
        : null;
    if (first != null && pool.contains(first) && _eligible(first, now)) {
      batch.addAll(await _measure([first]));
      if (cancelled) return null;
      final sample = batch[first];
      if (sample != null && sample.usable) {
        samples.addAll(batch);
        _stopped(sample, now);
        if (automatic) {
          // Reuse is provisional: a restart must not reset the benchmark clock.
          _warmBase = first;
          if (_slow(sample)) _nextCheck = now;
        }
        return first;
      }
    }
    var sweep =
        automatic &&
        (_pending != null ||
            _compared == null ||
            now.difference(_compared!) >= residence);
    if (current != null && !sweep && _eligible(current, now)) {
      batch.addAll(
        await _measure([
          current,
          if (onBackup && preferred != null && _eligible(preferred, now))
            preferred,
        ]),
      );
      if (cancelled) return null;
      final sample = batch[current];
      if (sample != null && sample.usable && !custom) {
        final stalled = _stopped(sample, now);
        sweep =
            _lag.isNotEmpty ||
            stalled ||
            (automatic && _slow(sample)) ||
            (event != null && evidence._checkCoverage);
      }
    }
    if (sweep || batch[current]?.usable != true) {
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
      if (automatic && batch.values.any((sample) => sample.usable)) {
        _compared = now;
      }
    }
    final lagging =
        current != null &&
        !custom &&
        batch[current]?.usable == true &&
        batch.length > 1 &&
        _checkLag(current, batch, now);
    final usable = pool.where((url) => batch[url]?.usable == true).toList();
    if (lagging) {
      // Never switch to another equally stalled endpoint. The replacement
      // must improve the product that triggered the confirmed lag.
      usable.removeWhere(
        (url) => !_gaps(
          batch[current],
          batch[url],
        ).any((i) => _lag[i] != null && now.difference(_lag[i]!) >= retry),
      );
      batch[current] = const WalletPirPingSample.stale();
    }
    samples.addAll(batch);
    for (final entry in batch.entries) {
      if (!entry.value.usable) _exclude(entry.key, entry.value, now);
    }
    _pending = null;
    if (usable.isEmpty) {
      _primarySuccess = null;
      _nextCheck = now.add(retry);
      return current != null &&
              samples[current]?.status != WalletPirPingStatus.incompatible
          ? current
          : null;
    }
    final best = usable.reduce(
      (a, b) => batch[a]!.latency! <= batch[b]!.latency! ? a : b,
    );
    if (current == null || !usable.contains(current)) {
      _primarySuccess = null;
      final chosen = automatic ? best : usable.first;
      if (!automatic && chosen != primary) _nextCheck = now.add(retry);
      _stopped(batch[chosen]!, now);
      return chosen;
    }
    if (onBackup) {
      if (preferred == null ||
          !usable.contains(preferred) ||
          _gaps(batch[preferred], batch[current]).isNotEmpty) {
        _primarySuccess = null;
      } else if (_primarySuccess != null &&
          now.difference(_primarySuccess!) >= retry &&
          idle()) {
        _requiresIdle = true;
        return preferred;
      } else {
        _primarySuccess ??= now;
      }
    }
    if (!automatic ||
        best == current ||
        _gaps(batch[best], batch[current]).isNotEmpty) {
      return current;
    }
    final old = batch[current]!.latency!;
    final next = batch[best]!.latency!;
    if (old - next < Duration(milliseconds: tor ? 150 : 100) ||
        next.inMicroseconds * 10 > old.inMicroseconds * 7) {
      return current;
    }
    if (!_canMove(now) || !idle()) {
      // Re-probe on the first idle health tick, even if the benchmark
      // interval has not elapsed. Never install an old sample.
      _pending = best;
      return current;
    }
    _requiresIdle = true;
    return best;
  }

  bool _slow(WalletPirPingSample sample) =>
      sample.latency! >= Duration(seconds: tor ? 5 : 2);
}

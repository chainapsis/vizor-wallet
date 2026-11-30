import 'dart:async';
import 'dart:collection';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/config/rpc_endpoint_config.dart';
import 'automatic_rpc_endpoint_selection.dart';

const giftCardBirthdayLookback = 10;
const giftCardBirthdayTolerance = 5;
const giftCardBirthdayProofMaxAge = Duration(minutes: 1);

/// Gift issuance can wait for corroboration longer than latency-oriented
/// Automatic selection. Custom never uses these public-probe budgets.
class GiftCardBirthdaySettings {
  const GiftCardBirthdaySettings({
    this.directBudget = const Duration(seconds: 30),
    this.torBudget = const Duration(seconds: 60),
    this.directProbeTimeout = const Duration(seconds: 10),
    this.torProbeTimeout = const Duration(seconds: 20),
    this.observationMaxAge = const Duration(seconds: 5),
  });

  final Duration directBudget;
  final Duration torBudget;
  final Duration directProbeTimeout;
  final Duration torProbeTimeout;
  final Duration observationMaxAge;
}

final giftCardBirthdaySettingsProvider = Provider<GiftCardBirthdaySettings>(
  (_) => const GiftCardBirthdaySettings(),
);

enum GiftCardBirthdayEvidence { independentOperators, regionalFallback }

/// Retain the actual agreeing tip separately from the buffered/clamped height.
/// Custom has no public proof and must never acquire a scan-floor policy.
class GiftCardBirthdayResult {
  const GiftCardBirthdayResult({required this.height, this.verifiedTip});

  final BigInt height;
  final BigInt? verifiedTip;
}

/// Public chain observations only; contains no wallet or Gift Card identity.
class GiftCardBirthdayProof {
  const GiftCardBirthdayProof(
    this.tip,
    this.observedAt, {
    required this.evidence,
  });
  final BigInt tip;
  final DateTime observedAt;
  final GiftCardBirthdayEvidence evidence;

  BigInt birthday(BigInt activation) {
    final buffered = tip - BigInt.from(giftCardBirthdayLookback);
    return buffered < activation ? activation : buffered;
  }
}

/// Prefer independent operators; only absence of usable independent replies
/// permits fallback to two explicit regions of one operator. Every host uses
/// the full-response native probe, never the 250 ms first-success race.
Future<GiftCardBirthdayProof> verifyGiftCardBirthday({
  required List<RpcEndpointConfig> candidates,
  required List<RpcEndpointCandidateSample> observations,
  required BigInt minimumTip,
  required String network,
  required bool tor,
  required Duration budget,
  required Duration probeTimeout,
  required Duration maxAge,
  required DateTime Function() now,
  required RpcEndpointCandidatesProbe probe,
  required void Function(String) cancelProbe,
  required Future<void> cancelled,
  required void Function() requireCurrent,
  required String selectionPrefix,
  String? preferredUrl,
  int rotation = 0,
  Set<String> recentFailures = const {},
  Duration Function()? elapsed,
  void Function(RpcEndpointCandidateSample)? onObservation,
  void Function(String, Object)? onFailure,
}) async {
  final groups = <String, List<String>>{};
  final allowed = <String>{};
  for (final candidate in candidates) {
    if (candidate.networkName != network) continue;
    final url = candidate.normalizedLightwalletdUrl;
    final operator = automaticRpcEndpointOperatorForUrl(url);
    if (operator != null && allowed.add(url)) {
      (groups[operator] ??= []).add(url);
    }
  }
  if (allowed.length < 2) {
    throw StateError('Gift Card birthday requires two eligible endpoints.');
  }
  final samples = <String, RpcEndpointCandidateSample>{};
  // Keep conflict evidence for the entire check even if its receipt ages out.
  // Expiration must not turn a positive disagreement into an absent operator.
  final seenOperators = <String>{};
  bool valid(RpcEndpointCandidateSample sample) =>
      allowed.contains(sample.url) &&
      isValidAutomaticRpcEndpointHeight(sample.height) &&
      sample.height >= minimumTip &&
      isRecentEndpointObservation(sample.observedAt, now(), maxAge);
  void remember(RpcEndpointCandidateSample sample) {
    if (!valid(sample)) return;
    seenOperators.add(automaticRpcEndpointOperatorForUrl(sample.url)!);
    final previous = samples[sample.url];
    if (previous == null ||
        !sample.observedAt!.isBefore(previous.observedAt!)) {
      samples[sample.url] = sample;
    }
  }

  GiftCardBirthdayProof? agreement({required bool allowRegional}) {
    final fresh = samples.values.where(valid).toList();
    GiftCardBirthdayProof? regional;
    for (var i = 0; i < fresh.length; i++) {
      for (var j = i + 1; j < fresh.length; j++) {
        final a = fresh[i];
        final b = fresh[j];
        if ((a.height - b.height).abs() >
            BigInt.from(giftCardBirthdayTolerance)) {
          continue;
        }
        final independent =
            automaticRpcEndpointOperatorForUrl(a.url) !=
            automaticRpcEndpointOperatorForUrl(b.url);
        final region = rpcEndpointVerificationRegionForUrl(a.url);
        final otherRegion = rpcEndpointVerificationRegionForUrl(b.url);
        final distinctRegions =
            region != null && otherRegion != null && region != otherRegion;
        if (!independent &&
            (!allowRegional || seenOperators.length != 1 || !distinctRegions)) {
          continue;
        }
        final proof = GiftCardBirthdayProof(
          a.height < b.height ? a.height : b.height,
          a.observedAt!.isBefore(b.observedAt!) ? a.observedAt! : b.observedAt!,
          evidence: independent
              ? GiftCardBirthdayEvidence.independentOperators
              : GiftCardBirthdayEvidence.regionalFallback,
        );
        if (independent) return proof;
        regional = proof;
      }
    }
    return regional;
  }

  requireCurrent();
  for (final sample in observations) {
    remember(sample);
  }
  final cached = agreement(allowRegional: false);
  if (cached != null) return cached;

  // Recent successful observations also provide ordering hints, without making
  // their older heights eligible for the five-second agreement window.
  final health = <String, RpcEndpointCandidateSample>{};
  for (final sample in observations) {
    if (allowed.contains(sample.url) &&
        isRecentEndpointObservation(
          sample.observedAt,
          now(),
          const Duration(minutes: 5),
        )) {
      health[sample.url] = sample;
    }
  }
  List<T> rotate<T>(List<T> items) {
    if (items.isEmpty) return items;
    final offset = rotation % items.length;
    return [...items.skip(offset), ...items.take(offset)];
  }

  final operators = rotate(groups.keys.toList());
  final preferredOperator = automaticRpcEndpointOperatorForUrl(
    preferredUrl ?? '',
  );
  if (operators.remove(preferredOperator)) {
    operators.insert(0, preferredOperator!);
  }
  final order = <String>[];
  for (final operator in operators) {
    final hosts = rotate(groups[operator]!);
    final tie = {for (var i = 0; i < hosts.length; i++) hosts[i]: i};
    hosts.sort((a, b) {
      final failed = (recentFailures.contains(a) ? 1 : 0).compareTo(
        recentFailures.contains(b) ? 1 : 0,
      );
      if (failed != 0) return failed;
      final preferred = (a == preferredUrl ? 0 : 1).compareTo(
        b == preferredUrl ? 0 : 1,
      );
      if (preferred != 0) return preferred;
      final ha = health[a];
      final hb = health[b];
      if (ha != null && hb != null) {
        final latency = ha.latency.compareTo(hb.latency);
        if (latency != 0) return latency;
      } else if (ha != null || hb != null) {
        return ha != null ? -1 : 1;
      }
      return tie[a]!.compareTo(tie[b]!);
    });
    order.addAll(hosts);
  }
  final tie = {for (var i = 0; i < order.length; i++) order[i]: i};
  final watch = Stopwatch()..start();
  // Monotonic time bounds network work independently of receipt timestamps.
  final elapsedNow = elapsed ?? () => watch.elapsed;
  final independentDeadline = Duration(
    microseconds: budget.inMicroseconds ~/ 2,
  );
  final attempted = <String>{};
  final attemptedOperators = <String>{};
  final phaseAttempted = <String>{};
  final refreshedReceipts = <String, DateTime>{};
  final operatorAttempts = <String, int>{};
  final active = <String, String>{};
  final activeUrls = <String>{};
  final completed = Queue<_GiftCardProbeResult>();
  final stop = Completer<void>();
  Completer<void>? changed;
  var regional = false;
  var sequence = 0;
  final concurrency = tor ? 2 : 3;

  void allowRegional() {
    regional = true;
    phaseAttempted.clear();
    operatorAttempts.clear();
    // Keep active requests and their original deadlines across this transition.
    for (final url in activeUrls) {
      final op = automaticRpcEndpointOperatorForUrl(url)!;
      operatorAttempts[op] = (operatorAttempts[op] ?? 0) + 1;
    }
  }

  bool needsRefresh(String url) {
    final sample = samples[url];
    return sample != null &&
        !valid(sample) &&
        refreshedReceipts[url] != sample.observedAt;
  }

  String? next() {
    final fresh = samples.values.where(valid).toList();
    final freshOperators = fresh
        .map((s) => automaticRpcEndpointOperatorForUrl(s.url)!)
        .toSet();
    final freshRegions = fresh
        .map((s) => rpcEndpointVerificationRegionForUrl(s.url))
        .whereType<RpcEndpointVerificationRegion>()
        .toSet();
    final activeOperators = activeUrls
        .map(automaticRpcEndpointOperatorForUrl)
        .toSet();
    final eligible = order.where((url) {
      if (activeUrls.contains(url) ||
          (samples[url] != null && valid(samples[url]!)) ||
          (phaseAttempted.contains(url) && !needsRefresh(url))) {
        return false;
      }
      final op = automaticRpcEndpointOperatorForUrl(url);
      // One in-flight request per operator until regional fallback opens.
      return regional ||
          (!freshOperators.contains(op) && !activeOperators.contains(op));
    }).toList();
    int purpose(String url) {
      final op = automaticRpcEndpointOperatorForUrl(url)!;
      if (!regional) return needsRefresh(url) ? 0 : 1;
      if (seenOperators.length == 1 && seenOperators.contains(op)) {
        final region = rpcEndpointVerificationRegionForUrl(url);
        if (region != null && !freshRegions.contains(region)) return 0;
        return region != null ? 1 : 3;
      }
      return 2;
    }

    eligible.sort((a, b) {
      final oa = automaticRpcEndpointOperatorForUrl(a)!;
      final ob = automaticRpcEndpointOperatorForUrl(b)!;
      // An untried independent operator always gets a turn before refreshes.
      final first = (attemptedOperators.contains(oa) ? 1 : 0).compareTo(
        attemptedOperators.contains(ob) ? 1 : 0,
      );
      if (!regional && first != 0) return first;
      final fair = (operatorAttempts[oa] ?? 0).compareTo(
        operatorAttempts[ob] ?? 0,
      );
      final goal = purpose(a).compareTo(purpose(b));
      if (goal != 0) return goal;
      if (fair != 0) return fair;
      final repeat = (attempted.contains(a) ? 1 : 0).compareTo(
        attempted.contains(b) ? 1 : 0,
      );
      return repeat != 0 ? repeat : tie[a]!.compareTo(tie[b]!);
    });
    return eligible.isEmpty ? null : eligible.first;
  }

  Future<void> request(String url, String id, Duration timeout) async {
    late final _GiftCardProbeResult result;
    try {
      final replies = await Future.any([
        probe(
          urls: [url],
          network: network,
          selectionId: id,
          probeTimeout: timeout,
          totalTimeout: timeout,
          maxConcurrency: 1,
        ),
        cancelled.then<List<RpcEndpointCandidateSample>>(
          (_) => throw StateError('Gift Card birthday check cancelled.'),
        ),
        stop.future.then<List<RpcEndpointCandidateSample>>(
          (_) => throw StateError('Gift Card birthday check ended.'),
        ),
      ]).timeout(timeout);
      result = _GiftCardProbeResult(id, url, replies, null, elapsedNow());
    } catch (error) {
      result = _GiftCardProbeResult(id, url, const [], error, elapsedNow());
    } finally {
      cancelProbe(id);
    }
    if (!stop.isCompleted) {
      completed.add(result);
      if (changed case final signal? when !signal.isCompleted) {
        signal.complete();
      }
    }
  }

  try {
    while (true) {
      requireCurrent();
      // Drain all received replies before regional agreement so an already
      // received independent conflict cannot be hidden in the completion queue.
      while (completed.isNotEmpty) {
        final result = completed.removeFirst();
        active.remove(result.id);
        activeUrls.remove(result.url);
        if (result.completedAt > budget) continue;
        if (result.error != null) {
          onFailure?.call(result.url, result.error!);
          continue;
        }
        for (final sample in result.replies) {
          if (sample.url == result.url && valid(sample)) {
            remember(sample);
            onObservation?.call(sample);
          }
        }
      }
      if (!regional && elapsedNow() >= independentDeadline) allowRegional();
      final proof = agreement(allowRegional: regional);
      if (proof != null) return proof;
      // A busy event loop may resume after the deadline with timely replies
      // already queued. Drain and compare them first, then stop new work. The
      // ordinary five-second receipt-age check still applies when comparing.
      if (elapsedNow() >= budget) break;
      while (active.length < concurrency) {
        final remaining = budget - elapsedNow();
        if (remaining <= Duration.zero) break;
        final url = next();
        if (url == null) break;
        final op = automaticRpcEndpointOperatorForUrl(url)!;
        final unstarted = groups.keys
            .where((op) => !attemptedOperators.contains(op))
            .length;
        // Reserve time for queued operators on Tor and another regional wave.
        // Use the whole remaining budget; a phase switch must not cut a read.
        final waves = regional
            ? 2
            : ((unstarted + active.length + concurrency - 1) ~/ concurrency)
                  .clamp(1, 3);
        final share = Duration(microseconds: remaining.inMicroseconds ~/ waves);
        final timeout = probeTimeout < share ? probeTimeout : share;
        if (timeout <= Duration.zero) break;
        final id = '$selectionPrefix-gift-birthday-${sequence++}';
        if (needsRefresh(url)) {
          refreshedReceipts[url] = samples[url]!.observedAt!;
        }
        phaseAttempted.add(url);
        attempted.add(url);
        attemptedOperators.add(op);
        operatorAttempts[op] = (operatorAttempts[op] ?? 0) + 1;
        activeUrls.add(url);
        active[id] = url;
        unawaited(request(url, id, timeout));
      }
      if (active.isEmpty) {
        if (!regional) {
          // Exhausted independent work can fall back without an idle wait.
          allowRegional();
          continue;
        }
        break;
      }
      var wait = budget - elapsedNow();
      if (wait <= Duration.zero) break;
      if (!regional && independentDeadline - elapsedNow() < wait) {
        wait = independentDeadline - elapsedNow();
      }
      if (active.length < concurrency) {
        // Wake when a fresh receipt expires, even while a slower peer is still
        // pending. Re-read it rather than accepting an old height as fresh.
        final currentTime = now();
        for (final sample in samples.values.where(valid)) {
          if (activeUrls.contains(sample.url)) continue;
          final untilExpiry = sample.observedAt!
              .add(maxAge)
              .difference(currentTime);
          if (untilExpiry > Duration.zero && untilExpiry < wait) {
            wait = untilExpiry;
          }
        }
      }
      final signal = Completer<void>();
      changed = signal;
      final timer = Timer(wait, () {
        if (!signal.isCompleted) signal.complete();
      });
      try {
        await Future.any([signal.future, cancelled]);
      } finally {
        timer.cancel();
        changed = null;
      }
    }
    requireCurrent();
    throw StateError(
      'Could not confirm the Gift Card birthday with eligible endpoints.',
    );
  } finally {
    stop.complete();
    for (final id in active.keys.toList()) {
      cancelProbe(id);
    }
  }
}

class _GiftCardProbeResult {
  const _GiftCardProbeResult(
    this.id,
    this.url,
    this.replies,
    this.error,
    this.completedAt,
  );
  final String id;
  final String url;
  final List<RpcEndpointCandidateSample> replies;
  final Object? error;
  final Duration completedAt;
}

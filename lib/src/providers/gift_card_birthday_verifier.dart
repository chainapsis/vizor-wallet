import 'dart:async';

import '../core/config/rpc_endpoint_config.dart';
import 'automatic_rpc_endpoint_selection.dart';

const giftCardBirthdayLookback = 10;
const giftCardBirthdayTolerance = 2;
const giftCardBirthdayProofMaxAge = Duration(minutes: 1);

enum GiftCardBirthdayEvidence { independentOperators, regionalFallback }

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
  final attempted = <String>{};
  var sequence = 0;
  final concurrency = tor ? 2 : 3;

  Future<GiftCardBirthdayProof?> phase({
    required Duration deadline,
    required bool regional,
  }) async {
    final stop = Completer<void>();
    final active = <String, Future<_GiftCardProbeResult>>{};
    final phaseAttempted = <String>{};
    final operatorAttempts = <String, int>{};
    final activeUrls = <String>{};
    final firstOperators = <String>{};
    final pendingOperators = groups.keys
        .where(
          (op) => !samples.values.any(
            (s) => valid(s) && automaticRpcEndpointOperatorForUrl(s.url) == op,
          ),
        )
        .toSet();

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
        if (phaseAttempted.contains(url) || activeUrls.contains(url)) {
          return false;
        }
        final op = automaticRpcEndpointOperatorForUrl(url);
        // Do not race duplicate regions while an independent reply is still
        // pending, or spend priority time re-reading an already fresh operator.
        return regional ||
            (!freshOperators.contains(op) && !activeOperators.contains(op));
      }).toList();
      int purpose(String url) {
        final op = automaticRpcEndpointOperatorForUrl(url)!;
        if (!regional) return freshOperators.contains(op) ? 1 : 0;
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
        final fair = (operatorAttempts[oa] ?? 0).compareTo(
          operatorAttempts[ob] ?? 0,
        );
        // Independent phase gives every operator a first opportunity. Regional
        // phase prioritizes the sole responsive operator's missing regions, but
        // otherwise also spreads slots across equally useful operators.
        if (!regional && fair != 0) return fair;
        final goal = purpose(a).compareTo(purpose(b));
        if (goal != 0) return goal;
        if (regional && fair != 0) return fair;
        final repeat = (attempted.contains(a) ? 1 : 0).compareTo(
          attempted.contains(b) ? 1 : 0,
        );
        return repeat != 0 ? repeat : tie[a]!.compareTo(tie[b]!);
      });
      return eligible.isEmpty ? null : eligible.first;
    }

    Future<_GiftCardProbeResult> request(
      String url,
      String id,
      Duration timeout,
    ) async {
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
            (_) => throw StateError('Gift Card birthday phase ended.'),
          ),
        ]).timeout(timeout);
        return _GiftCardProbeResult(id, url, replies, null);
      } catch (error) {
        return _GiftCardProbeResult(id, url, const [], error);
      } finally {
        cancelProbe(id);
      }
    }

    try {
      while (watch.elapsed < deadline) {
        requireCurrent();
        final proof = agreement(allowRegional: regional);
        if (proof != null) return proof;
        while (active.length < concurrency) {
          final remaining = deadline - watch.elapsed;
          if (remaining <= Duration.zero) break;
          final url = next();
          if (url == null) break;
          final op = automaticRpcEndpointOperatorForUrl(url)!;
          // Reserve time for queued operators on Tor and at least one further
          // wave of regions in the fallback phase. A retry never owns a slot.
          final unstarted = pendingOperators.difference(firstOperators).length;
          final waves = regional
              ? 2
              : ((unstarted + active.length + concurrency - 1) ~/ concurrency)
                    .clamp(1, 3);
          final share = Duration(
            microseconds: remaining.inMicroseconds ~/ waves,
          );
          final timeout = probeTimeout < share ? probeTimeout : share;
          if (timeout <= Duration.zero) break;
          final id = '$selectionPrefix-gift-birthday-${sequence++}';
          phaseAttempted.add(url);
          attempted.add(url);
          firstOperators.add(op);
          operatorAttempts[op] = (operatorAttempts[op] ?? 0) + 1;
          activeUrls.add(url);
          active[id] = request(url, id, timeout);
        }
        if (active.isEmpty) break;
        final remaining = deadline - watch.elapsed;
        if (remaining <= Duration.zero) break;
        final result = await Future.any([
          ...active.values,
          cancelled.then<_GiftCardProbeResult>(
            (_) => throw StateError('Gift Card birthday check cancelled.'),
          ),
        ]).timeout(remaining);
        requireCurrent();
        active.remove(result.id);
        activeUrls.remove(result.url);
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
      return agreement(allowRegional: regional);
    } on TimeoutException {
      requireCurrent();
      return agreement(allowRegional: regional);
    } finally {
      stop.complete();
      for (final id in active.keys.toList()) {
        cancelProbe(id);
      }
    }
  }

  // Preserve half the wall budget for alternate regions and fresh comparisons.
  final independent = await phase(
    deadline: Duration(microseconds: budget.inMicroseconds ~/ 2),
    regional: false,
  );
  if (independent != null) return independent;
  requireCurrent();
  final fallback = await phase(deadline: budget, regional: true);
  if (fallback != null) return fallback;
  throw StateError(
    'Could not confirm the Gift Card birthday with eligible endpoints.',
  );
}

class _GiftCardProbeResult {
  const _GiftCardProbeResult(this.id, this.url, this.replies, this.error);
  final String id;
  final String url;
  final List<RpcEndpointCandidateSample> replies;
  final Object? error;
}

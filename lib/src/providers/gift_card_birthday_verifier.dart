import 'dart:async';

import '../core/config/rpc_endpoint_config.dart';
import 'automatic_rpc_endpoint_selection.dart';

const giftCardBirthdayLookback = 10;
const giftCardBirthdayTolerance = 2;

// Reusing completed agreement only adds a small amount of forward scanning.
// Individual observations must still pass the separate five-second comparison.
const giftCardBirthdayProofMaxAge = Duration(minutes: 1);

/// Public chain observations only; contains no wallet or Gift Card identity.
class GiftCardBirthdayProof {
  const GiftCardBirthdayProof(this.tip, this.observedAt);
  final BigInt tip;
  final DateTime observedAt;

  BigInt birthday(BigInt activation) {
    final buffered = tip - BigInt.from(giftCardBirthdayLookback);
    return buffered < activation ? activation : buffered;
  }
}

/// Mandatory independent-operator agreement, unlike latency-oriented selection.
/// Each native call probes one host with waitForAll, so a fast singleton cannot
/// end another operator's request at the ordinary 250 ms comparison deadline.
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
}) async {
  final groups = <String, List<RpcEndpointConfig>>{};
  final allowed = <String>{};
  for (final candidate in candidates) {
    if (candidate.networkName != network) continue;
    final url = candidate.normalizedLightwalletdUrl;
    final operator = automaticRpcEndpointOperatorForUrl(url);
    if (operator != null && allowed.add(url)) {
      (groups[operator] ??= []).add(candidate);
    }
  }
  if (groups.length < 2) {
    throw StateError('Gift Card birthday requires two independent operators.');
  }
  final samples = <String, RpcEndpointCandidateSample>{};
  bool valid(RpcEndpointCandidateSample sample) =>
      allowed.contains(sample.url) &&
      isValidAutomaticRpcEndpointHeight(sample.height) &&
      sample.height >= minimumTip &&
      isRecentEndpointObservation(sample.observedAt, now(), maxAge);

  void remember(RpcEndpointCandidateSample sample) {
    if (!valid(sample)) return;
    final previous = samples[sample.url];
    if (previous == null ||
        !sample.observedAt!.isBefore(previous.observedAt!)) {
      samples[sample.url] = sample;
    }
  }

  GiftCardBirthdayProof? agreement() {
    final fresh = samples.values.where(valid).toList();
    for (var i = 0; i < fresh.length; i++) {
      for (var j = i + 1; j < fresh.length; j++) {
        final a = fresh[i];
        final b = fresh[j];
        if (automaticRpcEndpointOperatorForUrl(a.url) ==
            automaticRpcEndpointOperatorForUrl(b.url)) {
          continue;
        }
        if ((a.height - b.height).abs() <=
            BigInt.from(giftCardBirthdayTolerance)) {
          return GiftCardBirthdayProof(
            a.height < b.height ? a.height : b.height,
            a.observedAt!.isBefore(b.observedAt!)
                ? a.observedAt!
                : b.observedAt!,
          );
        }
      }
    }
    return null;
  }

  requireCurrent();
  for (final sample in observations) {
    remember(sample);
  }
  final cached = agreement();
  if (cached != null) return cached;

  final watch = Stopwatch()..start();
  final ids = <String>{};
  var finished = false;
  var sequence = 0;
  final events = StreamController<RpcEndpointCandidateSample>();
  final pending = groups.values.toList();
  var nextGroup = 0;
  Future<void> worker() async {
    while (!finished && nextGroup < pending.length) {
      final hosts = pending[nextGroup++];
      // Prefer a new observation from another operator over duplicating one we
      // already have. A failed primary gets one regional retry within the budget.
      if (hosts.any((h) => samples.containsKey(h.normalizedLightwalletdUrl))) {
        continue;
      }
      for (final host in hosts.take(2)) {
        if (finished) return;
        final remaining = budget - watch.elapsed;
        if (remaining <= Duration.zero) return;
        final id = '$selectionPrefix-gift-birthday-${sequence++}';
        ids.add(id);
        try {
          requireCurrent();
          final timeout = probeTimeout < remaining ? probeTimeout : remaining;
          final replies = await Future.any([
            probe(
              urls: [host.normalizedLightwalletdUrl],
              network: network,
              selectionId: id,
              probeTimeout: timeout,
              totalTimeout: timeout,
              maxConcurrency: 1,
            ),
            cancelled.then<List<RpcEndpointCandidateSample>>(
              (_) => throw StateError('Gift Card birthday check cancelled.'),
            ),
          ]).timeout(timeout);
          requireCurrent();
          if (finished) return;
          final matching = replies
              .where((s) => s.url == host.normalizedLightwalletdUrl && valid(s))
              .toList();
          for (final sample in matching) {
            events.add(sample);
          }
          if (matching.isNotEmpty) break;
        } catch (_) {
          // Transport/capacity failures never become uncorroborated success.
          // Route, lock and cancellation are checked by the owner as well.
          if (finished) return;
          try {
            requireCurrent();
          } catch (error, stack) {
            events.addError(error, stack);
            return;
          }
        } finally {
          cancelProbe(id);
          ids.remove(id);
        }
      }
    }
  }

  final workers = List.generate(tor ? 2 : 3, (_) => worker());
  unawaited(Future.wait(workers).whenComplete(() => events.close()));
  final iterator = StreamIterator(events.stream);
  try {
    while (true) {
      requireCurrent();
      final remaining = budget - watch.elapsed;
      if (remaining <= Duration.zero) break;
      final available = await Future.any([
        iterator.moveNext(),
        cancelled.then<bool>(
          (_) => throw StateError('Gift Card birthday check cancelled.'),
        ),
      ]).timeout(remaining);
      requireCurrent();
      if (!available) break;
      remember(iterator.current);
      final proof = agreement();
      if (proof != null) return proof;
    }
    throw StateError(
      'Could not confirm the Gift Card birthday with independent operators.',
    );
  } finally {
    finished = true;
    for (final id in ids.toList()) {
      cancelProbe(id);
    }
    await iterator.cancel();
  }
}

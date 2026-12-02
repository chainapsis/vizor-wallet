import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/account_provider.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../providers/voting/voting_config_provider.dart';
import '../../../providers/voting/voting_home_cache_provider.dart';
import '../../../providers/voting/voting_participation_provider.dart';
import '../../../providers/voting/voting_service_providers.dart';
import '../../../providers/voting/voting_share_tracking_registry_provider.dart';
import '../../../providers/voting/voting_state.dart';
import '../../../providers/voting/voting_submission_job_provider.dart';
import '../../../services/voting/resolved_voting_config_extensions.dart';
import '../../../services/voting/voting_api_client.dart';
import '../voting_flow_models.dart';
import '../voting_resume_plan.dart';
import 'proxy_delegation_models.dart';
import 'proxy_delegation_presentation.dart';
import 'proxy_delegator_client.dart';
import 'proxy_featured_delegates.dart';
import 'proxy_registry_client.dart';

/// Whether [round] was created with proxy delegation: its
/// `proxy_delegation.enabled`, which only such a round carries. Every
/// delegation screen and read waits for it, so a round without it shows no
/// delegation and makes no proxy request. Within such a round zcash_voting
/// still decides availability (see `ProxyDelegatorClient.availability`).
bool isProxyDelegationRound(VotingRoundDetails? round) =>
    switch (round?.rawJson['proxy_delegation']) {
      {'enabled': true} => true,
      _ => false,
    };

/// Clock for every delegator screen, so timing states are testable.
final proxyClockProvider = Provider<DateTime Function()>((_) => DateTime.now);

/// The round's key for the active account, or null while none is active.
/// Every delegator state is keyed by it, so each account has its own and a
/// commit stays with the account its review confirmed.
final proxyActiveSessionKeyProvider = Provider.autoDispose
    .family<VotingSessionKey?, String>((ref, roundId) {
      final account = ref.watch(
        accountProvider.select((accounts) => accounts.value?.activeAccountUuid),
      );
      return account == null
          ? null
          : VotingSessionKey(roundId: roundId, accountUuid: account);
    });

/// zcash_voting's delegator calls pinned to one round and account,
/// whichever account is active, over that account's submission session.
final proxyDelegatorClientProvider = Provider.autoDispose
    .family<ProxyDelegatorClient, VotingSessionKey>(ProxyDelegatorClient.new);

/// Deletes the stored registry state, as account deletion and wallet reset
/// require (plan section 4.4, Deletion).
final proxyRegistryDeletionProvider = Provider<Future<void> Function()>(
  (ref) =>
      () => ref
          .read(votingFileCacheProvider)
          .removeFolder(kProxyRegistryCacheFolder),
);

/// The delegates Vizor features on the wallet network (see
/// [kProxyFeaturedDelegates]).
final proxyFeaturedDelegatesProvider = Provider<List<FeaturedDelegate>>(
  (ref) =>
      kProxyFeaturedDelegates[ref.watch(
        rpcEndpointFailoverProvider.select(
          (state) => state.current.networkName,
        ),
      )] ??
      const [],
);

/// zcash_voting's registry client for the delegator screens, on the wallet
/// network's registry state.
final proxyRegistryClientProvider = Provider<ProxyRegistryClient>((ref) {
  Future<VotingApiClient> voteServers() async {
    final config = await ref.read(votingConfigProvider.future);
    return ref.read(votingApiClientProvider(config.apiServers));
  }

  return ProxyRegistryClient(
    network: ref.watch(
      rpcEndpointFailoverProvider.select((state) => state.current.networkName),
    ),
    featured: ref.watch(proxyFeaturedDelegatesProvider),
    cache: ref.watch(votingFileCacheProvider),
    participation: ref.watch(votingParticipationClientProvider),
    chainGet: (path, query) async =>
        (await voteServers()).getChainAnswer(path, query: query),
    beginWork: () =>
        ref.read(votingShareTrackingRegistryProvider).beginBackgroundWork(),
    clock: ref.watch(proxyClockProvider),
  );
});

/// Retry policy for every fallible delegator provider: none. Each screen
/// offers its own "Try again", and Riverpod's default backoff would keep a
/// failed check loading for about half a minute, hiding states such as the
/// trust-anchor failure.
Duration? proxyNoRetry(int retryCount, Object error) => null;

/// Round facts for the delegator screens.
final proxyRoundContextProvider = FutureProvider.autoDispose
    .family<ProxyRoundContext, VotingSessionKey>((ref, key) {
      return ref.watch(proxyDelegatorClientProvider(key)).roundContext();
    }, retry: proxyNoRetry);

/// The round's committed allocation, or null before delegating.
final proxyAllocationStatusProvider = FutureProvider.autoDispose
    .family<ApiProxyAllocation?, VotingSessionKey>((ref, key) {
      return ref.watch(proxyDelegatorClientProvider(key)).status();
    }, retry: proxyNoRetry);

/// The round's committed allocation as a submission's progress rows show
/// it: from local state alone, so no delegate ballot list is fetched while
/// the ballot is submitted. It reads again each time the submission's plan
/// moves its proxy work, and when the vote job finds a batch refused.
final proxySubmissionProgressProvider = FutureProvider.autoDispose
    .family<ApiProxyAllocation?, VotingSessionKey>((ref, key) {
      ref.watch(
        votingSubmissionJobSessionProvider(key).select((session) {
          final plan = session.value?.roundPlan;
          return (
            plan?.hasProxyWork,
            plan?.immediateDcShares.length,
            [
              for (final step in plan?.nextSteps ?? const [])
                if (isProxyNextStep(step))
                  '${step.kind.name}:${step.bundleIndex}:${step.dcSlot}',
            ].join(','),
          );
        }),
      );
      return ref.watch(proxyDelegatorClientProvider(key)).progress();
    }, retry: proxyNoRetry);

/// Availability for new allocations in the round.
final proxyAvailabilityProvider = FutureProvider.autoDispose
    .family<ProxyAvailability, VotingSessionKey>((ref, key) {
      return ref.watch(proxyDelegatorClientProvider(key)).availability();
    }, retry: proxyNoRetry);

/// What the round screen's delegation line shows.
final proxyEntryKindProvider = FutureProvider.autoDispose
    .family<ProxyEntryKind, VotingSessionKey>((ref, key) async {
      final status = await ref.watch(proxyAllocationStatusProvider(key).future);
      if (status != null) return ProxyEntryKind.locked;
      try {
        final availability = await ref.watch(
          proxyAvailabilityProvider(key).future,
        );
        return proxyEntryKindFor(status: null, availability: availability);
      } on ProxyDelegationError catch (error) {
        if (error.kind == ProxyDelegationErrorKind.cannotVerify) {
          return ProxyEntryKind.cannotVerify;
        }
        rethrow;
      }
    }, retry: proxyNoRetry);

/// PD-2 directory: the delegates Vizor features.
final proxyDirectoryProvider =
    FutureProvider.autoDispose<List<ProxyDelegateListing>>(
      (ref) => ref.watch(proxyRegistryClientProvider).browse(),
      retry: proxyNoRetry,
    );

/// Holds the round screen's delegation draft: the PD-2 to PD-5 selection
/// and split for one round.
class ProxyAllocationDraftNotifier extends Notifier<ProxyAllocationDraft> {
  /// Creates the notifier for [key].
  ProxyAllocationDraftNotifier(this.key);

  /// Round and account the draft belongs to.
  final VotingSessionKey key;

  @override
  ProxyAllocationDraft build() => const ProxyAllocationDraft();

  /// Adds or removes [entry]. Returns false when adding would pass
  /// [kProxyMaxDelegates] or [entry] is suspended or retired.
  bool toggle(ProxyDelegateListing entry) {
    final draft = state;
    if (draft.contains(entry.index)) {
      state = _with([
        for (final delegate in draft.delegates)
          if (delegate.entry.index != entry.index) delegate,
      ]);
      return true;
    }
    if (draft.isFull || entry.blocked) return false;
    state = _with([...draft.delegates, ProxyDraftDelegate(entry: entry)]);
    return true;
  }

  /// Sets how much is delegated in all, split evenly. Ignored while the
  /// user sets each amount.
  void setDelegated(int bps) {
    if (state.custom) return;
    state = _even(state.delegates, bps.clamp(0, kProxyFullBps));
  }

  /// Switches between an even split and amounts per delegate. Each switch
  /// keeps the total delegated.
  void setCustom(bool custom) {
    final draft = state;
    if (custom == draft.custom) return;
    state = custom
        ? ProxyAllocationDraft(
            delegates: draft.delegates,
            custom: true,
            delegatedBps: draft.assignedBps,
          )
        : _even(draft.delegates, draft.assignedBps);
  }

  /// Sets the share of the delegate at [position], while the user sets
  /// each amount.
  void setPercent(int position, int? bps) {
    final delegates = [...state.delegates];
    delegates[position] = delegates[position].withPercent(bps);
    state = _with(delegates);
  }

  /// [delegates] in the current mode: split evenly, or as entered with the
  /// total following them.
  ProxyAllocationDraft _with(List<ProxyDraftDelegate> delegates) {
    if (!state.custom) return _even(delegates, state.delegatedBps);
    return ProxyAllocationDraft(
      delegates: delegates,
      custom: true,
      delegatedBps: delegates.fold(0, (sum, d) => sum + (d.percentBps ?? 0)),
    );
  }

  /// [total] split evenly across [delegates].
  ProxyAllocationDraft _even(List<ProxyDraftDelegate> delegates, int total) {
    final split = proxyEvenSplit(delegates.length, total);
    return ProxyAllocationDraft(
      delegates: [
        for (final (i, delegate) in delegates.indexed)
          delegate.withPercent(split[i]),
      ],
      delegatedBps: total,
    );
  }

  /// Drops the draft, after a commit or when the user removes it.
  void clear() => state = const ProxyAllocationDraft();
}

/// The round's allocation draft for one account. Kept alive across the
/// round, PD-2 to PD-5 and the vote review.
final proxyAllocationDraftProvider =
    NotifierProvider.family<
      ProxyAllocationDraftNotifier,
      ProxyAllocationDraft,
      VotingSessionKey
    >(ProxyAllocationDraftNotifier.new);

/// The planner's preview of the round's draft, or null while the draft has
/// an issue.
final proxyAllocationPreviewProvider = FutureProvider.autoDispose
    .family<ProxyAllocationPreview?, VotingSessionKey>((ref, key) async {
      final draft = ref.watch(proxyAllocationDraftProvider(key));
      if (draft.issue != null) return null;
      return ref
          .watch(proxyDelegatorClientProvider(key))
          .preview(draft.toRequest(key.roundId));
    }, retry: proxyNoRetry);

/// The delegation part of the round's ballot, from the committed allocation
/// or the round screen's draft (see [proxyBallotDelegationFor]).
final proxyBallotDelegationProvider = Provider.autoDispose
    .family<ProxyBallotDelegation?, VotingSessionKey>(
      (ref, key) => proxyBallotDelegationFor(
        status: ref.watch(proxyAllocationStatusProvider(key)).value,
        draft: ref.watch(proxyAllocationDraftProvider(key)),
        preview: ref.watch(proxyAllocationPreviewProvider(key)).value,
      ),
    );

/// The pre-proving registry check of the draft's delegates, one result per
/// delegate in draft order.
final proxyDelegateChecksProvider = FutureProvider.autoDispose
    .family<List<ConfirmedDelegate>, VotingSessionKey>((ref, key) {
      final draft = ref.watch(proxyAllocationDraftProvider(key));
      return ref
          .watch(proxyRegistryClientProvider)
          .check(key.roundId, draft.toRequest(key.roundId).choices);
    }, retry: proxyNoRetry);

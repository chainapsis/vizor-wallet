import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';

class FakeSyncNotifier extends SyncNotifier {
  FakeSyncNotifier([this.initialState]);

  final SyncState? initialState;
  int balanceRefreshes = 0;
  int accountSwitchRefreshes = 0;
  int startSyncs = 0;

  @override
  Future<void> waitForAuthoritativeSpendable({
    required String accountUuid,
    Duration timeout = const Duration(seconds: 30),
    bool requireScanComplete = false,
  }) async {}

  @override
  Future<SyncState> build() async => initialState ?? SyncState();

  void emit(SyncState next) {
    state = AsyncData(next);
  }

  void setSyncState(SyncState nextState) {
    state = AsyncData(nextState);
  }

  /// Publishes a post-sync follow-up update, as the real notifier does for
  /// Rust's `followupUpdated` event.
  void reportFollowupUpdated() =>
      ref.read(syncFollowupProvider.notifier).updated();

  /// Recorded rather than run: the real start reaches Rust, which is not
  /// initialised under widget tests.
  @override
  void startSync({int? latestTipHeight}) {
    startSyncs++;
  }

  /// Widget tests observe recovery scheduling without starting native network work.
  @override
  void continueSwapRecovery() {}

  /// Widget tests observe history check polling without native network work.
  @override
  void pollSwapRecovery() {}

  /// Rounds owed by swap statuses or a server choice, counted without native
  /// network work.
  int swapRecoveryRequests = 0;

  @override
  void requestSwapRecovery() => swapRecoveryRequests++;

  @override
  Future<void> refreshAfterSend() async {
    balanceRefreshes++;
  }

  @override
  Future<void> refreshAfterProposalRelease(String accountUuid) =>
      refreshAfterSend();

  @override
  Future<void> refreshAfterAccountSwitch() async {
    accountSwitchRefreshes++;
    await refreshAfterSend();
  }
}

import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/formatting/sync_status_label.dart';
import 'package:zcash_wallet/src/providers/network_privacy_provider.dart';
import 'package:zcash_wallet/src/providers/sync_failure.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import '../../support/test_l10n.dart';

void main() {
  test('block completion cannot clear an account payment warning', () {
    final missed = SyncState(
      accountUuid: 'first',
      isSyncComplete: true,
      percentage: 1,
      hasBalanceData: true,
      swapCheck: rust_sync.PaymentCheck.failed,
    );
    for (final short in [false, true]) {
      final label = SyncStatusLabel.from(testL10n, missed, shortCatchUp: short);
      expect(label.kind, SyncStatusKind.partial);
      expect(label.semanticsLabel, contains(testL10n.syncPaymentWarning));
    }
    final incoming = missed.scopedToAccount('second');
    expect(incoming.partiallySynced, isFalse);
    expect(
      SyncStatusLabel.from(testL10n, incoming).kind,
      SyncStatusKind.checkingBalance,
    );
    expect(
      missed.withFetchedAccountData(syncComplete: true).partiallySynced,
      isTrue,
    );
    expect(missed.isSyncComplete, isTrue);
  });

  test(
    'a healthy filter lag uses the existing synced label only in isolation',
    () {
      SyncStatusLabel label({
        rust_sync.PaymentCheck? transparent,
        rust_sync.PaymentCheck swap = rust_sync.PaymentCheck.filterLag,
      }) => SyncStatusLabel.from(
        testL10n,
        SyncState(
          isSyncComplete: true,
          percentage: 1,
          hasBalanceData: true,
          swapCheck: swap,
          transparentCheck: transparent,
        ),
      );

      expect(label().kind, SyncStatusKind.synced);
      expect(label().label, testL10n.syncVizorSynced);
      expect(
        label(transparent: rust_sync.PaymentCheck.failed).kind,
        SyncStatusKind.partial,
      );
      expect(
        label(transparent: rust_sync.PaymentCheck.checking).kind,
        SyncStatusKind.checkingBalance,
      );
      expect(
        label(swap: rust_sync.PaymentCheck.filterBehind).kind,
        SyncStatusKind.checkingBalance,
      );
      expect(
        label(swap: rust_sync.PaymentCheck.filterRefresh).kind,
        SyncStatusKind.checkingBalance,
      );
    },
  );

  test('ordinary payment checks have no warning or success label', () {
    final state = SyncState(
      isSyncComplete: true,
      percentage: 1,
      transparentCheck: rust_sync.PaymentCheck.checking,
    );
    expect(
      SyncStatusLabel.from(testL10n, state).label,
      testL10n.syncCheckingBalance,
    );
  });
  test('witness inspection has no percentage and yields to failure', () {
    final sync = SyncState(
      isSyncing: true,
      phase: kSyncPhaseWitnessCheck,
      percentage: 1,
    );
    final status = SyncStatusLabel.from(testL10n, sync, shortCatchUp: true);
    expect(status.kind, SyncStatusKind.syncing);
    expect(status.label, testL10n.commonCheckingEllipsis);
    expect(status.semanticsLabel, status.label);
    expect(
      SyncStatusLabel.from(
        testL10n,
        sync.copyWith(failure: _networkFailure('connection refused')),
      ).kind,
      SyncStatusKind.failed,
    );
    expect(
      SyncStatusLabel.from(
        testL10n,
        sync.copyWith(isSyncing: false, isSyncComplete: true),
      ).kind,
      SyncStatusKind.synced,
    );
  });

  test(
    'Checking uses additional work and still respects failure and Tor priority',
    () {
      final sync = SyncState(
        isSyncing: true,
        percentage: 1,
        checking: const SyncCheckingProgress(
          cycle: 1,
          percentage: 0.25,
          displayTargetPercentage: 0.5,
        ),
      );
      expect(SyncStatusLabel.from(testL10n, sync).label, '25% checking');
      expect(
        SyncStatusLabel.from(testL10n, sync, displayWholePercentage: 40).label,
        '40% checking',
      );
      expect(
        SyncStatusLabel.from(testL10n, sync).semanticsLabel,
        '25% checking',
      );
      expect(
        SyncStatusLabel.from(
          testL10n,
          sync,
          networkPrivacy: _tor(NetworkPrivacyConnectionStatus.connecting),
        ).label,
        testL10n.syncConnectingToTor,
      );
      expect(
        SyncStatusLabel.from(
          testL10n,
          sync.copyWith(failure: _networkFailure('connection refused')),
        ).kind,
        SyncStatusKind.failed,
      );
    },
  );

  test(
    'paused Checking cannot claim completion from the original scan percentage',
    () {
      final sync = SyncState(
        percentage: 1,
        scannedHeight: 200,
        chainTipHeight: 200,
        remainingScanBlocks: 100,
        checking: const SyncCheckingProgress(
          cycle: 1,
          percentage: 0.25,
          displayTargetPercentage: 0.25,
        ),
      );
      expect(SyncStatusLabel.from(testL10n, sync).label, '25% checking');
      expect(
        SyncStatusLabel.from(
          testL10n,
          sync.copyWith(isSyncComplete: true, clearChecking: true),
        ).kind,
        SyncStatusKind.synced,
      );
    },
  );
  test('synced state when complete and idle', () {
    final status = SyncStatusLabel.from(
      testL10n,
      SyncState(percentage: 1.0, isSyncing: false),
    );
    expect(status.kind, SyncStatusKind.synced);
    expect(status.label, 'Vizor is synced');
  });

  test('syncing state carries whole-percent progress capped below 100', () {
    final status = SyncStatusLabel.from(
      testL10n,
      SyncState(isSyncing: true, percentage: 0.5),
      displayWholePercentage: 99,
    );
    expect(status.kind, SyncStatusKind.syncing);
    expect(status.label, '99% Syncing\u2026');
    expect(status.semanticsLabel, '99% Syncing');
  });

  test('a short catch-up of a synced wallet reads as syncing without a '
      'percentage', () {
    final catchUp = SyncState(
      isSyncing: true,
      phase: 'scan',
      startedFromCompletedSync: true,
    );
    expect(
      SyncStatusLabel.from(testL10n, catchUp, displayWholePercentage: 0).label,
      '0% Syncing…',
    );

    final status = SyncStatusLabel.from(
      testL10n,
      catchUp,
      displayWholePercentage: 0,
      shortCatchUp: true,
    );
    // It keeps the synced look.
    expect(status.kind, SyncStatusKind.catchingUp);
    expect(status.label, 'Syncing\u2026');
    expect(status.semanticsLabel, 'Syncing');
  });

  test('checking, failures and Tor failures keep their labels in a short '
      'catch-up', () {
    final checking = SyncState(
      isSyncing: true,
      percentage: 1,
      startedFromCompletedSync: true,
      checking: const SyncCheckingProgress(
        cycle: 1,
        percentage: 0.25,
        displayTargetPercentage: 0.5,
      ),
    );
    expect(
      SyncStatusLabel.from(testL10n, checking, shortCatchUp: true).label,
      '25% checking',
    );
    expect(
      SyncStatusLabel.from(
        testL10n,
        SyncState(failure: _networkFailure('connection refused')),
        shortCatchUp: true,
      ).kind,
      SyncStatusKind.failed,
    );
    expect(
      SyncStatusLabel.from(
        testL10n,
        SyncState(isSyncing: true, phase: 'scan'),
        networkPrivacy: _tor(NetworkPrivacyConnectionStatus.failed),
        shortCatchUp: true,
      ).label,
      testL10n.syncTorFailed,
    );
  });

  test('a short catch-up over a connected Tor route does not flash '
      'connecting', () {
    final preflight = SyncState(
      isSyncing: true,
      phase: kSyncPhasePreflight,
      startedFromCompletedSync: true,
    );
    expect(
      SyncStatusLabel.from(
        testL10n,
        preflight,
        networkPrivacy: _tor(NetworkPrivacyConnectionStatus.connected),
      ).label,
      testL10n.syncConnectingToTor,
    );

    final status = SyncStatusLabel.from(
      testL10n,
      preflight,
      networkPrivacy: _tor(NetworkPrivacyConnectionStatus.connected),
      shortCatchUp: true,
    );
    expect(status.label, testL10n.syncCatchingUp);
    expect(status.semanticsLabel, testL10n.syncCatchingUpSemantics);

    // A Tor route still coming up reads as connecting.
    expect(
      SyncStatusLabel.from(
        testL10n,
        preflight,
        networkPrivacy: _tor(NetworkPrivacyConnectionStatus.connecting),
        shortCatchUp: true,
      ).label,
      testL10n.syncConnectingToTor,
    );
  });

  test('failed state names the failure reason', () {
    final status = SyncStatusLabel.from(
      testL10n,
      SyncState(
        failure: const SyncFailure(
          kind: SyncFailureKind.network,
          rawMessage: 'connection refused',
        ),
      ),
    );
    expect(status.kind, SyncStatusKind.failed);
    expect(status.label, 'Syncing failed. Network error...');
  });

  test('private status coverage failure names private lookup', () {
    final status = SyncStatusLabel.from(
      testL10n,
      SyncState(
        failure: classifySyncFailure('private status coverage incomplete'),
      ),
    );

    expect(status.kind, SyncStatusKind.failed);
    expect(status.label, 'Syncing failed. Private lookup...');
  });

  test('a bootstrapping Tor route reads as connecting, not as synced', () {
    final status = SyncStatusLabel.from(
      testL10n,
      SyncState(percentage: 1.0, isSyncing: false),
      networkPrivacy: _tor(NetworkPrivacyConnectionStatus.connecting),
    );
    expect(status.kind, SyncStatusKind.syncing);
    expect(status.label, testL10n.syncConnectingToTor);
    expect(status.semanticsLabel, testL10n.syncConnectingToTorSemantics);
  });

  test('a bootstrapping Tor route outranks a stale failure', () {
    final status = SyncStatusLabel.from(
      testL10n,
      SyncState(failure: _networkFailure('Tor connection failed')),
      networkPrivacy: _tor(NetworkPrivacyConnectionStatus.connecting),
    );
    expect(status.kind, SyncStatusKind.syncing);
    expect(status.label, testL10n.syncConnectingToTor);
  });

  test('preflight over a connected Tor route still reads as connecting', () {
    final status = SyncStatusLabel.from(
      testL10n,
      SyncState(isSyncing: true, percentage: 0.01, phase: kSyncPhasePreflight),
      displayWholePercentage: 1,
      networkPrivacy: _tor(NetworkPrivacyConnectionStatus.connected),
    );
    expect(status.kind, SyncStatusKind.syncing);
    expect(status.label, testL10n.syncConnectingToTor);
  });

  test('progress over Tor shows the percentage once scanning has begun', () {
    final status = SyncStatusLabel.from(
      testL10n,
      SyncState(isSyncing: true, percentage: 0.4, phase: 'scan'),
      displayWholePercentage: 40,
      networkPrivacy: _tor(NetworkPrivacyConnectionStatus.connected),
    );
    expect(status.label, '40% Syncing…');
  });

  test('direct-route preflight keeps the percentage label', () {
    final status = SyncStatusLabel.from(
      testL10n,
      SyncState(isSyncing: true, percentage: 0.01, phase: kSyncPhasePreflight),
      displayWholePercentage: 1,
      networkPrivacy: const NetworkPrivacyState.off(),
    );
    expect(status.label, '1% Syncing…');
  });

  test('a failed enable with Tor still off leaves the sync state alone', () {
    final status = SyncStatusLabel.from(
      testL10n,
      SyncState(percentage: 1.0, isSyncing: false),
      networkPrivacy: const NetworkPrivacyState(
        torEnabled: false,
        status: NetworkPrivacyConnectionStatus.failed,
      ),
    );
    expect(status.kind, SyncStatusKind.synced);
    expect(status.label, 'Vizor is synced');
  });

  test('an enable that never reached the runtime is not a Tor failure', () {
    final status = SyncStatusLabel.from(
      testL10n,
      SyncState(isSyncing: true, percentage: 0.4, phase: 'scan'),
      displayWholePercentage: 40,
      networkPrivacy: const NetworkPrivacyState(
        torEnabled: false,
        status: NetworkPrivacyConnectionStatus.failed,
        targetTorEnabled: true,
      ),
    );
    expect(status.kind, SyncStatusKind.syncing);
    expect(status.label, '40% Syncing…');
  });

  test('turning Tor off does not read as connecting to it', () {
    final status = SyncStatusLabel.from(
      testL10n,
      SyncState(percentage: 1.0, isSyncing: false),
      networkPrivacy: const NetworkPrivacyState(
        torEnabled: true,
        status: NetworkPrivacyConnectionStatus.connecting,
        targetTorEnabled: false,
      ),
    );
    expect(status.kind, SyncStatusKind.synced);
    expect(status.label, 'Vizor is synced');
  });

  test('a disable that failed to quiesce is not a Tor connection failure', () {
    final status = SyncStatusLabel.from(
      testL10n,
      SyncState(isSyncing: true, percentage: 0.4, phase: 'scan'),
      displayWholePercentage: 40,
      networkPrivacy: const NetworkPrivacyState(
        torEnabled: true,
        status: NetworkPrivacyConnectionStatus.failed,
        targetTorEnabled: false,
      ),
    );
    expect(status.kind, SyncStatusKind.syncing);
    expect(status.label, '40% Syncing…');
  });

  test('an enable in flight reads as connecting to Tor', () {
    final status = SyncStatusLabel.from(
      testL10n,
      SyncState(percentage: 1.0, isSyncing: false),
      networkPrivacy: const NetworkPrivacyState(
        torEnabled: true,
        status: NetworkPrivacyConnectionStatus.connecting,
        targetTorEnabled: true,
      ),
    );
    expect(status.label, testL10n.syncConnectingToTor);
  });

  test('a failed Tor route is a paused state that outranks sync state', () {
    final status = SyncStatusLabel.from(
      testL10n,
      SyncState(percentage: 1.0, isSyncing: false),
      networkPrivacy: _tor(NetworkPrivacyConnectionStatus.failed),
    );
    expect(status.kind, SyncStatusKind.failed);
    expect(status.label, testL10n.syncTorFailed);
    expect(status.semanticsLabel, testL10n.syncTorFailedSemantics);
  });
}

NetworkPrivacyState _tor(NetworkPrivacyConnectionStatus status) =>
    NetworkPrivacyState(torEnabled: true, status: status);

SyncFailure _networkFailure(String raw) =>
    SyncFailure(kind: SyncFailureKind.network, rawMessage: raw);

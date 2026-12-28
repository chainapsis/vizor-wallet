@Tags(['mobile'])
library;

import '../../support/test_l10n.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show JSONMethodCodec, MethodCall, SystemChannels;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    as frb;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/zcash/block_spacing.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/profile_pictures.dart';
import 'package:zcash_wallet/src/providers/network_privacy_provider.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_radio_card.dart';
import 'package:zcash_wallet/src/core/widgets/app_loading_icon.dart';
import 'package:zcash_wallet/src/core/widgets/app_profile_picture.dart';
import 'package:zcash_wallet/src/core/zcash/network_upgrade_hold.dart';
import 'package:zcash_wallet/src/features/migration/providers/ironwood_migration_announcement_provider.dart';
import 'package:zcash_wallet/src/features/migration/providers/ironwood_migration_coordinator_provider.dart';
import 'package:zcash_wallet/src/features/migration/models/mobile_ironwood_migration_attention_state.dart';
import 'package:zcash_wallet/src/features/migration/screens/ironwood_migration_flow_screen.dart';
import 'package:zcash_wallet/src/features/migration/widgets/mobile/mobile_ironwood_keystone_signing_view.dart';
import 'package:zcash_wallet/src/features/migration/screens/mobile/mobile_ironwood_migration_flow_screen.dart';
import 'package:zcash_wallet/src/features/migration/services/ironwood_migration_background_credential_store.dart';
import 'package:zcash_wallet/src/features/migration/services/ironwood_migration_service.dart';
import 'package:zcash_wallet/src/features/ledger/ledger_capability.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_immediate_migration_service.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_signing_service.dart';
import 'package:zcash_wallet/src/features/keystone/services/keystone_qr_config.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/keystone_qr_scanner_card.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/privacy_mode_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/keystone.dart' as rust_keystone;
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/rust/wallet/keystone.dart'
    as rust_keystone_wallet;
import 'package:zcash_wallet/src/services/qr_scanner.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../fakes/fake_sync_notifier.dart';
import '../../figma_compare/figma_compare_font_loader.dart';

final _rustApiFake = _RustApiFake();

class _RustApiFake implements RustLibApi {
  final encodedRequestIds = <String>[];
  final encodedMaxFragmentLengths = <BigInt>[];
  final decodedRequestIds = <String>[];
  Completer<Uint32List>? pendingRoundCounts;

  void reset() {
    encodedRequestIds.clear();
    encodedMaxFragmentLengths.clear();
    decodedRequestIds.clear();
    pendingRoundCounts = null;
  }

  @override
  void crateApiKeystoneResetUrSession() {}

  @override
  Future<List<String>> crateApiKeystoneEncodeZcashSignBatchUrParts({
    required String requestId,
    required List<rust_keystone_wallet.ZcashBatchMessageInput> messages,
    required BigInt maxFragmentLen,
  }) async {
    encodedRequestIds.add(requestId);
    encodedMaxFragmentLengths.add(maxFragmentLen);
    return ['UR:ZCASH-SIGN-BATCH/$requestId'];
  }

  @override
  Future<Uint32List> crateApiKeystoneZcashSignBatchRoundMessageCounts({
    required String requestId,
    required List<rust_keystone_wallet.ZcashBatchMessageInput> messages,
    required int maxMessages,
  }) async {
    final pending = pendingRoundCounts;
    if (pending != null) {
      pendingRoundCounts = null;
      return pending.future;
    }
    final limit = math.min(maxMessages, 40);
    return Uint32List.fromList([
      for (var remaining = messages.length; remaining > 0; remaining -= limit)
        math.min(remaining, limit),
    ]);
  }

  @override
  Future<rust_keystone.KeystoneSigResult>
  crateApiKeystoneDecodeZcashBatchSignResponse({
    required List<int> cbor,
    required String expectedRequestId,
    required List<String> messageIds,
  }) async {
    decodedRequestIds.add(expectedRequestId);
    return rust_keystone.KeystoneSigResult(
      firmwareVersion: Uint8List.fromList([1, 0, 0]),
      requestId: Uint8List.fromList(utf8.encode(expectedRequestId)),
      results: [
        for (final messageId in messageIds)
          rust_keystone.KeystoneMsgSig(
            messageId: Uint8List.fromList(utf8.encode(messageId)),
            sigs: [
              rust_keystone.KeystoneActionSig(
                pool: 0,
                actionIndex: 0,
                sig: Uint8List(64),
              ),
            ],
          ),
      ],
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FailingBindCredentialStore
    extends IronwoodMigrationBackgroundCredentialStore {
  _FailingBindCredentialStore({
    required this.failAtBindCall,
    String? initialRunId,
  }) : _manifest = _manifestFor(initialRunId);

  final int failAtBindCall;
  IronwoodMigrationBackgroundCredentialManifest _manifest;
  int bindCallCount = 0;

  static IronwoodMigrationBackgroundCredentialManifest _manifestFor(
    String? runId,
  ) {
    return IronwoodMigrationBackgroundCredentialManifest(
      version: 1,
      network: 'main',
      accountUuid: 'account-1',
      dbPath: '/tmp/wallet.db',
      lightwalletdUrl: defaultRpcEndpointConfig(
        'main',
      ).normalizedLightwalletdUrl,
      credentialHex: List.filled(64, '0').join(),
      saltBase64: 'AAAAAAAAAAAAAAAAAAAAAA==',
      expectedRunId: runId,
    );
  }

  @override
  Future<IronwoodMigrationBackgroundCredentialManifest> prepare({
    required String network,
    required String accountUuid,
    required String dbPath,
    required String lightwalletdUrl,
  }) async {
    _manifest = _manifestFor(null);
    return _manifest;
  }

  @override
  Future<IronwoodMigrationBackgroundCredentialManifest?> read({
    required String network,
    required String accountUuid,
  }) async {
    return _manifest;
  }

  @override
  Future<bool> bindExpectedRunId({
    required String network,
    required String accountUuid,
    required String expectedRunId,
  }) async {
    bindCallCount++;
    if (bindCallCount == failAtBindCall) {
      throw StateError('Injected credential reconciliation failure.');
    }
    if (_manifest.expectedRunId == expectedRunId) return false;
    _manifest = _manifest.bindToRun(expectedRunId);
    return true;
  }
}

class _HardwareAccountNotifier extends AccountNotifier {
  _HardwareAccountNotifier([this.signerKind]);

  final HardwareSignerKind? signerKind;

  @override
  Future<AccountState> build() async => _bootstrap(
    hardware: true,
    hardwareSignerKind: signerKind,
  ).initialAccountState;
}

class _ManageTestMigrationCoordinator extends IronwoodMigrationCoordinator {
  _ManageTestMigrationCoordinator(this.onStop);

  final Future<void> Function(String accountUuid, String runId) onStop;

  @override
  IronwoodMigrationCoordinatorState build() =>
      const IronwoodMigrationCoordinatorState();

  @override
  Future<void> stop({required String accountUuid, required String runId}) =>
      onStop(accountUuid, runId);

  @override
  Future<void> refreshNow({bool forceAdvance = false}) async {}
}

class _StartScreenTestMigrationCoordinator
    extends IronwoodMigrationCoordinator {
  _StartScreenTestMigrationCoordinator(this.onStart);

  final Future<void> Function(
    String accountUuid,
    List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
  )
  onStart;

  @override
  IronwoodMigrationCoordinatorState build() =>
      const IronwoodMigrationCoordinatorState();

  @override
  Future<void> startSoftwareMigration({
    required String accountUuid,
    required List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
  }) => onStart(accountUuid, approvedSchedule);

  @override
  Future<void> refreshNow({bool forceAdvance = false}) async {}
}

class _RecoveryScreenTestMigrationCoordinator
    extends IronwoodMigrationCoordinator {
  int recoveryCount = 0;

  @override
  IronwoodMigrationCoordinatorState build() {
    return const IronwoodMigrationCoordinatorState(
      errors: {
        'account-1':
            'Bad state: Ironwood migration credential is missing for the '
            'active run. Vizor will only continue transactions preserved in '
            'the verified iOS outbox.',
      },
    );
  }

  @override
  Future<void> recover(String accountUuid) async {
    recoveryCount++;
    state = state.copyWith(
      errors: Map<String, String>.from(state.errors)..remove(accountUuid),
    );
  }

  @override
  Future<void> refreshNow({bool forceAdvance = false}) async {}
}

class _ErrorScreenTestMigrationCoordinator
    extends IronwoodMigrationCoordinator {
  int retryCount = 0;

  @override
  IronwoodMigrationCoordinatorState build() {
    return const IronwoodMigrationCoordinatorState(
      errors: {'account-1': 'Temporary migration failure.'},
    );
  }

  @override
  Future<void> retry(
    String accountUuid, {
    rust_sync.MigrationStatus? status,
  }) async {
    retryCount++;
    state = state.copyWith(
      errors: Map<String, String>.from(state.errors)..remove(accountUuid),
    );
  }

  @override
  Future<void> refreshNow({bool forceAdvance = false}) async {}
}

class _EntrySyncErrorTestMigrationCoordinator
    extends IronwoodMigrationCoordinator {
  int synchronizeCount = 0;
  int refreshCount = 0;

  @override
  IronwoodMigrationCoordinatorState build() {
    return const IronwoodMigrationCoordinatorState();
  }

  @override
  Future<void> synchronizeAndReconcileAfterReentry() async {
    synchronizeCount++;
    throw StateError('Foreground migration sync failed.');
  }

  @override
  Future<void> refreshNow({bool forceAdvance = false}) async {
    refreshCount++;
  }
}

class _SuccessfulEntrySyncTestMigrationCoordinator
    extends IronwoodMigrationCoordinator {
  int synchronizeCount = 0;
  int refreshCount = 0;

  @override
  IronwoodMigrationCoordinatorState build() {
    return const IronwoodMigrationCoordinatorState();
  }

  @override
  Future<void> synchronizeAndReconcileAfterReentry() async {
    synchronizeCount++;
  }

  @override
  Future<void> refreshNow({bool forceAdvance = false}) async {
    refreshCount++;
  }
}

class _ProofPermitTestMigrationCoordinator
    extends IronwoodMigrationCoordinator {
  int refreshCount = 0;

  IronwoodMigrationCoordinatorState get exposedState => state;

  @override
  IronwoodMigrationCoordinatorState build() {
    return const IronwoodMigrationCoordinatorState(
      foregroundProgressPermits: {'account-1'},
      childProofBatchPermits: {'account-1'},
    );
  }

  @override
  Future<void> refreshNow({bool forceAdvance = false}) async {
    refreshCount++;
  }
}

class _ControlledRefreshTestMigrationCoordinator
    extends IronwoodMigrationCoordinator {
  final List<Completer<void>> refreshes = [];
  int retryCount = 0;

  @override
  IronwoodMigrationCoordinatorState build() {
    return const IronwoodMigrationCoordinatorState();
  }

  // This test drives refresh sequencing only. An automatic preparation resume
  // must not enqueue refreshes of its own here.
  @override
  Future<void> retry(
    String accountUuid, {
    rust_sync.MigrationStatus? status,
  }) async {
    retryCount++;
  }

  @override
  Future<void> refreshNow({bool forceAdvance = false}) async {
    final refresh = Completer<void>();
    refreshes.add(refresh);
    await refresh.future;
    if (ref.mounted) {
      ref.invalidate(ironwoodMigrationRouteCtaProvider);
    }
  }
}

class _PreparationHandoffTestMigrationCoordinator
    extends IronwoodMigrationCoordinator {
  _PreparationHandoffTestMigrationCoordinator({this.failRetry = false});

  final bool failRetry;
  int retryCount = 0;

  @override
  IronwoodMigrationCoordinatorState build() {
    return const IronwoodMigrationCoordinatorState();
  }

  @override
  Future<void> retry(
    String accountUuid, {
    rust_sync.MigrationStatus? status,
  }) async {
    retryCount++;
    if (failRetry) {
      state = state.copyWith(
        errors: {...state.errors, accountUuid: 'Foreground handoff failed.'},
      );
      return;
    }
    state = state.copyWith(
      foregroundProgressPermits: {
        ...state.foregroundProgressPermits,
        accountUuid,
      },
      errors: Map<String, String>.from(state.errors)..remove(accountUuid),
    );
  }
}

/// Records every advance request so a test can tell an automatic foreground
/// attempt from a tapped one, and can republish a status the way a real refresh
/// would.
class _AutomaticActionTestMigrationCoordinator
    extends IronwoodMigrationCoordinator {
  _AutomaticActionTestMigrationCoordinator({this.errors = const {}});

  final Map<String, String> errors;
  final List<rust_sync.MigrationStatus?> retriedStatuses = [];

  int get retryCount => retriedStatuses.length;

  @override
  IronwoodMigrationCoordinatorState build() =>
      IronwoodMigrationCoordinatorState(errors: errors);

  @override
  Future<void> retry(
    String accountUuid, {
    rust_sync.MigrationStatus? status,
  }) async {
    retriedStatuses.add(status);
  }

  @override
  Future<void> refreshNow({bool forceAdvance = false}) async {}

  /// Pushes the current CTA status into the surface again, standing in for the
  /// refresh that publishes a newly due window while the user is watching.
  void republishStatus() {
    if (ref.mounted) ref.invalidate(ironwoodMigrationRouteCtaProvider);
  }
}

/// A coordinator that reports an advance already in flight for the test
/// account, so the status screen renders its "keep Vizor open" state.
class _AdvancingTestMigrationCoordinator extends IronwoodMigrationCoordinator {
  @override
  IronwoodMigrationCoordinatorState build() {
    return const IronwoodMigrationCoordinatorState(
      advancingAccounts: {'account-1'},
    );
  }
}

/// A coordinator whose advance signal the test toggles by hand, so the
/// preparation dial's display debounce can be driven deterministically.
class _ToggleAdvancingTestMigrationCoordinator
    extends IronwoodMigrationCoordinator {
  @override
  IronwoodMigrationCoordinatorState build() {
    return const IronwoodMigrationCoordinatorState();
  }

  void setAdvancing(bool advancing) {
    state = state.copyWith(
      advancingAccounts: advancing ? const {'account-1'} : const <String>{},
    );
  }

  @override
  Future<void> refreshNow({bool forceAdvance = false}) async {}
}

class _DurablePhaseRetryTestMigrationCoordinator
    extends IronwoodMigrationCoordinator {
  int retryCount = 0;

  @override
  IronwoodMigrationCoordinatorState build() {
    return const IronwoodMigrationCoordinatorState();
  }

  @override
  Future<void> retry(
    String accountUuid, {
    rust_sync.MigrationStatus? status,
  }) async {
    retryCount++;
  }
}

final _data = IronwoodMigrationFlowData(
  amountZatoshi: BigInt.from(14_223_000_000),
  accountName: 'Wallet 1',
  profilePictureId: 'default',
);

rust_sync.OrchardMigrationPrivatePlan _planWith({
  int plannedBatchCount = 12,
  int denominationSplitStageCount = 1,
  int? denominationSplitLayerCount,
  int signingBatchLimit = 12,
  int blockOffsetAdjustment = 0,
  int proofReadinessDelayBlocks = 146,
  int? estimatedProofReadyHeight = 290,
}) => rust_sync.OrchardMigrationPrivatePlan(
  targetValuesZatoshi: frb.Uint64List.fromList([]),
  totalInputZatoshi: BigInt.from(14_223_000_000),
  totalMigratableZatoshi: BigInt.from(14_220_000_000),
  orchardChangeZatoshi: BigInt.from(90_000),
  denominationSplitFeeZatoshi: BigInt.from(20_000),
  migrationFeeZatoshi: BigInt.from(14_400_000),
  estimatedTotalFeeZatoshi: BigInt.from(14_420_000),
  plannedBatchCount: plannedBatchCount,
  denominationSplitStageCount: denominationSplitStageCount,
  denominationSplitLayerCount:
      denominationSplitLayerCount ?? denominationSplitStageCount,
  signingBatchLimit: signingBatchLimit,
  scheduleMeanDelayBlocks: 144,
  scheduleMaxDelayBlocks: 576,
  proofReadinessDelayBlocks: proofReadinessDelayBlocks,
  estimatedProofReadyHeight: estimatedProofReadyHeight,
  scheduledTransfers: [
    for (var i = 0; i < plannedBatchCount; i++)
      rust_sync.MigrationScheduledTransfer(
        partIndex: i,
        valueZatoshi: BigInt.from(
          i == plannedBatchCount - 1 ? 3_220_000_000 : 1_000_000_000,
        ),
        blockOffset: i == 0 ? 0 : i * 144 + blockOffsetAdjustment,
        blocksPerReferenceBlock: 1,
      ),
  ],
);

rust_sync.OrchardMigrationPrivatePlan get _plan => _planWith();

final _immediatePlan = rust_sync.OrchardMigrationImmediatePlan(
  totalInputZatoshi: BigInt.from(14_223_000_000),
  feeZatoshi: BigInt.from(60_000),
  migratedZatoshi: BigInt.from(14_222_940_000),
  inputNoteCount: 12,
);

rust_sync.MigrationStatus _status({
  required String phase,
  String? activeRunId = 'run-1',
  bool canAbandon = false,
  List<String>? broadcastStatuses,
  List<rust_sync.MigrationPartStatus> parts = const [],
  List<int> targetValues = const [412_000_000, 412_000_000, 412_000_000],
  int? nextActionHeight,
  int? nextProofWindowHeight,
  List<int>? nextProofWindowPartIndices,
  bool? proofReady = true,
  int? estimatedCompletionHeight,
  int? nextActionPartIndex,
  List<int>? currentSigningPartIndices,
  List<rust_sync.MigrationPreparationTransactionStatus>?
  preparationTransactions,
  int pendingTxCount = 2,
  // Rust reports these as disjoint current-state counts, so a broadcast count
  // above zero means a transaction is still in flight. The default fixture is
  // one confirmed transfer with nothing awaiting confirmation.
  int broadcastedTxCount = 0,
  int confirmedTxCount = 1,
  int signedChildPcztCount = 0,
  int pendingSplitStageCount = 2,
  int signingBatchLimit = 12,
  String? message,
  List<rust_sync.MigrationScheduledBroadcast>? scheduledBroadcasts,
}) {
  return rust_sync.MigrationStatus(
    phase: phase,
    activeRunId: activeRunId,
    targetValuesZatoshi: frb.Uint64List.fromList(targetValues),
    preparedNoteCount: 3,
    denominationConfirmationCount: 2,
    denominationConfirmationTarget: 3,
    denominationSplitCompletedCount: 1,
    denominationSplitTotalCount: 3,
    pendingTxCount: pendingTxCount,
    broadcastedTxCount: broadcastedTxCount,
    confirmedTxCount: confirmedTxCount,
    totalCount: 3,
    signedChildPcztCount: signedChildPcztCount,
    pendingSplitStageCount: pendingSplitStageCount,
    canAbandon: canAbandon,
    signingBatchLimit: signingBatchLimit,
    scheduleMeanDelayBlocks: 144,
    scheduleMaxDelayBlocks: 576,
    nextActionHeight: nextActionHeight,
    nextProofWindowHeight: nextProofWindowHeight,
    nextProofWindowPartIndices: nextProofWindowPartIndices == null
        ? null
        : frb.Uint32List.fromList(nextProofWindowPartIndices),
    proofReady: proofReady,
    estimatedCompletionHeight: estimatedCompletionHeight,
    nextActionPartIndex: nextActionPartIndex,
    currentSigningPartIndices: currentSigningPartIndices == null
        ? null
        : frb.Uint32List.fromList(currentSigningPartIndices),
    message: message,
    preparationTransactions: preparationTransactions,
    scheduledBroadcasts:
        scheduledBroadcasts ??
        (broadcastStatuses == null
            ? const []
            : [
                for (var index = 0; index < broadcastStatuses.length; index++)
                  rust_sync.MigrationScheduledBroadcast(
                    txidHex: 'tx-$index',
                    valueZatoshi: BigInt.from(412_000_000),
                    scheduledAtMs: DateTime(
                      2026,
                      7,
                      20,
                      10,
                    ).millisecondsSinceEpoch,
                    scheduledHeight: 3_000_000 + index,
                    status: broadcastStatuses[index],
                  ),
              ]),
    parts: parts,
  );
}

/// A run whose next child-proof batch is already due at height 3,000,000.
rust_sync.MigrationStatus _dueProofBatchStatus({
  int? nextActionHeight = 3_000_000,
}) => _status(
  phase: kIronwoodMigrationBroadcastScheduledPhase,
  signedChildPcztCount: 1,
  nextActionHeight: nextActionHeight,
);

SyncState _heightSyncState(int height) => SyncState(
  accountUuid: 'account-1',
  hasAccountScopedData: true,
  isSyncComplete: true,
  scannedHeight: height,
  chainTipHeight: height,
);

/// Marks this run's preparation-complete modal as already seen, so the tested
/// surface is the action card rather than the modal above it.
void _seenPreparationComplete() {
  SharedPreferences.setMockInitialValues({
    'zcash_ironwood_migration_preparation_complete_seen_run-1': true,
  });
  addTearDown(() => SharedPreferences.setMockInitialValues({}));
}

rust_sync.MigrationStatus _visualMigrationStatus() {
  final scheduledAt = DateTime(2026, 7, 18, 12).millisecondsSinceEpoch;
  const values = [
    412_000_000,
    412_000_000,
    412_000_000,
    412_000_000,
    412_000_000,
    412_000_000,
    2_000_000_000,
    2_000_000_000,
    2_000_000_000,
    2_000_000_000,
    2_000_000_000,
    1_876_000_000,
  ];
  return rust_sync.MigrationStatus(
    phase: kIronwoodMigrationWaitingConfirmationsPhase,
    activeRunId: 'visual-run',
    targetValuesZatoshi: frb.Uint64List.fromList(values),
    preparedNoteCount: 12,
    denominationConfirmationCount: 3,
    denominationConfirmationTarget: 3,
    denominationSplitCompletedCount: 1,
    denominationSplitTotalCount: 1,
    pendingTxCount: 9,
    broadcastedTxCount: 3,
    confirmedTxCount: 3,
    totalCount: 12,
    signedChildPcztCount: 0,
    pendingSplitStageCount: 0,
    canAbandon: false,
    signingBatchLimit: 12,
    scheduleMeanDelayBlocks: 144,
    scheduleMaxDelayBlocks: 576,
    scheduledBroadcasts: [
      for (var i = 0; i < values.length; i++)
        rust_sync.MigrationScheduledBroadcast(
          txidHex: 'visual-$i',
          valueZatoshi: BigInt.from(values[i]),
          scheduledAtMs: scheduledAt,
          scheduledHeight: 3_000_000 + (i + 1) * 144,
          status: switch (i) {
            0 => 'confirmed',
            1 => 'needs_input',
            2 => 'broadcasted',
            _ => 'scheduled',
          },
        ),
    ],
    parts: const [],
  );
}

AppBootstrapState _bootstrap({
  bool hardware = false,
  HardwareSignerKind? hardwareSignerKind,
}) => AppBootstrapState(
  initialLocation: '/migration/private/status',
  initialAccountState: AccountState(
    accounts: [
      AccountInfo(
        uuid: 'account-1',
        name: 'Wallet 1',
        order: 0,
        profilePictureId: kDefaultProfilePictureId,
        isHardware: hardware,
        hardwareSignerKind: hardware ? hardwareSignerKind : null,
      ),
    ],
    activeAccountUuid: 'account-1',
    activeAddress: 'u1testaddress',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: defaultRpcEndpointConfig('main'),
  themeMode: ThemeMode.system,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

Widget _app({
  required MobileIronwoodMigrationStep step,
  AppThemeData theme = AppThemeData.light,
  rust_sync.MigrationStatus? previewStatus,
  rust_sync.OrchardMigrationPrivatePlan? previewPlan,
  rust_sync.OrchardMigrationImmediatePlan? previewImmediatePlan,
  MobileIronwoodMigrationPreviewSurface? previewSurface,
  bool? privateMigrationSupported,
  bool disableAnimations = true,
}) {
  late final GoRouter router;
  MobileIronwoodMigrationFlowScreen screen(MobileIronwoodMigrationStep value) {
    return MobileIronwoodMigrationFlowScreen(
      step: value,
      previewData: _data,
      previewPrivatePlan: previewPlan ?? _plan,
      previewImmediatePlan: previewImmediatePlan ?? _immediatePlan,
      previewStatus: previewStatus,
      previewSurface: previewSurface,
      privateMigrationSupported: privateMigrationSupported,
    );
  }

  router = GoRouter(
    initialLocation: switch (step) {
      MobileIronwoodMigrationStep.intro => '/migration/intro',
      MobileIronwoodMigrationStep.howItWorks => '/migration/how-it-works',
      MobileIronwoodMigrationStep.options => '/migration/options',
      MobileIronwoodMigrationStep.notifications =>
        '/migration/private/notifications',
      MobileIronwoodMigrationStep.fastReview => '/migration/fast/review',
      MobileIronwoodMigrationStep.preparing => '/migration/private/preparing',
      MobileIronwoodMigrationStep.migrating => '/migration/private/status',
    },
    routes: [
      GoRoute(path: '/home', builder: (_, _) => const Text('home route')),
      GoRoute(
        path: '/migration/intro',
        builder: (_, _) => screen(MobileIronwoodMigrationStep.intro),
      ),
      GoRoute(
        path: '/migration/how-it-works',
        builder: (_, _) => screen(MobileIronwoodMigrationStep.howItWorks),
      ),
      GoRoute(
        path: '/migration/options',
        builder: (_, _) => screen(MobileIronwoodMigrationStep.options),
      ),
      GoRoute(
        path: '/migration/private/notifications',
        builder: (_, _) => screen(MobileIronwoodMigrationStep.notifications),
      ),
      GoRoute(
        path: '/migration/fast/review',
        builder: (_, _) => screen(MobileIronwoodMigrationStep.fastReview),
      ),
      GoRoute(
        path: '/migration/private/preparing',
        builder: (_, _) => screen(MobileIronwoodMigrationStep.preparing),
      ),
      GoRoute(
        path: '/migration/private/status',
        builder: (_, _) => screen(MobileIronwoodMigrationStep.migrating),
      ),
      GoRoute(
        path: '/migration/private/schedule',
        builder: (_, _) =>
            MobileIronwoodMigrationScheduleScreen(previewStatus: previewStatus),
      ),
      GoRoute(
        path: '/migration/private/preparation-schedule',
        builder: (_, _) => MobileIronwoodMigrationPreparationScheduleScreen(
          previewStatus: previewStatus,
        ),
      ),
    ],
  );

  return ProviderScope(
    child: AppTheme(
      data: theme,
      child: MaterialApp.router(
        localizationsDelegates: appLocalizationsDelegates,
        routerConfig: router,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(disableAnimations: disableAnimations),
          child: child!,
        ),
      ),
    ),
  );
}

Widget _productionApp({
  required String initialLocation,
  required IronwoodMigrationService migrationService,
  rust_sync.MigrationStatus? status,
  rust_sync.MigrationStatus? startedStatus,
  Future<rust_sync.MigrationStatus> Function()? statusLoader,
  IronwoodHomeMigrationCtaState Function()? ctaBuilder,
  Future<IronwoodHomeMigrationCtaState> Function()? ctaLoader,
  bool hardware = false,
  HardwareSignerKind? hardwareSignerKind,
  rust_sync.OrchardMigrationPrivatePlan? privatePlan,
  Future<rust_sync.OrchardMigrationPrivatePlan?>? privatePlanFuture,
  Future<rust_sync.OrchardMigrationPrivatePlan?> Function()? privatePlanLoader,
  Future<rust_sync.OrchardMigrationImmediatePlan?> Function()?
  immediatePlanLoader,
  SyncState? syncState,
  FakeSyncNotifier? syncNotifier,
  IronwoodMigrationCoordinator Function()? migrationCoordinator,
  bool liveSchedule = false,
  bool realKeystoneCombinedRoute = false,
  bool realKeystoneDenominationRoute = false,
  bool realKeystoneBatchRoute = false,
  bool disableAnimations = true,
  VoidCallback? onKeystoneCombinedRouteBuilt,
  VoidCallback? onKeystoneDenominationRouteBuilt,
  List<Override> extraOverrides = const [],
}) {
  final cta = status == null
      ? const IronwoodHomeMigrationCtaState.start(
          network: 'main',
          accountUuid: 'account-1',
        )
      : IronwoodHomeMigrationCtaState.resume(
          network: 'main',
          accountUuid: 'account-1',
          status: status,
        );
  final router = GoRouter(
    initialLocation: initialLocation,
    routes: [
      GoRoute(path: '/home', builder: (_, _) => const Text('home route')),
      GoRoute(
        path: '/migration/cta-prime',
        builder: (_, _) => const _RouteCtaPrimeScreen(),
      ),
      GoRoute(
        path: '/migration/intro',
        builder: (_, _) => const Text('intro route'),
      ),
      GoRoute(
        path: '/migration/options',
        builder: (_, _) => const MobileIronwoodMigrationFlowScreen(
          step: MobileIronwoodMigrationStep.options,
        ),
      ),
      GoRoute(
        path: '/migration/private/notifications',
        builder: (_, state) => MobileIronwoodMigrationFlowScreen(
          step: MobileIronwoodMigrationStep.notifications,
          previewPrivatePlan: switch (state.extra) {
            rust_sync.OrchardMigrationPrivatePlan plan => plan,
            _ => privatePlan,
          },
        ),
      ),
      GoRoute(
        path: '/migration/private/start',
        builder: (_, state) => MobileIronwoodMigrationStartScreen(
          approvedPlan: switch (state.extra) {
            rust_sync.OrchardMigrationPrivatePlan plan => plan,
            _ => null,
          },
        ),
      ),
      GoRoute(
        path: '/migration/fast/review',
        builder: (_, _) => const MobileIronwoodMigrationFlowScreen(
          step: MobileIronwoodMigrationStep.fastReview,
        ),
      ),
      GoRoute(
        path: '/migration/immediate/keystone/sign',
        builder: (_, state) {
          final plan = state.extra! as rust_sync.OrchardMigrationImmediatePlan;
          return Text('keystone immediate sign route:${plan.migratedZatoshi}');
        },
      ),
      GoRoute(
        path: '/migration/complete',
        builder: (_, _) => const MobileIronwoodMigrationCompleteScreen(),
      ),
      GoRoute(
        path: '/migration/private/status',
        builder: (_, _) => MobileIronwoodMigrationPrivateStatusScreen(
          approvedPlan: privatePlan,
        ),
      ),
      GoRoute(
        path: '/migration/private/schedule',
        builder: (_, _) => MobileIronwoodMigrationScheduleScreen(
          previewStatus: liveSchedule ? null : status,
        ),
      ),
      GoRoute(
        path: '/migration/private/preparation-schedule',
        builder: (_, _) => MobileIronwoodMigrationPreparationScheduleScreen(
          previewStatus: liveSchedule ? null : status,
        ),
      ),
      GoRoute(
        path: '/migration/private/keystone/sign',
        builder: (_, state) {
          onKeystoneCombinedRouteBuilt?.call();
          final entry = switch (state.extra) {
            MobileIronwoodMigrationKeystoneCombinedSignEntry value => value,
            _ => null,
          };
          final schedule = switch (state.extra) {
            List<rust_sync.MigrationScheduledTransfer> value => value,
            _ => entry?.approvedSchedule ?? const [],
          };
          return realKeystoneCombinedRoute
              ? MobileIronwoodMigrationKeystoneCombinedSignScreen(
                  approvedSchedule: schedule,
                  initialRequest: entry?.request,
                  initialAccountUuid: entry?.accountUuid,
                )
              : Text('keystone combined sign route:${schedule.length}');
        },
      ),
      GoRoute(
        path: '/migration/private/keystone/denominations/sign',
        builder: (_, state) {
          onKeystoneDenominationRouteBuilt?.call();
          final entry = switch (state.extra) {
            MobileIronwoodMigrationKeystoneDenominationSignEntry value => value,
            _ => null,
          };
          return realKeystoneDenominationRoute
              ? MobileIronwoodMigrationKeystoneDenominationSignScreen(
                  approvedSchedule: switch (state.extra) {
                    List<rust_sync.MigrationScheduledTransfer> schedule =>
                      schedule,
                    _ => entry?.approvedSchedule ?? const [],
                  },
                  initialRequest: entry?.request,
                  initialAccountUuid: entry?.accountUuid,
                )
              : const Text('keystone denomination sign route');
        },
      ),
      GoRoute(
        path: '/migration/private/keystone/batch/sign',
        builder: (_, _) => realKeystoneBatchRoute
            ? const MobileIronwoodMigrationKeystoneBatchSignScreen()
            : const Text('keystone batch sign route'),
      ),
    ],
  );

  return ProviderScope(
    overrides: [
      ...extraOverrides,
      appBootstrapProvider.overrideWithValue(
        _bootstrap(hardware: hardware, hardwareSignerKind: hardwareSignerKind),
      ),
      if (hardware)
        accountProvider.overrideWith(
          () => _HardwareAccountNotifier(hardwareSignerKind),
        ),
      syncProvider.overrideWith(
        () =>
            syncNotifier ??
            FakeSyncNotifier(
              syncState ??
                  SyncState(
                    accountUuid: 'account-1',
                    hasAccountScopedData: true,
                    isSyncComplete: true,
                  ),
            ),
      ),
      ironwoodMigrationFlowDataProvider.overrideWith((ref) => _data),
      ironwoodMigrationPrivatePlanProvider.overrideWith(
        (ref) =>
            privatePlanLoader?.call() ??
            privatePlanFuture ??
            Future.value(privatePlan ?? _plan),
      ),
      ironwoodMigrationImmediatePlanProvider.overrideWith(
        (ref) => immediatePlanLoader?.call() ?? Future.value(_immediatePlan),
      ),
      ironwoodMigrationRouteCtaProvider.overrideWith((ref) async {
        if (ctaLoader != null) return ctaLoader();
        return ctaBuilder?.call() ?? cta;
      }),
      ironwoodMigrationStatusProvider.overrideWith(
        (ref, request) async =>
            await statusLoader?.call() ??
            startedStatus ??
            status ??
            _status(phase: kIronwoodMigrationWaitingDenomConfirmationsPhase),
      ),
      ironwoodMigrationServiceProvider.overrideWithValue(migrationService),
      if (migrationCoordinator != null)
        ironwoodMigrationCoordinatorProvider.overrideWith(migrationCoordinator),
    ],
    child: AppTheme(
      data: AppThemeData.light,
      child: MaterialApp.router(
        localizationsDelegates: appLocalizationsDelegates,
        routerConfig: router,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(disableAnimations: disableAnimations),
          child: child!,
        ),
      ),
    ),
  );
}

class _TestPrivacyModeNotifier extends PrivacyModeNotifier {
  _TestPrivacyModeNotifier(this.initial);

  final bool initial;

  @override
  bool build() => initial;

  @override
  Future<void> set(bool enabled) async => state = enabled;
}

/// Masking a bare amount with a denominated helper doubles the unit.
void _expectNoDoubledDenomination() {
  expect(find.textContaining('ZEC ZEC', findRichText: true), findsNothing);
  expect(find.bySemanticsLabel(RegExp('ZEC ZEC')), findsNothing);
}

/// The live intro route; preview data bypasses the privacy setting.
Widget _privacyIntroApp() {
  final router = GoRouter(
    initialLocation: '/migration/intro',
    routes: [
      GoRoute(path: '/home', builder: (_, _) => const Text('home route')),
      GoRoute(
        path: '/migration/intro',
        builder: (_, _) => const MobileIronwoodMigrationFlowScreen(
          step: MobileIronwoodMigrationStep.intro,
        ),
      ),
    ],
  );
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(_bootstrap()),
      ironwoodMigrationFlowDataProvider.overrideWith((ref) => _data),
      privacyModeProvider.overrideWith(() => _TestPrivacyModeNotifier(false)),
    ],
    child: AppTheme(
      data: AppThemeData.light,
      child: MaterialApp.router(
        localizationsDelegates: appLocalizationsDelegates,
        routerConfig: router,
      ),
    ),
  );
}

class _RouteCtaPrimeScreen extends ConsumerWidget {
  const _RouteCtaPrimeScreen();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cta = ref.watch(ironwoodMigrationRouteCtaProvider);
    return cta.when(
      data: (_) => TextButton(
        key: const ValueKey('open_migration_options'),
        onPressed: () => context.go('/migration/options'),
        child: const Text('Open migration options'),
      ),
      error: (_, _) => const Text('route CTA error'),
      loading: () => const CircularProgressIndicator(),
    );
  }
}

IronwoodMigrationService _migrationService({
  Future<rust_sync.MigrationStatus> Function()? onGetStatus,
  Future<rust_sync.IronwoodMigrationResult> Function(
    String accountUuid,
    List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
  )?
  onStart,
  Future<rust_sync.IronwoodMigrationResult> Function(String accountUuid)?
  onContinue,
  Future<rust_sync.IronwoodMigrationResult> Function(String accountUuid)?
  onStartImmediate,
  Future<void> Function(String requestId)? onDiscardKeystoneRequest,
  Future<rust_sync.KeystoneMigrationProofStatus> Function(String requestId)?
  onProofStatus,
  bool ios = false,
  IronwoodMigrationNotificationAuthorizationStatusGetter?
  getNotificationAuthorizationStatus,
  IronwoodMigrationNotificationAuthorizationRequester?
  requestNotificationAuthorization,
  IronwoodMigrationNotificationSettingsOpener? openNotificationSettings,
  IronwoodMigrationPreparationRuntimeStateGetter? getPreparationRuntimeState,
  // Left null by default so the service applies its own convention: a caller
  // that injects a runtime-state source is treated as capable. Pass `() async
  // => false` to model an iOS build without the continued-processing task.
  IronwoodMigrationPreparationTrackingSupportCheck?
  supportsBackgroundPreparationTracking,
  IronwoodMigrationPreparationForegroundContinuationAcknowledger?
  acknowledgePreparationForegroundContinuation,
  Future<rust_sync.OrchardMigrationPrivatePlan?> Function()? onGetPrivatePlan,
  Future<rust_sync.KeystoneMigrationSigningRequest> Function(
    String accountUuid,
  )?
  onPrepareKeystoneDenominations,
  Future<rust_sync.IronwoodMigrationResult> Function(
    String accountUuid,
    List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
  )?
  onCompleteKeystoneDenominations,
  Future<rust_sync.KeystoneMigrationSigningRequest> Function(
    String accountUuid,
    List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
  )?
  onPrepareKeystoneSingleQr,
  Future<rust_sync.IronwoodMigrationResult> Function(
    String accountUuid,
    String requestId,
  )?
  onCompleteKeystoneSingleQr,
  Future<String> Function(
    String accountUuid,
    List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
  )?
  onCreatePrivateDraft,
}) {
  return IronwoodMigrationService(
    getWalletDbPath: () async => '/tmp/wallet.db',
    getStatus:
        ({required dbPath, required network, required accountUuid}) async =>
            await onGetStatus?.call() ??
            _status(phase: kIronwoodMigrationWaitingDenomConfirmationsPhase),
    getPrivatePlan:
        ({required dbPath, required network, required accountUuid}) async =>
            await onGetPrivatePlan?.call() ?? _plan,
    getImmediatePlan:
        ({required dbPath, required network, required accountUuid}) async =>
            _immediatePlan,
    secureStore: AppSecureStore.testing(storage: const FlutterSecureStorage()),
    getEndpoint: () => defaultRpcEndpointConfig('main'),
    getSessionPassword: () => 'test-password',
    getMnemonicBytesForAccount: (_) async => [1, 2, 3],
    isMacOS: () => false,
    isIOS: () => ios,
    // These screen tests exercise routing and presentation, not the native
    // iOS outbox credential contract. Credential behavior has dedicated
    // service tests.
    isMobile: () => false,
    supportsBackgroundMigration: () => true,
    getNotificationAuthorizationStatus:
        getNotificationAuthorizationStatus ??
        () async => IronwoodMigrationNotificationAuthorizationStatus.denied,
    requestNotificationAuthorization:
        requestNotificationAuthorization ?? () async => false,
    openNotificationSettings: openNotificationSettings ?? () async => false,
    getPreparationRuntimeState:
        getPreparationRuntimeState ??
        ({required network, required accountUuid, required runId}) async =>
            IronwoodMigrationPreparationRuntimeState.idle,
    supportsBackgroundPreparationTracking:
        supportsBackgroundPreparationTracking,
    acknowledgePreparationForegroundContinuation:
        acknowledgePreparationForegroundContinuation ??
        ({required network, required accountUuid, required runId}) async {},
    startSoftwareMigration:
        ({
          required dbPath,
          required lightwalletdUrl,
          required network,
          required accountUuid,
          required mnemonicBytes,
          required password,
          required saltBase64,
          required approvedSchedule,
        }) =>
            onStart?.call(accountUuid, approvedSchedule) ??
            Future.value(_migrationResult()),
    startImmediateMigration:
        ({
          required dbPath,
          required lightwalletdUrl,
          required network,
          required accountUuid,
          required mnemonicBytes,
          required approvedTotalInputZatoshi,
          required approvedFeeZatoshi,
          required approvedMigratedZatoshi,
          required approvedInputNoteCount,
        }) =>
            onStartImmediate?.call(accountUuid) ??
            Future.value(_migrationResult()),
    prepareKeystoneDenominationMigration:
        ({
          required dbPath,
          required network,
          required accountUuid,
          required approvedSchedule,
        }) =>
            onPrepareKeystoneDenominations?.call(accountUuid) ??
            Future.value(_keystoneDenominationRequest()),
    completeKeystoneDenominationMigration:
        ({
          required dbPath,
          required lightwalletdUrl,
          required network,
          required accountUuid,
          required requestId,
          required signedMessages,
          required password,
          required saltBase64,
          required approvedSchedule,
        }) =>
            onCompleteKeystoneDenominations?.call(
              accountUuid,
              approvedSchedule,
            ) ??
            Future.value(_migrationResult()),
    prepareKeystoneSingleQrMigration:
        ({
          required dbPath,
          required network,
          required accountUuid,
          required approvedSchedule,
        }) =>
            onPrepareKeystoneSingleQr?.call(accountUuid, approvedSchedule) ??
            Future.value(_keystoneDenominationRequest()),
    completeKeystoneSingleQrMigration:
        ({
          required dbPath,
          required lightwalletdUrl,
          required network,
          required accountUuid,
          required requestId,
          required signedMessages,
          required password,
          required saltBase64,
        }) =>
            onCompleteKeystoneSingleQr?.call(accountUuid, requestId) ??
            Future.value(_migrationResult()),
    createPrivateMigrationDraft:
        ({
          required dbPath,
          required network,
          required accountUuid,
          required approvedSchedule,
        }) =>
            onCreatePrivateDraft?.call(accountUuid, approvedSchedule) ??
            Future.value('private-draft-run'),
    getKeystoneProofStatus: ({required requestId}) async =>
        onProofStatus != null
        ? await onProofStatus(requestId)
        : const rust_sync.KeystoneMigrationProofStatus(
            readyCount: 1,
            totalCount: 1,
            isReady: true,
            isFailed: false,
          ),
    discardKeystoneMigrationRequest: ({required requestId}) async {
      await onDiscardKeystoneRequest?.call(requestId);
    },
    broadcastDueMigration:
        ({
          required dbPath,
          required lightwalletdUrl,
          required network,
          required accountUuid,
          required password,
          required saltBase64,
          int? walletOpenTipHeight,
        }) => onContinue?.call(accountUuid) ?? Future.value(_migrationResult()),
    scheduleBackgroundMigration: () async => true,
  );
}

LedgerImmediateMigrationService _ledgerImmediateMigrationService({
  required Future<List<LedgerVotingSignature>> signature,
  Object? firstSigningError,
  List<String>? discardedRequests,
}) {
  var signings = 0;
  return LedgerImmediateMigrationService(
    prepare: ({required accountUuid, required approvedPlan}) async {
      return rust_sync.KeystoneMigrationSigningRequest(
        requestId: 'ledger-immediate-request',
        messages: [
          rust_sync.KeystoneMigrationMessage(
            id: 'ledger-immediate-message',
            redactedPczt: Uint8List.fromList([1, 2, 3]),
            expectedSignatureCount: 1,
          ),
        ],
        signingBatchLimit: 1,
      );
    },
    signPczt: (_, _) async {
      if (signings++ == 0 && firstSigningError != null) throw firstSigningError;
      return signature;
    },
    loadProofStatus: ({required requestId}) async {
      return const rust_sync.KeystoneMigrationProofStatus(
        readyCount: 1,
        totalCount: 1,
        isReady: true,
        isFailed: false,
      );
    },
    complete:
        ({
          required accountUuid,
          required requestId,
          required signedMessages,
        }) async => _migrationResult(),
    discard: ({required accountUuid, required requestId}) async {
      discardedRequests?.add(requestId);
    },
  );
}

const _ledgerMigrationSignature = <int>[
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
];

rust_sync.KeystoneMigrationSigningRequest _keystoneDenominationRequest() {
  return rust_sync.KeystoneMigrationSigningRequest(
    requestId: 'denomination-request',
    messages: [
      rust_sync.KeystoneMigrationMessage(
        id: 'split-1',
        redactedPczt: Uint8List.fromList([1, 2, 3]),
        expectedSignatureCount: 1,
      ),
    ],
    signingBatchLimit: 50,
  );
}

rust_sync.IronwoodMigrationResult _migrationResult() {
  return rust_sync.IronwoodMigrationResult(
    txids: 'txid',
    status: 'broadcasted',
    broadcastedCount: 1,
    totalCount: 3,
    feeZatoshi: BigInt.from(10_000),
    migratedZatoshi: BigInt.from(4_120_000_000),
  );
}

/// How much of two concentric circles a rendered migration ring actually inks.
///
/// [midRuns] is the number of separated inked arcs at the middle of the stroke,
/// i.e. how many segments a viewer can still tell apart.
class _MigrationRingCoverage {
  const _MigrationRingCoverage({
    required this.midRuns,
    required this.midInkedFraction,
    required this.outerInkedFraction,
  });

  final int midRuns;
  final double midInkedFraction;
  final double outerInkedFraction;
}

/// Rasterizes [painter] at [dimension] and measures its ring geometry.
///
/// Sampling the bitmap rather than the painter's internals keeps the assertion
/// on what the user sees: whether the gaps survive and whether the outer edge
/// of a segment is cut back from its corners.
Future<_MigrationRingCoverage> _migrationRingCoverage(
  dynamic painter,
  double dimension,
) async {
  final recorder = ui.PictureRecorder();
  painter.paint(Canvas(recorder), Size.square(dimension));
  final side = dimension.round();
  final picture = recorder.endRecording();
  final image = await picture.toImage(side, side);
  picture.dispose();
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  final bytes = data!.buffer.asUint8List();

  var peakAlpha = 0;
  for (var index = 3; index < bytes.length; index += 4) {
    if (bytes[index] > peakAlpha) peakAlpha = bytes[index];
  }
  // The track colour is not opaque, so "inked" is relative to the strongest
  // pixel the painter actually produced.
  final inkThreshold = peakAlpha ~/ 2;

  // Mirrors `_MigrationRingPainter.paint`: radius = half the box minus 7, with
  // a 12px stroke centred on it.
  final centre = dimension / 2;
  final ringRadius = dimension / 2 - 7;
  bool inkedAt(double angle, double sampleRadius) {
    final x = (centre + math.cos(angle) * sampleRadius).round();
    final y = (centre + math.sin(angle) * sampleRadius).round();
    if (x < 0 || y < 0 || x >= side || y >= side) return false;
    return bytes[(y * side + x) * 4 + 3] > inkThreshold;
  }

  const samples = 3600;
  var midInked = 0;
  var outerInked = 0;
  var runs = 0;
  var previousInked = inkedAt(-math.pi / 2 - math.pi * 2 / samples, ringRadius);
  for (var index = 0; index < samples; index++) {
    final angle = -math.pi / 2 + math.pi * 2 * index / samples;
    final mid = inkedAt(angle, ringRadius);
    if (mid) midInked++;
    if (mid && !previousInked) runs++;
    previousInked = mid;
    if (inkedAt(angle, ringRadius + 4.5)) outerInked++;
  }

  return _MigrationRingCoverage(
    midRuns: runs,
    midInkedFraction: midInked / samples,
    outerInkedFraction: outerInked / samples,
  );
}

void _useMobileViewport(
  WidgetTester tester, {
  Size size = const Size(393, 852),
}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

/// Whether the migration option behind [option] shows as chosen.
bool _optionSelected(WidgetTester tester, Finder option) => tester
    .widget<MobileRadioCard>(
      find.descendant(of: option, matching: find.byType(MobileRadioCard)),
    )
    .selected;

void main() {
  test('private migration remains available outside Android', () {
    expect(supportsPrivateMobileIronwoodMigration(isAndroid: false), isTrue);
    expect(supportsPrivateMobileIronwoodMigration(isAndroid: true), isFalse);
  });

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadFigmaCompareFonts();
    RustLib.initMock(api: _rustApiFake);
  });

  tearDownAll(RustLib.dispose);

  setUp(() {
    _rustApiFake.reset();
    FlutterSecureStorage.setMockInitialValues({});
  });
  testWidgets(
    'Keystone cancel failure retains ownership and permits retry (mobile)',
    (tester) async {
      _useMobileViewport(tester, size: const Size(393, 852));
      final firstDiscard = Completer<void>();
      final lateProof = Completer<rust_sync.KeystoneMigrationProofStatus>();
      var discardCalls = 0;
      final discardedIds = <String>[];
      var proofCalls = 0;
      final service = _migrationService(
        ios: true,
        onProofStatus: (_) {
          proofCalls++;
          if (proofCalls == 1) return lateProof.future;
          return Future.value(
            const rust_sync.KeystoneMigrationProofStatus(
              readyCount: 1,
              totalCount: 1,
              isReady: true,
              isFailed: false,
            ),
          );
        },
        onDiscardKeystoneRequest: (id) async {
          discardedIds.add(id);
          discardCalls++;
          if (discardCalls == 1) await firstDiscard.future;
        },
      );
      final router = GoRouter(
        initialLocation: '/sign',
        routes: [
          GoRoute(
            path: '/sign',
            builder: (_, _) =>
                const MobileIronwoodMigrationKeystoneCombinedSignScreen(
                  approvedSchedule: [],
                ),
          ),
          GoRoute(
            path: '/migration/private/review',
            builder: (_, _) => const Text('Review route'),
          ),
          GoRoute(
            path: '/migration/options',
            builder: (_, _) => const Text('Review route'),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appBootstrapProvider.overrideWithValue(_bootstrap(hardware: true)),
            syncProvider.overrideWith(FakeSyncNotifier.new),
            ironwoodMigrationServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp.router(
            localizationsDelegates: appLocalizationsDelegates,
            routerConfig: router,
            builder: (_, child) =>
                AppTheme(data: AppThemeData.light, child: child!),
          ),
        ),
      );
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      VoidCallback cancel() => tester
          .widget<MobileIronwoodKeystoneSigningView>(
            find.byType(MobileIronwoodKeystoneSigningView),
          )
          .onCancel!;
      final staleCancel = cancel();
      staleCancel();
      staleCancel();
      await tester.pump();
      expect(discardCalls, 1);
      expect(find.text('Review route'), findsNothing);
      expect(
        tester
            .widgetList<AbsorbPointer>(find.byType(AbsorbPointer))
            .any((p) => p.absorbing),
        isTrue,
      );
      firstDiscard.completeError(StateError('Injected cancellation failure'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Review route'), findsNothing);
      expect(
        find.text('Could not cancel the signing request. Try again.'),
        findsOneWidget,
      );
      expect(
        proofCalls,
        2,
        reason: 'Resume polling for the same owned request after failure',
      );
      lateProof.complete(
        const rust_sync.KeystoneMigrationProofStatus(
          readyCount: 0,
          totalCount: 1,
          isReady: false,
          isFailed: true,
          message: 'Obsolete proof failure',
        ),
      );
      await tester.pump();
      expect(find.text('Obsolete proof failure'), findsNothing);
      expect(proofCalls, 2);
      cancel()();
      await tester.pumpAndSettle();
      expect(discardCalls, 2);
      expect(discardedIds[1], discardedIds[0]);
      expect(find.text('Review route'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(
        discardCalls,
        2,
        reason: 'Successful cleanup must not run again in dispose',
      );
    },
  );

  testWidgets(
    'Keystone cancel failure during QR preparation resumes the owned request',
    (tester) async {
      _useMobileViewport(tester);
      final counts = Completer<Uint32List>();
      _rustApiFake.pendingRoundCounts = counts;
      final discard = Completer<void>();
      final ids = <String>[];
      final service = _migrationService(
        ios: true,
        onDiscardKeystoneRequest: (id) async {
          ids.add(id);
          if (ids.length == 1) await discard.future;
        },
      );
      final router = GoRouter(
        initialLocation: '/sign',
        routes: [
          GoRoute(
            path: '/sign',
            builder: (_, _) =>
                const MobileIronwoodMigrationKeystoneCombinedSignScreen(
                  approvedSchedule: [],
                ),
          ),
          GoRoute(
            path: '/migration/options',
            builder: (_, _) => const Text('Review route'),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appBootstrapProvider.overrideWithValue(_bootstrap(hardware: true)),
            syncProvider.overrideWith(FakeSyncNotifier.new),
            ironwoodMigrationServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp.router(
            localizationsDelegates: appLocalizationsDelegates,
            routerConfig: router,
            builder: (_, child) =>
                AppTheme(data: AppThemeData.light, child: child!),
          ),
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      final view = find.byType(MobileIronwoodKeystoneSigningView);
      expect(
        tester.widget<MobileIronwoodKeystoneSigningView>(view).state,
        MobileIronwoodKeystoneSigningViewState.loading,
      );
      tester.widget<MobileIronwoodKeystoneSigningView>(view).onCancel!();
      await tester.pump();
      expect(ids, hasLength(1));
      discard.completeError(StateError('Injected cancellation failure'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(
        tester.widget<MobileIronwoodKeystoneSigningView>(view).state,
        MobileIronwoodKeystoneSigningViewState.ready,
      );
      expect(_rustApiFake.encodedRequestIds, [ids.single]);
      counts.complete(Uint32List.fromList([1]));
      await tester.pump();
      expect(_rustApiFake.encodedRequestIds, [ids.single]);
      tester.widget<MobileIronwoodKeystoneSigningView>(view).onCancel!();
      await tester.pumpAndSettle();
      expect(ids, [ids.first, ids.first]);
      expect(find.text('Review route'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final preparation in [false, true]) {
    for (final fast in [false, true]) {
      testWidgets(
        'mobile schedule manage ${preparation ? 'preparation' : 'migration'} '
        '${fast ? 'Fast' : 'stop'} waits for cleanup before navigating',
        (tester) async {
          _useMobileViewport(tester, size: const Size(375, 667));
          final release = Completer<void>();
          var calls = 0;
          var planCalls = 0;
          var status = _status(
            phase: kIronwoodMigrationBroadcastScheduledPhase,
            canAbandon: true,
          );
          late ProviderContainer container;
          final coordinator = _ManageTestMigrationCoordinator((
            account,
            run,
          ) async {
            expect(account, 'account-1');
            expect(run, 'run-1');
            calls++;
            // Rust can commit before native credential/outbox cleanup returns.
            status = _status(
              phase: kIronwoodMigrationCompletePhase,
              activeRunId: null,
            );
            container.invalidate(ironwoodMigrationStatusProvider);
            await release.future;
          });
          await tester.pumpWidget(
            _productionApp(
              initialLocation: preparation
                  ? '/migration/private/preparation-schedule'
                  : '/migration/private/schedule',
              migrationService: _migrationService(),
              liveSchedule: true,
              statusLoader: () async => status,
              migrationCoordinator: () => coordinator,
              immediatePlanLoader: () async {
                planCalls++;
                return _immediatePlan;
              },
            ),
          );
          await tester.pumpAndSettle();
          container = ProviderScope.containerOf(
            tester.element(
              find
                      .byType(MobileIronwoodMigrationScheduleScreen)
                      .evaluate()
                      .isNotEmpty
                  ? find.byType(MobileIronwoodMigrationScheduleScreen)
                  : find.byType(
                      MobileIronwoodMigrationPreparationScheduleScreen,
                    ),
            ),
          );
          final planSubscription = container.listen(
            ironwoodMigrationImmediatePlanProvider,
            (_, _) {},
          );
          addTearDown(planSubscription.close);
          await container.read(ironwoodMigrationImmediatePlanProvider.future);
          expect(planCalls, 1);
          await tester.tap(
            find.byKey(
              const ValueKey('mobile_ironwood_schedule_manage_button'),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(
              ValueKey(
                fast
                    ? 'mobile_ironwood_manage_fast'
                    : 'mobile_ironwood_manage_stop',
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.text('Transactions already broadcast will not be reverted.'),
            findsOneWidget,
          );
          final confirm = find.byKey(
            const ValueKey('mobile_ironwood_manage_confirm'),
          );
          await tester.tap(confirm);
          await tester.pumpAndSettle();
          expect(calls, 1);
          expect(planCalls, 1);
          expect(
            find.byKey(const ValueKey('mobile_ironwood_manage_dialog')),
            findsOneWidget,
          );
          expect(tester.widget<AppButton>(confirm).onPressed, isNull);
          expect(
            tester
                .widget<AppButton>(
                  find.byKey(const ValueKey('mobile_ironwood_manage_cancel')),
                )
                .onPressed,
            isNull,
          );
          await tester.binding.handlePopRoute();
          await tester.tapAt(const Offset(4, 4));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('mobile_ironwood_manage_dialog')),
            findsOneWidget,
          );
          release.complete();
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('mobile_ironwood_manage_dialog')),
            findsNothing,
          );
          expect(
            find.text(fast ? 'Fast Migration' : 'home route'),
            findsOneWidget,
          );
          expect(planCalls, fast ? 2 : 1);
          expect(calls, 1);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'mobile schedule manage hides actions for a non-abandonable run',
    (tester) async {
      _useMobileViewport(tester);
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/schedule',
          migrationService: _migrationService(),
          liveSchedule: true,
          status: _status(phase: kIronwoodMigrationWaitingConfirmationsPhase),
          migrationCoordinator: () =>
              _ManageTestMigrationCoordinator((_, _) async {
                fail('A non-abandonable migration cannot be stopped');
              }),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('mobile_ironwood_schedule_manage_button')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'mobile schedule manage cancels without stopping and rejects a changed run',
    (tester) async {
      _useMobileViewport(tester);
      var status = _status(
        phase: kIronwoodMigrationBroadcastScheduledPhase,
        canAbandon: true,
      );
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/schedule',
          migrationService: _migrationService(),
          liveSchedule: true,
          statusLoader: () async => status,
          migrationCoordinator: () => _ManageTestMigrationCoordinator((
            _,
            _,
          ) async {
            fail('Cancelled or stale confirmation must not stop a migration');
          }),
        ),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MobileIronwoodMigrationScheduleScreen)),
      );
      await tester.tap(
        find.byKey(const ValueKey('mobile_ironwood_schedule_manage_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('mobile_ironwood_manage_cancel')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('mobile_ironwood_manage_dialog')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey('mobile_ironwood_schedule_manage_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('mobile_ironwood_manage_fast')),
      );
      await tester.pumpAndSettle();
      status = _status(
        phase: kIronwoodMigrationBroadcastScheduledPhase,
        activeRunId: 'run-2',
        canAbandon: true,
      );
      container.invalidate(ironwoodMigrationStatusProvider);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<AppButton>(
              find.byKey(const ValueKey('mobile_ironwood_manage_confirm')),
            )
            .onPressed,
        isNull,
      );
      expect(
        find.text('This migration is no longer available to manage.'),
        findsOneWidget,
      );
    },
  );

  for (final failStatusRead in [false, true]) {
    testWidgets(
      'mobile schedule manage retries native cleanup after a terminal stop failure '
      '(status read fails: $failStatusRead)',
      (tester) async {
        _useMobileViewport(tester);
        var calls = 0;
        var statusUnavailable = false;
        var status = _status(
          phase: kIronwoodMigrationBroadcastScheduledPhase,
          canAbandon: true,
        );
        await tester.pumpWidget(
          _productionApp(
            initialLocation: '/migration/private/schedule',
            migrationService: _migrationService(),
            liveSchedule: true,
            statusLoader: () async {
              if (statusUnavailable) throw StateError('Status read failed');
              return status;
            },
            migrationCoordinator: () => _ManageTestMigrationCoordinator((
              account,
              run,
            ) async {
              expect(run, 'run-1');
              calls++;
              if (calls == 1) {
                statusUnavailable = failStatusRead;
                status = _status(
                  phase: kIronwoodMigrationCompletePhase,
                  activeRunId: null,
                );
                throw StateError('Native cleanup failed after Rust committed');
              }
            }),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('mobile_ironwood_schedule_manage_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('mobile_ironwood_manage_fast')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('mobile_ironwood_manage_confirm')),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('The migration could not be updated. Please try again.'),
          findsOneWidget,
        );
        expect(find.text('Fast Migration'), findsNothing);
        if (failStatusRead) {
          expect(
            tester
                .widget<AppButton>(
                  find.byKey(const ValueKey('mobile_ironwood_manage_confirm')),
                )
                .onPressed,
            isNull,
          );
          statusUnavailable = false;
          await tester.tap(
            find.byKey(const ValueKey('mobile_ironwood_manage_retry_status')),
          );
          await tester.pumpAndSettle();
        }
        await tester.tap(
          find.byKey(const ValueKey('mobile_ironwood_manage_confirm')),
        );
        await tester.pumpAndSettle();
        expect(calls, 2);
        expect(find.text('Fast Migration'), findsOneWidget);
      },
    );
  }

  testWidgets('connects the About and migration-steps screens', (tester) async {
    await tester.pumpWidget(_app(step: MobileIronwoodMigrationStep.intro));
    await tester.pumpAndSettle();

    expect(find.text('Zcash Network Update'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_ironwood_wordmark')),
      findsOneWidget,
    );
    expect(
      tester.getSize(
        find.byKey(const ValueKey('mobile_ironwood_legacy_connection_dot')),
      ),
      const Size.square(16),
    );
    expect(
      tester.getSize(
        find.byKey(const ValueKey('mobile_ironwood_target_connection_dot')),
      ),
      const Size.square(16),
    );
    final profilePictures = find.byType(AppProfilePicture);
    expect(profilePictures, findsNWidgets(2));
    expect(
      tester
              .getCenter(
                find.byKey(
                  const ValueKey('mobile_ironwood_legacy_connection_dot'),
                ),
              )
              .dy -
          tester.getCenter(profilePictures.first).dy,
      5,
    );
    expect(
      tester
              .getCenter(
                find.byKey(
                  const ValueKey('mobile_ironwood_target_connection_dot'),
                ),
              )
              .dy -
          tester.getCenter(profilePictures.last).dy,
      5,
    );
    expect(find.text('A new shielded pool for Zcash.'), findsOneWidget);
    expect(find.text('Official release note'), findsOneWidget);

    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();

    expect(find.text('How Migration Works'), findsOneWidget);
    expect(find.text('About'), findsOneWidget);
    expect(find.textContaining('/3'), findsNothing);
    expect(find.textContaining('Choose how you migrate'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_ironwood_process_step_1')),
      findsOneWidget,
    );
    expect(find.textContaining('Prepare your balance'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_ironwood_process_step_2')),
      findsOneWidget,
    );
    expect(find.textContaining('Move to Ironwood'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_ironwood_process_step_3')),
      findsOneWidget,
    );
    expect(find.text('Spend as funds arrive'), findsOneWidget);
    expect(
      tester
          .widget<Text>(find.text('Choose how you migrate'))
          .style
          ?.fontWeight,
      FontWeight.w500,
    );
    expect(tester.widget<Text>(find.text('1')).style?.fontSize, 16);
    expect(
      tester.widget<Text>(find.text('1')).style?.fontWeight,
      FontWeight.w400,
    );
  });

  testWidgets('uses dark semantic colors in the About migration hero', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(step: MobileIronwoodMigrationStep.intro, theme: AppThemeData.dark),
    );
    await tester.pumpAndSettle();

    BoxDecoration decorationFor(String key) {
      final keyed = find.byKey(ValueKey(key));
      final widget = tester.widget(keyed);
      final container = widget is Container
          ? widget
          : tester.widget<Container>(
              find.descendant(of: keyed, matching: find.byType(Container)),
            );
      return container.decoration! as BoxDecoration;
    }

    expect(
      decorationFor('mobile_ironwood_legacy_connection_line').color,
      AppThemeData.dark.colors.border.medium,
    );
    expect(
      decorationFor('mobile_ironwood_target_connection_line').color,
      AppThemeData.dark.colors.icon.success,
    );

    final legacyDot = decorationFor('mobile_ironwood_legacy_connection_dot');
    final targetDot = decorationFor('mobile_ironwood_target_connection_dot');
    expect(legacyDot.color, AppThemeData.dark.colors.border.medium);
    expect(targetDot.color, AppThemeData.dark.colors.icon.success);
    expect(
      (legacyDot.border! as Border).top.color,
      AppThemeData.dark.colors.background.ground,
    );
    expect(
      (targetDot.border! as Border).top.color,
      AppThemeData.dark.colors.background.ground,
    );
    expect(
      tester.widget<Text>(find.text('Migration')).style!.color,
      AppThemeData.dark.colors.text.inverse,
    );
    expect(
      tester.widget<Text>(find.text('Ironwood Pool')).style!.color,
      AppThemeData.dark.colors.text.positiveStrong,
    );
  });

  testWidgets('moving the rest of an upgrade-stopped run names it on options', (
    tester,
  ) async {
    final stopped = _status(
      phase: kIronwoodMigrationStoppedByUpgradePhase,
      activeRunId: null,
    );
    final cta = IronwoodHomeMigrationCtaState.stopped(
      network: 'main',
      accountUuid: 'account-1',
      status: stopped,
    );
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/options',
        migrationService: _migrationService(),
        status: stopped,
        ctaBuilder: () => cta,
        extraOverrides: [
          ironwoodHomeMigrationPresentationProvider.overrideWithValue(cta),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('How to Move the Rest'), findsOneWidget);
    expect(
      find.text(
        '142.23 ZEC is still in Orchard. Choose between more privacy over '
        'time or a faster migration.',
      ),
      findsOneWidget,
    );
    // Back returns to the stopped run rather than the first-run explainer.
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('mobile_ironwood_upgrade_stop_move_remaining')),
      findsOneWidget,
    );
    expect(find.text('Move remaining balance'), findsOneWidget);
  });

  testWidgets('shows the migration type choice and preview selection', (
    tester,
  ) async {
    await tester.pumpWidget(_app(step: MobileIronwoodMigrationStep.options));
    await tester.pumpAndSettle();

    expect(find.text('Choose How to Migrate'), findsOneWidget);
    expect(find.text('How to Migrate'), findsOneWidget);
    expect(find.textContaining('/3'), findsNothing);
    expect(find.text('Private'), findsOneWidget);
    expect(find.text('Recommended'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_ironwood_recommended_badge')),
      findsOneWidget,
    );
    expect(
      find.text(
        'Splits transactions into multiple parts to minimize traceability '
        'but will take several hours to days.',
      ),
      findsOneWidget,
    );
    expect(find.text('Immediate'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_ironwood_immediate_option')),
      findsOneWidget,
    );
    expect(
      find.text(
        'Fast (~4 mins per transaction) but less private. '
        'You may need to approve several transactions.',
      ),
      findsOneWidget,
    );
    expect(find.text('Customise'), findsNothing);
    expect(find.text('Advanced'), findsNothing);

    final subtitle = tester.widget<Text>(
      find.text(
        'Choose between more privacy over time or a faster migration. '
        'You can review the details before anything moves.',
      ),
    );
    expect(subtitle.textAlign, TextAlign.center);
    // The standard radio card: Medium until chosen, SemiBold once chosen.
    expect(
      tester.widget<Text>(find.text('Immediate')).style?.fontWeight,
      FontWeight.w500,
    );
    expect(
      tester
          .widget<Text>(
            find.text(
              'Fast (~4 mins per transaction) but less private. '
              'You may need to approve several transactions.',
            ),
          )
          .style
          ?.fontWeight,
      FontWeight.w500,
    );
    final immediateIconOpacity = tester.widget<Opacity>(
      find
          .ancestor(
            of: find.descendant(
              of: find.byKey(
                const ValueKey('mobile_ironwood_immediate_option'),
              ),
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is AppIcon && widget.name == AppIcons.migrationFast,
              ),
            ),
            matching: find.byType(Opacity),
          )
          .first,
    );
    expect(immediateIconOpacity.opacity, 0.5);
    expect(
      (tester
                  .widget<DecoratedBox>(
                    find.byKey(
                      const ValueKey('mobile_ironwood_recommended_badge'),
                    ),
                  )
                  .decoration
              as BoxDecoration)
          .color,
      const Color(0xFF00A460),
    );

    final privateOption = find.byKey(
      const ValueKey('mobile_ironwood_private_option'),
    );
    final immediateOption = find.byKey(
      const ValueKey('mobile_ironwood_immediate_option'),
    );
    expect(_optionSelected(tester, privateOption), isTrue);
    expect(_optionSelected(tester, immediateOption), isFalse);
    await tester.tap(immediateOption);
    await tester.pump();
    expect(_optionSelected(tester, immediateOption), isTrue);
    expect(_optionSelected(tester, privateOption), isFalse);

    await tester.tap(immediateOption);
    await tester.pump();
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Review Migration Plan'), findsOneWidget);
    expect(find.text('Privacy trade-off'), findsOneWidget);
  });

  testWidgets('routes Keystone Immediate migration through mobile signing', (
    tester,
  ) async {
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/options',
        migrationService: _migrationService(),
        hardware: true,
        hardwareSignerKind: HardwareSignerKind.keystone,
      ),
    );
    await tester.pumpAndSettle();

    final immediateOption = find.byKey(
      const ValueKey('mobile_ironwood_immediate_option'),
    );
    final immediateGesture = find.descendant(
      of: immediateOption,
      matching: find.byType(GestureDetector),
    );
    expect(tester.widget<GestureDetector>(immediateGesture).onTap, isNotNull);
    await tester.tap(immediateOption);
    await tester.pump();
    expect(_optionSelected(tester, immediateOption), isTrue);

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Review Migration Plan'), findsOneWidget);
    expect(
      find.widgetWithText(AppButton, 'Consider another option'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Consider choosing a Private Migration option.'),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_immediate_broadcast_button')),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(
        'keystone immediate sign route:${_immediatePlan.migratedZatoshi}',
      ),
      findsOneWidget,
    );
  });

  testWidgets('leaves migration choices before preparing the private plan', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final planCompleter = Completer<rust_sync.OrchardMigrationPrivatePlan?>();
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/options',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
        ),
        privatePlanFuture: planCompleter.future,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byKey(const ValueKey('mobile_ironwood_migration_start_loading')),
      findsOneWidget,
    );
    expect(find.text('Choose How to Migrate').hitTestable(), findsNothing);

    // Plan resolution and draft creation now belong to the dedicated start
    // route, which remains non-dismissible while work is in flight.
    final lockedPop = tester.widget<PopScope>(
      find
          .ancestor(
            of: find.byKey(
              const ValueKey('mobile_ironwood_migration_start_loading'),
            ),
            matching: find.byKey(
              const ValueKey('mobile_ironwood_migration_back_scope'),
            ),
          )
          .first,
    );
    expect(lockedPop.canPop, isFalse);

    planCompleter.complete(_plan);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });

  // Mobile saves a draft before starting, so a refused start lands on the
  // status screen, which resumes the draft and shows the refusal.
  for (final refusal in [
    (
      error:
          "Migrations can't start this close to the network upgrade. Try "
          'again after it activates.',
      copy: networkUpgradeHoldText(testL10n),
    ),
    (
      error:
          'Migration schedule was drawn before the network upgrade; review '
          'the plan again',
      copy: testL10n.sendPaymentRequestCheckUpgradeScheduleChanged,
    ),
  ]) {
    testWidgets('a draft resume explains an upgrade refusal: ${refusal.copy}', (
      tester,
    ) async {
      _useMobileViewport(tester);
      final draftStatus = _status(
        phase: kIronwoodMigrationAwaitingPreparationPhase,
      );

      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(
            onGetStatus: () async => draftStatus,
            onStart: (_, _) => Future.error(StateError(refusal.error)),
          ),
          status: draftStatus,
          ctaBuilder: () => IronwoodHomeMigrationCtaState.resume(
            network: 'main',
            accountUuid: 'account-1',
            status: draftStatus,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(refusal.copy), findsOneWidget);
      expect(find.textContaining('network upgrade;'), findsNothing);
      expect(find.text('Continue preparation'), findsOneWidget);
    });
  }

  testWidgets('a failed plan is retryable on the preparation screen', (
    tester,
  ) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/options',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
        ),
        privatePlanLoader: () =>
            Future<rust_sync.OrchardMigrationPrivatePlan?>.error(
              StateError('plan unavailable'),
            ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();

    expect(find.text("Couldn't start migration. Try again."), findsOneWidget);
    expect(
      find.byKey(
        const ValueKey('mobile_ironwood_migration_start_retry_button'),
      ),
      findsOneWidget,
    );

    // The error phase is the one leavable state on this screen. It was reached
    // with `go`, so there is nothing to pop; back has to route to the options
    // screen instead of doing nothing.
    await _simulateSystemBack(tester);
    await tester.pumpAndSettle();

    expect(find.text('Choose How to Migrate'), findsOneWidget);
    expect(
      find.byKey(
        const ValueKey('mobile_ironwood_migration_start_retry_button'),
      ),
      findsNothing,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('routes private migration by actual notification authorization', (
    tester,
  ) async {
    _useMobileViewport(tester);
    var authorization = IronwoodMigrationNotificationAuthorizationStatus.denied;
    final planCompleter = Completer<rust_sync.OrchardMigrationPrivatePlan?>();
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/options',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async => authorization,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Keep your migration on schedule'), findsOneWidget);

    authorization = IronwoodMigrationNotificationAuthorizationStatus.authorized;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/options',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async => authorization,
        ),
        privatePlanFuture: planCompleter.future,
        hardware: true,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byKey(const ValueKey('mobile_ironwood_migration_start_loading')),
      findsOneWidget,
    );
    expect(find.text('Choose How to Migrate').hitTestable(), findsNothing);
    expect(find.text('Preparing your migration'), findsOneWidget);

    planCompleter.complete(_plan);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();

    expect(find.text('Ready to sign'), findsOneWidget);
    await tester.tap(
      find.byKey(
        const ValueKey('mobile_ironwood_migration_start_continue_button'),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(
        'keystone combined sign route:${_plan.scheduledTransfers.length}',
      ),
      findsOneWidget,
    );
    expect(find.text('Review Migration Plan'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
    'prepares software migration on a dedicated loading screen for at least '
    'three seconds',
    (tester) async {
      _useMobileViewport(tester);
      var startCount = 0;
      var started = false;
      final startedStatus = _status(
        phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
      );
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/options',
          migrationService: _migrationService(
            ios: true,
            getNotificationAuthorizationStatus: () async =>
                IronwoodMigrationNotificationAuthorizationStatus.authorized,
          ),
          startedStatus: startedStatus,
          ctaBuilder: () => started
              ? IronwoodHomeMigrationCtaState.resume(
                  network: 'main',
                  accountUuid: 'account-1',
                  status: startedStatus,
                )
              : const IronwoodHomeMigrationCtaState.start(
                  network: 'main',
                  accountUuid: 'account-1',
                ),
          migrationCoordinator: () => _StartScreenTestMigrationCoordinator((
            accountUuid,
            approvedSchedule,
          ) async {
            startCount += 1;
            started = true;
          }),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.byKey(const ValueKey('mobile_ironwood_migration_start_loading')),
        findsOneWidget,
      );
      expect(find.text('Choose How to Migrate').hitTestable(), findsNothing);
      expect(startCount, 1);

      await tester.pump(const Duration(milliseconds: 2999));
      expect(
        find.byKey(const ValueKey('mobile_ironwood_migration_start_loading')),
        findsOneWidget,
      );

      await tester.pump(const Duration(milliseconds: 1));
      await tester.pumpAndSettle();
      expect(
        find.byType(MobileIronwoodMigrationPrivateStatusScreen),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('mobile_ironwood_migration_start_loading')),
        findsNothing,
      );
    },
  );

  testWidgets('rotates shimmering preparation messages while work is pending', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final planCompleter = Completer<rust_sync.OrchardMigrationPrivatePlan?>();
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/start',
        migrationService: _migrationService(ios: true),
        privatePlanFuture: planCompleter.future,
      ),
    );
    await tester.pump();

    expect(find.text('Preparing your migration...'), findsOneWidget);
    expect(
      find.byKey(
        const ValueKey('mobile_ironwood_migration_start_loading_indicator'),
      ),
      findsOneWidget,
    );
    expect(
      tester.getSize(
        find.byKey(
          const ValueKey('mobile_ironwood_migration_start_loading_indicator'),
        ),
      ),
      const Size(196, 12),
    );
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is AppIcon && widget.name == AppIcons.chevronBackward,
      ),
      findsNothing,
    );

    await tester.pump(const Duration(milliseconds: 1400));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Organizing migration batches...'), findsOneWidget);
    expect(
      find.byKey(
        const ValueKey('mobile_ironwood_migration_start_loading_indicator'),
      ),
      findsOneWidget,
    );

    // Exhaust the non-cancellable minimum-delay Future before disposing the
    // still-pending plan fixture; the periodic message timer is cancelled by
    // the screen itself.
    await tester.pump(const Duration(milliseconds: 1350));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
    'prepares Keystone on the loading screen and waits for Continue before '
    'opening signing',
    (tester) async {
      _useMobileViewport(tester);
      var prepareCount = 0;
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/options',
          migrationService: _migrationService(
            ios: true,
            getNotificationAuthorizationStatus: () async =>
                IronwoodMigrationNotificationAuthorizationStatus.authorized,
            onPrepareKeystoneSingleQr: (_, _) async {
              prepareCount += 1;
              return _keystoneDenominationRequest();
            },
          ),
          hardware: true,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.byKey(const ValueKey('mobile_ironwood_migration_start_loading')),
        findsOneWidget,
      );
      expect(prepareCount, 1);
      expect(
        find.byKey(
          const ValueKey('mobile_ironwood_migration_start_continue_button'),
        ),
        findsNothing,
      );

      await tester.pump(const Duration(seconds: 3));
      await tester.pump();

      expect(find.text('Ready to sign'), findsOneWidget);
      expect(
        find.byKey(
          const ValueKey('mobile_ironwood_migration_start_continue_button'),
        ),
        findsOneWidget,
      );
      expect(find.text('Scan with Keystone'), findsNothing);

      await tester.tap(
        find.byKey(
          const ValueKey('mobile_ironwood_migration_start_continue_button'),
        ),
      );
      await tester.pumpAndSettle();

      expect(prepareCount, 1);
      expect(
        find.text(
          'keystone combined sign route:${_plan.scheduledTransfers.length}',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('starts a direct-note private plan after visible preparation', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final directNotePlan = _planWith(denominationSplitStageCount: 0);
    final readyStatus = _status(
      phase: kIronwoodMigrationReadyToMigratePhase,
      pendingSplitStageCount: 0,
    );
    var started = false;
    var startCount = 0;

    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/options',
        migrationService: _migrationService(
          ios: true,
          onStart: (accountUuid, approvedSchedule) async {
            expect(accountUuid, 'account-1');
            expect(approvedSchedule, directNotePlan.scheduledTransfers);
            started = true;
            startCount++;
            return _migrationResult();
          },
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
        ),
        privatePlan: directNotePlan,
        startedStatus: readyStatus,
        ctaBuilder: () => started
            ? IronwoodHomeMigrationCtaState.resume(
                network: 'main',
                accountUuid: 'account-1',
                status: readyStatus,
              )
            : const IronwoodHomeMigrationCtaState.start(
                network: 'main',
                accountUuid: 'account-1',
              ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_private_option')),
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Preparing your migration'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    expect(startCount, 1);
    expect(find.text('Preparing your migration'), findsNothing);
    expect(find.text('Ironwood Migration'), findsOneWidget);
  });

  testWidgets('completes a direct-note Keystone draft after visible loading', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final directNotePlan = _planWith(denominationSplitStageCount: 0);
    final readyStatus = _status(
      phase: kIronwoodMigrationReadyToMigratePhase,
      pendingSplitStageCount: 0,
    );
    var completionCount = 0;
    var denominationRouteBuildCount = 0;

    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/options',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
          onPrepareKeystoneDenominations: (_) async =>
              rust_sync.KeystoneMigrationSigningRequest(
                requestId: 'direct-note-request',
                messages: const [],
                signingBatchLimit: 50,
              ),
          onCompleteKeystoneDenominations:
              (accountUuid, approvedSchedule) async {
                expect(accountUuid, 'account-1');
                expect(approvedSchedule, directNotePlan.scheduledTransfers);
                completionCount += 1;
                return _migrationResult();
              },
        ),
        hardware: true,
        privatePlan: directNotePlan,
        status: readyStatus,
        realKeystoneDenominationRoute: true,
        onKeystoneDenominationRouteBuilt: () {
          denominationRouteBuildCount += 1;
        },
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Preparing your migration'), findsOneWidget);

    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    expect(completionCount, 1);
    expect(denominationRouteBuildCount, 0);
    expect(find.byType(KeystoneQrScannerCard), findsNothing);
    expect(find.text('Ironwood Migration'), findsOneWidget);
  });

  testWidgets(
    'does not return to About while the started Keystone status refreshes',
    (tester) async {
      _useMobileViewport(tester);
      final directNotePlan = _planWith(denominationSplitStageCount: 0);
      final readyStatus = _status(
        phase: kIronwoodMigrationReadyToMigratePhase,
        pendingSplitStageCount: 0,
      );
      final refreshedCta = Completer<IronwoodHomeMigrationCtaState>();
      var ctaLoadCount = 0;
      var completionCount = 0;

      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/cta-prime',
          migrationService: _migrationService(
            ios: true,
            getNotificationAuthorizationStatus: () async =>
                IronwoodMigrationNotificationAuthorizationStatus.authorized,
            onPrepareKeystoneDenominations: (_) async =>
                rust_sync.KeystoneMigrationSigningRequest(
                  requestId: 'direct-note-request',
                  messages: const [],
                  signingBatchLimit: 50,
                ),
            onCompleteKeystoneDenominations:
                (accountUuid, approvedSchedule) async {
                  completionCount += 1;
                  return _migrationResult();
                },
          ),
          hardware: true,
          privatePlan: directNotePlan,
          ctaLoader: () {
            ctaLoadCount += 1;
            if (ctaLoadCount == 1) {
              return Future.value(
                const IronwoodHomeMigrationCtaState.start(
                  network: 'main',
                  accountUuid: 'account-1',
                ),
              );
            }
            return refreshedCta.future;
          },
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('open_migration_options')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
      );

      for (
        var pumpCount = 0;
        completionCount == 0 && pumpCount < 20;
        pumpCount++
      ) {
        await tester.pump();
      }
      expect(completionCount, 1);
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();

      expect(find.text('intro route'), findsNothing);

      refreshedCta.complete(
        IronwoodHomeMigrationCtaState.resume(
          network: 'main',
          accountUuid: 'account-1',
          status: readyStatus,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('intro route'), findsNothing);
      expect(find.text('Ironwood Migration'), findsOneWidget);
    },
  );

  testWidgets('prepares the combined Keystone request on the QR route', (
    tester,
  ) async {
    _useMobileViewport(tester);
    var prepareCount = 0;
    var draftCount = 0;
    var denominationPrepareCount = 0;

    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/options',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
          onPrepareKeystoneSingleQr: (accountUuid, approvedSchedule) async {
            prepareCount += 1;
            expect(accountUuid, 'account-1');
            expect(approvedSchedule, _plan.scheduledTransfers);
            return _keystoneDenominationRequest();
          },
          onPrepareKeystoneDenominations: (_) async {
            denominationPrepareCount += 1;
            return _keystoneDenominationRequest();
          },
          onCreatePrivateDraft: (_, _) async {
            draftCount += 1;
            return 'private-draft-run';
          },
        ),
        hardware: true,
        privatePlan: _plan,
        realKeystoneCombinedRoute: true,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Preparing your migration'), findsOneWidget);

    await tester.pump(const Duration(seconds: 3));
    await tester.pump();

    expect(prepareCount, 1);
    expect(find.text('Ready to sign'), findsOneWidget);
    // Combined signing must not save a draft first: the combined prepare
    // rejects any already-active run, and the legacy denomination prepare is
    // not part of this flow.
    expect(draftCount, 0);
    expect(denominationPrepareCount, 0);
    await tester.tap(
      find.byKey(
        const ValueKey('mobile_ironwood_migration_start_continue_button'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Scan with Keystone'), findsOneWidget);
  });

  testWidgets(
    'starts a split private plan on the dedicated preparation screen',
    (tester) async {
      _useMobileViewport(tester);
      final startCompleter = Completer<rust_sync.IronwoodMigrationResult>();
      final startedStatus = _status(
        phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
      );
      var started = false;

      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/options',
          migrationService: _migrationService(
            ios: true,
            getNotificationAuthorizationStatus: () async =>
                IronwoodMigrationNotificationAuthorizationStatus.authorized,
          ),
          migrationCoordinator: () => _StartScreenTestMigrationCoordinator((
            accountUuid,
            approvedSchedule,
          ) async {
            expect(accountUuid, 'account-1');
            expect(approvedSchedule, _plan.scheduledTransfers);
            started = true;
            await startCompleter.future;
          }),
          startedStatus: startedStatus,
          ctaBuilder: () => started
              ? IronwoodHomeMigrationCtaState.resume(
                  network: 'main',
                  accountUuid: 'account-1',
                  status: startedStatus,
                )
              : const IronwoodHomeMigrationCtaState.start(
                  network: 'main',
                  accountUuid: 'account-1',
                ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(started, isTrue);
      expect(
        find.byKey(const ValueKey('mobile_ironwood_migration_start_loading')),
        findsOneWidget,
      );
      expect(find.text('Choose How to Migrate').hitTestable(), findsNothing);
      expect(find.text('Preparing your migration'), findsOneWidget);

      startCompleter.complete(_migrationResult());
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'saves a software private draft only after the notification gate',
    (tester) async {
      _useMobileViewport(tester);
      var savedDraftCount = 0;
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/options',
          migrationService: _migrationService(
            onCreatePrivateDraft: (accountUuid, approvedSchedule) async {
              savedDraftCount += 1;
              expect(accountUuid, 'account-1');
              expect(approvedSchedule, _plan.scheduledTransfers);
              return 'software-draft-run';
            },
            getNotificationAuthorizationStatus: () async =>
                IronwoodMigrationNotificationAuthorizationStatus.denied,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
      );
      await tester.pumpAndSettle();

      expect(savedDraftCount, 0);
      expect(find.text('Keep your migration on schedule'), findsOneWidget);

      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue without notifications'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();

      expect(savedDraftCount, 1);
      expect(find.text('Preparing your migration'), findsOneWidget);
      expect(
        find.text('Keep your migration on schedule').hitTestable(),
        findsNothing,
      );
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    },
  );

  testWidgets('resumes a saved software draft inside migration status', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final draftStatus = _status(
      phase: kIronwoodMigrationAwaitingPreparationPhase,
    );
    final resumedStatus = _status(
      phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
    );
    var resumed = false;
    var startCount = 0;

    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(
          onGetStatus: () async => resumed ? resumedStatus : draftStatus,
          onStart: (accountUuid, approvedSchedule) async {
            expect(accountUuid, 'account-1');
            expect(approvedSchedule, isEmpty);
            startCount += 1;
            resumed = true;
            return _migrationResult();
          },
        ),
        status: draftStatus,
        startedStatus: resumedStatus,
        ctaBuilder: () => IronwoodHomeMigrationCtaState.resume(
          network: 'main',
          accountUuid: 'account-1',
          status: resumed ? resumedStatus : draftStatus,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(startCount, 1);
    expect(find.text('Preparing your migration'), findsOneWidget);
  });

  testWidgets('retries a failed software draft resume from migration status', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final draftStatus = _status(
      phase: kIronwoodMigrationAwaitingPreparationPhase,
    );
    final resumedStatus = _status(
      phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
    );
    var resumed = false;
    var startCount = 0;

    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(
          onGetStatus: () async => resumed ? resumedStatus : draftStatus,
          onStart: (_, approvedSchedule) async {
            expect(approvedSchedule, isEmpty);
            startCount += 1;
            if (startCount == 1) {
              throw StateError('temporary preparation failure');
            }
            resumed = true;
            return _migrationResult();
          },
        ),
        status: draftStatus,
        startedStatus: resumedStatus,
        ctaBuilder: () => IronwoodHomeMigrationCtaState.resume(
          network: 'main',
          accountUuid: 'account-1',
          status: resumed ? resumedStatus : draftStatus,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(startCount, 1);
    expect(find.text("Couldn't start migration. Try again."), findsOneWidget);
    expect(find.text('Continue preparation'), findsOneWidget);

    await tester.tap(find.text('Continue preparation'));
    await tester.pumpAndSettle();

    expect(startCount, 2);
    expect(find.text("Couldn't start migration. Try again."), findsNothing);
    expect(find.text('Preparing your migration'), findsOneWidget);
  });

  testWidgets(
    'refreshes status without restarting when a saved draft already advanced',
    (tester) async {
      _useMobileViewport(tester);
      final draftStatus = _status(
        phase: kIronwoodMigrationAwaitingPreparationPhase,
      );
      final advancedStatus = _status(
        phase: kIronwoodMigrationReadyToMigratePhase,
        pendingSplitStageCount: 0,
      );
      var advancedObserved = false;
      var startCount = 0;

      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(
            onGetStatus: () async {
              advancedObserved = true;
              return advancedStatus;
            },
            onStart: (_, _) async {
              startCount += 1;
              return _migrationResult();
            },
          ),
          status: draftStatus,
          ctaBuilder: () => IronwoodHomeMigrationCtaState.resume(
            network: 'main',
            accountUuid: 'account-1',
            status: advancedObserved ? advancedStatus : draftStatus,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(startCount, 0);
      expect(find.text('Ironwood Migration'), findsOneWidget);
    },
  );

  testWidgets('requests notifications only after the explicit allow action', (
    tester,
  ) async {
    _useMobileViewport(tester);
    var authorization =
        IronwoodMigrationNotificationAuthorizationStatus.notDetermined;
    var requestCount = 0;
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/notifications',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async => authorization,
          requestNotificationAuthorization: () async {
            requestCount++;
            authorization =
                IronwoodMigrationNotificationAuthorizationStatus.authorized;
            return true;
          },
        ),
        privatePlan: _plan,
        status: _status(
          phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(requestCount, 0);
    final allowButton = tester.widget<AppButton>(
      find.ancestor(
        of: find.text('Allow notifications'),
        matching: find.byType(AppButton),
      ),
    );
    expect(allowButton.enabledBackgroundColor, const Color(0xFF052C1B));
    expect(allowButton.pressedBackgroundColor, isNotNull);
    final notNowButton = tester.widget<AppButton>(
      find.ancestor(of: find.text('Not now'), matching: find.byType(AppButton)),
    );
    expect(notNowButton.variant, AppButtonVariant.ghost);
    expect(notNowButton.pressedBackgroundColor, isNotNull);

    await tester.tap(find.text('Allow notifications'));
    await tester.pumpAndSettle();

    expect(requestCount, 1);
    expect(find.text('Preparing your migration'), findsOneWidget);
    expect(find.text('Review Migration Plan'), findsNothing);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });

  testWidgets('requires confirmation before continuing without notifications', (
    tester,
  ) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/notifications',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.denied,
        ),
        privatePlan: _plan,
        status: _status(
          phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(find.text('Continue without notifications?'), findsOneWidget);

    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(find.text('Continue without notifications?'), findsNothing);
    expect(find.text('Keep your migration on schedule'), findsOneWidget);

    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue without notifications'));
    await tester.pumpAndSettle();
    expect(find.text('Preparing your migration'), findsOneWidget);
    expect(find.text('Review Migration Plan'), findsNothing);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });

  testWidgets(
    'shows a retry on the start screen when draft persistence fails',
    (tester) async {
      _useMobileViewport(tester);
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/notifications',
          migrationService: _migrationService(
            ios: true,
            getNotificationAuthorizationStatus: () async =>
                IronwoodMigrationNotificationAuthorizationStatus.denied,
            onCreatePrivateDraft: (_, _) async =>
                throw StateError('draft write failed'),
          ),
          privatePlan: _plan,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue without notifications'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.text('Preparing your migration'), findsOneWidget);

      await tester.pump(const Duration(seconds: 3));
      await tester.pump();

      expect(find.text("Couldn't start migration. Try again."), findsOneWidget);
      expect(
        find.byKey(
          const ValueKey('mobile_ironwood_migration_start_retry_button'),
        ),
        findsOneWidget,
      );
      expect(find.text('Keep your migration on schedule'), findsNothing);
    },
  );

  testWidgets('keeps design label and opens Settings after denial', (
    tester,
  ) async {
    _useMobileViewport(tester);
    var settingsOpenCount = 0;
    var requestCount = 0;
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/notifications',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.denied,
          requestNotificationAuthorization: () async {
            requestCount++;
            return false;
          },
          openNotificationSettings: () async {
            settingsOpenCount++;
            return true;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Allow notifications'), findsOneWidget);
    expect(find.text('Open Settings'), findsNothing);
    expect(
      find.text('Notifications are disabled in iOS Settings.'),
      findsNothing,
    );

    await tester.tap(find.text('Allow notifications'));
    await tester.pumpAndSettle();

    expect(requestCount, 0);
    expect(settingsOpenCount, 1);
  });

  testWidgets('keeps the fast review warning readable in dark mode', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        step: MobileIronwoodMigrationStep.fastReview,
        theme: AppThemeData.dark,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Fast Migration'), findsOneWidget);
    expect(find.textContaining('/3'), findsNothing);
    final warning = tester.widget<Text>(find.text('Privacy trade-off'));
    expect(warning.style?.color, AppThemeData.dark.colors.text.inverse);
    final card = tester.widget<DecoratedBox>(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_ironwood_fast_privacy_card')),
        matching: find.byType(DecoratedBox),
      ),
    );
    expect(
      (card.decoration as BoxDecoration).color,
      AppThemeData.dark.colors.background.inverse,
    );
    final privacyIcon = tester.widget<AppIcon>(
      find.byKey(const ValueKey('mobile_ironwood_fast_privacy_icon')),
    );
    expect(privacyIcon.name, AppIcons.transparentBalance);
    expect(privacyIcon.size, 20);
    expect(
      tester
          .getSize(
            find.byKey(const ValueKey('mobile_ironwood_fast_privacy_card')),
          )
          .height,
      189,
    );
    expect(find.text('142.22 ZEC'), findsOneWidget);
    expect(find.text('Est. transaction time'), findsOneWidget);
    expect(find.text('~4 mins'), findsOneWidget);
    final continueButton = find.byKey(
      const ValueKey('mobile_ironwood_immediate_broadcast_button'),
    );
    expect(tester.widget<AppButton>(continueButton).onPressed, isNotNull);
    expect(
      find.byKey(const ValueKey('mobile_ironwood_fast_acknowledgement')),
      findsNothing,
    );
    expect(find.text('Continue anyway'), findsOneWidget);
    expect(find.text('Authorise anyway'), findsNothing);
  });

  testWidgets('Android shows Private disabled and selects Immediate', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        step: MobileIronwoodMigrationStep.options,
        privateMigrationSupported: false,
      ),
    );
    await tester.pumpAndSettle();

    final privateOption = find.byKey(
      const ValueKey('mobile_ironwood_private_option'),
    );
    final immediateOption = find.byKey(
      const ValueKey('mobile_ironwood_immediate_option'),
    );
    expect(find.text('Choose How to Migrate'), findsOneWidget);
    expect(find.text('Private'), findsOneWidget);
    expect(find.text('Immediate'), findsOneWidget);
    expect(
      find.text(
        'Private migration is temporarily unavailable on Android. '
        'Choose Immediate to continue.',
      ),
      findsOneWidget,
    );
    expect(find.text('Not available on Android.'), findsOneWidget);
    expect(find.text('Recommended'), findsNothing);
    expect(_optionSelected(tester, privateOption), isFalse);
    expect(_optionSelected(tester, immediateOption), isTrue);

    final privateGesture = find.descendant(
      of: privateOption,
      matching: find.byType(GestureDetector),
    );
    expect(tester.widget<GestureDetector>(privateGesture).onTap, isNull);
    double optionOpacity(Finder option) => tester
        .widget<AnimatedOpacity>(
          find.descendant(of: option, matching: find.byType(AnimatedOpacity)),
        )
        .opacity;
    expect(optionOpacity(privateOption), 0.5);
    expect(optionOpacity(immediateOption), 1);

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Fast Migration'), findsOneWidget);
    expect(find.text('Consider another option'), findsOneWidget);
  });

  testWidgets(
    'shows the computed immediate completion estimate in production',
    (tester) async {
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/fast/review',
          migrationService: _migrationService(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Est. transaction time'), findsOneWidget);
      expect(find.text('~4 mins'), findsOneWidget);
      expect(find.text('A few minutes'), findsNothing);
    },
  );

  testWidgets('shows the exact immediate plan amount at a rounding boundary', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        step: MobileIronwoodMigrationStep.fastReview,
        previewImmediatePlan: rust_sync.OrchardMigrationImmediatePlan(
          totalInputZatoshi: BigInt.from(14_222_560_000),
          feeZatoshi: BigInt.from(60_000),
          migratedZatoshi: BigInt.from(14_222_500_000),
          inputNoteCount: 12,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('142.22 ZEC'), findsOneWidget);
    expect(find.text('142.23 ZEC'), findsNothing);
  });

  testWidgets('keeps the syncing skeleton within a 320px mobile viewport', (
    tester,
  ) async {
    _useMobileViewport(tester, size: const Size(320, 568));
    await tester.pumpWidget(
      _app(
        step: MobileIronwoodMigrationStep.migrating,
        previewSurface: MobileIronwoodMigrationPreviewSurface.syncing,
      ),
    );
    await tester.pump(const Duration(milliseconds: 32));

    expect(find.text('Syncing the migration progress.'), findsOneWidget);
  });

  testWidgets('uses the Figma state-specific migration backdrop glow', (
    tester,
  ) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _app(
        step: MobileIronwoodMigrationStep.migrating,
        theme: AppThemeData.dark,
        previewSurface: MobileIronwoodMigrationPreviewSurface
            .migrationWaitingNotificationsOn,
      ),
    );
    await tester.pump();

    LinearGradient glow() {
      final box = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey('mobile_ironwood_migration_backdrop_glow')),
      );
      return (box.decoration as BoxDecoration).gradient! as LinearGradient;
    }

    expect(glow().colors.first.a, 0);
    expect(glow().colors.last.a, closeTo(0.4, 0.001));

    await tester.pumpWidget(
      _app(
        step: MobileIronwoodMigrationStep.migrating,
        theme: AppThemeData.dark,
        previewSurface: MobileIronwoodMigrationPreviewSurface.syncing,
      ),
    );
    await tester.pump();

    expect(glow().colors.first.a, 0);
    expect(glow().colors.last.a, closeTo(0.5, 0.001));
  });

  testWidgets('uses the shared modal layout for Keystone scan help', (
    tester,
  ) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _app(
        step: MobileIronwoodMigrationStep.migrating,
        previewSurface: MobileIronwoodMigrationPreviewSurface.keystoneScanHelp,
      ),
    );
    await tester.pump();

    final illustration = tester.widget<Image>(
      find.byWidgetPredicate(
        (widget) =>
            widget is Image &&
            widget.image is AssetImage &&
            (widget.image as AssetImage).assetName ==
                'assets/illustrations/keystone_qr_scan_error.webp',
      ),
    );
    expect(illustration.width, 48);
    expect(illustration.height, 48);
    expect(
      find.text('Having issues with scanning the QR code?'),
      findsOneWidget,
    );
    expect(find.text('Ok, I will check'), findsOneWidget);
  });

  testWidgets(
    'rotates the preparation orbit while keeping its center content fixed',
    (tester) async {
      _useMobileViewport(tester);
      await tester.pumpWidget(
        _app(
          step: MobileIronwoodMigrationStep.migrating,
          previewSurface:
              MobileIronwoodMigrationPreviewSurface.preparationCompleteModal,
          disableAnimations: false,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 320));

      final orbitFinder = find.byKey(
        const ValueKey('mobile_ironwood_preparation_complete_orbit'),
      );
      final centerFinder = find.byKey(
        const ValueKey('mobile_ironwood_preparation_complete_center'),
      );
      final initialTurns = tester
          .widget<RotationTransition>(orbitFinder)
          .turns
          .value;
      final initialCenter = tester.getCenter(centerFinder);

      await tester.pump(const Duration(milliseconds: 7500));

      final updatedTurns = tester
          .widget<RotationTransition>(orbitFinder)
          .turns
          .value;
      expect(updatedTurns, closeTo(initialTurns + 0.25, 0.01));
      expect(tester.getCenter(centerFinder), initialCenter);
    },
  );

  testWidgets('slides the preparation complete modal up from the bottom', (
    tester,
  ) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _app(
        step: MobileIronwoodMigrationStep.migrating,
        previewSurface:
            MobileIronwoodMigrationPreviewSurface.preparationCompleteModal,
        disableAnimations: false,
      ),
    );
    await tester.pump();

    final title = find.text('Preparation is done');
    final initialTop = tester.getTopLeft(title).dy;
    await tester.pump(const Duration(milliseconds: 320));
    final settledTop = tester.getTopLeft(title).dy;

    expect(initialTop, greaterThan(settledTop));
  });

  testWidgets('uses the matching continue icon for each preparation signer', (
    tester,
  ) async {
    _useMobileViewport(tester);
    Future<String> renderedLeadingIcon(
      MobileIronwoodMigrationPreviewSurface surface,
    ) async {
      await tester.pumpWidget(
        _app(
          step: MobileIronwoodMigrationStep.migrating,
          previewSurface: surface,
        ),
      );
      await tester.pump();
      final button = tester.widget<AppButton>(
        find.byKey(
          const ValueKey('mobile_ironwood_preparation_continue_button'),
        ),
      );
      return (button.leading! as AppIcon).name;
    }

    expect(
      await renderedLeadingIcon(
        MobileIronwoodMigrationPreviewSurface.preparationPaused,
      ),
      AppIcons.play,
    );
    expect(
      await renderedLeadingIcon(
        MobileIronwoodMigrationPreviewSurface.preparationPausedKeystone,
      ),
      AppIcons.qr,
    );
  });

  testWidgets('renders the preparing migration state', (tester) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(_app(step: MobileIronwoodMigrationStep.preparing));
    await tester.pumpAndSettle();

    expect(find.text('Ironwood Migration'), findsOneWidget);
    expect(
      find.text(
        'Preparing your balance for migration. This step usually takes '
        '10-20 mins.',
      ),
      findsOneWidget,
    );
    expect(find.text('142.20 ZEC'), findsOneWidget);
    expect(find.text('Migration 12 notes'), findsOneWidget);
    expect(find.text('Note Split'), findsOneWidget);
    expect(find.text('Split Notes into 12 Migration Parts'), findsOneWidget);
    expect(find.text('Wait for confirmation'), findsOneWidget);
    final connector = find.byKey(
      const ValueKey('mobile_ironwood_waiting_step_connector'),
    );
    final connectorLine = find.byKey(
      const ValueKey('mobile_ironwood_waiting_step_connector_line'),
    );
    final completedStepIcon = find.byWidgetPredicate(
      (widget) => widget is AppIcon && widget.name == AppIcons.check,
    );
    expect(tester.getSize(connector), const Size(24, 34));
    expect(tester.getSize(connectorLine), const Size(2, 20));
    expect(
      tester.getCenter(connector).dx,
      closeTo(tester.getCenter(completedStepIcon).dx, 0.1),
    );
    final loader = tester.widget<AppIcon>(
      find.byWidgetPredicate(
        (widget) => widget is AppIcon && widget.name == AppIcons.loader,
      ),
    );
    expect(loader.animated, isFalse);
    expect(
      find.text(
        'Migration will start automatically once note split is complete.',
      ),
      findsOneWidget,
    );
    expect(find.text('Go home'), findsOneWidget);
  });

  testWidgets('animates the preparing confirmation loader', (tester) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _app(
        step: MobileIronwoodMigrationStep.preparing,
        disableAnimations: false,
      ),
    );
    await tester.pump();

    final loader = tester.widget<AppIcon>(
      find.byWidgetPredicate(
        (widget) => widget is AppIcon && widget.name == AppIcons.loader,
      ),
    );
    expect(loader.animated, isTrue);
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.takeException(), isNull);
  });

  testWidgets('renders migrating parts inline', (tester) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _app(
        step: MobileIronwoodMigrationStep.migrating,
        previewStatus: _visualMigrationStatus(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Ironwood Migration'), findsOneWidget);
    expect(find.text('Migration 12 notes'), findsOneWidget);
    expect(find.text('142.20 ZEC'), findsOneWidget);
    expect(find.text('Part 1'), findsOneWidget);
    expect(find.text('Completed'), findsOneWidget);
    expect(find.text('Needs input'), findsOneWidget);
    expect(find.text('Migrating...'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_ironwood_part_row_0')),
        matching: find.text('Completed'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_ironwood_part_row_1')),
        matching: find.text('Needs input'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_ironwood_part_row_2')),
        matching: find.text('Migrating...'),
      ),
      findsOneWidget,
    );
    final rail = find.byKey(
      const ValueKey('mobile_ironwood_status_rail_scroll'),
    );
    final railScrollable = find.descendant(
      of: rail,
      matching: find.byType(Scrollable),
    );
    final railPosition = tester.state<ScrollableState>(railScrollable).position;
    expect(railPosition.maxScrollExtent, greaterThan(0));
    await tester.drag(rail, const Offset(-120, 0));
    await tester.pump();
    expect(railPosition.pixels, greaterThan(0));

    final partList = find.byKey(
      const ValueKey('mobile_ironwood_active_part_list'),
    );
    final listScrollable = find.descendant(
      of: partList,
      matching: find.byType(Scrollable),
    );
    final listPosition = tester.state<ScrollableState>(listScrollable).position;
    expect(listPosition.maxScrollExtent, greaterThan(0));
    await tester.drag(partList, const Offset(0, -120));
    await tester.pump();
    expect(listPosition.pixels, greaterThan(0));
    expect(find.text('Currently spendable balance'), findsOneWidget);
    expect(
      find.ancestor(
        of: find.text('Currently spendable balance'),
        matching: find.byType(FittedBox),
      ),
      findsOneWidget,
    );
    expect(find.text('4.12 ZEC'), findsWidgets);
    expect(
      find.text('Keep Vizor open & unlocked.').hitTestable(),
      findsOneWidget,
    );
    expect(
      find.text('Vizor will retry automatically.').hitTestable(),
      findsOneWidget,
    );
    await tester.ensureVisible(find.text('Go home'));
    await tester.pumpAndSettle();
    expect(find.text('Go home').hitTestable(), findsOneWidget);
  });

  testWidgets('Android keeps an active Private migration status visible', (
    tester,
  ) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _app(
        step: MobileIronwoodMigrationStep.migrating,
        previewStatus: _visualMigrationStatus(),
        privateMigrationSupported: false,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Ironwood Migration'), findsOneWidget);
    expect(find.text('Fast Migration'), findsNothing);
  });

  testWidgets('retries an overdue migration when Needs input is tapped', (
    tester,
  ) async {
    _useMobileViewport(tester);
    var continueCount = 0;
    final overdueStatus = _status(
      phase: kIronwoodMigrationBroadcastScheduledPhase,
      broadcastStatuses: const ['scheduled'],
      targetValues: const [412_000_000],
      parts: [
        rust_sync.MigrationPartStatus(
          partIndex: 0,
          valueZatoshi: BigInt.from(412_000_000),
          state: rust_sync.MigrationPartState.scheduled,
          txidHex: 'tx-0',
          scheduledHeight: 3_000_000,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
      ],
    );
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(
          onContinue: (_) async {
            continueCount++;
            return _migrationResult();
          },
        ),
        status: overdueStatus,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          scannedHeight: 3_000_100,
          chainTipHeight: 3_000_100,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // The late broadcast is offered, never taken on the user's behalf.
    expect(find.text('Submit scheduled transaction'), findsOneWidget);
    expect(continueCount, 0);

    await tester.tap(find.text('Submit scheduled transaction'));
    await tester.pumpAndSettle();

    // The tap is what starts it. How many times the coordinator then advances
    // is its own business: granting the permit also lets the next poll run.
    expect(continueCount, greaterThanOrEqualTo(1));
  });

  testWidgets('keeps migration status actions reachable on compact screens', (
    tester,
  ) async {
    _useMobileViewport(tester, size: const Size(320, 568));
    await tester.pumpWidget(_app(step: MobileIronwoodMigrationStep.preparing));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('Go home'));
    await tester.pumpAndSettle();
    expect(find.text('Go home').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // `awaiting_denomination_signature` is a phase Rust never writes (see
  // `ironwood_migration_phases.dart`). This test and the "returns home" test
  // below are fail-safe coverage: if a future Rust change starts writing it,
  // the status screen must still render and stay navigable rather than bounce
  // the user home. The reachable hardware-draft path is
  // `awaiting_preparation`, covered by the three tests after them.
  testWidgets('waits for explicit continuation before Keystone split signing', (
    tester,
  ) async {
    _useMobileViewport(tester);
    var softwareStartCount = 0;
    var keystonePrepareCount = 0;
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(
          onStart: (_, _) async {
            softwareStartCount += 1;
            return _migrationResult();
          },
          onPrepareKeystoneDenominations: (accountUuid) async {
            keystonePrepareCount += 1;
            expect(accountUuid, 'account-1');
            return _keystoneDenominationRequest();
          },
        ),
        hardware: true,
        status: _status(
          phase: kIronwoodMigrationAwaitingDenominationSignaturePhase,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(softwareStartCount, 0);
    expect(keystonePrepareCount, 0);
    expect(find.text('Preparing your migration'), findsOneWidget);
    expect(find.text('Continue with Keystone'), findsOneWidget);
    expect(find.text('keystone denomination sign route'), findsNothing);

    await tester.tap(find.text('Continue with Keystone'));
    await tester.pumpAndSettle();

    expect(find.text('keystone denomination sign route'), findsOneWidget);
  });

  testWidgets('returns home from Keystone private preparation', (tester) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        hardware: true,
        status: _status(
          phase: kIronwoodMigrationAwaitingDenominationSignaturePhase,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Preparing your migration'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();

    expect(find.text('home route'), findsOneWidget);
  });

  testWidgets(
    'offers Keystone signing for a hardware draft awaiting preparation',
    (tester) async {
      _useMobileViewport(tester);
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(),
          hardware: true,
          status: _status(phase: kIronwoodMigrationAwaitingPreparationPhase),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Preparing your migration'), findsOneWidget);
      // Rust stores this hardware draft as `awaiting_preparation`, never as
      // `awaiting_denomination_signature`, so it must not read as unattended
      // progress: only the device can continue it.
      expect(
        find.text('Preparation needs another Keystone signature.'),
        findsOneWidget,
      );
      expect(find.text('Continue with Keystone'), findsOneWidget);
      expect(find.text('Preparation will\ntake 10–20 min'), findsNothing);
    },
  );

  testWidgets(
    'routes a hardware draft awaiting preparation to denomination signing',
    (tester) async {
      _useMobileViewport(tester);
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(),
          hardware: true,
          status: _status(phase: kIronwoodMigrationAwaitingPreparationPhase),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Continue with Keystone'));
      await tester.pumpAndSettle();

      expect(find.text('keystone denomination sign route'), findsOneWidget);
    },
  );

  testWidgets(
    'does not show Keystone recovery for a software draft awaiting preparation',
    (tester) async {
      _useMobileViewport(tester);
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(),
          status: _status(phase: kIronwoodMigrationAwaitingPreparationPhase),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Continue with Keystone'), findsNothing);
      expect(
        find.text('Preparation needs another Keystone signature.'),
        findsNothing,
      );
    },
  );

  testWidgets('renders the mobile Keystone split signing QR', (tester) async {
    _useMobileViewport(tester, size: const Size(320, 568));
    final request = rust_sync.KeystoneMigrationSigningRequest(
      requestId: 'preview-request',
      messages: [
        rust_sync.KeystoneMigrationMessage(
          id: 'split-1',
          redactedPczt: Uint8List.fromList([1]),
          expectedSignatureCount: 1,
        ),
        rust_sync.KeystoneMigrationMessage(
          id: 'split-2',
          redactedPczt: Uint8List.fromList([2]),
          expectedSignatureCount: 1,
        ),
      ],
      signingBatchLimit: 1,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [appBootstrapProvider.overrideWithValue(_bootstrap())],
        child: AppTheme(
          data: AppThemeData.light,
          child: MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            home: MobileIronwoodMigrationKeystoneDenominationSignScreen(
              previewRequest: request,
              previewUrParts: const ['UR:ZCASH-SIGN-BATCH/PREVIEW'],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Step 1/2'), findsOneWidget);
    expect(find.text('Scan with Keystone'), findsOneWidget);
    expect(find.text('Round 1 of 2'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_ironwood_keystone_qr')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    final nextButton = find.byKey(
      const ValueKey('mobile_ironwood_keystone_signing_next'),
    );
    await tester.ensureVisible(nextButton);
    await tester.pumpAndSettle();
    await tester.tap(nextButton);
    await tester.pump();

    expect(find.text('Step 2/2'), findsOneWidget);
    expect(find.text('Confirm with Keystone'), findsOneWidget);
    expect(find.text('Round 1 of 2'), findsOneWidget);
    expect(
      find.text('Scan the new signed QR shown on Keystone.'),
      findsOneWidget,
    );
    final signingRoundLabel = find.byKey(
      const ValueKey('mobile_ironwood_keystone_signing_round'),
    );
    final scanTarget = find.byKey(
      const ValueKey('mobile_ironwood_keystone_signing_scan_target'),
    );
    expect(
      tester.getBottomLeft(signingRoundLabel).dy,
      lessThanOrEqualTo(tester.getTopLeft(scanTarget).dy),
    );
    expect(tester.takeException(), isNull);

    await tester.binding.handlePopRoute();
    await tester.pump();

    expect(find.text('Step 1/2'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_ironwood_keystone_qr')),
      findsOneWidget,
    );
  });

  testWidgets('reuses the mobile Keystone flow for Immediate migration', (
    tester,
  ) async {
    _useMobileViewport(tester, size: const Size(393, 852));
    final request = rust_sync.KeystoneMigrationSigningRequest(
      requestId: 'immediate-preview-request',
      messages: [
        rust_sync.KeystoneMigrationMessage(
          id: 'immediate-transaction',
          redactedPczt: Uint8List.fromList([1]),
          expectedSignatureCount: 1,
        ),
      ],
      signingBatchLimit: 1,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [appBootstrapProvider.overrideWithValue(_bootstrap())],
        child: AppTheme(
          data: AppThemeData.dark,
          child: MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            home: MobileIronwoodMigrationKeystoneImmediateSignScreen(
              approvedPlan: _immediatePlan,
              previewRequest: request,
              previewUrParts: const ['UR:ZCASH-SIGN-BATCH/IMMEDIATE'],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Step 1/2'), findsOneWidget);
    expect(find.text('Scan with Keystone'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_ironwood_keystone_qr')),
      findsOneWidget,
    );

    final nextButton = find.byKey(
      const ValueKey('mobile_ironwood_keystone_signing_next'),
    );
    await tester.ensureVisible(nextButton);
    await tester.tap(nextButton);
    await tester.pump();

    expect(find.text('Step 2/2'), findsOneWidget);
    expect(find.text('Confirm with Keystone'), findsOneWidget);
    expect(
      find.byKey(
        const ValueKey('mobile_ironwood_keystone_signing_scan_target'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'leaves signing after a completion error when the migration was committed',
    (tester) async {
      _useMobileViewport(tester);
      var committed = false;
      var completionCount = 0;
      final coordinator = _ProofPermitTestMigrationCoordinator();
      final credentialStore = _FailingBindCredentialStore(failAtBindCall: 1);
      final service = IronwoodMigrationService(
        getWalletDbPath: () async => '/tmp/wallet.db',
        getStatus:
            ({required dbPath, required network, required accountUuid}) async =>
                committed
                ? _status(
                    phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
                    activeRunId: 'committed-run',
                  )
                : _status(
                    phase: kIronwoodMigrationReadyPhase,
                    activeRunId: null,
                  ),
        getPrivatePlan:
            ({required dbPath, required network, required accountUuid}) async =>
                _plan,
        secureStore: AppSecureStore.testing(
          storage: const FlutterSecureStorage(),
        ),
        backgroundCredentialStore: credentialStore,
        getEndpoint: () => defaultRpcEndpointConfig('main'),
        getSessionPassword: () => 'test-password',
        isMobile: () => true,
        prepareKeystoneDenominationMigration:
            ({
              required dbPath,
              required network,
              required accountUuid,
              required approvedSchedule,
            }) async => rust_sync.KeystoneMigrationSigningRequest(
              requestId: 'partial-success-request',
              messages: [
                rust_sync.KeystoneMigrationMessage(
                  id: 'split-1',
                  redactedPczt: Uint8List.fromList([1]),
                  expectedSignatureCount: 1,
                ),
              ],
              signingBatchLimit: 40,
            ),
        completeKeystoneDenominationMigration:
            ({
              required dbPath,
              required lightwalletdUrl,
              required network,
              required accountUuid,
              required requestId,
              required signedMessages,
              required password,
              required saltBase64,
              required approvedSchedule,
            }) async {
              completionCount++;
              committed = true;
              return _migrationResult();
            },
        getKeystoneProofStatus: ({required requestId}) async =>
            const rust_sync.KeystoneMigrationProofStatus(
              readyCount: 1,
              totalCount: 1,
              isReady: true,
              isFailed: false,
            ),
      );

      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/keystone/denominations/sign',
          migrationService: service,
          migrationCoordinator: () => coordinator,
          hardware: true,
          realKeystoneDenominationRoute: true,
          statusLoader: () async => committed
              ? _status(
                  phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
                  activeRunId: 'committed-run',
                )
              : _status(phase: kIronwoodMigrationReadyPhase, activeRunId: null),
        ),
      );
      await tester.pumpAndSettle();

      final nextButton = find.byKey(
        const ValueKey('mobile_ironwood_keystone_signing_next'),
      );
      await tester.ensureVisible(nextButton);
      await tester.tap(nextButton);
      await tester.pump();
      tester
          .widget<KeystoneQrScannerCard>(find.byType(KeystoneQrScannerCard))
          .onComplete(
            const ScanResult(urType: 'zcash-batch-sig-result', data: [1]),
          );
      await tester.pumpAndSettle();

      expect(completionCount, 1);
      expect(credentialStore.bindCallCount, 1);
      expect(
        coordinator.exposedState.childProofBatchPermits,
        isNot(contains('account-1')),
      );
      expect(
        coordinator.exposedState.foregroundProgressPermits,
        contains('account-1'),
      );
      expect(
        find.byType(MobileIronwoodMigrationKeystoneDenominationSignScreen),
        findsNothing,
      );
      expect(
        find.text('This Keystone signing request expired. Prepare it again.'),
        findsNothing,
      );
    },
  );

  testWidgets(
    'leaves batch re-signing after a completion error when parts advanced',
    (tester) async {
      _useMobileViewport(tester);
      var committed = false;
      var completionCount = 0;
      final coordinator = _ProofPermitTestMigrationCoordinator();
      final credentialStore = _FailingBindCredentialStore(
        failAtBindCall: 2,
        initialRunId: 'run-1',
      );
      rust_sync.MigrationStatus status() => committed
          ? _status(
              phase: kIronwoodMigrationBroadcastScheduledPhase,
              activeRunId: 'run-1',
              signedChildPcztCount: 1,
            )
          : _status(
              phase: kIronwoodMigrationReadyToMigratePhase,
              activeRunId: 'run-1',
            );
      final service = IronwoodMigrationService(
        getWalletDbPath: () async => '/tmp/wallet.db',
        getStatus:
            ({required dbPath, required network, required accountUuid}) async =>
                status(),
        getPrivatePlan:
            ({required dbPath, required network, required accountUuid}) async =>
                _plan,
        secureStore: AppSecureStore.testing(
          storage: const FlutterSecureStorage(),
        ),
        backgroundCredentialStore: credentialStore,
        getEndpoint: () => defaultRpcEndpointConfig('main'),
        getSessionPassword: () => 'test-password',
        isMobile: () => true,
        prepareKeystoneBatchMigration:
            ({required dbPath, required network, required accountUuid}) async =>
                rust_sync.KeystoneMigrationSigningRequest(
                  requestId: 'partial-success-batch-request',
                  messages: [
                    rust_sync.KeystoneMigrationMessage(
                      id: 'child-1',
                      redactedPczt: Uint8List.fromList([1]),
                      expectedSignatureCount: 1,
                    ),
                  ],
                  signingBatchLimit: 40,
                ),
        completeKeystoneBatchMigration:
            ({
              required dbPath,
              required network,
              required accountUuid,
              required requestId,
              required signedMessages,
              required password,
              required saltBase64,
            }) async {
              completionCount++;
              committed = true;
              return _migrationResult();
            },
        getKeystoneProofStatus: ({required requestId}) async =>
            const rust_sync.KeystoneMigrationProofStatus(
              readyCount: 1,
              totalCount: 1,
              isReady: true,
              isFailed: false,
            ),
      );

      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/keystone/batch/sign',
          migrationService: service,
          migrationCoordinator: () => coordinator,
          hardware: true,
          realKeystoneBatchRoute: true,
          statusLoader: () async => status(),
        ),
      );
      await tester.pumpAndSettle();

      final nextButton = find.byKey(
        const ValueKey('mobile_ironwood_keystone_signing_next'),
      );
      await tester.ensureVisible(nextButton);
      await tester.tap(nextButton);
      await tester.pump();
      tester
          .widget<KeystoneQrScannerCard>(find.byType(KeystoneQrScannerCard))
          .onComplete(
            const ScanResult(urType: 'zcash-batch-sig-result', data: [1]),
          );
      await tester.pumpAndSettle();

      expect(completionCount, 1);
      expect(credentialStore.bindCallCount, 2);
      expect(coordinator.refreshCount, greaterThanOrEqualTo(1));
      expect(
        coordinator.exposedState.childProofBatchPermits,
        isNot(contains('account-1')),
      );
      expect(
        coordinator.exposedState.foregroundProgressPermits,
        contains('account-1'),
      );
      expect(
        find.byType(MobileIronwoodMigrationKeystoneBatchSignScreen),
        findsNothing,
      );
      expect(
        find.text('This Keystone signing request expired. Prepare it again.'),
        findsNothing,
      );
    },
  );

  testWidgets('accepts a Keystone plan split into bounded signing requests', (
    tester,
  ) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/options',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
        ),
        hardware: true,
        privatePlan: _planWith(
          denominationSplitStageCount: 13,
          signingBatchLimit: 12,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();

    expect(find.text('Ready to sign'), findsOneWidget);
    await tester.tap(
      find.byKey(
        const ValueKey('mobile_ironwood_migration_start_continue_button'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('keystone combined sign route:12'), findsOneWidget);
  });

  testWidgets('accepts exactly 40 transactions in each Keystone round', (
    tester,
  ) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/options',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
        ),
        hardware: true,
        privatePlan: _planWith(
          denominationSplitStageCount: 40,
          plannedBatchCount: 40,
          signingBatchLimit: 40,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();

    expect(find.text('Ready to sign'), findsOneWidget);
    await tester.tap(
      find.byKey(
        const ValueKey('mobile_ironwood_migration_start_continue_button'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('keystone combined sign route:40'), findsOneWidget);
  });

  testWidgets('supports 41 Keystone transactions across signing requests', (
    tester,
  ) async {
    _useMobileViewport(tester);
    for (final plan in [
      _planWith(
        denominationSplitStageCount: 41,
        plannedBatchCount: 40,
        signingBatchLimit: 40,
      ),
      _planWith(
        denominationSplitStageCount: 40,
        plannedBatchCount: 41,
        signingBatchLimit: 40,
      ),
    ]) {
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/options',
          migrationService: _migrationService(
            ios: true,
            getNotificationAuthorizationStatus: () async =>
                IronwoodMigrationNotificationAuthorizationStatus.authorized,
          ),
          hardware: true,
          privatePlan: plan,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();

      expect(find.text('Ready to sign'), findsOneWidget);
      await tester.tap(
        find.byKey(
          const ValueKey('mobile_ironwood_migration_start_continue_button'),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(
          'keystone combined sign route:${plan.scheduledTransfers.length}',
        ),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }
  });

  testWidgets(
    'leaving Keystone signing discards the request and reopening prepares a fresh one',
    (tester) async {
      _useMobileViewport(tester, size: const Size(320, 568));
      var prepareCount = 0;
      final discardedRequestIds = <String>[];
      final discardStarted = Completer<void>();
      final finishDiscard = Completer<void>();
      final service = IronwoodMigrationService(
        getWalletDbPath: () async => '/tmp/wallet.db',
        getStatus:
            ({required dbPath, required network, required accountUuid}) async =>
                _status(phase: kIronwoodMigrationReadyPhase),
        getPrivatePlan:
            ({required dbPath, required network, required accountUuid}) async =>
                _plan,
        secureStore: AppSecureStore.testing(
          storage: const FlutterSecureStorage(),
        ),
        getEndpoint: () => defaultRpcEndpointConfig('main'),
        prepareKeystoneDenominationMigration:
            ({
              required dbPath,
              required network,
              required accountUuid,
              required approvedSchedule,
            }) async {
              prepareCount += 1;
              return rust_sync.KeystoneMigrationSigningRequest(
                requestId: 'request-$prepareCount',
                messages: [
                  rust_sync.KeystoneMigrationMessage(
                    id: 'message-$prepareCount',
                    redactedPczt: Uint8List.fromList([prepareCount]),
                    expectedSignatureCount: 1,
                  ),
                ],
                signingBatchLimit: 50,
              );
            },
        getKeystoneProofStatus: ({required requestId}) async =>
            const rust_sync.KeystoneMigrationProofStatus(
              readyCount: 1,
              totalCount: 1,
              isReady: true,
              isFailed: false,
            ),
        discardKeystoneMigrationRequest: ({required requestId}) async {
          discardedRequestIds.add(requestId);
          if (!discardStarted.isCompleted) {
            discardStarted.complete();
          }
          await finishDiscard.future;
        },
      );

      Widget signingApp() => ProviderScope(
        overrides: [
          appBootstrapProvider.overrideWithValue(_bootstrap(hardware: true)),
          ironwoodMigrationServiceProvider.overrideWithValue(service),
        ],
        child: AppTheme(
          data: AppThemeData.light,
          child: const MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            home: MobileIronwoodMigrationKeystoneDenominationSignScreen(),
          ),
        ),
      );

      await tester.pumpWidget(signingApp());
      final qr = find.byKey(const ValueKey('mobile_ironwood_keystone_qr'));
      for (var attempt = 0; attempt < 20 && !tester.any(qr); attempt++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(prepareCount, 1);
      expect(qr, findsOneWidget);
      expect(_rustApiFake.encodedMaxFragmentLengths, [
        BigInt.from(keystoneQrFragmentLength),
      ]);

      await tester.pumpWidget(const SizedBox.shrink());
      await discardStarted.future;
      expect(discardedRequestIds, ['request-1']);

      await tester.pumpWidget(signingApp());
      await tester.pump(const Duration(milliseconds: 100));
      expect(prepareCount, 1);

      finishDiscard.complete();
      for (var attempt = 0; attempt < 20 && !tester.any(qr); attempt++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(prepareCount, 2);
      expect(qr, findsOneWidget);
      expect(_rustApiFake.encodedMaxFragmentLengths, [
        BigInt.from(keystoneQrFragmentLength),
        BigInt.from(keystoneQrFragmentLength),
      ]);
    },
  );

  testWidgets('routes a Keystone ready state to migration batch signing', (
    tester,
  ) async {
    _useMobileViewport(tester, size: const Size(320, 568));
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationReadyToMigratePhase,
          targetValues: List<int>.filled(50, 100_000_000),
        ),
        hardware: true,
      ),
    );
    await tester.pumpAndSettle();

    final signButton = find.byKey(
      const ValueKey('mobile_ironwood_keystone_batch_sign_button'),
    );
    expect(find.text('All transactions'), findsOneWidget);
    expect(find.text('50 ZEC (100%)'), findsOneWidget);
    expect(find.text('Sign migration transactions'), findsOneWidget);
    await tester.ensureVisible(signButton);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(signButton);
    await tester.pumpAndSettle();

    expect(find.text('keystone batch sign route'), findsOneWidget);
  });

  testWidgets('routes a Keystone re-sign state from Needs input', (
    tester,
  ) async {
    _useMobileViewport(tester, size: const Size(320, 568));
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationReadyToMigratePhase,
          parts: [
            rust_sync.MigrationPartStatus(
              partIndex: 0,
              valueZatoshi: BigInt.from(412_000_000),
              state: rust_sync.MigrationPartState.completed,
              txidHex: 'confirmed-tx',
              scheduledHeight: 2_999_900,
              confirmationCount: 3,
              confirmationTarget: 3,
            ),
            rust_sync.MigrationPartStatus(
              partIndex: 1,
              valueZatoshi: BigInt.from(412_000_000),
              state: rust_sync.MigrationPartState.needsInput,
              txidHex: 'expired-tx',
              scheduledHeight: 3_000_000,
              confirmationCount: 0,
              confirmationTarget: 3,
            ),
          ],
        ),
        hardware: true,
      ),
    );
    await tester.pumpAndSettle();

    final signButton = find.byKey(
      const ValueKey('mobile_ironwood_keystone_batch_sign_button'),
    );
    expect(find.text('Transactions needing signature'), findsOneWidget);
    expect(find.text('4.12 ZEC (50%)'), findsOneWidget);
    expect(find.text('Re-sign migration transactions'), findsOneWidget);
    await tester.ensureVisible(signButton);
    await tester.pumpAndSettle();
    await tester.tap(signButton);
    await tester.pumpAndSettle();

    expect(find.text('keystone batch sign route'), findsOneWidget);
  });

  testWidgets('continues a signed Keystone proof step without opening QR', (
    tester,
  ) async {
    _useMobileViewport(tester, size: const Size(320, 568));
    var continueCount = 0;
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(
          onContinue: (_) async {
            continueCount++;
            return _migrationResult();
          },
        ),
        status: _status(
          phase: kIronwoodMigrationReadyToMigratePhase,
          signedChildPcztCount: 1,
          nextActionHeight: 3_000_000,
        ),
        hardware: true,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          scannedHeight: 3_000_000,
          chainTipHeight: 3_000_000,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final action = find.byKey(
      const ValueKey('mobile_ironwood_keystone_batch_sign_button'),
    );
    expect(find.text('Prepare batch #1'), findsOneWidget);
    await tester.ensureVisible(action);
    await tester.tap(action);
    await tester.pumpAndSettle();

    expect(continueCount, greaterThanOrEqualTo(1));
    expect(find.text('keystone batch sign route'), findsNothing);
  });

  testWidgets(
    'keeps a height-due Keystone proof gated until preflight passes',
    (tester) async {
      _useMobileViewport(tester, size: const Size(320, 568));
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(),
          status: _status(
            phase: kIronwoodMigrationReadyToMigratePhase,
            signedChildPcztCount: 1,
            nextActionHeight: 3_000_000,
            proofReady: false,
          ),
          hardware: true,
          syncState: SyncState(
            accountUuid: 'account-1',
            hasAccountScopedData: true,
            scannedHeight: 3_000_000,
            chainTipHeight: 3_000_000,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Prepare batch #1'), findsNothing);
      expect(
        find.byKey(
          const ValueKey('mobile_ironwood_keystone_batch_sign_button'),
        ),
        findsNothing,
      );
    },
  );

  testWidgets('keeps proof preparation visibly busy until status refresh', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'zcash_ironwood_migration_preparation_complete_seen_run-1': true,
    });
    addTearDown(() => SharedPreferences.setMockInitialValues({}));
    _useMobileViewport(tester, size: const Size(320, 568));
    final proofPreparation = Completer<rust_sync.IronwoodMigrationResult>();
    final syncNotifier = FakeSyncNotifier(
      SyncState(
        accountUuid: 'account-1',
        hasAccountScopedData: true,
        scannedHeight: 3_000_000,
        chainTipHeight: 3_000_000,
      ),
    );
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(
          onContinue: (_) => proofPreparation.future,
        ),
        status: _status(
          phase: kIronwoodMigrationReadyToMigratePhase,
          signedChildPcztCount: 1,
          nextActionHeight: 3_000_000,
        ),
        hardware: true,
        syncNotifier: syncNotifier,
      ),
    );
    await tester.pumpAndSettle();

    final action = find.byKey(
      const ValueKey('mobile_ironwood_keystone_batch_sign_button'),
    );
    await tester.ensureVisible(action);
    await tester.tap(action);
    await tester.pump();

    expect(find.text('Preparing batch #1...'), findsOneWidget);
    expect(
      find.descendant(of: action, matching: find.byType(AppLoadingIcon)),
      findsOneWidget,
    );

    syncNotifier.emit(
      SyncState(
        accountUuid: 'account-1',
        hasAccountScopedData: true,
        isSyncing: true,
        scannedHeight: 3_000_000,
        chainTipHeight: 3_000_001,
      ),
    );
    await tester.pump(const Duration(milliseconds: 850));
    expect(find.text('Preparing batch #1...'), findsOneWidget);
    expect(find.text('Syncing migration progress'), findsNothing);

    proofPreparation.complete(_migrationResult());
    await tester.pumpAndSettle();

    expect(find.text('Syncing the migration progress.'), findsOneWidget);

    syncNotifier.emit(
      SyncState(
        accountUuid: 'account-1',
        hasAccountScopedData: true,
        isSyncComplete: true,
        scannedHeight: 3_000_001,
        chainTipHeight: 3_000_001,
      ),
    );
    await tester.pumpAndSettle();
  });

  testWidgets('continues Keystone signing with part 41 in batch two', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final parts = [
      for (var index = 0; index < 41; index++)
        rust_sync.MigrationPartStatus(
          partIndex: index,
          scheduleOrder: index,
          valueZatoshi: BigInt.from(100_000_000),
          state: rust_sync.MigrationPartState.preparing,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
    ];
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        hardware: true,
        status: _status(
          phase: kIronwoodMigrationReadyToMigratePhase,
          parts: parts,
          targetValues: List<int>.filled(41, 100_000_000),
          pendingTxCount: 0,
          confirmedTxCount: 0,
          signedChildPcztCount: 40,
          currentSigningPartIndices: const [40],
          signingBatchLimit: 40,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Ready to sign'), findsOneWidget);
    expect(find.text('Batch #2'), findsOneWidget);
    expect(find.text('1 ZEC (2%)'), findsOneWidget);
    expect(find.text('Sign migration transactions'), findsOneWidget);
    final ring = tester.widget<CustomPaint>(
      find.byWidgetPredicate(
        (widget) =>
            widget is CustomPaint &&
            widget.painter.runtimeType.toString() == '_MigrationRingPainter',
      ),
    );
    final painter = ring.painter as dynamic;
    expect(painter.segments, 41);
    expect(painter.completedSegments, isEmpty);
    expect(painter.highlightedSegments, {40});
    expect(painter.visibleSegmentGap, 4);
    expect(painter.highlightedSegmentOffset, 3.5);
    expect(painter.highlightedOuterOutlineWidth, 18);
    expect(painter.highlightedOutlineWidth, 16);
    expect(
      tester.getCenter(find.text('1 ZEC (2%)')).dx,
      greaterThan(tester.getCenter(find.byWidget(ring)).dx),
    );
    expect(
      mobileIronwoodMigrationAttention(
        _status(
          phase: kIronwoodMigrationReadyToMigratePhase,
          parts: parts,
          targetValues: List<int>.filled(41, 100_000_000),
          pendingTxCount: 0,
          confirmedTxCount: 0,
          signedChildPcztCount: 40,
          currentSigningPartIndices: const [40],
          signingBatchLimit: 40,
        ),
        currentHeight: 3_000_000,
        broadcastHeight: 3_000_000,
        isKeystone: true,
        blockSpacing: BlockSpacing.preNu7,
      )?.count,
      1,
    );
  });

  testWidgets(
    'labels a partial initial Keystone signing request as batch one',
    (tester) async {
      _useMobileViewport(tester);
      final parts = [
        for (var index = 0; index < 80; index++)
          rust_sync.MigrationPartStatus(
            partIndex: index,
            scheduleOrder: index,
            valueZatoshi: BigInt.from(100_000_000),
            state: rust_sync.MigrationPartState.preparing,
            confirmationCount: 0,
            confirmationTarget: 3,
          ),
      ];
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(),
          hardware: true,
          status: _status(
            phase: kIronwoodMigrationReadyToMigratePhase,
            parts: parts,
            targetValues: List<int>.filled(80, 100_000_000),
            pendingTxCount: 0,
            confirmedTxCount: 0,
            currentSigningPartIndices: List<int>.generate(40, (index) => index),
            signingBatchLimit: 40,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('All transactions'), findsNothing);
      expect(find.text('Batch #1'), findsOneWidget);
      expect(find.text('40 ZEC (50%)'), findsOneWidget);
      expect(find.text('Sign migration transactions'), findsOneWidget);
    },
  );

  test('distinguishes equal-sized Keystone signing batches', () {
    final parts = [
      for (var index = 0; index < 80; index++)
        rust_sync.MigrationPartStatus(
          partIndex: index,
          scheduleOrder: index,
          valueZatoshi: BigInt.from(100_000_000),
          state: rust_sync.MigrationPartState.preparing,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
    ];
    String fingerprintFor(List<int> signingPartIndices, int signedCount) {
      final status = _status(
        phase: kIronwoodMigrationReadyToMigratePhase,
        parts: parts,
        targetValues: List<int>.filled(80, 100_000_000),
        pendingTxCount: 0,
        confirmedTxCount: 0,
        signedChildPcztCount: signedCount,
        currentSigningPartIndices: signingPartIndices,
        signingBatchLimit: 40,
      );
      final attention = mobileIronwoodMigrationAttention(
        status,
        currentHeight: 3_000_000,
        broadcastHeight: 3_000_000,
        isKeystone: true,
        blockSpacing: BlockSpacing.preNu7,
      )!;
      expect(attention.count, 40);
      return mobileIronwoodMigrationAttentionFingerprint(
        accountUuid: 'account-1',
        runId: status.activeRunId!,
        status: status,
        attention: attention,
      );
    }

    final first = fingerprintFor(List<int>.generate(40, (index) => index), 0);
    final second = fingerprintFor(
      List<int>.generate(40, (index) => index + 40),
      40,
    );

    expect(first, isNot(second));
  });

  testWidgets('keeps action batch selection in part-index order', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final parts = [
      for (var index = 0; index < 10; index++)
        rust_sync.MigrationPartStatus(
          partIndex: index,
          scheduleOrder: index == 8 ? 0 : index + 1,
          valueZatoshi: BigInt.from(100_000_000),
          state: index == 2 || index == 8
              ? rust_sync.MigrationPartState.needsInput
              : rust_sync.MigrationPartState.scheduled,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
    ];
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationReadyToMigratePhase,
          parts: parts,
          targetValues: List<int>.filled(10, 100_000_000),
          currentSigningPartIndices: const [2, 8],
          signingBatchLimit: 40,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Batch #1'), findsOneWidget);
    expect(find.text('8 ZEC (80%)'), findsOneWidget);
    expect(find.text('Prepare batch #1'), findsOneWidget);
  });

  testWidgets('highlights every part in the initial signing request', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final parts = [
      for (var index = 0; index < 10; index++)
        rust_sync.MigrationPartStatus(
          partIndex: index,
          scheduleOrder: index,
          valueZatoshi: BigInt.from(100_000_000),
          state: rust_sync.MigrationPartState.preparing,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
    ];
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationReadyToMigratePhase,
          parts: parts,
          targetValues: List<int>.filled(10, 100_000_000),
          currentSigningPartIndices: List<int>.generate(10, (index) => index),
        ),
        hardware: true,
      ),
    );
    await tester.pumpAndSettle();

    final ring = tester.widget<CustomPaint>(
      find.byKey(const ValueKey('mobile_ironwood_migration_attention_ring')),
    );
    final painter = ring.painter as dynamic;
    expect(painter.highlightedSegments, {
      for (var index = 0; index < 10; index++) index,
    });
  });

  testWidgets('marks broadcast parts awaiting confirmation on the ring', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final parts = [
      for (var index = 0; index < 4; index++)
        rust_sync.MigrationPartStatus(
          partIndex: index,
          scheduleOrder: index,
          valueZatoshi: BigInt.from(100_000_000),
          state: switch (index) {
            0 => rust_sync.MigrationPartState.completed,
            // Rust reports a broadcast part as migrating until it is mined and
            // confirming until it reaches its target, so the ring has to treat
            // both as awaiting.
            1 => rust_sync.MigrationPartState.migrating,
            2 => rust_sync.MigrationPartState.confirming,
            _ => rust_sync.MigrationPartState.scheduled,
          },
          confirmationCount: index == 0 ? 3 : 0,
          confirmationTarget: 3,
        ),
    ];
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationWaitingConfirmationsPhase,
          parts: parts,
          targetValues: List<int>.filled(4, 100_000_000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final ring = tester.widget<CustomPaint>(
      find.byKey(const ValueKey('mobile_ironwood_migration_attention_ring')),
    );
    final painter = ring.painter as dynamic;
    // A broadcast part reads as a dimmed form of the confirmed colour, never as
    // untouched track: the user just watched those transfers leave.
    expect(painter.completedSegments, {0});
    expect(painter.awaitingSegments, {1, 2});
  });

  testWidgets(
    'highlights only the multiple parts marked for the signing request',
    (tester) async {
      _useMobileViewport(tester);
      final parts = [
        for (var index = 0; index < 12; index++)
          rust_sync.MigrationPartStatus(
            partIndex: index,
            scheduleOrder: index,
            valueZatoshi: BigInt.from(100_000_000),
            state: index == 1 || index == 10
                ? rust_sync.MigrationPartState.needsInput
                : rust_sync.MigrationPartState.scheduled,
            confirmationCount: 0,
            confirmationTarget: 3,
          ),
      ];
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(),
          status: _status(
            phase: kIronwoodMigrationReadyToMigratePhase,
            parts: parts,
            targetValues: List<int>.filled(12, 100_000_000),
            currentSigningPartIndices: const [1, 10],
          ),
          hardware: true,
        ),
      );
      await tester.pumpAndSettle();

      final ring = tester.widget<CustomPaint>(
        find.byKey(const ValueKey('mobile_ironwood_migration_attention_ring')),
      );
      final painter = ring.painter as dynamic;
      expect(painter.highlightedSegments, {1, 10});
    },
  );

  testWidgets('pulses only the current migration signing parts', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final parts = [
      for (var index = 0; index < 12; index++)
        rust_sync.MigrationPartStatus(
          partIndex: index,
          scheduleOrder: index,
          valueZatoshi: BigInt.from(100_000_000),
          state: index == 1 || index == 10
              ? rust_sync.MigrationPartState.needsInput
              : rust_sync.MigrationPartState.scheduled,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
    ];
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationReadyToMigratePhase,
          parts: parts,
          targetValues: List<int>.filled(12, 100_000_000),
          currentSigningPartIndices: const [1, 10],
        ),
        hardware: true,
        disableAnimations: false,
      ),
    );

    final ringFinder = find.byKey(
      const ValueKey('mobile_ironwood_migration_attention_ring'),
    );
    for (var attempt = 0; attempt < 20 && !tester.any(ringFinder); attempt++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    ({Set<int> highlightedSegments, double highlightOpacity}) painter() {
      final customPaint = tester.widget<CustomPaint>(ringFinder);
      final ringPainter = customPaint.painter as dynamic;
      return (
        highlightedSegments: Set<int>.of(
          ringPainter.highlightedSegments as Set<int>,
        ),
        highlightOpacity: ringPainter.highlightOpacity as double,
      );
    }

    expect(painter().highlightedSegments, {1, 10});
    expect(painter().highlightOpacity, closeTo(0.68, 0.0001));

    await tester.pump(const Duration(milliseconds: 900));
    expect(painter().highlightOpacity, closeTo(1, 0.0001));

    await tester.pump(const Duration(milliseconds: 900));
    expect(painter().highlightOpacity, closeTo(0.68, 0.0001));
  });

  testWidgets(
    'keeps migration signing parts fully visible with reduced motion',
    (tester) async {
      _useMobileViewport(tester);
      final parts = [
        for (var index = 0; index < 12; index++)
          rust_sync.MigrationPartStatus(
            partIndex: index,
            scheduleOrder: index,
            valueZatoshi: BigInt.from(100_000_000),
            state: index == 1 || index == 10
                ? rust_sync.MigrationPartState.needsInput
                : rust_sync.MigrationPartState.scheduled,
            confirmationCount: 0,
            confirmationTarget: 3,
          ),
      ];
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(),
          status: _status(
            phase: kIronwoodMigrationReadyToMigratePhase,
            parts: parts,
            targetValues: List<int>.filled(12, 100_000_000),
            currentSigningPartIndices: const [1, 10],
          ),
          hardware: true,
        ),
      );
      await tester.pumpAndSettle();

      final ringFinder = find.byKey(
        const ValueKey('mobile_ironwood_migration_attention_ring'),
      );
      double opacity() {
        final customPaint = tester.widget<CustomPaint>(ringFinder);
        final painter = customPaint.painter as dynamic;
        return painter.highlightOpacity as double;
      }

      final ring = tester.widget<CustomPaint>(ringFinder);
      final ringPainter = ring.painter as dynamic;
      expect(ringPainter.highlightedSegments, {1, 10});
      expect(opacity(), 1);
      await tester.pump(const Duration(milliseconds: 800));
      expect(opacity(), 1);
    },
  );

  testWidgets('orders migration ring by current scheduled execution', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final parts = [
      rust_sync.MigrationPartStatus(
        partIndex: 2,
        scheduleOrder: 0,
        scheduledHeight: 3_000_200,
        txidHex: 'bb',
        valueZatoshi: BigInt.from(300_000_000),
        state: rust_sync.MigrationPartState.completed,
        confirmationCount: 3,
        confirmationTarget: 3,
      ),
      rust_sync.MigrationPartStatus(
        partIndex: 0,
        scheduleOrder: 2,
        scheduledHeight: 3_000_100,
        txidHex: 'cc',
        valueZatoshi: BigInt.from(100_000_000),
        state: rust_sync.MigrationPartState.scheduled,
        confirmationCount: 0,
        confirmationTarget: 3,
      ),
      rust_sync.MigrationPartStatus(
        partIndex: 1,
        scheduleOrder: 1,
        scheduledHeight: 3_000_200,
        txidHex: 'aa',
        valueZatoshi: BigInt.from(200_000_000),
        state: rust_sync.MigrationPartState.needsInput,
        confirmationCount: 0,
        confirmationTarget: 3,
      ),
    ];
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationReadyToMigratePhase,
          parts: parts,
          targetValues: const [100_000_000, 200_000_000, 300_000_000],
          currentSigningPartIndices: const [1],
        ),
      ),
    );
    await tester.pumpAndSettle();

    final ring = tester.widget<CustomPaint>(
      find.byWidgetPredicate(
        (widget) =>
            widget is CustomPaint &&
            widget.painter.runtimeType.toString() == '_MigrationRingPainter',
      ),
    );
    final painter = ring.painter as dynamic;
    final weights = painter.segmentWeights as List<double>;
    expect(weights, hasLength(3));
    expect(weights[0], closeTo(1 / 6, 0.000001));
    expect(weights[1], closeTo(3 / 6, 0.000001));
    expect(weights[2], closeTo(2 / 6, 0.000001));
    expect(weights.reduce((sum, value) => sum + value), closeTo(1, 1e-12));
    expect(painter.completedSegments, {1});
    expect(painter.highlightedSegments, {2});
    expect(painter.highlightedSegmentOffset, 3.5);
  });

  testWidgets('records a Keystone signing action while status is visible', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final status = _status(
      phase: kIronwoodMigrationReadyToMigratePhase,
      nextActionHeight: 3_000_000,
    );
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: status,
        hardware: true,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          scannedHeight: 3_000_000,
          chainTipHeight: 3_000_000,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final context = tester.element(
      find.byType(MobileIronwoodMigrationPrivateStatusScreen),
    );
    final container = ProviderScope.containerOf(context);
    final attention = mobileIronwoodMigrationAttention(
      status,
      currentHeight: 3_000_000,
      broadcastHeight: 3_000_000,
      isKeystone: true,
      blockSpacing: BlockSpacing.preNu7,
    )!;
    final fingerprint = mobileIronwoodMigrationAttentionFingerprint(
      accountUuid: 'account-1',
      runId: status.activeRunId!,
      status: status,
      attention: attention,
    );

    expect(
      container.read(mobileIronwoodMigrationAttentionSessionProvider),
      contains(fingerprint),
    );
  });

  // `failed_recoverable` is the reachable case here. `paused` is a phase Rust
  // never writes (see `ironwood_migration_phases.dart`); it stays in the loop as
  // fail-safe coverage so a phase that only ever arrives from a future Rust
  // change still renders an actionable screen instead of a dead end.
  testWidgets('shows durable paused and recoverable failures as actionable', (
    tester,
  ) async {
    _useMobileViewport(tester);

    for (final (phase, message, label) in [
      (
        kIronwoodMigrationPausedPhase,
        'Migration paused after the background task stopped.',
        'Resume',
      ),
      (
        kIronwoodMigrationFailedRecoverablePhase,
        'A temporary migration failure needs your attention.',
        'Retry',
      ),
    ]) {
      final coordinator = _DurablePhaseRetryTestMigrationCoordinator();
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(),
          migrationCoordinator: () => coordinator,
          status: _status(phase: phase, message: message),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(testL10n.commonDetails(message)), findsOneWidget);
      expect(find.text(label), findsOneWidget);

      await tester.ensureVisible(find.text(label));
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(coordinator.retryCount, 1);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }
  });

  testWidgets('marks the displayed account seen, not a stale published one', (
    tester,
  ) async {
    // The completion provider keeps serving its previous value while it
    // reloads, so right after an account switch the published identity can
    // still be the account the user left. Trusting it would mark that account
    // seen while the one on screen stays unseen and keeps being routed back to.
    _useMobileViewport(tester);
    final seen = <String>[];
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationCompletePhase,
          targetValues: const [412_000_000],
        ),
        extraOverrides: [
          ironwoodMigrationCompletionStoreProvider.overrideWithValue(
            _RecordingCompletionStore(seen),
          ),
          ironwoodMigrationCompletionProvider.overrideWith(
            (ref) => IronwoodMigrationCompletionState.visible(
              network: 'main',
              accountUuid: 'account-left-behind',
              completionId: 'stale-completion',
              transferredZatoshi: BigInt.from(412_000_000),
            ),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(seen, hasLength(1));
    expect(seen.single, startsWith('main:account-1:'));
  });

  testWidgets('completion route keeps the result after marking it seen', (
    tester,
  ) async {
    // Marking a completion seen invalidates the provider that published it, so
    // `visible` flips to false right after this screen appears. Reading the
    // provider on every build would redirect home and flash the result past —
    // the behaviour this dedicated route exists to remove.
    _useMobileViewport(tester);
    final seen = <String>[];
    final completion = ValueNotifier<IronwoodMigrationCompletionState>(
      IronwoodMigrationCompletionState.visible(
        network: 'main',
        accountUuid: 'account-1',
        completionId: 'completion-1',
        transferredZatoshi: BigInt.from(412_000_000),
      ),
    );
    addTearDown(completion.dispose);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/complete',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationCompletePhase,
          targetValues: const [412_000_000],
        ),
        extraOverrides: [
          ironwoodMigrationCompletionStoreProvider.overrideWithValue(
            _RecordingCompletionStore(seen),
          ),
          ironwoodMigrationCompletionProvider.overrideWith(
            (ref) => completion.value,
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('You’re all set!'), findsOneWidget);
    expect(seen, hasLength(1));

    completion.value = const IronwoodMigrationCompletionState.hidden();
    await tester.pumpAndSettle();

    expect(find.text('You’re all set!'), findsOneWidget);
    expect(find.text('home route'), findsNothing);
  });

  testWidgets('completion headline never renders a placeholder amount', (
    tester,
  ) async {
    // The preview gallery's sample total must not reach a real user as their
    // migration result, and an absent amount must not leave the headline with
    // a blank line where the total belongs.
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/complete',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationCompletePhase,
          targetValues: const [412_000_000],
        ),
        extraOverrides: [
          ironwoodMigrationCompletionStoreProvider.overrideWithValue(
            _RecordingCompletionStore(<String>[]),
          ),
          ironwoodMigrationCompletionProvider.overrideWith(
            (ref) => IronwoodMigrationCompletionState.visible(
              network: 'main',
              accountUuid: 'account-1',
              completionId: 'completion-1',
              transferredZatoshi: BigInt.from(412_000_000),
            ),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('142.992'), findsNothing);
    expect(find.textContaining('4.12 ZEC'), findsOneWidget);
  });

  testWidgets('completion route returns home when nothing completed', (
    tester,
  ) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/complete',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationCompletePhase,
          targetValues: const [412_000_000],
        ),
        extraOverrides: [
          ironwoodMigrationCompletionProvider.overrideWith(
            (ref) => const IronwoodMigrationCompletionState.hidden(),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('You’re all set!'), findsNothing);
    expect(find.text('home route'), findsOneWidget);
  });

  testWidgets('returns home from the full-screen completion state', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final status = _status(
      phase: kIronwoodMigrationCompletePhase,
      targetValues: const [412_000_000],
    );
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: status,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('You’re all set!'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);

    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    expect(find.text('home route'), findsOneWidget);
  });

  testWidgets('retries a late Keystone broadcast without opening QR', (
    tester,
  ) async {
    _useMobileViewport(tester);
    var continueCount = 0;
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(
          onContinue: (_) async {
            continueCount++;
            return _migrationResult();
          },
        ),
        status: _status(
          phase: kIronwoodMigrationBroadcastScheduledPhase,
          signedChildPcztCount: 1,
          nextActionHeight: 3_000_000,
          broadcastStatuses: const ['scheduled'],
        ),
        hardware: true,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          scannedHeight: 3_000_100,
          chainTipHeight: 3_000_100,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final action = find.byKey(
      const ValueKey('mobile_ironwood_keystone_batch_sign_button'),
    );
    expect(find.text('Submit scheduled transaction'), findsOneWidget);
    expect(find.textContaining('Sign batch'), findsNothing);
    await tester.ensureVisible(action);
    await tester.pumpAndSettle();
    tester.widget<AppButton>(action).onPressed?.call();
    await tester.pumpAndSettle();

    expect(continueCount, greaterThanOrEqualTo(1));
    expect(find.text('keystone batch sign route'), findsNothing);
  });

  testWidgets(
    'uses the due Keystone proof batch before a later scheduled broadcast',
    (tester) async {
      _useMobileViewport(tester, size: const Size(320, 568));
      final parts = [
        for (var index = 0; index < 9; index++)
          rust_sync.MigrationPartStatus(
            partIndex: index,
            valueZatoshi: BigInt.from(100_000_000),
            state: rust_sync.MigrationPartState.scheduled,
            txidHex: index == 0 ? 'tx-0' : 'part-$index',
            scheduledHeight: 3_000_000 + index,
            confirmationCount: 0,
            confirmationTarget: 3,
          ),
      ];
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(),
          status: _status(
            phase: kIronwoodMigrationBroadcastScheduledPhase,
            targetValues: List<int>.filled(9, 100_000_000),
            signedChildPcztCount: 9,
            nextActionHeight: 3_000_100,
            nextActionPartIndex: 8,
            signingBatchLimit: 8,
            scheduledBroadcasts: [
              rust_sync.MigrationScheduledBroadcast(
                txidHex: 'tx-0',
                valueZatoshi: BigInt.from(100_000_000),
                scheduledAtMs: DateTime(2026, 7, 20, 10).millisecondsSinceEpoch,
                scheduledHeight: 3_000_200,
                status: 'scheduled',
              ),
            ],
            parts: parts,
          ),
          hardware: true,
          syncState: SyncState(
            accountUuid: 'account-1',
            hasAccountScopedData: true,
            scannedHeight: 3_000_100,
            chainTipHeight: 3_000_100,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Prepare batch #2'), findsOneWidget);
      expect(find.text('Batch #2'), findsOneWidget);
      expect(find.text('Submit scheduled transaction'), findsNothing);
    },
  );

  testWidgets('advances a due proof batch only when its button is tapped', (
    tester,
  ) async {
    _seenPreparationComplete();
    _useMobileViewport(tester, size: const Size(320, 568));
    final coordinator = _AutomaticActionTestMigrationCoordinator();
    final syncNotifier = FakeSyncNotifier(_heightSyncState(3_000_000));
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        migrationCoordinator: () => coordinator,
        status: _dueProofBatchStatus(),
        syncNotifier: syncNotifier,
      ),
    );
    await tester.pumpAndSettle();

    // A batch that is already due on arrival is an invitation, not a trigger:
    // the notification called the user here to approve this step themselves.
    expect(find.text('Prepare batch #1'), findsOneWidget);
    expect(coordinator.retryCount, 0);

    // Neither a refreshed status nor chain progress may start it either.
    coordinator.republishStatus();
    await tester.pumpAndSettle();
    syncNotifier.emit(_heightSyncState(3_000_010));
    await tester.pumpAndSettle();

    expect(coordinator.retryCount, 0);

    await tester.tap(find.text('Prepare batch #1'));
    await tester.pumpAndSettle();

    expect(coordinator.retryCount, 1);
    // The tap has to carry the observed status or the coordinator cannot tell
    // this is a child-proof advance.
    expect(coordinator.retriedStatuses.single, isNotNull);
  });

  testWidgets('never starts Keystone signing for the user', (tester) async {
    _seenPreparationComplete();
    _useMobileViewport(tester, size: const Size(320, 568));
    final coordinator = _AutomaticActionTestMigrationCoordinator();
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        migrationCoordinator: () => coordinator,
        status: _status(
          phase: kIronwoodMigrationReadyToMigratePhase,
          nextActionHeight: 3_000_000,
        ),
        hardware: true,
        syncState: _heightSyncState(3_000_000),
      ),
    );
    await tester.pumpAndSettle();

    expect(coordinator.retryCount, 0);
    expect(find.text('Sign migration transactions'), findsOneWidget);
    expect(find.text('keystone batch sign route'), findsNothing);
  });

  testWidgets('leaves a recorded migration failure to the user', (
    tester,
  ) async {
    _seenPreparationComplete();
    _useMobileViewport(tester, size: const Size(320, 568));
    final coordinator = _AutomaticActionTestMigrationCoordinator(
      errors: const {'account-1': 'Temporary migration failure.'},
    );
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        migrationCoordinator: () => coordinator,
        status: _dueProofBatchStatus(),
        syncState: _heightSyncState(3_000_000),
      ),
    );
    await tester.pumpAndSettle();

    expect(coordinator.retryCount, 0);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('offers Keystone signing when recovery needs a signature', (
    tester,
  ) async {
    _seenPreparationComplete();
    _useMobileViewport(tester, size: const Size(320, 568));
    final coordinator = _AutomaticActionTestMigrationCoordinator(
      errors: const {'account-1': 'Scheduled migration needs user action.'},
    );
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        migrationCoordinator: () => coordinator,
        status: _status(
          phase: kIronwoodMigrationReadyToMigratePhase,
          signedChildPcztCount: 1,
          parts: [
            rust_sync.MigrationPartStatus(
              partIndex: 0,
              valueZatoshi: BigInt.from(412_000_000),
              state: rust_sync.MigrationPartState.needsInput,
              txidHex: 'expired-tx',
              scheduledHeight: 3_000_000,
              confirmationCount: 0,
              confirmationTarget: 3,
            ),
          ],
        ),
        hardware: true,
        syncState: _heightSyncState(3_000_000),
      ),
    );
    await tester.pumpAndSettle();

    expect(coordinator.retryCount, 0);
    expect(find.text('Re-sign migration transactions'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);

    final signButton = find.text('Re-sign migration transactions');
    await tester.ensureVisible(signButton);
    await tester.pumpAndSettle();
    await tester.tap(signButton);
    await tester.pumpAndSettle();

    expect(find.text('keystone batch sign route'), findsOneWidget);
  });

  testWidgets('shows a retry when a private draft cannot be saved', (
    tester,
  ) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/options',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
          onCreatePrivateDraft: (_, _) async =>
              throw StateError('draft write failed'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();

    expect(find.text("Couldn't start migration. Try again."), findsOneWidget);
    expect(
      find.byKey(
        const ValueKey('mobile_ironwood_migration_start_retry_button'),
      ),
      findsOneWidget,
    );
    expect(find.text('Choose How to Migrate').hitTestable(), findsNothing);
  });

  testWidgets(
    'opens status when draft persistence reports an error after committing',
    (tester) async {
      _useMobileViewport(tester);
      final draftStatus = _status(
        phase: kIronwoodMigrationAwaitingPreparationPhase,
        activeRunId: 'committed-draft-run',
      );
      var draftCommitted = false;
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/options',
          migrationService: _migrationService(
            ios: true,
            getNotificationAuthorizationStatus: () async =>
                IronwoodMigrationNotificationAuthorizationStatus.authorized,
            onCreatePrivateDraft: (_, _) async {
              draftCommitted = true;
              throw StateError('credential reconciliation failed');
            },
          ),
          ctaBuilder: () => draftCommitted
              ? IronwoodHomeMigrationCtaState.resume(
                  network: 'main',
                  accountUuid: 'account-1',
                  status: draftStatus,
                )
              : const IronwoodHomeMigrationCtaState.start(
                  network: 'main',
                  accountUuid: 'account-1',
                ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      expect(
        find.text("Couldn't start the migration. Try again."),
        findsNothing,
      );
      expect(find.text('Preparing your migration'), findsOneWidget);
    },
  );

  testWidgets(
    'opens status when fresh preparation errors after saving a draft',
    (tester) async {
      _useMobileViewport(tester);
      var started = false;
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/options',
          migrationService: _migrationService(
            ios: true,
            getNotificationAuthorizationStatus: () async =>
                IronwoodMigrationNotificationAuthorizationStatus.authorized,
            onStart: (_, _) {
              started = true;
              return Future.error(StateError('post-start failure'));
            },
          ),
          startedStatus: _status(
            phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
            activeRunId: 'run-1',
          ),
          ctaBuilder: () => started
              ? IronwoodHomeMigrationCtaState.resume(
                  network: 'main',
                  accountUuid: 'account-1',
                  status: _status(
                    phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
                  ),
                )
              : const IronwoodHomeMigrationCtaState.start(
                  network: 'main',
                  accountUuid: 'account-1',
                ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      expect(find.text("Couldn't start migration. Try again."), findsNothing);
      expect(find.text('Preparing your migration'), findsOneWidget);
    },
  );

  testWidgets('maps a live denomination status to Preparing', (tester) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        // `ios: true` is what makes this an unauthorized-notifications case
        // rather than a device with no background preparation lane at all. The
        // two produce different copy, and only the platform flag separates
        // them.
        migrationService: _migrationService(ios: true),
        // The automatic resume runs but grants no permit here, so the manual
        // affordance and its cause copy stay on screen.
        migrationCoordinator: _DurablePhaseRetryTestMigrationCoordinator.new,
        status: _status(
          phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
          parts: [
            rust_sync.MigrationPartStatus(
              partIndex: 0,
              valueZatoshi: BigInt.from(412_000_000),
              state: rust_sync.MigrationPartState.confirming,
              confirmationCount: 2,
              confirmationTarget: 3,
            ),
            rust_sync.MigrationPartStatus(
              partIndex: 1,
              valueZatoshi: BigInt.from(412_000_000),
              state: rust_sync.MigrationPartState.preparing,
              confirmationCount: 0,
              confirmationTarget: 3,
            ),
            rust_sync.MigrationPartStatus(
              partIndex: 2,
              valueZatoshi: BigInt.from(412_000_000),
              state: rust_sync.MigrationPartState.preparing,
              confirmationCount: 0,
              confirmationTarget: 3,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Preparing your migration'), findsOneWidget);
    // Notifications are unauthorized in this setup, so the run cannot be
    // tracked in the background at all. The pause copy names that cause
    // instead of implying the user walked away.
    expect(
      find.text(
        'Allow notifications to continue in the background, or keep '
        'Vizor open.',
      ),
      findsOneWidget,
    );
    expect(find.text('Continue preparation'), findsOneWidget);
    final continueButton = tester.widget<AppButton>(
      find.ancestor(
        of: find.text('Continue preparation'),
        matching: find.byType(AppButton),
      ),
    );
    expect(
      continueButton.leading,
      isA<AppIcon>().having((icon) => icon.name, 'icon name', AppIcons.play),
    );
  });

  testWidgets('explains the additional Keystone approval while waiting', (
    tester,
  ) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
        ),
        hardware: true,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Preparing your migration'), findsOneWidget);
    expect(find.text('Continue preparation'), findsOneWidget);
  });

  testWidgets(
    'shows the preparation sync surface immediately when entering during sync',
    (tester) async {
      _useMobileViewport(tester);
      final coordinator = _SuccessfulEntrySyncTestMigrationCoordinator();
      final syncNotifier = FakeSyncNotifier(
        SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          isSyncing: true,
        ),
      );
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(
            ios: true,
            getNotificationAuthorizationStatus: () async =>
                IronwoodMigrationNotificationAuthorizationStatus.authorized,
            getPreparationRuntimeState:
                ({
                  required network,
                  required accountUuid,
                  required runId,
                }) async => IronwoodMigrationPreparationRuntimeState.running,
          ),
          migrationCoordinator: () => coordinator,
          status: _status(
            phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
          ),
          syncNotifier: syncNotifier,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(coordinator.synchronizeCount, 0);
      expect(find.text('Syncing your wallet…'), findsOneWidget);
      expect(find.text('Preparation will\ntake 10–20 min'), findsNothing);

      await tester.pump(const Duration(milliseconds: 850));

      expect(find.text('Syncing your wallet…'), findsOneWidget);
      expect(find.text('Ironwood Migration'), findsNothing);
      expect(find.text('Continue preparation'), findsNothing);
      expect(find.text('Available in Ironwood'), findsNothing);
      expect(
        find.byWidgetPredicate(
          (widget) => widget is AppIcon && widget.name == AppIcons.loader,
        ),
        findsOneWidget,
      );

      syncNotifier.emit(
        SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          isSyncing: false,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Syncing your wallet…'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Syncing your wallet…'), findsNothing);
      expect(
        find.text('Confirming in the background. You can close Vizor.'),
        findsOneWidget,
      );
    },
  );

  testWidgets('waits for initial and post-sync migration status refreshes', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final coordinator = _ControlledRefreshTestMigrationCoordinator();
    final status = _status(
      phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
    );
    final cta = IronwoodHomeMigrationCtaState.resume(
      network: 'main',
      accountUuid: 'account-1',
      status: status,
    );
    var ctaLoadCount = 0;
    final ctaRefreshes = <Completer<IronwoodHomeMigrationCtaState>>[];
    final syncNotifier = FakeSyncNotifier(
      SyncState(
        accountUuid: 'account-1',
        hasAccountScopedData: true,
        isSyncComplete: true,
      ),
    );
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        migrationCoordinator: () => coordinator,
        status: status,
        ctaLoader: () {
          ctaLoadCount++;
          if (ctaLoadCount == 1) return Future.value(cta);
          final refresh = Completer<IronwoodHomeMigrationCtaState>();
          ctaRefreshes.add(refresh);
          return refresh.future;
        },
        syncNotifier: syncNotifier,
      ),
    );
    await tester.pump();

    expect(coordinator.refreshes, hasLength(1));
    expect(find.text('Syncing your wallet…'), findsOneWidget);
    expect(find.text('Preparation will\ntake 10–20 min'), findsNothing);

    coordinator.refreshes.first.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(ctaRefreshes, hasLength(1));
    expect(find.text('Syncing your wallet…'), findsOneWidget);

    ctaRefreshes.first.complete(cta);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Syncing your wallet…'), findsNothing);
    expect(find.text('Preparing your migration'), findsOneWidget);

    syncNotifier.emit(
      SyncState(
        accountUuid: 'account-1',
        hasAccountScopedData: true,
        isSyncing: true,
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Syncing your wallet…'), findsNothing);

    await tester.pump(const Duration(milliseconds: 800));
    expect(find.text('Syncing your wallet…'), findsOneWidget);

    syncNotifier.emit(
      SyncState(
        accountUuid: 'account-1',
        hasAccountScopedData: true,
        isSyncComplete: true,
      ),
    );
    await tester.pump();

    expect(coordinator.refreshes, hasLength(2));
    expect(find.text('Syncing your wallet…'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Syncing your wallet…'), findsOneWidget);

    coordinator.refreshes.last.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(ctaRefreshes, hasLength(2));
    expect(find.text('Syncing your wallet…'), findsOneWidget);

    ctaRefreshes.last.complete(cta);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Syncing your wallet…'), findsNothing);
    expect(find.text('Preparing your migration'), findsOneWidget);
  });

  testWidgets(
    'maps denomination confirmation waiting into the preparation surface',
    (tester) async {
      _useMobileViewport(tester);
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(),
          status: _status(
            phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('mobile_ironwood_preparation_ring')),
        findsOneWidget,
      );
      expect(find.text('Preparing your migration'), findsOneWidget);
    },
  );

  testWidgets(
    'keeps the preparation complete modal visible during wallet sync',
    (tester) async {
      _useMobileViewport(tester);
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final coordinator = _SuccessfulEntrySyncTestMigrationCoordinator();
      final syncNotifier = FakeSyncNotifier(
        SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          isSyncing: false,
        ),
      );
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(),
          migrationCoordinator: () => coordinator,
          status: _status(phase: kIronwoodMigrationReadyToMigratePhase),
          syncNotifier: syncNotifier,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Preparation is done'), findsOneWidget);
      expect(
        find.text(
          'Preparation is complete. Check your migration status for progress '
          'and any action needed.',
        ),
        findsOneWidget,
      );

      syncNotifier.emit(
        SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          isSyncing: true,
        ),
      );
      await tester.pump(const Duration(milliseconds: 900));

      expect(find.text('Preparation is done'), findsOneWidget);
      expect(find.text('Syncing the migration progress.'), findsNothing);
    },
  );

  testWidgets('records the preparation complete modal as seen when it opens', (
    tester,
  ) async {
    _useMobileViewport(tester);
    SharedPreferences.setMockInitialValues({});
    addTearDown(() => SharedPreferences.setMockInitialValues({}));
    Widget app() => _productionApp(
      initialLocation: '/migration/private/status',
      migrationService: _migrationService(),
      migrationCoordinator: _SuccessfulEntrySyncTestMigrationCoordinator.new,
      status: _status(phase: kIronwoodMigrationReadyToMigratePhase),
    );
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    expect(find.text('Preparation is done'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getBool('zcash_ironwood_migration_preparation_complete_seen_run-1'),
      isTrue,
    );

    // A system back can pop this route before Done is tapped. Reentry must not
    // replay the modal.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    expect(find.text('Preparation is done'), findsNothing);
  });

  testWidgets('keeps the sync surface for a run that shows no modal', (
    tester,
  ) async {
    _useMobileViewport(tester);
    SharedPreferences.setMockInitialValues({});
    addTearDown(() => SharedPreferences.setMockInitialValues({}));
    final syncNotifier = FakeSyncNotifier(
      SyncState(
        accountUuid: 'account-1',
        hasAccountScopedData: true,
        isSyncing: false,
      ),
    );
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        migrationCoordinator: _SuccessfulEntrySyncTestMigrationCoordinator.new,
        status: _status(phase: kIronwoodMigrationPausedPhase),
        syncNotifier: syncNotifier,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Preparation is done'), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getBool('zcash_ironwood_migration_preparation_complete_seen_run-1'),
      isNull,
    );

    syncNotifier.emit(
      SyncState(
        accountUuid: 'account-1',
        hasAccountScopedData: true,
        isSyncing: true,
      ),
    );
    await tester.pump(const Duration(milliseconds: 900));

    expect(find.text('Syncing the migration progress.'), findsOneWidget);
  });

  testWidgets(
    'shows migration syncing immediately before the initial status refresh',
    (tester) async {
      _useMobileViewport(tester);
      SharedPreferences.setMockInitialValues({
        'zcash_ironwood_migration_preparation_complete_seen_run-1': true,
      });
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final coordinator = _SuccessfulEntrySyncTestMigrationCoordinator();
      final syncNotifier = FakeSyncNotifier(
        SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          isSyncing: true,
        ),
      );
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(),
          migrationCoordinator: () => coordinator,
          status: _status(phase: kIronwoodMigrationWaitingConfirmationsPhase),
          syncNotifier: syncNotifier,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Syncing the migration progress.'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 850));

      expect(find.text('Syncing the migration progress.'), findsOneWidget);
      final ring = tester.widget<CustomPaint>(
        find.byKey(
          const ValueKey('mobile_ironwood_migration_sync_progress_ring'),
        ),
      );
      expect((ring.painter as dynamic).segments, 3);
      expect((ring.painter as dynamic).visibleSegmentGap, 4);
    },
  );

  testWidgets(
    'does not offer manual resume while preparation background work is active',
    (tester) async {
      _useMobileViewport(tester);
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(
            ios: true,
            getNotificationAuthorizationStatus: () async =>
                IronwoodMigrationNotificationAuthorizationStatus.authorized,
            getPreparationRuntimeState:
                ({
                  required network,
                  required accountUuid,
                  required runId,
                }) async => IronwoodMigrationPreparationRuntimeState.running,
          ),
          status: _status(
            phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Confirming in the background. You can close Vizor.'),
        findsOneWidget,
      );
      expect(find.text('Continue preparation'), findsNothing);
    },
  );

  testWidgets(
    'tells the user it is safe to leave once tracking is merely scheduled',
    (tester) async {
      _useMobileViewport(tester);
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(
            ios: true,
            getNotificationAuthorizationStatus: () async =>
                IronwoodMigrationNotificationAuthorizationStatus.authorized,
            getPreparationRuntimeState:
                ({
                  required network,
                  required accountUuid,
                  required runId,
                }) async => IronwoodMigrationPreparationRuntimeState.scheduled,
          ),
          status: _status(
            phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Confirming in the background. You can close Vizor.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'tells the user to keep Vizor open while an advance is in flight',
    (tester) async {
      _useMobileViewport(tester);
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationCoordinator: _AdvancingTestMigrationCoordinator.new,
          migrationService: _migrationService(
            ios: true,
            getNotificationAuthorizationStatus: () async =>
                IronwoodMigrationNotificationAuthorizationStatus.authorized,
            getPreparationRuntimeState:
                ({
                  required network,
                  required accountUuid,
                  required runId,
                }) async => IronwoodMigrationPreparationRuntimeState.running,
          ),
          status: _status(
            phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
          ),
        ),
      );
      await tester.pumpAndSettle();
      // The dial only follows an advance signal that persists, so let the
      // display debounce elapse.
      await tester.pump(const Duration(milliseconds: 850));

      // An advance holds the foreground permit, so leaving now stalls the run
      // until the next reentry. That must outrank the "safe to leave" copy
      // even though background tracking is also armed.
      expect(
        find.text('Preparing the next transactions. Keep Vizor open.'),
        findsOneWidget,
      );
      expect(
        find.text('Confirming in the background. You can close Vizor.'),
        findsNothing,
      );
    },
  );

  testWidgets('ignores an advance probe that ends before it is worth reading', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final coordinator = _ToggleAdvancingTestMigrationCoordinator();
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationCoordinator: () => coordinator,
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
          getPreparationRuntimeState:
              ({
                required network,
                required accountUuid,
                required runId,
              }) async => IronwoodMigrationPreparationRuntimeState.running,
        ),
        status: _status(
          phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text('Confirming in the background. You can close Vizor.'),
      findsOneWidget,
    );

    // The coordinator enters and leaves `advancingAccounts` around every
    // confirmation-poll probe, including the ones that return immediately.
    coordinator.setAdvancing(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(
      find.text('Preparing the next transactions. Keep Vizor open.'),
      findsNothing,
    );
    expect(
      find.text('Confirming in the background. You can close Vizor.'),
      findsOneWidget,
    );

    coordinator.setAdvancing(false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(
      find.text('Preparing the next transactions. Keep Vizor open.'),
      findsNothing,
    );
    expect(
      find.text('Confirming in the background. You can close Vizor.'),
      findsOneWidget,
    );
  });

  testWidgets('names the advance once its signal persists', (tester) async {
    _useMobileViewport(tester);
    final coordinator = _ToggleAdvancingTestMigrationCoordinator();
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationCoordinator: () => coordinator,
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
          getPreparationRuntimeState:
              ({
                required network,
                required accountUuid,
                required runId,
              }) async => IronwoodMigrationPreparationRuntimeState.running,
        ),
        status: _status(
          phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
        ),
      ),
    );
    await tester.pumpAndSettle();

    coordinator.setAdvancing(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));

    expect(
      find.text('Preparing the next transactions. Keep Vizor open.'),
      findsNothing,
    );

    await tester.pump(const Duration(milliseconds: 150));

    expect(
      find.text('Preparing the next transactions. Keep Vizor open.'),
      findsOneWidget,
    );
    expect(
      find.text('Confirming in the background. You can close Vizor.'),
      findsNothing,
    );
  });

  testWidgets('keeps the advance copy readable before returning to tracking', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final coordinator = _ToggleAdvancingTestMigrationCoordinator();
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationCoordinator: () => coordinator,
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
          getPreparationRuntimeState:
              ({
                required network,
                required accountUuid,
                required runId,
              }) async => IronwoodMigrationPreparationRuntimeState.running,
        ),
        status: _status(
          phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
        ),
      ),
    );
    await tester.pumpAndSettle();

    coordinator.setAdvancing(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 850));

    expect(
      find.text('Preparing the next transactions. Keep Vizor open.'),
      findsOneWidget,
    );

    // Dropping the signal right after the copy appears must not flick it away.
    coordinator.setAdvancing(false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(
      find.text('Preparing the next transactions. Keep Vizor open.'),
      findsOneWidget,
    );

    await tester.pump(const Duration(milliseconds: 1600));

    expect(
      find.text('Preparing the next transactions. Keep Vizor open.'),
      findsNothing,
    );
    expect(
      find.text('Confirming in the background. You can close Vizor.'),
      findsOneWidget,
    );
  });

  testWidgets(
    'names notifications as the reason background tracking cannot run',
    (tester) async {
      _useMobileViewport(tester);
      final coordinator = _DurablePhaseRetryTestMigrationCoordinator();
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(
            ios: true,
            getNotificationAuthorizationStatus: () async =>
                IronwoodMigrationNotificationAuthorizationStatus.denied,
            getPreparationRuntimeState:
                ({
                  required network,
                  required accountUuid,
                  required runId,
                }) async => IronwoodMigrationPreparationRuntimeState.disabled,
          ),
          // The automatic resume runs but grants no permit here, so the manual
          // affordance and its cause copy stay on screen.
          migrationCoordinator: () => coordinator,
          status: _status(
            phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(coordinator.retryCount, 1);
      expect(
        find.text(
          'Allow notifications to continue in the background, or keep '
          'Vizor open.',
        ),
        findsOneWidget,
      );
      expect(
        find.text('Preparation was paused because you left.'),
        findsNothing,
      );
    },
  );

  testWidgets('names the device limit instead of asking for notifications when '
      'background preparation tracking is unavailable', (tester) async {
    _useMobileViewport(tester);
    final coordinator = _DurablePhaseRetryTestMigrationCoordinator();
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.denied,
          supportsBackgroundPreparationTracking: () async => false,
        ),
        // The automatic resume runs but grants no permit here, so the paused
        // surface and its cause copy stay on screen.
        migrationCoordinator: () => coordinator,
        status: _status(
          phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text(
        'This device can\u2019t confirm in the background. Keep Vizor open.',
      ),
      findsOneWidget,
    );
    // Granting notifications cannot enable a lane this OS build lacks, so the
    // notification ask must not appear.
    expect(
      find.text(
        'Allow notifications to continue in the background, or keep '
        'Vizor open.',
      ),
      findsNothing,
    );
    expect(
      find.text('Confirming in the background. You can close Vizor.'),
      findsNothing,
    );
  });

  testWidgets(
    'waits for preparation runtime inspection before choosing resume state',
    (tester) async {
      _useMobileViewport(tester);
      final runtimeState =
          Completer<IronwoodMigrationPreparationRuntimeState>();
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(
            ios: true,
            getNotificationAuthorizationStatus: () async =>
                IronwoodMigrationNotificationAuthorizationStatus.authorized,
            getPreparationRuntimeState:
                ({required network, required accountUuid, required runId}) =>
                    runtimeState.future,
          ),
          status: _status(
            phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Syncing your wallet…'), findsOneWidget);
      expect(find.text('Continue preparation'), findsNothing);

      runtimeState.complete(IronwoodMigrationPreparationRuntimeState.running);
      await tester.pumpAndSettle();

      expect(
        find.text('Confirming in the background. You can close Vizor.'),
        findsOneWidget,
      );
      expect(find.text('Continue preparation'), findsNothing);
    },
  );

  testWidgets(
    'automatically continues preparation after native background handoff',
    (tester) async {
      _useMobileViewport(tester);
      final coordinator = _PreparationHandoffTestMigrationCoordinator();
      var acknowledgementCount = 0;
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(
            ios: true,
            getNotificationAuthorizationStatus: () async =>
                IronwoodMigrationNotificationAuthorizationStatus.authorized,
            getPreparationRuntimeState:
                ({
                  required network,
                  required accountUuid,
                  required runId,
                }) async => IronwoodMigrationPreparationRuntimeState
                    .foregroundContinuationPending,
            acknowledgePreparationForegroundContinuation:
                ({
                  required network,
                  required accountUuid,
                  required runId,
                }) async {
                  expect(coordinator.retryCount, 0);
                  acknowledgementCount++;
                },
          ),
          migrationCoordinator: () => coordinator,
          status: _status(
            phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(coordinator.retryCount, 1);
      expect(acknowledgementCount, 1);
      // The handoff resolves to `idle` with a foreground permit, not to an
      // armed background task, so this keeps the plain active copy.
      expect(find.text('Preparation will\ntake 10–20 min'), findsOneWidget);
      expect(find.text('Continue preparation'), findsNothing);
    },
  );

  testWidgets('resumes software preparation on reentry without a tap', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final coordinator = _PreparationHandoffTestMigrationCoordinator();
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
          getPreparationRuntimeState:
              ({
                required network,
                required accountUuid,
                required runId,
              }) async => IronwoodMigrationPreparationRuntimeState.idle,
        ),
        migrationCoordinator: () => coordinator,
        status: _status(
          phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(coordinator.retryCount, 1);
    expect(find.text('Preparation will\ntake 10–20 min'), findsOneWidget);
    expect(find.text('Preparation was paused because you left.'), findsNothing);
    expect(find.text('Continue preparation'), findsNothing);
  });

  testWidgets('leaves an armed background task to finish preparation', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final coordinator = _PreparationHandoffTestMigrationCoordinator();
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
          getPreparationRuntimeState:
              ({
                required network,
                required accountUuid,
                required runId,
              }) async => IronwoodMigrationPreparationRuntimeState.scheduled,
        ),
        migrationCoordinator: () => coordinator,
        status: _status(
          phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(coordinator.retryCount, 0);
  });

  testWidgets('does not retry a recorded preparation failure on its own', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final coordinator = _ErrorScreenTestMigrationCoordinator();
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
        ),
        migrationCoordinator: () => coordinator,
        status: _status(
          phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(coordinator.retryCount, 0);
    expect(find.text('Continue preparation'), findsOneWidget);
  });

  testWidgets('never resumes Keystone preparation without the device', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final coordinator = _DurablePhaseRetryTestMigrationCoordinator();
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
        ),
        migrationCoordinator: () => coordinator,
        hardware: true,
        status: _status(
          phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(coordinator.retryCount, 0);
    expect(find.text('Continue preparation'), findsOneWidget);
  });

  testWidgets('releases handoff before failed continuation', (tester) async {
    _useMobileViewport(tester);
    final coordinator = _PreparationHandoffTestMigrationCoordinator(
      failRetry: true,
    );
    var acknowledgementCount = 0;
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
          getPreparationRuntimeState:
              ({
                required network,
                required accountUuid,
                required runId,
              }) async => IronwoodMigrationPreparationRuntimeState
                  .foregroundContinuationPending,
          acknowledgePreparationForegroundContinuation:
              ({required network, required accountUuid, required runId}) async {
                acknowledgementCount++;
              },
        ),
        migrationCoordinator: () => coordinator,
        status: _status(
          phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(coordinator.retryCount, 1);
    expect(acknowledgementCount, 1);
    expect(find.text('Continue preparation'), findsOneWidget);
  });

  testWidgets('maps live migration progress into the Migrating screen', (
    tester,
  ) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(phase: kIronwoodMigrationWaitingConfirmationsPhase),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Ironwood Migration'), findsOneWidget);
    expect(find.text('4.12 ZEC'), findsOneWidget);
    expect(find.text('Left to migrate'), findsOneWidget);
    expect(find.text('8.24 ZEC'), findsOneWidget);
    expect(find.text('Est. completion'), findsOneWidget);
    expect(
      find.text(
        'Confirmations are still arriving.\nYou can leave Vizor and check '
        'again later.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Signing window expected'), findsNothing);
  });

  testWidgets('does not present prepared denominations as migrated', (
    tester,
  ) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationReadyToMigratePhase,
          targetValues: const [1_000_000_000, 200_000_000],
          pendingTxCount: 0,
          broadcastedTxCount: 0,
          confirmedTxCount: 0,
          parts: [
            rust_sync.MigrationPartStatus(
              partIndex: 0,
              valueZatoshi: BigInt.from(1_000_000_000),
              state: rust_sync.MigrationPartState.completed,
              confirmationCount: 0,
              confirmationTarget: 3,
            ),
            rust_sync.MigrationPartStatus(
              partIndex: 1,
              valueZatoshi: BigInt.from(200_000_000),
              state: rust_sync.MigrationPartState.completed,
              confirmationCount: 0,
              confirmationTarget: 3,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Left to migrate'), findsOneWidget);
    expect(find.text('12.00 ZEC'), findsOneWidget);
    final dynamic painter = tester
        .widget<CustomPaint>(
          find.byKey(
            const ValueKey('mobile_ironwood_migration_attention_ring'),
          ),
        )
        .painter;
    expect(painter.completedSegments as Set<int>, isEmpty);
  });

  testWidgets('shows the next migration amount and opens its schedule', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final status = _status(
      phase: kIronwoodMigrationBroadcastScheduledPhase,
      targetValues: const [200_000_000, 400_000_000],
      estimatedCompletionHeight: 3_000_100,
      parts: [
        rust_sync.MigrationPartStatus(
          partIndex: 0,
          scheduleOrder: 0,
          valueZatoshi: BigInt.from(200_000_000),
          state: rust_sync.MigrationPartState.scheduled,
          scheduledHeight: 3_000_020,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
        rust_sync.MigrationPartStatus(
          partIndex: 1,
          scheduleOrder: 1,
          valueZatoshi: BigInt.from(400_000_000),
          state: rust_sync.MigrationPartState.scheduled,
          scheduledHeight: 3_000_080,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
      ],
    );
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: status,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          scannedHeight: 3_000_000,
          chainTipHeight: 3_000_000,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Next migration'), findsOneWidget);
    expect(find.text('2 ZEC'), findsOneWidget);
    expect(find.text('3,000,020'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_ironwood_view_schedule_button')),
      findsOneWidget,
    );

    await tester.pump(const Duration(milliseconds: 800));
    final viewScheduleButton = find.descendant(
      of: find.byKey(const ValueKey('mobile_ironwood_view_schedule_button')),
      matching: find.byType(AppButton),
    );
    expect(viewScheduleButton, findsOneWidget);
    tester.widget<AppButton>(viewScheduleButton).onPressed?.call();
    await tester.pumpAndSettle();

    expect(find.text('Migration Schedule'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_ironwood_migration_schedule_list')),
      findsOneWidget,
    );
    expect(find.text('Left to migrate'), findsNothing);
    expect(find.textContaining('1. 2 ZEC'), findsOneWidget);
    final firstScheduledRow = find.byKey(
      const ValueKey('mobile_ironwood_migration_schedule_part_0'),
    );
    expect(
      find.descendant(of: firstScheduledRow, matching: find.text('3,000,020')),
      findsOneWidget,
    );
    expect(find.text('Block 3,000,020'), findsNothing);
    expect(
      find.descendant(
        of: firstScheduledRow,
        matching: find.byWidgetPredicate(
          (widget) => widget is AppIcon && widget.name == AppIcons.block,
        ),
      ),
      findsOneWidget,
    );
    expect(tester.getSize(firstScheduledRow).height, 72);
    expect(find.text('Ironwood spendable'), findsOneWidget);
    expect(
      tester
          .getSize(
            find.byKey(
              const ValueKey('mobile_ironwood_schedule_return_button'),
            ),
          )
          .width,
      greaterThan(300),
    );
  });

  testWidgets('keeps a dense migration ring rounded without losing its gaps', (
    tester,
  ) async {
    _useMobileViewport(tester);
    const segments = 48;
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationBroadcastScheduledPhase,
          targetValues: [
            for (var index = 0; index < segments; index++) 1_000_000,
          ],
          parts: [
            for (var index = 0; index < segments; index++)
              rust_sync.MigrationPartStatus(
                partIndex: index,
                scheduleOrder: index,
                valueZatoshi: BigInt.from(1_000_000),
                state: rust_sync.MigrationPartState.scheduled,
                scheduledHeight: 3_000_020 + index * 10,
                confirmationCount: 0,
                confirmationTarget: 3,
              ),
          ],
        ),
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          scannedHeight: 3_000_000,
          chainTipHeight: 3_000_000,
        ),
      ),
    );
    // Not pumpAndSettle: the dial keeps a repeating pulse running, so the ring
    // only has to be laid out and painted once.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final dynamic painter = tester
        .widget<CustomPaint>(
          find.byKey(
            const ValueKey('mobile_ironwood_migration_attention_ring'),
          ),
        )
        .painter;
    expect((painter.segmentWeights as List<double>).length, segments);

    // Both the full-height dial and the short-screen variant, because the
    // tighter ring is where a rounded corner is hardest to fit.
    for (final dimension in const [256.0, 192.0]) {
      // runAsync because rasterizing a Picture needs the real event loop, not
      // the test binding's fake clock.
      final coverage = (await tester.runAsync(
        () => _migrationRingCoverage(painter, dimension),
      ))!;

      // Every segment still reads as its own arc: the corner rounding must not
      // merge neighbours, and the gap must not swallow one.
      expect(
        coverage.midRuns,
        segments,
        reason: 'expected $segments separated segments at ${dimension}px',
      );
      // A butt-capped segment inks the same arc span at every radius. Rounded
      // corners remove ink at the outer edge, so the outer band must cover
      // strictly less of the circle than the middle of the stroke does.
      expect(
        coverage.outerInkedFraction,
        lessThan(coverage.midInkedFraction - 0.02),
        reason: 'expected rounded corners at ${dimension}px',
      );
      // ...but only the corners: the bulk of each segment stays solid.
      expect(coverage.outerInkedFraction, greaterThan(0.3));
    }
  });

  testWidgets('projects expected blocks for parts Rust has not assigned yet', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final status = _status(
      phase: kIronwoodMigrationBroadcastScheduledPhase,
      targetValues: const [200_000_000, 400_000_000, 300_000_000],
      parts: [
        rust_sync.MigrationPartStatus(
          partIndex: 0,
          scheduleOrder: 0,
          valueZatoshi: BigInt.from(200_000_000),
          state: rust_sync.MigrationPartState.scheduled,
          scheduledHeight: 3_000_020,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
        // Rust only commits a height once a part is signed and promoted, so a
        // freshly started run hands the UI rows like these two.
        rust_sync.MigrationPartStatus(
          partIndex: 1,
          scheduleOrder: 1,
          valueZatoshi: BigInt.from(400_000_000),
          state: rust_sync.MigrationPartState.preparing,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
        rust_sync.MigrationPartStatus(
          partIndex: 2,
          scheduleOrder: 2,
          valueZatoshi: BigInt.from(300_000_000),
          state: rust_sync.MigrationPartState.preparing,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
      ],
    );
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/schedule',
        migrationService: _migrationService(),
        status: status,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          scannedHeight: 3_000_000,
          chainTipHeight: 3_000_000,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Anchored on the one assigned height, then one 144-block mean gap per
    // remaining part, in the order the rows render.
    expect(find.text('Preparing'), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(
          const ValueKey('mobile_ironwood_migration_schedule_part_0'),
        ),
        matching: find.text('3,000,020'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(
          const ValueKey('mobile_ironwood_migration_schedule_part_1'),
        ),
        matching: find.text('~3,000,164'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(
          const ValueKey('mobile_ironwood_migration_schedule_part_2'),
        ),
        matching: find.text('~3,000,308'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(
          const ValueKey('mobile_ironwood_migration_schedule_part_2'),
        ),
        matching: find.byWidgetPredicate(
          (widget) => widget is AppIcon && widget.name == AppIcons.block,
        ),
      ),
      findsOneWidget,
    );
  });

  testWidgets(
    'shows a window height instead of a broadcast estimate while waiting',
    (tester) async {
      _useMobileViewport(tester);
      final status = _status(
        phase: kIronwoodMigrationBroadcastScheduledPhase,
        targetValues: const [200_000_000, 400_000_000],
        signedChildPcztCount: 1,
        nextProofWindowHeight: 4_224_935,
        nextProofWindowPartIndices: const [0],
        proofReady: false,
        parts: [
          rust_sync.MigrationPartStatus(
            partIndex: 0,
            scheduleOrder: 0,
            valueZatoshi: BigInt.from(200_000_000),
            state: rust_sync.MigrationPartState.preparing,
            scheduledHeight: 4_225_079,
            confirmationCount: 0,
            confirmationTarget: 3,
          ),
          rust_sync.MigrationPartStatus(
            partIndex: 1,
            scheduleOrder: 1,
            valueZatoshi: BigInt.from(400_000_000),
            state: rust_sync.MigrationPartState.preparing,
            confirmationCount: 0,
            confirmationTarget: 3,
          ),
        ],
      );
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/schedule',
          migrationService: _migrationService(),
          status: status,
          syncState: SyncState(
            accountUuid: 'account-1',
            hasAccountScopedData: true,
            scannedHeight: 4_224_900,
            chainTipHeight: 4_224_900,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byKey(
            const ValueKey('mobile_ironwood_migration_schedule_part_0'),
          ),
          matching: find.text('Window #4,224,935'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Anchor'), findsNothing);
      expect(find.textContaining('4,225,079'), findsNothing);
      expect(find.text('~4,225,079'), findsNothing);
    },
  );

  testWidgets('keeps the preparing label when no cadence is known', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final status = _status(
      phase: kIronwoodMigrationBroadcastScheduledPhase,
      targetValues: const [200_000_000, 400_000_000],
      parts: [
        rust_sync.MigrationPartStatus(
          partIndex: 0,
          scheduleOrder: 0,
          valueZatoshi: BigInt.from(200_000_000),
          state: rust_sync.MigrationPartState.preparing,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
        rust_sync.MigrationPartStatus(
          partIndex: 1,
          scheduleOrder: 1,
          valueZatoshi: BigInt.from(400_000_000),
          state: rust_sync.MigrationPartState.scheduled,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
      ],
    );
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/schedule',
        migrationService: _migrationService(),
        status: status,
        // No scanned tip, so there is no anchor to project a cadence from.
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byKey(
          const ValueKey('mobile_ironwood_migration_schedule_part_0'),
        ),
        matching: find.text('Preparing'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(
          const ValueKey('mobile_ironwood_migration_schedule_part_1'),
        ),
        matching: find.text('Schedule pending'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('~3,'), findsNothing);
  });

  testWidgets('separates a merely due scheduled part from an overdue one', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final status = _status(
      phase: kIronwoodMigrationBroadcastScheduledPhase,
      targetValues: const [200_000_000, 400_000_000],
      parts: [
        // Its block has passed but the late grace window has not: the part is
        // waiting to be submitted, which is not a failure.
        rust_sync.MigrationPartStatus(
          partIndex: 0,
          scheduleOrder: 0,
          valueZatoshi: BigInt.from(200_000_000),
          state: rust_sync.MigrationPartState.scheduled,
          scheduledHeight: 3_000_000 - kIronwoodMigrationLateGraceBlocks + 1,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
        // Past the same grace window the status screen uses, so the schedule
        // must not keep calling it due.
        rust_sync.MigrationPartStatus(
          partIndex: 1,
          scheduleOrder: 1,
          valueZatoshi: BigInt.from(400_000_000),
          state: rust_sync.MigrationPartState.scheduled,
          scheduledHeight: 3_000_000 - kIronwoodMigrationLateGraceBlocks,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
      ],
    );
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/schedule',
        migrationService: _migrationService(),
        status: status,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          scannedHeight: 3_000_000,
          chainTipHeight: 3_000_000,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byKey(
          const ValueKey('mobile_ironwood_migration_schedule_part_0'),
        ),
        matching: find.text('Due now'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(
          const ValueKey('mobile_ironwood_migration_schedule_part_1'),
        ),
        matching: find.text('Overdue'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('opens the preparation transaction schedule from preparation', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final status = _status(
      phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
      preparationTransactions: [
        rust_sync.MigrationPreparationTransactionStatus(
          stageIndex: 0,
          approximateValueZatoshi: BigInt.from(600_020_000),
          round: 1,
          feeZatoshi: BigInt.from(20_000),
          plannedHeight: 3_000_010,
          projectedHeight: 3_000_010,
          projectedCompletionHeight: 3_000_020,
          outputs: [
            rust_sync.MigrationPreparationOutputStatus(
              valueZatoshi: BigInt.from(200_010_000),
              targetValueZatoshi: BigInt.from(200_000_000),
              kind: rust_sync.MigrationPreparationOutputKind.migration,
            ),
            rust_sync.MigrationPreparationOutputStatus(
              valueZatoshi: BigInt.from(400_000_000),
              kind: rust_sync.MigrationPreparationOutputKind.continuation,
              nextRound: 2,
            ),
          ],
          state: rust_sync.MigrationPreparationTransactionState.awaitingInputs,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
        rust_sync.MigrationPreparationTransactionStatus(
          stageIndex: 1,
          approximateValueZatoshi: BigInt.from(300_000_000),
          round: 1,
          feeZatoshi: BigInt.from(10_000),
          plannedHeight: 3_000_011,
          projectedHeight: 3_000_011,
          projectedCompletionHeight: 3_000_021,
          outputs: const [],
          state: rust_sync.MigrationPreparationTransactionState.confirming,
          confirmationCount: 2,
          confirmationTarget: 3,
        ),
        rust_sync.MigrationPreparationTransactionStatus(
          stageIndex: 2,
          approximateValueZatoshi: BigInt.from(250_000_000),
          round: 1,
          feeZatoshi: BigInt.from(10_000),
          plannedHeight: 3_000_012,
          projectedHeight: 3_000_012,
          projectedCompletionHeight: 3_000_022,
          outputs: const [],
          state: rust_sync.MigrationPreparationTransactionState.broadcasted,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
      ],
    );
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: status,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          scannedHeight: 3_000_000,
          chainTipHeight: 3_000_000,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(
        const ValueKey('mobile_ironwood_view_preparation_schedule_button'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Preparation Schedule'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_ironwood_preparation_schedule_list')),
      findsOneWidget,
    );
    expect(find.text('Split round 1'), findsOneWidget);
    expect(find.text('2 ZEC'), findsOneWidget);
    expect(find.text('Round 2'), findsOneWidget);
    expect(find.text('Rounds remaining'), findsOneWidget);
    expect(find.text('3,000,000'), findsOneWidget);

    final valueFinder = find.byKey(
      const ValueKey('mobile_ironwood_preparation_value_0'),
    );
    final valueText = tester.widget<Text>(valueFinder);
    final valueRect = tester.getRect(valueFinder);
    final stateRect = tester.getRect(
      find.byKey(const ValueKey('mobile_ironwood_preparation_state_0')),
    );
    final valueToStateGap = stateRect.left - valueRect.right;
    expect(
      valueText.data,
      matches(RegExp(r'^[\d.]+ ZEC [\d.]+%$')),
      reason:
          'Preparation amount and percentage should read as one left-aligned '
          'group.',
    );
    expect(
      valueToStateGap,
      closeTo(AppSpacing.xxs, 0.5),
      reason: 'The state should remain a separate right-aligned group.',
    );
    for (final label in ['Confirming 2/3', 'Waiting to be mined']) {
      final text = tester.widget<Text>(find.text(label));
      expect(
        text.overflow,
        isNot(TextOverflow.ellipsis),
        reason: '$label should remain fully visible.',
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'does not start a wallet sync when the migration page is opened',
    (tester) async {
      _useMobileViewport(tester);
      final coordinator = _EntrySyncErrorTestMigrationCoordinator();
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(),
          migrationCoordinator: () => coordinator,
          status: _status(
            phase: kIronwoodMigrationReadyToMigratePhase,
            nextActionHeight: 3_000_000,
            parts: [
              rust_sync.MigrationPartStatus(
                partIndex: 0,
                valueZatoshi: BigInt.from(412_000_000),
                state: rust_sync.MigrationPartState.needsInput,
                confirmationCount: 0,
                confirmationTarget: 3,
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(coordinator.synchronizeCount, 0);
      expect(coordinator.refreshCount, 1);
      expect(find.text("Couldn't update migration"), findsNothing);
      expect(find.text('Ironwood Migration'), findsOneWidget);
    },
  );

  testWidgets(
    'fails notification UI closed when authorization refresh fails on resume',
    (tester) async {
      _useMobileViewport(tester);
      SharedPreferences.setMockInitialValues({
        'zcash_ironwood_migration_preparation_complete_seen_run-1': true,
      });
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final coordinator = _SuccessfulEntrySyncTestMigrationCoordinator();
      var authorizationLookupFails = false;
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(
            ios: true,
            getNotificationAuthorizationStatus: () async {
              if (authorizationLookupFails) {
                throw StateError('Notification lookup failed.');
              }
              return IronwoodMigrationNotificationAuthorizationStatus
                  .authorized;
            },
          ),
          migrationCoordinator: () => coordinator,
          status: _status(
            phase: kIronwoodMigrationBroadcastScheduledPhase,
            nextActionHeight: 3_000_100,
          ),
          syncState: SyncState(
            accountUuid: 'account-1',
            hasAccountScopedData: true,
            scannedHeight: 3_000_000,
            chainTipHeight: 3_000_000,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.textContaining('We’ll let you know when it’s time to take action'),
        findsOneWidget,
      );
      authorizationLookupFails = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(coordinator.synchronizeCount, 0);
      expect(find.text("Couldn't update migration"), findsNothing);
      expect(find.textContaining('Notifications are disabled'), findsWidgets);
      expect(
        find.textContaining('We’ll let you know when it’s time to take action'),
        findsNothing,
      );
    },
  );

  testWidgets('requires confirmation before rebuilding a missing credential', (
    tester,
  ) async {
    _useMobileViewport(tester, size: const Size(320, 568));
    final coordinator = _RecoveryScreenTestMigrationCoordinator();
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        migrationCoordinator: () => coordinator,
        status: _status(
          phase: kIronwoodMigrationBroadcastScheduledPhase,
          activeRunId: 'old-run',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Recover'), findsOneWidget);
    expect(coordinator.recoveryCount, 0);

    await tester.tap(find.text('Recover'));
    await tester.pumpAndSettle();
    expect(find.text('Rebuild migration?'), findsOneWidget);
    expect(find.text('Rebuild'), findsOneWidget);
    expect(coordinator.recoveryCount, 0);

    await tester.ensureVisible(find.text('Rebuild'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rebuild'));
    await tester.pumpAndSettle();
    expect(coordinator.recoveryCount, 1);
  });

  testWidgets(
    'does not offer software credential recovery for a Keystone account',
    (tester) async {
      _useMobileViewport(tester, size: const Size(320, 568));
      final coordinator = _RecoveryScreenTestMigrationCoordinator();
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(),
          migrationCoordinator: () => coordinator,
          status: _status(
            phase: kIronwoodMigrationBroadcastScheduledPhase,
            activeRunId: 'old-run',
          ),
          hardware: true,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Recover'), findsNothing);
      expect(find.text('Keystone account required'), findsOneWidget);
      expect(
        find.textContaining('Reconnect or re-import your Keystone account'),
        findsOneWidget,
      );
      expect(find.text('Back to home'), findsOneWidget);
      expect(coordinator.recoveryCount, 0);
    },
  );

  testWidgets('shows the next migration step while broadcasting', (
    tester,
  ) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
        ),
        status: _status(
          phase: kIronwoodMigrationBroadcastingPhase,
          nextActionHeight: 3_000_020,
          targetValues: List<int>.filled(9, 100_000_000),
          parts: [
            for (var index = 0; index < 9; index++)
              rust_sync.MigrationPartStatus(
                partIndex: index,
                valueZatoshi: BigInt.from(100_000_000),
                state: index < 8
                    ? rust_sync.MigrationPartState.completed
                    : rust_sync.MigrationPartState.scheduled,
                txidHex: 'tx-$index',
                scheduledHeight: 3_000_000 + index,
                confirmationCount: index < 8 ? 3 : 0,
                confirmationTarget: 3,
              ),
          ],
        ),
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          scannedHeight: 3_000_000,
          chainTipHeight: 3_000_000,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Next migration'), findsOneWidget);
    expect(find.text('All clear. Migration is in progress'), findsOneWidget);
    // The timing and the notification promise are stated once each.
    expect(
      find.text(
        'Next migration step expected in\n'
        '~25 minutes.\n'
        'Notifications are on. You can leave Vizor and check back later.',
      ),
      findsOneWidget,
    );
  });

  testWidgets(
    'the backgrounding invitation discloses the direct route on Tor',
    (tester) async {
      // The background transport is pinned direct by design, so the moment
      // this screen invites a Tor user to background the app is the moment
      // their coverage expectation and the wire part ways. iOS only: Android
      // has no background migration lane to disclose.
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      _useMobileViewport(tester);
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/private/status',
          migrationService: _migrationService(
            ios: true,
            getNotificationAuthorizationStatus: () async =>
                IronwoodMigrationNotificationAuthorizationStatus.authorized,
          ),
          extraOverrides: [
            networkPrivacyProvider.overrideWith(
              _TorRouteNetworkPrivacyNotifier.new,
            ),
          ],
          status: _status(
            phase: kIronwoodMigrationBroadcastingPhase,
            nextActionHeight: 3_000_020,
            targetValues: List<int>.filled(9, 100_000_000),
            parts: [
              for (var index = 0; index < 9; index++)
                rust_sync.MigrationPartStatus(
                  partIndex: index,
                  valueZatoshi: BigInt.from(100_000_000),
                  state: index < 8
                      ? rust_sync.MigrationPartState.completed
                      : rust_sync.MigrationPartState.scheduled,
                  txidHex: 'tx-$index',
                  scheduledHeight: 3_000_000 + index,
                  confirmationCount: index < 8 ? 3 : 0,
                  confirmationTarget: 3,
                ),
            ],
          ),
          syncState: SyncState(
            accountUuid: 'account-1',
            hasAccountScopedData: true,
            scannedHeight: 3_000_000,
            chainTipHeight: 3_000_000,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Next migration step expected in\n'
          '~25 minutes.\n'
          'Notifications are on. You can leave Vizor and check back later.\n'
          'While Vizor is closed, migration continues over a direct '
          'connection.',
        ),
        findsOneWidget,
      );
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets('keeps the actual batch number for Keystone broadcasting', (
    tester,
  ) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
        ),
        hardware: true,
        status: _status(
          phase: kIronwoodMigrationBroadcastingPhase,
          signingBatchLimit: 8,
          nextActionHeight: 3_000_020,
          targetValues: List<int>.filled(9, 100_000_000),
          parts: [
            for (var index = 0; index < 9; index++)
              rust_sync.MigrationPartStatus(
                partIndex: index,
                valueZatoshi: BigInt.from(100_000_000),
                state: index < 8
                    ? rust_sync.MigrationPartState.completed
                    : rust_sync.MigrationPartState.scheduled,
                txidHex: 'tx-$index',
                scheduledHeight: 3_000_000 + index,
                confirmationCount: index < 8 ? 3 : 0,
                confirmationTarget: 3,
              ),
          ],
        ),
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          scannedHeight: 3_000_000,
          chainTipHeight: 3_000_000,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('All clear. Processing batch #2'), findsOneWidget);
    expect(find.text('All clear. Migration is in progress'), findsNothing);
  });

  testWidgets('broadcasting copy never promises notifications that are off', (
    tester,
  ) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationBroadcastingPhase,
          nextActionHeight: 3_000_020,
        ),
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          scannedHeight: 3_000_000,
          chainTipHeight: 3_000_000,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('All clear. Migration is in progress'), findsOneWidget);
    expect(
      find.text(
        'Next migration step expected in\n'
        '~25 minutes.\n'
        'Notifications are disabled. Open Vizor again to continue.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Notifications are on'), findsNothing);
  });

  testWidgets('broadcasting copy stays silent until authorization is known', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final authorization =
        Completer<IronwoodMigrationNotificationAuthorizationStatus>();
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () => authorization.future,
        ),
        // An advance in flight renders the progress surface before the first
        // authorization lookup resolves.
        migrationCoordinator: _AdvancingTestMigrationCoordinator.new,
        status: _status(
          phase: kIronwoodMigrationBroadcastingPhase,
          nextActionHeight: 3_000_020,
        ),
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          scannedHeight: 3_000_000,
          chainTipHeight: 3_000_000,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('All clear. Migration is in progress'), findsOneWidget);
    expect(
      find.text('Next migration step expected in\n~25 minutes.'),
      findsOneWidget,
    );
    expect(find.textContaining('Notifications are'), findsNothing);
  });

  testWidgets('keeps coordinator errors on the redesigned retry surface', (
    tester,
  ) async {
    _useMobileViewport(tester, size: const Size(320, 568));
    final coordinator = _ErrorScreenTestMigrationCoordinator();
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        migrationCoordinator: () => coordinator,
        status: _status(phase: kIronwoodMigrationBroadcastScheduledPhase),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Ironwood Migration'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_ironwood_migration_status_migrating')),
      findsNothing,
    );

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(coordinator.retryCount, 1);
  });

  testWidgets('keeps preparation errors on the paused preparation surface', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final coordinator = _ErrorScreenTestMigrationCoordinator();
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        migrationCoordinator: () => coordinator,
        status: _status(
          phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Preparing your migration'), findsOneWidget);
    // A recorded failure stopped this run, so the copy must not blame the user
    // for leaving.
    expect(find.text("Couldn't start migration. Try again."), findsOneWidget);
    expect(find.text('Preparation was paused because you left.'), findsNothing);
    expect(find.text('Continue preparation'), findsOneWidget);
    expect(find.text('Ironwood Migration'), findsNothing);
    expect(find.text('Retry'), findsNothing);

    await tester.tap(find.text('Continue preparation'));
    await tester.pumpAndSettle();
    expect(coordinator.retryCount, 1);
  });

  testWidgets('uses per-part state and confirmation progress from Rust', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final status = _status(
      phase: kIronwoodMigrationWaitingConfirmationsPhase,
      parts: [
        rust_sync.MigrationPartStatus(
          partIndex: 0,
          valueZatoshi: BigInt.from(412_000_000),
          state: rust_sync.MigrationPartState.completed,
          confirmationCount: 3,
          confirmationTarget: 3,
        ),
        rust_sync.MigrationPartStatus(
          partIndex: 1,
          valueZatoshi: BigInt.from(412_000_000),
          state: rust_sync.MigrationPartState.confirming,
          confirmationCount: 2,
          confirmationTarget: 3,
        ),
        rust_sync.MigrationPartStatus(
          partIndex: 2,
          valueZatoshi: BigInt.from(412_000_000),
          state: rust_sync.MigrationPartState.scheduled,
          scheduleStartHeight: 3_499_900,
          scheduledHeight: 3_500_100,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
      ],
    );
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: status,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          isSyncComplete: true,
          ironwoodBalance: BigInt.from(100_000_000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('4.12 ZEC'), findsOneWidget);
    expect(find.text('Left to migrate'), findsOneWidget);
    expect(find.text('8.24 ZEC'), findsOneWidget);
    expect(find.text('Est. completion'), findsOneWidget);
  });

  testWidgets('does not render synthetic migration values before run data', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final status = _status(
      phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
      targetValues: const [],
      parts: const [],
    );
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: status,
      ),
    );
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.textContaining('Migration 1 notes'), findsNothing);
    expect(find.text('Schedule pending'), findsNothing);
  });

  testWidgets('summarizes confirmed progress without rendering part rows', (
    tester,
  ) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationWaitingConfirmationsPhase,
          broadcastStatuses: const ['scheduled', 'confirmed', 'broadcasted'],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Next migration'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_ironwood_part_row_0')),
      findsNothing,
    );
  });

  testWidgets('shows only the next queued migration timing', (tester) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationBroadcastScheduledPhase,
          nextActionHeight: 3_000_020,
          estimatedCompletionHeight: 3_000_040,
          nextActionPartIndex: 1,
        ),
        privatePlan: _planWith(plannedBatchCount: 3),
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          scannedHeight: 3_000_000,
          chainTipHeight: 3_000_000,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('~25 minutes'), findsOneWidget);
    expect(find.textContaining('~18:'), findsNothing);
    expect(find.text('4.12 ZEC'), findsOneWidget);
    expect(find.text('3,000,020'), findsOneWidget);
  });

  testWidgets('shows a due scheduled transaction as ready, never Soon', (
    tester,
  ) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationBroadcastScheduledPhase,
          broadcastStatuses: const ['scheduled'],
          nextActionHeight: 3_000_000,
          nextActionPartIndex: 0,
        ),
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          scannedHeight: 3_000_000,
          chainTipHeight: 3_000_000,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Sending migration'), findsOneWidget);
    expect(find.text('Sending now'), findsOneWidget);
    expect(find.text('Ready now'), findsOneWidget);
    expect(
      find.textContaining('ready for automatic submission'),
      findsOneWidget,
    );
    expect(find.text('soon'), findsNothing);
    expect(find.text('Soon'), findsNothing);
    expect(find.text('Waiting for signing window'), findsNothing);
  });

  testWidgets('shows safe-block timing without a proof label', (tester) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationReadyToMigratePhase,
          nextActionHeight: 3_000_020,
          nextActionPartIndex: 1,
          pendingTxCount: 0,
          signedChildPcztCount: 3,
        ),
        hardware: true,
        privatePlan: _planWith(plannedBatchCount: 3),
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          scannedHeight: 3_000_000,
          chainTipHeight: 3_000_000,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('~25 minutes'), findsOneWidget);
    expect(find.textContaining('Proof'), findsNothing);
    expect(find.text('Sign batch #2'), findsNothing);
    expect(find.text('Next migration'), findsOneWidget);
    expect(find.text('3,000,020'), findsOneWidget);
  });

  testWidgets('waits when a signed proof height is still being projected', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'zcash_ironwood_migration_preparation_complete_seen_run-1': true,
    });
    addTearDown(() => SharedPreferences.setMockInitialValues({}));
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationReadyToMigratePhase,
          pendingTxCount: 0,
          signedChildPcztCount: 3,
        ),
        hardware: true,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          scannedHeight: 3_000_000,
          chainTipHeight: 3_000_000,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Prepare batch #1'), findsNothing);
    expect(find.text('Schedule pending'), findsOneWidget);
  });

  testWidgets('shows the real next block when notifications are disabled', (
    tester,
  ) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationBroadcastScheduledPhase,
          nextActionHeight: 3_000_020,
          nextActionPartIndex: 1,
        ),
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          scannedHeight: 3_000_000,
          chainTipHeight: 3_000_000,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.textContaining(
        'Notifications are disabled. Open Vizor after block 3000020',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('around Timing'), findsNothing);
  });

  testWidgets('shows one projected timing for prepared migration parts', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final parts = [
      for (var index = 0; index < 3; index++)
        rust_sync.MigrationPartStatus(
          partIndex: index,
          valueZatoshi: BigInt.from(412_000_000),
          state: rust_sync.MigrationPartState.preparing,
          scheduleStartHeight: 3_000_000,
          scheduledHeight: 3_000_020 + index * 20,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
    ];
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationBroadcastScheduledPhase,
          parts: parts,
          nextActionHeight: 3_000_020,
          nextActionPartIndex: 0,
        ),
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          scannedHeight: 3_000_000,
          chainTipHeight: 3_000_000,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('~25 minutes'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_ironwood_part_row_0')),
      findsNothing,
    );
  });

  testWidgets('keeps analyzed values in the aggregate migration total', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final parts = [
      rust_sync.MigrationPartStatus(
        partIndex: 0,
        scheduleOrder: 2,
        valueZatoshi: BigInt.from(100_000_000),
        state: rust_sync.MigrationPartState.scheduled,
        scheduledHeight: 3_000_020,
        confirmationCount: 0,
        confirmationTarget: 3,
      ),
      rust_sync.MigrationPartStatus(
        partIndex: 1,
        scheduleOrder: 0,
        valueZatoshi: BigInt.from(200_000_000),
        state: rust_sync.MigrationPartState.scheduled,
        scheduledHeight: 3_000_020,
        confirmationCount: 0,
        confirmationTarget: 3,
      ),
      rust_sync.MigrationPartStatus(
        partIndex: 2,
        scheduleOrder: 1,
        valueZatoshi: BigInt.from(300_000_000),
        state: rust_sync.MigrationPartState.scheduled,
        scheduledHeight: 3_000_040,
        confirmationCount: 0,
        confirmationTarget: 3,
      ),
    ];
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationBroadcastScheduledPhase,
          parts: parts,
          nextActionHeight: 3_000_020,
          nextActionPartIndex: 1,
        ),
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          scannedHeight: 3_000_000,
          chainTipHeight: 3_000_000,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('2 ZEC'), findsOneWidget);
    expect(find.text('6.00 ZEC'), findsOneWidget);
  });

  testWidgets('keeps an all-confirmed waiting run in progress', (tester) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationWaitingConfirmationsPhase,
          broadcastStatuses: const ['confirmed', 'confirmed', 'confirmed'],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Ironwood Migration'), findsOneWidget);
    expect(find.text('Migration complete'), findsNothing);
    expect(find.text('Finalizing migration'), findsOneWidget);
  });

  // Migration routes are flat top-level routes reached with `go`, so the
  // router stack usually holds a single page. Without a route-level handler a
  // system back press falls through the flow entirely.
  testWidgets('system back returns from how it works to the intro', (
    tester,
  ) async {
    await tester.pumpWidget(_app(step: MobileIronwoodMigrationStep.howItWorks));
    await tester.pumpAndSettle();
    expect(find.text('How Migration Works'), findsOneWidget);

    await _simulateSystemBack(tester);
    await tester.pumpAndSettle();

    expect(find.text('Zcash Network Update'), findsOneWidget);
    expect(find.text('How Migration Works'), findsNothing);
  });

  testWidgets('system back on the intro returns home', (tester) async {
    await tester.pumpWidget(_app(step: MobileIronwoodMigrationStep.intro));
    await tester.pumpAndSettle();
    expect(find.text('Zcash Network Update'), findsOneWidget);

    await _simulateSystemBack(tester);
    await tester.pumpAndSettle();

    expect(find.text('home route'), findsOneWidget);
  });

  testWidgets('system back on the fast review returns to the options', (
    tester,
  ) async {
    await tester.pumpWidget(_app(step: MobileIronwoodMigrationStep.fastReview));
    await tester.pumpAndSettle();

    await _simulateSystemBack(tester);
    await tester.pumpAndSettle();

    expect(find.text('Choose How to Migrate'), findsOneWidget);
  });

  testWidgets('system back is held while the migration options commit', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final authorizationCompleter =
        Completer<IronwoodMigrationNotificationAuthorizationStatus>();
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/options',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () =>
              authorizationCompleter.future,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
    );
    await tester.pump();

    final backScope = tester.widget<PopScope>(
      find.byKey(const ValueKey('mobile_ironwood_migration_back_scope')),
    );
    expect(backScope.canPop, isFalse);

    await _simulateSystemBack(tester);
    await tester.pump();

    expect(find.text('Choose How to Migrate'), findsOneWidget);
    expect(find.text('How Migration Works'), findsNothing);

    // Completing the gate here would route on to the start screen and leave
    // its preparation timer pending past teardown.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('system back is held while the private plan is preparing', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final planCompleter = Completer<rust_sync.OrchardMigrationPrivatePlan?>();
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/options',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
        ),
        privatePlanFuture: planCompleter.future,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final loadingFinder = find.byKey(
      const ValueKey('mobile_ironwood_migration_start_loading'),
    );
    expect(loadingFinder, findsOneWidget);

    await _simulateSystemBack(tester);
    await tester.pump();

    expect(loadingFinder, findsOneWidget);
    expect(find.text('Choose How to Migrate').hitTestable(), findsNothing);

    planCompleter.complete(_plan);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });

  testWidgets('system back on the migration status returns home', (
    tester,
  ) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: _status(phase: kIronwoodMigrationWaitingConfirmationsPhase),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Ironwood Migration'), findsOneWidget);

    await _simulateSystemBack(tester);
    await tester.pumpAndSettle();

    expect(find.text('home route'), findsOneWidget);
  });

  testWidgets('the migration status chevron leaves mid-advance', (
    tester,
  ) async {
    // The coordinator owns the advance and keeps running it off-screen, so
    // "preparing batch #n" is no reason to hold the user on this surface.
    _seenPreparationComplete();
    _useMobileViewport(tester);
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        migrationCoordinator: _AdvancingTestMigrationCoordinator.new,
        status: _status(
          phase: kIronwoodMigrationBroadcastingPhase,
          nextActionHeight: 3_000_020,
        ),
        syncState: _heightSyncState(3_000_000),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Ironwood Migration'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();

    expect(find.text('home route'), findsOneWidget);
    // The end-of-test verification runs before tear-downs, so release the
    // handle here rather than through `addTearDown`.
    semantics.dispose();
  });

  testWidgets('system back leaves the migration status mid-advance', (
    tester,
  ) async {
    _seenPreparationComplete();
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        migrationCoordinator: _AdvancingTestMigrationCoordinator.new,
        status: _status(
          phase: kIronwoodMigrationBroadcastingPhase,
          nextActionHeight: 3_000_020,
        ),
        syncState: _heightSyncState(3_000_000),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Ironwood Migration'), findsOneWidget);

    await _simulateSystemBack(tester);
    await tester.pumpAndSettle();

    expect(find.text('home route'), findsOneWidget);
  });

  testWidgets('a pushed migration status still pops instead of redirecting', (
    tester,
  ) async {
    _useMobileViewport(tester);
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/home',
        migrationService: _migrationService(),
        status: _status(phase: kIronwoodMigrationWaitingConfirmationsPhase),
      ),
    );
    await tester.pumpAndSettle();

    GoRouter.of(
      tester.element(find.text('home route')),
    ).push('/migration/private/status');
    await tester.pumpAndSettle();
    expect(find.text('Ironwood Migration'), findsOneWidget);

    // The iOS edge swipe is driven by the same `canPop`, so a pushed entry has
    // to keep reporting true.
    final backScope = tester.widget<PopScope>(
      find.byKey(const ValueKey('mobile_ironwood_migration_back_scope')),
    );
    expect(backScope.canPop, isTrue);

    await _simulateSystemBack(tester);
    await tester.pumpAndSettle();

    expect(find.text('home route'), findsOneWidget);
  });

  testWidgets('immediate migration confirms submission before home', (
    tester,
  ) async {
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/fast/review',
        migrationService: _migrationService(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_immediate_broadcast_button')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Migration submitted'), findsOneWidget);
    expect(find.text('142.22 ZEC is on its way to Ironwood.'), findsOneWidget);
    expect(find.text('home route'), findsNothing);
    expect(find.text('Review Migration Plan'), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_immediate_done_button')),
    );
    await tester.pumpAndSettle();

    expect(find.text('home route'), findsOneWidget);
  });

  testWidgets('Ledger Immediate migration asks an older app for an update', (
    tester,
  ) async {
    final discarded = <String>[];
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/options',
        hardware: true,
        hardwareSignerKind: HardwareSignerKind.ledger,
        migrationService: _migrationService(),
        extraOverrides: [
          ledgerImmediateMigrationServiceProvider.overrideWithValue(
            _ledgerImmediateMigrationService(
              signature: Future.value(const [
                LedgerVotingSignature(
                  pool: 0,
                  actionIndex: 0,
                  signature: _ledgerMigrationSignature,
                ),
              ]),
              firstSigningError: StateError(ledgerAppUpdateRequiredError),
              discardedRequests: discarded,
            ),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_immediate_broadcast_button')),
    );
    await tester.pumpAndSettle();

    expect(find.text(testL10n.ledgerAppUpdateRequiredTitle), findsOneWidget);
    expect(find.text(ledgerAppUpdateRequiredError), findsOneWidget);
    expect(discarded, ['ledger-immediate-request']);

    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('Migration submitted'), findsOneWidget);
  });

  testWidgets('Vault reviews a batch without suggesting Private migration', (
    tester,
  ) async {
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/options',
        hardware: true,
        hardwareSignerKind: HardwareSignerKind.vault,
        migrationService: _migrationService(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Review Migration Plan'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Back'), findsOneWidget);
    expect(
      find.textContaining('Consider choosing a Private Migration option.'),
      findsNothing,
    );
  });

  testWidgets('Ledger disables Private and completes Immediate migration', (
    tester,
  ) async {
    final signature = Completer<List<LedgerVotingSignature>>();
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/options',
        hardware: true,
        hardwareSignerKind: HardwareSignerKind.ledger,
        migrationService: _migrationService(),
        extraOverrides: [
          ledgerImmediateMigrationServiceProvider.overrideWithValue(
            _ledgerImmediateMigrationService(signature: signature.future),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Not available for Ledger accounts.'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Review Migration Plan'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Back'), findsOneWidget);
    expect(
      find.textContaining(
        'Private migration is not available for Ledger accounts.',
      ),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_immediate_broadcast_button')),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('mobile_ledger_immediate_migration_signing')),
      findsOneWidget,
    );
    signature.complete(const [
      LedgerVotingSignature(
        pool: 0,
        actionIndex: 0,
        signature: _ledgerMigrationSignature,
      ),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('Migration submitted'), findsOneWidget);
  });

  testWidgets('immediate migration keeps the broadcast result message', (
    tester,
  ) async {
    const warning =
        'Broadcast status is unknown. The transaction may already be on the '
        'network, so do not retry.';
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/fast/review',
        migrationService: _migrationService(
          onStartImmediate: (_) async => rust_sync.IronwoodMigrationResult(
            txids: 'txid',
            status: 'pending_broadcast',
            broadcastedCount: 0,
            totalCount: 1,
            message: warning,
            feeZatoshi: BigInt.from(60_000),
            migratedZatoshi: BigInt.from(14_222_940_000),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_immediate_broadcast_button')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Migration submitted'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_ironwood_immediate_submitted_notice')),
      findsOneWidget,
    );
    // Rust's English stays behind "Show details" under the localized copy.
    expect(
      find.text(testL10n.migrationMobileFastSubmittedUnconfirmed),
      findsOneWidget,
    );
    expect(find.textContaining(warning), findsNothing);
    await tester.tap(find.text(testL10n.commonShowDetails));
    await tester.pumpAndSettle();
    expect(find.text(warning), findsOneWidget);
  });

  testWidgets('immediate migration holds the review while broadcasting', (
    tester,
  ) async {
    final broadcast = Completer<rust_sync.IronwoodMigrationResult>();
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/fast/review',
        migrationService: _migrationService(
          onStartImmediate: (_) => broadcast.future,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_immediate_broadcast_button')),
    );
    await tester.pump();

    expect(find.text('Sending...'), findsOneWidget);
    expect(find.text('Continue anyway'), findsNothing);
    expect(
      tester
          .widget<AppButton>(
            find.widgetWithText(AppButton, 'Consider another option'),
          )
          .onPressed,
      isNull,
    );
    final backScope = tester.widget<PopScope>(
      find.byKey(const ValueKey('mobile_ironwood_migration_back_scope')),
    );
    expect(backScope.canPop, isFalse);

    await _simulateSystemBack(tester);
    await tester.pump();

    expect(find.text('Review Migration Plan'), findsOneWidget);
    expect(find.text('Choose How to Migrate'), findsNothing);

    broadcast.complete(_migrationResult());
    await tester.pumpAndSettle();

    expect(find.text('Migration submitted'), findsOneWidget);
  });

  testWidgets('the immediate review shows the estimated fee', (tester) async {
    await tester.pumpWidget(_app(step: MobileIronwoodMigrationStep.fastReview));
    await tester.pumpAndSettle();

    expect(find.text('Fees (estimate)'), findsOneWidget);
    expect(find.text('0.0006 ZEC'), findsOneWidget);
    expect(find.text('142.22 ZEC'), findsOneWidget);
  });

  testWidgets('a failed immediate plan is retryable on the review', (
    tester,
  ) async {
    var planCalls = 0;
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/fast/review',
        migrationService: _migrationService(),
        immediatePlanLoader: () {
          planCalls += 1;
          if (planCalls == 1) {
            return Future.error(StateError('Immediate plan unavailable.'));
          }
          return Future.value(_immediatePlan);
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(planCalls, 1);
    expect(find.text('Fees (estimate)'), findsOneWidget);
    expect(find.text('Calculating…'), findsNWidgets(2));
    final retryButton = find.byKey(
      const ValueKey('mobile_ironwood_immediate_retry_plan_button'),
    );
    expect(retryButton, findsOneWidget);

    await tester.tap(retryButton);
    await tester.pumpAndSettle();

    expect(planCalls, 2);
    expect(retryButton, findsNothing);
    expect(find.text('0.0006 ZEC'), findsOneWidget);
  });

  testWidgets('cancelling the combined Keystone request discards it', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final discarded = <String>[];
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/options',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
          onDiscardKeystoneRequest: (requestId) async =>
              discarded.add(requestId),
        ),
        hardware: true,
        privatePlan: _plan,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('Ready to sign'), findsOneWidget);

    await tester.tap(
      find.byKey(
        const ValueKey('mobile_ironwood_migration_start_cancel_button'),
      ),
    );
    await tester.pumpAndSettle();

    expect(discarded, ['denomination-request']);
    expect(find.text('Choose How to Migrate'), findsOneWidget);
  });

  testWidgets('continuing to Keystone signing keeps the prepared request', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final discarded = <String>[];
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/options',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
          onDiscardKeystoneRequest: (requestId) async =>
              discarded.add(requestId),
        ),
        hardware: true,
        privatePlan: _plan,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('Ready to sign'), findsOneWidget);

    await tester.tap(
      find.byKey(
        const ValueKey('mobile_ironwood_migration_start_continue_button'),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text(
        'keystone combined sign route:${_plan.scheduledTransfers.length}',
      ),
      findsOneWidget,
    );
    expect(discarded, isEmpty);
  });

  testWidgets('an unmounted Keystone-ready screen discards its request', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final discarded = <String>[];
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/options',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
          onDiscardKeystoneRequest: (requestId) async =>
              discarded.add(requestId),
        ),
        hardware: true,
        privatePlan: _plan,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('Ready to sign'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    expect(discarded, ['denomination-request']);
  });

  testWidgets('a screen torn down mid-preparation discards its request', (
    tester,
  ) async {
    _useMobileViewport(tester);
    final discarded = <String>[];
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/options',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async =>
              IronwoodMigrationNotificationAuthorizationStatus.authorized,
          onDiscardKeystoneRequest: (requestId) async =>
              discarded.add(requestId),
        ),
        hardware: true,
        privatePlan: _plan,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_ironwood_options_continue_button')),
    );
    await tester.pump();
    // Rust now holds the request, but the screen is torn down before its
    // minimum display window ends, so nothing has stored it for dispose.
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    expect(discarded, ['denomination-request']);
  });

  testWidgets('a just-denied notification prompt explains the next step', (
    tester,
  ) async {
    _useMobileViewport(tester);
    var authorization =
        IronwoodMigrationNotificationAuthorizationStatus.notDetermined;
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/notifications',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async => authorization,
          requestNotificationAuthorization: () async {
            authorization =
                IronwoodMigrationNotificationAuthorizationStatus.denied;
            return false;
          },
        ),
        privatePlan: _plan,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Notifications are still off.'), findsNothing);

    await tester.tap(find.text('Allow notifications'));
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Notifications are still off. Allow them from Settings, or continue '
        'without notifications.',
      ),
      findsOneWidget,
    );
    expect(find.text('Keep your migration on schedule'), findsOneWidget);
  });

  testWidgets('an allowed notification prompt shows no denial message', (
    tester,
  ) async {
    _useMobileViewport(tester);
    var authorization =
        IronwoodMigrationNotificationAuthorizationStatus.notDetermined;
    await tester.pumpWidget(
      _productionApp(
        initialLocation: '/migration/private/notifications',
        migrationService: _migrationService(
          ios: true,
          getNotificationAuthorizationStatus: () async => authorization,
          requestNotificationAuthorization: () async {
            authorization =
                IronwoodMigrationNotificationAuthorizationStatus.authorized;
            return true;
          },
        ),
        privatePlan: _plan,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Allow notifications'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Notifications are still off.'), findsNothing);
    expect(find.text('Preparing your migration'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });
  group('privacy mode', () {
    Override privacyMode(bool enabled) => privacyModeProvider.overrideWith(
      () => _TestPrivacyModeNotifier(enabled),
    );

    // A fresh ProviderScope keeps its first notifier, so unmount in between.
    Future<void> remount(WidgetTester tester, Widget harness) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(harness);
    }

    testWidgets('upgrade stop and moving the rest mask the amounts', (
      tester,
    ) async {
      final stopped = _status(
        phase: kIronwoodMigrationStoppedByUpgradePhase,
        activeRunId: null,
      );
      final cta = IronwoodHomeMigrationCtaState.stopped(
        network: 'main',
        accountUuid: 'account-1',
        status: stopped,
      );
      await tester.pumpWidget(
        _productionApp(
          initialLocation: '/migration/options',
          migrationService: _migrationService(),
          status: stopped,
          ctaBuilder: () => cta,
          extraOverrides: [
            ironwoodHomeMigrationPresentationProvider.overrideWithValue(cta),
            privacyMode(true),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(
          '•••••• ZEC is still in Orchard. Choose between more privacy over '
          'time or a faster migration.',
        ),
        findsOneWidget,
      );

      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.pumpAndSettle();
      expect(find.text('Still in Orchard'), findsOneWidget);
      expect(find.text('•••••• ZEC'), findsNWidgets(2));
      expect(find.textContaining('142.23'), findsNothing);
      expect(find.textContaining(RegExp(r'\d ZEC')), findsNothing);
      expect(find.bySemanticsLabel(RegExp(r'\d ZEC')), findsNothing);
      expect(find.textContaining('ZEC ZEC'), findsNothing);
    });

    testWidgets('intro masks the Orchard balance and updates in place', (
      tester,
    ) async {
      _useMobileViewport(tester);
      await tester.pumpWidget(_privacyIntroApp());
      await tester.pumpAndSettle();

      expect(find.text('142.23 ZEC'), findsNWidgets(2));
      expect(
        find.textContaining('Your 142.23 ZEC is currently in Orchard.'),
        findsOneWidget,
      );

      final container = ProviderScope.containerOf(
        tester.element(find.text('Zcash Network Update')),
      );
      await container.read(privacyModeProvider.notifier).set(true);
      await tester.pumpAndSettle();

      expect(find.textContaining('142.23'), findsNothing);
      expect(find.text('•••••• ZEC'), findsNWidgets(2));
      expect(
        find.textContaining('Your •••••• ZEC is currently in Orchard.'),
        findsOneWidget,
      );
      _expectNoDoubledDenomination();
    });

    testWidgets('fast review masks the amount and keeps the fee', (
      tester,
    ) async {
      _useMobileViewport(tester);
      Widget harness(bool enabled) => _productionApp(
        initialLocation: '/migration/fast/review',
        migrationService: _migrationService(),
        extraOverrides: [privacyMode(enabled)],
      );

      await tester.pumpWidget(harness(false));
      await tester.pumpAndSettle();
      expect(find.text('142.22 ZEC'), findsOneWidget);
      expect(
        find.textContaining('amount (142.22 ZEC) and timing'),
        findsOneWidget,
      );

      await remount(tester, harness(true));
      await tester.pumpAndSettle();
      expect(find.text('Amount'), findsOneWidget);
      expect(find.text('•••••• ZEC'), findsOneWidget);
      expect(find.text('0.0006 ZEC'), findsOneWidget);
      expect(
        find.textContaining('amount (•••••• ZEC) and timing'),
        findsOneWidget,
      );
      expect(find.textContaining('142.2'), findsNothing);
      _expectNoDoubledDenomination();
    });

    rust_sync.MigrationStatus resignStatus() => _status(
      phase: kIronwoodMigrationReadyToMigratePhase,
      parts: [
        rust_sync.MigrationPartStatus(
          partIndex: 0,
          valueZatoshi: BigInt.from(412_000_000),
          state: rust_sync.MigrationPartState.completed,
          txidHex: 'confirmed-tx',
          scheduledHeight: 2_999_900,
          confirmationCount: 3,
          confirmationTarget: 3,
        ),
        rust_sync.MigrationPartStatus(
          partIndex: 1,
          valueZatoshi: BigInt.from(412_000_000),
          state: rust_sync.MigrationPartState.needsInput,
          txidHex: 'expired-tx',
          scheduledHeight: 3_000_000,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
      ],
    );

    testWidgets('status masks dial, left to migrate and batch amounts', (
      tester,
    ) async {
      _useMobileViewport(tester);
      Widget harness(bool enabled) => _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: resignStatus(),
        hardware: true,
        extraOverrides: [privacyMode(enabled)],
      );

      await tester.pumpWidget(harness(false));
      await tester.pumpAndSettle();
      expect(find.text('4.12 ZEC (50%)'), findsOneWidget);

      await remount(tester, harness(true));
      await tester.pumpAndSettle();
      expect(find.text('Transactions needing signature'), findsOneWidget);
      expect(find.text('•••••• ZEC (50%)'), findsOneWidget);
      expect(find.text('Left to migrate'), findsOneWidget);
      expect(find.textContaining(RegExp(r'\d ZEC')), findsNothing);
      expect(find.bySemanticsLabel(RegExp(r'\d ZEC')), findsNothing);
      _expectNoDoubledDenomination();
    });

    testWidgets('completion headline masks the migrated total', (tester) async {
      _useMobileViewport(tester);
      Widget harness(bool enabled) => _productionApp(
        initialLocation: '/migration/complete',
        migrationService: _migrationService(),
        status: _status(
          phase: kIronwoodMigrationCompletePhase,
          targetValues: const [412_000_000],
        ),
        extraOverrides: [
          privacyMode(enabled),
          ironwoodMigrationCompletionStoreProvider.overrideWithValue(
            _RecordingCompletionStore(<String>[]),
          ),
          ironwoodMigrationCompletionProvider.overrideWith(
            (ref) => IronwoodMigrationCompletionState.visible(
              network: 'main',
              accountUuid: 'account-1',
              completionId: 'completion-1',
              transferredZatoshi: BigInt.from(412_000_000),
            ),
          ),
        ],
      );

      await tester.pumpWidget(harness(false));
      await tester.pumpAndSettle();
      expect(find.text('Your\n4.12 ZEC\nare on Ironwood!'), findsOneWidget);

      await remount(tester, harness(true));
      await tester.pumpAndSettle();
      expect(find.text('Your\n•••••• ZEC\nare on Ironwood!'), findsOneWidget);
      expect(find.textContaining('4.12'), findsNothing);
      _expectNoDoubledDenomination();
    });

    testWidgets('next migration and schedule mask amounts, keep percentages', (
      tester,
    ) async {
      _useMobileViewport(tester);
      final status = _status(
        phase: kIronwoodMigrationBroadcastScheduledPhase,
        targetValues: const [200_000_000, 400_000_000],
        estimatedCompletionHeight: 3_000_100,
        parts: [
          rust_sync.MigrationPartStatus(
            partIndex: 0,
            scheduleOrder: 0,
            valueZatoshi: BigInt.from(200_000_000),
            state: rust_sync.MigrationPartState.scheduled,
            scheduledHeight: 3_000_020,
            confirmationCount: 0,
            confirmationTarget: 3,
          ),
          rust_sync.MigrationPartStatus(
            partIndex: 1,
            scheduleOrder: 1,
            valueZatoshi: BigInt.from(400_000_000),
            state: rust_sync.MigrationPartState.scheduled,
            scheduledHeight: 3_000_080,
            confirmationCount: 0,
            confirmationTarget: 3,
          ),
        ],
      );
      Widget harness(bool enabled) => _productionApp(
        initialLocation: '/migration/private/status',
        migrationService: _migrationService(),
        status: status,
        syncState: _heightSyncState(3_000_000),
        extraOverrides: [privacyMode(enabled)],
      );

      await tester.pumpWidget(harness(false));
      await tester.pumpAndSettle();
      expect(find.text('2 ZEC'), findsOneWidget);
      expect(find.text('6.00 ZEC'), findsOneWidget);

      await remount(tester, harness(true));
      await tester.pumpAndSettle();
      expect(find.text('Next migration'), findsOneWidget);
      expect(find.text('3,000,020'), findsOneWidget);
      expect(find.text('•••••• ZEC'), findsNWidgets(2));
      expect(find.textContaining(RegExp(r'\d ZEC')), findsNothing);
      _expectNoDoubledDenomination();

      await tester.pump(const Duration(milliseconds: 800));
      final viewScheduleButton = find.descendant(
        of: find.byKey(const ValueKey('mobile_ironwood_view_schedule_button')),
        matching: find.byType(AppButton),
      );
      tester.widget<AppButton>(viewScheduleButton).onPressed?.call();
      await tester.pumpAndSettle();

      expect(find.text('Migration Schedule'), findsOneWidget);
      expect(find.text('1. •••••• ZEC 33.3%'), findsOneWidget);
      expect(find.text('2. •••••• ZEC 66.7%'), findsOneWidget);
      expect(find.text('Ironwood spendable'), findsOneWidget);
      expect(find.text('•••••• ZEC'), findsOneWidget);
      expect(find.textContaining(RegExp(r'\d ZEC')), findsNothing);
      _expectNoDoubledDenomination();
    });

    testWidgets('preparation schedule masks split and output amounts', (
      tester,
    ) async {
      _useMobileViewport(tester);
      final status = _status(
        phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
        preparationTransactions: [
          rust_sync.MigrationPreparationTransactionStatus(
            stageIndex: 0,
            approximateValueZatoshi: BigInt.from(600_020_000),
            round: 1,
            feeZatoshi: BigInt.from(20_000),
            plannedHeight: 3_000_010,
            projectedHeight: 3_000_010,
            projectedCompletionHeight: 3_000_020,
            outputs: [
              rust_sync.MigrationPreparationOutputStatus(
                valueZatoshi: BigInt.from(200_010_000),
                targetValueZatoshi: BigInt.from(200_000_000),
                kind: rust_sync.MigrationPreparationOutputKind.migration,
              ),
              rust_sync.MigrationPreparationOutputStatus(
                valueZatoshi: BigInt.from(400_000_000),
                kind: rust_sync.MigrationPreparationOutputKind.continuation,
                nextRound: 2,
              ),
            ],
            state:
                rust_sync.MigrationPreparationTransactionState.awaitingInputs,
            confirmationCount: 0,
            confirmationTarget: 3,
          ),
        ],
      );
      Widget harness(bool enabled) => _productionApp(
        initialLocation: '/migration/private/preparation-schedule',
        migrationService: _migrationService(),
        status: status,
        syncState: _heightSyncState(3_000_000),
        extraOverrides: [privacyMode(enabled)],
      );

      await tester.pumpWidget(harness(false));
      await tester.pumpAndSettle();
      expect(find.text('6.0002 ZEC 100%'), findsOneWidget);
      expect(find.text('2 ZEC'), findsOneWidget);
      expect(find.text('4 ZEC'), findsOneWidget);

      await remount(tester, harness(true));
      await tester.pumpAndSettle();
      expect(find.text('Split round 1'), findsOneWidget);
      expect(find.text('•••••• ZEC 100%'), findsOneWidget);
      expect(find.text('•••••• ZEC'), findsNWidgets(2));
      expect(find.text('Migration note'), findsOneWidget);
      expect(find.text('Round 2'), findsOneWidget);
      expect(find.textContaining(RegExp(r'\d ZEC')), findsNothing);
      _expectNoDoubledDenomination();
    });
  });
}

/// Delivers the platform's `popRoute` message, the same way Android's back
/// gesture and iOS's back affordances reach the framework.
Future<void> _simulateSystemBack(WidgetTester tester) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    SystemChannels.navigation.name,
    const JSONMethodCodec().encodeMethodCall(const MethodCall('popRoute')),
    (_) {},
  );
}

class _RecordingCompletionStore implements IronwoodMigrationCompletionStore {
  _RecordingCompletionStore(this.seen);

  final List<String> seen;

  @override
  Future<bool> isSeen({
    required String network,
    required String accountUuid,
    required String completionId,
  }) async => false;

  @override
  Future<void> markSeen({
    required String network,
    required String accountUuid,
    required String completionId,
  }) async {
    seen.add('$network:$accountUuid:$completionId');
  }
}

/// A connected Tor route, for surfaces that disclose what it does not cover.
class _TorRouteNetworkPrivacyNotifier extends NetworkPrivacyNotifier {
  @override
  NetworkPrivacyState build() => const NetworkPrivacyState(
    torEnabled: true,
    status: NetworkPrivacyConnectionStatus.connected,
  );
}

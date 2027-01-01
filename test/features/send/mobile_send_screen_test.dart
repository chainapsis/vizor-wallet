@Tags(['mobile'])
library;

import 'dart:async';
import '../../support/vault_ui_capture.dart';
import 'dart:ui' show CheckedState, ImageByteFormat;

import '../../figma_compare/figma_compare_font_loader.dart';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show RenderParagraph, RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    as frb;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:zcash_wallet/src/providers/privacy_mode_provider.dart';
import 'package:zcash_wallet/src/providers/quantum_safe_discovery_provider.dart'
    show KeystoneBonsaiKeysNeeded, quantumSafeWalletDbPathProvider;
import 'package:zcash_wallet/src/features/keystone/widgets/keystone_bonsai_keys_dialog.dart'
    show KeystoneKeyRequestButton;
import 'package:zcash_wallet/src/core/formatting/address_display.dart';
import 'package:zcash_wallet/src/core/layout/mobile/mobile_top_nav.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/formatting/zec_amount.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/navigation/external_action_guard_provider.dart';
import 'package:zcash_wallet/src/core/widgets/pool_badge.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/widgets/app_profile_picture.dart';
import 'package:zcash_wallet/src/core/widgets/comma_to_dot_input_formatter.dart';
import 'package:zcash_wallet/src/core/widgets/decimal_amount_input_formatter.dart';
import 'package:zcash_wallet/src/features/address_book/models/address_book_contact.dart';
import 'package:zcash_wallet/src/features/address_book/providers/address_book_provider.dart';
import 'package:zcash_wallet/src/features/address_scan/widgets/mobile_address_scan_view.dart'
    show MobileScanOutcome;
import 'package:zcash_wallet/src/features/migration/models/pool_crossing.dart';
import 'package:zcash_wallet/src/features/migration/providers/ironwood_migration_announcement_provider.dart';
import 'package:zcash_wallet/src/features/migration/providers/pool_migration_provider.dart';
import 'package:zcash_wallet/src/features/donation/donation_config.dart';
import 'package:zcash_wallet/src/features/send/models/send_prefill_args.dart';
import 'package:zcash_wallet/src/features/send/models/send_scan_result.dart';
import 'package:zcash_wallet/src/features/send/screens/mobile/mobile_send_scan_screen.dart';
import 'package:zcash_wallet/src/features/send/screens/mobile/mobile_send_screen.dart';
import 'package:zcash_wallet/src/features/send/services/note_consolidation_service.dart';
import 'package:zcash_wallet/src/features/send/services/payment_request_precheck.dart';
import 'package:zcash_wallet/src/features/send/services/recent_send_recipients.dart';
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';
import 'package:zcash_wallet/src/features/send/services/send_proving_key_warmup.dart';
import 'package:zcash_wallet/src/features/send/widgets/payment_request_host.dart';
import 'package:zcash_wallet/src/features/send/widgets/send_recipient_resolver.dart';
import 'package:zcash_wallet/src/providers/post_quantum_activation_provider.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/payment_request_flow_provider.dart';
import 'package:zcash_wallet/src/core/zcash/spendable_wait.dart';
import 'package:zcash_wallet/src/providers/spendable_wait_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/providers/zec_price_change_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/services/qr_scanner.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../fakes/fake_zec_market_data_cache.dart';

import '../../support/leading_decimal_input.dart';
import '../../support/pool_migration_harness.dart';
import '../../support/test_l10n.dart';

const _shieldedAddress =
    'u1testshieldedaddress00000000000000000000000000000000000000000000000';
const _transparentAddress = 't1transparentdestination0000000000000000000';
const _texAddress = 'tex1s2rt77ggv6q989lr49rkgzmh5slsksa9khdgte';
const _invalidAddress = 'not-an-address';
const _otherAccountAddress =
    'u1otheraccountaddress0000000000000000000000000000000000000000000000';
const _aliceContact = AddressBookContact(
  id: 'alice',
  label: 'Alice',
  network: AddressBookNetwork.zcash,
  address: _shieldedAddress,
  profilePictureId: 'pfp-01',
  createdAtMs: 1,
  updatedAtMs: 1,
);

/// A real address that this build cannot pay because it belongs to another
/// Zcash network — Rust reports it as not-valid plus `wrongNetwork`.
const _otherNetworkAddress =
    'utest1testnetshieldedaddress00000000000000000000000000000000000000';
const _saplingAddress =
    'zs1saplingaddress000000000000000000000000000000000000000000000000000';
const _otherShieldedAddress =
    'u1othershieldedaddress0000000000000000000000000000000000000000000000';

String? _lastValidateNetwork;
var _proposeSendSucceeds = false;
Completer<ProposalResult>? _proposeSendCompleter;
BigInt _proposalFeeZatoshi = BigInt.from(10000);
int _estimateSendMaxCalls = 0;
String? _lastEstimateSendMaxToAddress;
String? _lastEstimateSendMaxMemo;
String? _lastProposeToAddress;
String? _lastFeePool;
String? _lastMaxPool;
String? _lastProposalPool;
String? _lastProposeAccountUuid;
String? _lastProposeMemo;
_SendMaxEstimateBuilder? _sendMaxEstimateBuilder;

typedef _SendMaxEstimateBuilder =
    SendMaxEstimateResult Function({required String toAddress, String? memo});

/// Holds `discardProposal` open so a test can look at the busy-surface hold
/// while a cancelled send's proposal is still being released.
Completer<void>? _discardGate;
bool _discardFails = false;
int _discardCalls = 0;
int _proposeCalls = 0;
bool _nativeSyncRunning = false;
int _nativeBalanceReads = 0;

var _ledgerPq = false;
int _quotedCoins = 0;
String? _quotedCoinsAddress;

class _RustApiFake implements RustLibApi {
  @override
  Future<int> crateApiSyncEstimateLedgerPqCoins({
    required String dbPath,
    required String network,
    required String accountUuid,
    required String toAddress,
    required BigInt amountZatoshi,
  }) async {
    _quotedCoinsAddress = toAddress;
    return _quotedCoins;
  }

  @override
  bool crateApiSyncBonsaiHardwareEnabled() => _ledgerPq;

  @override
  bool crateApiLedgerLedgerBonsaiOwnsProposal({
    required BigInt proposalId,
    required String sendFlowId,
  }) => _ledgerPq;

  @override
  bool crateApiSyncIsSyncRunning() => _nativeSyncRunning;

  @override
  Future<void> crateApiSyncDiscardProposal({
    required BigInt proposalId,
    required String sendFlowId,
  }) async {
    _discardCalls++;
    final gate = _discardGate;
    if (gate != null) await gate.future;
    if (_discardFails) throw StateError('proposal release failed');
  }

  @override
  Future<AddressValidationResult> crateApiSyncValidateAddress({
    required String address,
    required String network,
  }) async {
    _lastValidateNetwork = network;
    if (address == _invalidAddress) {
      return const AddressValidationResult(
        isValid: false,
        addressType: '',
        wrongNetwork: false,
      );
    }
    if (address == _otherNetworkAddress) {
      return const AddressValidationResult(
        isValid: false,
        addressType: 'unified',
        wrongNetwork: true,
      );
    }
    if (address == _saplingAddress) {
      return const AddressValidationResult(
        isValid: true,
        addressType: 'sapling',
        wrongNetwork: false,
      );
    }
    if (address.startsWith('tex')) {
      return const AddressValidationResult(
        isValid: true,
        addressType: 'tex',
        wrongNetwork: false,
      );
    }
    if (address.startsWith('t1')) {
      return const AddressValidationResult(
        isValid: true,
        addressType: 'transparent',
        wrongNetwork: false,
        texAddress: _texAddress,
      );
    }
    return const AddressValidationResult(
      isValid: true,
      addressType: 'unified',
      wrongNetwork: false,
    );
  }

  @override
  Future<BigInt> crateApiSyncEstimateFee({
    required String dbPath,
    required String network,
    required String accountUuid,
    required String toAddress,
    required BigInt amountZatoshi,
    String? memo,
    String? fundingPool,
  }) async {
    _lastFeePool = fundingPool;
    // Real fee estimation crosses the FFI boundary and takes real time;
    // the timer keeps an in-flight validation window open so tests can
    // assert Continue stays blocked until the estimate lands.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    return BigInt.from(10000);
  }

  @override
  Future<SendMaxEstimateResult> crateApiSyncEstimateSendMax({
    required String dbPath,
    required String network,
    required String accountUuid,
    required String toAddress,
    String? memo,
    String? fundingPool,
  }) async {
    _estimateSendMaxCalls++;
    _lastMaxPool = fundingPool;
    _lastEstimateSendMaxToAddress = toAddress;
    _lastEstimateSendMaxMemo = memo;
    final builder = _sendMaxEstimateBuilder;
    if (builder != null) {
      return builder(toAddress: toAddress, memo: memo);
    }
    return SendMaxEstimateResult(
      amountZatoshi: BigInt.from(499990000),
      feeZatoshi: BigInt.from(10000),
      needsSaplingParams: false,
    );
  }

  @override
  Future<ProposalResult> crateApiSyncProposeSend({
    required String dbPath,
    required String network,
    required String accountUuid,
    required String sendFlowId,
    required String toAddress,
    required BigInt amountZatoshi,
    String? memo,
    String? fundingPool,
  }) async {
    _proposeCalls++;
    _lastProposeToAddress = toAddress;
    _lastProposalPool = fundingPool;
    _lastProposeAccountUuid = accountUuid;
    _lastProposeMemo = memo;
    final completer = _proposeSendCompleter;
    if (completer != null) return completer.future;
    if (!_proposeSendSucceeds) {
      throw StateError('proposal failed');
    }
    return ProposalResult(
      proposalId: BigInt.from(1),
      needsSaplingParams: false,
      feeZatoshi: _proposalFeeZatoshi,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeMarketDataSource implements ZecMarketDataSource {
  const _FakeMarketDataSource();

  @override
  Future<ZecMarketData?> fetchMarketData() async {
    return const ZecMarketData(usdPrice: 70);
  }
}

class _TestZecUsdPriceNotifier extends Notifier<double?> {
  @override
  double? build() => 70;

  void setPrice(double? price) {
    state = price;
  }
}

AppBootstrapState _bootstrap({
  String network = 'main',
  AccountState? accountState,
  bool privacyModeEnabled = false,
}) => AppBootstrapState(
  initialLocation: '/send',
  initialAccountState:
      accountState ??
      const AccountState(
        accounts: [AccountInfo(uuid: 'account-1', name: 'Account 1', order: 0)],
        activeAccountUuid: 'account-1',
        activeAddress: 'u1activeaddress',
      ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: network,
  rpcEndpointConfig: defaultRpcEndpointConfig(network),
  themeMode: ThemeMode.light,
  privacyModeEnabled: privacyModeEnabled,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

class _FakeSyncNotifier extends SyncNotifier {
  @override
  Future<SyncState> build() async => SyncState(
    accountUuid: 'account-1',
    hasAccountScopedData: true,
    spendableBalance: BigInt.from(500000000), // 5 ZEC
    totalBalance: BigInt.from(500000000),
  );

  @override
  Future<void> refreshAfterProposalRelease(String accountUuid) async {}
}

/// 9 ZEC, all in notes at old keys.
class _OldNotesSyncNotifier extends _FakeSyncNotifier {
  _OldNotesSyncNotifier({this.pending});

  final BigInt? pending;

  @override
  Future<SyncState> build() async => SyncState(
    ironwoodPendingBalance: pending,
    accountUuid: 'account-1',
    hasAccountScopedData: true,
    spendableBalance: BigInt.from(900000000),
    ironwoodBalance: BigInt.from(900000000),
    totalBalance: BigInt.from(900000000),
    oldKeys: OldKeysBalance(
      spendable: BigInt.from(900000000),
      pending: BigInt.zero,
      switched: false,
    ),
  );
}

class _FundingSyncNotifier extends _FakeSyncNotifier {
  final discoveryRequests = <bool>[];

  @override
  Future<SyncState> build() async {
    final initial = await super.build();
    return initial.copyWith(
      ironwoodBalance: initial.spendableBalance,
      displayIronwoodBalance: initial.spendableBalance,
    );
  }

  @override
  Future<T> runWithAuthoritativeSpendable<T>({
    required String accountUuid,
    required Future<T> Function() operation,
    bool quantumSafe = false,
    bool prepareHardwareKeys = false,
  }) {
    discoveryRequests.add(quantumSafe);
    if (quantumSafe) return operation();
    return super.runWithAuthoritativeSpendable(
      accountUuid: accountUuid,
      operation: operation,
    );
  }

  void keepOnlyDisplayedNotes() {
    state = AsyncData(
      state.requireValue.copyWith(
        spendableBalance: BigInt.zero,
        displaySpendableBalance: BigInt.from(500000000),
        displaySpendableFreshness: SpendableBalanceFreshness.lastCompletedSync,
      ),
    );
  }

  void setOldKeys(int zatoshi) {
    state = AsyncData(
      state.requireValue.copyWith(
        ironwoodBalance:
            state.requireValue.ironwoodBalance + BigInt.from(zatoshi),
        oldKeys: OldKeysBalance(
          spendable: BigInt.from(zatoshi),
          pending: BigInt.zero,
          switched: true,
        ),
      ),
    );
  }

  void setPqBalance(BigInt value) {
    state = AsyncData(
      state.requireValue.copyWith(
        quantumSafeBalance: value,
        hasQuantumSafeBalanceData: true,
      ),
    );
  }
}

class _CancelRecoverySyncNotifier extends _FakeSyncNotifier {
  Completer<void>? refreshGate;
  int refreshCalls = 0;
  bool refreshFails = false;

  void publishAccount(String accountUuid) {
    state = AsyncData(state.requireValue.copyWith(accountUuid: accountUuid));
  }

  void publishLockedBalance() {
    state = AsyncData(
      SyncState(
        accountUuid: 'account-1',
        hasAccountScopedData: true,
        spendableBalance: BigInt.zero,
        totalBalance: BigInt.from(500000000),
      ),
    );
  }

  @override
  Future<void> refreshAfterProposalRelease(String accountUuid) async {
    refreshCalls++;
    await refreshGate?.future;
    if (refreshFails) throw StateError('balance unavailable');
    if (ref.read(accountProvider).value?.activeAccountUuid != accountUuid) {
      return;
    }
    state = AsyncData(await build());
  }
}

class _SwitchableAccountNotifier extends AccountNotifier {
  void selectAccount(String accountUuid) {
    state = AsyncData(
      state.requireValue.copyWith(activeAccountUuid: accountUuid),
    );
  }
}

/// A sync notifier whose state can be pushed mid-test, so a test can force the
/// send screen to rebuild at a chosen moment — the everyday case in the real
/// app, where sync progress lands every scanned batch.
class _RebuildableSyncNotifier extends SyncNotifier {
  @override
  Future<SyncState> build() async => SyncState(
    accountUuid: 'account-1',
    hasAccountScopedData: true,
    spendableBalance: BigInt.from(500000000),
    totalBalance: BigInt.from(500000000),
  );

  void publishNewBalance() {
    state = AsyncData(
      SyncState(
        accountUuid: 'account-1',
        hasAccountScopedData: true,
        spendableBalance: BigInt.from(400000000),
        totalBalance: BigInt.from(400000000),
      ),
    );
  }
}

class _MigrationSyncNotifier extends SyncNotifier {
  @override
  Future<SyncState> build() async => SyncState(
    accountUuid: 'account-1',
    hasAccountScopedData: true,
    spendableBalance: BigInt.from(500000000),
    displaySpendableBalance: BigInt.from(500000000),
    ironwoodBalance: BigInt.from(100000000),
    totalBalance: BigInt.from(500000000),
  );
}

final _activeMigrationStatus = MigrationStatus(
  phase: 'broadcast_scheduled',
  activeRunId: 'run-1',
  targetValuesZatoshi: frb.Uint64List.fromList([100000000]),
  preparedNoteCount: 1,
  denominationConfirmationCount: 3,
  denominationConfirmationTarget: 3,
  denominationSplitCompletedCount: 1,
  denominationSplitTotalCount: 1,
  pendingTxCount: 1,
  broadcastedTxCount: 0,
  confirmedTxCount: 0,
  totalCount: 1,
  signedChildPcztCount: 1,
  pendingSplitStageCount: 0,
  canAbandon: false,
  signingBatchLimit: 50,
  scheduleMeanDelayBlocks: 144,
  scheduleMaxDelayBlocks: 576,
  scheduledBroadcasts: const [],
  parts: const [],
);

class _ControllableSnapshotSyncNotifier extends SyncNotifier {
  final _authoritative = Completer<void>();

  @override
  Future<SyncState> build() async => SyncState(
    accountUuid: 'account-1',
    hasAccountScopedData: true,
    isSyncing: true,
    percentage: 0.5,
    scannedHeight: 100,
    chainTipHeight: 101,
    spendableBalance: BigInt.zero,
    displaySpendableBalance: BigInt.from(500000000),
    displaySpendableFreshness: SpendableBalanceFreshness.lastCompletedSync,
    totalBalance: BigInt.from(500000000),
  );

  @override
  Future<void> waitForAuthoritativeSpendable({
    required String accountUuid,
    Duration timeout = const Duration(seconds: 30),
    bool requireScanComplete = false,
  }) => _authoritative.future;

  void completeSync({BigInt? spendableBalance}) {
    final completedSpendable = spendableBalance ?? BigInt.from(500000000);
    state = AsyncData(
      SyncState(
        accountUuid: 'account-1',
        hasAccountScopedData: true,
        isSyncComplete: true,
        percentage: 1,
        scannedHeight: 101,
        chainTipHeight: 101,
        spendableBalance: completedSpendable,
        totalBalance: completedSpendable,
      ),
    );
    if (!_authoritative.isCompleted) _authoritative.complete();
  }
}

/// Keeps the UI at its carried balance while the real spend gate reads native
/// readiness and balance. History publication is independent of that gate.
class _PendingHistorySyncNotifier extends SyncNotifier {
  _PendingHistorySyncNotifier({this.initiallyCarried = true})
    : super(walletDbPathResolver: () async => '/tmp/zcash-test');

  final bool initiallyCarried;

  SyncState _snapshot(bool carried) => SyncState(
    accountUuid: 'account-1',
    hasAccountScopedData: true,
    isSyncing: carried,
    isSyncComplete: !carried,
    percentage: carried ? 0.99 : 1,
    scannedHeight: 101,
    chainTipHeight: 101,
    spendableBalance: BigInt.from(500000000),
    displaySpendableBalance: BigInt.from(500000000),
    displaySpendableFreshness: carried
        ? SpendableBalanceFreshness.lastCompletedSync
        : SpendableBalanceFreshness.authoritative,
    totalBalance: BigInt.from(500000000),
  );

  @override
  Future<SyncState> build() async => _snapshot(initiallyCarried);

  SyncState get snapshot => state.requireValue;

  void beginRefresh() => state = AsyncData(_snapshot(true));

  @override
  Future<WalletBalance> readWalletBalance({
    required String dbPath,
    required String network,
    required String accountUuid,
  }) async {
    _nativeBalanceReads++;
    final amount = BigInt.from(550000000);
    return WalletBalance(
      availability: WalletBalanceAvailability.available,
      transparentAuthority: TransparentBalanceAuthority.current,
      transparentPrivate: false,
      transparent: BigInt.zero,
      sapling: BigInt.zero,
      orchard: amount,
      ironwood: BigInt.zero,
      transparentLocked: BigInt.zero,
      saplingLocked: BigInt.zero,
      orchardLocked: BigInt.zero,
      ironwoodLocked: BigInt.zero,
      transparentPending: BigInt.zero,
      saplingPending: BigInt.zero,
      orchardPending: BigInt.zero,
      ironwoodPending: BigInt.zero,
      changePendingConfirmation: BigInt.zero,
      pendingSpendable: const [],
      pendingSpendableTipHeight: 0,
      valuePendingSpendability: BigInt.zero,
      uneconomicValue: BigInt.zero,
      spendable: amount,
      locked: BigInt.zero,
      total: amount,
    );
  }
}

class _FakeAddressBookRepository implements AddressBookRepository {
  _FakeAddressBookRepository(this.contacts);

  final FutureOr<List<AddressBookContact>> contacts;

  @override
  Future<List<AddressBookContact>> loadContacts() async => [...await contacts];

  @override
  Future<void> saveContacts(List<AddressBookContact> contacts) async {}
}

class _TestPrivacy extends PrivacyModeNotifier {
  @override
  Future<void> set(bool hidden) async => state = hidden;
}

Widget _app({
  String network = 'main',
  bool privacyModeEnabled = false,
  _TestPrivacy? privacy,
  String? initialAddressType,
  bool initialMaxMode = false,
  String? initialFundingPool,
  bool refreshReviewFeeOnInit = false,
  bool? postQuantumActive,
  bool initialReview = false,
  bool useRouteSteps = false,
  SendFlowKind flowKind = SendFlowKind.send,
  ValueChanged<SendReviewArgs>? onStatusRoute,
  FutureOr<List<AddressBookContact>> contacts = const [],
  AccountState? accountState,
  Map<String, AccountInfo> ownAccounts = const {},
  List<SendRecentRecipient> recents = const [],
  Future<List<SendRecentRecipient>> Function()? loadRecents,
  EdgeInsets viewPadding = EdgeInsets.zero,
  double textScale = 1,
  MobileSendScanner? openScanner,
  String? initialRecipient,
  String? initialAmount,
  bool initialAmountReady = false,
  BigInt? initialFeeZatoshi,
  String? initialMemo,
  MobileSendAddressValidator? validateAddress,
  MobileSendFeeEstimator? estimateFee,
  SpendableWait? spendableWait,
  SyncNotifier Function()? syncNotifier,
  NotifierProvider<_TestZecUsdPriceNotifier, double?>? zecUsdPriceProvider,
  IronwoodHomeMigrationCtaState migrationCta =
      const IronwoodHomeMigrationCtaState.hidden(),
  void Function()? warmProvingKey,
  bool isPaymentRequest = false,
  String? paymentRequestLabel,
  BigInt? requestedAmountZatoshi,
  PaymentRequestPrecheck? precheck,
  ValueChanged<Object?>? onLedgerRoute,
  AppThemeData? theme,
  PoolMigrationOffer? keySwitch,
}) {
  final router = GoRouter(
    initialLocation: '/send',
    routes: [
      GoRoute(
        path: '/send',
        builder: (_, _) => MobileSendScreen(
          initialFundingPool: initialFundingPool,
          initialAddressType: initialAddressType,
          initialMaxMode: initialMaxMode,
          loadWalletDbPath: () async => '/tmp/zcash-test',
          openScanner:
              openScanner ?? (_, {required String networkName}) async => null,
          initialRecipient: initialRecipient,
          initialAmount: initialAmount,
          initialAmountReady: initialAmountReady,
          initialReview: initialReview,
          refreshReviewFeeOnInit: refreshReviewFeeOnInit,
          useRouteSteps: useRouteSteps,
          flowKind: flowKind,
          initialFeeZatoshi: initialFeeZatoshi,
          initialMemo: initialMemo,
          validateAddress: validateAddress,
          estimateFee: estimateFee,
          isPaymentRequest: isPaymentRequest,
          paymentRequestLabel: paymentRequestLabel,
          requestedAmountZatoshi: requestedAmountZatoshi,
        ),
      ),
      GoRoute(
        path: '/send/ledger-sign',
        builder: (_, state) {
          onLedgerRoute?.call(state.extra);
          return const SizedBox(key: ValueKey('mobile_send_ledger_sign_route'));
        },
      ),
      GoRoute(path: '/home', builder: (_, _) => const Text('home')),
      GoRoute(
        path: PoolCrossing.ironwoodToNewKeys.introRoute,
        builder: (_, _) => const Text('upgrade'),
      ),
      GoRoute(path: '/settings', builder: (_, _) => const Text('settings')),
      GoRoute(
        path: '/send/status',
        builder: (_, state) {
          onStatusRoute?.call(state.extra! as SendReviewArgs);
          return const Text('donation status');
        },
      ),
    ],
  );
  return ProviderScope(
    overrides: [
      if (privacy != null) privacyModeProvider.overrideWith(() => privacy),
      appBootstrapProvider.overrideWithValue(
        _bootstrap(
          network: network,
          accountState: accountState,
          privacyModeEnabled: privacyModeEnabled,
        ),
      ),
      quantumSafeWalletDbPathProvider.overrideWithValue(
        () async => "/tmp/zcash-test",
      ),
      sendProvingKeyWarmupProvider.overrideWithValue(warmProvingKey ?? () {}),
      if (postQuantumActive != null)
        postQuantumActiveProvider.overrideWithValue(postQuantumActive),
      if (spendableWait != null)
        spendableWaitProvider.overrideWith((ref, accountUuid) => spendableWait),
      syncProvider.overrideWith(syncNotifier ?? _FakeSyncNotifier.new),
      poolMigrationOfferProvider.overrideWith(
        (ref, crossing) =>
            crossing == PoolCrossing.ironwoodToNewKeys ? keySwitch : null,
      ),
      ironwoodHomeMigrationPresentationProvider.overrideWithValue(migrationCta),
      zecMarketDataSourceProvider.overrideWithValue(
        const _FakeMarketDataSource(),
      ),
      zecMarketDataCacheProvider.overrideWithValue(FakeZecMarketDataCache()),
      if (zecUsdPriceProvider != null)
        zecLiveUsdUnitPriceProvider.overrideWith(
          (ref) => ref.watch(zecUsdPriceProvider),
        ),
      addressBookRepositoryProvider.overrideWithValue(
        _FakeAddressBookRepository(contacts),
      ),
      ownAccountAddressesProvider.overrideWith((ref) async => ownAccounts),
      recentSendRecipientsProvider.overrideWith(
        (ref, accountUuid) => loadRecents?.call() ?? Future.value(recents),
      ),
      if (precheck != null)
        paymentRequestPrecheckProvider.overrideWithValue(precheck),
    ],
    child: MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: router,
      builder: (context, c) {
        final mediaQuery = MediaQuery.of(context).copyWith(
          padding: viewPadding,
          viewPadding: viewPadding,
          textScaler: TextScaler.linear(textScale),
        );
        return AppTheme(
          data: theme ?? AppThemeData.light,
          child: MediaQuery(
            data: mediaQuery,
            // The scanner can hand back a payment request, which is answered
            // on the app-level card rather than in the composer.
            child: PaymentRequestHost(router: router, child: c!),
          ),
        );
      },
    ),
  );
}

Widget _amountStepWithPriceLoadingApp({
  bool privacyModeEnabled = false,
  SpendableWait? spendableWait,
}) {
  return ProviderScope(
    overrides: [
      if (spendableWait != null)
        spendableWaitProvider.overrideWith((ref, accountUuid) => spendableWait),
      appBootstrapProvider.overrideWithValue(
        _bootstrap(privacyModeEnabled: privacyModeEnabled),
      ),
      sendProvingKeyWarmupProvider.overrideWithValue(() {}),
      syncProvider.overrideWith(_FakeSyncNotifier.new),
      zecLiveUsdUnitPriceProvider.overrideWithValue(null),
      addressBookRepositoryProvider.overrideWithValue(
        _FakeAddressBookRepository(const []),
      ),
      ownAccountAddressesProvider.overrideWith((ref) async => const {}),
      recentSendRecipientsProvider.overrideWith(
        (ref, accountUuid) async => const [],
      ),
    ],
    child: MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      home: AppTheme(
        data: AppThemeData.light,
        child: MobileSendScreen(
          loadWalletDbPath: () async => '/tmp/zcash-test',
          initialAmountStep: true,
          initialRecipient: _shieldedAddress,
          initialAddressType: 'unified',
        ),
      ),
    ),
  );
}

Widget _reviewApp({
  required SyncNotifier syncNotifier,
  required MobileSendFeeEstimator estimateFee,
  NoteConsolidationService? consolidationService,
  bool initialMaxMode = false,
  bool refreshReviewFeeOnInit = true,
  String initialAmount = '1.5',
  BigInt? initialFeeZatoshi,
  bool isPaymentRequest = false,
  String? paymentRequestLabel,
  BigInt? requestedAmountZatoshi,
  List<AddressBookContact> contacts = const [],
}) {
  return ProviderScope(
    overrides: [
      if (consolidationService != null)
        noteConsolidationServiceProvider.overrideWithValue(
          consolidationService,
        ),
      appBootstrapProvider.overrideWithValue(_bootstrap()),
      sendProvingKeyWarmupProvider.overrideWithValue(() {}),
      syncProvider.overrideWith(() => syncNotifier),
      zecMarketDataSourceProvider.overrideWithValue(
        const _FakeMarketDataSource(),
      ),
      zecMarketDataCacheProvider.overrideWithValue(FakeZecMarketDataCache()),
      addressBookRepositoryProvider.overrideWithValue(
        _FakeAddressBookRepository(contacts),
      ),
      ownAccountAddressesProvider.overrideWith((ref) async => const {}),
      recentSendRecipientsProvider.overrideWith(
        (ref, accountUuid) async => const [],
      ),
    ],
    child: MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      home: AppTheme(
        data: AppThemeData.light,
        child: MobileSendScreen(
          loadWalletDbPath: () async => '/tmp/zcash-test',
          initialReview: true,
          initialAmountReady: true,
          initialRecipient: _shieldedAddress,
          initialAddressType: 'unified',
          initialAmount: initialAmount,
          initialFeeZatoshi: initialFeeZatoshi,
          initialMaxMode: initialMaxMode,
          refreshReviewFeeOnInit: refreshReviewFeeOnInit,
          estimateFee: estimateFee,
          isPaymentRequest: isPaymentRequest,
          paymentRequestLabel: paymentRequestLabel,
          requestedAmountZatoshi: requestedAmountZatoshi,
        ),
      ),
    ),
  );
}

/// The real mobile send flow: `/send` pushed from home, with `/send/amount`
/// and `/send/review` as pushed pages.
///
/// Pass `initialLocation: '/send'` plus a prefill to model a `zcash:` payment
/// URI instead: `lib/app.dart` hands those to `router.go('/send', extra:
/// SendPrefillArgs)`, so `/send` becomes the entire stack and there is nothing
/// under it to pop.
Widget _sendFlowRouterApp({
  FutureOr<List<AddressBookContact>> contacts = const [],
  FutureOr<Map<String, AccountInfo>> ownAccounts = const {},
  AccountNotifier Function()? accountNotifier,
  SyncNotifier Function()? syncNotifier,
  NoteConsolidationService? consolidationService,
  Future<SendBroadcastOutcome> Function(LedgerBroadcastArgs)? broadcast,
  MobileSendFeeEstimator? estimateFee,
  String? initialMemo,
  bool preserveInitialMemoWhitespace = false,
  String initialLocation = '/home',
  String? initialRecipient,
  String? initialFundingPool,
  String? initialAmount,
  MobileSendAddressValidator? validateAddress,
  bool isPaymentRequest = false,
  String? paymentRequestLabel,
  BigInt? requestedAmountZatoshi,
  AccountState? accountState,

  /// Stands in for the `extra` a `go('/send/review', ...)` carries when the
  /// router starts on `/send/review` — the payment-request card's Review, which
  /// makes the review the whole stack.
  MobileSendReviewDraftArgs? initialReviewDraft,
}) {
  final router = GoRouter(
    initialLocation: initialLocation,
    routes: [
      GoRoute(
        path: '/home',
        builder: (context, _) => TextButton(
          key: const ValueKey('mobile_send_open_from_home'),
          onPressed: () => context.push('/send'),
          child: const Text('home'),
        ),
      ),
      GoRoute(
        path: '/send',
        builder: (_, _) => MobileSendScreen(
          useRouteSteps: true,
          loadWalletDbPath: () async => '/tmp/zcash-test',
          openScanner: (_, {required String networkName}) async => null,
          initialRecipient: initialRecipient,
          initialFundingPool: initialFundingPool,
          initialAmountStep: isPaymentRequest,
          initialAmount: initialAmount,
          initialMemo: initialMemo,
          preserveInitialMemoWhitespace: preserveInitialMemoWhitespace,
          validateAddress: validateAddress,
          estimateFee: estimateFee,
          isPaymentRequest: isPaymentRequest,
          paymentRequestLabel: paymentRequestLabel,
          requestedAmountZatoshi: requestedAmountZatoshi,
        ),
      ),
      // Mirrors MobileSendAmountScreen in mobile_routes.dart, plus the test
      // seams that screen does not expose.
      GoRoute(
        path: '/send/amount',
        builder: (_, state) {
          final args = state.extra! as MobileSendAmountArgs;
          return MobileSendScreen(
            useRouteSteps: true,
            initialAmountStep: true,
            hasRecipientRouteBelow: true,
            initialSendFlowId: args.sendFlowId,
            initialRecipient: args.recipient,
            initialFundingPool: args.fundingPool,
            initialAddressType: args.addressType,
            initialTexAddress: args.texAddress,
            initialRequiresTransparentInputs: args.requiresTransparentInputs,
            initialAmount: args.amountText,
            initialFiatAmount: args.fiatAmountText,
            initialAmountInputMode: args.amountInputMode,
            initialMemo: args.memo,
            preserveInitialMemoWhitespace: args.preserveMemoWhitespace,
            initialContactLabel: args.contactLabel,
            initialContactPictureId: args.contactPictureId,
            isPaymentRequest: args.isPaymentRequest,
            paymentRequestLabel: args.requestedBy,
            requestedAmountZatoshi: args.requestedAmountZatoshi,
            onAmountEdited: args.onAmountEdited,
            onMemoEdited: args.onMemoEdited,
            loadWalletDbPath: () async => '/tmp/zcash-test',
            openScanner: (_, {required String networkName}) async => null,
            validateAddress: validateAddress,
            estimateFee: estimateFee,
          );
        },
      ),
      GoRoute(
        path: '/send/review',
        builder: (_, state) {
          final args =
              (state.extra ?? initialReviewDraft)! as MobileSendReviewDraftArgs;
          return MobileSendScreen(
            useRouteSteps: true,
            initialReview: true,
            initialAmountReady: true,
            initialSendFlowId: args.sendFlowId,
            initialRecipient: args.recipient,
            initialFundingPool: args.fundingPool,
            initialAddressType: args.addressType,
            initialTexAddress: args.texAddress,
            initialRequiresTransparentInputs: args.requiresTransparentInputs,
            initialAmount: args.amountText,
            initialFeeZatoshi: args.feeZatoshi,
            refreshReviewFeeOnInit: true,
            initialMaxMode: args.isMaxMode,
            initialMemo: args.memo,
            preserveInitialMemoWhitespace: args.preserveMemoWhitespace,
            initialContactLabel: args.contactLabel,
            initialContactPictureId: args.contactPictureId,
            isPaymentRequest: args.isPaymentRequest,
            paymentRequestLabel: args.requestedBy,
            requestedAmountZatoshi: args.requestedAmountZatoshi,
            onMemoEdited: args.onMemoEdited,
            loadWalletDbPath: () async => '/tmp/zcash-test',
            openScanner: (_, {required String networkName}) async => null,
            estimateFee: estimateFee,
          );
        },
      ),
      GoRoute(
        path: '/send/status',
        builder: (context, _) => TextButton(
          key: const ValueKey('mobile_send_status_pop'),
          onPressed: context.canPop()
              ? () =>
                    context.pop(_ledgerPq ? LedgerReviewReturn.cancelled : null)
              : null,
          child: Text(
            context.canPop() ? 'status can pop' : 'status cannot pop',
          ),
        ),
      ),
      // Stands in for MobileKeystoneSignScreen: the send screen awaits this
      // route's result, so what matters here is only that it is pushed and
      // that the test decides when — and with what — it pops.
      GoRoute(
        path: '/send/keystone-sign',
        builder: (context, _) => TextButton(
          key: const ValueKey('mobile_send_keystone_cancel'),
          onPressed: () => context.pop(),
          child: const Text('keystone sign'),
        ),
      ),
      GoRoute(
        path: '/send/ledger-sign',
        builder: (context, state) => broadcast != null
            ? TextButton(
                key: const ValueKey('sign_consolidation'),
                onPressed: () => context.pop(
                  LedgerBroadcastArgs(
                    reviewArgs: state.extra! as SendReviewArgs,
                    operationId: 'ledger-consolidation',
                  ),
                ),
                child: const Text('Sign'),
              )
            : TextButton(
                key: const ValueKey('mobile_send_ledger_cancel'),
                onPressed: () => context.pop(),
                child: const Text('ledger sign'),
              ),
      ),
    ],
  );
  return ProviderScope(
    overrides: [
      if (consolidationService != null)
        noteConsolidationServiceProvider.overrideWithValue(
          consolidationService,
        ),
      if (broadcast != null)
        consolidationBroadcastProvider.overrideWithValue(
          ({
            required ref,
            required l10n,
            required args,
            keystone,
            ledger,
            required confirmSaplingParamsDownload,
            shouldAbort,
          }) => broadcast(ledger!),
        ),
      if (initialFundingPool == 'quantum_safe_only')
        postQuantumActiveProvider.overrideWithValue(true),
      if (accountNotifier != null)
        accountProvider.overrideWith(accountNotifier),
      appBootstrapProvider.overrideWithValue(
        _bootstrap(accountState: accountState),
      ),
      sendProvingKeyWarmupProvider.overrideWithValue(() {}),
      syncProvider.overrideWith(syncNotifier ?? _FakeSyncNotifier.new),
      zecMarketDataSourceProvider.overrideWithValue(
        const _FakeMarketDataSource(),
      ),
      zecMarketDataCacheProvider.overrideWithValue(FakeZecMarketDataCache()),
      addressBookRepositoryProvider.overrideWithValue(
        _FakeAddressBookRepository(contacts),
      ),
      ownAccountAddressesProvider.overrideWith((ref) async => ownAccounts),
      recentSendRecipientsProvider.overrideWith(
        (ref, accountUuid) async => const [],
      ),
    ],
    child: MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: router,
      builder: (context, c) => AppTheme(data: AppThemeData.light, child: c!),
    ),
  );
}

Future<void> _enterAddress(WidgetTester tester, String address) async {
  await tester.enterText(
    find.descendant(
      of: find.byKey(const ValueKey('mobile_send_address_field')),
      matching: find.byType(EditableText),
    ),
    address,
  );
  await tester.pumpAndSettle();
}

Future<void> _enterAmount(WidgetTester tester, String amount) async {
  await tester.enterText(
    find.byKey(const ValueKey('mobile_send_amount_input')),
    amount,
  );
  await tester.pumpAndSettle();
}

Future<void> _toAmountStep(WidgetTester tester, String address) async {
  await _enterAddress(tester, address);
  await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
  await tester.pumpAndSettle();
}

Future<void> _toReviewStep(
  WidgetTester tester, {
  String address = _shieldedAddress,
  String amount = '1.5',
}) async {
  await _toAmountStep(tester, address);
  await _enterAmount(tester, amount);
  await tester.tap(find.byKey(const ValueKey('mobile_send_review_button')));
  await tester.pumpAndSettle();
}

bool _sendRouteCanPop(WidgetTester tester) {
  final popScope = tester.widget<PopScope<void>>(find.byType(PopScope<void>));
  return popScope.canPop;
}

BoxDecoration _fieldDecoration(WidgetTester tester, Finder fieldFinder) {
  final containers = tester.widgetList<Container>(
    find.descendant(of: fieldFinder, matching: find.byType(Container)),
  );
  return containers
      .map((container) => container.decoration)
      .whereType<BoxDecoration>()
      .firstWhere(
        (decoration) =>
            decoration.borderRadius ==
            BorderRadius.circular(AppInputSizing.radius),
      );
}

ShapeDecoration _continueButtonDecoration(WidgetTester tester) {
  final containers = tester.widgetList<AnimatedContainer>(
    find.descendant(
      of: find.byKey(const ValueKey('mobile_send_continue')),
      matching: find.byType(AnimatedContainer),
    ),
  );
  return containers
      .map((container) => container.decoration)
      .whereType<ShapeDecoration>()
      .firstWhere((decoration) => decoration.shape is StadiumBorder);
}

void main() {
  setUpAll(() {
    RustLib.initMock(api: _RustApiFake());
  });
  tearDownAll(RustLib.dispose);

  setUp(() {
    _discardGate = null;
    _discardFails = false;
    _discardCalls = 0;
    _proposeCalls = 0;
    _nativeSyncRunning = false;
    _nativeBalanceReads = 0;
    _proposeSendSucceeds = false;
    _ledgerPq = false;
    _quotedCoinsAddress = null;
    _proposeSendCompleter = null;
    _proposalFeeZatoshi = BigInt.from(10000);
    _estimateSendMaxCalls = 0;
    _lastEstimateSendMaxToAddress = null;
    _lastEstimateSendMaxMemo = null;
    _lastProposeToAddress = null;
    _lastFeePool = null;
    _lastMaxPool = null;
    _lastProposalPool = null;
    _lastProposeAccountUuid = null;
    _lastProposeMemo = null;
    _sendMaxEstimateBuilder = null;
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.views.first
      ..physicalSize = const Size(520, 1100)
      ..devicePixelRatio = 1.0;
  });

  testWidgets('Ordinary Send never offers public inputs', (tester) async {
    final sync = _FundingSyncNotifier();
    await tester.pumpWidget(
      _app(postQuantumActive: true, syncNotifier: () => sync),
    );
    await tester.pumpAndSettle();
    await _enterAddress(tester, _shieldedAddress);
    final selector = find.byKey(const ValueKey('send_funding_pool'));
    expect(selector, findsNothing);
    sync.setPqBalance(BigInt.from(100000000));
    await tester.pumpAndSettle();
    expect(selector, findsNothing);
    sync.setPqBalance(BigInt.zero);
    await tester.pumpAndSettle();
    expect(selector, findsNothing);
    sync.setPqBalance(BigInt.from(100000000));
    await tester.pumpAndSettle();
    expect(selector, findsNothing);
    sync.keepOnlyDisplayedNotes();
    await tester.pumpAndSettle();
    expect(selector, findsNothing);
  });

  testWidgets(
    'editing a vault request with a memo stays on the recipient step',
    (tester) async {
      await tester.pumpWidget(
        _app(
          initialFundingPool: 'quantum_safe_only',
          initialRecipient: _shieldedAddress,
          initialAmount: '1',
          isPaymentRequest: true,
          initialMemo: 'invoice',
          postQuantumActive: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Messages aren’t supported for this post-quantum transfer.'),
        findsOneWidget,
      );
      expect(_lastProposalPool, isNull);
    },
  );

  for (final max in [false, true]) {
    testWidgets(
      'Ironwood review quotes skip PQ discovery until confirm (Max: $max)',
      (tester) async {
        _proposeSendSucceeds = true;
        final sync = _FundingSyncNotifier();
        await tester.pumpWidget(
          _app(
            initialRecipient: 'pq-test',
            initialAddressType: 'quantum_safe',
            initialAmount: '4.9999',
            initialReview: true,
            refreshReviewFeeOnInit: true,
            initialMaxMode: max,
            initialFeeZatoshi: BigInt.from(10000),
            postQuantumActive: true,
            syncNotifier: () => sync,
          ),
        );
        await tester.pumpAndSettle();
        expect(max ? _lastMaxPool : _lastFeePool, 'ironwood');
        expect(sync.discoveryRequests, isNotEmpty);
        expect(sync.discoveryRequests, everyElement(isFalse));
        sync.discoveryRequests.clear();
        await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
        await tester.pumpAndSettle();
        expect(_lastProposalPool, 'ironwood');
        expect(sync.discoveryRequests, [true]);
      },
    );
  }

  testWidgets(
    'explicit legacy deposit keeps its own source through Max and confirmation',
    (tester) async {
      _proposeSendSucceeds = true;
      await tester.pumpWidget(
        _app(
          initialFundingPool: 'transparent',
          initialRecipient: 'pq-test',
          initialAddressType: 'quantum_safe',
          initialAmount: '4.9999',
          initialReview: true,
          refreshReviewFeeOnInit: true,
          initialMaxMode: true,
          initialFeeZatoshi: BigInt.from(10000),
          flowKind: SendFlowKind.quantumSafeMoveIn,
          postQuantumActive: true,
          syncNotifier: _FundingSyncNotifier.new,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Transparent'), findsOneWidget);
      expect(_lastMaxPool, 'transparent');
      await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
      await tester.pumpAndSettle();
      expect(_lastProposalPool, 'transparent');
    },
  );

  for (final (count, optIn) in [(0, false), (6, false), (6, true)]) {
    testWidgets(
      'Ledger Vault review estimates only selected PQ inputs ($count, opt-in=$optIn)',
      (tester) async {
        _ledgerPq = true;
        _proposeSendSucceeds = true;
        SendReviewArgs? submitted;
        _quotedCoins = count;
        final sync = _FundingSyncNotifier();

        await tester.pumpWidget(
          _app(
            network: 'test',
            onStatusRoute: (args) => submitted = args,
            initialFundingPool: 'quantum_safe_only',
            initialRecipient: _transparentAddress,
            postQuantumActive: true,
            syncNotifier: () => sync,
            accountState: const AccountState(
              accounts: [
                AccountInfo(
                  uuid: 'account-1',
                  name: 'Ledger',
                  order: 0,
                  isHardware: true,
                  hardwareSignerKind: HardwareSignerKind.ledger,
                ),
              ],
              activeAccountUuid: 'account-1',
            ),
          ),
        );
        await tester.pumpAndSettle();
        sync.setPqBalance(BigInt.from(300000000));
        await tester.pumpAndSettle();
        // The testnet price placeholder animates while entering the amount.
        Future<void> advance() async {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 600));
          await tester.pump();
        }

        if (optIn) {
          await tester.tap(
            find.byKey(const ValueKey('send_transparent_inputs_checkbox')),
          );
          await tester.pumpAndSettle();
        }
        await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
        await advance();
        await tester.enterText(
          find.byKey(const ValueKey('mobile_send_amount_input')),
          '1',
        );
        await advance();
        await tester.tap(
          find.byKey(const ValueKey('mobile_send_review_button')),
        );
        await advance();
        expect(_confirmButton(tester).onPressed, isNotNull);
        expect(
          find.text('Signing time'),
          count > 0 ? findsOneWidget : findsNothing,
        );
        expect(
          find.text('About 66 s'),
          count > 0 ? findsOneWidget : findsNothing,
        );
        final target = optIn ? _texAddress : _transparentAddress;
        expect(_quotedCoinsAddress, target);
        expect(_proposeCalls, 0);
        await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
        await tester.pumpAndSettle();
        expect(_proposeCalls, 1);
        expect(_lastProposeToAddress, target);
        expect(submitted?.fromVault, isTrue);
        expect(submitted?.vaultTex, optIn);
        expect(submitted?.usesTexFlow, isFalse);
      },
    );
  }
  for (final optIn in [false, true]) {
    testWidgets('Vault Send keeps PQ inputs (Withdraw and send=$optIn)', (
      tester,
    ) async {
      _proposeSendSucceeds = true;
      final sync = _FundingSyncNotifier();
      SendReviewArgs? submitted;
      await tester.pumpWidget(
        _app(
          initialFundingPool: 'quantum_safe_only',
          initialRecipient: _transparentAddress,
          postQuantumActive: true,
          syncNotifier: () => sync,
          onStatusRoute: (args) => submitted = args,
        ),
      );
      await tester.pumpAndSettle();
      sync.setPqBalance(BigInt.from(300000000));
      await tester.pumpAndSettle();
      final option = find.byKey(
        const ValueKey('send_transparent_inputs_checkbox'),
      );
      expect(find.text(testL10n.sendTransparentInputsWithdraw), findsOneWidget);
      expect(
        tester.getSemantics(option).label,
        testL10n.sendTransparentInputsWithdraw,
      );
      expect(
        tester.getSemantics(option).flagsCollection.isChecked,
        CheckedState.isFalse,
      );
      if (optIn) {
        await tester.tap(option);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
      await tester.pumpAndSettle();
      await _enterAmount(tester, '1');
      expect(_lastFeePool, 'quantum_safe_only');
      await tester.tap(find.byKey(const ValueKey('mobile_send_review_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
      await tester.pumpAndSettle();
      expect(_lastProposalPool, 'quantum_safe_only');
      expect(sync.discoveryRequests, everyElement(isTrue));
      expect(_lastProposeToAddress, optIn ? _texAddress : _transparentAddress);
      expect(submitted?.address, _transparentAddress);
      expect(submitted?.fromVault, isTrue);
      expect(submitted?.vaultTex, optIn);
      expect(submitted?.usesTexFlow, isFalse);
    });
  }

  testWidgets(
    'transparent input selection belongs to recipient entry and reaches proposal',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        _proposeSendSucceeds = true;
        SendReviewArgs? submitted;
        await tester.pumpWidget(
          _app(
            initialRecipient: _transparentAddress,
            onStatusRoute: (args) => submitted = args,
          ),
        );
        await tester.pumpAndSettle();
        final option = find.byKey(
          const ValueKey('send_transparent_inputs_checkbox'),
        );
        expect(
          tester.getSemantics(option).flagsCollection.isChecked,
          CheckedState.isFalse,
        );
        await tester.tap(option);
        await tester.pumpAndSettle();
        // The scanner/list starts below the full option group after it grows.
        expect(
          tester
              .getTopLeft(find.byKey(const ValueKey('mobile_send_scan_row')))
              .dy,
          greaterThanOrEqualTo(
            tester
                .getBottomLeft(
                  find.byKey(const ValueKey('mobile_send_address_field_group')),
                )
                .dy,
          ),
        );
        await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
        await tester.pumpAndSettle();
        expect(option, findsNothing);
        expect(
          find.byKey(const ValueKey('send_transparent_inputs_summary')),
          findsNothing,
        );
        await tester.tap(find.byKey(const ValueKey('mobile_send_max_button')));
        await tester.pumpAndSettle();
        expect(_lastEstimateSendMaxToAddress, _texAddress);
        await tester.tap(
          find.byKey(const ValueKey('mobile_send_change_recipient')),
        );
        await tester.pumpAndSettle();
        expect(
          tester.getSemantics(option).flagsCollection.isChecked,
          CheckedState.isTrue,
        );
        await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
        await tester.pumpAndSettle();
        await _enterAmount(tester, '1');
        await tester.tap(
          find.byKey(const ValueKey('mobile_send_review_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
        await tester.pumpAndSettle();
        expect(_lastProposeToAddress, _texAddress);
        expect(_lastProposalPool, 'shielded_only');
        expect(submitted?.address, _transparentAddress);
        expect(submitted?.requiresTransparentInputs, isTrue);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'Vault opt-in survives back from review and resets for a new recipient',
    (tester) async {
      final sync = _FundingSyncNotifier();
      await tester.pumpWidget(
        _sendFlowRouterApp(
          initialRecipient: _transparentAddress,
          initialFundingPool: 'quantum_safe_only',
          syncNotifier: () => sync,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('mobile_send_open_from_home')),
      );
      await tester.pumpAndSettle();
      sync.setPqBalance(BigInt.from(600000000));
      await tester.pumpAndSettle();
      final option = find.byKey(
        const ValueKey('send_transparent_inputs_checkbox'),
      );
      await tester.tap(option);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mobile_send_max_button')));
      await tester.pumpAndSettle();
      expect(_lastMaxPool, 'quantum_safe_only');
      expect(_lastEstimateSendMaxToAddress, _texAddress);
      await tester.tap(find.byKey(const ValueKey('mobile_send_review_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('mobile_send_confirm')), findsOneWidget);
      expect(_lastMaxPool, 'quantum_safe_only');
      expect(_lastEstimateSendMaxToAddress, _texAddress);
      expect(await tester.binding.handlePopRoute(), isTrue);
      await tester.pumpAndSettle();
      expect(await tester.binding.handlePopRoute(), isTrue);
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(option).flagsCollection.isChecked,
        CheckedState.isTrue,
      );
      await _enterAddress(tester, _texAddress);
      expect(option, findsNothing);
      await _enterAddress(tester, _transparentAddress);
      expect(
        tester.getSemantics(option).flagsCollection.isChecked,
        CheckedState.isFalse,
      );
    },
  );

  testWidgets(
    'transparent input selection survives real amount and review routes',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          _sendFlowRouterApp(initialRecipient: _transparentAddress),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('mobile_send_open_from_home')),
        );
        await tester.pumpAndSettle();
        final option = find.byKey(
          const ValueKey('send_transparent_inputs_checkbox'),
        );
        final summary = find.byKey(
          const ValueKey('send_transparent_inputs_summary'),
        );
        await tester.tap(option);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
        await tester.pumpAndSettle();
        expect(option, findsNothing);
        expect(summary, findsNothing);
        await _enterAmount(tester, '1');
        await tester.tap(
          find.byKey(const ValueKey('mobile_send_change_recipient')),
        );
        await tester.pumpAndSettle();
        expect(
          tester.getSemantics(option).flagsCollection.isChecked,
          CheckedState.isTrue,
        );
        await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
        await tester.pumpAndSettle();
        await _enterAmount(tester, '1');
        await tester.tap(
          find.byKey(const ValueKey('mobile_send_review_button')),
        );
        await tester.pumpAndSettle();
        expect(summary, findsNothing);
        expect(option, findsNothing);
        expect(await tester.binding.handlePopRoute(), isTrue);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('mobile_send_change_recipient')),
        );
        await tester.pumpAndSettle();
        expect(
          tester.getSemantics(option).flagsCollection.isChecked,
          CheckedState.isTrue,
        );
      } finally {
        semantics.dispose();
      }
    },
  );

  for (final switchAtReview in [false, true]) {
    testWidgets(
      'transparent input requirement survives account state changes at '
      '${switchAtReview ? 'review' : 'amount'}',
      (tester) async {
        _proposeSendSucceeds = true;
        _proposalFeeZatoshi = BigInt.from(30000);
        final accounts = _SwitchableAccountNotifier();
        final sync = _CancelRecoverySyncNotifier();
        final newAccountFee = Completer<BigInt>();
        final estimates = <({String account, String address})>[];
        await tester.pumpWidget(
          _sendFlowRouterApp(
            initialRecipient: _transparentAddress,
            accountNotifier: () => accounts,
            syncNotifier: () => sync,
            accountState: const AccountState(
              accounts: [
                AccountInfo(uuid: 'account-1', name: 'First', order: 0),
                AccountInfo(uuid: 'account-2', name: 'Second', order: 1),
              ],
              activeAccountUuid: 'account-1',
              activeAddress: 'u1activeaddress',
            ),
            estimateFee:
                ({
                  required dbPath,
                  required network,
                  required accountUuid,
                  required toAddress,
                  required amountZatoshi,
                  memo,
                }) async {
                  estimates.add((account: accountUuid, address: toAddress));
                  return accountUuid == 'account-2'
                      ? newAccountFee.future
                      : BigInt.from(10000);
                },
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('mobile_send_open_from_home')),
        );
        await tester.pumpAndSettle();
        final option = find.byKey(
          const ValueKey('send_transparent_inputs_checkbox'),
        );
        await tester.tap(option);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
        await tester.pumpAndSettle();
        await _enterAmount(tester, '1');
        final review = find.byKey(const ValueKey('mobile_send_review_button'));
        if (switchAtReview) {
          await tester.tap(review);
          await tester.pumpAndSettle();
          expect(_confirmButton(tester).onPressed, isNotNull);
        }

        // Sidebar switching is disabled in Send. Exercise an account-state
        // change directly to protect recipient intent independently of that UI.
        accounts.selectAccount('account-2');
        sync.publishAccount('account-2');
        await tester.pumpAndSettle();
        expect(option, findsNothing);
        final newEstimates = estimates
            .where((estimate) => estimate.account == 'account-2')
            .toList();
        expect(newEstimates, isNotEmpty);
        expect(newEstimates.every((e) => e.address == _texAddress), isTrue);
        expect(
          switchAtReview
              ? _confirmButton(tester).onPressed
              : tester.widget<AppButton>(review).onPressed,
          isNull,
        );

        newAccountFee.complete(BigInt.from(30000));
        await tester.pumpAndSettle();
        if (!switchAtReview) {
          await tester.tap(review);
          await tester.pumpAndSettle();
        }
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('mobile_send_fee')))
              .data,
          ZecAmount.fromZatoshi(BigInt.from(30000)).fee.toString(),
        );
        expect(_confirmButton(tester).onPressed, isNotNull);
        await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
        await tester.pumpAndSettle();
        expect(_lastProposeAccountUuid, 'account-2');
        expect(_lastProposeToAddress, _texAddress);
        expect(find.text('status can pop'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'expanded recipient requirement fits a narrow screen at large text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 852);
      await tester.runAsync(loadFigmaCompareFonts);
      await tester.pumpWidget(
        _app(initialRecipient: _transparentAddress, textScale: 1.8),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('send_transparent_inputs_checkbox')),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final group = find.byKey(
        const ValueKey('mobile_send_address_field_group'),
      );
      final next = find.byKey(const ValueKey('mobile_send_continue'));
      expect(
        tester.getBottomLeft(group).dy,
        lessThan(tester.getTopLeft(next).dy),
      );
      expect(
        tester
            .getTopLeft(find.byKey(const ValueKey('mobile_send_scan_row')))
            .dy,
        greaterThanOrEqualTo(tester.getBottomLeft(group).dy),
      );
      expect(find.text(testL10n.sendTransparentInputsHint), findsOneWidget);
    },
  );

  testWidgets('late ordinary-input fee cannot replace the opted-in TEX fee', (
    tester,
  ) async {
    final ordinaryFee = Completer<BigInt>();
    var ordinaryCalls = 0;
    await tester.pumpWidget(
      _app(
        initialRecipient: _transparentAddress,
        estimateFee:
            ({
              required dbPath,
              required network,
              required accountUuid,
              required toAddress,
              required amountZatoshi,
              memo,
            }) {
              if (toAddress == _transparentAddress) {
                ordinaryCalls++;
                return ordinaryFee.future;
              }
              expect(toAddress, _texAddress);
              return Future.value(BigInt.from(30000));
            },
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
    await tester.pumpAndSettle();
    await _enterAmount(tester, '1');
    expect(ordinaryCalls, greaterThan(0));
    await tester.tap(
      find.byKey(const ValueKey('mobile_send_change_recipient')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('send_transparent_inputs_checkbox')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
    await tester.pumpAndSettle();
    ordinaryFee.complete(BigInt.from(10000));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile_send_review_button')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('mobile_send_fee'))).data,
      ZecAmount.fromZatoshi(BigInt.from(30000)).fee.toString(),
    );
  });

  testWidgets('native TEX and invalid or shielded recipients get no new UI', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();
      for (final address in [
        _texAddress,
        _shieldedAddress,
        _invalidAddress,
        _otherNetworkAddress,
      ]) {
        await _enterAddress(tester, address);
        expect(
          find.byKey(const ValueKey('send_transparent_inputs_checkbox')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('send_transparent_inputs_hint')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('send_transparent_inputs_summary')),
          findsNothing,
        );
      }
      await _enterAddress(tester, _transparentAddress);
      final option = find.byKey(
        const ValueKey('send_transparent_inputs_checkbox'),
      );
      await tester.tap(option);
      await tester.pumpAndSettle();
      await _enterAddress(tester, _shieldedAddress);
      await _enterAddress(tester, _transparentAddress);
      expect(
        tester.getSemantics(option).flagsCollection.isChecked,
        CheckedState.isFalse,
      );
    } finally {
      semantics.dispose();
    }
  });

  testWidgets(
    'donation review fixes the recipient and preserves donation on proposal',
    (tester) async {
      _proposeSendSucceeds = true;
      SendReviewArgs? submitted;
      await tester.pumpWidget(
        _app(
          initialReview: true,
          flowKind: SendFlowKind.donation,
          initialRecipient: _shieldedAddress,
          initialAmount: '0.02',
          initialAmountReady: true,
          refreshReviewFeeOnInit: true,
          initialMemo: 'must not be sent',
          onStatusRoute: (args) => submitted = args,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Review donation'), findsOneWidget);
      expect(find.byKey(const ValueKey('mobile_send_cancel')), findsNothing);
      expect(find.text('Vizor Wallet'), findsOneWidget);
      expect(find.text('Total'), findsOneWidget);
      expect(find.byKey(const ValueKey('mobile_send_memo_row')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
      await tester.pumpAndSettle();
      expect(_lastFeePool, 'shielded_only');
      expect(_lastProposalPool, 'shielded_only');
      expect(_lastProposeToAddress, kVizorDonationAddress);
      expect(_lastProposeMemo, isNull);
      expect(submitted?.flowKind, SendFlowKind.donation);
      expect(submitted?.amountZatoshi, BigInt.from(2000000));
    },
  );

  testWidgets(
    'donation proposal failure keeps donation copy and returns to settings',
    (tester) async {
      await tester.pumpWidget(
        _app(
          initialReview: true,
          useRouteSteps: true,
          flowKind: SendFlowKind.donation,
          initialAmount: '0.02',
          initialAmountReady: true,
          initialFeeZatoshi: BigInt.from(10000),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
      await tester.pumpAndSettle();

      expect(_proposeCalls, 1);
      expect(find.text('Donation failed'), findsNWidgets(2));
      expect(find.textContaining('to Vizor Wallet'), findsOneWidget);
      expect(find.text('Send failed'), findsNothing);
      expect(find.text('Donation failed. Try again.'), findsOneWidget);
      expect(find.text('Send failed. Try again.'), findsNothing);
      expect(find.text('Back to wallet'), findsNothing);
      expect(
        find.textContaining(kVizorDonationAddress.substring(0, 13)),
        findsNothing,
      );

      await tester.tap(find.text('Return to settings'));
      await tester.pumpAndSettle();
      expect(find.text('settings'), findsOneWidget);
      expect(find.text('home'), findsNothing);
    },
  );

  testWidgets('donation proposal failure can retry the same donation', (
    tester,
  ) async {
    SendReviewArgs? submitted;
    await tester.pumpWidget(
      _app(
        initialReview: true,
        useRouteSteps: true,
        flowKind: SendFlowKind.donation,
        initialAmount: '0.02',
        initialAmountReady: true,
        initialFeeZatoshi: BigInt.from(10000),
        onStatusRoute: (args) => submitted = args,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
    await tester.pumpAndSettle();
    expect(find.text('Donation failed'), findsNWidgets(2));

    await tester.tap(find.byKey(const ValueKey('mobile_send_try_again')));
    await tester.pumpAndSettle();
    expect(find.text('Review donation'), findsOneWidget);
    expect(find.text('Vizor Wallet'), findsOneWidget);

    _proposeSendSucceeds = true;
    await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
    await tester.pumpAndSettle();
    expect(_proposeCalls, 2);
    expect(_lastProposeToAddress, kVizorDonationAddress);
    expect(submitted?.flowKind, SendFlowKind.donation);
    expect(submitted?.amountZatoshi, BigInt.from(2000000));
  });

  testWidgets(
    'donation review uses existing Ledger signing with donation args',
    (tester) async {
      _proposeSendSucceeds = true;
      Object? handedOff;
      await tester.pumpWidget(
        _app(
          initialReview: true,
          flowKind: SendFlowKind.donation,
          accountState: const AccountState(
            accounts: [
              AccountInfo(
                uuid: 'account-1',
                name: 'Ledger',
                order: 0,
                isHardware: true,
                hardwareSignerKind: HardwareSignerKind.ledger,
              ),
            ],
            activeAccountUuid: 'account-1',
          ),
          initialRecipient: kVizorDonationAddress,
          initialAmount: '0.02',
          initialAmountReady: true,
          initialFeeZatoshi: BigInt.from(10000),
          onLedgerRoute: (args) => handedOff = args,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Confirm with Ledger'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
      await tester.pumpAndSettle();
      expect(handedOff, isA<SendReviewArgs>());
      expect((handedOff as SendReviewArgs).flowKind, SendFlowKind.donation);
      expect((handedOff as SendReviewArgs).address, kVizorDonationAddress);
    },
  );

  testWidgets('starts Orchard proving-key warmup when mobile send loads', (
    tester,
  ) async {
    var calls = 0;

    await tester.pumpWidget(_app(warmProvingKey: () => calls++));
    await tester.pumpAndSettle();

    expect(calls, 1);
    expect(find.byType(MobileSendScreen), findsOneWidget);
  });

  testWidgets('recipient step lets a hardware account continue with TEX', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        accountState: const AccountState(
          accounts: [
            AccountInfo(
              uuid: 'account-1',
              name: 'Keystone',
              order: 0,
              isHardware: true,
            ),
          ],
          activeAccountUuid: 'account-1',
          activeAddress: 'u1activeaddress',
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mobile_send_address_field')));
    await tester.pumpAndSettle();
    await _enterAddress(tester, _texAddress);

    final continueButton = tester.widget<AppButton>(
      find.byKey(const ValueKey('mobile_send_continue')),
    );
    expect(continueButton.onPressed, isNotNull);
  });

  testWidgets('prefilled recipient waits for validation before Continue', (
    tester,
  ) async {
    final validation = Completer<AddressValidationResult>();

    await tester.pumpWidget(
      _app(
        initialRecipient: _texAddress,
        validateAddress: ({required address, required network}) =>
            validation.future,
        accountState: const AccountState(
          accounts: [
            AccountInfo(
              uuid: 'account-1',
              name: 'Keystone',
              order: 0,
              isHardware: true,
            ),
          ],
          activeAccountUuid: 'account-1',
          activeAddress: 'u1activeaddress',
        ),
      ),
    );
    await tester.pump();

    final pendingContinue = tester.widget<AppButton>(
      find.byKey(const ValueKey('mobile_send_continue')),
    );
    expect(pendingContinue.onPressed, isNull);

    await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
    await tester.pump();
    expect(find.text('Enter Amount'), findsNothing);

    validation.complete(
      const AddressValidationResult(
        isValid: true,
        addressType: 'tex',
        wrongNetwork: false,
      ),
    );
    await tester.pumpAndSettle();

    final enabledContinue = tester.widget<AppButton>(
      find.byKey(const ValueKey('mobile_send_continue')),
    );
    expect(enabledContinue.onPressed, isNotNull);
  });

  testWidgets('recipient step lets a software account send to a TEX address', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mobile_send_address_field')));
    await tester.pumpAndSettle();
    await _enterAddress(tester, _texAddress);

    // Software wallets do TEX via the ZIP-320 two-step, so no block.
    expect(find.text('Keystone does not support TEX sends yet.'), findsNothing);
    final continueButton = tester.widget<AppButton>(
      find.byKey(const ValueKey('mobile_send_continue')),
    );
    expect(continueButton.onPressed, isNotNull);
  });

  testWidgets('a send route with nothing under it never lets the pop through', (
    tester,
  ) async {
    // `_app` starts at `/send`, the stack a `zcash:` payment URI produces —
    // it arrives through `go`, so there is no page underneath. Letting the
    // framework pop that away backgrounds the app, while the toolbar arrow
    // runs `_handleBack` and lands on /home; the two must not diverge.
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    expect(find.text('Select Recipient'), findsOneWidget);
    expect(_sendRouteCanPop(tester), isFalse);

    await _toAmountStep(tester, _shieldedAddress);
    expect(find.text('Enter Amount'), findsOneWidget);
    expect(_sendRouteCanPop(tester), isFalse);

    await _enterAmount(tester, '1.5');
    await tester.tap(find.byKey(const ValueKey('mobile_send_review_button')));
    await tester.pumpAndSettle();

    expect(find.text('Review Send'), findsOneWidget);
    expect(_sendRouteCanPop(tester), isFalse);
  });

  testWidgets('system back on a rootless send recipient step goes to home', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    expect(find.text('Select Recipient'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.text('home'), findsOneWidget);
    expect(find.text('Select Recipient'), findsNothing);
  });

  testWidgets(
    'a closed sheet on a rootless send still lands system back on home',
    (tester) async {
      // The scanner / memo / fee / full-address sheets push a modal route above
      // /send, which makes the navigator's canPop() true while they are open.
      // Any rebuild during that window — sync progress landing, for one — used
      // to record that true in PopScope.canPop and keep it after the sheet
      // closed, so the next system back popped /send away and backgrounded the
      // app instead of routing home.
      await tester.pumpWidget(
        _app(
          syncNotifier: _RebuildableSyncNotifier.new,
          openScanner: (context, {required String networkName}) =>
              showModalBottomSheet<SendScanResult>(
                context: context,
                builder: (sheetContext) => TextButton(
                  key: const ValueKey('test_close_scan_sheet'),
                  onPressed: () => Navigator.of(sheetContext).pop(),
                  child: const Text('close sheet'),
                ),
              ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Select Recipient'), findsOneWidget);
      expect(_sendRouteCanPop(tester), isFalse);

      await tester.tap(find.byKey(const ValueKey('mobile_send_scan_row')));
      await tester.pumpAndSettle();
      expect(find.text('close sheet'), findsOneWidget);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(MobileSendScreen)),
      );
      (container.read(syncProvider.notifier) as _RebuildableSyncNotifier)
          .publishNewBalance();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('test_close_scan_sheet')));
      await tester.pumpAndSettle();
      expect(find.text('close sheet'), findsNothing);

      // The sheet came and went; this route's position never changed.
      expect(_sendRouteCanPop(tester), isFalse);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.text('home'), findsOneWidget);
      expect(find.text('Select Recipient'), findsNothing);
    },
  );

  testWidgets('system back on a deep-linked amount step steps back in place', (
    tester,
  ) async {
    await tester.pumpWidget(
      _sendFlowRouterApp(
        initialLocation: '/send',
        initialRecipient: _shieldedAddress,
        initialAmount: '1.5',
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Enter Amount'), findsOneWidget);
    expect(_sendRouteCanPop(tester), isFalse);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    // The amount step of a deep-linked /send is the same page, so there is
    // nothing to pop: it steps back to the recipient in place and stays on
    // /send instead of exiting the app.
    expect(find.text('Select Recipient'), findsOneWidget);
    expect(find.text('home'), findsNothing);
    final continueButton = tester.widget<AppButton>(
      find.byKey(const ValueKey('mobile_send_continue')),
    );
    expect(continueButton.onPressed, isNotNull);
  });

  testWidgets('back on a card-opened root review steps back in place', (
    tester,
  ) async {
    // The payment-request card's Review is a `go('/send/review')`: the review
    // is the first and only page, so its back has nothing to pop.
    await tester.pumpWidget(
      _sendFlowRouterApp(
        initialLocation: '/send/review',
        initialReviewDraft: const MobileSendReviewDraftArgs(
          sendFlowId: 'card-review-flow',
          recipient: _shieldedAddress,
          addressType: 'unified',
          amountText: '1.5',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Review Send'), findsOneWidget);
    expect(_sendRouteCanPop(tester), isFalse);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    // Same page, earlier step — not an exception and not an exit.
    expect(tester.takeException(), isNull);
    expect(find.text('Enter Amount'), findsOneWidget);
    expect(find.text('home'), findsNothing);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.text('Select Recipient'), findsOneWidget);
  });

  testWidgets('the payment URI amount survives the in-place step back', (
    tester,
  ) async {
    await tester.pumpWidget(
      _sendFlowRouterApp(
        initialLocation: '/send',
        initialRecipient: _shieldedAddress,
        initialAmount: '1.5',
        isPaymentRequest: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Enter Amount'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Select Recipient'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
    await tester.pumpAndSettle();

    // Continue pushes the real /send/amount page: the payee-requested amount
    // has to travel in the args, or it is stranded in the hidden root state.
    expect(find.text('Enter Amount'), findsOneWidget);
    final amountInput = tester.widget<TextField>(
      find.byKey(const ValueKey('mobile_send_amount_input')),
    );
    expect(amountInput.controller?.text, '1.5');
    expect(find.text('Review & finish'), findsOneWidget);
  });

  testWidgets('the pushed amount page hands its edit back to the recipient', (
    tester,
  ) async {
    await tester.pumpWidget(
      _sendFlowRouterApp(
        initialLocation: '/send',
        initialRecipient: _shieldedAddress,
        initialAmount: '1.5',
        isPaymentRequest: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Enter Amount'), findsOneWidget);

    // Step back in place, then push the real amount page with the carried 1.5.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Select Recipient'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey('mobile_send_amount_input')),
          )
          .controller
          ?.text,
      '1.5',
    );

    // Edit on the pushed page and go back: the recipient page below still
    // holds 1.5 and would re-push that stale value on the next Continue.
    await _enterAmount(tester, '2.0');
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Select Recipient'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
    await tester.pumpAndSettle();
    expect(find.text('Enter Amount'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey('mobile_send_amount_input')),
          )
          .controller
          ?.text,
      '2.0',
    );
  });

  testWidgets('system back on the pushed amount page keeps the edit', (
    tester,
  ) async {
    await tester.pumpWidget(
      _sendFlowRouterApp(
        initialLocation: '/send',
        initialRecipient: _shieldedAddress,
        initialAmount: '1.5',
        isPaymentRequest: true,
      ),
    );
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Select Recipient'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
    await tester.pumpAndSettle();
    await _enterAmount(tester, '2.0');

    // The framework pop carries no result, unlike the toolbar Back; the edit
    // must survive it all the same.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Select Recipient'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey('mobile_send_amount_input')),
          )
          .controller
          ?.text,
      '2.0',
    );
  });

  testWidgets('a transient address error bounces a deep link to the recipient', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        initialRecipient: _shieldedAddress,
        initialAmount: '1.5',
        validateAddress: ({required address, required network}) =>
            Future<AddressValidationResult>.error(
              StateError('validation unavailable'),
            ),
      ),
    );
    await tester.pumpAndSettle();

    // 'error' (validation itself failed) disables the amount CTA exactly like
    // 'invalid' does, so leaving the user on the amount step strands them
    // behind a dead button. Bounce to the recipient step, where the failure is
    // visible and editing the address re-runs validation.
    expect(find.text('Select Recipient'), findsOneWidget);
    expect(find.text('Address validation failed'), findsOneWidget);
    expect(find.text('Enter Amount'), findsNothing);
  });

  for (final systemBack in [false, true]) {
    testWidgets(
      'ordinary amount cancellation resets USD input (systemBack=$systemBack)',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(_sendFlowRouterApp());
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('mobile_send_open_from_home')),
          );
          await tester.pumpAndSettle();
          await _toAmountStep(tester, _shieldedAddress);
          await tester.tap(
            find.byKey(const ValueKey('mobile_send_amount_mode_toggle')),
          );
          await tester.pumpAndSettle();
          await _enterAmount(tester, '20');
          expect(
            find.bySemanticsLabel(RegExp('Enter amount in ZEC')),
            findsOneWidget,
          );
          if (systemBack) {
            await tester.binding.handlePopRoute();
          } else {
            await tester.tap(find.bySemanticsLabel('Back'));
          }
          await tester.pumpAndSettle();
          await _enterAddress(tester, _transparentAddress);
          await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<TextField>(
                  find.byKey(const ValueKey('mobile_send_amount_input')),
                )
                .controller!
                .text,
            isEmpty,
          );
          expect(
            find.bySemanticsLabel(RegExp('Enter amount in USD')),
            findsOneWidget,
          );
          expect(find.text('Review & finish'), findsNothing);
        } finally {
          semantics.dispose();
        }
      },
    );
  }

  testWidgets(
    'changing request recipient discards amount memo and request framing',
    (tester) async {
      await tester.pumpWidget(
        _sendFlowRouterApp(
          initialLocation: '/send',
          initialRecipient: _shieldedAddress,
          initialAmount: '1.5',
          initialMemo: 'request memo',
          isPaymentRequest: true,
        ),
      );
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await _enterAddress(tester, _transparentAddress);
      // Returning to the original address must not resurrect a discarded request.
      await _enterAddress(tester, _shieldedAddress);
      await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('mobile_send_amount_input')),
            )
            .controller!
            .text,
        isEmpty,
      );
      await _enterAmount(tester, '2');
      await tester.tap(find.byKey(const ValueKey('mobile_send_review_button')));
      await tester.pumpAndSettle();
      expect(find.text('Review Send'), findsOneWidget);
      expect(find.text('Review Payment'), findsNothing);
      expect(find.text('request memo'), findsNothing);
    },
  );

  testWidgets(
    'amountless request keeps memo when returning through recipient',
    (tester) async {
      await tester.pumpWidget(
        _sendFlowRouterApp(
          initialLocation: '/send',
          initialRecipient: _shieldedAddress,
          initialMemo: 'amountless request memo',
          isPaymentRequest: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Enter Amount'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
      await tester.pumpAndSettle();
      await _enterAmount(tester, '1');
      await tester.tap(find.byKey(const ValueKey('mobile_send_review_button')));
      await tester.pumpAndSettle();
      expect(find.text('Review Payment'), findsOneWidget);
      expect(find.text('amountless request memo'), findsOneWidget);
    },
  );

  testWidgets('ordinary root amount cancellation resets input in place', (
    tester,
  ) async {
    await tester.pumpWidget(
      _sendFlowRouterApp(
        initialLocation: '/send',
        initialRecipient: _shieldedAddress,
        initialAmount: '1.5',
        initialMemo: 'old memo',
      ),
    );
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey('mobile_send_amount_input')),
          )
          .controller!
          .text,
      isEmpty,
    );
  });

  testWidgets('route-step mode lets amount and review pop as pages', (
    tester,
  ) async {
    await tester.pumpWidget(_sendFlowRouterApp());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mobile_send_open_from_home')));
    await tester.pumpAndSettle();

    await _toAmountStep(tester, _shieldedAddress);
    expect(find.text('Enter Amount'), findsOneWidget);
    expect(_sendRouteCanPop(tester), isTrue);

    await _enterAmount(tester, '1.5');
    await tester.tap(find.byKey(const ValueKey('mobile_send_review_button')));
    await tester.pumpAndSettle();

    expect(find.text('Review Send'), findsOneWidget);
    expect(_sendRouteCanPop(tester), isTrue);

    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Enter Amount'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Select Recipient'), findsOneWidget);
  });

  testWidgets('a memo edited on the pushed review page survives a second '
      'review', (tester) async {
    await tester.pumpWidget(_sendFlowRouterApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile_send_open_from_home')));
    await tester.pumpAndSettle();
    await _toReviewStep(tester);
    expect(find.text('Review Send'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mobile_send_memo_row')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('mobile_send_memo_editable')),
      'edited on review',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('mobile_send_memo_save')));
    await tester.pumpAndSettle();
    expect(find.text('edited on review'), findsOneWidget);

    // Back pops the review page; the amount page below was handed the memo
    // as a copy before the edit and must not re-push that stale copy.
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Enter Amount'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mobile_send_review_button')));
    await tester.pumpAndSettle();
    expect(find.text('Review Send'), findsOneWidget);
    expect(find.text('edited on review'), findsOneWidget);
  });

  testWidgets(
    'ordinary send clears the reviewed memo after cancelling amount',
    (tester) async {
      await tester.pumpWidget(_sendFlowRouterApp());
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('mobile_send_open_from_home')),
      );
      await tester.pumpAndSettle();
      await _toReviewStep(tester);

      await tester.tap(find.byKey(const ValueKey('mobile_send_memo_row')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('mobile_send_memo_editable')),
        'relayed memo',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('mobile_send_memo_save')));
      await tester.pumpAndSettle();

      // Back to the amount page: its quote was for the old memo, so Continue
      // must re-quote rather than dead-end.
      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.pumpAndSettle();
      expect(find.text('Enter Amount'), findsOneWidget);
      expect(find.text('Review & finish'), findsOneWidget);

      // Cancelling the amount step discards the memo as well as the amount.
      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.pumpAndSettle();
      expect(find.text('Select Recipient'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('mobile_send_amount_input')),
            )
            .controller!
            .text,
        isEmpty,
      );
      await _enterAmount(tester, '1.5');
      await tester.tap(find.byKey(const ValueKey('mobile_send_review_button')));
      await tester.pumpAndSettle();
      expect(find.text('Review Send'), findsOneWidget);
      expect(find.text('relayed memo'), findsNothing);
    },
  );

  testWidgets('a send route pushed from home still pops on system back', (
    tester,
  ) async {
    await tester.pumpWidget(_sendFlowRouterApp());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mobile_send_open_from_home')));
    await tester.pumpAndSettle();

    expect(find.text('Select Recipient'), findsOneWidget);
    // Home is still underneath, so the normal flow keeps the plain pop.
    expect(_sendRouteCanPop(tester), isTrue);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.text('home'), findsOneWidget);
    expect(find.text('Select Recipient'), findsNothing);
  });

  testWidgets('route-step mode preserves ZIP-321 memo whitespace on propose', (
    tester,
  ) async {
    const rawMemo = '  shielded memo  ';

    await tester.pumpWidget(
      _sendFlowRouterApp(
        initialMemo: rawMemo,
        preserveInitialMemoWhitespace: true,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mobile_send_open_from_home')));
    await tester.pumpAndSettle();

    await _toReviewStep(tester);
    await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
    await tester.pumpAndSettle();

    expect(_lastProposeToAddress, _shieldedAddress);
    expect(_lastProposeMemo, rawMemo);
  });

  testWidgets('route-step review keeps the payment request framing', (
    tester,
  ) async {
    // A ZIP-321 request lands on /send with the amount step in place; the
    // review it pushes must still read as answering that request.
    await tester.pumpWidget(
      _sendFlowRouterApp(
        initialLocation: '/send',
        initialRecipient: _shieldedAddress,
        initialAmount: '1.5',
        isPaymentRequest: true,
        paymentRequestLabel: 'Blue Door Coffee',
        requestedAmountZatoshi: BigInt.from(150000000),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mobile_send_review_button')));
    await tester.pumpAndSettle();

    expect(find.text('Review Payment'), findsOneWidget);
    expect(find.text('Requested by'), findsOneWidget);
    expect(
      find.text('Blue Door Coffee'),
      findsNothing,
      reason: "the link's own label is card-only, never on the review",
    );

    // Editing the amount on the way keeps the framing and surfaces what was
    // asked for; the pushed amount page carries the request forward too.
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Select Recipient'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
    await tester.pumpAndSettle();
    await _enterAmount(tester, '2');
    await tester.tap(find.byKey(const ValueKey('mobile_send_review_button')));
    await tester.pumpAndSettle();

    expect(find.text('Review Payment'), findsOneWidget);
    expect(find.text('Requested by'), findsOneWidget);
    expect(find.textContaining('1.5'), findsWidgets);
  });

  testWidgets('route-step review refreshes the fee on entry', (tester) async {
    var feeCalls = 0;
    final refreshedFee = BigInt.from(30000);

    await tester.pumpWidget(
      _sendFlowRouterApp(
        estimateFee:
            ({
              required dbPath,
              required network,
              required accountUuid,
              required toAddress,
              required amountZatoshi,
              memo,
            }) async {
              feeCalls++;
              return feeCalls == 1 ? BigInt.from(10000) : refreshedFee;
            },
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mobile_send_open_from_home')));
    await tester.pumpAndSettle();

    await _toAmountStep(tester, _shieldedAddress);
    await _enterAmount(tester, '1.5');
    expect(feeCalls, 1);

    await tester.tap(find.byKey(const ValueKey('mobile_send_review_button')));
    await tester.pumpAndSettle();

    expect(find.text('Review Send'), findsOneWidget);
    expect(feeCalls, greaterThanOrEqualTo(2));
    final feeText = tester.widget<Text>(
      find.byKey(const ValueKey('mobile_send_fee')),
    );
    expect(feeText.data, ZecAmount.fromZatoshi(refreshedFee).fee.toString());
  });

  testWidgets(
    'snapshot review disables confirmation until fee is authoritative',
    (tester) async {
      final syncNotifier = _ControllableSnapshotSyncNotifier();
      var feeCalls = 0;

      await tester.pumpWidget(
        _reviewApp(
          syncNotifier: syncNotifier,
          estimateFee:
              ({
                required dbPath,
                required network,
                required accountUuid,
                required toAddress,
                required amountZatoshi,
                memo,
              }) async {
                feeCalls++;
                return BigInt.from(10000);
              },
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Finishing wallet sync...'), findsOneWidget);
      expect(find.text('—'), findsOneWidget);
      expect(feeCalls, 0);
      expect(
        tester
            .widget<AppButton>(
              find.byKey(const ValueKey('mobile_send_confirm')),
            )
            .onPressed,
        isNull,
      );

      syncNotifier.completeSync();
      await tester.pumpAndSettle();

      expect(feeCalls, 1);
      expect(find.text('Finishing wallet sync...'), findsNothing);
      expect(find.text('—'), findsNothing);
      expect(
        tester
            .widget<AppButton>(
              find.byKey(const ValueKey('mobile_send_confirm')),
            )
            .onPressed,
        isNotNull,
      );
    },
  );

  testWidgets('snapshot release recomputes a seeded Max quote', (tester) async {
    final syncNotifier = _ControllableSnapshotSyncNotifier();
    _sendMaxEstimateBuilder = ({required toAddress, memo}) =>
        SendMaxEstimateResult(
          amountZatoshi: BigInt.from(399990000),
          feeZatoshi: BigInt.from(10000),
          needsSaplingParams: false,
        );

    await tester.pumpWidget(
      _reviewApp(
        syncNotifier: syncNotifier,
        initialMaxMode: true,
        refreshReviewFeeOnInit: false,
        initialAmount: '4.9999',
        initialFeeZatoshi: BigInt.from(10000),
        estimateFee:
            ({
              required dbPath,
              required network,
              required accountUuid,
              required toAddress,
              required amountZatoshi,
              memo,
            }) async => BigInt.from(10000),
      ),
    );
    await tester.pumpAndSettle();

    expect(_estimateSendMaxCalls, 0);
    expect(find.text('Finishing wallet sync...'), findsOneWidget);
    expect(
      tester
          .widget<AppButton>(find.byKey(const ValueKey('mobile_send_confirm')))
          .onPressed,
      isNull,
    );

    syncNotifier.completeSync(spendableBalance: BigInt.from(400000000));
    await tester.pumpAndSettle();

    expect(_estimateSendMaxCalls, 1);
    expect(find.text('3.9999 ZEC'), findsOneWidget);
    expect(find.text('Finishing wallet sync...'), findsNothing);
    expect(
      tester
          .widget<AppButton>(find.byKey(const ValueKey('mobile_send_confirm')))
          .onPressed,
      isNotNull,
    );
  });

  for (final maxMode in [false, true]) {
    testWidgets(
      'pending history allows ${maxMode ? "Max" : "typed"} confirmation after native sync',
      (tester) async {
        final sync = _PendingHistorySyncNotifier();
        _nativeSyncRunning = true;
        _sendMaxEstimateBuilder = ({required toAddress, memo}) =>
            SendMaxEstimateResult(
              amountZatoshi: BigInt.from(549990000),
              feeZatoshi: BigInt.from(10000),
              needsSaplingParams: false,
            );
        var feeCalls = 0;
        await tester.pumpWidget(
          _reviewApp(
            syncNotifier: sync,
            initialMaxMode: maxMode,
            initialAmount: '4.99995',
            estimateFee:
                ({
                  required dbPath,
                  required network,
                  required accountUuid,
                  required toAddress,
                  required amountZatoshi,
                  memo,
                }) async {
                  feeCalls++;
                  return BigInt.from(10000);
                },
          ),
        );
        await tester.pumpAndSettle();
        final before = sync.snapshot;
        expect(_confirmButton(tester).onPressed, isNull);
        expect(feeCalls, 0);
        expect(_estimateSendMaxCalls, 0);
        expect(_nativeBalanceReads, 0);

        _nativeSyncRunning = false;
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pumpAndSettle();
        expect(_nativeBalanceReads, greaterThan(0));
        expect(_confirmButton(tester).onPressed, isNotNull);
        expect(find.text('Confirm & Send'), findsOneWidget);
        expect(sync.snapshot, same(before));
        expect(before.isUsingCompletedSpendableSnapshot, isTrue);
        expect(before.percentage, 0.99);
        expect(feeCalls, maxMode ? 0 : 1);
        expect(_estimateSendMaxCalls, maxMode ? 1 : 0);
        if (maxMode) expect(find.text('5.4999 ZEC'), findsOneWidget);

        // The native proposal is still reached; its failure is not bypassed.
        await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
        await tester.pumpAndSettle();
        expect(_proposeCalls, 1);
        expect(sync.snapshot, same(before));
        expect(find.text('Confirm & Send'), findsNothing);
      },
    );

    testWidgets(
      'pending history reaches signing for ${maxMode ? "Max" : "typed"} sends',
      (tester) async {
        final sync = _PendingHistorySyncNotifier();
        _nativeSyncRunning = true;
        _proposeSendSucceeds = true;
        await tester.pumpWidget(
          _cancelRecoveryApp(
            sync,
            isMaxMode: maxMode,
            signerKind: HardwareSignerKind.ledger,
          ),
        );
        await tester.pumpAndSettle();
        expect(_confirmButton(tester).onPressed, isNull);
        final before = sync.snapshot;
        _nativeSyncRunning = false;
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pumpAndSettle();
        expect(find.text('Confirm with Ledger'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
        await tester.pumpAndSettle();
        expect(_proposeCalls, 1);
        expect(find.text('ledger sign'), findsOneWidget);
        expect(sync.snapshot, same(before));
      },
    );

    testWidgets(
      'pending history requotes ${maxMode ? "Max" : "typed"} review after a new sync',
      (tester) async {
        final sync = _PendingHistorySyncNotifier(initiallyCarried: false);
        var feeCalls = 0;
        await tester.pumpWidget(
          _reviewApp(
            syncNotifier: sync,
            initialMaxMode: maxMode,
            estimateFee:
                ({
                  required dbPath,
                  required network,
                  required accountUuid,
                  required toAddress,
                  required amountZatoshi,
                  memo,
                }) async {
                  feeCalls++;
                  return BigInt.from(10000);
                },
          ),
        );
        await tester.pumpAndSettle();
        expect(_confirmButton(tester).onPressed, isNotNull);
        final callsBefore = maxMode ? _estimateSendMaxCalls : feeCalls;
        _nativeSyncRunning = true;
        sync.beginRefresh();
        await tester.pumpAndSettle();
        expect(_confirmButton(tester).onPressed, isNull);
        expect(maxMode ? _estimateSendMaxCalls : feeCalls, callsBefore);

        _nativeSyncRunning = false;
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pumpAndSettle();
        expect(maxMode ? _estimateSendMaxCalls : feeCalls, callsBefore + 1);
        expect(_confirmButton(tester).onPressed, isNotNull);
        expect(find.text('Confirm & Send'), findsOneWidget);
        expect(sync.snapshot.isUsingCompletedSpendableSnapshot, isTrue);
      },
    );
  }

  testWidgets('pending history keeps a native fee shortfall blocked', (
    tester,
  ) async {
    await tester.pumpWidget(
      _reviewApp(
        syncNotifier: _PendingHistorySyncNotifier(),
        estimateFee:
            ({
              required dbPath,
              required network,
              required accountUuid,
              required toAddress,
              required amountZatoshi,
              memo,
            }) async {
              throw StateError(
                'Insufficient balance (have 100, need 200 including fee)',
              );
            },
      ),
    );
    await tester.pumpAndSettle();
    expect(_nativeBalanceReads, greaterThan(0));
    expect(_confirmButton(tester).onPressed, isNull);
    expect(find.text('Try again'), findsNothing);
    expect(_proposeCalls, 0);
  });

  testWidgets(
    'stale consolidation reservation is released before a new quote',
    (tester) async {
      final proposals = <(int?, int)>[];
      var submissions = 0;
      await tester.pumpWidget(
        _hardwareConsolidationApp(
          proposals: proposals,
          changeDuringReservation: true,
          broadcast: (args) async {
            submissions++;
            return const SendBroadcastOutcome(
              phase: SendBroadcastPhase.succeeded,
              proposalConsumed: true,
            );
          },
        ),
      );
      await tester.pumpAndSettle();
      await _signConsolidation(tester);
      await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
      await tester.pumpAndSettle();
      _discardGate = Completer<void>();
      await tester.tap(
        find.byKey(const ValueKey('consolidate_confirm_button')),
      );
      await tester.pump();
      expect(_discardCalls, 1);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MobileSendScreen)),
      );
      expect(
        container
            .read(externalActionGuardProvider)
            .blocks(ExternalAction.paymentRequest),
        isTrue,
      );
      _discardGate!.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('sign_consolidation')), findsNothing);
      expect(container.read(externalActionGuardProvider).activeHoldCount, 0);
      expect(submissions, 1);
      expect(proposals, [(32, 0), (32, 1)]);
    },
  );

  for (final freshnessOnly in [false, true]) {
    testWidgets('mobile Max keeps consolidation progress after a '
        '${freshnessOnly ? "freshness" : "balance"} update', (tester) async {
      final balance = _RebuildableSyncNotifier();
      final freshness = _PendingHistorySyncNotifier(initiallyCarried: false);
      final proposals = <(int?, int)>[];
      _sendMaxEstimateBuilder = ({required toAddress, memo}) {
        if (proposals.length < 2) {
          throw StateError(_hardwareConsolidationLimit);
        }
        // Only 31 inputs are spendable. The other two outputs still need
        // confirmation and must remain part of the original Max request.
        return SendMaxEstimateResult(
          amountZatoshi: BigInt.from(399990000),
          feeZatoshi: BigInt.from(10000),
          needsSaplingParams: false,
        );
      };
      await tester.pumpWidget(
        _hardwareConsolidationApp(
          syncNotifier: freshnessOnly ? freshness : balance,
          isMaxMode: true,
          proposals: proposals,
          broadcast: (args) async => const SendBroadcastOutcome(
            phase: SendBroadcastPhase.succeeded,
            proposalConsumed: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _signConsolidation(tester);
      await _signConsolidation(tester);
      expect(proposals, [(32, 0), (32, 1)]);

      final calls = _estimateSendMaxCalls;
      if (freshnessOnly) {
        freshness.beginRefresh();
      } else {
        balance.publishNewBalance();
      }
      await tester.pumpAndSettle();
      expect(_estimateSendMaxCalls, calls);
      expect(find.text('3.9999 ZEC'), findsNothing);
      await _signConsolidation(tester);
      expect(proposals.last, (32, 2));
      expect(_proposeCalls, 0);
      expect(_confirmButton(tester).onPressed, isNull);
    });
  }

  for (final confirmFirst in [false, true]) {
    testWidgets(
      'mobile consolidation preserves the 63-note quote across three signatures (confirmed=$confirmFirst)',
      (tester) async {
        final proposals = <(int?, int)>[];
        var fees = BigInt.zero;
        final sync = _RebuildableSyncNotifier();
        await tester.pumpWidget(
          _hardwareConsolidationApp(
            syncNotifier: sync,
            proposals: proposals,
            confirmFirst: confirmFirst,
            broadcast: (args) async {
              fees += args.reviewArgs.feeZatoshi;
              return const SendBroadcastOutcome(
                phase: SendBroadcastPhase.succeeded,
                proposalConsumed: true,
              );
            },
          ),
        );
        await tester.pumpAndSettle();
        await _signConsolidation(tester);
        if (confirmFirst) {
          sync.publishNewBalance();
          await tester.pumpAndSettle();
        }
        await _signConsolidation(tester);
        await _signConsolidation(tester);
        expect(proposals, [
          (32, 0),
          (32, confirmFirst ? 0 : 1),
          (32, confirmFirst ? 1 : 2),
        ]);
        expect(fees, BigInt.from(240000));
        expect(_confirmButton(tester).onPressed, isNull);
      },
    );
  }

  testWidgets(
    'pending consolidation broadcast suspends further hardware batches',
    (tester) async {
      final proposals = <(int?, int)>[];
      await tester.pumpWidget(
        _hardwareConsolidationApp(
          proposals: proposals,
          broadcast: (args) async => const SendBroadcastOutcome(
            phase: SendBroadcastPhase.pendingBroadcast,
            proposalConsumed: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _signConsolidation(tester);
      expect(proposals, [(32, 0)]);
      expect(_confirmButton(tester).onPressed, isNull);
    },
  );

  testWidgets(
    'consolidation holds incoming payments across the async batch and releases on exit',
    (tester) async {
      final batch = Completer<ConsolidationBatchResult>();
      await tester.pumpWidget(
        _reviewApp(
          syncNotifier: _FakeSyncNotifier(),
          consolidationService: _softwareConsolidationService(batch.future),
          estimateFee:
              ({
                required dbPath,
                required network,
                required accountUuid,
                required toAddress,
                required amountZatoshi,
                memo,
              }) async => throw StateError(_softwareConsolidationLimit),
        ),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MobileSendScreen)),
      );
      bool blocked() => container
          .read(externalActionGuardProvider)
          .blocks(ExternalAction.paymentRequest);
      final open = find.byKey(const ValueKey('mobile_send_confirm'));
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(blocked(), isTrue);
      await tester.tap(find.byKey(const ValueKey('consolidate_cancel_button')));
      await tester.pumpAndSettle();
      expect(blocked(), isFalse);
      await tester.tap(open);
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(blocked(), isFalse);
      await tester.tap(open);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('consolidate_confirm_button')),
      );
      await tester.pump();
      expect(blocked(), isTrue);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(
        find.byKey(const ValueKey('consolidate_stop_button')),
        findsOneWidget,
      );
      expect(blocked(), isTrue);
      batch.complete(_softwareConsolidationResult());
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('consolidate_back_to_send_button')),
      );
      await tester.pumpAndSettle();
      expect(blocked(), isFalse);
    },
  );

  for (final pending in [false, true]) {
    testWidgets(
      'system Back after software consolidation exits Max mode (pending=$pending)',
      (tester) async {
        final sync = _RebuildableSyncNotifier();
        _sendMaxEstimateBuilder = ({required toAddress, memo}) =>
            throw StateError(_softwareConsolidationLimit);
        await tester.pumpWidget(
          _reviewApp(
            syncNotifier: sync,
            initialMaxMode: true,
            initialAmount: '4.9999',
            estimateFee: _fixedFeeEstimator,
            consolidationService: _softwareConsolidationService(
              Future.value(_softwareConsolidationResult(pending: pending)),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('consolidate_confirm_button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('consolidate_done_summary')),
          findsOneWidget,
        );
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('consolidate_done_summary')),
          findsNothing,
        );
        expect(
          find.text(
            pending
                ? testL10n.sendConsolidatePendingGuidance
                : testL10n.sendConsolidateSentWaitMaxNotice(
                    kNoteConsolidationConfirmations,
                  ),
          ),
          findsOneWidget,
        );
        final calls = _estimateSendMaxCalls;
        _sendMaxEstimateBuilder = ({required toAddress, memo}) =>
            SendMaxEstimateResult(
              amountZatoshi: BigInt.from(399990000),
              feeZatoshi: BigInt.from(10000),
              needsSaplingParams: false,
            );
        sync.publishNewBalance();
        await tester.pumpAndSettle();
        expect(_estimateSendMaxCalls, calls);
        expect(_confirmButton(tester).onPressed, isNull);
      },
    );
  }

  testWidgets('failed review fee estimate exposes a working retry action', (
    tester,
  ) async {
    var feeCalls = 0;
    var feeLookupShouldFail = true;

    await tester.pumpWidget(
      _reviewApp(
        syncNotifier: _FakeSyncNotifier(),
        estimateFee:
            ({
              required dbPath,
              required network,
              required accountUuid,
              required toAddress,
              required amountZatoshi,
              memo,
            }) async {
              feeCalls++;
              if (feeLookupShouldFail) {
                throw StateError('temporary fee lookup failure');
              }
              return BigInt.from(10000);
            },
      ),
    );
    await tester.pumpAndSettle();

    final failedFeeCalls = feeCalls;
    expect(failedFeeCalls, greaterThanOrEqualTo(1));
    expect(find.text('Fee unavailable. Try again.'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    expect(
      tester
          .widget<AppButton>(find.byKey(const ValueKey('mobile_send_confirm')))
          .onPressed,
      isNotNull,
    );

    feeLookupShouldFail = false;
    await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
    await tester.pumpAndSettle();

    expect(feeCalls, failedFeeCalls + 1);
    expect(find.text('Fee unavailable. Try again.'), findsNothing);
    expect(find.text('Try again'), findsNothing);
    expect(find.text('Confirm & Send'), findsOneWidget);
    expect(find.text('—'), findsNothing);
  });

  testWidgets('review asks for Keystone keys instead of retrying the fee', (
    tester,
  ) async {
    var keysShared = false;
    final sync = _FundingSyncNotifier();
    await tester.pumpWidget(
      _app(
        initialFundingPool: 'quantum_safe_only',
        initialRecipient: _transparentAddress,
        initialAmount: '1',
        initialAmountReady: true,
        initialReview: true,
        refreshReviewFeeOnInit: true,
        postQuantumActive: true,
        syncNotifier: () => sync,
        estimateFee:
            ({
              required dbPath,
              required network,
              required accountUuid,
              required toAddress,
              required amountZatoshi,
              memo,
            }) async {
              if (!keysShared) throw const KeystoneBonsaiKeysNeeded();
              return BigInt.from(10000);
            },
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('mobile_send_confirm')), findsNothing);
    expect(find.text('Fee unavailable. Try again.'), findsNothing);

    sync.setPqBalance(BigInt.from(300000000));
    keysShared = true;
    tester
        .widget<KeystoneKeyRequestButton>(find.byType(KeystoneKeyRequestButton))
        .onShared!();
    await tester.pumpAndSettle();

    expect(find.byType(KeystoneKeyRequestButton), findsNothing);
    expect(
      tester
          .widget<AppButton>(find.byKey(const ValueKey('mobile_send_confirm')))
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('insufficient review fee estimate does not offer retry', (
    tester,
  ) async {
    var feeCalls = 0;

    await tester.pumpWidget(
      _reviewApp(
        syncNotifier: _FakeSyncNotifier(),
        estimateFee:
            ({
              required dbPath,
              required network,
              required accountUuid,
              required toAddress,
              required amountZatoshi,
              memo,
            }) async {
              feeCalls++;
              throw StateError('Propose failed: InsufficientFunds');
            },
      ),
    );
    await tester.pumpAndSettle();

    expect(feeCalls, greaterThanOrEqualTo(1));
    expect(find.text('Not enough ZEC'), findsOneWidget);
    expect(find.text('Fee unavailable. Try again.'), findsNothing);
    expect(find.text('Try again'), findsNothing);
    expect(
      tester
          .widget<AppButton>(find.byKey(const ValueKey('mobile_send_confirm')))
          .onPressed,
      isNull,
    );
  });

  for (final recoveredFeeZatoshi in [20000, 30000]) {
    testWidgets(
      'changed proposal fee preserves recovery fee $recoveredFeeZatoshi',
      (tester) async {
        _proposeSendSucceeds = true;
        _proposalFeeZatoshi = BigInt.from(20000);

        await tester.pumpWidget(
          _sendFlowRouterApp(
            estimateFee:
                ({
                  required dbPath,
                  required network,
                  required accountUuid,
                  required toAddress,
                  required amountZatoshi,
                  memo,
                }) async => BigInt.from(
                  _proposeCalls == 0 ? 10000 : recoveredFeeZatoshi,
                ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('mobile_send_open_from_home')),
        );
        await tester.pumpAndSettle();
        await _toReviewStep(tester);

        await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
        await tester.pumpAndSettle();

        expect(find.text('Review Send'), findsOneWidget);
        expect(
          find.text('Fee updated after sync. Review and confirm again.'),
          findsOneWidget,
        );
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('mobile_send_fee')))
              .data,
          ZecAmount.fromZatoshi(
            BigInt.from(recoveredFeeZatoshi),
          ).fee.toString(),
        );
        expect(find.text('status can pop'), findsNothing);
        expect(_discardCalls, 1);
        _proposalFeeZatoshi = BigInt.from(recoveredFeeZatoshi);

        await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
        await tester.pumpAndSettle();

        expect(find.text('status can pop'), findsOneWidget);
        expect(_proposeCalls, 2);
        expect(_discardCalls, 1);
      },
    );
  }

  for (final insufficient in [false, true]) {
    testWidgets('changed proposal fee preserves recovery quote failure '
        '(insufficient=$insufficient)', (tester) async {
      _proposeSendSucceeds = true;
      _proposalFeeZatoshi = BigInt.from(20000);
      await tester.pumpWidget(
        _sendFlowRouterApp(
          estimateFee:
              ({
                required dbPath,
                required network,
                required accountUuid,
                required toAddress,
                required amountZatoshi,
                memo,
              }) async {
                if (_proposeCalls > 0) {
                  throw StateError(
                    insufficient ? 'InsufficientFunds' : 'fee lookup failed',
                  );
                }
                return BigInt.from(10000);
              },
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('mobile_send_open_from_home')),
      );
      await tester.pumpAndSettle();
      await _toReviewStep(tester);
      await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
      await tester.pumpAndSettle();
      expect(_proposeCalls, 1);
      expect(find.text('status can pop'), findsNothing);
      expect(find.text('Confirm & Send'), findsNothing);
      if (insufficient) {
        expect(find.text('Not enough ZEC'), findsOneWidget);
        expect(_confirmButton(tester).onPressed, isNull);
      } else {
        expect(find.text('Fee unavailable. Try again.'), findsOneWidget);
        expect(find.text('Try again'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
        await tester.pumpAndSettle();
        expect(_proposeCalls, 1);
      }
    });
  }

  testWidgets('changed proposal fee preserves the fresh Max amount and fee', (
    tester,
  ) async {
    _proposeSendSucceeds = true;
    _proposalFeeZatoshi = BigInt.from(20000);
    _sendMaxEstimateBuilder = ({required toAddress, memo}) {
      final fee = BigInt.from(_proposeCalls == 0 ? 10000 : 30000);
      return SendMaxEstimateResult(
        amountZatoshi: BigInt.from(500000000) - fee,
        feeZatoshi: fee,
        needsSaplingParams: false,
      );
    };
    await tester.pumpWidget(
      _cancelRecoveryApp(_CancelRecoverySyncNotifier(), isMaxMode: true),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
    await tester.pumpAndSettle();
    expect(_proposeCalls, 1);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('mobile_send_fee'))).data,
      ZecAmount.fromZatoshi(BigInt.from(30000)).fee.toString(),
    );
    expect(_confirmButton(tester).onPressed, isNotNull);
  });

  testWidgets('changed proposal fee preserves a new account recovery quote', (
    tester,
  ) async {
    _proposeSendSucceeds = true;
    _proposalFeeZatoshi = BigInt.from(20000);
    final accounts = _SwitchableAccountNotifier();
    final sync = _CancelRecoverySyncNotifier();
    await tester.pumpWidget(
      _sendFlowRouterApp(
        accountNotifier: () => accounts,
        syncNotifier: () => sync,
        accountState: const AccountState(
          accounts: [
            AccountInfo(uuid: 'account-1', name: 'First', order: 0),
            AccountInfo(uuid: 'account-2', name: 'Second', order: 1),
          ],
          activeAccountUuid: 'account-1',
          activeAddress: 'u1activeaddress',
        ),
        estimateFee:
            ({
              required dbPath,
              required network,
              required accountUuid,
              required toAddress,
              required amountZatoshi,
              memo,
            }) async => BigInt.from(accountUuid == 'account-1' ? 10000 : 30000),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile_send_open_from_home')));
    await tester.pumpAndSettle();
    await _toReviewStep(tester);
    _discardGate = Completer<void>();
    await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
    await tester.pumpAndSettle();
    accounts.selectAccount('account-2');
    sync.publishAccount('account-2');
    await tester.pumpAndSettle();
    _discardGate!.complete();
    await tester.pumpAndSettle();
    expect(_proposeCalls, 1);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('mobile_send_fee'))).data,
      ZecAmount.fromZatoshi(BigInt.from(30000)).fee.toString(),
    );
    expect(_confirmButton(tester).onPressed, isNotNull);
  });

  testWidgets('route-step send status clears intermediate send pages', (
    tester,
  ) async {
    _proposeSendSucceeds = true;

    await tester.pumpWidget(_sendFlowRouterApp());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mobile_send_open_from_home')));
    await tester.pumpAndSettle();

    await _toReviewStep(tester);
    await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
    await tester.pumpAndSettle();

    expect(find.text('status can pop'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('mobile_send_status_pop')));
    await tester.pumpAndSettle();

    expect(find.text('home'), findsOneWidget);
    expect(find.text('Review Send'), findsNothing);
  });

  testWidgets(
    'confirming holds the payment-link busy surface until the status route '
    'is up',
    (tester) async {
      final proposalCompleter = Completer<ProposalResult>();
      _proposeSendCompleter = proposalCompleter;
      addTearDown(() {
        if (!proposalCompleter.isCompleted) {
          proposalCompleter.completeError(StateError('test ended'));
        }
        _proposeSendCompleter = null;
      });

      await tester.pumpWidget(_sendFlowRouterApp());
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('mobile_send_open_from_home')),
      );
      await tester.pumpAndSettle();
      await _toReviewStep(tester);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MobileSendScreen)),
      );
      expect(container.read(externalActionGuardProvider).activeHoldCount, 0);

      await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
      await tester.pump();

      // A `zcash:` link arriving now must park rather than land as a card
      // that would outlive the coming route change.
      expect(find.text('Preparing...'), findsOneWidget);
      expect(container.read(externalActionGuardProvider).activeHoldCount, 1);

      proposalCompleter.complete(
        ProposalResult(
          proposalId: BigInt.from(1),
          needsSaplingParams: false,
          feeZatoshi: _proposalFeeZatoshi,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('status can pop'), findsOneWidget);
      expect(
        container.read(externalActionGuardProvider).activeHoldCount,
        0,
        reason:
            'the status route is on screen, so the drain policy can '
            'now see the broadcast and hold the link itself',
      );
    },
  );

  // The hold has to span the device round trip too. The Keystone branch
  // awaits a pushed route, so the window between Confirm and `/send/status`
  // is as long as the signing takes — and a card delivered into it would
  // outlive the route change and dispose the status screen mid-broadcast.
  testWidgets('the confirm hold spans the Keystone signing push', (
    tester,
  ) async {
    _proposeSendSucceeds = true;

    await tester.pumpWidget(
      _sendFlowRouterApp(
        accountState: const AccountState(
          accounts: [
            AccountInfo(
              uuid: 'account-1',
              name: 'Keystone',
              order: 0,
              isHardware: true,
            ),
          ],
          activeAccountUuid: 'account-1',
          activeAddress: 'u1activeaddress',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile_send_open_from_home')));
    await tester.pumpAndSettle();
    await _toReviewStep(tester);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(MobileSendScreen)),
    );
    expect(find.text('Confirm with Keystone'), findsOneWidget);
    expect(container.read(externalActionGuardProvider).activeHoldCount, 0);

    await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
    await tester.pumpAndSettle();

    expect(
      find.text('keystone sign'),
      findsOneWidget,
      reason: 'the proposal is made and handed to the signing route',
    );
    expect(
      container.read(externalActionGuardProvider).activeHoldCount,
      1,
      reason:
          'a `zcash:` link arriving while the device is signing must park, '
          'not land as a card over the QR',
    );

    // Cancelling on the device is one of the two ways out; both give the
    // hold back rather than stranding the link until the park TTL — but only
    // once Rust has released the cancelled proposal, or the link drained by
    // the release would be pre-checked against inputs it still holds.
    final discardGate = Completer<void>();
    _discardGate = discardGate;
    await tester.tap(find.byKey(const ValueKey('mobile_send_keystone_cancel')));
    await tester.pumpAndSettle();

    expect(find.text('Review Send'), findsOneWidget);
    expect(
      container.read(externalActionGuardProvider).activeHoldCount,
      1,
      reason: 'the proposal is still being released',
    );

    discardGate.complete();
    await tester.pumpAndSettle();
    expect(container.read(externalActionGuardProvider).activeHoldCount, 0);
  });

  testWidgets(
    'Keystone cancel refreshes locked balance before enabling retry',
    (tester) async {
      _proposeSendSucceeds = true;
      final sync = _CancelRecoverySyncNotifier();
      await tester.pumpWidget(_cancelRecoveryApp(sync));
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MobileSendScreen)),
      );
      await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
      await tester.pumpAndSettle();
      expect(_proposeCalls, 1);

      sync.publishLockedBalance();
      await tester.pumpAndSettle();
      _discardGate = Completer<void>();
      sync.refreshGate = Completer<void>();
      await tester.tap(
        find.byKey(const ValueKey('mobile_send_keystone_cancel')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Review Send'), findsOneWidget);
      expect(_confirmButton(tester).onPressed, isNull);
      expect(sync.refreshCalls, 0);
      expect(container.read(externalActionGuardProvider).activeHoldCount, 1);

      _discardGate!.complete();
      await tester.pumpAndSettle();
      expect(sync.refreshCalls, 1);
      expect(_confirmButton(tester).onPressed, isNull);
      expect(container.read(externalActionGuardProvider).activeHoldCount, 1);
      expect(_proposeCalls, 1);

      sync.refreshGate!.complete();
      await tester.pumpAndSettle();
      expect(find.text('Not enough ZEC'), findsNothing);
      expect(find.text('Confirm with Keystone'), findsOneWidget);
      expect(_confirmButton(tester).onPressed, isNotNull);
      expect(container.read(externalActionGuardProvider).activeHoldCount, 0);
      await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
      await tester.pumpAndSettle();
      expect(find.text('keystone sign'), findsOneWidget);
      expect(_proposeCalls, 2);
    },
  );

  testWidgets(
    'Ledger PQ cancellation keeps the draft and proposes only on reconfirm',
    (tester) async {
      _ledgerPq = true;
      _proposeSendSucceeds = true;
      await tester.pumpWidget(
        _cancelRecoveryApp(
          _CancelRecoverySyncNotifier(),
          signerKind: HardwareSignerKind.ledger,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
      await tester.pumpAndSettle();
      expect(_proposeCalls, 1);
      await tester.tap(find.byKey(const ValueKey('mobile_send_status_pop')));
      await tester.pumpAndSettle();
      expect(find.text('Review Send'), findsOneWidget);
      expect(_discardCalls, 0);
      expect(_proposeCalls, 1);
      expect(_confirmButton(tester).onPressed, isNotNull);
      await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
      await tester.pumpAndSettle();
      expect(_proposeCalls, 2);
      expect(find.text('status can pop'), findsOneWidget);
      expect(find.text('ledger sign'), findsNothing);
    },
  );

  testWidgets('Ledger cancel refreshes locked balance before enabling retry', (
    tester,
  ) async {
    _proposeSendSucceeds = true;
    final sync = _CancelRecoverySyncNotifier();
    await tester.pumpWidget(
      _cancelRecoveryApp(sync, signerKind: HardwareSignerKind.ledger),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MobileSendScreen)),
    );
    await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
    await tester.pumpAndSettle();
    expect(_proposeCalls, 1);

    sync.publishLockedBalance();
    await tester.pumpAndSettle();
    _discardGate = Completer<void>();
    sync.refreshGate = Completer<void>();
    await tester.tap(find.byKey(const ValueKey('mobile_send_ledger_cancel')));
    await tester.pumpAndSettle();
    expect(find.text('Review Send'), findsOneWidget);
    expect(_confirmButton(tester).onPressed, isNull);
    expect(sync.refreshCalls, 0);
    expect(container.read(externalActionGuardProvider).activeHoldCount, 1);

    _discardGate!.complete();
    await tester.pumpAndSettle();
    expect(sync.refreshCalls, 1);
    expect(_confirmButton(tester).onPressed, isNull);
    expect(container.read(externalActionGuardProvider).activeHoldCount, 1);
    expect(_proposeCalls, 1);

    sync.refreshGate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Not enough ZEC'), findsNothing);
    expect(find.text('Confirm with Ledger'), findsOneWidget);
    expect(_confirmButton(tester).onPressed, isNotNull);
    expect(container.read(externalActionGuardProvider).activeHoldCount, 0);
    await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
    await tester.pumpAndSettle();
    expect(find.text('ledger sign'), findsOneWidget);
    expect(_proposeCalls, 2);
  });

  testWidgets(
    'Keystone release failure retries cleanup without a new proposal',
    (tester) async {
      _proposeSendSucceeds = true;
      final sync = _CancelRecoverySyncNotifier();
      await tester.pumpWidget(_cancelRecoveryApp(sync));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
      await tester.pumpAndSettle();
      sync.publishLockedBalance();
      _discardFails = true;
      await tester.tap(
        find.byKey(const ValueKey('mobile_send_keystone_cancel')),
      );
      await tester.pumpAndSettle();
      expect(_discardCalls, 3);
      expect(sync.refreshCalls, 0);
      expect(_proposeCalls, 1);
      expect(find.text('Confirm with Keystone'), findsNothing);
      expect(find.text('Try again'), findsOneWidget);
      expect(
        find.text('Could not finish cancellation. Try again.'),
        findsOneWidget,
      );

      _discardFails = false;
      await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
      await tester.pumpAndSettle();
      expect(_discardCalls, 4);
      expect(sync.refreshCalls, 1);
      expect(_proposeCalls, 1);
      expect(find.text('Confirm with Keystone'), findsOneWidget);
      expect(_confirmButton(tester).onPressed, isNotNull);
    },
  );

  testWidgets('Keystone cancel keeps retry gated when balance refresh fails', (
    tester,
  ) async {
    _proposeSendSucceeds = true;
    final sync = _CancelRecoverySyncNotifier()..refreshFails = true;
    await tester.pumpWidget(_cancelRecoveryApp(sync));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
    await tester.pumpAndSettle();
    sync.publishLockedBalance();
    await tester.tap(find.byKey(const ValueKey('mobile_send_keystone_cancel')));
    await tester.pumpAndSettle();
    expect(_discardCalls, 1);
    expect(sync.refreshCalls, 1);
    expect(find.text('Confirm with Keystone'), findsNothing);
    expect(find.text('Try again'), findsOneWidget);
    expect(_proposeCalls, 1);

    sync.refreshFails = false;
    await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
    await tester.pumpAndSettle();
    expect(sync.refreshCalls, 2);
    expect(find.text('Confirm with Keystone'), findsOneWidget);
    expect(_proposeCalls, 1);
  });

  for (final refreshFailure in [false, true]) {
    for (final systemBack in [false, true]) {
      testWidgets('pending cancellation blocks exit until cleanup succeeds '
          '(refreshFailure=$refreshFailure, systemBack=$systemBack)', (
        tester,
      ) async {
        _proposeSendSucceeds = true;
        final sync = _CancelRecoverySyncNotifier();
        await tester.pumpWidget(_cancelRecoveryApp(sync));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
        await tester.pumpAndSettle();
        sync.publishLockedBalance();
        _discardFails = !refreshFailure;
        sync.refreshFails = refreshFailure;
        await tester.tap(
          find.byKey(const ValueKey('mobile_send_keystone_cancel')),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('Could not finish cancellation. Try again.'),
          findsOneWidget,
        );
        expect(find.bySemanticsLabel('Back'), findsNothing);
        expect(
          tester
              .widget<AppButton>(
                find.byKey(const ValueKey('mobile_send_cancel')),
              )
              .onPressed,
          isNull,
        );
        final discardsBeforeRetry = _discardCalls;
        final refreshesBeforeRetry = sync.refreshCalls;
        if (systemBack) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.tap(find.byKey(const ValueKey('mobile_send_cancel')));
        }
        await tester.pumpAndSettle();
        expect(find.text('Review Send'), findsOneWidget);
        expect(find.text('home'), findsNothing);
        expect(_discardCalls, discardsBeforeRetry);
        expect(sync.refreshCalls, refreshesBeforeRetry);

        _discardFails = false;
        sync.refreshFails = false;
        await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
        await tester.pumpAndSettle();
        expect(_discardCalls, discardsBeforeRetry + 1);
        expect(sync.refreshCalls, refreshesBeforeRetry + 1);
        expect(_proposeCalls, 1);
        expect(find.text('Confirm with Keystone'), findsOneWidget);
        expect(find.bySemanticsLabel('Back'), findsOneWidget);
        expect(
          tester
              .widget<AppButton>(
                find.byKey(const ValueKey('mobile_send_cancel')),
              )
              .onPressed,
          isNotNull,
        );
        if (systemBack) {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(find.text('Review Send'), findsNothing);
        } else {
          await tester.tap(find.byKey(const ValueKey('mobile_send_cancel')));
          await tester.pumpAndSettle();
          expect(find.text('home'), findsOneWidget);
        }
      });
    }
  }

  testWidgets('Keystone cancel requotes Max only after inputs are released', (
    tester,
  ) async {
    _proposeSendSucceeds = true;
    final sync = _CancelRecoverySyncNotifier();
    await tester.pumpWidget(_cancelRecoveryApp(sync, isMaxMode: true));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
    await tester.pumpAndSettle();
    final initialMaxCalls = _estimateSendMaxCalls;
    sync.publishLockedBalance();
    await tester.pumpAndSettle();
    expect(_estimateSendMaxCalls, initialMaxCalls);

    _discardGate = Completer<void>();
    await tester.tap(find.byKey(const ValueKey('mobile_send_keystone_cancel')));
    await tester.pumpAndSettle();
    expect(_estimateSendMaxCalls, initialMaxCalls);
    expect(_confirmButton(tester).onPressed, isNull);
    _discardGate!.complete();
    await tester.pumpAndSettle();
    expect(_estimateSendMaxCalls, greaterThan(initialMaxCalls));
    expect(find.text('Confirm with Keystone'), findsOneWidget);
    expect(_confirmButton(tester).onPressed, isNotNull);
  });

  testWidgets('a failed proposal gives the busy-surface hold back', (
    tester,
  ) async {
    _proposeSendSucceeds = false;

    await tester.pumpWidget(_sendFlowRouterApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile_send_open_from_home')));
    await tester.pumpAndSettle();
    await _toReviewStep(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MobileSendScreen)),
    );

    await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
    await tester.pumpAndSettle();

    expect(find.text('status can pop'), findsNothing);
    expect(container.read(externalActionGuardProvider).activeHoldCount, 0);
  });

  testWidgets('route-step review ignores back while preparing send', (
    tester,
  ) async {
    final proposalCompleter = Completer<ProposalResult>();
    _proposeSendCompleter = proposalCompleter;
    addTearDown(() {
      if (!proposalCompleter.isCompleted) {
        proposalCompleter.completeError(StateError('test ended'));
      }
      _proposeSendCompleter = null;
    });

    await tester.pumpWidget(_sendFlowRouterApp());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mobile_send_open_from_home')));
    await tester.pumpAndSettle();

    await _toReviewStep(tester);
    await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
    await tester.pump();

    expect(find.text('Preparing...'), findsOneWidget);
    expect(find.bySemanticsLabel('Back'), findsNothing);
    expect(_sendRouteCanPop(tester), isFalse);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.text('Review Send'), findsOneWidget);
    expect(find.text('Preparing...'), findsOneWidget);

    proposalCompleter.complete(
      ProposalResult(
        proposalId: BigInt.from(1),
        needsSaplingParams: false,
        feeZatoshi: BigInt.from(10000),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('status can pop'), findsOneWidget);
  });

  testWidgets('recipient step gates Continue on a valid address', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    expect(find.text('Select Recipient'), findsOneWidget);
    expect(find.text('Scan a QR Code'), findsOneWidget);
    // The unfocused empty state carries no Continue button.
    expect(find.byKey(const ValueKey('mobile_send_continue')), findsNothing);
    expect(find.text('Paste'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('mobile_send_address_field')));
    await tester.pumpAndSettle();
    expect(find.text('Paste'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_send_recipient_focus_scrim')),
      findsOneWidget,
    );
    expect(find.text('Enter address to continue'), findsOneWidget);
    final focusedContinue = tester.widget<AppButton>(
      find.byKey(const ValueKey('mobile_send_continue')),
    );
    expect(focusedContinue.onPressed, isNull);

    await _enterAddress(tester, _invalidAddress);
    expect(find.text('Invalid address'), findsOneWidget);

    await _enterAddress(tester, _shieldedAddress);
    expect(find.text('Invalid address'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
    await tester.pumpAndSettle();
    expect(find.text('Enter Amount'), findsOneWidget);
  });

  testWidgets('an address for another network says so and gates continue', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mobile_send_address_field')));
    await tester.pumpAndSettle();

    await _enterAddress(tester, _otherNetworkAddress);

    expect(
      _lastValidateNetwork,
      kZcashDefaultNetworkName,
      reason: 'validation has to be asked about the network we actually pay on',
    );
    expect(find.text(testL10n.sendRecipientWrongNetwork), findsOneWidget);
    expect(
      find.text('Invalid address'),
      findsNothing,
      reason: 'the address is well-formed, so "invalid" would misdirect',
    );
    expect(
      tester
          .widget<AppButton>(find.byKey(const ValueKey('mobile_send_continue')))
          .onPressed,
      isNull,
      reason: 'continue stays gated exactly as for any unusable address',
    );

    await _enterAddress(tester, _shieldedAddress);
    expect(find.text(testL10n.sendRecipientWrongNetwork), findsNothing);
  });

  for (final closed in [false, true]) {
    testWidgets('a Sapling address with the pool closed: $closed', (
      tester,
    ) async {
      await tester.pumpWidget(_app(postQuantumActive: closed));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mobile_send_address_field')));
      await tester.pumpAndSettle();
      await _enterAddress(tester, _saplingAddress);

      expect(
        find.text(testL10n.sendRecipientSaplingClosed),
        closed ? findsOneWidget : findsNothing,
      );
      expect(
        tester
            .widget<AppButton>(
              find.byKey(const ValueKey('mobile_send_continue')),
            )
            .onPressed,
        closed ? isNull : isNotNull,
      );
    });
  }

  testWidgets('recipient step names a matched saved contact', (tester) async {
    await tester.pumpWidget(
      _app(
        contacts: const [
          AddressBookContact(
            id: 'alice',
            label: 'Alice',
            network: AddressBookNetwork.zcash,
            address: _shieldedAddress,
            profilePictureId: 'default',
            createdAtMs: 0,
            updatedAtMs: 0,
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mobile_send_address_field')));
    await tester.pumpAndSettle();

    await _enterAddress(tester, _invalidAddress);
    // The error owns the reserved line; no match indicator alongside it.
    expect(find.text('Invalid address'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_send_address_contact_match')),
      findsNothing,
    );

    await _enterAddress(tester, _shieldedAddress);
    expect(find.text('Invalid address'), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_send_address_contact_match')),
        matching: find.text('Alice'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('scan result fills the recipient on the current send screen', (
    tester,
  ) async {
    var scannerOpenCount = 0;
    await tester.pumpWidget(
      _app(
        openScanner: (_, {required String networkName}) async {
          scannerOpenCount++;
          return const SendScanAddress(_shieldedAddress);
        },
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Scan a QR Code'));
    await tester.pumpAndSettle();

    expect(scannerOpenCount, 1);
    expect(find.text('Select Recipient'), findsOneWidget);
    expect(find.text('scanner'), findsNothing);
    final editable = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_send_address_field')),
        matching: find.byType(EditableText),
      ),
    );
    expect(editable.controller.text, _shieldedAddress);
    expect(find.text('Continue'), findsOneWidget);
  });

  testWidgets('the Send scanner refuses a batch and accepts the next QR', (
    tester,
  ) async {
    final controller = MobileScannerController(autoStart: false);
    addTearDown(controller.dispose);
    controller.value = controller.value.copyWith(
      isInitialized: true,
      isRunning: true,
    );
    var addressChecks = 0;
    await tester.pumpWidget(
      _app(
        initialRecipient: _transparentAddress,
        precheck: _readyPaymentRequestPrecheck(),
        openScanner: (context, {required String networkName}) =>
            showMobileSendScanSheet(
              context,
              networkName: networkName,
              controller: controller,
              resolve: (_) async {
                addressChecks++;
                return const MobileScanOutcome.accepted(_shieldedAddress);
              },
            ),
      ),
    );
    await tester.pumpAndSettle();
    final state = ProviderScope.containerOf(
      tester.element(find.byType(MobileSendScreen)),
    );
    final recipient = tester
        .widget<EditableText>(
          find.descendant(
            of: find.byKey(const ValueKey('mobile_send_address_field')),
            matching: find.byType(EditableText),
          ),
        )
        .controller;

    await tester.tap(find.text('Scan a QR Code'));
    await tester.pumpAndSettle();

    void scan(String raw) => tester
        .widget<PlainQrScannerView>(find.byType(PlainQrScannerView))
        .onComplete(raw);

    scan(
      'zcash:$_shieldedAddress?amount=0.25'
      '&address.1=$_transparentAddress&amount.1=0.5',
    );
    await tester.pumpAndSettle();

    expect(
      find.text(testL10n.sendScanMultipleRecipientsUnsupported),
      findsOneWidget,
    );
    expect(find.byType(PlainQrScannerView), findsOneWidget);
    expect(recipient.text, _transparentAddress);
    expect(state.read(paymentRequestFlowProvider), isNull);
    expect(addressChecks, 0);

    scan('zcash:$_shieldedAddress?amount=0.25&memo=aGk_');
    await tester.pumpAndSettle();

    expect(addressChecks, 1);
    expect(find.byType(PlainQrScannerView), findsNothing);
    final prefill = state.read(paymentRequestFlowProvider)?.prefill;
    expect(prefill?.address, _shieldedAddress);
    expect(prefill?.amountText, '0.25');
    expect(prefill?.memoText, 'hi?');
    expect(recipient.text, _transparentAddress);
  });

  testWidgets('a plain address scan says nothing', (tester) async {
    await tester.pumpWidget(
      _app(
        openScanner: (_, {required String networkName}) async =>
            const SendScanAddress(_shieldedAddress),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Scan a QR Code'));
    await tester.pumpAndSettle();

    for (final downgrade in SendScanDowngrade.values) {
      expect(
        find.text(sendScanDowngradeMessage(testL10n, downgrade)!),
        findsNothing,
        reason: '$downgrade',
      );
    }
  });

  testWidgets(
    'scanning a payment request opens the card instead of the composer',
    (tester) async {
      await tester.pumpWidget(
        _app(
          precheck: _readyPaymentRequestPrecheck(),
          openScanner: (_, {required String networkName}) async =>
              SendScanPaymentRequest(
                const SendPrefillArgs(
                  id: 'payment-qr-1',
                  source: kPaymentUriPrefillSource,
                  address: _shieldedAddress,
                  amountText: '0.25',
                  label: 'Coffee shop',
                ),
              ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Scan a QR Code'));
      await tester.pumpAndSettle();

      // The request is answered on the card, over the send screen.
      expect(
        find.byKey(const ValueKey('payment_request_continue')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('payment_request_requester')),
            )
            .data,
        contains('Coffee shop'),
      );

      // Nothing leaked into the composer behind it.
      final editable = tester.widget<EditableText>(
        find.descendant(
          of: find.byKey(const ValueKey('mobile_send_address_field')),
          matching: find.byType(EditableText),
        ),
      );
      expect(editable.controller.text, isEmpty);
    },
  );

  group('a payment link in the address field', () {
    const link = 'zcash:$_shieldedAddress?amount=0.25&label=Coffee%20shop';
    const batch =
        'zcash:$_shieldedAddress?amount=0.1'
        '&address.1=$_transparentAddress&amount.1=0.2';

    Finder addressInput() => find.descendant(
      of: find.byKey(const ValueKey('mobile_send_address_field')),
      matching: find.byType(EditableText),
    );

    String fieldText(WidgetTester tester) =>
        tester.widget<EditableText>(addressInput()).controller.text;

    Future<void> pumpScreen(WidgetTester tester) async {
      await tester.pumpWidget(_app(precheck: _readyPaymentRequestPrecheck()));
      await tester.pumpAndSettle();
    }

    void mockClipboard(WidgetTester tester, [String text = link]) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => switch (call.method) {
          'Clipboard.getData' => {'text': text},
          'Clipboard.hasStrings' => {'value': true},
          _ => null,
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
    }

    /// The card leads with the same check an incoming link gets, but a pasted
    /// link has no original QR to scan, so reviewing it is the way on.
    void expectPastedLinkWarning() {
      expect(
        find.byKey(const ValueKey('external_request_warning')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('payment_request_scan')), findsNothing);
      expect(
        find.byKey(const ValueKey('payment_request_link_details')),
        findsOneWidget,
      );
    }

    testWidgets('Paste opens it as a pasted link', (tester) async {
      mockClipboard(tester);
      await pumpScreen(tester);

      await tester.tap(find.byKey(const ValueKey('mobile_send_address_field')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paste'));
      await tester.pumpAndSettle();

      expectPastedLinkWarning();
      expect(fieldText(tester), isEmpty);
    });

    testWidgets('the Paste button refuses a batch and keeps the field empty', (
      tester,
    ) async {
      mockClipboard(tester, batch);
      await pumpScreen(tester);

      await tester.tap(addressInput());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paste'));
      await tester.pumpAndSettle();

      expect(
        find.text(testL10n.sendScanMultipleRecipientsUnsupported),
        findsOneWidget,
      );
      expect(fieldText(tester), isEmpty);
      expect(
        find.byKey(const ValueKey('external_request_warning')),
        findsNothing,
      );
    });

    testWidgets('long-press Paste refuses a batch and keeps the draft', (
      tester,
    ) async {
      mockClipboard(tester, batch);
      await tester.pumpWidget(
        _app(
          initialRecipient: _shieldedAddress,
          initialAmount: '0.75',
          initialAmountReady: true,
          initialMemo: 'Existing memo',
          isPaymentRequest: true,
          precheck: _readyPaymentRequestPrecheck(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.pumpAndSettle();

      await tester.longPress(addressInput());
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(TextSelectionToolbarTextButton, 'Paste'),
      );
      await tester.pumpAndSettle();

      expect(
        find.text(testL10n.sendScanMultipleRecipientsUnsupported),
        findsOneWidget,
      );
      expect(fieldText(tester), _shieldedAddress);
      expect(
        find.byKey(const ValueKey('external_request_warning')),
        findsNothing,
      );

      await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
      await tester.pumpAndSettle();
      final amount = tester.widget<EditableText>(
        find.descendant(
          of: find.byKey(const ValueKey('mobile_send_amount_input')),
          matching: find.byType(EditableText),
        ),
      );
      expect(amount.controller.text, '0.75');
      await tester.tap(find.byKey(const ValueKey('mobile_send_review_button')));
      await tester.pumpAndSettle();
      expect(find.text('Existing memo'), findsOneWidget);
    });

    testWidgets('pasting from the long-press menu opens it too', (
      tester,
    ) async {
      mockClipboard(tester);
      await pumpScreen(tester);

      await tester.longPress(addressInput());
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(TextSelectionToolbarTextButton, 'Paste'),
      );
      await tester.pumpAndSettle();

      expectPastedLinkWarning();
      expect(fieldText(tester), isEmpty);
    });

    testWidgets('pasting it into the field opens the card', (tester) async {
      await pumpScreen(tester);

      await _enterAddress(tester, link);

      expectPastedLinkWarning();
      expect(fieldText(tester), isEmpty);
    });

    testWidgets('a link that names only an address leaves the address', (
      tester,
    ) async {
      await pumpScreen(tester);

      await _enterAddress(tester, 'zcash:$_shieldedAddress');

      expect(fieldText(tester), _shieldedAddress);
      expect(
        find.byKey(const ValueKey('external_request_warning')),
        findsNothing,
      );
      expect(find.text('Invalid address'), findsNothing);
    });

    testWidgets('an edit that completes a link opens it', (tester) async {
      await pumpScreen(tester);

      await _enterAddress(tester, link.substring(1));
      await _enterAddress(tester, link);

      expectPastedLinkWarning();
      expect(fieldText(tester), isEmpty);
    });

    testWidgets('a link that is not a request or an address says so', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          // Rust refuses a `zcash:` link as an address.
          validateAddress: ({required address, required network}) async =>
              const AddressValidationResult(
                isValid: false,
                addressType: '',
                wrongNetwork: false,
              ),
        ),
      );
      await tester.pumpAndSettle();

      await _enterAddress(tester, 'zcash:?amount=0.25');

      expect(
        find.text(testL10n.sendRecipientUnreadableRequestLink),
        findsOneWidget,
      );
    });
  });

  testWidgets(
    'recipient focus keeps the address field mounted and stationary',
    (tester) async {
      await tester.pumpWidget(
        _app(viewPadding: const EdgeInsets.only(top: 55, bottom: 34)),
      );
      await tester.pumpAndSettle();

      final fieldFinder = find.byKey(
        const ValueKey('mobile_send_address_field'),
      );
      final fieldLayerFinder = find.byKey(
        const ValueKey('mobile_send_recipient_field_layer'),
      );
      final groupFinder = find.byKey(
        const ValueKey('mobile_send_address_field_group'),
      );
      final scanRowFinder = find.byKey(const ValueKey('mobile_send_scan_row'));
      final inputFinder = find.descendant(
        of: fieldFinder,
        matching: find.byType(EditableText),
      );
      final fieldLayerElementBeforeFocus = tester.element(fieldLayerFinder);
      final inputElementBeforeFocus = tester.element(inputFinder);
      final rectBeforeFocus = tester.getRect(fieldFinder);
      final groupRectBeforeFocus = tester.getRect(groupFinder);
      final scanRowRectBeforeFocus = tester.getRect(scanRowFinder);
      expect(
        tester.widget<EditableText>(inputFinder).focusNode.hasFocus,
        isFalse,
      );

      await tester.tap(find.byKey(const ValueKey('mobile_send_address_field')));
      await tester.pumpAndSettle();

      expect(fieldFinder, findsOneWidget);
      expect(inputFinder, findsOneWidget);
      expect(
        tester.element(fieldLayerFinder),
        same(fieldLayerElementBeforeFocus),
      );
      expect(tester.element(inputFinder), same(inputElementBeforeFocus));
      expect(
        tester.widget<EditableText>(inputFinder).focusNode.hasFocus,
        isTrue,
      );
      final focusedDecoration = _fieldDecoration(tester, fieldFinder);
      final focusedBorder = focusedDecoration.border as Border;
      expect(focusedBorder.top.color, const Color(0x00000000));
      expect(focusedDecoration.boxShadow, isEmpty);
      expect(tester.getRect(fieldFinder), rectBeforeFocus);
      expect(tester.getRect(groupFinder), groupRectBeforeFocus);
      expect(tester.getRect(scanRowFinder), scanRowRectBeforeFocus);
      expect(tester.getSize(fieldFinder).height, AppInputSizing.height);
      expect(
        find.byKey(const ValueKey('mobile_send_recipient_focus_address_layer')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('mobile_send_address_field_placeholder')),
        findsNothing,
      );

      final fieldRect = tester.getRect(fieldFinder);
      final scrimRect = tester.getRect(
        find.byKey(const ValueKey('mobile_send_recipient_focus_scrim')),
      );
      expect(scrimRect, Offset.zero & const Size(520, 1100));
      expect(scrimRect.top, lessThan(fieldRect.top));
      expect(scrimRect.bottom, greaterThan(fieldRect.bottom));
    },
  );

  for (final dark in [false, true]) {
    for (final recipient in [
      'unnamed',
      'contact',
      'own account',
      'shielded contact',
      'invalid',
      'native TEX',
    ]) {
      testWidgets('recipient focus dims labels below a separate option card: '
          '$recipient, ${dark ? 'dark' : 'light'}', (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          final theme = dark ? AppThemeData.dark : AppThemeData.light;
          final address = switch (recipient) {
            'shielded contact' => _shieldedAddress,
            'invalid' => _invalidAddress,
            'native TEX' => _texAddress,
            _ => _transparentAddress,
          };
          final hasOption = address == _transparentAddress;
          final hasName =
              recipient == 'contact' ||
              recipient == 'own account' ||
              recipient == 'shielded contact';
          final captureKey = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: captureKey,
              child: _app(
                theme: theme,
                initialRecipient: address,
                contacts: [
                  if (recipient == 'contact' || recipient == 'shielded contact')
                    AddressBookContact(
                      id: 'focus-contact',
                      label: 'Exchange deposit',
                      network: AddressBookNetwork.zcash,
                      address: address,
                      profilePictureId: 'pfp-02',
                      createdAtMs: 0,
                      updatedAtMs: 0,
                    ),
                ],
                ownAccounts: {
                  if (recipient == 'own account')
                    address: const AccountInfo(
                      uuid: 'account-1',
                      name: 'First account',
                      order: 0,
                    ),
                },
              ),
            ),
          );
          await tester.pumpAndSettle();
          final field = find.byKey(const ValueKey('mobile_send_address_field'));
          final input = find.descendant(
            of: field,
            matching: find.byType(EditableText),
          );
          final group = find.byKey(
            const ValueKey('mobile_send_address_field_group'),
          );
          final option = find.byKey(
            const ValueKey('send_transparent_inputs_checkbox'),
          );
          Future<List<int>> pixelsAt(List<Offset> positions) async {
            return (await tester.runAsync(() async {
              final boundary =
                  captureKey.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary;
              final image = await boundary.toImage(pixelRatio: 1);
              try {
                final data = (await image.toByteData(
                  format: ImageByteFormat.rawRgba,
                ))!;
                return positions.map((position) {
                  final offset =
                      (position.dy.floor() * image.width +
                          position.dx.floor()) *
                      4;
                  return Color.fromARGB(
                    data.getUint8(offset + 3),
                    data.getUint8(offset),
                    data.getUint8(offset + 1),
                    data.getUint8(offset + 2),
                  ).toARGB32();
                }).toList();
              } finally {
                image.dispose();
              }
            }))!;
          }

          final fieldBefore = tester.getRect(field);
          final groupBefore = tester.getRect(group);
          final inputElement = tester.element(input);
          final label = hasName
              ? find.byKey(const ValueKey('mobile_send_address_contact_match'))
              : recipient == 'invalid'
              ? find.text(testL10n.sendInvalidAddress)
              : null;
          Offset? labelInkPoint;
          int? labelInkColor;
          if (label != null) {
            final rect = tester.getRect(label);
            final points = <Offset>[
              for (var y = rect.top.ceil(); y < rect.bottom; y += 2)
                for (
                  var x = (rect.left + (hasName ? 24 : 0)).ceil();
                  x < rect.right && x < rect.left + 180;
                  x += 2
                )
                  Offset(x.toDouble(), y.toDouble()),
            ];
            final pixels = await pixelsAt(points);
            final background = theme.colors.background.window.toARGB32();
            var strongestContrast = 0;
            for (var i = 0; i < pixels.length; i++) {
              var contrast = 0;
              for (final shift in [0, 8, 16]) {
                contrast +=
                    (((pixels[i] >> shift) & 255) -
                            ((background >> shift) & 255))
                        .abs();
              }
              if (contrast > strongestContrast) {
                strongestContrast = contrast;
                labelInkPoint = points[i];
                labelInkColor = pixels[i];
              }
            }
            expect(strongestContrast, greaterThan(0));
          }
          await tester.tap(field);
          await tester.pumpAndSettle();
          expect(tester.element(input), same(inputElement));
          expect(tester.getRect(field), fieldBefore);
          expect(tester.getRect(group), groupBefore);
          expect(
            find.byKey(const ValueKey('mobile_send_address_contact_match')),
            hasName ? findsOneWidget : findsNothing,
          );
          expect(option, hasOption ? findsOneWidget : findsNothing);
          final card = find.byKey(
            const ValueKey('mobile_send_transparent_inputs_card'),
          );
          expect(card, hasOption ? findsOneWidget : findsNothing);
          if (hasOption) {
            final cardRect = tester.getRect(card);
            expect(cardRect.left, fieldBefore.left);
            expect(cardRect.right, fieldBefore.right);
            expect(cardRect.top, greaterThan(fieldBefore.bottom));
            if (label != null) {
              expect(cardRect.top, greaterThan(tester.getRect(label).bottom));
            }
            expect(
              tester
                  .getTopLeft(
                    find.byKey(const ValueKey('mobile_send_scan_row')),
                  )
                  .dy,
              greaterThanOrEqualTo(cardRect.bottom),
            );
          }
          if (labelInkPoint != null) {
            final expected = Color.alphaBlend(
              theme.colors.background.neutralScrim,
              Color(labelInkColor!),
            ).toARGB32();
            final actual = (await pixelsAt([labelInkPoint])).single;
            for (final shift in [0, 8, 16, 24]) {
              expect(
                (actual >> shift) & 255,
                closeTo((expected >> shift) & 255, 1),
              );
            }
          }

          final window = theme.colors.background.window.toARGB32();
          final dimmedWindow = Color.alphaBlend(
            theme.colors.background.neutralScrim,
            theme.colors.background.window,
          ).toARGB32();
          final outside = const Offset(1, 500);
          final supportingGap = Offset(
            groupBefore.right - 2,
            fieldBefore.bottom + 2,
          );
          final cardColor = theme.colors.background.ground.toARGB32();
          final positions = [
            outside,
            supportingGap,
            if (hasOption)
              tester.getRect(option).bottomLeft + const Offset(2, -2),
          ];
          expect(await pixelsAt(positions), [
            dimmedWindow,
            dimmedWindow,
            if (hasOption) cardColor,
          ]);

          if (hasOption) {
            await tester.tap(option);
            await tester.pumpAndSettle();
            expect(
              tester.widget<EditableText>(input).focusNode.hasFocus,
              isTrue,
            );
            expect(
              tester.getSemantics(option).flagsCollection.isChecked,
              CheckedState.isTrue,
            );
            expect(await pixelsAt(positions), [
              dimmedWindow,
              dimmedWindow,
              cardColor,
            ]);
          }
          {
            await tester.tapAt(labelInkPoint ?? supportingGap);
            await tester.pumpAndSettle();
            expect(
              tester.widget<EditableText>(input).focusNode.hasFocus,
              isFalse,
            );
            await tester.tap(field);
            await tester.pumpAndSettle();
          }
          await tester.tapAt(outside);
          await tester.pumpAndSettle();
          expect(
            tester.widget<EditableText>(input).focusNode.hasFocus,
            isFalse,
          );
          expect(tester.getRect(field), fieldBefore);
          expect(tester.getRect(group), groupBefore);
          expect(await pixelsAt([outside, supportingGap]), [window, window]);
        } finally {
          semantics.dispose();
        }
      });
    }
  }

  testWidgets(
    'a late contact label preserves focus and separates the option card',
    (tester) async {
      final contacts = Completer<List<AddressBookContact>>();
      await tester.pumpWidget(
        _app(initialRecipient: _transparentAddress, contacts: contacts.future),
      );
      await tester.pumpAndSettle();
      final field = find.byKey(const ValueKey('mobile_send_address_field'));
      final input = find.descendant(
        of: field,
        matching: find.byType(EditableText),
      );
      final label = find.byKey(
        const ValueKey('mobile_send_address_contact_match'),
      );
      final card = find.byKey(
        const ValueKey('mobile_send_transparent_inputs_card'),
      );
      final inputElement = tester.element(input);
      await tester.tap(field);
      await tester.pumpAndSettle();
      final editable = tester.widget<EditableText>(input);
      editable.controller.selection = const TextSelection.collapsed(offset: 4);
      final cardBefore = tester.getRect(card);
      expect(label, findsNothing);
      contacts.complete(const [
        AddressBookContact(
          id: 'late-contact',
          label: 'Exchange deposit',
          network: AddressBookNetwork.zcash,
          address: _transparentAddress,
          profilePictureId: 'pfp-02',
          createdAtMs: 0,
          updatedAtMs: 0,
        ),
      ]);
      await tester.pumpAndSettle();
      expect(label, findsOneWidget);
      expect(tester.element(input), same(inputElement));
      expect(editable.focusNode.hasFocus, isTrue);
      expect(
        editable.controller.selection,
        const TextSelection.collapsed(offset: 4),
      );
      expect(tester.getRect(card).top, greaterThan(cardBefore.top));
      expect(
        tester.getRect(card).top,
        greaterThan(tester.getRect(label).bottom),
      );
      expect(
        tester
            .getTopLeft(find.byKey(const ValueKey('mobile_send_scan_row')))
            .dy,
        greaterThanOrEqualTo(tester.getRect(card).bottom),
      );
      await tester.tapAt(tester.getRect(label).center);
      await tester.pumpAndSettle();
      expect(editable.focusNode.hasFocus, isFalse);
      expect(
        editable.controller.selection,
        const TextSelection.collapsed(offset: 4),
      );
    },
  );

  for (final (name, padding) in [
    ('ordinary phone', const EdgeInsets.only(top: 55, bottom: 34)),
    ('right inset', const EdgeInsets.fromLTRB(0, 24, 72, 20)),
    ('left inset', const EdgeInsets.fromLTRB(72, 24, 0, 20)),
    ('asymmetric insets', const EdgeInsets.fromLTRB(12, 24, 72, 20)),
  ]) {
    for (final keyboardHeight in [0.0, 320.0]) {
      testWidgets(
        'recipient overlay aligns with safe content: $name, keyboard $keyboardHeight',
        (tester) async {
          tester.view.viewInsets = FakeViewPadding(bottom: keyboardHeight);
          addTearDown(tester.view.resetViewInsets);
          await tester.pumpWidget(_app(viewPadding: padding));
          await tester.pumpAndSettle();

          final field = find.byKey(const ValueKey('mobile_send_address_field'));
          final input = find.descendant(
            of: field,
            matching: find.byType(EditableText),
          );
          final paste = find.byKey(const ValueKey('mobile_send_address_paste'));
          final clear = find.byKey(const ValueKey('mobile_send_address_clear'));
          final continueButton = find.byKey(
            const ValueKey('mobile_send_continue'),
          );
          final scanRect = tester.getRect(
            find.byKey(const ValueKey('mobile_send_scan_row')),
          );
          final restingField = tester.getRect(field);
          final inputElement = tester.element(input);
          expect(restingField.left, scanRect.left);
          expect(restingField.right, scanRect.right);
          if (name == 'ordinary phone') {
            // Preserve the existing geometry when horizontal insets are zero.
            expect(restingField.left, kMobilePageMargin);
            expect(restingField.right, 520 - kMobilePageMargin);
          }
          expect(paste, findsNothing);

          await tester.tap(field);
          await tester.pumpAndSettle();

          expect(tester.element(input), same(inputElement));
          expect(tester.getRect(field), restingField);
          final pasteRect = tester.getRect(paste);
          expect(pasteRect.left, greaterThanOrEqualTo(scanRect.left));
          expect(pasteRect.right, lessThanOrEqualTo(scanRect.right));
          expect(paste.hitTestable(), findsOneWidget);
          final focusedFooter = tester.getRect(continueButton);
          expect(focusedFooter.left, scanRect.left);
          expect(focusedFooter.right, scanRect.right);

          await _enterAddress(tester, _shieldedAddress);

          final clearRect = tester.getRect(clear);
          expect(clearRect.left, greaterThanOrEqualTo(scanRect.left));
          expect(clearRect.right, lessThanOrEqualTo(scanRect.right));
          expect(clear.hitTestable(), findsOneWidget);

          await tester.tap(
            find.byKey(const ValueKey('mobile_send_recipient_focus_scrim')),
          );
          await tester.pumpAndSettle();

          expect(tester.getRect(continueButton).left, focusedFooter.left);
          expect(tester.getRect(continueButton).right, focusedFooter.right);
          expect(tester.getRect(field), restingField);

          await tester.tap(field);
          await tester.pumpAndSettle();
          await tester.tap(clear);
          await tester.pumpAndSettle();

          expect(tester.widget<EditableText>(input).controller.text, isEmpty);
          expect(tester.widget<EditableText>(input).focusNode.hasFocus, isTrue);
          expect(paste.hitTestable(), findsOneWidget);
          expect(tester.getRect(field), restingField);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('recipient focus applies backdrop-only Continue colors', (
    tester,
  ) async {
    final colors = AppThemeData.light.colors;
    final fieldFinder = find.byKey(const ValueKey('mobile_send_address_field'));
    final scrimFinder = find.byKey(
      const ValueKey('mobile_send_recipient_focus_scrim'),
    );

    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    await tester.tap(fieldFinder);
    await tester.pumpAndSettle();

    var decoration = _continueButtonDecoration(tester);
    expect(
      decoration.color,
      Color.alphaBlend(colors.button.disabled.bg, colors.surface.input.primary),
    );

    await _enterAddress(tester, _invalidAddress);
    await tester.tap(scrimFinder);
    await tester.pumpAndSettle();

    decoration = _continueButtonDecoration(tester);
    expect(decoration.color, colors.button.disabled.bg);

    await tester.tap(fieldFinder);
    await tester.pumpAndSettle();
    await _enterAddress(tester, _shieldedAddress);

    decoration = _continueButtonDecoration(tester);
    final focusedEnabledBorder = decoration.shape as StadiumBorder;
    expect(decoration.color, colors.button.primary.bg);
    expect(focusedEnabledBorder.side.color, colors.border.subtleOpacity);
    expect(focusedEnabledBorder.side.width, 1.5);

    await tester.tap(scrimFinder);
    await tester.pumpAndSettle();

    decoration = _continueButtonDecoration(tester);
    final normalEnabledBorder = decoration.shape as StadiumBorder;
    expect(decoration.color, colors.button.primary.bg);
    expect(normalEnabledBorder.side.color, colors.button.primary.border);
    expect(normalEnabledBorder.side.width, 1.5);
  });

  testWidgets('tapping a contact fills its address', (tester) async {
    await tester.pumpWidget(
      _app(
        contacts: const [
          AddressBookContact(
            id: 'alice',
            label: 'Alice',
            network: AddressBookNetwork.zcash,
            address: _shieldedAddress,
            profilePictureId: 'pfp-01',
            createdAtMs: 1,
            updatedAtMs: 1,
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Contacts'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('mobile_send_contact_alice')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
    await tester.pumpAndSettle();
    expect(find.text('Enter Amount'), findsOneWidget);
    expect(find.text('Alice'), findsOneWidget);
  });

  testWidgets('recipient text filters the contacts section', (tester) async {
    await tester.pumpWidget(
      _app(
        contacts: const [
          AddressBookContact(
            id: 'alice',
            label: 'Alice',
            network: AddressBookNetwork.zcash,
            address: _shieldedAddress,
            profilePictureId: 'pfp-01',
            createdAtMs: 1,
            updatedAtMs: 1,
          ),
          AddressBookContact(
            id: 'bob',
            label: 'Bob',
            network: AddressBookNetwork.zcash,
            address: _transparentAddress,
            profilePictureId: 'pfp-02',
            createdAtMs: 1,
            updatedAtMs: 1,
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Contacts'), findsOneWidget);
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Bob'), findsOneWidget);

    await _enterAddress(tester, 'ali');

    expect(find.text('Contacts'), findsOneWidget);
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Bob'), findsNothing);
  });

  testWidgets('a full contact address keeps that contact listed', (
    tester,
  ) async {
    await tester.pumpWidget(_app(contacts: const [_aliceContact]));
    await tester.pumpAndSettle();

    await _enterAddress(tester, _shieldedAddress);

    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_send_contacts_section')),
        matching: find.text('Alice'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('an address start finds the contact past the u1 prefix', (
    tester,
  ) async {
    await tester.pumpWidget(_app(contacts: const [_aliceContact]));
    await tester.pumpAndSettle();

    await _enterAddress(tester, 'u1tes');
    expect(find.text('Alice'), findsNothing);

    await _enterAddress(tester, 'u1test');
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_send_contacts_section')),
        matching: find.text('Alice'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('a contact name search does not report an invalid address', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        contacts: const [_aliceContact],
        validateAddress: ({required address, required network}) async =>
            const AddressValidationResult(
              isValid: false,
              addressType: '',
              wrongNetwork: false,
            ),
      ),
    );
    await tester.pumpAndSettle();

    await _enterAddress(tester, 'ali');
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Invalid address'), findsNothing);

    await _enterAddress(tester, 'zzz');
    expect(find.text('Alice'), findsNothing);
    expect(find.text('Invalid address'), findsOneWidget);
  });

  testWidgets('a saved contact address that is invalid still reports it', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        contacts: const [_aliceContact],
        validateAddress: ({required address, required network}) async =>
            const AddressValidationResult(
              isValid: false,
              addressType: '',
              wrongNetwork: false,
            ),
      ),
    );
    await tester.pumpAndSettle();

    await _enterAddress(tester, _aliceContact.address);
    expect(find.text('Alice'), findsWidgets);
    expect(find.text('Invalid address'), findsOneWidget);
  });

  testWidgets('the address error waits for the lists to load', (tester) async {
    final recents = Completer<List<SendRecentRecipient>>();
    await tester.pumpWidget(
      _app(
        contacts: const [_aliceContact],
        loadRecents: () => recents.future,
        validateAddress: ({required address, required network}) async =>
            const AddressValidationResult(
              isValid: false,
              addressType: '',
              wrongNetwork: false,
            ),
      ),
    );
    await tester.pumpAndSettle();

    await _enterAddress(tester, 'ali');
    expect(find.text('Invalid address'), findsNothing);

    recents.complete(const []);
    await tester.pumpAndSettle();
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Invalid address'), findsNothing);
  });

  testWidgets('recents list recent recipients above contacts', (tester) async {
    await tester.pumpWidget(
      _app(
        contacts: const [_aliceContact],
        ownAccounts: const {
          _otherAccountAddress: AccountInfo(
            uuid: 'account-2',
            name: 'Savings',
            order: 1,
          ),
        },
        recents: const [
          SendRecentRecipient(address: _shieldedAddress, isShielded: true),
          SendRecentRecipient(address: _otherAccountAddress, isShielded: true),
          SendRecentRecipient(address: _transparentAddress, isShielded: false),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final recents = find.byKey(const ValueKey('mobile_send_recents_section'));
    final contacts = find.byKey(const ValueKey('mobile_send_contacts_section'));
    expect(find.text('Recents'), findsOneWidget);
    expect(
      tester.getTopLeft(recents).dy,
      lessThan(tester.getTopLeft(contacts).dy),
    );
    Finder inRecents(String text) =>
        find.descendant(of: recents, matching: find.text(text));
    expect(inRecents('Alice'), findsOneWidget);
    expect(inRecents('Savings'), findsOneWidget);
    // Named rows show the address; only the bare address shows its pool.
    expect(inRecents('Transparent'), findsOneWidget);
    expect(inRecents('Shielded'), findsNothing);
  });

  testWidgets('a bare recent shows its pool with the shared pool label', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        recents: const [
          SendRecentRecipient(address: _shieldedAddress, isShielded: true),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final row = find.byKey(
      const ValueKey('mobile_send_recent_$_shieldedAddress'),
    );
    final badge = tester.widget<PoolBadge>(
      find.descendant(of: row, matching: find.byType(PoolBadge)),
    );
    expect(badge.isShielded, isTrue);
    expect(
      find.descendant(of: row, matching: find.text('Shielded')),
      findsOneWidget,
    );
  });

  testWidgets('a recent sent to another account is found by its name', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        ownAccounts: const {
          _otherAccountAddress: AccountInfo(
            uuid: 'account-2',
            name: 'Savings',
            order: 1,
          ),
        },
        recents: const [
          SendRecentRecipient(address: _otherAccountAddress, isShielded: true),
          SendRecentRecipient(address: _transparentAddress, isShielded: false),
        ],
        validateAddress: ({required address, required network}) async =>
            const AddressValidationResult(
              isValid: false,
              addressType: '',
              wrongNetwork: false,
            ),
      ),
    );
    await tester.pumpAndSettle();

    await _enterAddress(tester, 'sav');

    final recents = find.byKey(const ValueKey('mobile_send_recents_section'));
    expect(
      find.descendant(of: recents, matching: find.text('Savings')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: recents, matching: find.text('Transparent')),
      findsNothing,
    );
    expect(find.text('Invalid address'), findsNothing);
  });

  testWidgets('recents and contacts appear together once recents load', (
    tester,
  ) async {
    final recents = Completer<List<SendRecentRecipient>>();
    await tester.pumpWidget(
      _app(contacts: const [_aliceContact], loadRecents: () => recents.future),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('mobile_send_scan_row')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_send_contacts_section')),
      findsNothing,
    );

    recents.complete(const [
      SendRecentRecipient(address: _transparentAddress, isShielded: false),
    ]);
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('mobile_send_recents_section')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('mobile_send_contacts_section')),
      findsOneWidget,
    );
  });

  testWidgets('a failed recents load still shows contacts', (tester) async {
    await tester.pumpWidget(
      _app(
        contacts: const [_aliceContact],
        loadRecents: () => Future.error(StateError('wallet db busy')),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('mobile_send_recents_section')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('mobile_send_contacts_section')),
      findsOneWidget,
    );
  });

  testWidgets('tapping a recent fills its address', (tester) async {
    await tester.pumpWidget(
      _app(
        recents: const [
          SendRecentRecipient(address: _transparentAddress, isShielded: false),
        ],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_send_recent_$_transparentAddress')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
    await tester.pumpAndSettle();

    expect(find.text('Enter Amount'), findsOneWidget);
  });

  testWidgets('a recent that is a contact keeps its name on a failed send', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        contacts: const [_aliceContact],
        recents: const [
          SendRecentRecipient(address: _shieldedAddress, isShielded: true),
        ],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_send_recent_$_shieldedAddress')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile_send_continue')));
    await tester.pumpAndSettle();
    await _enterAmount(tester, '1.5');
    await tester.tap(find.byKey(const ValueKey('mobile_send_review_button')));
    await tester.pumpAndSettle();
    // The fake Rust API has no proposeSend, so the send fails.
    await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
    await tester.pumpAndSettle();

    expect(find.text('Send failed'), findsNWidgets(2));
    expect(find.textContaining('to Alice'), findsOneWidget);
  });

  testWidgets('an address prefix does not filter contacts', (tester) async {
    await tester.pumpWidget(
      _app(
        contacts: const [
          AddressBookContact(
            id: 'alice',
            label: 'Alice',
            network: AddressBookNetwork.zcash,
            address: _shieldedAddress,
            profilePictureId: 'pfp-01',
            createdAtMs: 1,
            updatedAtMs: 1,
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    await _enterAddress(tester, 'testshielded');

    expect(find.text('Contacts'), findsNothing);
    expect(find.text('Alice'), findsNothing);
  });

  testWidgets('review marks a TEX contact distinctly from transparent', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        contacts: const [
          AddressBookContact(
            id: 'alice',
            label: 'Alice',
            network: AddressBookNetwork.zcash,
            address: _texAddress,
            profilePictureId: 'pfp-01',
            createdAtMs: 1,
            updatedAtMs: 1,
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await _toReviewStep(tester, address: _texAddress);

    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('TEX - ${truncatedAddress(_texAddress)}'), findsOne);
    expect(find.text('Transparent address'), findsNothing);
  });

  testWidgets('review resolves stored contact before matching own accounts', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        accountState: const AccountState(
          accounts: [
            AccountInfo(uuid: 'account-1', name: 'Account 1', order: 0),
            AccountInfo(
              uuid: 'account-2',
              name: 'Savings',
              order: 1,
              profilePictureId: 'pfp-02',
            ),
          ],
          activeAccountUuid: 'account-1',
          activeAddress: 'u1activeaddress',
        ),
        ownAccounts: const {
          _shieldedAddress: AccountInfo(
            uuid: 'account-2',
            name: 'Savings',
            order: 1,
            profilePictureId: 'pfp-02',
          ),
        },
        contacts: const [
          AddressBookContact(
            id: 'alice',
            label: 'Alice',
            network: AddressBookNetwork.zcash,
            address: _shieldedAddress,
            profilePictureId: 'pfp-01',
            createdAtMs: 1,
            updatedAtMs: 1,
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    await _toReviewStep(tester);

    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Savings'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('mobile_send_full_address')));
    await tester.pumpAndSettle();
    expect(find.text('Alice'), findsWidgets);
  });

  testWidgets(
    'review resolves another wallet account when no contact matches',
    (tester) async {
      await tester.pumpWidget(
        _app(
          accountState: const AccountState(
            accounts: [
              AccountInfo(uuid: 'account-1', name: 'Account 1', order: 0),
              AccountInfo(
                uuid: 'account-2',
                name: 'Savings',
                order: 1,
                profilePictureId: 'pfp-02',
              ),
            ],
            activeAccountUuid: 'account-1',
            activeAddress: 'u1activeaddress',
          ),
          ownAccounts: const {
            _shieldedAddress: AccountInfo(
              uuid: 'account-2',
              name: 'Savings',
              order: 1,
              profilePictureId: 'pfp-02',
            ),
          },
        ),
      );
      await tester.pumpAndSettle();

      await _toReviewStep(tester);

      expect(find.text('Savings'), findsOneWidget);
      expect(find.text('Unified address'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('mobile_send_full_address')));
      await tester.pumpAndSettle();
      expect(find.text('Savings'), findsWidgets);
    },
  );

  for (final ownAccount in [false, true]) {
    for (final delayed in [false, true]) {
      testWidgets(
        'amount recipient resolves ${ownAccount ? 'own account' : 'contact'} '
        '${delayed ? 'after loading' : 'from entered address'} on pushed route',
        (tester) async {
          final contacts = Completer<List<AddressBookContact>>();
          final ownAccounts = Completer<Map<String, AccountInfo>>();
          void completeIdentity() {
            contacts.complete(
              ownAccount
                  ? const []
                  : const [
                      AddressBookContact(
                        id: 'alice',
                        label: 'Alice',
                        network: AddressBookNetwork.zcash,
                        address: _shieldedAddress,
                        profilePictureId: 'pfp-01',
                        createdAtMs: 0,
                        updatedAtMs: 0,
                      ),
                    ],
            );
            ownAccounts.complete(const {
              _shieldedAddress: AccountInfo(
                uuid: 'account-2',
                name: 'Savings',
                order: 1,
                profilePictureId: 'pfp-02',
              ),
            });
          }

          if (!delayed) completeIdentity();
          await tester.pumpWidget(
            _sendFlowRouterApp(
              initialLocation: '/send',
              contacts: contacts.future,
              ownAccounts: ownAccounts.future,
            ),
          );
          await tester.pumpAndSettle();
          await _toAmountStep(tester, _shieldedAddress);
          final row = find.byKey(
            const ValueKey('mobile_send_amount_recipient_row'),
          );
          final name = ownAccount ? 'Savings' : 'Alice';
          if (delayed) {
            expect(
              find.descendant(of: row, matching: find.text(name)),
              findsNothing,
            );
            completeIdentity();
            await tester.pumpAndSettle();
          }
          expect(
            find.descendant(of: row, matching: find.text(name)),
            findsOneWidget,
          );
          final picture = tester.widget<AppProfilePicture>(
            find.byKey(const ValueKey('mobile_send_amount_recipient_picture')),
          );
          expect(picture.profilePictureId, ownAccount ? 'pfp-02' : 'pfp-01');
          expect(
            find.descendant(of: row, matching: find.byType(Text)),
            findsNWidgets(2),
          );

          // Going back and entering another address must not retain the name.
          await tester.tap(find.bySemanticsLabel('Back'));
          await tester.pumpAndSettle();
          await _toAmountStep(tester, _transparentAddress);
          expect(
            find.descendant(of: row, matching: find.text(name)),
            findsNothing,
          );
          expect(
            find.descendant(of: row, matching: find.byType(Text)),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('amount step shows animated price loading placeholder', (
    tester,
  ) async {
    await tester.pumpWidget(_amountStepWithPriceLoadingApp());
    await tester.pump();
    await tester.pump();

    final loadingFinder = find.byKey(
      const ValueKey('mobile_send_amount_price_loading'),
    );
    expect(loadingFinder, findsOneWidget);
    expect(tester.getSize(loadingFinder), const Size(48, 12));
    expect(
      find.descendant(
        of: loadingFinder,
        matching: find.byType(AnimatedBuilder),
      ),
      findsOneWidget,
    );

    await tester.pump(const Duration(milliseconds: 600));
    expect(loadingFinder, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('amount step masks the spendable balance in privacy mode', (
    tester,
  ) async {
    final visibleBalance = ZecAmount.fromZatoshi(
      BigInt.from(500000000),
    ).pretty(denomStyle: ZecDenomStyle.upper).toString();
    final balanceRow = find.byKey(
      const ValueKey('mobile_send_amount_balance_row'),
    );

    await tester.pumpWidget(_amountStepWithPriceLoadingApp());
    await tester.pump();
    await tester.pump();
    expect(
      find.descendant(of: balanceRow, matching: find.text(visibleBalance)),
      findsOneWidget,
    );

    await tester.pumpWidget(
      _amountStepWithPriceLoadingApp(privacyModeEnabled: true),
    );
    await tester.pump();
    await tester.pump();
    expect(
      find.descendant(of: balanceRow, matching: find.text('•••••• ZEC')),
      findsOneWidget,
    );
    expect(find.textContaining(visibleBalance), findsNothing);
  });

  testWidgets('amount step masks the confirming amount in privacy mode', (
    tester,
  ) async {
    final receivedWaiting = SpendableWait(
      availableNow: BigInt.from(500000000),
      changeWaiting: BigInt.zero,
      receivedWaiting: BigInt.from(130000000),
      receivedWait: const AvailableIn.minutes(1, 3),
    );

    await tester.pumpWidget(
      _amountStepWithPriceLoadingApp(spendableWait: receivedWaiting),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('+1.3 ZEC in 1–3 min'), findsOneWidget);

    await tester.pumpWidget(
      _amountStepWithPriceLoadingApp(
        privacyModeEnabled: true,
        spendableWait: receivedWaiting,
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('+•••••• ZEC in 1–3 min'), findsOneWidget);
    expect(find.textContaining('1.3'), findsNothing);
  });

  testWidgets('amount input displays a leading zero and keeps the cursor', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await _toAmountStep(tester, _shieldedAddress);
    for (var mode = 0; mode < 2; mode++) {
      if (mode == 1) {
        await tester.tap(
          find.byKey(const ValueKey('mobile_send_amount_mode_toggle')),
        );
        await tester.pumpAndSettle();
      }
      await expectLeadingDecimalInput(
        tester,
        find.byKey(const ValueKey('mobile_send_amount_input')),
        onIncompleteAmount: () {
          expect(find.text('Enter amount to continue'), findsOneWidget);
        },
      );
    }
  });

  testWidgets('amount input preserves a middle selection while editing', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await _toAmountStep(tester, _shieldedAddress);

    final textField = tester.widget<TextField>(
      find.byKey(const ValueKey('mobile_send_amount_input')),
    );
    final formatters = textField.inputFormatters!;
    expect(formatters.first, isA<CommaToDotInputFormatter>());
    final formatter = formatters.last as DecimalAmountInputFormatter;
    expect(formatter.maxFractionDigits, 8);
    expect(formatter.maxLength, 17);

    const edit = TextEditingValue(
      text: '1293.45',
      selection: TextSelection.collapsed(offset: 3),
    );
    expect(
      formatter.formatEditUpdate(
        const TextEditingValue(
          text: '123.45',
          selection: TextSelection.collapsed(offset: 2),
        ),
        edit,
      ),
      edit,
    );
  });

  testWidgets('funds at old keys ask for the migration, not for more ZEC', (
    tester,
  ) async {
    final sync = _FundingSyncNotifier();
    await tester.pumpWidget(
      _app(
        syncNotifier: () => sync,
        keySwitch: PoolMigrationOffer.of(poolMigrationTestPlan([2324600000])),
      ),
    );
    await tester.pumpAndSettle();
    sync.setOldKeys(2324600000);
    await _toAmountStep(tester, _shieldedAddress);

    // 9 ZEC > the 5 ZEC spendable fixture.
    await _enterAmount(tester, '9');
    expect(find.text('Not enough ZEC'), findsNothing);
    expect(find.text(testL10n.sendUpToNow('4.9999 ZEC')), findsOneWidget);

    // The payment waits while the user makes the migration.
    await tester.tap(find.text(testL10n.sendMigrateOldKeysFirst));
    await tester.pumpAndSettle();
    expect(find.text('upgrade'), findsOneWidget);
    tester.element(find.text('upgrade')).pop();
    await tester.pumpAndSettle();
    expect(find.text(testL10n.sendMigrateOldKeysFirst), findsOneWidget);
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey('mobile_send_amount_input')),
          )
          .controller!
          .text,
      '9',
    );

    await _enterAmount(tester, '1.5');
    expect(find.text(testL10n.sendMigrateOldKeysFirst), findsNothing);
    expect(find.text('Review & finish'), findsOneWidget);
  });

  group('a payment from too many old notes', () {
    Future<BigInt> tooManyNotes({
      required String dbPath,
      required String network,
      required String accountUuid,
      required String toAddress,
      required BigInt amountZatoshi,
      String? memo,
    }) async =>
        throw 'TX_LIMIT_EXCEEDED:actions_required=16:actions_max=15:'
            'bytes_estimated=0:bytes_max=320000:consolidatable=false Too large';
    final notice = find.byKey(const ValueKey('mobile_send_amount_notice'));

    Future<void> enterTooMuch(
      WidgetTester tester, {
      bool privacyModeEnabled = false,
      PoolMigrationOffer? keySwitch,
    }) async {
      await tester.pumpWidget(
        _app(
          syncNotifier: _OldNotesSyncNotifier.new,
          estimateFee: tooManyNotes,
          privacyModeEnabled: privacyModeEnabled,
          keySwitch:
              keySwitch ??
              PoolMigrationOffer.of(poolMigrationTestPlan([900000000])),
        ),
      );
      await tester.pumpAndSettle();
      await _toAmountStep(tester, _shieldedAddress);
      await _enterAmount(tester, '8.5');
    }

    testWidgets('waits for the last upgrade before the next', (tester) async {
      await enterTooMuch(tester, keySwitch: confirmingKeySwitchTestOffer());
      expect(tester.widget<Text>(notice).data, testL10n.keySwitchConfirming);
      final review = find.byKey(const ValueKey('mobile_send_review_button'));
      expect(tester.widget<AppButton>(review).onPressed, isNull);
    });

    testWidgets('promises a wait only if no other upgrade is needed', (
      tester,
    ) async {
      final wait = upgradeWaitingTestWait();
      await tester.pumpWidget(
        _app(
          syncNotifier: () => _OldNotesSyncNotifier(pending: wait.waiting),
          spendableWait: wait,
          keySwitch: confirmingKeySwitchTestOffer(),
        ),
      );
      await tester.pumpAndSettle();
      await _toAmountStep(tester, _shieldedAddress);
      // More than the 9 ZEC at old keys, or the 10 ZEC on its way to new ones.
      await _enterAmount(tester, '12');
      expect(tester.widget<Text>(notice).data, testL10n.keySwitchConfirming);
      expect(find.text('Available in 1–3 min'), findsNothing);

      await _enterAmount(tester, '9.5');
      expect(find.text(testL10n.keySwitchConfirming), findsNothing);
      expect(find.text('Available in 1–3 min'), findsOneWidget);
    });

    testWidgets('fits an iPhone SE with the keyboard up', (tester) async {
      _sendMaxEstimateBuilder = ({required toAddress, memo}) =>
          SendMaxEstimateResult(
            amountZatoshi: BigInt.from(799880000),
            feeZatoshi: BigInt.from(120000),
            needsSaplingParams: false,
          );
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 667);
      tester.view.padding = const FakeViewPadding(top: 20);
      tester.view.viewInsets = const FakeViewPadding(bottom: 216);
      addTearDown(tester.view.reset);
      await enterTooMuch(tester);

      expect(notice, findsOneWidget);
      expect(tester.takeException(), isNull);
      final recipient = find.byKey(
        const ValueKey('mobile_send_amount_recipient_row'),
      );
      await tester.ensureVisible(recipient);
      await tester.pumpAndSettle();
      expect(
        tester.getRect(recipient).bottom,
        lessThanOrEqualTo(tester.getRect(notice).top),
      );
    });

    testWidgets('says what Max can send, and offers the upgrade', (
      tester,
    ) async {
      _sendMaxEstimateBuilder = ({required toAddress, memo}) =>
          SendMaxEstimateResult(
            amountZatoshi: BigInt.from(799880000),
            feeZatoshi: BigInt.from(120000),
            needsSaplingParams: false,
          );
      await enterTooMuch(tester);
      expect(
        tester.widget<Text>(notice).data,
        testL10n.sendUpToNow('7.9988 ZEC'),
      );

      await tester.tap(find.text(testL10n.sendMigrateOldKeysFirst));
      await tester.pumpAndSettle();
      expect(find.text('upgrade'), findsOneWidget);
      tester.element(find.text('upgrade')).pop();
      await tester.pumpAndSettle();
      final input = find.byKey(const ValueKey('mobile_send_amount_input'));
      String amount() => tester.widget<TextField>(input).controller!.text;
      expect(amount(), '8.5');

      await tester.tap(find.text('Max'));
      await tester.pumpAndSettle();
      expect(amount(), '7.9988');
      expect(notice, findsNothing);
    });

    testWidgets('keeps only the button when nothing can be sent now', (
      tester,
    ) async {
      _sendMaxEstimateBuilder = ({required toAddress, memo}) =>
          throw 'Insufficient funds';
      await enterTooMuch(tester);
      expect(notice, findsNothing);
      await tester.tap(find.text(testL10n.sendMigrateOldKeysFirst));
      await tester.pumpAndSettle();
      expect(find.text('upgrade'), findsOneWidget);
    });

    testWidgets('masks the amount in privacy mode', (tester) async {
      await enterTooMuch(tester, privacyModeEnabled: true);
      expect(
        tester.widget<Text>(notice).data,
        testL10n.sendUpToNow('•••••• ZEC'),
      );
    });

    testWidgets('says the same on the review step', (tester) async {
      await tester.pumpWidget(
        _app(
          syncNotifier: _OldNotesSyncNotifier.new,
          estimateFee: tooManyNotes,
          initialReview: true,
          refreshReviewFeeOnInit: true,
          initialRecipient: _shieldedAddress,
          initialAddressType: 'unified',
          initialAmount: '8.5',
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('mobile_send_review_fee_notice')),
            )
            .data,
        testL10n.sendMigrateOldKeysFirstOrLess('4.9999 ZEC'),
      );
    });
  });

  testWidgets('the amount step enforces the spendable balance', (tester) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await _toAmountStep(tester, _shieldedAddress);

    expect(find.text('Enter amount to continue'), findsOneWidget);
    expect(find.text('Max'), findsOneWidget);
    final emptyAmountInput = tester.widget<TextField>(
      find.byKey(const ValueKey('mobile_send_amount_input')),
    );
    expect(emptyAmountInput.focusNode?.hasFocus, isTrue);
    expect(emptyAmountInput.decoration?.hintText, isNull);
    final zecHintPadding = emptyAmountInput.decoration?.hint as Padding?;
    expect(zecHintPadding, isA<Padding>());
    expect(zecHintPadding!.padding, const EdgeInsetsDirectional.only(end: 3.7));
    final zecHintText = zecHintPadding.child as Text?;
    expect(zecHintText, isA<Text>());
    expect(zecHintText!.data, '0');
    expect(zecHintText.textAlign, TextAlign.right);
    expect(
      emptyAmountInput.keyboardType,
      const TextInputType.numberWithOptions(decimal: true),
    );
    expect(emptyAmountInput.showCursor, isFalse);
    expect(
      find.byKey(const ValueKey('mobile_send_amount_empty_cursor')),
      findsOneWidget,
    );
    expect(emptyAmountInput.cursorColor, AppThemeData.light.colors.text.accent);
    expect(
      tester
          .getSize(find.byKey(const ValueKey('mobile_send_amount_field')))
          .height,
      // 164 plus the 48pt of breathing room a full-height phone gives it.
      164 + 48,
    );
    expect(
      tester
          .getSize(
            find.byKey(const ValueKey('mobile_send_amount_recipient_picture')),
          )
          .height,
      40,
    );
    expect(
      tester
          .getSize(
            find.byKey(const ValueKey('mobile_send_amount_recipient_row')),
          )
          .height,
      68,
    );
    final maxText = tester.widget<Text>(find.text('Max'));
    expect(maxText.style?.fontSize, AppTypography.labelLarge.fontSize);
    expect(maxText.style?.height, AppTypography.labelLarge.height);

    await tester.tap(find.text('Sending to'));
    await tester.pumpAndSettle();
    final unfocusedAmountInput = tester.widget<TextField>(
      find.byKey(const ValueKey('mobile_send_amount_input')),
    );
    expect(unfocusedAmountInput.focusNode?.hasFocus, isFalse);

    // 9 ZEC > the 5 ZEC spendable fixture.
    await tester.tap(find.byKey(const ValueKey('mobile_send_amount_input')));
    await tester.pumpAndSettle();
    await _enterAmount(tester, '9');
    expect(find.text('Not enough ZEC'), findsOneWidget);
    expect(find.text('Enter amount to continue'), findsNothing);
    final amountText = tester.widget<TextField>(
      find.byKey(const ValueKey('mobile_send_amount_input')),
    );
    expect(amountText.style?.fontSize, 48);
    expect(amountText.style?.height, 40 / 48);
    expect(amountText.showCursor, isTrue);
    expect(
      find.byKey(const ValueKey('mobile_send_amount_empty_cursor')),
      findsNothing,
    );
    final zecUnitText = tester.widget<Text>(find.text('ZEC'));
    expect(
      zecUnitText.style?.color,
      AppThemeData.light.colors.text.destructive.withValues(alpha: 0.5),
    );

    await _enterAmount(tester, '1.5');
    expect(find.text('Not enough ZEC'), findsNothing);
    expect(find.text('Review & finish'), findsOneWidget);
  });

  Future<BigInt> estimateWithLimit({
    required String dbPath,
    required String network,
    required String accountUuid,
    required String toAddress,
    required BigInt amountZatoshi,
    String? memo,
  }) async {
    if (amountZatoshi <= BigInt.from(79578000)) return BigInt.from(10000);
    throw ApiWalletError(
      code: ApiWalletErrorCode.quantumSafeSignerLimit,
      message: 'Keystone signing limit',
      signerLimit: ApiSignerLimit(
        device: 'Keystone',
        coins: 8,
        needed: 9,
        sendableZatoshi: BigInt.from(79578000),
      ),
    );
  }

  for (final hidden in [false, true]) {
    testWidgets(
      'Keystone signer limit blocks Review and respects privacy ($hidden)',
      (tester) async {
        await tester.pumpWidget(
          _app(estimateFee: estimateWithLimit, privacyModeEnabled: hidden),
        );
        await tester.pumpAndSettle();
        await _toAmountStep(tester, _shieldedAddress);
        tester.view.physicalSize = const Size(375, 812);
        tester.view.viewInsets = const FakeViewPadding(bottom: 320);
        addTearDown(tester.view.resetViewInsets);
        await _enterAmount(tester, '0.9');
        final paragraph = tester.renderObject<RenderParagraph>(
          find.textContaining('Your Keystone'),
        );
        expect(paragraph.didExceedMaxLines, isFalse);
        final review = find.byKey(const ValueKey('mobile_send_review_button'));
        expect(tester.widget<AppButton>(review).onPressed, isNull);
        expect(
          find.textContaining(hidden ? '•••••• ZEC now.' : '0.79578 ZEC now.'),
          findsOneWidget,
        );
        if (hidden) {
          expect(find.textContaining('0.79578'), findsNothing);
          expect(find.bySemanticsLabel(RegExp(r'0\.79578')), findsNothing);
        }
        await _enterAmount(tester, '0.5');
        expect(find.textContaining('Your Keystone'), findsNothing);
        expect(tester.widget<AppButton>(review).onPressed, isNotNull);
      },
    );
  }

  testWidgets('proposal signer limit follows privacy changes', (tester) async {
    final proposal = _proposeSendCompleter = Completer<ProposalResult>();
    final privacy = _TestPrivacy();
    await tester.pumpWidget(_app(privacy: privacy));
    await tester.pumpAndSettle();
    await _toReviewStep(tester, amount: '0.9');
    await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
    await tester.pumpAndSettle();
    expect(_proposeCalls, 1);
    proposal.completeError(
      ApiWalletError(
        code: ApiWalletErrorCode.quantumSafeSignerLimit,
        message: 'Your Keystone can sign up to 8 coins in one payment.',
        signerLimit: ApiSignerLimit(
          device: 'Keystone',
          coins: 8,
          needed: 9,
          sendableZatoshi: BigInt.from(79578000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final raw = find.textContaining('0.79578');
    final spoken = find.bySemanticsLabel(RegExp(r'0\.79578'));
    expect(raw, findsOneWidget);
    expect(spoken, findsWidgets);
    await privacy.set(true);
    await tester.pump();
    expect(raw, findsNothing);
    expect(spoken, findsNothing);
    expect(find.textContaining('•••••• ZEC now.'), findsOneWidget);
    await privacy.set(false);
    await tester.pump();
    expect(raw, findsOneWidget);
    expect(spoken, findsWidgets);
    expect(_proposeCalls, 1);
  });

  testWidgets('Keystone signer limit at Review does not offer a fee retry', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        initialReview: true,
        initialRecipient: _shieldedAddress,
        initialAmount: '0.9',
        initialAmountReady: true,
        refreshReviewFeeOnInit: true,
        estimateFee: estimateWithLimit,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('0.79578 ZEC now.'), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
    expect(
      tester
          .widget<AppButton>(find.byKey(const ValueKey('mobile_send_confirm')))
          .onPressed,
      isNull,
    );
  });

  // Rust reports this as "Propose failed: Insufficient balance (have …, need …
  // including fee)" — capital I, and no `InsufficientFunds` token anywhere.
  // Dart's contains() is case-sensitive, so a match on the raw string sent the
  // amount that fits but cannot cover its fee straight through to Review.
  testWidgets('an amount that cannot cover its fee is caught in the composer', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        estimateFee:
            ({
              required dbPath,
              required network,
              required accountUuid,
              required toAddress,
              required amountZatoshi,
              memo,
            }) async => throw StateError(
              'Propose failed: Insufficient balance '
              '(have 5.0 ZEC, need 5.0001 ZEC including fee)',
            ),
      ),
    );
    await tester.pumpAndSettle();
    await _toAmountStep(tester, _shieldedAddress);

    // 4.9 ZEC is inside the 5 ZEC spendable fixture, so only the fee estimate
    // can catch it.
    await _enterAmount(tester, '4.9');

    expect(find.text('Not enough ZEC'), findsOneWidget);
    expect(
      tester
          .widget<AppButton>(
            find.byKey(const ValueKey('mobile_send_review_button')),
          )
          .onPressed,
      isNull,
      reason: 'Review must stay closed on an amount that cannot be sent',
    );
  });

  testWidgets('active migration limits Send to the Ironwood balance', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        syncNotifier: _MigrationSyncNotifier.new,
        migrationCta: IronwoodHomeMigrationCtaState.resume(
          network: 'main',
          accountUuid: 'account-1',
          status: _activeMigrationStatus,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _toAmountStep(tester, _shieldedAddress);

    expect(find.text('1 ZEC'), findsOneWidget);
    await _enterAmount(tester, '1.5');
    expect(find.text('Not enough ZEC'), findsOneWidget);
  });

  testWidgets('the amount step Max action fills the estimated send amount', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await _toAmountStep(tester, _shieldedAddress);

    await tester.tap(find.byKey(const ValueKey('mobile_send_max_button')));
    await tester.pumpAndSettle();

    expect(_estimateSendMaxCalls, 1);
    expect(_lastEstimateSendMaxToAddress, _shieldedAddress);
    expect(_lastEstimateSendMaxMemo, isNull);
    final amountInput = tester.widget<TextField>(
      find.byKey(const ValueKey('mobile_send_amount_input')),
    );
    expect(amountInput.controller?.text, '4.9999');
    expect(find.text('Review & finish'), findsOneWidget);
  });

  testWidgets('Max estimate failure is shown through the disabled CTA', (
    tester,
  ) async {
    _sendMaxEstimateBuilder = ({required toAddress, memo}) {
      throw StateError('estimate unavailable');
    };

    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await _toAmountStep(tester, _shieldedAddress);

    await tester.tap(find.byKey(const ValueKey('mobile_send_max_button')));
    await tester.pumpAndSettle();

    expect(_estimateSendMaxCalls, 1);
    expect(find.text('Max amount unavailable'), findsOneWidget);
    expect(find.text('Not enough ZEC'), findsNothing);
  });

  testWidgets('Max insufficient balance is shown through the disabled CTA', (
    tester,
  ) async {
    _sendMaxEstimateBuilder = ({required toAddress, memo}) =>
        SendMaxEstimateResult(
          amountZatoshi: BigInt.zero,
          feeZatoshi: BigInt.zero,
          needsSaplingParams: false,
        );

    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await _toAmountStep(tester, _shieldedAddress);

    await tester.tap(find.byKey(const ValueKey('mobile_send_max_button')));
    await tester.pumpAndSettle();

    expect(_estimateSendMaxCalls, 1);
    expect(find.text('Not enough ZEC'), findsOneWidget);
    expect(find.text('Enter amount to continue'), findsNothing);
  });

  testWidgets('USD input derives the canonical ZEC amount for review', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await _toAmountStep(tester, _shieldedAddress);
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_send_amount_mode_toggle')),
    );
    await tester.pumpAndSettle();

    final usdInput = tester.widget<TextField>(
      find.byKey(const ValueKey('mobile_send_amount_input')),
    );
    expect(usdInput.decoration?.hintText, '0');
    expect(usdInput.showCursor, isTrue);
    expect(
      find.byKey(const ValueKey('mobile_send_amount_empty_cursor')),
      findsNothing,
    );

    await tester.enterText(
      find.byKey(const ValueKey('mobile_send_amount_input')),
      '105',
    );
    await tester.pumpAndSettle();

    expect(find.text('1.5 ZEC'), findsOneWidget);
    expect(find.text('Review & finish'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mobile_send_review_button')));
    await tester.pumpAndSettle();

    expect(find.text('Review Send'), findsOneWidget);
    expect(find.text('1.50 ZEC'), findsOneWidget);
  });

  testWidgets('USD input waits for a live price again after expiry', (
    tester,
  ) async {
    final zecUsdPriceProvider =
        NotifierProvider<_TestZecUsdPriceNotifier, double?>(
          _TestZecUsdPriceNotifier.new,
        );
    await tester.pumpWidget(_app(zecUsdPriceProvider: zecUsdPriceProvider));
    await tester.pumpAndSettle();
    await _toAmountStep(tester, _shieldedAddress);

    await tester.tap(
      find.byKey(const ValueKey('mobile_send_amount_mode_toggle')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('mobile_send_amount_input')),
      '105',
    );
    await tester.pumpAndSettle();

    expect(find.text('1.5 ZEC'), findsOneWidget);
    expect(find.text('Review & finish'), findsOneWidget);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(MobileSendScreen)),
      listen: false,
    );
    container.read(zecUsdPriceProvider.notifier).setPrice(null);
    await tester.pumpAndSettle();

    final amountInput = tester.widget<TextField>(
      find.byKey(const ValueKey('mobile_send_amount_input')),
    );
    expect(amountInput.controller?.text, '105');
    expect(find.text('0 ZEC'), findsOneWidget);
    expect(find.text('Review & finish'), findsNothing);
    expect(find.text('Enter amount to continue'), findsOneWidget);
    expect(
      tester
          .widget<AppButton>(
            find.byKey(const ValueKey('mobile_send_review_button')),
          )
          .onPressed,
      isNull,
    );

    container.read(zecUsdPriceProvider.notifier).setPrice(210);
    await tester.pumpAndSettle();

    expect(amountInput.controller?.text, '105');
    expect(find.text('0.5 ZEC'), findsOneWidget);
    expect(find.text('Review & finish'), findsOneWidget);
  });

  testWidgets('USD mode clears ZEC amounts that round to zero cents', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await _toAmountStep(tester, _shieldedAddress);

    await _enterAmount(tester, '0.00000001');
    expect(find.text('Review & finish'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('mobile_send_amount_mode_toggle')),
    );
    await tester.pumpAndSettle();

    final amountInput = tester.widget<TextField>(
      find.byKey(const ValueKey('mobile_send_amount_input')),
    );
    expect(amountInput.controller?.text, isEmpty);
    expect(find.text('0 ZEC'), findsOneWidget);
    expect(find.text('Review & finish'), findsNothing);
    expect(find.text('Enter amount to continue'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mobile_send_review_button')));
    await tester.pumpAndSettle();
    expect(find.text('Review Send'), findsNothing);
  });

  testWidgets(
    'USD input error applies destructive color to the dollar prefix',
    (tester) async {
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();
      await _toAmountStep(tester, _shieldedAddress);
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('mobile_send_amount_mode_toggle')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('mobile_send_amount_input')),
        '400',
      );
      await tester.pumpAndSettle();

      expect(find.text('Not enough ZEC'), findsOneWidget);
      expect(find.text('Enter amount to continue'), findsNothing);
      final dollarPrefix = tester.widget<Text>(find.text(r'$'));
      expect(
        dollarPrefix.style?.color,
        AppThemeData.light.colors.text.destructive.withValues(alpha: 0.5),
      );
    },
  );

  testWidgets('Max in USD mode keeps USD mode and syncs the display amount', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await _toAmountStep(tester, _shieldedAddress);
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_send_amount_mode_toggle')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile_send_max_button')));
    await tester.pumpAndSettle();

    expect(_estimateSendMaxCalls, 1);
    final amountInput = tester.widget<TextField>(
      find.byKey(const ValueKey('mobile_send_amount_input')),
    );
    expect(amountInput.decoration?.hintText, '0');
    expect(amountInput.controller?.text, '349.99');
    expect(find.text('4.9999 ZEC'), findsOneWidget);
    expect(find.text('Review & finish'), findsOneWidget);
  });

  testWidgets('Max in USD mode does not leave a hidden sub-cent amount', (
    tester,
  ) async {
    _sendMaxEstimateBuilder = ({required toAddress, memo}) =>
        SendMaxEstimateResult(
          amountZatoshi: BigInt.one,
          feeZatoshi: BigInt.from(10000),
          needsSaplingParams: false,
        );

    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await _toAmountStep(tester, _shieldedAddress);

    await tester.tap(
      find.byKey(const ValueKey('mobile_send_amount_mode_toggle')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile_send_max_button')));
    await tester.pumpAndSettle();

    expect(_estimateSendMaxCalls, 1);
    final amountInput = tester.widget<TextField>(
      find.byKey(const ValueKey('mobile_send_amount_input')),
    );
    expect(amountInput.controller?.text, isEmpty);
    expect(find.text('0 ZEC'), findsOneWidget);
    expect(find.text('Review & finish'), findsNothing);
    expect(find.text('Enter amount to continue'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mobile_send_review_button')));
    await tester.pumpAndSettle();
    expect(find.text('Review Send'), findsNothing);
  });

  testWidgets('Max ignores a stale pending amount fee validation', (
    tester,
  ) async {
    final feeCompleter = Completer<BigInt>();
    var feeCalls = 0;

    await tester.pumpWidget(
      _sendFlowRouterApp(
        estimateFee:
            ({
              required dbPath,
              required network,
              required accountUuid,
              required toAddress,
              required amountZatoshi,
              memo,
            }) {
              feeCalls++;
              return feeCompleter.future;
            },
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mobile_send_open_from_home')));
    await tester.pumpAndSettle();
    await _toAmountStep(tester, _shieldedAddress);

    await tester.enterText(
      find.byKey(const ValueKey('mobile_send_amount_input')),
      '1.5',
    );
    await tester.pump();
    expect(feeCalls, 1);

    await tester.tap(find.byKey(const ValueKey('mobile_send_max_button')));
    await tester.pumpAndSettle();
    expect(find.text('Review & finish'), findsOneWidget);

    feeCompleter.complete(BigInt.from(12345));
    await tester.pumpAndSettle();

    final amountInput = tester.widget<TextField>(
      find.byKey(const ValueKey('mobile_send_amount_input')),
    );
    expect(amountInput.controller?.text, '4.9999');
    expect(find.text('Review & finish'), findsOneWidget);
  });

  testWidgets(
    'the amount step Max action omits memo for transparent recipients',
    (tester) async {
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();
      await _toAmountStep(tester, _transparentAddress);

      await tester.tap(find.byKey(const ValueKey('mobile_send_max_button')));
      await tester.pumpAndSettle();

      expect(_estimateSendMaxCalls, 1);
      expect(_lastEstimateSendMaxToAddress, _transparentAddress);
      expect(_lastEstimateSendMaxMemo, isNull);
      expect(find.text('Review & finish'), findsOneWidget);
    },
  );

  testWidgets('route-step max mode recalculates amount when memo changes', (
    tester,
  ) async {
    _sendMaxEstimateBuilder = ({required toAddress, memo}) =>
        SendMaxEstimateResult(
          amountZatoshi: memo == 'thanks!'
              ? BigInt.from(499980000)
              : BigInt.from(499990000),
          feeZatoshi: memo == 'thanks!'
              ? BigInt.from(20000)
              : BigInt.from(10000),
          needsSaplingParams: false,
        );

    await tester.pumpWidget(_sendFlowRouterApp());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mobile_send_open_from_home')));
    await tester.pumpAndSettle();
    await _toAmountStep(tester, _shieldedAddress);
    await tester.tap(find.byKey(const ValueKey('mobile_send_max_button')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mobile_send_review_button')));
    await tester.pumpAndSettle();

    expect(find.text('Review Send'), findsOneWidget);
    expect(find.text('4.9999 ZEC'), findsOneWidget);
    expect(
      find.text(ZecAmount.fromZatoshi(BigInt.from(10000)).fee.toString()),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('mobile_send_memo_row')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('mobile_send_memo_editable')),
      'thanks!',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('mobile_send_memo_save')));
    await tester.pumpAndSettle();

    expect(_lastEstimateSendMaxMemo, 'thanks!');
    expect(find.text('4.9998 ZEC'), findsOneWidget);
    final feeText = tester.widget<Text>(
      find.byKey(const ValueKey('mobile_send_fee')),
    );
    expect(
      feeText.data,
      ZecAmount.fromZatoshi(BigInt.from(20000)).fee.toString(),
    );
  });

  testWidgets('continue stays blocked while the fee check is pending', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await _toAmountStep(tester, _shieldedAddress);

    // Settle a valid amount first, then change it and tap Continue on
    // the very next frame — while the fee re-validation is still in
    // flight. The previous amount's "valid" result must not let the
    // tap through.
    await _enterAmount(tester, '1');
    await tester.enterText(
      find.byKey(const ValueKey('mobile_send_amount_input')),
      '1.5',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('mobile_send_review_button')));
    await tester.pump();
    expect(find.text('Review Send'), findsNothing);

    // Once the re-validation settles, 1.5 ZEC is spendable again.
    await tester.pumpAndSettle();
    expect(find.text('Review & finish'), findsOneWidget);
  });

  testWidgets('prefilled amount waits for recipient validation before review', (
    tester,
  ) async {
    final validation = Completer<AddressValidationResult>();

    await tester.pumpWidget(
      _app(
        initialRecipient: _shieldedAddress,
        initialAmount: '1.5',
        initialAmountReady: true,
        initialFeeZatoshi: BigInt.from(10000),
        initialMemo: 'shielded memo',
        validateAddress: ({required address, required network}) =>
            validation.future,
        // The amount step's price placeholder shimmers forever while the live
        // ZEC/USD price is null, which would hang pumpAndSettle.
        zecUsdPriceProvider:
            NotifierProvider<_TestZecUsdPriceNotifier, double?>(
              _TestZecUsdPriceNotifier.new,
            ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Enter Amount'), findsOneWidget);
    final pendingReview = tester.widget<AppButton>(
      find.byKey(const ValueKey('mobile_send_review_button')),
    );
    expect(pendingReview.onPressed, isNull);

    await tester.tap(find.byKey(const ValueKey('mobile_send_review_button')));
    await tester.pump();
    expect(find.text('Review Send'), findsNothing);

    validation.complete(
      const AddressValidationResult(
        isValid: true,
        addressType: 'unified',
        wrongNetwork: false,
      ),
    );
    await tester.pumpAndSettle();

    final readyReview = tester.widget<AppButton>(
      find.byKey(const ValueKey('mobile_send_review_button')),
    );
    expect(readyReview.onPressed, isNotNull);

    await tester.tap(find.byKey(const ValueKey('mobile_send_review_button')));
    await tester.pumpAndSettle();

    expect(find.text('Review Send'), findsOneWidget);
    expect(find.text('shielded memo'), findsOneWidget);
  });

  testWidgets('review shows the receipt and the shielded memo entry', (
    tester,
  ) async {
    // The heights below are the Figma ones, measured with the app's fonts;
    // the test font's full-em glyphs would push the full-address action
    // onto its own line.
    await tester.runAsync(loadFigmaCompareFonts);
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await _toReviewStep(tester);

    expect(find.text('Review Send'), findsOneWidget);
    expect(find.text(r'$105.00'), findsOneWidget);
    expect(find.text('Add short encrypted message'), findsOneWidget);
    expect(find.text('Tx fee'), findsOneWidget);
    expect(find.text('Confirm & Send'), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('mobile_send_review_info'))),
      const Size(480, 268),
    );
    expect(
      tester.getSize(
        find.byKey(const ValueKey('mobile_send_review_recipient_picture')),
      ),
      const Size(40, 40),
    );
    // M4b: a raw (no-contact) recipient gets the neutral wallet badge
    // (AppIcons.wallet), not the brand ZEC currency coin
    // (AppIcons.zcashCurrency).
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_send_review_recipient_picture')),
        matching: find.byWidgetPredicate(
          (w) => w is AppIcon && w.name == AppIcons.wallet,
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_send_review_recipient_picture')),
        matching: find.byWidgetPredicate(
          (w) => w is AppIcon && w.name == AppIcons.zcashCurrency,
        ),
      ),
      findsNothing,
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('mobile_send_review_wrap'))),
      const Size(480, 161),
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('mobile_send_review_buttons'))),
      const Size(480, 112),
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('mobile_send_cancel'))).height,
      50,
    );
    final reviewAmount = tester.widget<Text>(
      find.byKey(const ValueKey('mobile_send_review_amount')),
    );
    expect(reviewAmount.style?.fontSize, AppTypography.headlineLarge.fontSize);
    expect(reviewAmount.style?.height, AppTypography.headlineLarge.height);
    expect(find.text('Shielded address'), findsOneWidget);
    expect(find.text('Unified address'), findsNothing);
    expect(find.text(truncatedAddress(_shieldedAddress)), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('mobile_send_full_address'))),
      isA<Size>().having((size) => size.height, 'height', 24),
    );

    await tester.tap(find.byKey(const ValueKey('mobile_send_full_address')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('mobile_address_verify_chunks')),
      findsOneWidget,
    );
    expect(
      find.text(
        'u1testshieldedaddress00000000000000000000000000000000000000000000000',
      ),
      findsOneWidget,
    );
    expect(find.text('Copy address'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Close').last);
    await tester.pumpAndSettle();

    // Memo round-trip through the sheet.
    await tester.tap(find.byKey(const ValueKey('mobile_send_memo_row')));
    await tester.pumpAndSettle();
    expect(find.text('Add Memo'), findsNWidgets(2)); // title + button
    expect(
      tester
          .getSize(find.byKey(const ValueKey('mobile_send_memo_text_area')))
          .height,
      222,
    );
    expect(
      tester
          .getSize(find.byKey(const ValueKey('mobile_send_memo_field')))
          .height,
      // The Figma 148 less the line the memo error slot took, so the sheet
      // keeps its height. This area scrolls.
      131,
    );
    final memoFieldRect = tester.getRect(
      find.byKey(const ValueKey('mobile_send_memo_field')),
    );
    final memoEditableRect = tester.getRect(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_send_memo_field')),
        matching: find.byType(EditableText),
      ),
    );
    expect(memoEditableRect.left - memoFieldRect.left, closeTo(13.5, 0.01));
    expect(
      tester
          .getSize(find.byKey(const ValueKey('mobile_send_memo_buttons')))
          .height,
      112,
    );
    expect(
      find.byKey(const ValueKey('mobile_send_memo_scrollbar')),
      findsNothing,
    );
    await tester.enterText(
      find.byKey(const ValueKey('mobile_send_memo_editable')),
      List.filled(12, 'thanks for testing the memo scrollbar').join('\n'),
    );
    await tester.pump();
    await tester.pump();
    expect(
      find.byKey(const ValueKey('mobile_send_memo_scrollbar')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('mobile_send_memo_scrollbar_thumb')),
      findsOneWidget,
    );
    final editable = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_send_memo_field')),
        matching: find.byType(EditableText),
      ),
    );
    final memoScrollController = editable.scrollController!;
    expect(memoScrollController.position.maxScrollExtent, greaterThan(0));
    final maxMemoScroll = memoScrollController.position.maxScrollExtent;
    memoScrollController.jumpTo(0);
    await tester.pump();
    await tester.tapAt(
      tester
          .getRect(find.byKey(const ValueKey('mobile_send_memo_field')))
          .centerRight
          .translate(-6, 0),
    );
    await tester.pumpAndSettle();
    expect(memoScrollController.offset, greaterThan(maxMemoScroll * 0.15));
    expect(memoScrollController.offset, lessThan(maxMemoScroll * 0.85));

    await tester.tapAt(
      tester
          .getRect(find.byKey(const ValueKey('mobile_send_memo_field')))
          .bottomRight
          .translate(-6, -12),
    );
    await tester.pumpAndSettle();
    expect(memoScrollController.offset, greaterThan(maxMemoScroll * 0.85));
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_send_memo_field')),
        matching: find.byType(EditableText),
      ),
      'thanks!',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('mobile_send_memo_save')));
    await tester.pumpAndSettle();
    expect(find.text('Message'), findsOneWidget);
    expect(find.text('thanks!'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mobile_send_memo_row')));
    await tester.pumpAndSettle();
    expect(find.text('Add Memo'), findsOneWidget); // title only
    expect(find.text('Clear memo'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_send_memo_clear')),
      findsOneWidget,
    );

    await tester.enterText(
      find.byKey(const ValueKey('mobile_send_memo_editable')),
      'updated thanks!',
    );
    await tester.pump();
    expect(find.text('Clear memo'), findsNothing);
    expect(find.text('Add Memo'), findsNWidgets(2)); // title + button
    await tester.tap(find.byKey(const ValueKey('mobile_send_memo_cancel')));
    await tester.pumpAndSettle();
    expect(find.text('thanks!'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mobile_send_memo_row')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile_send_memo_clear')));
    await tester.pumpAndSettle();
    expect(find.text('Add short encrypted message'), findsOneWidget);
  });

  testWidgets('Vault review identifies the signer', (tester) async {
    await tester.runAsync(loadFigmaCompareFonts);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey("vault-review"),
        child: _app(
          accountState: const AccountState(
            accounts: [
              AccountInfo(
                uuid: 'account-1',
                name: 'Vault',
                order: 0,
                isHardware: true,
                hardwareSignerKind: HardwareSignerKind.vault,
              ),
            ],
            activeAccountUuid: 'account-1',
            activeAddress: 'u1activeaddress',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _toReviewStep(tester);

    await saveVaultUiCapture(
      tester,
      find.byKey(const ValueKey('vault-review')),
      'review-mobile',
    );
    expect(find.text('Confirm with Vault'), findsOneWidget);
  });

  testWidgets('review uses Keystone CTA for a hardware account', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        accountState: const AccountState(
          accounts: [
            AccountInfo(
              uuid: 'account-1',
              name: 'Keystone',
              order: 0,
              isHardware: true,
            ),
          ],
          activeAccountUuid: 'account-1',
          activeAddress: 'u1activeaddress',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _toReviewStep(tester);

    expect(find.text('Confirm with Keystone'), findsOneWidget);
    expect(find.text('Confirm & Send'), findsNothing);

    final confirmButton = tester.widget<AppButton>(
      find.byKey(const ValueKey('mobile_send_confirm')),
    );
    final leading = confirmButton.leading;
    expect(leading, isA<AppIcon>());
    expect((leading! as AppIcon).name, AppIcons.qr);
  });

  testWidgets('Ledger send uses its own enabled confirmation action', (
    tester,
  ) async {
    Object? ledgerRouteArgs;
    await tester.pumpWidget(
      _app(
        accountState: const AccountState(
          accounts: [
            AccountInfo(
              uuid: 'account-1',
              name: 'Ledger',
              order: 0,
              isHardware: true,
              hardwareSignerKind: HardwareSignerKind.ledger,
            ),
          ],
          activeAccountUuid: 'account-1',
          activeAddress: 'u1activeaddress',
        ),
        onLedgerRoute: (args) => ledgerRouteArgs = args,
      ),
    );
    await tester.pumpAndSettle();
    await _toReviewStep(tester);

    expect(find.text('Confirm with Ledger'), findsOneWidget);
    expect(find.text('Confirm with Keystone'), findsNothing);

    final confirmButton = tester.widget<AppButton>(
      find.byKey(const ValueKey('mobile_send_confirm')),
    );
    expect(confirmButton.onPressed, isNotNull);
    expect((confirmButton.leading! as AppIcon).name, AppIcons.ledger);

    _proposeSendSucceeds = true;
    await tester.tap(find.text('Confirm with Ledger'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('mobile_send_ledger_sign_route')),
      findsOneWidget,
    );
    expect(ledgerRouteArgs, isNotNull);
    expect(find.text('Confirm with Keystone'), findsNothing);
  });

  testWidgets('a Ledger account can send to a TEX address', (tester) async {
    await tester.pumpWidget(
      _app(
        accountState: const AccountState(
          accounts: [
            AccountInfo(
              uuid: 'account-1',
              name: 'Ledger',
              order: 0,
              isHardware: true,
              hardwareSignerKind: HardwareSignerKind.ledger,
            ),
          ],
          activeAccountUuid: 'account-1',
          activeAddress: 'u1activeaddress',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _enterAddress(tester, _texAddress);

    expect(find.text('Ledger does not support TEX sends yet.'), findsNothing);
    final continueButton = tester.widget<AppButton>(
      find.byKey(const ValueKey('mobile_send_continue')),
    );
    expect(continueButton.onPressed, isNotNull);

    await _toReviewStep(tester, address: _texAddress);

    expect(find.text('TEX - ${truncatedAddress(_texAddress)}'), findsOne);
    expect(find.text('Confirm with Ledger'), findsOneWidget);
  });

  testWidgets('a transparent recipient hides the memo entry', (tester) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await _toReviewStep(tester, address: _transparentAddress);

    expect(find.text('Add short encrypted message'), findsNothing);
    expect(find.text('Transparent address'), findsOneWidget);
    expect(find.text('Tx fee'), findsOneWidget);
  });

  testWidgets('a TEX recipient hides memo but keeps the TEX label', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await _toReviewStep(tester, address: _texAddress);

    expect(find.text('Add short encrypted message'), findsNothing);
    expect(find.text('TEX address'), findsOneWidget);
    expect(find.text('TEX - ${truncatedAddress(_texAddress)}'), findsOne);
    expect(find.text('Transparent address'), findsNothing);
    expect(find.text('Tx fee'), findsOneWidget);
  });

  testWidgets('a failing send lands on the failed status with retry', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await _toReviewStep(tester);

    // The fake Rust API has no proposeSend, so the propose step throws
    // and the wizard must surface the friendly failure.
    await tester.tap(find.byKey(const ValueKey('mobile_send_confirm')));
    await tester.pumpAndSettle();

    expect(find.text('Send failed'), findsNWidgets(2)); // nav title + headline
    expect(_sendRouteCanPop(tester), isFalse);
    await tester.tap(find.byKey(const ValueKey('mobile_send_try_again')));
    await tester.pumpAndSettle();
    expect(find.text('Review Send'), findsOneWidget);
  });

  group('payment request framing', () {
    testWidgets('retitles the review step and names who asked', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      await tester.runAsync(loadFigmaCompareFonts);
      await tester.pumpWidget(
        _reviewApp(
          syncNotifier: _FakeSyncNotifier(),
          refreshReviewFeeOnInit: false,
          initialAmount: '0.5',
          initialFeeZatoshi: BigInt.from(10000),
          isPaymentRequest: true,
          paymentRequestLabel: 'Coffee shop',
          estimateFee: _fixedFeeEstimator,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Review Payment'), findsOneWidget);
      expect(
        tester
            .renderObject<RenderParagraph>(find.text('Review Payment'))
            .didExceedMaxLines,
        isFalse,
        reason: 'the payment request title must fit the mobile top bar',
      );
      expect(find.text('Review Send'), findsNothing);
      expect(find.text('Requested by'), findsOneWidget);
      expect(find.text('To'), findsNothing);
      expect(
        find.text('Shielded address'),
        findsOneWidget,
        reason: 'the recipient heads the row, not the link label',
      );
      expect(
        find.text('Coffee shop'),
        findsNothing,
        reason: "the link's own label never reaches the review",
      );
      expect(find.text('Label from link'), findsNothing);
    });

    testWidgets('a saved contact heads the request row', (tester) async {
      await tester.pumpWidget(
        _reviewApp(
          syncNotifier: _FakeSyncNotifier(),
          refreshReviewFeeOnInit: false,
          initialAmount: '0.5',
          initialFeeZatoshi: BigInt.from(10000),
          isPaymentRequest: true,
          paymentRequestLabel: 'Coinbase Support',
          estimateFee: _fixedFeeEstimator,
          contacts: [
            AddressBookContact(
              id: 'coffee',
              label: 'Blue Door Coffee',
              network: AddressBookNetwork.zcash,
              address: _shieldedAddress,
              profilePictureId: 'pfp-02',
              createdAtMs: 0,
              updatedAtMs: 0,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Requested by'), findsOneWidget);
      expect(find.text('Blue Door Coffee'), findsOneWidget);
      expect(find.text('Coinbase Support'), findsNothing);
      expect(find.text('Label from link'), findsNothing);
    });

    testWidgets('states the requested amount only when it was edited', (
      tester,
    ) async {
      await tester.pumpWidget(
        _reviewApp(
          syncNotifier: _FakeSyncNotifier(),
          refreshReviewFeeOnInit: false,
          initialAmount: '0.75',
          initialFeeZatoshi: BigInt.from(10000),
          isPaymentRequest: true,
          requestedAmountZatoshi: BigInt.from(50000000),
          estimateFee: _fixedFeeEstimator,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Requested 0.50 ZEC'), findsOneWidget);
    });

    testWidgets('says nothing when the amount still matches the request', (
      tester,
    ) async {
      await tester.pumpWidget(
        _reviewApp(
          syncNotifier: _FakeSyncNotifier(),
          refreshReviewFeeOnInit: false,
          initialAmount: '0.5',
          initialFeeZatoshi: BigInt.from(10000),
          isPaymentRequest: true,
          requestedAmountZatoshi: BigInt.from(50000000),
          estimateFee: _fixedFeeEstimator,
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('mobile_send_review_requested')),
        findsNothing,
      );
      expect(find.textContaining('Requested 0.50'), findsNothing);
    });

    testWidgets('survives editing the amount but not the recipient', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          initialRecipient: _shieldedAddress,
          isPaymentRequest: true,
          paymentRequestLabel: 'Coffee shop',
          requestedAmountZatoshi: BigInt.from(50000000),
        ),
      );
      await tester.pumpAndSettle();
      await _toReviewStep(tester, address: _shieldedAddress, amount: '0.75');

      expect(find.text('Review Payment'), findsOneWidget);
      expect(find.text('Requested by'), findsOneWidget);
      expect(find.text('Requested 0.50 ZEC'), findsOneWidget);
    });

    testWidgets('drops the framing once the recipient is retyped', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          initialRecipient: _shieldedAddress,
          isPaymentRequest: true,
          paymentRequestLabel: 'Coffee shop',
          requestedAmountZatoshi: BigInt.from(50000000),
        ),
      );
      await tester.pumpAndSettle();
      await _toReviewStep(
        tester,
        address: _otherShieldedAddress,
        amount: '0.75',
      );

      expect(
        find.text('Requested by'),
        findsNothing,
        reason:
            'an untrusted label must never head an address the request '
            'did not name',
      );
      expect(find.text('Coffee shop'), findsNothing);
      expect(find.text('To'), findsOneWidget);
      expect(find.text('Review Send'), findsOneWidget);
      expect(find.textContaining('Requested'), findsNothing);
    });

    testWidgets('an ordinary send keeps the plain review step', (tester) async {
      await tester.pumpWidget(
        _reviewApp(
          syncNotifier: _FakeSyncNotifier(),
          refreshReviewFeeOnInit: false,
          initialAmount: '0.5',
          initialFeeZatoshi: BigInt.from(10000),
          estimateFee: _fixedFeeEstimator,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Review Send'), findsOneWidget);
      expect(find.text('To'), findsOneWidget);
      expect(find.textContaining('Requested'), findsNothing);
    });
  });
}

AppButton _confirmButton(WidgetTester tester) =>
    tester.widget<AppButton>(find.byKey(const ValueKey('mobile_send_confirm')));

Future<void> _signConsolidation(WidgetTester tester) async {
  for (final key in [
    'mobile_send_confirm',
    'consolidate_confirm_button',
    'sign_consolidation',
  ]) {
    await tester.tap(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
  }
}

const _softwareConsolidationLimit =
    'TX_LIMIT_EXCEEDED:actions_required=40:actions_max=32:'
    'bytes_estimated=50000:bytes_max=240000:consolidatable=true Too many actions';

ConsolidationBatchResult _softwareConsolidationResult({bool pending = false}) =>
    ConsolidationBatchResult(
      txid: 'tx',
      status: pending ? 'pending_broadcast' : 'broadcasted',
      inputsConsolidatedCount: 16,
      outputZatoshi: BigInt.from(1000000),
      feeZatoshi: BigInt.from(80000),
      remainingSpendableNoteCount: 24,
      needsMoreBatches: false,
    );

NoteConsolidationService _softwareConsolidationService(
  Future<ConsolidationBatchResult> batch,
) => NoteConsolidationService(
  loadStatus: ({required accountUuid, int? requiredActionReduction}) async =>
      NoteConsolidationStatus(
        spendableNoteCount: 40,
        orchardSpendableNoteCount: 0,
        ironwoodSpendableNoteCount: 40,
        txActionsCountMax: 32,
        targetNotesMax: 32,
        maxInputsPerBatch: 16,
        batchesNeededCount: 1,
        notesToConsolidateCount: 16,
        estimatedTotalFeeZatoshi: BigInt.from(80000),
        canConsolidate: true,
        poolName: 'ironwood',
      ),
  proposeBatch:
      ({
        required accountUuid,
        required sendFlowId,
        int priorPendingOutputsCount = 0,
        int? targetNotesMax,
        List<String>? nu9Approval,
      }) => throw UnimplementedError(),
  executeSoftwareBatch:
      ({
        required accountUuid,
        int priorPendingOutputsCount = 0,
        int? targetNotesMax,
        List<String>? nu9Approval,
      }) => batch,
  loadOwnUnifiedAddress: ({required accountUuid}) async => 'u1own',
  refreshAfterSend: () async {},
);

const _hardwareConsolidationLimit =
    'TX_LIMIT_EXCEEDED:actions_required=63:actions_max=32:'
    'bytes_estimated=50000:bytes_max=240000:consolidatable=true Too many actions';

Widget _hardwareConsolidationApp({
  SyncNotifier? syncNotifier,
  bool isMaxMode = false,
  bool confirmFirst = false,
  bool changeDuringReservation = false,
  required List<(int?, int)> proposals,
  required Future<SendBroadcastOutcome> Function(LedgerBroadcastArgs) broadcast,
}) => _sendFlowRouterApp(
  syncNotifier: () => syncNotifier ?? _FakeSyncNotifier(),
  initialLocation: '/send/review',
  initialReviewDraft: MobileSendReviewDraftArgs(
    sendFlowId: 'hardware-consolidation',
    isMaxMode: isMaxMode,
    recipient: _shieldedAddress,
    addressType: 'unified',
    amountText: '1.5',
    feeZatoshi: BigInt.from(10000),
  ),
  accountState: const AccountState(
    accounts: [
      AccountInfo(
        uuid: 'account-1',
        name: 'Ledger',
        order: 0,
        isHardware: true,
        hardwareSignerKind: HardwareSignerKind.ledger,
      ),
    ],
    activeAccountUuid: 'account-1',
    activeAddress: 'u1activeaddress',
  ),
  estimateFee:
      ({
        required dbPath,
        required network,
        required accountUuid,
        required toAddress,
        required amountZatoshi,
        memo,
      }) async => throw StateError(_hardwareConsolidationLimit),
  broadcast: broadcast,
  consolidationService: NoteConsolidationService(
    loadStatus: ({required accountUuid, int? requiredActionReduction}) async {
      final count =
          63 -
          16 * proposals.length +
          (confirmFirst && proposals.isNotEmpty ? 1 : 0);
      final target = (count - (requiredActionReduction ?? 0)).clamp(1, 32);
      final batches = ((count - target) / 15).ceil();
      return NoteConsolidationStatus(
        spendableNoteCount: count,
        orchardSpendableNoteCount: 0,
        ironwoodSpendableNoteCount: count,
        txActionsCountMax: 32,
        targetNotesMax: target,
        maxInputsPerBatch: 16,
        batchesNeededCount: batches,
        notesToConsolidateCount: batches * 16,
        estimatedTotalFeeZatoshi: BigInt.from(80000 * batches),
        canConsolidate: true,
        poolName: 'ironwood',
      );
    },
    proposeBatch:
        ({
          required accountUuid,
          required sendFlowId,
          int priorPendingOutputsCount = 0,
          int? targetNotesMax,
          List<String>? nu9Approval,
        }) async {
          proposals.add((targetNotesMax, priorPendingOutputsCount));
          final remaining =
              63 -
              16 * proposals.length +
              ((confirmFirst || changeDuringReservation) && proposals.length > 1
                  ? 1
                  : 0);
          return ConsolidationBatchProposalResult(
            proposalId: BigInt.from(proposals.length),
            poolName: 'ironwood',
            inputsCount: 16,
            outputZatoshi: BigInt.from(1000000),
            feeZatoshi: BigInt.from(80000),
            remainingSpendableNoteCount: remaining,
            needsMoreBatches:
                remaining + priorPendingOutputsCount + 1 > targetNotesMax!,
            needsMoreAfterConfirmation: false,
          );
        },
    executeSoftwareBatch:
        ({
          required accountUuid,
          int priorPendingOutputsCount = 0,
          int? targetNotesMax,
          List<String>? nu9Approval,
        }) => throw UnimplementedError(),
    loadOwnUnifiedAddress: ({required accountUuid}) async => 'u1own',
    refreshAfterSend: () async {},
  ),
);

Widget _cancelRecoveryApp(
  SyncNotifier sync, {
  bool isMaxMode = false,
  HardwareSignerKind signerKind = HardwareSignerKind.keystone,
}) => _sendFlowRouterApp(
  syncNotifier: () => sync,
  initialLocation: '/send/review',
  initialReviewDraft: MobileSendReviewDraftArgs(
    sendFlowId: 'cancel-recovery-flow',
    recipient: _shieldedAddress,
    addressType: 'unified',
    amountText: '1.5',
    isMaxMode: isMaxMode,
    feeZatoshi: BigInt.from(10000),
  ),
  accountState: AccountState(
    accounts: [
      AccountInfo(
        uuid: 'account-1',
        name: signerKind.name,
        order: 0,
        isHardware: true,
        hardwareSignerKind: signerKind,
      ),
    ],
    activeAccountUuid: 'account-1',
    activeAddress: 'u1activeaddress',
  ),
);

Future<BigInt> _fixedFeeEstimator({
  required String dbPath,
  required String network,
  required String accountUuid,
  required String toAddress,
  required BigInt amountZatoshi,
  String? memo,
}) async => BigInt.from(10000);

/// A pre-check that always reaches "ready" with a proposal, so a scanned
/// payment request lands on the card's normal state without touching Rust.
PaymentRequestPrecheck _readyPaymentRequestPrecheck() => PaymentRequestPrecheck(
  readNetworkName: () => kZcashDefaultNetworkName,
  spendableIsAuthoritativeNow: () => true,
  validateAddress: ({required String address, required String network}) async =>
      const AddressValidationResult(
        isValid: true,
        addressType: 'unified',
        wrongNetwork: false,
      ),
  proposeTransfer:
      ({
        required String accountUuid,
        required String sendFlowId,
        required String address,
        required String addressType,
        required BigInt amountZatoshi,
        String? memo,
        bool isPaymentRequest = false,
        String? requestedBy,
        BigInt? requestedAmountZatoshi,
        required String fundingPool,
      }) async => SendReviewArgs(
        proposalId: BigInt.from(77),
        sendFlowId: sendFlowId,
        proposalAccountUuid: accountUuid,
        address: address,
        addressType: addressType,
        amountZatoshi: amountZatoshi,
        feeZatoshi: BigInt.from(10000),
        needsSaplingParams: false,
        isPaymentRequest: isPaymentRequest,
        requestedBy: requestedBy,
        requestedAmountZatoshi: requestedAmountZatoshi,
      ),
  discardProposal:
      ({
        required BigInt proposalId,
        required String sendFlowId,
        required String logContext,
        required String accountUuid,
      }) async => true,
);

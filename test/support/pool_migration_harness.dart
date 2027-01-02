import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/migration/models/pool_crossing.dart';
import 'package:zcash_wallet/src/features/migration/providers/ironwood_migration_announcement_provider.dart';
import 'package:zcash_wallet/src/features/migration/providers/optional_orchard_migration_provider.dart';
import 'package:zcash_wallet/src/features/migration/providers/pool_migration_provider.dart';
import 'package:zcash_wallet/src/features/migration/screens/pool_migration_run.dart';
import 'package:zcash_wallet/src/features/migration/services/pool_migration_service.dart';
import 'package:zcash_wallet/src/features/migration/widgets/mobile/mobile_ironwood_migration_attention.dart';
import 'package:zcash_wallet/src/features/migration/widgets/pool_migration_home_cta.dart';
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';
import 'package:zcash_wallet/src/features/send/widgets/vault_sign_dialog.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/pool_migration.dart' as rust_pool;
import 'package:zcash_wallet/src/rust/api/sync.dart'
    show ApiKeystoneSigningTime, OldKeysBalance;
import 'package:zcash_wallet/src/rust/frb_generated.dart';

import 'package:zcash_wallet/src/features/migration/providers/note_recovery_provider.dart';

import 'package:zcash_wallet/src/core/zcash/spendable_wait.dart';

import '../fakes/fake_sync_notifier.dart';
import 'wallet_path_read_blocker.dart';

const poolMigrationTestCrossing = PoolCrossing.saplingToIronwood;

/// Batches of [zatoshi], each for a fee of 4,000 and, on a Keystone, after [signingTime].
PoolMigrationPlan poolMigrationTestPlan(
  List<int> zatoshi, {
  PoolCrossing crossing = poolMigrationTestCrossing,
  ApiKeystoneSigningTime? signingTime,
}) => PoolMigrationPlan(
  crossing: crossing,
  accountUuid: 'account',
  batches: [
    for (final value in zatoshi)
      rust_pool.PoolMigrationBatch(
        inputZatoshi: BigInt.from(value),
        feeZatoshi: BigInt.from(4000),
        noteCount: 1,
        needsNoteRecovery: false,
        publicZatoshi: BigInt.from(value),
        keystoneSigningTime: signingTime,
      ),
  ],
);

/// An offer that waits for the account's last key switch.
PoolMigrationOffer confirmingKeySwitchTestOffer() => PoolMigrationOffer.of(
  PoolMigrationPlan.nextKeySwitch(
    crossing: PoolCrossing.ironwoodToNewKeys,
    accountUuid: 'account',
    all: poolMigrationTestPlan([900000000]).batches,
    done: 0,
    confirming: true,
  ),
);

/// The wait of an account with 9 ZEC at old keys while an upgrade brings 10 ZEC
/// to its new ones.
SpendableWait upgradeWaitingTestWait() => SpendableWait(
  availableNow: BigInt.from(900000000),
  changeWaiting: BigInt.from(1000000000),
  receivedWaiting: BigInt.zero,
  changeWait: const AvailableIn.minutes(1, 3),
);

/// A page with what Home says, and the migration screens behind it, with no
/// wallet.
class PoolMigrationHarness {
  PoolMigrationHarness({
    required this.intro,
    required this.review,
    this.crossing = poolMigrationTestCrossing,
  });

  final PoolCrossing crossing;
  final Widget intro;
  final Widget Function(PoolMigrationBroadcast broadcast) review;

  late PoolMigrationPlan plan = poolMigrationTestPlan([
    300004000,
  ], crossing: crossing);
  NoteRecovery? recovery;

  /// The device that signs for the account. [vaultSigner] implies its own.
  HardwareSignerKind? signer;

  /// What the phone's signing page answers, in order. One past the end stays.
  List<Object?> signatures = [];
  String? settingsAccount;
  bool paused = false;
  bool offered = true;
  BigInt? unmovable;
  bool privacyMode = false;
  AppThemeData theme = AppThemeData.light;

  /// Whether NU9 is active, so that the move ends in the post-quantum vault.
  bool nu9 = false;

  /// The banner's pulse keeps a test from settling, so motion is off.
  bool reduceMotion = true;

  /// Thrown by the next plan read or proposal.
  Object? reviewError;
  Object? proposeError;

  /// How each transaction ends, in order. One past the end never finishes.
  List<SendBroadcastOutcome> outcomes = [];

  /// Holds back the next proposal until completed.
  Completer<void>? proposeGate;

  HardwareSignerKind? get _accountSigner =>
      vaultSigner != null ? HardwareSignerKind.vault : signer;

  final proposed = <rust_pool.PoolMigrationBatch>[];
  final reportedPauses = <PoolPause>[];
  final discarded = <BigInt>[];

  /// The transactions a device was asked to sign, and what was broadcast.
  final signed = <SendReviewArgs>[];
  final payloads = <Object?>[];
  var reviews = 0;
  VaultSigner? vaultSigner;
  final broadcasts = <SendReviewArgs>[];
  var sent = 0;
  final paramsAnswer = <bool>[];
  late final sync = FakeSyncNotifier(
    SyncState(
      accountUuid: 'account',
      hasAccountScopedData: true,
      isSyncComplete: true,
      scannedHeight: 4000000,
      chainTipHeight: 4000000,
      oldKeys: nu9
          ? OldKeysBalance(
              spendable: BigInt.zero,
              pending: BigInt.zero,
              switched: false,
            )
          : null,
    ),
  );
  late final GoRouter router;

  static SendBroadcastOutcome outcome(
    SendBroadcastPhase phase, {
    String? frozenPool,
    String? message,
    String? txid,
  }) => SendBroadcastOutcome(
    phase: phase,
    txid: txid,
    proposalConsumed: switch (phase) {
      SendBroadcastPhase.failed || SendBroadcastPhase.aborted => false,
      _ => true,
    },
    frozenPool: frozenPool,
    statusMessage: phase == SendBroadcastPhase.pendingBroadcast
        ? message
        : null,
    error: phase == SendBroadcastPhase.failed ? message : null,
  );

  Future<SendBroadcastOutcome> broadcast({
    required WidgetRef ref,
    required AppLocalizations l10n,
    required SendReviewArgs args,
    KeystoneBroadcastArgs? keystone,
    LedgerBroadcastArgs? ledger,
    required Future<bool> Function() confirmSaplingParamsDownload,
    Future<bool> Function()? shouldAbort,
  }) async {
    if (args is VaultSignedReview) {
      requireSendSigner(
        account: ref.read(accountProvider).value?.activeAccount,
        accountUuid: args.proposalAccountUuid,
        network: args.network,
        flowKind: args.flowKind,
        fundingPool: args.fundingPool,
        addressType: args.addressType,
        requiresTransparentInputs: args.requiresTransparentInputs,
      );
    }
    broadcasts.add(args);
    payloads.add(keystone ?? ledger);
    if (askForParams) paramsAnswer.add(await confirmSaplingParamsDownload());
    if (sent == outcomes.length) return Completer<Never>().future;
    return outcomes[sent++];
  }

  bool askForParams = false;

  /// Give the real parameter check an isolated wallet directory.
  void installParams({bool missing = false, bool blockDownload = false}) {
    final root = Directory.systemTemp.createTempSync('pool_migration_');
    addTearDown(() => root.deleteSync(recursive: true));
    WalletPathReadBlocker().complete(root.path);
    if (blockDownload) {
      // Force directory creation to fail before any network access.
      File('${root.path}/sapling_params').createSync();
      return;
    }
    if (missing) return;
    final dir = Directory('${root.path}/sapling_params')..createSync();
    for (final name in ['spend', 'output']) {
      File('${dir.path}/sapling-$name.params').createSync();
    }
  }

  /// Let the support directory IO finish for each batch.
  Future<void> settleVault(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 25));
    }
    await tester.pumpAndSettle();
  }

  Future<void> pump(WidgetTester tester, {String? location}) async {
    router = GoRouter(
      initialLocation: location ?? '/home',
      initialExtra: settingsAccount == null
          ? null
          : IronwoodMigrationStatusRequest(
              network: 'main',
              accountUuid: settingsAccount!,
            ),
      routes: [
        GoRoute(path: '/settings', builder: (_, _) => const Text('settings')),
        GoRoute(
          path: '/home',
          builder: (_, _) => Consumer(
            builder: (context, ref, _) => Column(
              children: [
                const Text('home'),
                for (final cta in watchPoolMigrationHomeCtas(ref, context.l10n))
                  MobileMigrationBanner(
                    tapKey: cta.key,
                    label: cta.label,
                    mark: cta.warns
                        ? MobileMigrationBannerMark.warning
                        : MobileMigrationBannerMark.pulse,
                    background: cta.background,
                    onTap: cta.onTap(context, context.push),
                  ),
              ],
            ),
          ),
        ),
        GoRoute(path: '/send', builder: (_, _) => const Text('payment')),
        GoRoute(path: crossing.introRoute, builder: (_, _) => intro),
        if (crossing.hasPrivateWay)
          GoRoute(
            path: crossing.optionsRoute,
            builder: (_, _) => const Text('options'),
          ),
        GoRoute(
          path: crossing.reviewRoute,
          builder: (_, _) => review(broadcast),
        ),
        for (final device in ['keystone', 'ledger'])
          GoRoute(
            path: '/send/$device-sign',
            builder: (context, state) => _SignPage(this, device, state.extra!),
          ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appBootstrapProvider.overrideWithValue(_bootstrap(this)),
          if (vaultSigner != null)
            vaultSignerProvider.overrideWithValue(vaultSigner!),
          syncProvider.overrideWith(() => sync),
          if (recovery != null)
            noteRecoveryProvider.overrideWith(() => recovery!),
          ironwoodHomeMigrationPresentationProvider.overrideWithValue(
            const IronwoodHomeMigrationCtaState.hidden(),
          ),
          optionalOrchardMigrationProvider.overrideWith(
            (_) async => (
              account: const IronwoodMigrationStatusRequest(
                network: 'main',
                accountUuid: 'account',
              ),
              orchardBalance: plan.inputZatoshi,
            ),
          ),
          poolMigrationServiceProvider.overrideWithValue(_Service(this)),
          poolMigrationOfferProvider(crossing).overrideWith(
            (_) => offered ? PoolMigrationOffer.of(plan, paused: paused) : null,
          ),
          unmovablePoolBalanceProvider(
            poolMigrationTestCrossing,
          ).overrideWith((_) => unmovable),
          poolPauseProvider(
            poolMigrationTestCrossing,
          ).overrideWith(() => _Pause(this)),
        ],
        child: MaterialApp.router(
          routerConfig: router,
          localizationsDelegates: appLocalizationsDelegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(disableAnimations: reduceMotion),
            child: AppTheme(data: theme, child: child!),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  /// Opens the move from a payment that needs it first.
  Future<void> openFromPayment(WidgetTester tester) async {
    unawaited(router.push('/send'));
    await tester.pumpAndSettle();
    unawaited(router.push(poolMigrationTestCrossing.introRoute));
    await tester.pumpAndSettle();
  }

  String get location => router.state.uri.path;
}

/// Stands in for the phone's signing pages.
class _SignPage extends StatefulWidget {
  const _SignPage(this.harness, this.device, this.args);

  final PoolMigrationHarness harness;
  final String device;
  final Object args;

  @override
  State<_SignPage> createState() => _SignPageState();
}

class _SignPageState extends State<_SignPage> {
  @override
  void initState() {
    super.initState();
    final harness = widget.harness;
    final index = harness.signed.length;
    harness.signed.add(widget.args as SendReviewArgs);
    if (index == harness.signatures.length) return;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => context.pop(harness.signatures[index]),
    );
  }

  @override
  Widget build(BuildContext context) => Text('sign with ${widget.device}');
}

class _Service implements PoolMigrationService {
  _Service(this.harness);

  final PoolMigrationHarness harness;

  @override
  Future<PoolMigrationPlan> readPlan(String account, PoolCrossing crossing) =>
      reviewPlan(account, crossing);

  @override
  Future<PoolMigrationPlan> reviewPlan(
    String account,
    PoolCrossing crossing,
  ) async {
    harness.reviews++;
    if (harness.reviewError case final error?) throw error;
    return harness.plan;
  }

  @override
  Future<SendReviewArgs> proposeBatch(
    PoolMigrationPlan plan,
    rust_pool.PoolMigrationBatch batch,
  ) async {
    await harness.proposeGate?.future;
    if (harness.proposeError case final error?) throw error;
    harness.proposed.add(batch);
    return SendReviewArgs(
      proposalId: BigInt.from(harness.proposed.length),
      sendFlowId: 'flow-${harness.proposed.length}',
      proposalAccountUuid: plan.accountUuid,
      address: '',
      addressType: 'unified',
      amountZatoshi: batch.inputZatoshi - batch.feeZatoshi,
      feeZatoshi: batch.feeZatoshi,
      needsSaplingParams: plan.crossing == PoolCrossing.saplingToIronwood,
      flowKind: SendFlowKind.poolMigration,
    );
  }
}

class _Pause extends PoolPauseNotifier {
  _Pause(this.harness) : super(poolMigrationTestCrossing);

  final PoolMigrationHarness harness;

  @override
  Future<PoolPause?> build() async => null;

  @override
  Future<void> report(int height, String? txid) async =>
      harness.reportedPauses.add((height: height, txid: txid));
}

/// Install once per test file with `RustLib.initMock`, then point [harness] at
/// the one under test.
class PoolMigrationRustApi extends Fake implements RustLibApi {
  late PoolMigrationHarness harness;

  @override
  Future<void> crateApiSyncDiscardProposal({
    required BigInt proposalId,
    required String sendFlowId,
  }) async => harness.discarded.add(proposalId);
}

AppBootstrapState _bootstrap(PoolMigrationHarness it) => AppBootstrapState(
  initialLocation: '/home',
  initialAccountState: AccountState(
    accounts: [
      AccountInfo(
        uuid: 'account',
        name: 'Account',
        order: 0,
        isHardware: it._accountSigner != null,
        hardwareSignerKind: it._accountSigner,
        zip32AccountIndex: 0,
      ),
    ],
    activeAccountUuid: 'account',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: const RpcEndpointConfig(
    networkName: 'main',
    lightwalletdUrl: 'https://zec.example:443',
    presetId: kCustomRpcEndpointPresetId,
  ),
  themeMode: ThemeMode.light,
  privacyModeEnabled: it.privacyMode,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

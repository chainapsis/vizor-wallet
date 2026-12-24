import 'dart:async';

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
import 'package:zcash_wallet/src/features/migration/providers/pool_migration_provider.dart';
import 'package:zcash_wallet/src/features/migration/screens/pool_migration_run.dart';
import 'package:zcash_wallet/src/features/migration/services/pool_migration_service.dart';
import 'package:zcash_wallet/src/features/migration/widgets/mobile/mobile_ironwood_migration_attention.dart';
import 'package:zcash_wallet/src/features/migration/widgets/pool_migration_home_cta.dart';
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/pool_migration.dart' as rust_pool;
import 'package:zcash_wallet/src/rust/frb_generated.dart';

import '../fakes/fake_sync_notifier.dart';

const poolMigrationTestCrossing = PoolCrossing.saplingToIronwood;

/// Batches of [zatoshi], each for a fee of 4,000.
PoolMigrationPlan poolMigrationTestPlan(
  List<int> zatoshi, {
  PoolCrossing crossing = poolMigrationTestCrossing,
}) => PoolMigrationPlan(
  crossing: crossing,
  accountUuid: 'account',
  batches: [
    for (final value in zatoshi)
      rust_pool.PoolMigrationBatch(
        inputZatoshi: BigInt.from(value),
        feeZatoshi: BigInt.from(4000),
        noteCount: 1,
      ),
  ],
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

  /// The device that signs for the account.
  HardwareSignerKind? signer;

  /// What the phone's signing page answers, in order. One past the end stays.
  List<Object?> signatures = [];
  bool paused = false;
  bool offered = true;
  BigInt? unmovable;
  bool privacyMode = false;
  AppThemeData theme = AppThemeData.light;

  /// The banner's pulse keeps a test from settling, so motion is off.
  bool reduceMotion = true;

  /// Thrown by the next plan read or proposal.
  Object? reviewError;
  Object? proposeError;

  /// How each transaction ends, in order. One past the end never finishes.
  List<SendBroadcastOutcome> outcomes = [];

  /// Holds back the next proposal until completed.
  Completer<void>? proposeGate;

  final proposed = <rust_pool.PoolMigrationBatch>[];
  final reportedPauses = <PoolPause>[];
  final discarded = <BigInt>[];

  /// The transactions a device was asked to sign, and what was broadcast.
  final signed = <SendReviewArgs>[];
  final payloads = <Object?>[];
  var reviews = 0;
  var sent = 0;
  final paramsAnswer = <bool>[];
  late final sync = FakeSyncNotifier(
    SyncState(
      accountUuid: 'account',
      hasAccountScopedData: true,
      isSyncComplete: true,
      scannedHeight: 4000000,
      chainTipHeight: 4000000,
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
    proposalConsumed: phase != SendBroadcastPhase.failed,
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
    payloads.add(keystone ?? ledger);
    if (askForParams) paramsAnswer.add(await confirmSaplingParamsDownload());
    if (sent == outcomes.length) return Completer<Never>().future;
    return outcomes[sent++];
  }

  bool askForParams = false;

  Future<void> pump(WidgetTester tester, {String? location}) async {
    router = GoRouter(
      initialLocation: location ?? '/home',
      routes: [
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
                    onTap: cta.route == null
                        ? null
                        : () => context.push(cta.route!),
                  ),
              ],
            ),
          ),
        ),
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
          appBootstrapProvider.overrideWithValue(
            _bootstrap(privacyMode, signer),
          ),
          syncProvider.overrideWith(() => sync),
          poolMigrationServiceProvider.overrideWithValue(_Service(this)),
          poolMigrationOfferProvider(poolMigrationTestCrossing).overrideWith(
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

AppBootstrapState _bootstrap(bool privacyMode, HardwareSignerKind? signer) =>
    AppBootstrapState(
      initialLocation: '/home',
      initialAccountState: AccountState(
        accounts: [
          AccountInfo(
            uuid: 'account',
            name: 'Account',
            order: 0,
            isHardware: signer != null,
            hardwareSignerKind: signer,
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
      privacyModeEnabled: privacyMode,
      isPasswordConfigured: true,
      isUnlocked: true,
      passwordRotationRecoveryFailed: false,
    );

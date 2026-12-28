import 'package:zcash_wallet/src/features/quantum_safe/post_quantum_routes.dart';
import 'package:zcash_wallet/src/core/widgets/app_loading_icon.dart';
import 'package:zcash_wallet/src/features/send/screens/mobile/mobile_send_status_screen.dart';
import 'package:zcash_wallet/src/features/send/screens/send_status_screen.dart'
    show SendStatusScreen;
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/features/quantum_safe/quantum_safe_hardware.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/widgets/amount_price_loading_bar.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_address_verify_sheet.dart';
import 'package:zcash_wallet/src/features/send/widgets/verify_address_modal.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/providers/post_quantum_activation_provider.dart';
import 'package:zcash_wallet/src/providers/zec_price_change_provider.dart';
import 'dart:async';
import 'package:zcash_wallet/src/core/zcash/block_spacing.dart';
import 'package:zcash_wallet/src/core/zcash/spendable_wait.dart';
import 'package:zcash_wallet/src/providers/block_spacing_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/src/core/theme/app_theme_host.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_vault_flow.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_vault_screens.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/post_quantum_amount_view.dart';
import 'package:zcash_wallet/src/features/settings/settings_focus.dart';
import 'package:zcash_wallet/src/features/quantum_safe/quantum_vault_proposal_cleanup.dart';
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/providers/privacy_mode_provider.dart';
import '../../fakes/fake_sync_notifier.dart';
import '../../support/app_test_fonts.dart';
import 'vault_dialog_checks.dart';

class _Prices extends ZecHomeMarketDataNotifier {
  @override
  ZecHomeMarketDataState build() => const ZecHomeMarketDataState();
  void updatePrice({required bool loading, double? price}) {
    state = ZecHomeMarketDataState(
      isLoading: loading,
      displayData: price == null ? null : ZecMarketData(usdPrice: price),
    );
  }
}

class _LedgerApi extends Fake implements RustLibApi {
  @override
  int crateApiLedgerLedgerBonsaiProposalCoins({
    required BigInt proposalId,
    required String sendFlowId,
  }) => 2;
}

class _Accounts extends AccountNotifier {
  _Accounts(this.keystone, this.ledger, this.vault);
  final bool keystone, ledger, vault;
  @override
  Future<AccountState> build() async => AccountState(
    accounts: [
      AccountInfo(
        uuid: 'a',
        name: 'A',
        order: 0,
        isHardware: keystone || ledger || vault,
        zip32AccountIndex: vault ? 0 : null,
        hardwareSignerKind: vault
            ? HardwareSignerKind.vault
            : ledger
            ? HardwareSignerKind.ledger
            : keystone
            ? HardwareSignerKind.keystone
            : null,
      ),
      AccountInfo(uuid: 'b', name: 'B', order: 1),
    ],
    activeAccountUuid: 'a',
    activeAddress: 'stale-dart-address',
  );
  void switchTo(String id) => state = AsyncData(
    AccountState(
      accounts: const [
        AccountInfo(uuid: 'a', name: 'A', order: 0),
        AccountInfo(uuid: 'b', name: 'B', order: 1),
      ],
      activeAccountUuid: id,
    ),
  );
}

class _Privacy extends PrivacyModeNotifier {
  void hide(bool value) => state = value;
  @override
  bool build() => false;
}

class _DepositSync extends FakeSyncNotifier {
  _DepositSync()
    : super(
        SyncState(
          accountUuid: 'a',
          hasAccountScopedData: true,
          hasBalanceData: true,
          isSyncComplete: true,
          chainTipHeight: 100,
          scannedHeight: 100,
          ironwoodBalance: BigInt.from(100000000),
          transparentBalance: BigInt.from(100000000),
        ),
      );

  final discoveryRequests = <bool>[];
  Future<void>? maxWait;

  @override
  Future<T> runWithAuthoritativeSpendable<T>({
    required String accountUuid,
    required Future<T> Function() operation,
    bool quantumSafe = false,
    bool prepareHardwareKeys = false,
  }) async {
    discoveryRequests.add(quantumSafe);
    if (maxWait != null) await maxWait;
    return rust_sync.SendMaxEstimateResult(
          amountZatoshi: BigInt.from(99990000),
          feeZatoshi: BigInt.from(10000),
          needsSaplingParams: false,
        )
        as T;
  }
}

class _Cleanup extends QuantumVaultProposalCleanup {
  final released = <SendReviewArgs>[];

  /// Releases still to fail, as with a busy wallet database.
  int failures = 0;
  @override
  Future<bool> release(SendReviewArgs args, SyncNotifier sync) async {
    if (failures > 0) {
      failures--;
      return false;
    }
    released.add(args);
    return true;
  }
}

SendReviewArgs _proposal(String account, String address, BigInt amount) =>
    SendReviewArgs(
      proposalId: BigInt.one,
      sendFlowId: 'withdraw',
      proposalAccountUuid: account,
      address: address,
      addressType: 'unified',
      amountZatoshi: amount,
      feeZatoshi: BigInt.from(275000),
      needsSaplingParams: false,
      fundingPool: 'quantum_safe_only',
      flowKind: SendFlowKind.quantumSafeMoveOut,
    );

void withdrawTests() {
  setUpAll(loadAppTestFonts);
  Future<({GoRouter router, ProviderContainer container})> mount(
    WidgetTester tester, {
    required _Cleanup cleanup,
    bool deposit = false,
    FutureOr<BigInt> Function(VaultFeeQuery)? fee,
    MobileSendBroadcastRunner? broadcast,
    SendReviewArgs? depositReview,
    SendReviewArgs? retryDeposit,
    Future<SendReviewArgs> Function()? depositProposal,
    bool keystone = false,
    bool ledger = false,
    bool vault = false,
    _DepositSync? depositSync,
    QuantumVaultReceiverLoader? receiverLoader,
    _Prices? prices,
    Future<BigInt> Function(WidgetRef, String, String)? max,
    Future<SendReviewArgs> Function(WidgetRef, String, String, BigInt)? propose,
  }) async {
    await tester.binding.setSurfaceSize(
      kAppFormFactor == AppFormFactor.mobile
          ? const Size(393, 852)
          : const Size(1080, 850),
    );
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        ...buildPostQuantumDesktopRoutes(),
        GoRoute(path: '/', builder: (_, _) => const Text('Vault')),
        if (broadcast != null)
          GoRoute(
            path: '/send/status',
            pageBuilder: (_, state) => CustomTransitionPage<LedgerReviewReturn>(
              key: state.pageKey,
              opaque: false,
              transitionsBuilder: (_, _, _, child) => child,
              child: kAppFormFactor == AppFormFactor.desktop
                  ? SendStatusScreen(
                      args: state.extra! as SendReviewArgs,
                      ledgerReview: true,
                      broadcastRunner: broadcast,
                    )
                  : MobileSendStatusScreen(
                      args: state.extra! as SendReviewArgs,
                      ledgerReview: true,
                      broadcastRunner: broadcast,
                    ),
            ),
          ),
        GoRoute(
          path: '/deposit-review',
          builder: (_, state) =>
              QuantumVaultReviewRoute(args: state.extra! as SendReviewArgs),
        ),
        GoRoute(
          path: '/send/keystone-sign',
          builder: (_, _) => const Text('Keystone signing'),
        ),
        GoRoute(path: '/send/status', builder: (_, _) => const Text('Status')),
        GoRoute(
          path: '/settings',
          builder: (_, _) => const Text('Settings screen'),
        ),
        GoRoute(
          path: '/withdraw',
          builder: (_, _) => depositReview != null
              ? QuantumVaultReviewRoute(args: depositReview)
              : deposit
              ? const QuantumVaultMoveInRoute()
              : const QuantumVaultMoveOutRoute(),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultFeeProvider.overrideWith(
            (ref, query) => fee?.call(query) ?? BigInt.from(10000),
          ),
          appBootstrapProvider.overrideWithValue(
            AppBootstrapState(
              initialLocation: '/withdraw',
              initialAccountState: const AccountState(
                accounts: [
                  AccountInfo(uuid: 'a', name: 'A', order: 0),
                  AccountInfo(uuid: 'b', name: 'B', order: 1),
                ],
                activeAccountUuid: 'a',
              ),
              initialSyncSnapshot: AppSyncSnapshot.empty,
              network: 'test',
              rpcEndpointConfig: defaultRpcEndpointConfig('test'),
              themeMode: ThemeMode.dark,
              privacyModeEnabled: false,
              isPasswordConfigured: true,
              isUnlocked: true,
              passwordRotationRecoveryFailed: false,
            ),
          ),
          postQuantumActiveProvider.overrideWithValue(true),
          blockSpacingProvider.overrideWithValue(
            const BlockSpacing(
              preNu7BlockSeconds: 75,
              nu7BlockSeconds: 25,
              nu7ActivationHeight: 1,
            ),
          ),
          if (prices == null)
            zecHomeUsdUnitPriceProvider.overrideWithValue(70)
          else
            zecHomeMarketDataStateProvider.overrideWith(() => prices),
          accountProvider.overrideWith(
            () => _Accounts(keystone, ledger, vault),
          ),
          bonsaiHardwareEnabledProvider.overrideWithValue(keystone || ledger),
          privacyModeProvider.overrideWith(_Privacy.new),
          syncProvider.overrideWith(
            () =>
                depositSync ??
                FakeSyncNotifier(
                  SyncState(
                    accountUuid: 'a',
                    hasAccountScopedData: true,
                    hasBalanceData: true,
                    chainTipHeight: 100,
                    scannedHeight: 100,
                    quantumSafeTotalBalance: BigInt.from(100000000),
                    quantumSafeBalance: BigInt.from(100000000),
                    hasQuantumSafeBalanceData: true,
                  ),
                ),
          ),
          if (receiverLoader != null)
            quantumVaultReceiverLoaderProvider.overrideWithValue(
              receiverLoader,
            ),
          vaultCachedReceiverProvider.overrideWith(
            (ref, account) async => "test-receiver",
          ),
          quantumVaultProposalCleanupProvider.overrideWithValue(cleanup),
          if (depositProposal != null)
            quantumVaultProposeMoveProvider.overrideWithValue(
              (_, _) => depositProposal(),
            ),
          if (retryDeposit != null)
            quantumVaultProposeMoveProvider.overrideWithValue(
              (_, _) async => retryDeposit,
            ),
          postQuantumWithdrawReceiverProvider.overrideWithValue(
            (ref, account) async => 'native-$account',
          ),
          postQuantumWithdrawMaxProvider.overrideWithValue(
            max ?? (ref, account, address) async => BigInt.from(99725000),
          ),
          postQuantumWithdrawProposerProvider.overrideWithValue(
            propose ??
                (ref, account, address, amount) async =>
                    _proposal(account, address, amount),
          ),
        ],
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: appSupportedLocales(),
          routerConfig: router,
          builder: (_, child) =>
              AppThemeHost(themeMode: ThemeMode.dark, child: child!),
        ),
      ),
    );
    await tester.pumpAndSettle();
    unawaited(router.push<void>('/withdraw'));
    await tester.pumpAndSettle();
    return (
      router: router,
      container: ProviderScope.containerOf(
        tester.element(
          find.byType(
            depositReview != null
                ? QuantumVaultReviewRoute
                : deposit
                ? QuantumVaultMoveInRoute
                : QuantumVaultMoveOutRoute,
          ),
        ),
      ),
    );
  }

  PostQuantumAmountView amountView(WidgetTester tester) =>
      tester.widget(find.byType(PostQuantumAmountView));

  testWidgets(
    'Vizor Vault deposits can switch from shielded to transparent funds',
    (tester) async {
      await mount(
        tester,
        cleanup: _Cleanup(),
        deposit: true,
        vault: true,
        depositSync: _DepositSync(),
      );
      final view = tester.widget<QuantumVaultMoveInView>(
        find.byType(QuantumVaultMoveInView),
      );
      expect(view.source, QuantumVaultSource.shielded);
      expect(amountView(tester).onChooseSource, isNotNull);
      view.onSourceChanged!(QuantumVaultSource.transparent);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<QuantumVaultMoveInView>(find.byType(QuantumVaultMoveInView))
            .source,
        QuantumVaultSource.transparent,
      );
    },
  );

  testWidgets('Vizor Vault withdrawals use the account shielded receiver', (
    tester,
  ) async {
    await mount(tester, cleanup: _Cleanup(), vault: true);
    expect(amountView(tester).destinationAddress, 'native-a');
  });

  for (final deposit in [true, false]) {
    testWidgets('Keystone opens the vault amount page (deposit=$deposit)', (
      tester,
    ) async {
      await mount(
        tester,
        cleanup: _Cleanup(),
        deposit: deposit,
        keystone: true,
      );
      expect(find.byType(PostQuantumAmountView), findsOneWidget);
    });
  }

  if (kAppFormFactor == AppFormFactor.desktop) {
    testWidgets(
      'Vault withdrawal cancels Keystone back to review without keeping inputs locked',
      (tester) async {
        final cleanup = _Cleanup();
        final h = await mount(tester, cleanup: cleanup, keystone: true);
        amountView(tester).controller.text = '0.3';
        await tester.pump();
        amountView(tester).onContinue!();
        await tester.pumpAndSettle();
        Future<void> confirm() async {
          tester
              .widget<QuantumVaultMoveOutView>(
                find.byType(QuantumVaultMoveOutView),
              )
              .onConfirm!();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(find.text('Confirm with Keystone'), findsOneWidget);
        }

        await confirm();
        expect(h.container.read(sendStatusRoutePayloadProvider), isNull);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(
          cleanup.released.single.flowKind,
          SendFlowKind.quantumSafeMoveOut,
        );
        expect(find.text('Confirm with Keystone'), findsNothing);
        expect(find.byType(QuantumVaultMoveOutView), findsOneWidget);
        await confirm();
        expect(cleanup.released, hasLength(1));
      },
    );
  }
  if (kAppFormFactor == AppFormFactor.mobile) {
    testWidgets(
      'a failed Keystone cancel release keeps Review until it succeeds',
      (tester) async {
        final cleanup = _Cleanup();
        final h = await mount(tester, cleanup: cleanup, keystone: true);
        amountView(tester).controller.text = '0.3';
        await tester.pump();
        amountView(tester).onContinue!();
        await tester.pumpAndSettle();
        QuantumVaultMoveOutView review() =>
            tester.widget<QuantumVaultMoveOutView>(
              find.byType(QuantumVaultMoveOutView),
            );
        review().onConfirm!();
        await tester.pumpAndSettle();
        final args = h.router.state.extra! as SendReviewArgs;
        cleanup.failures = 2;
        h.router.pop();
        await tester.pumpAndSettle();
        expect(cleanup.released, isEmpty);
        expect(review().onConfirm, isNull);
        review().onCancel!();
        await tester.pumpAndSettle();
        expect(cleanup.released, [args]);
        expect(find.byType(QuantumVaultMoveOutRoute), findsNothing);
      },
    );
    for (final deposit in [true, false]) {
      for (final cancel in [true, false]) {
        testWidgets(
          'Vault waits for Keystone (deposit=$deposit, cancel=$cancel)',
          (tester) async {
            final cleanup = _Cleanup();
            SendReviewArgs depositArgs(int id) => SendReviewArgs(
              proposalId: BigInt.from(id),
              sendFlowId: 'deposit-$id',
              proposalAccountUuid: 'a',
              address: 'test-receiver',
              addressType: 'quantum_safe',
              amountZatoshi: BigInt.from(30000000),
              feeZatoshi: BigInt.from(10000),
              needsSaplingParams: false,
              fundingPool: 'ironwood',
              flowKind: SendFlowKind.quantumSafeMoveIn,
            );
            final h = await mount(
              tester,
              cleanup: cleanup,
              keystone: true,
              deposit: deposit,
              retryDeposit: deposit ? depositArgs(2) : null,
            );
            void confirm() => deposit
                ? tester
                      .widget<QuantumVaultReviewView>(
                        find.byType(QuantumVaultReviewView),
                      )
                      .onConfirm!()
                : tester
                      .widget<QuantumVaultMoveOutView>(
                        find.byType(QuantumVaultMoveOutView),
                      )
                      .onConfirm!();
            if (deposit) {
              unawaited(
                h.router.push<void>('/deposit-review', extra: depositArgs(1)),
              );
              await tester.pumpAndSettle();
            } else {
              amountView(tester).controller.text = '0.3';
              await tester.pump();
              amountView(tester).onContinue!();
              await tester.pumpAndSettle();
            }
            confirm();
            await tester.pumpAndSettle();
            expect(find.text('Keystone signing'), findsOneWidget);
            expect(h.container.read(sendStatusRoutePayloadProvider), isNull);
            final args = h.router.state.extra! as SendReviewArgs;
            expect(
              args.flowKind,
              deposit
                  ? SendFlowKind.quantumSafeMoveIn
                  : SendFlowKind.quantumSafeMoveOut,
            );
            final signed = KeystoneBroadcastArgs(
              reviewArgs: args,
              quantumSafe: true,
              pcztWithProofs: const [],
              pcztWithSignatures: const [
                [1],
              ],
            );
            h.router.pop(cancel ? null : signed);
            await tester.pumpAndSettle();
            if (cancel) {
              expect(cleanup.released, [args]);
              expect(find.text('Status'), findsNothing);
              expect(
                find.byType(
                  deposit ? QuantumVaultReviewRoute : QuantumVaultMoveOutRoute,
                ),
                findsOneWidget,
              );
              // The next Confirm signs a new proposal, never the released one.
              confirm();
              await tester.pumpAndSettle();
              expect(find.text('Keystone signing'), findsOneWidget);
              expect(h.router.state.extra, isNot(same(args)));
              expect(cleanup.released, [args]);
            } else {
              expect(h.router.state.extra, same(signed));
              expect(
                h.container.read(sendStatusRoutePayloadProvider),
                same(signed),
              );
              expect(find.text('Status'), findsOneWidget);
              expect(cleanup.released, isEmpty);
            }
          },
        );
      }
    }
    testWidgets('price skeleton only appears during an uncached lookup', (
      tester,
    ) async {
      final prices = _Prices();
      await mount(tester, cleanup: _Cleanup(), prices: prices);
      amountView(tester).controller.text = '0.3';
      prices.updatePrice(loading: true);
      await tester.pump();
      expect(find.byType(AmountPriceLoadingBar), findsOneWidget);
      prices.updatePrice(loading: true, price: 70);
      await tester.pump();
      expect(find.byType(AmountPriceLoadingBar), findsNothing);
      expect(find.text(r'$21.00'), findsOneWidget);
      prices.updatePrice(loading: false);
      await tester.pump();
      expect(find.byType(AmountPriceLoadingBar), findsNothing);
      expect(find.text('—'), findsOneWidget);
    });
  }

  testWidgets('only Shielded deposit Max can use the cached PQ receiver', (
    tester,
  ) async {
    final sync = _DepositSync();
    final preparations = <bool>[];
    await mount(
      tester,
      cleanup: _Cleanup(),
      deposit: true,
      depositSync: sync,
      receiverLoader: (ref, account, {prepareForSend = false}) async {
        preparations.add(prepareForSend);
        return 'prepared-receiver';
      },
    );
    amountView(tester).onMax!();
    await tester.pumpAndSettle();
    expect(sync.discoveryRequests, [false]);
    expect(preparations, isEmpty);
    expect(amountView(tester).controller.text, '0.9999');
    tester
        .widget<QuantumVaultMoveInView>(find.byType(QuantumVaultMoveInView))
        .onSourceChanged!(QuantumVaultSource.transparent);
    await tester.pumpAndSettle();
    amountView(tester).onMax!();
    await tester.pumpAndSettle();
    expect(preparations, [true]);
    expect(sync.discoveryRequests, [false, true]);
  });

  testWidgets(
    'Changing the deposit source clears the capped Max amount and warning',
    (tester) async {
      final pending = Completer<void>();
      final sync = _DepositSync()..maxWait = pending.future;
      await mount(
        tester,
        cleanup: _Cleanup(),
        deposit: true,
        depositSync: sync,
      );
      amountView(tester).onMax!();
      await tester.pump();
      pending.completeError(
        rust_sync.ApiWalletError(
          code: rust_sync.ApiWalletErrorCode.quantumSafeSignerLimit,
          message: 'Native error',
          signerLimit: rust_sync.ApiSignerLimit(
            device: 'Ledger',
            coins: 32,
            needed: 101,
            sendableZatoshi: BigInt.from(50000000),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(amountView(tester).controller.text, '0.50');
      expect(find.textContaining('Up to 0.50'), findsOneWidget);
      expect(amountView(tester).notice!.onAction, isNull);
      tester
          .widget<QuantumVaultMoveInView>(find.byType(QuantumVaultMoveInView))
          .onSourceChanged!(QuantumVaultSource.transparent);
      await tester.pumpAndSettle();
      expect(amountView(tester).controller.text, isEmpty);
      expect(amountView(tester).notice, isNull);
      expect(amountView(tester).onContinue, isNull);
    },
  );

  testWidgets(
    'deposit shows the first confirming Ironwood receipt but never on transparent',
    (tester) async {
      final mounted = await mount(tester, cleanup: _Cleanup(), deposit: true);
      final sync =
          mounted.container.read(syncProvider.notifier) as FakeSyncNotifier;
      final first = SyncState(
        accountUuid: 'a',
        hasAccountScopedData: true,
        hasBalanceData: true,
        isSyncComplete: true,
        chainTipHeight: 100,
        scannedHeight: 100,
        ironwoodBalance: BigInt.zero,
        transparentBalance: BigInt.zero,
        pendingSpendable: PendingSpendable(
          tipHeight: 100,
          entries: [
            rust_sync.PendingSpendableEntry(
              pool: 'ironwood',
              txidHex: 'deposit',
              value: BigInt.from(100000000),
              isChange: false,
              blocksUntilSpendable: 5,
              confirmations: 1,
            ),
          ],
        ),
      );
      sync.emit(first);
      await tester.pumpAndSettle();
      amountView(tester).controller.text = '0.5';
      await tester.pumpAndSettle();
      expect(amountView(tester).waitLabel, 'Available in 1–3 min');
      expect(amountView(tester).onMax, isNull);
      sync.emit(first.copyWith(transparentBalance: BigInt.from(100000000)));
      await tester.pumpAndSettle();
      expect(amountView(tester).waitLabel, 'Available in 1–3 min');
      tester
          .widget<QuantumVaultMoveInView>(find.byType(QuantumVaultMoveInView))
          .onSourceChanged!(QuantumVaultSource.transparent);
      await tester.pumpAndSettle();
      expect(amountView(tester).wait, isNull);
      expect(amountView(tester).controller.text, isEmpty);
    },
  );

  testWidgets('withdraw waits only for vault funds and never auto-submits', (
    tester,
  ) async {
    var calls = 0;
    final mounted = await mount(
      tester,
      cleanup: _Cleanup(),
      propose: (ref, account, address, amount) async {
        calls++;
        return _proposal(account, address, amount);
      },
    );
    final sync =
        mounted.container.read(syncProvider.notifier) as FakeSyncNotifier;
    SyncState state(bool confirmed) => SyncState(
      accountUuid: 'a',
      hasAccountScopedData: true,
      hasBalanceData: true,
      hasQuantumSafeBalanceData: true,
      quantumSafeTotalBalance: BigInt.from(200000000),
      quantumSafeBalance: BigInt.from(confirmed ? 200000000 : 100000000),
      isSyncComplete: true,
      scannedHeight: 100,
      chainTipHeight: 100,
      pendingSpendable: PendingSpendable(
        tipHeight: 100,
        entries: [
          for (final pool in ['ironwood', if (!confirmed) 'quantum_safe'])
            rust_sync.PendingSpendableEntry(
              pool: pool,
              txidHex: pool,
              value: BigInt.from(100000000),
              isChange: false,
              blocksUntilSpendable: 5,
              confirmations: 1,
            ),
        ],
      ),
    );
    sync.emit(state(false));
    await tester.pumpAndSettle();
    final input = amountView(tester).controller;
    input.text = '2';
    await tester.pumpAndSettle();
    expect(
      amountView(tester).waitLabel,
      isNull,
      reason: 'must also cover the fee',
    );
    expect(amountView(tester).notice, isNotNull);
    input.text = '1.5';
    await tester.pumpAndSettle();
    const eta = 'Available in 1–3 min';
    final button = find.widgetWithText(AppButton, eta);
    expect(tester.widget<AppButton>(button).onPressed, isNull);
    final mobile = kAppFormFactor == AppFormFactor.mobile;
    await tester.tap(
      mobile
          ? find.textContaining(' in 1–3 min').first
          : find.byKey(const ValueKey('send_spendable_wait_button')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Available now'), findsOneWidget);
    expect(find.text('Just received'), findsOneWidget);
    if (mobile) {
      await tester.tap(find.text('Close'));
    } else {
      await tester.tapAt(const Offset(12, 12));
    }
    await tester.pumpAndSettle();
    sync.emit(state(true));
    await tester.pumpAndSettle();
    expect(amountView(tester).wait, isNull);
    expect(amountView(tester).onContinue, isNotNull);
    expect(input.text, '1.5');
    expect(calls, 0);
  });

  for (final deposit in [false, true]) {
    testWidgets(
      'A manually entered amount still requires accepting the signer limit (deposit=$deposit)',
      (tester) async {
        final harness = await mount(
          tester,
          cleanup: _Cleanup(),
          deposit: deposit,
          depositSync: deposit ? _DepositSync() : null,
          fee: (query) {
            if (query.amount > BigInt.from(50000000)) {
              throw rust_sync.ApiWalletError(
                code: rust_sync.ApiWalletErrorCode.quantumSafeSignerLimit,
                message: 'Native error',
                signerLimit: rust_sync.ApiSignerLimit(
                  device: deposit ? 'Ledger' : 'Keystone',
                  coins: 8,
                  needed: 9,
                  sendableZatoshi: BigInt.from(50000000),
                ),
              );
            }
            return BigInt.from(10000);
          },
        );
        amountView(tester).controller.text = '0.80';
        await tester.pumpAndSettle();
        final view = amountView(tester);
        expect(view.controller.text, '0.80');
        expect(view.onContinue, isNull);
        expect(find.textContaining('Up to 0.50'), findsOneWidget);
        final privacy =
            harness.container.read(privacyModeProvider.notifier) as _Privacy;
        privacy.hide(true);
        await tester.pump();
        expect(find.textContaining('0.50'), findsNothing);
        privacy.hide(false);
        await tester.pump();
        await tester.tap(find.text('Use'));
        await tester.pumpAndSettle();
        expect(view.controller.text, '0.50');
        expect(amountView(tester).notice, isNull);
        expect(amountView(tester).onContinue, isNotNull);
      },
    );
  }
  for (final deposit in [true, false]) {
    testWidgets(
      'Editing an amount while preparing a move drops the old draft (deposit=$deposit)',
      (tester) async {
        final cleanup = _Cleanup();
        final pending = Completer<void>();
        final started = Completer<void>();
        await mount(
          tester,
          cleanup: cleanup,
          deposit: deposit,
          depositSync: deposit ? _DepositSync() : null,
          receiverLoader: (_, _, {prepareForSend = false}) async {
            started.complete();
            await pending.future;
            return 'prepared';
          },
          propose: (_, account, address, amount) async {
            started.complete();
            await pending.future;
            return _proposal(account, address, amount);
          },
        );
        final input = amountView(tester).controller;
        input.text = '0.3';
        await tester.pump();
        amountView(tester).onContinue!();
        await tester.pump();
        expect(started.isCompleted, isTrue);
        input.text = '0.4';
        pending.complete();
        await tester.pumpAndSettle();
        expect(amountView(tester).controller.text, '0.4');
        expect(amountView(tester).onContinue, isNotNull);
        expect(cleanup.released, hasLength(deposit ? 0 : 1));
      },
    );
    for (final draft in [deposit ? '0.3' : '', '0.50']) {
      testWidgets(
        'Max fills the device limit and checks the fee before Continue (deposit=$deposit, draft=$draft)',
        (tester) async {
          final pending = Completer<void>();
          final sync = _DepositSync()..maxWait = pending.future;
          final checkedFee = Completer<BigInt>();
          final quotes = <BigInt>[];
          final harness = await mount(
            tester,
            cleanup: _Cleanup(),
            deposit: deposit,
            depositSync: deposit ? sync : null,
            fee: (q) {
              quotes.add(q.amount);
              if (pending.isCompleted) return checkedFee.future;
              return BigInt.from(10000);
            },
            max: (_, _, _) async {
              await pending.future;
              return BigInt.one;
            },
          );
          final input = amountView(tester).controller;

          input.value = TextEditingValue(
            text: draft,
            selection: TextSelection.collapsed(offset: draft.length),
          );
          await tester.pumpAndSettle();
          quotes.clear();
          amountView(tester).onMax!();
          await tester.pump();
          final suggestion = BigInt.from(50000000);
          pending.completeError(
            rust_sync.ApiWalletError(
              code: rust_sync.ApiWalletErrorCode.quantumSafeSignerLimit,
              message: 'Native error',
              signerLimit: rust_sync.ApiSignerLimit(
                device: deposit ? 'Ledger' : 'Keystone',
                coins: deposit ? 32 : 8,
                needed: deposit ? 101 : 51,
                sendableZatoshi: suggestion,
              ),
            ),
          );
          await tester.pump();
          await tester.pump();
          expect(input.text, '0.50');
          expect(quotes.last, suggestion);
          expect(amountView(tester).onContinue, isNull);
          checkedFee.complete(BigInt.from(10000));
          await tester.pumpAndSettle();
          expect(amountView(tester).onContinue, isNotNull);
          expect(amountView(tester).notice!.onAction, isNull);
          expect(find.text('Use'), findsNothing);
          expect(find.textContaining('Up to 0.50'), findsOneWidget);
          final privacy =
              harness.container.read(privacyModeProvider.notifier) as _Privacy;
          privacy.hide(true);
          await tester.pump();
          expect(find.textContaining('Up to 0.50'), findsNothing);
          expect(find.textContaining('Up to ••••••'), findsOneWidget);
          expect(input.text, '0.50');
          privacy.hide(false);
          await tester.pump();
          expect(find.textContaining('Up to 0.50'), findsOneWidget);
          input.text = '0.25';
          await tester.pumpAndSettle();
          expect(amountView(tester).notice, isNull);
          expect(amountView(tester).onContinue, isNotNull);
        },
      );
    }
    testWidgets('An edited amount ignores late Max errors (deposit=$deposit)', (
      tester,
    ) async {
      final pending = Completer<void>();
      final sync = _DepositSync()..maxWait = pending.future;
      final quotes = <BigInt>[];
      await mount(
        tester,
        cleanup: _Cleanup(),
        deposit: deposit,
        depositSync: deposit ? sync : null,
        fee: (q) {
          quotes.add(q.amount);
          return BigInt.from(10000);
        },
        max: (_, _, _) async {
          await pending.future;
          return BigInt.one;
        },
      );
      amountView(tester).onMax!();
      await tester.pump();
      amountView(tester).controller.text = '0.3';
      pending.completeError(
        rust_sync.ApiWalletError(
          code: rust_sync.ApiWalletErrorCode.quantumSafeSignerLimit,
          message: 'Native error',
          signerLimit: rust_sync.ApiSignerLimit(
            device: 'Ledger',
            coins: 32,
            needed: 33,
            sendableZatoshi: BigInt.from(50000000),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(amountView(tester).notice, isNull);
      expect(amountView(tester).onContinue, isNotNull);
      expect(quotes, contains(BigInt.from(30000000)));
    });
    testWidgets(
      'Sync takes precedence over a late Max failure (deposit=$deposit)',
      (tester) async {
        final pending = Completer<void>();
        final h = await mount(
          tester,
          cleanup: _Cleanup(),
          deposit: deposit,
          depositSync: deposit
              ? (_DepositSync()..maxWait = pending.future)
              : null,
          max: (_, _, _) async {
            await pending.future;
            return BigInt.one;
          },
        );
        final sync =
            h.container.read(syncProvider.notifier) as FakeSyncNotifier;
        final ready = h.container.read(syncProvider).requireValue;
        amountView(tester).controller.text = '0.25';
        await tester.pump();
        amountView(tester).onMax!();
        await tester.pump();
        sync.emit(ready.copyWith(scannedHeight: 80));
        pending.completeError(StateError('offline'));
        await tester.pump();
        await tester.pump();
        expect(amountView(tester).onContinue, isNull);
        expect(amountView(tester).onMax, isNull);
        expect(find.text('Finishing sync…'), findsOneWidget);
        sync.emit(ready);
        await tester.pumpAndSettle();
        expect(amountView(tester).onMax, isNotNull);
      },
    );
  }
  testWidgets(
    'Private queries refusal explains itself in a dialog with Settings',
    (tester) async {
      final h = await mount(
        tester,
        cleanup: _Cleanup(),
        deposit: true,
        depositSync: _DepositSync(),
        receiverLoader: (_, _, {prepareForSend = false}) async {
          // The SDK refuses PQ discovery locally under Private queries.
          throw StateError(
            'status: FailedPrecondition, message: "private retrieval is '
            'required, so PQ transparent addresses are not sent to the index"',
          );
        },
      );
      amountView(tester).controller.text = '0.25';
      await tester.pumpAndSettle();
      amountView(tester).onContinue!();
      await tester.pumpAndSettle();
      // Explained once in a dialog, not as an amount notice.
      expect(
        find.text('Private queries for the vault are coming'),
        findsOneWidget,
      );
      expect(amountView(tester).notice, isNull);
      await tester.tap(
        find.byKey(const ValueKey('vault_private_queries_settings')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Settings screen'), findsOneWidget);
      expect(
        h.container.read(settingsFocusRequestProvider),
        SettingsFocus.privateQueries,
      );
    },
  );
  testWidgets('A draft waits for sync and resumes without editing', (
    tester,
  ) async {
    final harness = await mount(tester, cleanup: _Cleanup());
    final sync =
        harness.container.read(syncProvider.notifier) as FakeSyncNotifier;
    final ready = harness.container.read(syncProvider).requireValue;
    sync.emit(ready.copyWith(scannedHeight: 80));
    amountView(tester).controller.text = '0.25';
    await tester.pump();
    expect(amountView(tester).onContinue, isNull);
    expect(amountView(tester).onMax, isNull);
    expect(find.text('Finishing sync…'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(VaultAmountNotice),
        matching: find.byType(AppLoadingIcon),
      ),
      findsOneWidget,
    );
    sync.emit(ready);
    await tester.pumpAndSettle();
    expect(amountView(tester).notice, isNull);
    expect(amountView(tester).onContinue, isNotNull);
  });
  testWidgets('Fee retry and manual edits discard stale quotes', (
    tester,
  ) async {
    final lateFee = Completer<BigInt>();
    var attempts = 0;
    await mount(
      tester,
      cleanup: _Cleanup(),
      fee: (q) {
        if (q.amount == BigInt.from(10000000)) return lateFee.future;
        if (attempts++ == 0) throw StateError('offline');
        return BigInt.from(10000);
      },
    );
    final input = amountView(tester).controller;
    input.text = '0.1';
    await tester.pump();
    expect(amountView(tester).onContinue, isNull);
    expect(find.text('Checking the fee…'), findsOneWidget);
    input.text = '0.99999';
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Not enough ZEC for the fee'), findsOneWidget);
    expect(amountView(tester).onContinue, isNull);
    input.text = '0.3';
    await tester.pumpAndSettle();
    lateFee.completeError(StateError('stale'));
    await tester.pumpAndSettle();
    expect(amountView(tester).notice, isNull);
    expect(amountView(tester).onContinue, isNotNull);
  });
  if (kAppFormFactor == AppFormFactor.mobile) {
    testWidgets(
      'Deposit cancellation preserves review and a new fee requires another tap',
      (tester) async {
        final cleanup = _Cleanup();
        final attempts = <BigInt>[];
        SendReviewArgs deposit(int id) => SendReviewArgs(
          proposalId: BigInt.from(id),
          sendFlowId: 'in-$id',
          proposalAccountUuid: 'a',
          address: 'native-a',
          addressType: 'quantum_safe',
          amountZatoshi: BigInt.from(30000000),
          feeZatoshi: BigInt.from(id * 10000),
          needsSaplingParams: false,
          fundingPool: 'transparent',
          flowKind: SendFlowKind.quantumSafeMoveIn,
        );
        await mount(
          tester,
          cleanup: cleanup,
          depositReview: deposit(1),
          retryDeposit: deposit(2),
          broadcast:
              ({
                required ref,
                required l10n,
                required args,
                keystone,
                ledger,
                required confirmSaplingParamsDownload,
                shouldAbort,
              }) async {
                attempts.add(args.proposalId);
                return const SendBroadcastOutcome(
                  phase: SendBroadcastPhase.aborted,
                  proposalConsumed: true,
                  reviewReturn: LedgerReviewReturn.cancelled,
                );
              },
        );
        QuantumVaultReviewView review() =>
            tester.widget<QuantumVaultReviewView>(
              find.byType(QuantumVaultReviewView),
            );
        review().onConfirm!();
        await tester.pumpAndSettle();
        expect(review().amountText, '0.30');
        final first = review().feeText;
        review().onConfirm!();
        await tester.pumpAndSettle();
        expect(attempts, [BigInt.one]);
        expect(review().feeText, isNot(first));
        review().onConfirm!();
        await tester.pumpAndSettle();
        expect(attempts, [BigInt.one, BigInt.two]);
        expect(cleanup.released, isEmpty);
      },
    );
    for (final deposit in [true, false]) {
      testWidgets(
        'Ledger retry limit returns to the unchanged amount (deposit=$deposit)',
        (tester) async {
          var attempts = 0;
          final cleanup = _Cleanup();
          Future<SendReviewArgs> propose() async {
            if (++attempts > 1) {
              throw rust_sync.ApiWalletError(
                code: rust_sync.ApiWalletErrorCode.quantumSafeSignerLimit,
                message: 'Native error',
                signerLimit: rust_sync.ApiSignerLimit(
                  device: 'Ledger',
                  coins: 32,
                  needed: 33,
                  sendableZatoshi: BigInt.from(50000000),
                ),
              );
            }
            return SendReviewArgs(
              proposalId: BigInt.one,
              sendFlowId: 'limit',
              proposalAccountUuid: 'a',
              address: 'native-a',
              addressType: 'quantum_safe',
              amountZatoshi: BigInt.from(80000000),
              feeZatoshi: BigInt.from(10000),
              needsSaplingParams: false,
              fundingPool: deposit ? 'ironwood' : 'quantum_safe_only',
              flowKind: deposit
                  ? SendFlowKind.quantumSafeMoveIn
                  : SendFlowKind.quantumSafeMoveOut,
            );
          }

          await mount(
            tester,
            cleanup: cleanup,
            deposit: deposit,
            depositSync: deposit ? _DepositSync() : null,
            depositProposal: propose,
            receiverLoader: (ref, account, {prepareForSend = false}) async =>
                'native-a',
            propose: (_, _, _, _) => propose(),
            broadcast:
                ({
                  required ref,
                  required l10n,
                  required args,
                  keystone,
                  ledger,
                  required confirmSaplingParamsDownload,
                  shouldAbort,
                }) async => const SendBroadcastOutcome(
                  phase: SendBroadcastPhase.aborted,
                  proposalConsumed: true,
                  reviewReturn: LedgerReviewReturn.cancelled,
                ),
          );
          amountView(tester).controller.text = '0.8';
          await tester.pumpAndSettle();
          amountView(tester).onContinue!();
          await tester.pumpAndSettle();
          if (deposit) {
            QuantumVaultBeforeMoveView before() =>
                tester.widget(find.byType(QuantumVaultBeforeMoveView));
            before().onUnderstoodChanged!();
            await tester.pumpAndSettle();
            before().onContinue!();
            await tester.pumpAndSettle();
          }
          for (var i = 0; i < 2; i++) {
            if (deposit) {
              tester
                  .widget<QuantumVaultReviewView>(
                    find.byType(QuantumVaultReviewView),
                  )
                  .onConfirm!();
            } else {
              tester
                  .widget<QuantumVaultMoveOutView>(
                    find.byType(QuantumVaultMoveOutView),
                  )
                  .onConfirm!();
            }
            await tester.pumpAndSettle();
          }
          expect(attempts, 2);
          expect(amountView(tester).controller.text, '0.8');
          expect(amountView(tester).onContinue, isNull);
          await tester.tap(find.text('Use'));
          await tester.pumpAndSettle();
          expect(amountView(tester).controller.text, '0.50');
          expect(amountView(tester).onContinue, isNotNull);
          expect(cleanup.released, isEmpty);
        },
      );
    }
    testWidgets(
      'Cancelling Ledger returns to review and only a new tap reserves again',
      (tester) async {
        var proposals = 0;
        var attempts = 0;
        final cleanup = _Cleanup();
        await mount(
          tester,
          cleanup: cleanup,
          propose: (_, account, address, amount) async {
            proposals++;
            return _proposal(account, address, amount);
          },
          broadcast:
              ({
                required ref,
                required l10n,
                required args,
                keystone,
                ledger,
                required confirmSaplingParamsDownload,
                shouldAbort,
              }) async {
                attempts++;
                return const SendBroadcastOutcome(
                  phase: SendBroadcastPhase.aborted,
                  proposalConsumed: true,
                  reviewReturn: LedgerReviewReturn.cancelled,
                );
              },
        );
        amountView(tester).controller.text = '0.3';
        await tester.pump();
        amountView(tester).onContinue!();
        await tester.pumpAndSettle();
        QuantumVaultMoveOutView review() =>
            tester.widget<QuantumVaultMoveOutView>(
              find.byType(QuantumVaultMoveOutView),
            );
        for (final count in [1, 2]) {
          review().onConfirm!();
          await tester.pumpAndSettle();
          expect(review().amountText, '0.30');
          expect(review().onConfirm, isNotNull);
          expect(attempts, count);
          expect(proposals, count);
          expect(find.text('Send failed'), findsNothing);
        }
        review().onCancel!();
        await tester.pumpAndSettle();
        expect(cleanup.released, isEmpty);
      },
    );
  }

  testWidgets(
    'Ledger cancellation cannot leave the new account waiting for the old signer',
    (tester) async {
      RustLib.initMock(api: _LedgerApi());
      addTearDown(RustLib.dispose);
      final pending = Completer<SendBroadcastOutcome>();
      final started = Completer<void>();
      final cleanup = _Cleanup();
      final h = await mount(
        tester,
        cleanup: cleanup,
        ledger: true,
        broadcast:
            ({
              required ref,
              required l10n,
              required args,
              keystone,
              ledger,
              required confirmSaplingParamsDownload,
              shouldAbort,
            }) {
              started.complete();
              return pending.future;
            },
      );
      amountView(tester).controller.text = '0.3';
      await tester.pumpAndSettle();
      amountView(tester).onContinue!();
      await tester.pumpAndSettle();
      tester
          .widget<QuantumVaultMoveOutView>(find.byType(QuantumVaultMoveOutView))
          .onConfirm!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(started.isCompleted, isTrue);
      final sync = h.container.read(syncProvider.notifier) as FakeSyncNotifier;
      final ready = h.container.read(syncProvider).requireValue;
      (h.container.read(accountProvider.notifier) as _Accounts).switchTo('b');
      sync.emit(ready.copyWith(accountUuid: 'b'));
      await tester.pump();
      pending.complete(
        const SendBroadcastOutcome(
          phase: SendBroadcastPhase.aborted,
          proposalConsumed: true,
          reviewReturn: LedgerReviewReturn.cancelled,
        ),
      );
      await tester.pumpAndSettle();
      final view = amountView(tester);
      expect(view.destinationAddress, 'native-b');
      expect(view.controller.text, isEmpty);
      expect(view.onMax, isNotNull);
      view.controller.text = '0.4';
      await tester.pumpAndSettle();
      expect(amountView(tester).onContinue, isNotNull);
      expect(cleanup.released, isEmpty);
    },
  );

  testWidgets('Max uses net SDK amount and exact review keeps fee separate', (
    tester,
  ) async {
    final cleanup = _Cleanup();
    BigInt? requested;
    await mount(
      tester,
      cleanup: cleanup,
      propose: (ref, account, address, amount) async {
        expectSync(account, 'a');
        expectSync(address, 'native-a');
        requested = amount;
        return _proposal(account, address, amount);
      },
    );
    expect(amountView(tester).destinationAddress, contains('native-a'));
    amountView(tester).onMax!();
    await tester.pumpAndSettle();
    expect(amountView(tester).controller.text, '0.99725');
    expect(
      amountView(tester).controller.selection,
      const TextSelection.collapsed(offset: 7),
    );
    amountView(tester).controller.text = '0.3';
    await tester.pump();
    amountView(tester).onContinue!();
    await tester.pumpAndSettle();
    expect(requested, BigInt.from(30000000));
    final review = tester.widget<QuantumVaultMoveOutView>(
      find.byType(QuantumVaultMoveOutView),
    );
    expect(review.amountText, '0.30');
    expect(review.receiveText, '0.30');
    expect(review.feeText, '0.00275');
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    await tester.tap(find.text(mobile ? 'Full address' : 'Show full address'));
    await tester.pumpAndSettle();
    final modal = find.byType(
      mobile ? MobileAddressVerifySheet : VerifyAddressModal,
    );
    expect(modal, findsOneWidget);
    expectVaultDialogText(tester, modal);
    expect(
      mobile
          ? tester.widget<MobileAddressVerifySheet>(modal).address
          : tester.widget<VerifyAddressModal>(modal).address,
      'native-a',
    );
    Navigator.of(tester.element(modal)).pop();
    await tester.pumpAndSettle();
    expect(cleanup.released, isEmpty);
    review.onCancel!();
    await tester.pumpAndSettle();
    expect(cleanup.released, hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('late Max cannot overwrite a new account or edited amount', (
    tester,
  ) async {
    final max = Completer<BigInt>();
    final h = await mount(
      tester,
      cleanup: _Cleanup(),
      max: (_, _, _) => max.future,
    );
    amountView(tester).onMax!();
    await tester.pump();
    amountView(tester).controller.text = '0.4';
    await tester.pump();
    max.complete(BigInt.from(99725000));
    await tester.pumpAndSettle();
    expect(amountView(tester).controller.text, '0.4');
    (h.container.read(accountProvider.notifier) as _Accounts).switchTo('b');
    // Account B has no sync snapshot yet, so the loader stays animated.
    await tester.pump();
    await tester.pump();
    expect(find.text('Finishing sync…'), findsOneWidget);
    expect(amountView(tester).controller.text, isEmpty);
    expect(amountView(tester).destinationAddress, contains('native-b'));
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'back during creation releases late result and blocks duplicates',
    (tester) async {
      final pending = Completer<SendReviewArgs>();
      final cleanup = _Cleanup();
      var calls = 0;
      final h = await mount(
        tester,
        cleanup: cleanup,
        propose: (_, _, _, _) {
          calls++;
          return pending.future;
        },
      );
      amountView(tester).controller.text = '0.3';
      await tester.pump();
      final continueAction = amountView(tester).onContinue!;
      continueAction();
      continueAction();
      await tester.pump();
      expect(calls, 1);
      // Simulate a route replacement (sidebar navigation). Native creation is
      // drained by the shared owner even though this widget is disposed.
      h.router.go('/');
      await tester.pumpAndSettle();
      pending.complete(_proposal('a', 'native-a', BigInt.from(30000000)));
      await tester.pumpAndSettle();
      expect(cleanup.released, hasLength(1));
      expect(find.byType(QuantumVaultMoveOutView), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('Back waits for pending creation and releases before popping', (
    tester,
  ) async {
    final pending = Completer<SendReviewArgs>();
    final cleanup = _Cleanup();
    final h = await mount(
      tester,
      cleanup: cleanup,
      propose: (_, _, _, _) => pending.future,
    );
    amountView(tester).controller.text = '0.3';
    await tester.pump();
    amountView(tester).onContinue!();
    await tester.pump();
    h.router.pop();
    await tester.pump();
    expect(find.byType(QuantumVaultMoveOutRoute), findsOneWidget);
    pending.complete(_proposal('a', 'native-a', BigInt.from(30000000)));
    await tester.pumpAndSettle();
    expect(cleanup.released, hasLength(1));
    expect(find.byType(QuantumVaultMoveOutRoute), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'account switch releases an old account proposal without displaying it',
    (tester) async {
      final pending = Completer<SendReviewArgs>();
      final cleanup = _Cleanup();
      final h = await mount(
        tester,
        cleanup: cleanup,
        propose: (_, _, _, _) => pending.future,
      );
      amountView(tester).controller.text = '0.3';
      await tester.pump();
      amountView(tester).onContinue!();
      await tester.pump();
      (h.container.read(accountProvider.notifier) as _Accounts).switchTo('b');
      await tester.pump();
      pending.complete(_proposal('a', 'native-a', BigInt.from(30000000)));
      // Account B has no sync snapshot yet, so the loader stays animated.
      await tester.pump();
      await tester.pump();
      expect(find.text('Finishing sync…'), findsOneWidget);
      expect(cleanup.released, hasLength(1));
      expect(amountView(tester).controller.text, isEmpty);
      expect(amountView(tester).destinationAddress, contains('native-b'));
      await tester.pumpWidget(const SizedBox());
    },
  );
}

void main() => withdrawTests();

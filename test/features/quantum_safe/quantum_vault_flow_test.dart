import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/bonsai_regtest.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/quantum_safe/quantum_safe_move_in.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_vault_flow.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_vault_screens.dart';
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';

import '../../fakes/fake_sync_notifier.dart';
import '../../support/app_test_fonts.dart';

AccountState accounts(String active) => AccountState(
  accounts: const [
    AccountInfo(uuid: 'a', name: 'Account A', order: 0),
    AccountInfo(uuid: 'b', name: 'Account B', order: 1),
  ],
  activeAccountUuid: active,
  activeAddress: 'u1fixture',
);

class _Accounts extends AccountNotifier {
  @override
  Future<AccountState> build() async => accounts('a');
  void select(String uuid) => state = AsyncData(accounts(uuid));
}

class _Api extends RustLibApi {
  int releases = 0;
  @override
  Future<void> crateApiSyncDiscardProposal({
    required BigInt proposalId,
    required String sendFlowId,
  }) async {
    releases++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

SyncState balance(String account) => SyncState(
  accountUuid: account,
  hasAccountScopedData: true,
  hasQuantumSafeBalanceData: true,
  isSyncComplete: true,
  scannedHeight: 100,
  chainTipHeight: 100,
  ironwoodBalance: BigInt.from(200000000),
  transparentBalance: BigInt.from(100000000),
  quantumSafeBalance: BigInt.zero,
  quantumSafeTotalBalance: BigInt.zero,
);

void main() {
  late _Api api;
  setUpAll(() async {
    await loadAppTestFonts();
    api = _Api();
    RustLib.initMock(api: api);
  });
  tearDownAll(RustLib.dispose);
  setUp(() => api.releases = 0);

  Future<(GoRouter, ProviderContainer)> pump(
    WidgetTester tester,
    String path, {
    QuantumVaultReceiverLoader? receiver,
    SyncState? initialSync,
    Future<SendReviewArgs> Function(WidgetRef, QuantumVaultMoveDraft)? propose,
    void Function(QuantumVaultMoveDraft)? onDraft,
  }) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final initial = QuantumVaultMoveDraft(
      accountUuid: 'a',
      source: QuantumVaultSource.transparent,
      address: 'own-a',
      amountZatoshi: BigInt.from(25000000),
    );
    final router = GoRouter(
      initialLocation: path,
      routes: [
        GoRoute(
          path: kQuantumVaultAddressRoute,
          builder: (_, _) => const QuantumVaultAddressRoute(),
        ),
        GoRoute(
          path: kQuantumSafeMoveInRoute,
          builder: (_, _) => const QuantumVaultMoveInRoute(),
        ),
        GoRoute(
          path: kQuantumSafeBeforeMoveRoute,
          builder: (_, state) {
            final draft = state.extra as QuantumVaultMoveDraft? ?? initial;
            onDraft?.call(draft);
            return QuantumVaultBeforeMoveRoute(draft: draft);
          },
        ),
        GoRoute(path: '/home', builder: (_, _) => const SizedBox()),
        GoRoute(path: '/settings', builder: (_, _) => const SizedBox()),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          accountProvider.overrideWith(_Accounts.new),
          syncProvider.overrideWith(
            () => FakeSyncNotifier(initialSync ?? balance('a')),
          ),
          bonsaiRegtestConfiguredProvider.overrideWithValue(true),
          if (receiver != null)
            quantumVaultReceiverLoaderProvider.overrideWithValue(receiver),
          if (propose != null)
            quantumVaultProposeMoveProvider.overrideWithValue(propose),
          appBootstrapProvider.overrideWithValue(
            AppBootstrapState(
              initialLocation: path,
              initialAccountState: accounts('a'),
              initialSyncSnapshot: AppSyncSnapshot.empty,
              network: 'regtest',
              rpcEndpointConfig: defaultRpcEndpointConfig('regtest'),
              themeMode: ThemeMode.dark,
              privacyModeEnabled: false,
              isPasswordConfigured: true,
              isUnlocked: true,
              passwordRotationRecoveryFailed: false,
            ),
          ),
        ],
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.dark, child: child!),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
      listen: false,
    );
    return (router, container);
  }

  testWidgets('Vault address never publishes a previous account receiver', (
    tester,
  ) async {
    final old = Completer<String>();
    final current = Completer<String>();
    final (_, container) = await pump(
      tester,
      kQuantumVaultAddressRoute,
      receiver: (_, account, {prepareForSend = false}) =>
          account == 'a' ? old.future : current.future,
    );
    (container.read(accountProvider.notifier) as _Accounts).select('b');
    await tester.pump();
    old.complete('receiver-a');
    await tester.pump();
    expect(
      tester
          .widget<QuantumVaultReceiveView>(find.byType(QuantumVaultReceiveView))
          .address,
      isEmpty,
    );
    current.complete('receiver-b');
    await tester.pump();
    await tester.pump();
    expect(
      tester
          .widget<QuantumVaultReceiveView>(find.byType(QuantumVaultReceiveView))
          .address,
      'receiver-b',
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Move in resets the draft and binds the new account receiver', (
    tester,
  ) async {
    final old = Completer<String>();
    final current = Completer<String>();
    QuantumVaultMoveDraft? draft;
    final (_, container) = await pump(
      tester,
      kQuantumSafeMoveInRoute,
      receiver: (_, account, {prepareForSend = false}) =>
          account == 'a' ? old.future : current.future,
      onDraft: (value) => draft = value,
    );
    await tester.enterText(find.byType(TextField), '0.25');
    (container.read(accountProvider.notifier) as _Accounts).select('b');
    (container.read(syncProvider.notifier) as FakeSyncNotifier).emit(
      balance('b'),
    );
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
    current.complete('receiver-b');
    old.complete('receiver-a');
    await tester.pump();
    await tester.enterText(find.byType(TextField), '0.25');
    await tester.pump();
    final view = tester.widget<QuantumVaultMoveInView>(
      find.byType(QuantumVaultMoveInView),
    );
    expect(view.onContinue, isNotNull);
    view.onContinue!();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(draft?.accountUuid, 'b');
    expect(draft?.address, 'receiver-b');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final oldResult in ['failure', 'success']) {
    testWidgets(
      'Move in ignores old receiver $oldResult after account round trip',
      (tester) async {
        final old = Completer<String>();
        final current = Completer<String>();
        var calls = 0;
        QuantumVaultMoveDraft? draft;
        final (_, container) = await pump(
          tester,
          kQuantumSafeMoveInRoute,
          receiver: (_, _, {prepareForSend = false}) =>
              ++calls == 1 ? old.future : current.future,
          onDraft: (value) => draft = value,
        );
        await tester.enterText(find.byType(TextField), '0.25');
        await tester.pump();
        tester
            .widget<QuantumVaultMoveInView>(find.byType(QuantumVaultMoveInView))
            .onContinue!();
        await tester.pump();
        final accounts = container.read(accountProvider.notifier) as _Accounts;
        final sync = container.read(syncProvider.notifier) as FakeSyncNotifier;
        accounts.select('b');
        sync.emit(balance('b'));
        await tester.pump();
        accounts.select('a');
        sync.emit(balance('a'));
        await tester.pump();
        await tester.enterText(find.byType(TextField), '0.5');
        await tester.pump();
        tester
            .widget<QuantumVaultMoveInView>(find.byType(QuantumVaultMoveInView))
            .onContinue!();
        await tester.pump();
        expect(calls, 2);
        if (oldResult == 'failure') {
          old.completeError(StateError('obsolete discovery'));
        } else {
          old.complete('obsolete-receiver');
        }
        await tester.pump();
        expect(draft, isNull, reason: 'an obsolete operation cannot navigate');
        final view = tester.widget<QuantumVaultMoveInView>(
          find.byType(QuantumVaultMoveInView),
        );
        expect(
          view.status,
          isNull,
          reason: 'an obsolete failure cannot replace the current status',
        );
        expect(
          view.onContinue,
          isNull,
          reason: 'the newer request still owns busy',
        );
        current.complete('current-receiver');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(draft?.address, 'current-receiver');
        expect(draft?.amountZatoshi, BigInt.from(50000000));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'Before move ignores double submit and releases a late proposal after leaving',
    (tester) async {
      final pending = Completer<SendReviewArgs>();
      var calls = 0;
      final (router, _) = await pump(
        tester,
        kQuantumSafeBeforeMoveRoute,
        propose: (_, _) {
          calls++;
          return pending.future;
        },
      );
      await tester.tap(find.text('I understand my funds will be public'));
      await tester.pump();
      final view = tester.widget<QuantumVaultBeforeMoveView>(
        find.byType(QuantumVaultBeforeMoveView),
      );
      view.onContinue!();
      view.onContinue!();
      expect(calls, 1);
      router.go('/home');
      await tester.pump();
      pending.complete(
        SendReviewArgs(
          proposalId: BigInt.from(10),
          sendFlowId: 'late',
          proposalAccountUuid: 'a',
          address: 'own-a',
          addressType: 'quantum_safe',
          amountZatoshi: BigInt.from(25000000),
          feeZatoshi: BigInt.from(10000),
          needsSaplingParams: false,
        ),
      );
      await tester.pump();
      expect(api.releases, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets('Vault preserves cached Ironwood during catch-up', (
    tester,
  ) async {
    final cached = SyncState(
      accountUuid: 'a',
      hasCachedBalance: true,
      hasBalanceData: false,
      isSyncing: true,
      scannedHeight: 99,
      chainTipHeight: 100,
      displaySpendableBalance: BigInt.from(200000000),
      displayIronwoodBalance: BigInt.from(200000000),
      displaySpendableFreshness: SpendableBalanceFreshness.lastCompletedSync,
    );
    final (_, _) = await pump(
      tester,
      kQuantumSafeMoveInRoute,
      initialSync: cached,
      receiver: (_, _, {prepareForSend = false}) async => 'own-a',
    );
    final view = tester.widget<QuantumVaultMoveInView>(
      find.byType(QuantumVaultMoveInView),
    );
    view.onSourceChanged!(QuantumVaultSource.shielded);
    await tester.pump();
    await tester.enterText(find.byType(TextField), '0.25');
    await tester.pump();
    final entered = tester.widget<QuantumVaultMoveInView>(
      find.byType(QuantumVaultMoveInView),
    );
    expect(entered.onContinue, isNotNull);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(
      view.shieldedText,
      '2.00',
      reason: 'Existing Shielded display UX should carry into Vault Move in.',
    );
  });
}

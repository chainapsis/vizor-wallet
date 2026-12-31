import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/bonsai_regtest.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/quantum_safe/quantum_safe_move_in.dart';
import 'package:zcash_wallet/src/features/receive/widgets/receive_address_widgets.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_vault_flow.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_vault_screens.dart';
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';
import 'package:zcash_wallet/src/providers/post_quantum_activation_provider.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/providers/receive_address_provider.dart';
import 'package:zcash_wallet/src/providers/quantum_safe_discovery_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' show OldKeysBalance;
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

class _ReceiveService implements ReceiveAddressService {
  @override
  String? getCachedTransparentAddress(String accountUuid) => null;
  @override
  Future<String> loadTransparentReceiveAddress({
    required String accountUuid,
  }) async => 't1fixture';
  @override
  Future<String> loadShieldedAddress({
    required String accountUuid,
    String? currentShieldedAddress,
  }) async => 'u1fixture';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

String _receiveAddress(WidgetTester tester) {
  final qr = find.descendant(
    of: find.byKey(
      const ValueKey(
        kAppFormFactor == AppFormFactor.mobile
            ? 'mobile_receive_qr_transparent'
            : 'receive_qr_transparent',
      ),
    ),
    matching: find.byType(ReceiveQrSurface),
  );
  return tester.any(qr) ? tester.widget<ReceiveQrSurface>(qr).address : '';
}

class _PreparingService extends _ReceiveService {
  final policies = <HardwareKeyPolicy>[];
  @override
  Future<String> prepareBonsaiReceiveAddress(
    String accountUuid, {
    HardwareKeyPolicy policy = HardwareKeyPolicy.storedOnly,
  }) async {
    policies.add(policy);
    return 'u1vault';
  }
}

class _AddressDisplay extends BonsaiReceiveAddressNotifier {
  _AddressDisplay(super.accountUuid, this.load);
  final Future<String> Function(String) load;
  @override
  AsyncValue<String> build() {
    unawaited(
      load(accountUuid).then((address) {
        if (ref.mounted) state = AsyncData(address);
      }),
    );
    return const AsyncLoading();
  }

  void publish(String address) => state = AsyncData(address);
}

class _Api extends RustLibApi {
  int releases = 0;
  Future<void> Function()? discard;
  @override
  Future<void> crateApiSyncDiscardProposal({
    required BigInt proposalId,
    required String sendFlowId,
  }) async {
    releases++;
    await discard?.call();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Sync extends FakeSyncNotifier {
  _Sync() : super(balance('a'));
  Future<void> Function()? onReleaseRefresh;
  int releaseRefreshes = 0;

  @override
  Future<void> refreshAfterProposalRelease(String accountUuid) async {
    releaseRefreshes++;
    await onReleaseRefresh?.call();
  }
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
  testWidgets('Deposit lets a hardware wallet supply missing vault keys', (
    tester,
  ) async {
    // Max and Continue are user actions, so a Ledger may refill keys over
    // USB rather than only reading the ones already stored.
    final service = _PreparingService();
    late WidgetRef widgetRef;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [receiveAddressServiceProvider.overrideWithValue(service)],
        child: Consumer(
          builder: (_, ref, _) {
            widgetRef = ref;
            return const SizedBox();
          },
        ),
      ),
    );
    final loader = widgetRef.read(quantumVaultReceiverLoaderProvider);
    expect(await loader(widgetRef, 'a', prepareForSend: true), 'u1vault');
    expect(service.policies, [HardwareKeyPolicy.userInitiated]);
  });

  late _Api api;
  setUpAll(() async {
    await loadAppTestFonts();
    api = _Api();
    RustLib.initMock(api: api);
  });
  tearDownAll(RustLib.dispose);
  setUp(() {
    api.releases = 0;
    api.discard = null;
  });

  Future<(GoRouter, ProviderContainer)> pump(
    WidgetTester tester,
    String path, {
    QuantumVaultReceiverLoader? receiver,
    Future<String> Function(String)? displayReceiver,
    SyncState? initialSync,
    Future<SendReviewArgs> Function(WidgetRef, QuantumVaultMoveDraft)? propose,
    void Function(QuantumVaultMoveDraft)? onDraft,
    FakeSyncNotifier? sync,
    AppThemeData theme = AppThemeData.dark,
    bool reduceMotion = false,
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
        GoRoute(
          path: kQuantumVaultReviewRoute,
          builder: (_, state) =>
              QuantumVaultReviewRoute(args: state.extra as SendReviewArgs),
        ),
        GoRoute(
          path: kQuantumVaultMoveOutRoute,
          builder: (_, _) => const QuantumVaultMoveOutRoute(),
        ),
        GoRoute(
          path: '/send/status',
          builder: (_, _) => const SizedBox(key: ValueKey('send-status')),
        ),
        GoRoute(
          path: kQuantumSafeStorageRoute,
          builder: (_, _) => const SizedBox(key: ValueKey('vault-home')),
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
            () => sync ?? FakeSyncNotifier(initialSync ?? balance('a')),
          ),
          bonsaiConfiguredProvider.overrideWithValue(true),
          postQuantumActiveProvider.overrideWithValue(true),
          receiveAddressServiceProvider.overrideWithValue(_ReceiveService()),
          if (receiver != null)
            quantumVaultReceiverLoaderProvider.overrideWithValue(receiver),
          if (displayReceiver != null)
            bonsaiReceiveAddressProvider.overrideWith2(
              (account) => _AddressDisplay(account, displayReceiver),
            ),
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
    await tester.pump(const Duration(milliseconds: 500));
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
      listen: false,
    );
    await container.read(accountProvider.future);
    await tester.pump();
    return (router, container);
  }

  SendReviewArgs proposal({int id = 42}) => SendReviewArgs(
    proposalId: BigInt.from(id),
    sendFlowId: 'vault-review-$id',
    proposalAccountUuid: 'a',
    address: 'own-a',
    addressType: 'quantum_safe',
    amountZatoshi: BigInt.from(25000000),
    feeZatoshi: BigInt.from(10000),
    needsSaplingParams: false,
    fundingPool: 'transparent',
  );

  testWidgets(
    'Review cancellation waits for confirmed release before leaving',
    (tester) async {
      final pending = Completer<void>();
      api.discard = () => pending.future;
      final (router, _) = await pump(tester, '/home');
      unawaited(router.push(kQuantumVaultReviewRoute, extra: proposal()));
      await tester.pumpAndSettle();
      tester
          .widget<QuantumVaultReviewView>(find.byType(QuantumVaultReviewView))
          .onCancel!();
      await tester.pump();
      expect(find.byType(QuantumVaultReviewView), findsOneWidget);
      expect(
        tester
            .widget<QuantumVaultReviewView>(find.byType(QuantumVaultReviewView))
            .onConfirm,
        isNull,
      );
      expect(api.releases, 1);
      pending.complete();
      await tester.pumpAndSettle();
      expect(find.byType(QuantumVaultReviewView), findsNothing);
    },
  );

  testWidgets('Review keeps a failed release retryable and cannot sign it', (
    tester,
  ) async {
    api.discard = () async => throw StateError('injected discard failure');
    final (router, _) = await pump(tester, '/home');
    unawaited(router.push(kQuantumVaultReviewRoute, extra: proposal()));
    await tester.pumpAndSettle();
    final view = tester.widget<QuantumVaultReviewView>(
      find.byType(QuantumVaultReviewView),
    );
    view.onCancel!();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(find.byType(QuantumVaultReviewView), findsOneWidget);
    final failed = tester.widget<QuantumVaultReviewView>(
      find.byType(QuantumVaultReviewView),
    );
    expect(failed.onConfirm, isNull);
    expect(failed.onCancel, isNotNull);
    expect(api.releases, 3);
    api.discard = null;
    failed.onCancel!();
    await tester.pumpAndSettle();
    expect(api.releases, 4);
    expect(find.byType(QuantumVaultReviewView), findsNothing);
  });

  testWidgets(
    'Review waits for balance reconciliation and ignores stale confirm',
    (tester) async {
      final sync = _Sync();
      final refresh = Completer<void>();
      sync.onReleaseRefresh = () => refresh.future;
      final (router, container) = await pump(tester, '/home', sync: sync);
      unawaited(router.push(kQuantumVaultReviewRoute, extra: proposal()));
      await tester.pumpAndSettle();
      final review = tester.widget<QuantumVaultReviewView>(
        find.byType(QuantumVaultReviewView),
      );
      review.onCancel!();
      review.onConfirm!();
      review.onCancel!();
      await tester.pump();
      expect(api.releases, 1);
      expect(sync.releaseRefreshes, 1);
      expect(find.byType(QuantumVaultReviewView), findsOneWidget);
      expect(container.read(sendStatusRoutePayloadProvider), isNull);
      refresh.complete();
      await tester.pumpAndSettle();
      expect(find.byType(QuantumVaultReviewView), findsNothing);
    },
  );

  testWidgets('A failed balance reconciliation can retry the cancellation', (
    tester,
  ) async {
    final sync = _Sync();
    sync.onReleaseRefresh = () async =>
        throw StateError('injected refresh failure');
    final (router, _) = await pump(tester, '/home', sync: sync);
    unawaited(router.push(kQuantumVaultReviewRoute, extra: proposal()));
    await tester.pumpAndSettle();
    tester
        .widget<QuantumVaultReviewView>(find.byType(QuantumVaultReviewView))
        .onCancel!();
    await tester.pumpAndSettle();
    expect(find.byType(QuantumVaultReviewView), findsOneWidget);
    expect(api.releases, 1);
    sync.onReleaseRefresh = null;
    tester
        .widget<QuantumVaultReviewView>(find.byType(QuantumVaultReviewView))
        .onCancel!();
    await tester.pumpAndSettle();
    expect(api.releases, 2);
    expect(sync.releaseRefreshes, 2);
    expect(find.byType(QuantumVaultReviewView), findsNothing);
  });

  testWidgets('Back navigation waits for cleanup like Cancel', (tester) async {
    final pending = Completer<void>();
    api.discard = () => pending.future;
    final (router, _) = await pump(tester, '/home');
    unawaited(router.push(kQuantumVaultReviewRoute, extra: proposal()));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(api.releases, 1);
    expect(find.byType(QuantumVaultReviewView), findsOneWidget);
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.byType(QuantumVaultReviewView), findsNothing);
  });

  testWidgets('Removed review retains cleanup and gates another Move in', (
    tester,
  ) async {
    final pending = Completer<void>();
    var proposals = 0;
    api.discard = () => pending.future;
    final sync = _Sync();
    final refresh = Completer<void>();
    sync.onReleaseRefresh = () => refresh.future;
    final (router, _) = await pump(
      tester,
      '/home',
      sync: sync,
      propose: (_, _) async {
        proposals++;
        return proposal();
      },
    );
    unawaited(router.push(kQuantumVaultReviewRoute, extra: proposal()));
    await tester.pumpAndSettle();
    router.go('/settings');
    await tester.pumpAndSettle();
    expect(api.releases, 1);
    unawaited(router.push(kQuantumSafeBeforeMoveRoute));
    await tester.pumpAndSettle();
    tester
        .widget<QuantumVaultBeforeMoveView>(
          find.byType(QuantumVaultBeforeMoveView),
        )
        .onUnderstoodChanged!();
    await tester.pump();
    tester
        .widget<QuantumVaultBeforeMoveView>(
          find.byType(QuantumVaultBeforeMoveView),
        )
        .onContinue!();
    await tester.pump();
    expect(proposals, 0);
    pending.complete();
    await tester.pump();
    expect(
      proposals,
      0,
      reason: 'Release alone is insufficient without refreshed balances',
    );
    refresh.complete();
    await tester.pumpAndSettle();
    expect(proposals, 1);
    expect(find.byType(QuantumVaultReviewView), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Failed cleanup after leaving is retained for a later retry', (
    tester,
  ) async {
    final pending = Completer<void>();
    api.discard = () => pending.future;
    var proposals = 0;
    final (router, _) = await pump(
      tester,
      '/home',
      propose: (_, _) async {
        proposals++;
        return proposal();
      },
    );
    unawaited(router.push(kQuantumVaultReviewRoute, extra: proposal()));
    await tester.pumpAndSettle();
    router.go('/settings');
    await tester.pumpAndSettle();
    unawaited(router.push(kQuantumSafeBeforeMoveRoute));
    await tester.pumpAndSettle();
    tester
        .widget<QuantumVaultBeforeMoveView>(
          find.byType(QuantumVaultBeforeMoveView),
        )
        .onUnderstoodChanged!();
    await tester.pump();
    tester
        .widget<QuantumVaultBeforeMoveView>(
          find.byType(QuantumVaultBeforeMoveView),
        )
        .onContinue!();
    await tester.pump();
    pending.completeError(StateError('injected cleanup failure'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(proposals, 0);
    expect(api.releases, 3);
    api.discard = null;
    tester
        .widget<QuantumVaultBeforeMoveView>(
          find.byType(QuantumVaultBeforeMoveView),
        )
        .onContinue!();
    await tester.pumpAndSettle();
    expect(api.releases, 4);
    expect(proposals, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('A new Move in drains a departed creator and its late cleanup', (
    tester,
  ) async {
    final creation = Completer<SendReviewArgs>();
    final release = Completer<void>();
    api.discard = () => release.future;
    var proposals = 0;
    final (router, _) = await pump(
      tester,
      '/home',
      propose: (_, _) {
        proposals++;
        return proposals == 1 ? creation.future : Future.value(proposal());
      },
    );
    Future<void> continueMove() async {
      unawaited(router.push(kQuantumSafeBeforeMoveRoute));
      await tester.pumpAndSettle();
      tester
          .widget<QuantumVaultBeforeMoveView>(
            find.byType(QuantumVaultBeforeMoveView),
          )
          .onUnderstoodChanged!();
      await tester.pump();
      tester
          .widget<QuantumVaultBeforeMoveView>(
            find.byType(QuantumVaultBeforeMoveView),
          )
          .onContinue!();
      await tester.pump();
    }

    await continueMove();
    expect(proposals, 1);
    router.go('/settings');
    await tester.pumpAndSettle();
    await continueMove();
    expect(
      proposals,
      1,
      reason: 'Native creation still owns the first reservation',
    );
    creation.complete(proposal());
    await tester.pump();
    expect(proposals, 1);
    expect(api.releases, 1);
    release.complete();
    await tester.pumpAndSettle();
    expect(proposals, 2);
    expect(find.byType(QuantumVaultReviewView), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Programmatic pop registers cleanup before its exit transition', (
    tester,
  ) async {
    var proposals = 0;
    final release = Completer<void>();
    api.discard = () => release.future;
    final (router, _) = await pump(
      tester,
      '/home',
      propose: (_, _) async {
        proposals++;
        return proposal();
      },
    );
    unawaited(router.push(kQuantumSafeBeforeMoveRoute));
    await tester.pumpAndSettle();
    tester
        .widget<QuantumVaultBeforeMoveView>(
          find.byType(QuantumVaultBeforeMoveView),
        )
        .onUnderstoodChanged!();
    await tester.pump();
    tester
        .widget<QuantumVaultBeforeMoveView>(
          find.byType(QuantumVaultBeforeMoveView),
        )
        .onContinue!();
    await tester.pumpAndSettle();
    expect(proposals, 1);
    router.pop();
    await tester.pump();
    tester
        .widget<QuantumVaultBeforeMoveView>(
          find.byType(QuantumVaultBeforeMoveView),
        )
        .onContinue!();
    await tester.pump();
    expect(api.releases, 1);
    expect(proposals, 1);
    release.complete();
    await tester.pumpAndSettle();
    expect(proposals, 2);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'Confirm hands off the proposal without cancellation on disposal',
    (tester) async {
      final (router, _) = await pump(tester, '/home');
      unawaited(router.push(kQuantumVaultReviewRoute, extra: proposal()));
      await tester.pumpAndSettle();
      tester
          .widget<QuantumVaultReviewView>(find.byType(QuantumVaultReviewView))
          .onConfirm!();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('send-status')), findsOneWidget);
      router.go('/home');
      await tester.pumpAndSettle();
      expect(api.releases, 0);
    },
  );

  testWidgets('Vault address never publishes a previous account receiver', (
    tester,
  ) async {
    final old = Completer<String>();
    final current = Completer<String>();
    final (_, container) = await pump(
      tester,
      kQuantumVaultAddressRoute,
      displayReceiver: (account) =>
          account == 'a' ? old.future : current.future,
    );
    (container.read(accountProvider.notifier) as _Accounts).select('b');
    await tester.pump();
    old.complete('receiver-a');
    await tester.pump();
    expect(_receiveAddress(tester), isEmpty);
    current.complete('receiver-b');
    await tester.pump();
    await tester.pump();
    expect(_receiveAddress(tester), 'receiver-b');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Vault address reacts to a new native display slot', (
    tester,
  ) async {
    final (_, container) = await pump(
      tester,
      kQuantumVaultAddressRoute,
      displayReceiver: (_) async => 'receiver-a',
    );
    await tester.pump();
    await tester.pump();
    expect(_receiveAddress(tester), 'receiver-a');
    (container.read(bonsaiReceiveAddressProvider('a').notifier)
            as _AddressDisplay)
        .publish('receiver-next');
    await tester.pump();
    expect(_receiveAddress(tester), 'receiver-next');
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

  testWidgets('Move in asks to upgrade the old funds that it needs', (
    tester,
  ) async {
    final (_, container) = await pump(
      tester,
      kQuantumSafeMoveInRoute,
      receiver: (_, _, {prepareForSend = false}) =>
          throw StateError('Insufficient funds'),
    );
    (container.read(syncProvider.notifier) as FakeSyncNotifier).emit(
      balance('a').copyWith(
        oldKeys: OldKeysBalance(
          spendable: BigInt.from(200000000),
          pending: BigInt.zero,
          switched: false,
        ),
      ),
    );
    await tester.pump();
    await tester.enterText(find.byType(TextField), '0.25');
    await tester.pump();
    tester
        .widget<QuantumVaultMoveInView>(find.byType(QuantumVaultMoveInView))
        .onContinue!();
    await tester.pump();
    expect(find.text('Upgrade your old funds first'), findsOneWidget);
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
          view.notice,
          isNull,
          reason: 'an obsolete failure cannot replace the current notice',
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
      tester
          .widget<QuantumVaultBeforeMoveView>(
            find.byType(QuantumVaultBeforeMoveView),
          )
          .onUnderstoodChanged!();
      await tester.pump();
      final view = tester.widget<QuantumVaultBeforeMoveView>(
        find.byType(QuantumVaultBeforeMoveView),
      );
      view.onContinue!();
      view.onContinue!();
      await tester.pump();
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

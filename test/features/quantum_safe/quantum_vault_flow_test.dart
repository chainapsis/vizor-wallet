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
import 'package:zcash_wallet/src/core/widgets/app_segmented_control.dart';
import 'package:zcash_wallet/src/features/quantum_safe/quantum_safe_move_in.dart';
import 'package:zcash_wallet/src/features/receive/widgets/receive_address_widgets.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_vault_flow.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_vault_screens.dart';
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/providers/receive_address_provider.dart';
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
    of: find.byKey(const ValueKey('receive_qr_transparent')),
    matching: find.byType(ReceiveQrSurface),
  );
  return tester.any(qr) ? tester.widget<ReceiveQrSurface>(qr).address : '';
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

// The views accept VoidCallback, while these route actions return their work.
// Await that work as well as the rendered UI to catch orphaned navigation waits.
Future<void> _invokeScreenAction(VoidCallback action) =>
    (action as Future<void> Function())();

void main() {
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
    Future<SendReviewArgs> Function(WidgetRef, String)? proposeMoveOut,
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
          receiveAddressServiceProvider.overrideWithValue(_ReceiveService()),
          if (receiver != null)
            quantumVaultReceiverLoaderProvider.overrideWithValue(receiver),
          if (displayReceiver != null)
            bonsaiReceiveAddressProvider.overrideWith2(
              (account) => _AddressDisplay(account, displayReceiver),
            ),
          if (propose != null)
            quantumVaultProposeMoveProvider.overrideWithValue(propose),
          if (proposeMoveOut != null)
            quantumVaultProposeMoveOutProvider.overrideWithValue(
              proposeMoveOut,
            ),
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
    await tester.tap(find.text('I understand my funds will be public'));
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
    await tester.tap(find.text('I understand my funds will be public'));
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

  testWidgets(
    'Move out waits for cancellation and permits failed release retry',
    (tester) async {
      final pending = Completer<void>();
      api.discard = () => pending.future;
      final (router, _) = await pump(
        tester,
        '/home',
        proposeMoveOut: (_, _) async => proposal(),
      );
      unawaited(router.push(kQuantumVaultMoveOutRoute));
      await tester.pumpAndSettle();
      tester
          .widget<QuantumVaultMoveOutView>(find.byType(QuantumVaultMoveOutView))
          .onCancel!();
      await tester.pump();
      expect(find.byType(QuantumVaultMoveOutView), findsOneWidget);
      expect(
        tester
            .widget<QuantumVaultMoveOutView>(
              find.byType(QuantumVaultMoveOutView),
            )
            .onConfirm,
        isNull,
      );
      pending.completeError(StateError('injected discard failure'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(find.byType(QuantumVaultMoveOutView), findsOneWidget);
      api.discard = null;
      tester
          .widget<QuantumVaultMoveOutView>(find.byType(QuantumVaultMoveOutView))
          .onCancel!();
      await tester.pumpAndSettle();
      expect(api.releases, 4);
      expect(find.byType(QuantumVaultMoveOutView), findsNothing);
    },
  );

  testWidgets('Move out cancelled during creation releases its late proposal', (
    tester,
  ) async {
    final pending = Completer<SendReviewArgs>();
    final (router, _) = await pump(
      tester,
      '/home',
      proposeMoveOut: (_, _) => pending.future,
    );
    unawaited(router.push(kQuantumVaultMoveOutRoute));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    tester
        .widget<QuantumVaultMoveOutView>(find.byType(QuantumVaultMoveOutView))
        .onCancel!();
    await tester.pump();
    expect(find.byType(QuantumVaultMoveOutView), findsOneWidget);
    expect(api.releases, 0, reason: 'The creator has not returned yet');
    pending.complete(proposal());
    await tester.pumpAndSettle();
    expect(find.byType(QuantumVaultMoveOutView), findsNothing);
    expect(api.releases, 1);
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
      await tester.tap(find.text('I understand my funds will be public'));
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
    await tester.tap(find.text('I understand my funds will be public'));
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

  for (final nextMove in ['Move out', 'Move in']) {
    testWidgets('Completed Move in permits the next $nextMove', (tester) async {
      var moveInCalls = 0;
      var moveOutCalls = 0;
      var amountCompleted = 0;
      var beforeMoveCompleted = 0;
      final screenTasks = <Future<void>>[];
      final (router, _) = await pump(
        tester,
        '/home',
        receiver: (_, _, {prepareForSend = false}) async => 'own-a',
        propose: (_, _) async {
          moveInCalls++;
          return proposal(id: moveInCalls);
        },
        proposeMoveOut: (_, _) async {
          moveOutCalls++;
          return proposal(id: 100 + moveOutCalls);
        },
      );

      Future<void> enterAmount() async {
        unawaited(router.push(kQuantumSafeMoveInRoute));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), '0.25');
        await tester.pump();
        screenTasks.add(
          _invokeScreenAction(
            tester
                .widget<QuantumVaultMoveInView>(
                  find.byType(QuantumVaultMoveInView),
                )
                .onContinue!,
          ).then((_) => amountCompleted++),
        );
        await tester.pumpAndSettle();
        expect(find.byType(QuantumVaultBeforeMoveView), findsOneWidget);
      }

      Future<void> acknowledgeMoveIn() async {
        await tester.tap(find.text('I understand my funds will be public'));
        await tester.pump();
        screenTasks.add(
          _invokeScreenAction(
            tester
                .widget<QuantumVaultBeforeMoveView>(
                  find.byType(QuantumVaultBeforeMoveView),
                )
                .onContinue!,
          ).then((_) => beforeMoveCompleted++),
        );
        await tester.pumpAndSettle();
      }

      await enterAmount();
      await acknowledgeMoveIn();
      expect(amountCompleted, 0);
      expect(beforeMoveCompleted, 0);
      expect(moveInCalls, 1);
      tester
          .widget<QuantumVaultReviewView>(find.byType(QuantumVaultReviewView))
          .onConfirm!();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('send-status')), findsOneWidget);
      // Mirror SendStatusScreen._goHome: completion removes the flow with go().
      router.go(sendFlowExitLocation(SendFlowKind.quantumSafeMoveIn));
      await tester.pumpAndSettle();
      expect(api.releases, 0, reason: 'Send owns the confirmed proposal');
      expect(amountCompleted, 1, reason: 'Removed amount screen stops waiting');
      expect(
        beforeMoveCompleted,
        1,
        reason: 'Removed Before move stops waiting',
      );
      await Future.wait(screenTasks);

      if (nextMove == 'Move out') {
        unawaited(router.push(kQuantumVaultMoveOutRoute));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(moveOutCalls, 1);
        expect(
          tester
              .widget<QuantumVaultMoveOutView>(
                find.byType(QuantumVaultMoveOutView),
              )
              .onConfirm,
          isNotNull,
        );
      } else {
        await enterAmount();
        await acknowledgeMoveIn();
        expect(moveInCalls, 2);
        expect(
          tester
              .widget<QuantumVaultReviewView>(
                find.byType(QuantumVaultReviewView),
              )
              .onConfirm,
          isNotNull,
        );
      }
      if (nextMove == 'Move out') {
        tester
            .widget<QuantumVaultMoveOutView>(
              find.byType(QuantumVaultMoveOutView),
            )
            .onConfirm!();
      } else {
        tester
            .widget<QuantumVaultReviewView>(find.byType(QuantumVaultReviewView))
            .onConfirm!();
      }
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('send-status')), findsOneWidget);
      router.go(sendFlowExitLocation(SendFlowKind.quantumSafeMoveIn));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('vault-home')), findsOneWidget);
      expect(
        api.releases,
        0,
        reason: 'Both confirmed proposals belong to Send',
      );
      expect(amountCompleted, nextMove == 'Move in' ? 2 : 1);
      expect(beforeMoveCompleted, nextMove == 'Move in' ? 2 : 1);
      await Future.wait(screenTasks);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'Leaving Move in Review drains release before the next Move out',
    (tester) async {
      final release = Completer<void>();
      api.discard = () => release.future;
      var moveOutCalls = 0;
      final (router, _) = await pump(
        tester,
        '/home',
        propose: (_, _) async => proposal(),
        proposeMoveOut: (_, _) async {
          moveOutCalls++;
          return proposal(id: 43);
        },
      );
      unawaited(router.push(kQuantumSafeBeforeMoveRoute));
      await tester.pumpAndSettle();
      await tester.tap(find.text('I understand my funds will be public'));
      await tester.pump();
      var beforeCompleted = false;
      final screenTask = _invokeScreenAction(
        tester
            .widget<QuantumVaultBeforeMoveView>(
              find.byType(QuantumVaultBeforeMoveView),
            )
            .onContinue!,
      ).then((_) => beforeCompleted = true);
      await tester.pumpAndSettle();
      expect(find.byType(QuantumVaultReviewView), findsOneWidget);
      router.go('/settings');
      await tester.pumpAndSettle();
      expect(api.releases, 1);
      expect(beforeCompleted, isTrue);
      await screenTask;

      unawaited(router.push(kQuantumVaultMoveOutRoute));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(moveOutCalls, 0, reason: 'The earlier inputs are still reserved');
      release.complete();
      await tester.pumpAndSettle();
      expect(moveOutCalls, 1);
      expect(
        tester
            .widget<QuantumVaultMoveOutView>(
              find.byType(QuantumVaultMoveOutView),
            )
            .onConfirm,
        isNotNull,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(api.releases, 2);
    },
  );

  for (final exit in ['Cancel', 'Back']) {
    testWidgets('$exit returns through Move in screens and permits retry', (
      tester,
    ) async {
      final release = Completer<void>();
      api.discard = () => release.future;
      var proposals = 0;
      var amountCompleted = 0;
      var beforeCompleted = 0;
      final tasks = <Future<void>>[];
      final (router, _) = await pump(
        tester,
        '/home',
        receiver: (_, _, {prepareForSend = false}) async => 'own-a',
        propose: (_, _) async => proposal(id: ++proposals),
      );
      unawaited(router.push(kQuantumSafeMoveInRoute));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '0.25');
      await tester.pump();

      Future<void> continueAmount() async {
        tasks.add(
          _invokeScreenAction(
            tester
                .widget<QuantumVaultMoveInView>(
                  find.byType(QuantumVaultMoveInView),
                )
                .onContinue!,
          ).then((_) => amountCompleted++),
        );
        await tester.pumpAndSettle();
        expect(find.byType(QuantumVaultBeforeMoveView), findsOneWidget);
      }

      Future<void> continueBefore() async {
        await tester.tap(find.text('I understand my funds will be public'));
        await tester.pump();
        tasks.add(
          _invokeScreenAction(
            tester
                .widget<QuantumVaultBeforeMoveView>(
                  find.byType(QuantumVaultBeforeMoveView),
                )
                .onContinue!,
          ).then((_) => beforeCompleted++),
        );
        await tester.pumpAndSettle();
        expect(find.byType(QuantumVaultReviewView), findsOneWidget);
      }

      await continueAmount();
      await continueBefore();
      if (exit == 'Cancel') {
        tester
            .widget<QuantumVaultReviewView>(find.byType(QuantumVaultReviewView))
            .onCancel!();
      } else {
        await tester.binding.handlePopRoute();
      }
      await tester.pump();
      expect(api.releases, 1);
      expect(find.byType(QuantumVaultReviewView), findsOneWidget);
      expect(amountCompleted, 0);
      expect(
        beforeCompleted,
        0,
        reason: 'Cleanup must finish before returning',
      );
      release.complete();
      await tester.pumpAndSettle();
      expect(beforeCompleted, 1);
      final before = tester.widget<QuantumVaultBeforeMoveView>(
        find.byType(QuantumVaultBeforeMoveView),
      );
      expect(before.onContinue, isNotNull);
      before.onBack!();
      await tester.pumpAndSettle();
      expect(amountCompleted, 1);
      expect(
        tester
            .widget<QuantumVaultMoveInView>(find.byType(QuantumVaultMoveInView))
            .onContinue,
        isNotNull,
      );

      await continueAmount();
      await continueBefore();
      expect(proposals, 2);
      router.go('/home');
      await tester.pumpAndSettle();
      expect(amountCompleted, 2);
      expect(beforeCompleted, 2);
      await Future.wait(tasks);
    });
  }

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
  for (final (name, theme) in [
    ('light', AppThemeData.light),
    ('dark', AppThemeData.dark),
  ]) {
    testWidgets('Move in keeps $name source colours on the moving indicator', (
      tester,
    ) async {
      await pump(tester, kQuantumSafeMoveInRoute, theme: theme);
      final tabs = find.byType(AppSegmentedControl<QuantumVaultSource>);
      AppSegmentedControl<QuantumVaultSource> control() => tester.widget(tabs);
      expect(control().position, 0);

      await tester.tap(find.textContaining('Transparent ·'));
      await tester.pump();
      expect(control().selected, QuantumVaultSource.transparent);
      // The semantic selection changes immediately, but the old position and
      // colours must remain together until the animation actually advances.
      expect(control().position, 0);
      expect(control().selectedBackground, theme.colors.background.inverse);
      expect(control().selectedForeground, theme.colors.text.inverse);
      expect(
        find.descendant(of: tabs, matching: find.byType(ShaderMask)),
        findsOneWidget,
      );
      await tester.pump(const Duration(milliseconds: 80));
      final midway = control().position!;
      expect(midway, allOf(greaterThan(0), lessThan(1)));
      expect(
        control().selectedBackground,
        isNot(theme.colors.background.ground),
      );

      // A quick reversal continues from the visible position instead of
      // jumping to either endpoint.
      await tester.tap(find.textContaining('Shielded ·'));
      await tester.pump();
      expect(control().position, closeTo(midway, 0.0001));
      await tester.pump(const Duration(milliseconds: 80));
      expect(control().position, allOf(greaterThan(0), lessThan(midway)));
      await tester.pump(const Duration(milliseconds: 160));
      expect(control().position, 0);
      expect(control().selectedBackground, theme.colors.background.inverse);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('Move in switches source without motion under Reduce Motion', (
    tester,
  ) async {
    await pump(tester, kQuantumSafeMoveInRoute, reduceMotion: true);
    final tabs = find.byType(AppSegmentedControl<QuantumVaultSource>);
    await tester.tap(find.textContaining('Transparent ·'));
    await tester.pump();
    expect(
      tester.widget<AppSegmentedControl<QuantumVaultSource>>(tabs).position,
      1,
    );
    await tester.tap(find.textContaining('Shielded ·'));
    await tester.pump();
    expect(
      tester.widget<AppSegmentedControl<QuantumVaultSource>>(tabs).position,
      0,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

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

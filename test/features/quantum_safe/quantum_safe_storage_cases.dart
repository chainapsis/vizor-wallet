import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/bonsai_regtest.dart';
import 'package:zcash_wallet/src/features/quantum_safe/quantum_safe_hardware.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_list_row.dart';
import 'package:zcash_wallet/src/features/quantum_safe/quantum_safe_move_in.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_safe_storage_screens.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/post_quantum_activation_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';

import '../../fakes/fake_sync_notifier.dart';

final _move = QuantumSafeMoveIn(
  accountUuid: 'account-1',
  address: 'turegtest1qx8f9d2k7m2pq4vz6wl0n3h5s8t2c7r9y4e6u1a3j5g7b9d2k7m2xa0',
  amountZatoshi: BigInt.from(18085000),
  feeZatoshi: BigInt.from(15000),
);

SyncState quantumSafeTestState({
  BigInt? transparent,
  BigInt? quantumSafe,
  bool synced = true,
}) => SyncState(
  accountUuid: 'account-1',
  hasAccountScopedData: true,
  isSyncComplete: synced,
  isSyncing: !synced,
  scannedHeight: 100,
  chainTipHeight: 100,
  transparentBalance: transparent ?? BigInt.zero,
  quantumSafeTotalBalance: quantumSafe,
  quantumSafeBalance: quantumSafe ?? BigInt.zero,
);

Widget _harness(
  String location, {
  required SyncState sync,
  bool bonsai = true,
  HardwareSignerKind? signer,
  bool bonsaiHardware = false,
  bool hidden = false,
  Future<QuantumSafeMoveIn> Function()? load,
}) {
  final accounts = AccountState(
    accounts: [
      AccountInfo(
        uuid: 'account-1',
        name: 'Account 1',
        order: 0,
        isHardware: signer != null,
        hardwareSignerKind: signer,
      ),
    ],
    activeAccountUuid: 'account-1',
    activeAddress: 'u1address',
  );
  final router = GoRouter(
    initialLocation: location,
    routes: [
      GoRoute(
        path: kQuantumSafeStorageRoute,
        builder: (_, _) => const QuantumSafeStorageScreen(),
      ),
      GoRoute(
        path: kQuantumSafeMoveInRoute,
        builder: (_, _) => const QuantumSafeMoveInScreen(),
      ),
      GoRoute(
        path: kQuantumSafeBeforeMoveRoute,
        builder: (_, _) => QuantumSafeBeforeMoveScreen(move: _move),
      ),
      for (final path in ['/settings', '/home', kQuantumSafeHowItWorksRoute])
        GoRoute(path: path, builder: (_, _) => Text('route $path')),
    ],
  );
  return ProviderScope(
    overrides: [
      bonsaiConfiguredProvider.overrideWithValue(bonsai),
      postQuantumActiveProvider.overrideWithValue(bonsai),
      bonsaiHardwareEnabledProvider.overrideWithValue(bonsaiHardware),
      quantumSafeMoveInLoaderProvider.overrideWithValue(
        (ref, account) => load?.call() ?? Future.value(_move),
      ),
      appBootstrapProvider.overrideWithValue(
        AppBootstrapState(
          initialLocation: location,
          initialAccountState: accounts,
          initialSyncSnapshot: AppSyncSnapshot.empty,
          network: 'regtest',
          rpcEndpointConfig: defaultRpcEndpointConfig('regtest'),
          themeMode: ThemeMode.dark,
          privacyModeEnabled: hidden,
          isPasswordConfigured: true,
          isUnlocked: true,
          passwordRotationRecoveryFailed: false,
        ),
      ),
      syncProvider.overrideWith(() => FakeSyncNotifier(sync)),
    ],
    child: MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: router,
      builder: (_, child) => AppTheme(data: AppThemeData.dark, child: child!),
    ),
  );
}

bool _enabled(WidgetTester tester, String key) =>
    tester.widget<AppButton>(find.byKey(ValueKey(key))).onPressed != null;

Future<void> _pump(WidgetTester tester, Widget app) async {
  await tester.binding.setSurfaceSize(const Size(1280, 1000));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(app);
  // Bounded: a syncing sidebar animates and never settles.
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Shared by the desktop and mobile lanes: behaviour, not metrics.
void defineQuantumSafeStorageTests() {
  for (final (name, bonsai, signer) in [
    ('Bonsai is off', false, null),
    for (final kind in HardwareSignerKind.values)
      ('hardware vault signing is off for $kind', true, kind),
  ]) {
    testWidgets('storage is unavailable when $name', (tester) async {
      await _pump(
        tester,
        _harness(
          kQuantumSafeStorageRoute,
          sync: quantumSafeTestState(quantumSafe: BigInt.from(100000000)),
          bonsai: bonsai,
          signer: signer,
        ),
      );
      expect(
        find.text("The post-quantum vault isn't available for this account."),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('quantum_safe_storage_move_in_row')),
        findsNothing,
      );
    });
  }

  // Hardware accounts hold Quantum-Safe funds only with hardware vault
  // signing, and a Ledger only where it connects over USB.
  for (final signer in [
    HardwareSignerKind.keystone,
    HardwareSignerKind.ledger,
  ]) {
    testWidgets('$signer storage shows its address without conversions', (
      tester,
    ) async {
      await _pump(
        tester,
        _harness(
          kQuantumSafeStorageRoute,
          sync: quantumSafeTestState(quantumSafe: BigInt.from(100000000)),
          signer: signer,
          bonsaiHardware: true,
        ),
      );
      expect(
        find.byKey(const ValueKey('quantum_safe_storage_address_row')),
        findsOneWidget,
      );
      for (final key in [
        'quantum_safe_storage_move_in_row',
        'quantum_safe_storage_move_out_row',
      ]) {
        expect(find.byKey(ValueKey(key)), findsNothing);
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  }

  testWidgets('empty storage offers Move funds in; move out is disabled', (
    tester,
  ) async {
    await _pump(
      tester,
      _harness(
        kQuantumSafeStorageRoute,
        sync: quantumSafeTestState(quantumSafe: BigInt.zero),
      ),
    );
    expect(
      find.byKey(const ValueKey('quantum_safe_storage_total')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('quantum_safe_storage_move_in_button')),
      findsOneWidget,
    );
    final moveOut = _moveOutRow(tester);
    expect(moveOut.enabled, isFalse);
    expect(moveOut.onTap, isNull);
    await tester.tap(
      find.byKey(const ValueKey('quantum_safe_storage_move_in_button')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(QuantumSafeMoveInScreen), findsOneWidget);
  });

  testWidgets('storage with funds shows the total, masked in privacy mode', (
    tester,
  ) async {
    await _pump(
      tester,
      _harness(
        kQuantumSafeStorageRoute,
        sync: quantumSafeTestState(quantumSafe: BigInt.from(120000000)),
      ),
    );
    final total = find.byKey(const ValueKey('quantum_safe_storage_total'));
    expect(
      find.descendant(of: total, matching: find.textContaining('1.2')),
      findsOneWidget,
    );
    expect(find.text('Available: 1.20 ZEC'), findsOneWidget);
    // Available funds can move back to shielded.
    expect(_moveOutRow(tester).onTap, isNotNull);

    await _pump(
      tester,
      _harness(
        kQuantumSafeStorageRoute,
        sync: quantumSafeTestState(quantumSafe: BigInt.from(120000000)),
        hidden: true,
      ),
    );
    expect(find.textContaining('1.2'), findsNothing);
  });

  testWidgets('storage shows an unknown total as a dash, never zero', (
    tester,
  ) async {
    await _pump(
      tester,
      _harness(kQuantumSafeStorageRoute, sync: quantumSafeTestState()),
    );
    final total = find.byKey(const ValueKey('quantum_safe_storage_total'));
    expect(
      find.descendant(of: total, matching: find.textContaining('—')),
      findsOneWidget,
    );
  });

  testWidgets(
    'Overview stays usable during catch-up after an authoritative quote',
    (tester) async {
      await _pump(
        tester,
        _harness(
          kQuantumSafeMoveInRoute,
          sync: quantumSafeTestState(
            transparent: BigInt.from(18100000),
            synced: false,
          ),
        ),
      );
      expect(_enabled(tester, 'quantum_safe_move_in_continue'), isTrue);
    },
  );

  testWidgets('Overview continues once the move is quoted', (tester) async {
    await _pump(
      tester,
      _harness(
        kQuantumSafeMoveInRoute,
        sync: quantumSafeTestState(transparent: BigInt.from(18100000)),
      ),
    );
    expect(_enabled(tester, 'quantum_safe_move_in_continue'), isTrue);
    expect(
      find.byKey(const ValueKey('quantum_safe_move_in_status')),
      findsNothing,
    );
    await tester.tap(
      find.byKey(const ValueKey('quantum_safe_move_in_continue')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(QuantumSafeBeforeMoveScreen), findsOneWidget);
  });

  for (final (name, sync, message, Future<QuantumSafeMoveIn> Function()? load)
      in [
        (
          'syncing',
          SyncState(accountUuid: 'account-1', isSyncing: true),
          "Finishing sync… You can move funds when it's done.",
          null,
        ),
        (
          'nothing to move',
          quantumSafeTestState(transparent: BigInt.zero),
          'There are no confirmed transparent funds to move.',
          null,
        ),
        (
          'dust',
          quantumSafeTestState(transparent: BigInt.from(1000)),
          '0.00001 ZEC is too small to move. The fee would cost more.',
          () => Future.error('Not enough Quantum-Safe or transparent funds'),
        ),
      ]) {
    testWidgets('Overview is disabled and explains $name', (tester) async {
      await _pump(
        tester,
        _harness(kQuantumSafeMoveInRoute, sync: sync, load: load),
      );
      expect(_enabled(tester, 'quantum_safe_move_in_continue'), isFalse);
      expect(find.text(message), findsOneWidget);
    });
  }

  testWidgets('Before you move needs the acknowledgement', (tester) async {
    await _pump(
      tester,
      _harness(kQuantumSafeBeforeMoveRoute, sync: quantumSafeTestState()),
    );
    expect(_enabled(tester, 'quantum_safe_before_continue'), isFalse);
    await tester.tap(
      find.byKey(const ValueKey('quantum_safe_before_understand')),
    );
    await tester.pump();
    expect(_enabled(tester, 'quantum_safe_before_continue'), isTrue);
    await tester.tap(
      find.byKey(const ValueKey('quantum_safe_before_understand')),
    );
    await tester.pump();
    expect(_enabled(tester, 'quantum_safe_before_continue'), isFalse);
  });
}

MobileListRow _moveOutRow(WidgetTester tester) => tester.widget<MobileListRow>(
  find.descendant(
    of: find.byKey(const ValueKey('quantum_safe_storage_move_out_row')),
    matching: find.byType(MobileListRow),
  ),
);

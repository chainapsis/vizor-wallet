import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/navigation/external_action_guard_provider.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/send/widgets/vault_sign_dialog.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/rust/api/vault_send.dart';

/// Every caller of the shared Vault signing page gets the external-action
/// hold Keystone and Ledger signing surfaces take.
void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('the Vault signing page holds incoming requests off', (
    tester,
  ) async {
    late WidgetRef widgetRef;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appBootstrapProvider.overrideWithValue(_bootstrap())],
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
          home: Consumer(
            builder: (_, ref, _) {
              widgetRef = ref;
              return const Scaffold(body: Text('Review'));
            },
          ),
        ),
      ),
    );
    final container = ProviderScope.containerOf(widgetRef.context);
    bool held() => container
        .read(externalActionGuardProvider)
        .blocks(ExternalAction.paymentRequest);
    expect(held(), isFalse);
    final payment = _Payment();
    final signing = signWithVault(
      widgetRef,
      accountUuid: 'vault-account',
      open: (_, _) async => payment,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(VaultSigningPage), findsOneWidget);
    expect(held(), isTrue);
    Navigator.of(tester.element(find.byType(VaultSigningPage))).pop();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(await signing, isNull);
    expect(payment.cancels, 1);
    await tester.pump();
    expect(held(), isFalse);
  });
}

class _Payment implements VaultPayment {
  int cancels = 0;

  @override
  Future<VaultRoundPlan> request() => Completer<VaultRoundPlan>().future;

  @override
  Future<void> cancel() async => cancels++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

AppBootstrapState _bootstrap() => AppBootstrapState(
  initialLocation: '/home',
  initialAccountState: const AccountState(
    accounts: [
      AccountInfo(
        uuid: 'vault-account',
        name: 'Vault',
        order: 0,
        isHardware: true,
        hardwareSignerKind: HardwareSignerKind.vault,
        zip32AccountIndex: 0,
      ),
    ],
    activeAccountUuid: 'vault-account',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: defaultRpcEndpointConfig(
    'main',
  ).copyWith(presetId: kManualUsRpcEndpointPresetId),
  themeMode: ThemeMode.dark,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

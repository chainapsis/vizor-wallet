import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/network_config.dart';
import 'package:zcash_wallet/src/core/navigation/app_route_predicates.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import 'package:zcash_wallet/src/core/storage/ios_keychain_wallet_recovery.dart';
import 'package:zcash_wallet/src/core/storage/wallet_paths.dart';
import 'package:zcash_wallet/src/features/home/screens/mobile/mobile_home_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_biometrics_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_unlock_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_welcome_screen.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';
import 'package:zcash_wallet/src/providers/biometric_unlock_provider.dart';
import 'package:zcash_wallet/src/rust/api/wallet.dart' as rust_wallet;
import 'package:zcash_wallet/src/services/biometric_unlock.dart';

import 'support/mobile_regtest_flow.dart';

const _seedWallet = bool.fromEnvironment('ZCASH_E2E_SEED_KEYCHAIN_WALLET');
const _legacyWalletLink = bool.fromEnvironment('ZCASH_E2E_LEGACY_WALLET_LINK');
const _reusePasscode = bool.fromEnvironment(
  'ZCASH_E2E_REUSE_RECOVERY_PASSCODE',
);
const _passcode = '835724';
const _chosenPasscode = _reusePasscode ? _passcode : '527483';
const _expectedAddressKey = 'e2e_previous_wallet_address';
const _birthdayHeight = 3000000;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(initializeZcashWalletRuntime);

  testWidgets('retains encrypted software wallet data across reinstall', (
    tester,
  ) async {
    tolerateRenderOverflows();
    final storage = AppSecureStore.instance;
    final network = ZcashNetwork.mainnet.name;
    if (_seedWallet) {
      // Use a local test account so seeding needs no public lightwalletd.
      final mnemonic = rust_wallet.generateMnemonic();
      final wallet = await rust_wallet.importWallet(
        mnemonic: mnemonic,
        bip39Passphrase: '',
        birthdayHeight: BigInt.from(_birthdayHeight),
        network: network,
        dbPath: await getWalletDbPath(),
      );
      final account = AccountInfo(
        uuid: wallet.accountUuid,
        name: 'Reinstall Test',
        order: 0,
        zip32AccountIndex: _legacyWalletLink ? null : 0,
        isSeedAnchor: true,
        walletLinkSourceAccountUuid: _legacyWalletLink ? 'old-desktop' : null,
      );
      await storage.configurePassword(_passcode);
      await storage.writeAccountMnemonic(account.uuid, mnemonic);
      await storage.writePlain(_expectedAddressKey, wallet.unifiedAddress);
      await storage.writeString(kWalletNetworkKey, network);
      await storage.writePlain(
        kWalletAccountsKey,
        jsonEncode([account.toJson()]),
      );
      storage.clearSessionPassword();

      // Model deletion before the new version can backfill the missing index
      // from the original database.
      if (_legacyWalletLink) return;
      final bootstrap = await loadAppBootstrap();
      expect(bootstrap.initialLocation, '/unlock');
      expect(bootstrap.initialAccountState.accounts.single.uuid, account.uuid);
      return;
    }

    if (_legacyWalletLink) {
      final saved =
          jsonDecode((await storage.readPlain(kWalletAccountsKey))!)
              as List<dynamic>;
      final oldAccount = AccountInfo.fromJson(
        saved.single as Map<String, dynamic>,
      );
      expect(oldAccount.zip32AccountIndex, isNull);
      expect(
        await storage.hasEncryptedAccountMnemonic(oldAccount.uuid),
        isTrue,
      );

      await tester.pumpWidget(await buildBootstrappedZcashWalletApp());
      await pumpUntil(
        tester,
        () => tester.any(find.byType(MobileWelcomeScreen)),
        description: 'ordinary Welcome after clearing a legacy linked wallet',
      );
      expect(await storage.isPasswordConfigured(), isFalse);
      expect(await storage.readPlain(kWalletAccountsKey), isNull);
      expect(
        await storage.hasEncryptedAccountMnemonic(oldAccount.uuid),
        isFalse,
      );
      expect(await storage.readPlain(_expectedAddressKey), isNull);
      return;
    }

    final bootstrap = await loadAppBootstrap();
    expect(bootstrap.initialLocation, kIosPreviousWalletPath);
    expect(bootstrap.initialAccountState.accounts, isEmpty);
    expect(bootstrap.isPasswordConfigured, isTrue);
    expect(storage.hasSessionPassword, isFalse);
    final expectedAddress = await storage.readPlain(_expectedAddressKey);
    expect(expectedAddress, isNotEmpty);
    expect(await storage.readPlain(kWalletAccountsKey), isNotNull);

    final biometric = _TestBiometricUnlock();
    Future<Widget> buildApp() => buildBootstrappedZcashWalletApp(
      overrides: [biometricUnlockServiceProvider.overrideWithValue(biometric)],
    );
    await tester.pumpWidget(await buildApp());
    await tapWidget(tester, const ValueKey('mobile_previous_wallet_recover'));
    await enterPasscode(tester, _passcode);
    await pumpUntil(
      tester,
      () => tester.any(
        find.byKey(const ValueKey('mobile_import_birthday_continue')),
      ),
      description: 'birthday step after verifying the retained passcode',
    );
    expect(storage.hasSessionPassword, isFalse);

    await tapWidget(
      tester,
      const ValueKey('mobile_import_birthday_mode_height'),
    );
    await enterText(
      tester,
      const ValueKey('mobile_import_birthday_height'),
      '$_birthdayHeight',
    );
    await tapWidget(tester, const ValueKey('mobile_import_birthday_continue'));
    await enterPasscode(tester, _chosenPasscode);
    await enterPasscode(tester, _chosenPasscode);
    await pumpUntil(
      tester,
      () => tester.any(find.byType(MobileBiometricsScreen)),
      description: 'biometrics choice after restoring the previous wallet',
    );
    expect(await storage.verifyPasswordOnly(_passcode), _reusePasscode);
    expect(await storage.verifyPasswordOnly(_chosenPasscode), isTrue);

    // Rebuild the app from durable state before choosing biometrics.
    await tester.pumpWidget(const SizedBox.shrink());
    storage.clearSessionPassword();
    await tester.pumpWidget(await buildApp());
    await pumpUntil(
      tester,
      () => tester.any(find.byType(MobileUnlockScreen)),
      description:
          'the confirmed passcode after reopening the recovered wallet',
    );
    await enterPasscode(tester, _chosenPasscode);
    await tapWidget(tester, const ValueKey('mobile_biometrics_enable'));
    await pumpUntil(
      tester,
      () => tester.any(find.byType(MobileHomeScreen)),
      description: 'Home after restoring the previous wallet',
    );
    expect(biometric.escrow, _chosenPasscode);
    expect(await storage.readPlain(kIosRecoveryBiometricsDbNameKey), isNull);

    final saved =
        (jsonDecode((await storage.readPlain(kWalletAccountsKey))!) as List)
                .single
            as Map<String, dynamic>;
    final recovered = AccountInfo.fromJson(saved);
    expect(recovered.birthdayHeight, _birthdayHeight);
    expect(
      await rust_wallet.getUnifiedAddress(
        dbPath: await getWalletDbPath(),
        network: network,
        accountUuid: recovered.uuid,
      ),
      expectedAddress,
    );
  }, timeout: const Timeout(Duration(minutes: 3)));
}

class _TestBiometricUnlock extends BiometricUnlock {
  String? escrow;

  @override
  Future<BiometricAvailability> availability() async =>
      const BiometricAvailability(
        supported: true,
        enrolled: true,
        kind: BiometricKind.face,
      );

  @override
  Future<void> enable(String passcode) async => escrow = passcode;

  @override
  Future<void> disable() async => escrow = null;
}

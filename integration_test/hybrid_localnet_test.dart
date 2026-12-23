import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zcash_wallet/src/features/receive/screens/hybrid_panel.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/src/rust/api/secret.dart';
import 'package:zcash_wallet/src/rust/api/wallet.dart' hide AccountInfo;
import 'package:zcash_wallet/src/rust/frb_generated.dart';

String _random() {
  final rng = Random.secure();
  return base64Encode(List.generate(32, (_) => rng.nextInt(256)));
}

typedef _Wallet =
    Future<HybridWalletResult> Function({
      bool offline,
      String? to,
      int amount,
      String memo,
    });

Future<_Wallet> _install(
  String path,
  String uuid,
  String words,
  String password,
) async {
  final salt = _random();
  final service = 'com.keplr.vizor.regtest.secure_store.hybrid-test.$uuid';
  Future<void> store(String name, String key, String value) async {
    final storage = FlutterSecureStorage(
      mOptions: MacOsOptions(
        accountName: name,
        accessibility: KeychainAccessibility.first_unlock,
        usesDataProtectionKeychain: true,
      ),
    );
    if (await storage.containsKey(key: key)) {
      throw StateError('Expected empty test storage');
    }
    await storage.write(key: key, value: value);
    addTearDown(() => storage.delete(key: key));
  }

  await store(service, 'zcash_secure_store_salt', salt);
  final encrypted = await encryptSecretPayload(
    plainBytes: utf8.encode(words),
    password: password,
    saltBase64: salt,
  );
  await store('$service.mnemonic', 'zcash_account_mnemonic_$uuid', encrypted);
  return ({
    bool offline = false,
    String? to,
    int amount = 0,
    String memo = '',
  }) => regtestHybridWallet(
    dbPath: path,
    network: 'regtest',
    accountUuid: uuid,
    accountIndex: 0,
    password: password,
    receiverOnly: offline,
    destination: to,
    amountZats: BigInt.from(amount),
    memo: memo,
  );
}

Future<HybridWalletResult> _mined(_Wallet load, int expected) async {
  for (var i = 0; i < 90; i++) {
    await Future<void>.delayed(const Duration(seconds: 1));
    try {
      final result = await load();
      if (result.balanceZats == BigInt.from(expected)) return result;
    } catch (_) {
      if (i == 89) rethrow;
    }
  }
  throw StateError('Expected mined balance was not observed');
}

class _Selection extends AccountNotifier {
  _Selection(this.uuid);
  final String uuid;
  @override
  AccountState build() => AccountState(
    accounts: [
      AccountInfo(uuid: uuid, name: 'Local', order: 0, zip32AccountIndex: 0),
    ],
    activeAccountUuid: uuid,
  );
}

class _Session extends AppSecurityNotifier {
  _Session(this.password);
  final String password;
  @override
  AppSecurityState build() =>
      const AppSecurityState(isPasswordConfigured: true, isUnlocked: true);
  @override
  String requireSessionPasswordForNativeSecretUse() => password;
}

class _Endpoint extends RpcEndpointNotifier {
  @override
  RpcEndpointConfig build() => const RpcEndpointConfig(
    networkName: 'regtest',
    lightwalletdUrl: 'http://127.0.0.1:9067',
  );
}

Future<void> _open(
  WidgetTester tester,
  String path,
  String uuid,
  String password,
) async {
  await tester.pumpWidget(
    ProviderScope(
      key: ValueKey(uuid),
      overrides: [
        accountProvider.overrideWith(() => _Selection(uuid)),
        appSecurityProvider.overrideWith(() => _Session(password)),
        rpcEndpointProvider.overrideWith(_Endpoint.new),
        hybridDbPathProvider.overrideWithValue(() async => path),
      ],
      child: const MaterialApp(
        home: Scaffold(body: Center(child: HybridRegtestButton())),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await _tap(tester, 'Ironwood • ML-KEM-1024 localnet');
}

Future<void> _tap(WidgetTester tester, String label) async {
  final button = find.text(label);
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
}

Future<void> _send(
  WidgetTester tester,
  String address,
  String amount,
  String memo,
) async {
  await _tap(tester, 'Refresh from genesis');
  final inputs = find.byType(TextField);
  await tester.enterText(inputs.at(0), address);
  await tester.enterText(inputs.at(1), amount);
  await tester.enterText(inputs.at(2), memo);
  await _tap(tester, 'Review payment');
  await _tap(tester, 'Confirm and send');
  expect(find.textContaining('Submitted', findRichText: true), findsWidgets);
  await _tap(tester, 'Close');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'restore a hybrid payment in an independent macOS wallet',
    (tester) async {
      await RustLib.init();
      final root = await Directory.systemTemp.createTemp('vizor-hybrid-');
      addTearDown(() => root.delete(recursive: true));
      final a = '${root.path}/alice.db',
          b = '${root.path}/bob.db',
          c = '${root.path}/restored.db';
      final first = await createWallet(
        network: 'regtest',
        dbPath: a,
        birthdayHeight: BigInt.one,
      );
      final second = await createWallet(
        network: 'regtest',
        dbPath: b,
        birthdayHeight: BigInt.one,
      );
      final ap = _random(), bp = _random(), cp = _random();
      final alice = await _install(a, first.accountUuid, first.mnemonic, ap);
      final bob = await _install(b, second.accountUuid, second.mnemonic, bp);
      final sender = (await alice(offline: true)).receiver;
      final recipient = (await bob(offline: true)).receiver;
      expect(sender != recipient, isTrue);
      await expectLater(
        alice(offline: true, to: recipient.substring(0, recipient.length - 1)),
        throwsA(anything),
      );
      await expectLater(
        regtestHybridWallet(
          dbPath: b,
          network: 'regtest',
          accountUuid: second.accountUuid,
          accountIndex: 0,
          password: _random(),
          receiverOnly: true,
          amountZats: BigInt.zero,
          memo: '',
        ),
        throwsA(anything),
      );
      String? copied;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = call.arguments['text'] as String;
        }
        if (call.method == 'Clipboard.hasStrings') {
          return {'value': copied != null};
        }
        if (call.method == 'Clipboard.getData') return {'text': copied};
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await _open(tester, b, second.accountUuid, bp);
      await _tap(tester, 'Show receiver');
      await _tap(tester, 'Copy full receiver');
      expect(copied == recipient, isTrue);
      await _tap(tester, 'Close');
      final raw = base64Url.decode(sender.split('.').last);
      expect(raw.length, 1620);
      final file = await File(
        '${root.path}/receiver.bin',
      ).writeAsBytes(raw.sublist(0, 1612), flush: true);
      // The node needs only this public receiver to fund the disposable wallet.
      debugPrint('HYBRID_RECEIVER_FILE=${file.path}');
      await _mined(alice, 200000000);
      await _open(tester, a, first.accountUuid, ap);
      await _send(tester, copied!, '1', 'hello bob');
      expect((await _mined(bob, 100000000)).memos, contains('hello bob'));
      final restored = await importWallet(
        mnemonic: second.mnemonic,
        bip39Passphrase: '',
        network: 'regtest',
        dbPath: c,
        birthdayHeight: BigInt.one,
      );
      final recover = await _install(
        c,
        restored.accountUuid,
        second.mnemonic,
        cp,
      );
      final payment = await recover();
      expect(payment.receiver == recipient, isTrue);
      expect(payment.memos, contains('hello bob'));
      expect(payment.balanceZats, BigInt.from(100000000));
      await _open(tester, c, restored.accountUuid, cp);
      await _send(tester, sender, '0.5', 'return');
      expect((await _mined(alice, 149950000)).memos, contains('return'));
      await _mined(recover, 49950000);
    },
    skip: !const bool.fromEnvironment('VIZOR_HYBRID_E2E'),
    timeout: const Timeout(Duration(minutes: 5)),
  );
}

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/src/rust/api/secret.dart';
import 'package:zcash_wallet/src/rust/api/wallet.dart';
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

Future<_Wallet> _install(String path, String uuid, String words) async {
  final password = _random(), salt = _random();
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
      final alice = await _install(a, first.accountUuid, first.mnemonic);
      final bob = await _install(b, second.accountUuid, second.mnemonic);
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
      final raw = base64Url.decode(sender.split('.').last);
      expect(raw.length, 1620);
      final file = await File(
        '${root.path}/receiver.bin',
      ).writeAsBytes(raw.sublist(0, 1612), flush: true);
      // The node needs only this public receiver to fund the disposable wallet.
      debugPrint('HYBRID_RECEIVER_FILE=${file.path}');
      await _mined(alice, 200000000);
      expect(
        (await alice(to: recipient, amount: 100000000, memo: 'hello bob')).txid,
        isNotNull,
      );
      expect((await _mined(bob, 100000000)).memos, contains('hello bob'));
      final restored = await importWallet(
        mnemonic: second.mnemonic,
        bip39Passphrase: '',
        network: 'regtest',
        dbPath: c,
        birthdayHeight: BigInt.one,
      );
      final recover = await _install(c, restored.accountUuid, second.mnemonic);
      final payment = await recover();
      expect(payment.receiver == recipient, isTrue);
      expect(payment.memos, contains('hello bob'));
      expect(payment.balanceZats, BigInt.from(100000000));
      expect(
        (await recover(to: sender, amount: 50000000, memo: 'return')).txid,
        isNotNull,
      );
      expect((await _mined(alice, 149950000)).memos, contains('return'));
      await _mined(recover, 49950000);
    },
    skip: !const bool.fromEnvironment('VIZOR_HYBRID_E2E'),
    timeout: const Timeout(Duration(minutes: 5)),
  );
}

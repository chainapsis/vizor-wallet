// Bonsai scenario: a fresh wallet receives Quantum-Safe funds from outside and
// discovery shows them as available once they confirm. Run with
// scripts/e2e/flutter-macos-bonsai-receive.sh. Checks catalog properties
// W-RECV-01, W-MAINNET-01, W-PENDING-01 and W-RECV-02
// (integration_test/bonsai/properties.json).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/rust/api/wallet.dart' as rust_wallet;

import 'support/bonsai_flow.dart';
import 'support/desktop_regtest_flow.dart';
import 'support/e2e_demo.dart';

final _amount = BigInt.from(25_000_000);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeZcashWalletRuntime();
  });

  testWidgets('a fresh wallet discovers received Quantum-Safe funds', (
    tester,
  ) async {
    final driver = BonsaiDriver.fromEnvironment();
    e2eLog('profile ${(await driver.profile())['name']}');
    await cleanupBonsaiWallet();
    await tester.pumpWidget(
      withE2eDemoOverlay(await buildBootstrappedZcashWalletApp()),
    );

    await e2eDemoStep(tester, 'create a new wallet with a fresh seed');
    await createBonsaiWallet(tester);
    final address = await checkProperty(driver, 'W-RECV-01', (evidence) async {
      await waitForQuantumSafeBalance(
        tester,
        total: BigInt.zero,
        available: BigInt.zero,
      );
      await e2eDemoStep(tester, 'open Receive to get the Quantum-Safe address');
      final address = await readQuantumSafeAddress(tester);
      evidence['address'] = address;
      return address;
    });

    // The Regtest address above is the control: this build issues Quantum-Safe
    // addresses, just never for Mainnet.
    await checkProperty(driver, 'W-MAINNET-01', (evidence) async {
      final dir = await Directory.systemTemp.createTemp('bonsai-mainnet');
      try {
        final dbPath = '${dir.path}/mainnet.db';
        final created = await rust_wallet.createWallet(
          network: 'main',
          dbPath: dbPath,
          birthdayHeight: BigInt.from(3_000_000),
        );
        final mnemonic = Uint8List.fromList(utf8.encode(created.mnemonic));
        final receive = await _errorOf(
          () => rust_wallet.getBonsaiReceiveAddress(
            dbPath: dbPath,
            network: 'main',
            accountUuid: created.accountUuid,
            mnemonicBytes: mnemonic,
          ),
        );
        final discovery = await _errorOf(
          () => rust_sync.refreshBonsaiAccount(
            dbPath: dbPath,
            network: 'main',
            lightwalletdUrl: 'http://127.0.0.1:1',
            accountUuid: created.accountUuid,
            mnemonicBytes: mnemonic,
          ),
        );
        evidence.addAll({'receive': receive, 'discovery': discovery});
        expect(
          receive,
          contains('Bonsai payments are not activated on this network'),
        );
        expect(
          discovery,
          contains('Quantum-Safe payments are not configured for this network'),
        );
      } finally {
        await dir.delete(recursive: true);
      }
    });

    final txid = await checkProperty(driver, 'W-PENDING-01', (evidence) async {
      await e2eDemoStep(tester, 'someone sends 0.25 TAZ to that address');
      final funding = await driver.fund(address, _amount);
      final txid = funding['txid']! as String;
      // On local the driver mines exactly this deep, one block short of
      // spendable. Elsewhere blocks keep coming, so check at one confirmation.
      final local = (await driver.profile())['name'] == 'local';
      final depth = local ? bonsaiSpendableConfirmations - 1 : 1;
      final confirmed = await driver.confirm(txid, depth);
      evidence.addAll({
        'txid': txid,
        'height': confirmed['height'],
        'confirmations': depth,
      });
      await waitForQuantumSafeBalance(
        tester,
        total: _amount,
        available: BigInt.zero,
      );
      await e2eDemoStep(tester, 'Home shows the 0.25 TAZ, not yet spendable');
      return txid;
    });

    await checkProperty(driver, 'W-RECV-02', (evidence) async {
      evidence['txid'] = txid;
      await e2eDemoStep(tester, 'wait for enough confirmations to spend it');
      final confirmed = await driver.confirm(
        txid,
        bonsaiSpendableConfirmations,
      );
      evidence['height'] = confirmed['height'];
      e2eDemoProof(
        'Receipt of 0.25 TAZ at the Quantum-Safe address',
        txid,
        height: confirmed['height'],
      );
      await waitForQuantumSafeBalance(
        tester,
        total: _amount,
        available: _amount,
      );
      await e2eDemoStep(tester, 'the 0.25 TAZ is now spendable');
      final index = await driver.address(address);
      expect((index['balance']! as Map)['balance'], _amount.toInt());
      evidence['zatoshi'] = _amount.toInt();
    });
    await e2eDemoStep(tester, 'all checks passed');
    await finishBonsaiScenario(tester);
  });
}

/// Runs [call] and returns its error text, failing the test if it succeeds.
Future<String> _errorOf(Future<Object?> Function() call) async {
  try {
    final result = await call();
    fail('expected an error, got $result');
  } catch (error) {
    if (error is TestFailure) rethrow;
    return error.toString();
  }
}

// Bonsai scenario: Quantum-Safe payments across pools. A wallet with only
// Quantum-Safe funds pays a legacy transparent address, a wallet with only legacy
// transparent funds pays a Quantum-Safe address, and a wallet with both pays an
// amount only both together cover. Run with
// scripts/e2e/flutter-macos-bonsai-legacy.sh. Checks catalog properties
// W-SEND-02, W-SEND-03 and W-SEND-04.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';

import 'support/bonsai_flow.dart';
import 'support/desktop_regtest_flow.dart';
import 'support/e2e_demo.dart';

final _funding = BigInt.from(50_000_000);
final _toLegacy = BigInt.from(20_000_000);
final _toPq = BigInt.from(10_000_000);
final _mixed = BigInt.from(25_000_000);

String _zec(BigInt zatoshi) => (zatoshi.toDouble() / 1e8).toString();

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeZcashWalletRuntime();
  });

  testWidgets('pays across Quantum-Safe and legacy transparent pools', (
    tester,
  ) async {
    final driver = BonsaiDriver.fromEnvironment();
    e2eLog('profile ${(await driver.profile())['name']}');
    await cleanupBonsaiWallet();
    await tester.pumpWidget(
      withE2eDemoOverlay(await buildBootstrappedZcashWalletApp()),
    );

    await e2eDemoStep(tester, 'create a wallet for Alice');
    await createBonsaiWallet(tester);
    final alice = (await bonsaiAccounts()).single.uuid;
    await e2eDemoStep(
      tester,
      "open Receive to get Alice's Quantum-Safe address",
    );
    final alicePq = await readQuantumSafeAddress(tester);
    await e2eDemoStep(tester, 'fund Alice with 0.5 TAZ of Quantum-Safe funds');
    final funding = await driver.fund(alicePq, _funding);
    final funded = await driver.confirm(
      funding['txid']! as String,
      bonsaiSpendableConfirmations,
    );
    e2eDemoProof(
      'Funding Alice with 0.5 TAZ of Quantum-Safe funds',
      funding['txid']! as String,
      height: funded['height'],
    );
    await waitForQuantumSafeBalance(
      tester,
      total: _funding,
      available: _funding,
    );

    await e2eDemoStep(
      tester,
      'add an account for Bob with an ordinary transparent address',
    );
    final bob = await addBonsaiAccount(tester);
    final bobPq = await readQuantumSafeAddress(tester);
    final bobLegacy = await readLegacyAddress(bob);
    await e2eDemoStep(tester, 'switch back to Alice');
    await switchBonsaiAccount(tester, alice);
    await waitForQuantumSafeBalance(
      tester,
      total: _funding,
      available: _funding,
    );

    await checkProperty(driver, 'W-SEND-02', (evidence) async {
      await e2eDemoStep(
        tester,
        "Alice pays 0.2 TAZ from Quantum-Safe funds to Bob's transparent address",
      );
      final labelled = await openSendReview(
        tester,
        address: bobLegacy,
        amount: _zec(_toLegacy),
      );
      evidence['reviewLabelledQuantumSafe'] = labelled;
      await cancelSendReview(tester);
      await openBonsaiHome(tester);
      await sendFromHome(
        tester,
        address: bobLegacy,
        amount: _zec(_toLegacy),
        quantumSafeLabel: false,
      );
      await driver.mine(bonsaiSpendableConfirmations);
      final coin = await driver.waitForCoinOf(bobLegacy, _toLegacy);
      final tx = await driver.tx(coin['txid']! as String);
      evidence.addAll({'txid': coin['txid'], 'height': tx['height'], 'tx': tx});
      e2eDemoProof(
        'Quantum-Safe to transparent payment of 0.2 TAZ',
        coin['txid']! as String,
        height: tx['height'],
      );
      expect(tx['pqInputs'], greaterThan(0), reason: 'spends PQ coins');
      expect(tx['legacyInputs'], 0, reason: 'spends no legacy coins');
    });

    await checkProperty(driver, 'W-SEND-03', (evidence) async {
      await e2eDemoStep(
        tester,
        "Bob pays 0.1 TAZ from transparent funds to Alice's Quantum-Safe address",
      );
      await switchBonsaiAccount(tester, bob);
      await waitForLegacyBalance(tester, _toLegacy);
      await sendFromHome(tester, address: alicePq, amount: _zec(_toPq));
      await driver.mine(bonsaiSpendableConfirmations);
      final coin = await driver.waitForCoinOf(alicePq, _toPq);
      final tx = await driver.tx(coin['txid']! as String);
      evidence.addAll({'txid': coin['txid'], 'height': tx['height'], 'tx': tx});
      e2eDemoProof(
        'Transparent to Quantum-Safe payment of 0.1 TAZ',
        coin['txid']! as String,
        height: tx['height'],
      );
      expect(tx['legacyInputs'], greaterThan(0), reason: 'spends legacy coins');
      expect(tx['pqInputs'], 0, reason: 'spends no PQ coins');
      expect(tx['version'], 7);
      expect(tx['pqOutputs'], 1);
      expect(tx['legacyOutputs'], 1);
      final change = await driver.waitForCoin(bobLegacy);
      expect(change['txid'], coin['txid']);
      await openBonsaiHome(tester);
      await waitForLegacyBalance(
        tester,
        BigInt.from(change['satoshis']! as int),
      );
    });

    await checkProperty(driver, 'W-SEND-04', (evidence) async {
      // The previous legacy-only spend returned legacy change. Fund the PQ
      // side separately so neither input family alone can cover this payment.
      await e2eDemoStep(tester, 'send Bob 0.2 TAZ on his Quantum-Safe address');
      final pqAmount = BigInt.from(20_000_000);
      final pq = await driver.fund(bobPq, pqAmount);
      await driver.confirm(pq['txid']! as String, bonsaiSpendableConfirmations);
      await openBonsaiHome(tester);
      await waitForQuantumSafeBalance(
        tester,
        total: pqAmount,
        available: pqAmount,
      );
      await e2eDemoStep(
        tester,
        'Bob pays Alice 0.25 TAZ, which needs both his Quantum-Safe and transparent funds',
      );
      await sendFromHome(tester, address: alicePq, amount: _zec(_mixed));
      await driver.mine(bonsaiSpendableConfirmations);
      final coin = await driver.waitForCoinOf(alicePq, _mixed);
      final tx = await driver.tx(coin['txid']! as String);
      evidence.addAll({'txid': coin['txid'], 'height': tx['height'], 'tx': tx});
      e2eDemoProof(
        'Mixed payment of 0.25 TAZ from Quantum-Safe and transparent funds',
        coin['txid']! as String,
        height: tx['height'],
      );
      expect(tx['legacyInputs'], greaterThan(0), reason: 'spends legacy coins');
      expect(tx['pqInputs'], greaterThan(0), reason: 'spends PQ coins');
    });
    await openBonsaiHome(tester);
    await e2eDemoStep(tester, 'all checks passed');
    await finishBonsaiScenario(tester);
  });
}

// Bonsai scenario: the Quantum vault's Move in from Shielded. The wallet gets
// Shielded (Ironwood) funds by moving its vault out, then moves part of them
// back in. Run with scripts/e2e/flutter-macos-bonsai-vault-in-shielded.sh.
// Checks catalog property W-VAULT-02.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_vault_screens.dart';

import 'support/bonsai_flow.dart';
import 'support/bonsai_vault_flow.dart';
import 'support/desktop_regtest_flow.dart';
import 'support/e2e_demo.dart';

final _funding = BigInt.from(30_000_000);
final _moveIn = BigInt.from(10_000_000);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeZcashWalletRuntime();
  });

  testWidgets('moves shielded funds into the Quantum vault', (tester) async {
    final driver = BonsaiDriver.fromEnvironment();
    e2eLog('profile ${(await driver.profile())['name']}');
    await cleanupBonsaiWallet();
    await tester.pumpWidget(
      withE2eDemoOverlay(await buildBootstrappedZcashWalletApp()),
    );

    await e2eDemoStep(tester, 'create a wallet');
    await createBonsaiWallet(tester);
    final account = (await bonsaiAccounts()).single.uuid;
    final pq = await readQuantumSafeAddress(tester);
    await e2eDemoStep(tester, 'fund the vault with 0.3 TAZ');
    final funding = await driver.fund(pq, _funding);
    final funded = await driver.confirm(
      funding['txid']! as String,
      bonsaiSpendableConfirmations,
    );
    e2eDemoProof(
      'Funding the vault with 0.3 TAZ',
      funding['txid']! as String,
      height: funded['height'],
    );
    await waitForQuantumSafeBalance(
      tester,
      total: _funding,
      available: _funding,
    );
    await e2eDemoStep(tester, 'move it out to get Shielded funds');
    await openQuantumVault(tester);
    final out = await moveOutOfVault(tester, accountUuid: account);
    await openBonsaiHome(tester);
    final outTx = await driver.confirm(out, bonsaiSpendableConfirmations);
    e2eDemoProof('Move out to Shielded', out, height: outTx['height']);
    await waitForShieldedBalance(
      tester,
      (spendable) => spendable > _moveIn,
      description: 'spendable Shielded funds',
    );

    await checkProperty(driver, 'W-VAULT-02', (evidence) async {
      await e2eDemoStep(tester, 'move 0.1 TAZ from Shielded into the vault');
      await openQuantumVault(tester);
      final move = await moveIntoVault(
        tester,
        source: QuantumVaultSource.shielded,
        amount: '0.1',
      );
      expect(move.amount, _moveIn);
      await e2eDemoStep(tester, 'back on Home, wait for 6 confirmations');
      await openBonsaiHome(tester);
      final coin = await driver.waitForCoinOf(move.address, _moveIn);
      final txid = coin['txid']! as String;
      final tx = await driver.confirm(txid, bonsaiSpendableConfirmations);
      evidence.addAll({'txid': txid, 'height': tx['height'], 'tx': tx});
      e2eDemoProof('Move in from Shielded', txid, height: tx['height']);
      final shape = await driver.tx(txid);
      expect(shape['legacyInputs'], 0, reason: 'spends no legacy coins');
      expect(shape['pqInputs'], 0, reason: 'spends no PQ coins');
      expect(shape['pqOutputs'], 1, reason: 'one coin into the vault');
      await e2eDemoStep(tester, 'Home shows 0.1 TAZ in the vault');
      await waitForQuantumSafeBalance(
        tester,
        total: _moveIn,
        available: _moveIn,
      );
    });
    await e2eDemoStep(tester, 'all checks passed');
    await finishBonsaiScenario(tester);
  });
}

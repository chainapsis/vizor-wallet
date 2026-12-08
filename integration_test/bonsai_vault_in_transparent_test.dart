// Bonsai scenario: the Quantum vault's Move in from Transparent. A wallet with
// only legacy transparent funds moves all of them into its own vault, then
// moves them straight back out. Run with
// scripts/e2e/flutter-macos-bonsai-vault-in-transparent.sh. Checks catalog
// properties W-VAULT-01 and W-VAULT-03.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_vault_screens.dart';

import 'support/bonsai_flow.dart';
import 'support/bonsai_vault_flow.dart';
import 'support/desktop_regtest_flow.dart';
import 'support/e2e_demo.dart';

final _funding = BigInt.from(30_000_000);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeZcashWalletRuntime();
  });

  testWidgets('moves transparent funds into the Quantum vault', (tester) async {
    final driver = BonsaiDriver.fromEnvironment();
    e2eLog('profile ${(await driver.profile())['name']}');
    await cleanupBonsaiWallet();
    await tester.pumpWidget(
      withE2eDemoOverlay(await buildBootstrappedZcashWalletApp()),
    );

    await e2eDemoStep(tester, 'create a wallet');
    await createBonsaiWallet(tester);
    final account = (await bonsaiAccounts()).single.uuid;
    final legacy = await readLegacyAddress(account);
    await e2eDemoStep(tester, 'fund its transparent address with 0.3 TAZ');
    final funding = await driver.fund(legacy, _funding);
    final funded = await driver.confirm(
      funding['txid']! as String,
      bonsaiSpendableConfirmations,
    );
    e2eDemoProof(
      'Funding 0.3 TAZ of transparent funds',
      funding['txid']! as String,
      height: funded['height'],
    );
    await waitForLegacyBalance(tester, _funding);

    await checkProperty(driver, 'W-VAULT-01', (evidence) async {
      await e2eDemoStep(tester, 'open the Quantum vault, which is empty');
      await openQuantumVault(tester);
      await e2eDemoStep(tester, 'move all transparent funds in');
      final move = await moveIntoVault(
        tester,
        source: QuantumVaultSource.transparent,
      );
      await e2eDemoStep(tester, 'back on Home, wait for 6 confirmations');
      await openBonsaiHome(tester);
      final coin = await driver.waitForCoinOf(move.address, move.amount);
      final txid = coin['txid']! as String;
      final tx = await driver.confirm(txid, bonsaiSpendableConfirmations);
      evidence.addAll({'txid': txid, 'height': tx['height'], 'tx': tx});
      e2eDemoProof('Move in from Transparent', txid, height: tx['height']);
      final shape = await driver.tx(txid);
      expect(shape['legacyInputs'], greaterThan(0), reason: 'spends legacy');
      expect(shape['pqInputs'], 0, reason: 'spends no PQ coins');
      expect(shape['version'], 7);
      await e2eDemoStep(
        tester,
        'Home shows the funds in the vault and none left in Transparent',
      );
      await waitForQuantumSafeBalance(
        tester,
        total: move.amount,
        available: move.amount,
      );
      await waitForLegacyBalance(tester, BigInt.zero);
    });

    // A finished Move in once left its proposal lease held, so Move out hung.
    await checkProperty(driver, 'W-VAULT-03', (evidence) async {
      await e2eDemoStep(tester, 'in the same session, move it all back out');
      await openQuantumVault(tester);
      final txid = await moveOutOfVault(tester, accountUuid: account);
      await e2eDemoStep(tester, 'back on Home, wait for 6 confirmations');
      await openBonsaiHome(tester);
      final tx = await driver.confirm(txid, bonsaiSpendableConfirmations);
      evidence.addAll({'txid': txid, 'height': tx['height']});
      e2eDemoProof(
        'Move out right after the Move in',
        txid,
        height: tx['height'],
      );
      await e2eDemoStep(tester, 'Home shows the vault empty again');
      await waitForQuantumSafeBalance(tester, total: BigInt.zero);
    });
    await e2eDemoStep(tester, 'all checks passed');
    await finishBonsaiScenario(tester);
  });
}

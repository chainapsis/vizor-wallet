// Bonsai scenario: the Quantum vault's Move out. A wallet with only
// Quantum-Safe funds moves everything in its vault back to its own Shielded
// (Ironwood) balance. Run with scripts/e2e/flutter-macos-bonsai-vault-out.sh.
// Checks catalog property W-SHIELD-01.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';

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

  testWidgets('moves the Quantum vault out to Shielded', (tester) async {
    final driver = BonsaiDriver.fromEnvironment();
    e2eLog('profile ${(await driver.profile())['name']}');
    await cleanupBonsaiWallet();
    await tester.pumpWidget(
      withE2eDemoOverlay(await buildBootstrappedZcashWalletApp()),
    );

    await e2eDemoStep(tester, 'create a wallet');
    await createBonsaiWallet(tester);
    final account = (await bonsaiAccounts()).single.uuid;
    await e2eDemoStep(tester, 'open Receive to get the Quantum-Safe address');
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

    await checkProperty(driver, 'W-SHIELD-01', (evidence) async {
      await e2eDemoStep(tester, 'open the Quantum vault, which holds 0.3 TAZ');
      await openQuantumVault(tester);
      await e2eDemoStep(tester, 'move everything out to Shielded');
      final txid = await moveOutOfVault(tester, accountUuid: account);
      await e2eDemoStep(tester, 'back on Home, wait for 6 confirmations');
      await openBonsaiHome(tester);
      final tx = await driver.confirm(txid, bonsaiSpendableConfirmations);
      evidence.addAll({'txid': txid, 'height': tx['height'], 'tx': tx});
      e2eDemoProof('Move out to Shielded', txid, height: tx['height']);
      final shape = await driver.tx(txid);
      expect(shape['pqInputs'], greaterThan(0), reason: 'spends PQ coins');
      expect(shape['legacyInputs'], 0, reason: 'spends no legacy coins');
      expect(shape['pqOutputs'], 0, reason: 'leaves nothing in the vault');
      expect(shape['legacyOutputs'], 0, reason: 'pays nothing transparent');
      await e2eDemoStep(
        tester,
        'Home shows the funds as Shielded and the vault empty',
      );
      await waitForQuantumSafeBalance(tester, total: BigInt.zero);
      await waitForShieldedBalance(
        tester,
        (spendable) => spendable > BigInt.zero && spendable < _funding,
        description: 'Shielded balance from the move out',
      );
      evidence['shielded'] = vaultSyncState(
        tester,
      )!.displayIronwoodBalance.toString();
    });
    await e2eDemoStep(tester, 'all checks passed');
    await finishBonsaiScenario(tester);
  });
}

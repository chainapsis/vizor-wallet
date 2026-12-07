// Bonsai restore, part 2: a fresh install restores the seed phrase from part 1
// (bonsai_restore_prepare_test.dart) and discovery finds its Quantum-Safe funds
// and Receive works again. Checks catalog property W-RESTORE-01.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';

import 'support/bonsai_flow.dart';
import 'support/e2e_demo.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeZcashWalletRuntime();
  });

  testWidgets('restoring a seed rediscovers its Quantum-Safe funds', (
    tester,
  ) async {
    final driver = BonsaiDriver.fromEnvironment();
    final saved = (await driver.stashGet('restore'))! as Map<String, Object?>;
    // Part 1's wallet is deleted, so this is a fresh install of the same seed.
    await cleanupBonsaiWallet();
    await tester.pumpWidget(
      withE2eDemoOverlay(await buildBootstrappedZcashWalletApp()),
    );

    await checkProperty(driver, 'W-RESTORE-01', (evidence) async {
      final amount = BigInt.from(saved['zatoshi']! as int);
      evidence.addAll({'txid': saved['txid'], 'address': saved['address']});
      await e2eDemoStep(
        tester,
        'part 2: restore the same seed phrase on a fresh install',
      );
      await importBonsaiWallet(tester, saved['mnemonic']! as String);
      await waitForQuantumSafeBalance(
        tester,
        total: amount,
        available: amount,
        timeout: const Duration(minutes: 10),
      );
      await e2eDemoStep(tester, 'discovery finds the 0.15 TAZ');
      // Receive works after a restore. It may show a later address than part 1's.
      evidence['restoredAddress'] = await readQuantumSafeAddress(tester);
    });
    await e2eDemoStep(tester, 'all checks passed');
    await finishBonsaiScenario(tester);
  });
}

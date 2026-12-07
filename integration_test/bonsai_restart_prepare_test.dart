// Bonsai restart, part 1: a new wallet shows its Quantum-Safe address and the
// app exits, leaving the wallet in place for part 2
// (bonsai_restart_resume_test.dart). Run both with
// scripts/e2e/flutter-macos-bonsai-restart.sh.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';

import 'support/bonsai_flow.dart';
import 'support/desktop_regtest_flow.dart';
import 'support/e2e_demo.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeZcashWalletRuntime();
  });

  testWidgets('a new wallet shows its Quantum-Safe address before a restart', (
    tester,
  ) async {
    final driver = BonsaiDriver.fromEnvironment();
    e2eLog('profile ${(await driver.profile())['name']}');
    await cleanupBonsaiWallet();
    await tester.pumpWidget(
      withE2eDemoOverlay(await buildBootstrappedZcashWalletApp()),
    );

    await e2eDemoStep(tester, 'part 1: create a new wallet');
    await createBonsaiWallet(tester);
    await waitForQuantumSafeBalance(
      tester,
      total: BigInt.zero,
      available: BigInt.zero,
    );
    final account = (await bonsaiAccounts()).single.uuid;
    await e2eDemoStep(tester, 'open Receive for its Quantum-Safe address');
    final address = await readQuantumSafeAddress(tester);
    await e2eDemoStep(tester, 'quit the app with that address shown');
    await driver.stashPut('restart', {'account': account, 'address': address});
    await finishBonsaiScenario(tester);
  });
}

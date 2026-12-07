// Bonsai interrupted, part 1: a funded wallet signs a Quantum-Safe payment, and
// the app stops after saving it and before broadcasting it. Part 2
// (bonsai_interrupted_resume_test.dart) starts the app again. Run all three
// parts with scripts/e2e/flutter-macos-bonsai-interrupted.sh.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';

import 'support/bonsai_flow.dart';
import 'support/desktop_regtest_flow.dart';
import 'support/e2e_demo.dart';

final _funding = BigInt.from(50_000_000);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeZcashWalletRuntime();
  });

  testWidgets('the app stops between signing and broadcasting a payment', (
    tester,
  ) async {
    final driver = BonsaiDriver.fromEnvironment();
    e2eLog('profile ${(await driver.profile())['name']}');
    await cleanupBonsaiWallet();
    await tester.pumpWidget(
      withE2eDemoOverlay(await buildBootstrappedZcashWalletApp()),
    );

    await e2eDemoStep(
      tester,
      'part 1: create a wallet and fund it with 0.5 TAZ',
    );
    await createBonsaiWallet(tester);
    final account = (await bonsaiAccounts()).single.uuid;
    final address = await readQuantumSafeAddress(tester);
    final funding = await driver.fund(address, _funding);
    final funded = await driver.confirm(
      funding['txid']! as String,
      bonsaiSpendableConfirmations,
    );
    e2eDemoProof(
      'Funding of 0.5 TAZ to the Quantum-Safe address',
      funding['txid']! as String,
      height: funded['height'],
    );
    await waitForQuantumSafeBalance(
      tester,
      total: _funding,
      available: _funding,
    );
    final legacy = await readLegacyAddress(account);
    await driver.stashPut('interrupted', {
      'account': account,
      'recipient': legacy,
    });

    await e2eDemoStep(
      tester,
      'send 0.1 TAZ to its own transparent address. The app quits after '
      'signing and saving it, before broadcasting it',
    );
    await openSendReview(tester, address: legacy, amount: '0.1');
    await armAppStop(driver, 'pq-payment-signed');
    await tapAppButton(tester, const ValueKey('send_confirm_button'));
    await waitForAppStop(tester);
  });
}

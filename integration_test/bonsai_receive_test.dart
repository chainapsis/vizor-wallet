// Bonsai scenario: a fresh wallet receives Quantum-Safe funds from outside and
// discovery shows them as available once they confirm. Run with
// scripts/e2e/flutter-macos-bonsai-receive.sh. Checks catalog properties
// W-RECV-01 and W-RECV-02 (integration_test/bonsai/properties.json).
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';

import 'support/bonsai_flow.dart';
import 'support/desktop_regtest_flow.dart';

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
    await tester.pumpWidget(await buildBootstrappedZcashWalletApp());

    await createBonsaiWallet(tester);
    final address = await checkProperty(driver, 'W-RECV-01', (evidence) async {
      await waitForQuantumSafeBalance(
        tester,
        total: BigInt.zero,
        available: BigInt.zero,
      );
      final address = await readQuantumSafeAddress(tester);
      evidence['address'] = address;
      return address;
    });

    await checkProperty(driver, 'W-RECV-02', (evidence) async {
      final funding = await driver.fund(address, _amount);
      final txid = funding['txid']! as String;
      evidence['txid'] = txid;
      final confirmed = await driver.confirm(
        txid,
        bonsaiSpendableConfirmations,
      );
      evidence['height'] = confirmed['height'];
      await waitForQuantumSafeBalance(
        tester,
        total: _amount,
        available: _amount,
      );
      final index = await driver.address(address);
      expect((index['balance']! as Map)['balance'], _amount.toInt());
      evidence['zatoshi'] = _amount.toInt();
    });
    await finishBonsaiScenario(tester);
  });
}

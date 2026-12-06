// Bonsai restore, part 1: import a fresh seed phrase, receive Quantum-Safe funds,
// and leave the phrase and balance in the driver for part 2
// (bonsai_restore_resume_test.dart). Run both with
// scripts/e2e/flutter-macos-bonsai-restore.sh.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/rust/api/wallet.dart' as rust_wallet;

import 'support/bonsai_flow.dart';
import 'support/desktop_regtest_flow.dart';

final _amount = BigInt.from(15_000_000);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeZcashWalletRuntime();
  });

  testWidgets('a seed receives Quantum-Safe funds before a restore', (
    tester,
  ) async {
    final driver = BonsaiDriver.fromEnvironment();
    e2eLog('profile ${(await driver.profile())['name']}');
    await cleanupBonsaiWallet();
    await tester.pumpWidget(await buildBootstrappedZcashWalletApp());

    // A new phrase per run, never a shared one.
    final mnemonic = rust_wallet.generateMnemonic();
    await importBonsaiWallet(tester, mnemonic);
    await waitForQuantumSafeBalance(
      tester,
      total: BigInt.zero,
      available: BigInt.zero,
    );
    final address = await readQuantumSafeAddress(tester);
    final funding = await driver.fund(address, _amount);
    await driver.confirm(
      funding['txid']! as String,
      bonsaiSpendableConfirmations,
    );
    await waitForQuantumSafeBalance(tester, total: _amount, available: _amount);
    await driver.stashPut('restore', {
      'mnemonic': mnemonic,
      'address': address,
      'zatoshi': _amount.toInt(),
      'txid': funding['txid'],
    });
    await finishBonsaiScenario(tester);
  });
}

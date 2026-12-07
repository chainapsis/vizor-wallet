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
import 'support/e2e_demo.dart';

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
    await tester.pumpWidget(
      withE2eDemoOverlay(await buildBootstrappedZcashWalletApp()),
    );

    // A new phrase per run, never a shared one.
    final mnemonic = rust_wallet.generateMnemonic();
    await e2eDemoStep(tester, 'part 1: import a new seed phrase');
    await importBonsaiWallet(tester, mnemonic);
    await waitForQuantumSafeBalance(
      tester,
      total: BigInt.zero,
      available: BigInt.zero,
    );
    await e2eDemoStep(tester, 'open Receive to get the Quantum-Safe address');
    final address = await readQuantumSafeAddress(tester);
    await e2eDemoStep(tester, 'fund it with 0.15 TAZ');
    final funding = await driver.fund(address, _amount);
    final funded = await driver.confirm(
      funding['txid']! as String,
      bonsaiSpendableConfirmations,
    );
    e2eDemoProof(
      'Funding of 0.15 TAZ before the restore',
      funding['txid']! as String,
      height: funded['height'],
    );
    await waitForQuantumSafeBalance(tester, total: _amount, available: _amount);
    await e2eDemoStep(tester, 'the wallet now holds 0.15 TAZ');
    await driver.stashPut('restore', {
      'mnemonic': mnemonic,
      'address': address,
      'zatoshi': _amount.toInt(),
      'txid': funding['txid'],
    });
    await finishBonsaiScenario(tester);
  });
}

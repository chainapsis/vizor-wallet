// NU8 boundary smoke test for any lane: Linux desktop, Android emulator or iOS
// simulator (plan A3 and the B5a spikes for runtime heights and endpoints).
//
// The scenario reaches the chain only through scripts/nu8-regtest/driver.py. It reads
// the activation heights and the app's endpoint from the driver's /profile, configures
// the wallet's NU8 height at runtime with configureBonsaiRegtest, writes the endpoint
// into storage, imports a wallet, funds it with Ironwood coinbase before NU8, mines
// across NU8 while the app runs, and checks that the app keeps syncing with the same
// balance. No height or endpoint is compiled in, so one binary serves every lane.
//
// support/nu8_lane.dart describes the driver URL. Run it with
// scripts/e2e/nu8-boundary-smoke.sh.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/core/storage/wallet_paths.dart';
import 'package:zcash_wallet/src/rust/api/wallet.dart' as rust_wallet;

import '../support/desktop_regtest_flow.dart' as desktop;
import 'support/nu8_lane.dart';

late final LaneProfile _profile;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    _profile = await startLane();
  });

  testWidgets('a funded wallet keeps syncing across NU8', (tester) async {
    addTearDown(cleanupLaneWallet);
    await cleanupLaneWallet();
    await writeLaneEndpoint(_profile);

    await tester.pumpWidget(await buildBootstrappedZcashWalletApp());
    await importLaneWallet(tester);
    final dbPath = await getWalletDbPath();
    final accountUuid = await desktop.firstDesktopRegtestAccountUuid();
    final address = await rust_wallet.getUnifiedAddress(
      dbPath: dbPath,
      network: 'regtest',
      accountUuid: accountUuid,
    );

    final nu8 = _profile.nu8;
    final tipBeforeFunding = await laneTip(_profile);
    expect(
      tipBeforeFunding + 2 + 100 + 10,
      lessThan(nu8),
      reason: 'the lane has no room to fund before NU8; reset it',
    );
    await driver('POST', '/fund-coinbase', {
      'address': address,
      'blocks': 2,
      'maturity': 100,
    });
    final funded = await waitForSyncedBalance(
      tester,
      _profile,
      dbPath,
      accountUuid,
    );
    expect(funded, greaterThan(0), reason: 'Ironwood coinbase never arrived');
    desktop.e2eLog('nu8-smoke: funded balance $funded zatoshi before NU8');

    await driver('POST', '/mine-to', {'height': nu8 + 2});
    final after = await waitForSyncedBalance(
      tester,
      _profile,
      dbPath,
      accountUuid,
      atLeastHeight: nu8 + 2,
    );
    final status = await driver('GET', '/status');
    final lightd = status['lightd']! as Map<String, Object?>;
    expect(lightd['consensusBranchId'], '42e13092');
    expect(after, funded, reason: 'balance changed across NU8');
    await record('U-SMOKE-01', 'pass', {
      'tip': status['tip'],
      'nu8': nu8,
      'balance': after,
    });
    desktop.e2eLog(
      'nu8-smoke: PASS synced to ${status['tip']} across NU8 at $nu8',
    );
  }, timeout: const Timeout(Duration(minutes: 10)));
}

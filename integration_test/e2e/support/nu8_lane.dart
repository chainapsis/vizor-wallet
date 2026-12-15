// Shared plumbing for NU8 boundary scenarios. A scenario reaches the chain only
// through scripts/nu8-regtest/driver.py, reads heights and the app's endpoint from
// the driver's /profile, and configures the wallet at runtime, so one binary serves
// every lane and platform.
//
// Driver URL: environment NU8_E2E_DRIVER_URL (desktop), else the dart-define of the
// same name, else http://127.0.0.1:23088 (an emulator maps it with adb reverse).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import 'package:zcash_wallet/src/rust/api/simple.dart' as rust_simple;
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/rust/api/wallet.dart' as rust_wallet;

import '../../support/desktop_regtest_flow.dart' as desktop;
import '../../support/mobile_regtest_flow.dart' as mobile;

final isMobileFormFactor = kAppFormFactor == AppFormFactor.mobile;

const _definedDriverUrl = String.fromEnvironment('NU8_E2E_DRIVER_URL');
final driverUrl =
    Platform.environment['NU8_E2E_DRIVER_URL'] ??
    (_definedDriverUrl.isNotEmpty
        ? _definedDriverUrl
        : 'http://127.0.0.1:23088');

/// The lane's profile from the driver: heights and endpoints.
class LaneProfile {
  LaneProfile(this.raw);

  final Map<String, Object?> raw;

  int get nu63 => raw['nu63']! as int;
  int get nu7 => raw['nu7']! as int;
  int get nu8 => raw['nu8']! as int;
  String get appLightwalletdUrl => raw['appLightwalletdUrl']! as String;
}

/// Starts Rust, reads the profile and gives the wallet the lane's schedule. Call it
/// once per process: each configure call sets a process-wide OnceLock.
Future<LaneProfile> startLane() async {
  await initializeZcashWalletRuntime();
  final profile = LaneProfile(await driver('GET', '/profile'));
  await rust_simple.configureRegtestIronwoodActivationHeight(
    height: profile.nu63,
  );
  await rust_simple.configureRegtestNu7ActivationHeight(height: profile.nu7);
  await rust_simple.configureBonsaiRegtest(
    nu71Height: profile.nu8,
    pqHeight: profile.nu8,
  );
  desktop.e2eLog(
    'nu8-lane: form factor ${kAppFormFactor.name} driver $driverUrl profile ${profile.raw}',
  );
  return profile;
}

/// Points the app at the lane: the endpoint comes from storage, not a define.
Future<void> writeLaneEndpoint(LaneProfile profile) async {
  final storage = AppSecureStore.instance;
  await storage.writePlain(kRpcEndpointUrlKey, profile.appLightwalletdUrl);
  await storage.writePlain(kRpcEndpointPresetKey, kCustomRpcEndpointPresetId);
}

Future<void> cleanupLaneWallet() => isMobileFormFactor
    ? mobile.cleanupE2eWalletState()
    : desktop.cleanupDesktopRegtestWallet();

Future<void> importLaneWallet(WidgetTester tester) => isMobileFormFactor
    ? mobile.importWalletViaPaste(
        tester,
        mnemonic: desktop.desktopRegtestMnemonic,
        birthdayHeight: 1,
        isFirstWallet: true,
      )
    : desktop.importDesktopRegtestWallet(tester);

Future<Map<String, Object?>> driver(
  String method,
  String path, [
  Map<String, Object?>? body,
]) async {
  final client = HttpClient();
  try {
    final request = await client.openUrl(method, Uri.parse('$driverUrl$path'));
    if (body != null) {
      final bytes = utf8.encode(jsonEncode(body));
      request.headers.contentType = ContentType.json;
      request.contentLength = bytes.length;
      request.add(bytes);
    }
    final response = await request.close().timeout(const Duration(minutes: 5));
    final text = await response.transform(utf8.decoder).join();
    final decoded = jsonDecode(text) as Map<String, Object?>;
    if (response.statusCode != 200) {
      fail(
        'driver $method $path: HTTP ${response.statusCode} ${decoded['error']}',
      );
    }
    return decoded;
  } finally {
    client.close();
  }
}

Future<void> record(
  String property,
  String status,
  Map<String, Object?> evidence,
) => driver('POST', '/record', {
  'property': property,
  'status': status,
  'evidence': evidence,
});

Future<int> laneTip(LaneProfile profile) async =>
    (await rust_wallet.getLatestBlockHeight(
      lightwalletdUrl: profile.appLightwalletdUrl,
      network: 'regtest',
    )).toInt();

/// Waits until the wallet has scanned to the lane's tip and holds a balance,
/// pumping frames so the app's own sync loop runs. Returns the total balance.
Future<int> waitForSyncedBalance(
  WidgetTester tester,
  LaneProfile profile,
  String dbPath,
  String accountUuid, {
  int? atLeastHeight,
}) async {
  final deadline = DateTime.now().add(const Duration(minutes: 5));
  var total = 0;
  var scanned = 0;
  var tip = 0;
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 200));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    tip = await laneTip(profile);
    final status = await rust_sync.getSyncStatus(
      dbPath: dbPath,
      network: 'regtest',
    );
    scanned = status.scannedHeight.toInt();
    final balance = await rust_sync.getBalance(
      dbPath: dbPath,
      network: 'regtest',
      accountUuid: accountUuid,
    );
    total = balance.total.toInt();
    if (scanned >= tip && scanned >= (atLeastHeight ?? 0) && total > 0) {
      return total;
    }
  }
  fail('wallet stayed at scanned $scanned of tip $tip with balance $total');
}

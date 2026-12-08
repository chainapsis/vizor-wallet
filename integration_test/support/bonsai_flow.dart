// Shared steps for Bonsai (Quantum-Safe) E2Es. The runner
// scripts/e2e/flutter-macos-bonsai-*.sh starts scripts/e2e/bonsai-devnet-driver.py
// for one network profile and passes its URL as ZCASH_E2E_DRIVER_URL. See
// scripts/e2e/README.md "Bonsai" for the driver API. A build with
// VIZOR_FORM_FACTOR=mobile drives the phone layout on an iOS simulator instead.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/network_config.dart';
import 'package:zcash_wallet/src/core/formatting/zec_amount.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/src/core/layout/mobile/ios_native_tab_bar.dart';
import 'package:zcash_wallet/src/core/storage/wallet_paths.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/review_buttons_stack.dart';
import 'package:zcash_wallet/src/core/widgets/untranslated_details.dart';
import 'package:zcash_wallet/src/features/receive/widgets/receive_address_widgets.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/wallet.dart' as rust_wallet;

import 'desktop_onboarding_flow.dart';
import 'desktop_regtest_flow.dart';
import 'e2e_demo.dart';
import 'mobile_regtest_flow.dart' as mobile;

const bonsaiE2ePassword = 'Vizor123!';
const _driverUrl = String.fromEnvironment('ZCASH_E2E_DRIVER_URL');

/// Whether this build drives the phone layout rather than the desktop one.
const bonsaiOnPhone = kAppFormFactor == AppFormFactor.mobile;

/// A widget that is on Home only, inside the app's provider scope.
const _homeKey = ValueKey(
  bonsaiOnPhone ? 'mobile_home_shielded_balance' : 'home_desktop_content',
);

/// Confirmations after which the wallet spends a received Quantum-Safe coin.
/// It uses the untrusted depth, `UNTRUSTED_CONFIRMATIONS` in `rust/src/wallet/mod.rs`,
/// applied by `spendable_coins` in `rust/src/wallet/sync/bonsai.rs`.
const bonsaiSpendableConfirmations = 6;

/// Client for the Bonsai driver's HTTP API, which works the same on every profile.
class BonsaiDriver {
  const BonsaiDriver(this.url);

  factory BonsaiDriver.fromEnvironment() {
    if (_driverUrl.isEmpty) {
      throw StateError('ZCASH_E2E_DRIVER_URL is not set; use a bonsai runner.');
    }
    return const BonsaiDriver(_driverUrl);
  }

  final String url;

  Future<Map<String, Object?>> profile() => ironwoodDriverGet(url, '/profile');

  Future<Map<String, Object?>> status() => ironwoodDriverGet(url, '/status');

  /// Pays [zatoshi] to [address] from a coin this run claims. Returns the
  /// unmined funding transaction's `txid` and the funded coin's `outpoint`.
  Future<Map<String, Object?>> fund(String address, BigInt zatoshi) =>
      ironwoodDriverPost(
        url,
        '/fund',
        payload: {'address': address, 'zatoshi': zatoshi.toInt()},
      );

  /// Mines or waits until [txid] has [confirmations], and the indexer serves that tip.
  Future<Map<String, Object?>> confirm(String txid, int confirmations) =>
      ironwoodDriverPost(
        url,
        '/confirm',
        payload: {'txid': txid, 'confirmations': confirmations},
        timeout: const Duration(minutes: 30),
      );

  Future<int> mine(int blocks) async {
    final result = await ironwoodDriverPost(
      url,
      '/mine',
      payload: {'blocks': blocks},
      timeout: const Duration(minutes: 30),
    );
    return result['height']! as int;
  }

  /// The node's address index view of [address]: `balance` and `utxos`.
  Future<Map<String, Object?>> address(String address) => ironwoodDriverGet(
    url,
    '/address?address=${Uri.encodeQueryComponent(address)}',
  );

  /// The node's view of [txid]: `known`, `height` and `confirmations`.
  Future<Map<String, Object?>> tx(String txid) =>
      ironwoodDriverGet(url, '/tx?txid=${Uri.encodeQueryComponent(txid)}');

  /// Appends a result record for catalog property [property] to the run's
  /// results file. [status] is `pass`, `fail` or `skip`.
  Future<void> record(
    String property,
    String status, {
    Map<String, Object?> evidence = const {},
  }) => ironwoodDriverPost(
    url,
    '/record',
    payload: {'property': property, 'status': status, 'evidence': evidence},
  );

  /// Keeps [value] in the driver for a later test file of the same scenario.
  Future<void> stashPut(String key, Object? value) =>
      ironwoodDriverPost(url, '/stash', payload: {'key': key, 'value': value});

  /// Returns what an earlier test file of this scenario stashed under [key].
  Future<Object?> stashGet(String key) async => (await ironwoodDriverGet(
    url,
    '/stash?key=${Uri.encodeQueryComponent(key)}',
  ))['value'];

  /// Waits for the node's index to list a coin of [zatoshi] at [address].
  Future<Map<String, Object?>> waitForCoinOf(
    String address,
    BigInt zatoshi, {
    Duration timeout = const Duration(minutes: 5),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final utxos = (await this.address(address))['utxos']! as List<Object?>;
      for (final utxo in utxos.cast<Map<String, Object?>>()) {
        if (utxo['satoshis'] == zatoshi.toInt()) return utxo;
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    fail('No coin of $zatoshi zats reached $address within $timeout.');
  }

  /// Waits for the node's index to list a coin at [address], and returns it.
  Future<Map<String, Object?>> waitForCoin(
    String address, {
    Duration timeout = const Duration(minutes: 5),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final utxos = (await this.address(address))['utxos']! as List<Object?>;
      if (utxos.isNotEmpty) return utxos.first! as Map<String, Object?>;
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    fail('No coin reached $address within $timeout.');
  }
}

/// Runs [body] as the check for catalog property [id] (see
/// `integration_test/bonsai/properties.json`) and records the outcome. [body]
/// adds txids, heights and other evidence to the map it gets. A failure is
/// recorded with its error text and rethrown, so the scenario stops there.
Future<T> checkProperty<T>(
  BonsaiDriver driver,
  String id,
  Future<T> Function(Map<String, Object?> evidence) body,
) async {
  final evidence = <String, Object?>{};
  e2eLog('property $id: start');
  try {
    final result = await body(evidence);
    await driver.record(id, 'pass', evidence: evidence);
    e2eLog('property $id: pass $evidence');
    return result;
  } catch (error) {
    evidence['error'] = error.toString();
    await driver.record(id, 'fail', evidence: evidence);
    e2eLog('property $id: fail $evidence');
    rethrow;
  }
}

/// Arms the debug-only stop point [point] (see `rust/src/wallet/e2e_stop.rs`),
/// so the app quits the next time it reaches it. Tells the runner that this
/// test file ends with the app gone, so it goes on to the next one.
Future<void> armAppStop(BonsaiDriver driver, String point) async {
  final dir = (await getWalletSupportDirectory()).path;
  final stopped = File('$dir/e2e-stopped');
  if (stopped.existsSync()) stopped.deleteSync();
  await File('$dir/e2e-stop-at').writeAsString(point);
  await driver.stashPut('appStop', point);
  e2eLog('armed stop point $point');
}

/// Waits for an armed stop point to quit the app, failing if it never does.
Future<void> waitForAppStop(WidgetTester tester) => pumpUntil(
  tester,
  () => false,
  description: 'the app to stop at the armed point',
  timeout: const Duration(minutes: 5),
);

/// Reads and removes the record of where the last run stopped the app: the stop
/// point and the detail it saved, such as a txid or an address.
Future<({String point, String detail})> takeAppStop() async {
  final file = File('${(await getWalletSupportDirectory()).path}/e2e-stopped');
  if (!file.existsSync()) {
    fail('The previous run did not stop at a stop point.');
  }
  final record = (await file.readAsString()).trim();
  file.deleteSync();
  final space = record.indexOf(' ');
  e2eLog('the previous run stopped at $record');
  return (
    point: record.substring(0, space),
    detail: record.substring(space + 1),
  );
}

/// Removes the regtest wallet DB and secrets, so each run starts from a fresh
/// seed. Call it at the start of a run rather than in teardown (see
/// [finishBonsaiScenario]). The last run's wallet stays on disk for debugging.
Future<void> cleanupBonsaiWallet() => bonsaiOnPhone
    ? mobile.cleanupE2eWalletState()
    : cleanupDesktopRegtestWallet();

/// Ends a scenario by letting Home's deferred Gift Card recovery pass finish.
/// Tearing the app down mid-pass surfaces an uncaught "Gift Card preparation
/// is paused" error that fails an otherwise passing test.
Future<void> finishBonsaiScenario(WidgetTester tester) async {
  for (var i = 0; i < 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

/// Creates the first wallet with a new seed generated by the app.
Future<void> createBonsaiWallet(WidgetTester tester) async {
  e2eLog('creating a wallet with a fresh seed');
  if (bonsaiOnPhone) {
    await mobile.createWalletWithPasscode(tester);
    await waitForBonsaiHome(tester);
    return;
  }
  await _tapCreateWallet(tester);
  await finishDesktopAccountCustomisation(tester);
  await enterAppText(
    tester,
    const ValueKey('set_password_password_field'),
    bonsaiE2ePassword,
  );
  await enterAppText(
    tester,
    const ValueKey('set_password_confirm_field'),
    bonsaiE2ePassword,
  );
  await tapAppButton(tester, const ValueKey('set_password_submit_button'));
  await waitForBonsaiHome(tester);
}

/// Creates the first wallet by importing [mnemonic] with an unknown birthday, so
/// the app scans the whole chain.
Future<void> importBonsaiWallet(WidgetTester tester, String mnemonic) async {
  e2eLog('importing a wallet from a seed phrase');
  if (bonsaiOnPhone) {
    await mobile.tapWidget(tester, const ValueKey('mobile_welcome_import'));
    await mobile.tapWidget(tester, const ValueKey('mobile_import_passphrase'));
    await Clipboard.setData(ClipboardData(text: mnemonic));
    await tapPhoneButton(tester, const ValueKey('mobile_import_paste'));
    await tapPhoneButton(
      tester,
      const ValueKey('mobile_import_review_continue'),
    );
    await tapPhoneButton(tester, const ValueKey('mobile_import_birthday_skip'));
    await tapPhoneButton(
      tester,
      const ValueKey('mobile_import_birthday_unknown_height_confirm'),
    );
    await tapPhoneButton(
      tester,
      const ValueKey('mobile_customise_account_continue'),
      timeout: const Duration(minutes: 2),
    );
    await mobile.enterPasscode(tester, mobile.mobileE2ePasscode);
    await mobile.enterPasscode(tester, mobile.mobileE2ePasscode);
    await mobile.tapWidget(
      tester,
      const ValueKey('mobile_biometrics_not_now'),
      timeout: const Duration(seconds: 90),
    );
    await waitForBonsaiHome(tester);
    return;
  }
  await tapAppButton(tester, const ValueKey('welcome_import_wallet_button'));
  await tapAppWidget(
    tester,
    const ValueKey('desktop_import_secret_passphrase_card'),
  );
  await enterAppText(
    tester,
    const ValueKey('import_mnemonic_first_word_field'),
    mnemonic,
  );
  await tapAppButton(tester, const ValueKey('import_secret_submit_button'));
  await tapAppButton(tester, const ValueKey('import_birthday_skip_button'));
  await tapAppButton(tester, const ValueKey('unknown_birthday_confirm_button'));
  await finishDesktopAccountCustomisation(tester);
  await enterAppText(
    tester,
    const ValueKey('set_password_password_field'),
    bonsaiE2ePassword,
  );
  await enterAppText(
    tester,
    const ValueKey('set_password_confirm_field'),
    bonsaiE2ePassword,
  );
  await tapAppButton(tester, const ValueKey('set_password_submit_button'));
  await waitForBonsaiHome(tester);
}

/// The active account's legacy transparent receive address.
Future<String> readLegacyAddress(String accountUuid) async {
  final address = await rust_wallet.getTransparentReceiveAddress(
    dbPath: await getWalletDbPath(),
    network: kZcashDefaultNetworkName,
    accountUuid: accountUuid,
  );
  expect(address, startsWith('t'));
  e2eLog('legacy address $address');
  return address;
}

/// Adds another account with its own new seed, which becomes the active account.
Future<String> addBonsaiAccount(WidgetTester tester) async {
  final before = (await bonsaiAccounts()).map((a) => a.uuid).toSet();
  if (bonsaiOnPhone) {
    await mobile.openAddAccountFlow(tester);
    await mobile.tapWidget(
      tester,
      const ValueKey('mobile_welcome_get_started'),
    );
  } else {
    await tapAppWidget(tester, const ValueKey('sidebar_accounts_button'));
    await tapAppWidget(tester, const ValueKey('sidebar_accounts_add'));
    await _tapCreateWallet(tester);
    await finishDesktopAccountCustomisation(tester);
  }
  await waitForBonsaiHome(tester);
  final added = (await bonsaiAccounts()).where(
    (account) => !before.contains(account.uuid),
  );
  if (added.length != 1) fail('Expected one new account, got $added.');
  await _waitForActiveAccount(tester, added.single.uuid);
  e2eLog('added account ${added.single.uuid}');
  return added.single.uuid;
}

Future<void> _tapCreateWallet(WidgetTester tester) async {
  const key = ValueKey('welcome_create_wallet_button');
  await pumpUntil(
    tester,
    () => tester.any(find.byKey(key)),
    description: 'welcome create wallet button',
    timeout: const Duration(minutes: 1),
  );
  final button = find.descendant(
    of: find.byKey(key),
    matching: find.byType(AppButton),
  );
  await tester.ensureVisible(button);
  await tester.tap(button.first);
  await tester.pump(const Duration(milliseconds: 250));
  await e2eDemoPause(tester);
}

Future<List<rust_wallet.AccountInfo>> bonsaiAccounts() async =>
    rust_wallet.listAccounts(
      dbPath: await getWalletDbPath(),
      network: kZcashDefaultNetworkName,
    );

Future<void> waitForBonsaiHome(WidgetTester tester) => pumpUntil(
  tester,
  () => tester.any(find.byKey(_homeKey)),
  description: 'Bonsai Home',
  timeout: const Duration(minutes: 4),
);

/// Unlocks the wallet a restarted app opens on, and waits for Home.
Future<void> unlockBonsaiWallet(WidgetTester tester) async {
  if (bonsaiOnPhone) {
    await pumpUntil(
      tester,
      () => tester.any(find.bySemanticsLabel('Digit 1').hitTestable()),
      description: 'passcode lock',
      timeout: const Duration(minutes: 2),
    );
    await mobile.enterPasscode(tester, mobile.mobileE2ePasscode);
  } else {
    await unlockDesktopRegtestWallet(tester);
  }
  await waitForBonsaiHome(tester);
}

/// Taps the phone [AppButton] at [key] once it is enabled and can be hit.
/// Phone screens slide in and the keyboard moves their footers, so the tap
/// waits for both.
Future<void> tapPhoneButton(
  WidgetTester tester,
  Key key, {
  Duration timeout = const Duration(minutes: 1),
}) async {
  await mobile.tapAppButton(tester, key, timeout: timeout);
  await e2eDemoPause(tester);
}

/// Types [text] into the phone text field at [key], then holds a demo pause.
Future<void> _enterPhoneText(WidgetTester tester, Key key, String text) async {
  await mobile.enterText(tester, key, text);
  await e2eDemoPause(tester);
}

Future<void> switchBonsaiAccount(
  WidgetTester tester,
  String accountUuid,
) async {
  if (bonsaiOnPhone) {
    // The accounts sheet opens from Home and lists only the other accounts.
    await _openPhoneHome(tester);
    final active = ProviderScope.containerOf(
      tester.element(find.byKey(_homeKey)),
    ).read(accountProvider).value?.activeAccountUuid;
    if (active != accountUuid) {
      await mobile.switchAccountTo(tester, accountUuid);
    }
  } else {
    await switchDesktopRegtestAccount(tester, accountUuid);
  }
  await waitForBonsaiHome(tester);
  await _waitForActiveAccount(tester, accountUuid);
}

/// Waits until the app's active account is [accountUuid]. Home's Receive
/// dialog binds to the account that is active when it opens.
Future<void> _waitForActiveAccount(WidgetTester tester, String accountUuid) =>
    pumpUntil(
      tester,
      () {
        final card = find.byKey(_homeKey);
        if (!tester.any(card)) return false;
        final account = ProviderScope.containerOf(
          tester.element(card),
        ).read(accountProvider).value?.activeAccountUuid;
        return account == accountUuid;
      },
      description: 'active account $accountUuid',
      timeout: const Duration(minutes: 1),
    );

// A Quantum-Safe receiver is a `tu` Bech32m address for the build's network.
final _quantumSafePrefix = kZcashDefaultNetworkName == ZcashNetwork.testnet.name
    ? 'tutest1'
    : 'turegtest1';

/// Opens the shared Receive page on Transparent's Quantum-Safe default and
/// reads the exact receiver used by its QR, without depending on truncation.
Future<String> readQuantumSafeAddress(WidgetTester tester) async {
  await _waitForQuantumSafeSyncIdle(tester);
  final deadline = DateTime.now().add(const Duration(minutes: 1));
  while (true) {
    if (bonsaiOnPhone) {
      await mobile.openReceiveScreen(tester);
    } else {
      const receive = ValueKey('home_desktop_receive_button');
      await tapAppWidget(
        tester,
        tester.any(find.byKey(receive))
            ? receive
            : const ValueKey('home_desktop_receive_first_button'),
      );
    }
    await tapAppWidget(
      tester,
      const ValueKey('receive_address_type_tab_transparent'),
    );
    final qr = find.descendant(
      of: find.byKey(
        const ValueKey(
          bonsaiOnPhone
              ? 'mobile_receive_qr_transparent'
              : 'receive_qr_transparent',
        ),
      ),
      matching: find.byType(ReceiveQrSurface),
    );
    String? error;
    String? address;
    await pumpUntil(
      tester,
      () {
        final details = find.byType(UntranslatedDetailsButton);
        if (tester.any(details)) {
          error = tester.widget<UntranslatedDetailsButton>(details).details;
          return true;
        }
        if (tester.any(qr)) {
          final value = tester.widget<ReceiveQrSurface>(qr).address;
          if (value.startsWith(_quantumSafePrefix)) {
            address = value;
            return true;
          }
        }
        return false;
      },
      description: 'Quantum-Safe receiver on Receive',
      timeout: const Duration(minutes: 3),
    );
    if (bonsaiOnPhone) {
      await mobile.tapBack(tester);
    } else {
      await tapAppWidget(tester, const ValueKey('receive_pane_back_button'));
    }
    await openBonsaiHome(tester);
    if (address != null) {
      e2eLog('Quantum-Safe address $address');
      return address!;
    }
    e2eLog('Quantum-Safe receive address not ready: $error');
    if (DateTime.now().isAfter(deadline)) {
      fail('Quantum-Safe receive address did not load: $error');
    }
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
}

/// Waits until the active account's sync has finished and Quantum-Safe
/// discovery has reported a balance before the scenario's funding/spending
/// steps. Receive itself can display its cached address during sync.
Future<void> _waitForQuantumSafeSyncIdle(WidgetTester tester) => pumpUntil(
  tester,
  () {
    final state = _syncState(tester);
    if (state == null) return false;
    final active = ProviderScope.containerOf(
      tester.element(find.byKey(_homeKey)),
    ).read(accountProvider).value?.activeAccountUuid;
    return state.accountUuid == active &&
        !state.isSyncing &&
        state.isSyncComplete &&
        state.hasQuantumSafeBalanceData;
  },
  description: 'Quantum-Safe sync to finish',
  timeout: const Duration(minutes: 3),
);

SyncState? _syncState(WidgetTester tester) {
  final card = find.byKey(_homeKey);
  if (!tester.any(card)) return null;
  return ProviderScope.containerOf(
    tester.element(card),
  ).read(syncProvider).value;
}

/// Formats [zatoshi] the way Home's expanded Quantum-Safe breakdown does.
String quantumSafeAmountText(BigInt zatoshi) => ZecAmount.fromZatoshi(
  zatoshi,
).compactBalancePretty(denomStyle: ZecDenomStyle.upper).toString();

/// Checks the rendered Quantum-Safe total in Home's breakdown and the live
/// spendable balance behind it. Available funds have no separate Home label.
Future<void> waitForQuantumSafeBalance(
  WidgetTester tester, {
  required BigInt total,
  BigInt? available,
  Duration timeout = const Duration(minutes: 5),
}) async {
  if (!tester.any(find.byKey(const ValueKey('home_balance_breakdown_rows')))) {
    await tapAppWidget(tester, const ValueKey('home_balance_breakdown_toggle'));
  }
  String describe() {
    final state = _syncState(tester);
    return 'total=${textForKey(tester, const ValueKey('home_quantum_safe_total'))} '
        'state(total=${state?.quantumSafeTotalBalance}, '
        'spendable=${state?.quantumSafeBalance}, '
        'known=${state?.hasQuantumSafeBalanceData}, '
        'synced=${state?.isSyncedToTip})';
  }

  final totalText = quantumSafeAmountText(total);
  final availableText = available == null
      ? null
      : quantumSafeAmountText(available);
  final deadline = DateTime.now().add(timeout);
  var polls = 0;
  while (DateTime.now().isBefore(deadline)) {
    final state = _syncState(tester);
    final shownTotal = textForKey(
      tester,
      const ValueKey('home_quantum_safe_total'),
    );
    final totalOk =
        state != null &&
        state.hasQuantumSafeBalanceData &&
        state.quantumSafeTotalBalance == total &&
        shownTotal == totalText;
    final availableOk =
        available == null ||
        (state != null &&
            state.isSyncedToTip &&
            state.quantumSafeBalance == available);
    if (totalOk && availableOk) {
      e2eLog('Quantum-Safe balance reached: ${describe()}');
      return;
    }
    await tester.pump(const Duration(milliseconds: 200));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    if (++polls % 20 == 0) e2eLog('waiting for Quantum-Safe: ${describe()}');
  }
  fail(
    'Quantum-Safe breakdown did not reach total=$totalText available=$availableText: '
    '${describe()}',
  );
}

/// The active account's Quantum-Safe totals from sync state, once known.
({BigInt total, BigInt spendable})? quantumSafeBalance(WidgetTester tester) {
  final state = _syncState(tester);
  if (state == null || !state.hasQuantumSafeBalanceData) return null;
  return (
    total: state.quantumSafeTotalBalance,
    spendable: state.quantumSafeBalance,
  );
}

const _sendConfirmKey = ValueKey(
  bonsaiOnPhone ? 'mobile_send_confirm' : 'send_confirm_button',
);

/// Opens Send from Home and enters [address]. With [from] (`ironwood` or
/// `quantum_safe`), picks that pool on Send's From selector. On a phone this
/// ends on the amount step.
Future<void> startSend(
  WidgetTester tester,
  String address, {
  String? from,
}) async {
  if (bonsaiOnPhone) {
    await tapPhoneButton(tester, const ValueKey('mobile_home_send'));
    await _enterPhoneText(
      tester,
      const ValueKey('mobile_send_address_field'),
      address,
    );
  } else {
    await tapAppWidget(tester, const ValueKey('home_desktop_send_button'));
    await enterAppText(tester, const ValueKey('send_address_field'), address);
  }
  if (from != null) {
    await tapAppWidget(tester, ValueKey('send_funding_$from'));
    await e2eDemoDetail(
      tester,
      from == 'ironwood' ? 'From: Shielded' : 'From: Quantum-Safe',
    );
  }
  if (bonsaiOnPhone) {
    await tapPhoneButton(tester, const ValueKey('mobile_send_continue'));
  }
}

/// Enters [amount] (a decimal ZEC string) on Send, opens Review and returns
/// whether Review labels the payment Quantum-Safe.
Future<bool> reviewSend(WidgetTester tester, String amount) async {
  if (bonsaiOnPhone) {
    await _enterPhoneText(
      tester,
      const ValueKey('mobile_send_amount_input'),
      amount,
    );
    await tapPhoneButton(tester, const ValueKey('mobile_send_review_button'));
  } else {
    await enterAppText(tester, const ValueKey('send_amount_field'), amount);
    await tapAppButton(tester, const ValueKey('send_review_button'));
  }
  await pumpUntil(
    tester,
    () => tester.any(find.byKey(_sendConfirmKey)),
    description: 'send review',
    timeout: const Duration(minutes: 2),
  );
  // A phone's Review names the recipient "Quantum-Safe - <address>".
  final quantumSafe = tester.any(
    bonsaiOnPhone
        ? find.textContaining('Quantum-Safe')
        : find.text('Quantum-Safe'),
  );
  await e2eDemoDetail(
    tester,
    quantumSafe
        ? 'Review labels the payment Quantum-Safe'
        : 'Review shows the payment',
  );
  return quantumSafe;
}

/// Confirms the payment on Review.
Future<void> confirmSend(WidgetTester tester) => bonsaiOnPhone
    ? tapPhoneButton(tester, _sendConfirmKey)
    : tapAppButton(tester, _sendConfirmKey);

/// Waits for the send status screen to report the payment sent, failing if
/// it reports a failure.
Future<void> waitForSendSent(WidgetTester tester) async {
  final failed = find.byKey(
    const ValueKey(
      bonsaiOnPhone ? 'mobile_send_status_failed' : 'send_status_failed',
    ),
  );
  final sent = find.byKey(
    const ValueKey(
      bonsaiOnPhone ? 'mobile_send_status_succeeded' : 'send_status_completed',
    ),
  );
  try {
    await pumpUntil(
      tester,
      () {
        if (tester.any(failed)) fail('Send failed: ${_visibleText(tester)}');
        return tester.any(sent);
      },
      description: 'send to complete',
      timeout: const Duration(minutes: 5),
    );
  } on TestFailure catch (e) {
    // Name what the status screen still shows, so a stuck send is diagnosable.
    fail('${e.message} Screen: ${_visibleText(tester)}');
  }
  e2eLog('send completed');
  await e2eDemoDetail(tester, 'The status screen shows the payment sent');
}

/// Fills in Send with [address] and [amount] (a decimal ZEC string) and opens
/// Review, paying from [from] as [startSend] does. Returns whether Review
/// labels the payment Quantum-Safe.
Future<bool> openSendReview(
  WidgetTester tester, {
  required String address,
  required String amount,
  String? from,
}) async {
  e2eLog('reviewing $amount to $address');
  await startSend(tester, address, from: from);
  return reviewSend(tester, amount);
}

/// Sends [amount] (a decimal ZEC string) to [address] through Send, Review and
/// the status screen, paying from [from] as [openSendReview] does. With
/// [quantumSafeLabel], Review must label the payment Quantum-Safe.
Future<void> sendFromHome(
  WidgetTester tester, {
  required String address,
  required String amount,
  String? from,
  bool quantumSafeLabel = true,
}) async {
  final labelled = await openSendReview(
    tester,
    address: address,
    amount: amount,
    from: from,
  );
  if (quantumSafeLabel) expect(labelled, isTrue, reason: 'Review label');
  await confirmSend(tester);
  await e2eDemoDetail(tester, 'Confirmed. The wallet signs and broadcasts it');
  await waitForSendSent(tester);
}

/// Leaves Review with its Cancel button. Desktop goes back to the Send form,
/// and a phone leaves Send for Home.
Future<void> cancelSendReview(WidgetTester tester) async {
  if (bonsaiOnPhone) {
    await tapPhoneButton(tester, const ValueKey('mobile_send_cancel'));
    await pumpUntil(
      tester,
      () =>
          !tester.any(find.byKey(_sendConfirmKey)) &&
          tester.any(find.byKey(_homeKey)),
      description: 'Home after cancelling Review',
      timeout: const Duration(minutes: 1),
    );
    e2eLog('cancelled Review');
    return;
  }
  final cancel = find.descendant(
    of: find.byType(ReviewButtonsStack),
    matching: find.text('Cancel'),
  );
  await tester.ensureVisible(cancel.first);
  await tester.tap(cancel.first);
  await pumpUntil(
    tester,
    () =>
        !tester.any(find.byKey(_sendConfirmKey)) &&
        tester.any(find.byKey(const ValueKey('send_review_button'))),
    description: 'Send form after cancelling Review',
    timeout: const Duration(minutes: 1),
  );
  e2eLog('cancelled Review');
}

/// Fills in Send with an amount the account cannot pay and returns the amount
/// error Send shows. Review must stay closed.
Future<String> sendAmountError(
  WidgetTester tester, {
  required String address,
  required String amount,
}) async {
  await startSend(tester, address);
  final String error;
  if (bonsaiOnPhone) {
    // A phone shows the error as the disabled Review button's label.
    const review = ValueKey('mobile_send_review_button');
    String label() => tester
        .widgetList<Text>(
          find.descendant(of: find.byKey(review), matching: find.byType(Text)),
        )
        .map((text) => text.data ?? text.textSpan?.toPlainText() ?? '')
        .join(' ');
    bool enabled() =>
        tester.widget<AppButton>(find.byKey(review)).onPressed != null;
    await pumpUntil(
      tester,
      () => tester.any(find.byKey(review)),
      description: 'Send amount step',
    );
    final prompt = label();
    await _enterPhoneText(
      tester,
      const ValueKey('mobile_send_amount_input'),
      amount,
    );
    await pumpUntil(
      tester,
      () => label() != prompt && !enabled(),
      description: 'Send amount error',
      timeout: const Duration(minutes: 1),
    );
    error = label();
  } else {
    await enterAppText(tester, const ValueKey('send_amount_field'), amount);
    const errorKey = ValueKey('send_amount_error_text');
    await pumpUntil(
      tester,
      () => (textForKey(tester, errorKey) ?? '').isNotEmpty,
      description: 'Send amount error',
      timeout: const Duration(minutes: 1),
    );
    error = textForKey(tester, errorKey)!;
  }
  e2eLog('Send amount error: $error');
  return error;
}

String _visibleText(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text))
    .map((text) => text.data ?? text.textSpan?.toPlainText() ?? '')
    .where((text) => text.isNotEmpty)
    .join(' | ');

/// Waits until the active account's legacy transparent balance is [zatoshi].
Future<void> waitForLegacyBalance(
  WidgetTester tester,
  BigInt zatoshi, {
  Duration timeout = const Duration(minutes: 5),
}) => pumpUntil(
  tester,
  () => _syncState(tester)?.transparentBalance == zatoshi,
  description: 'legacy transparent balance $zatoshi',
  timeout: timeout,
);

/// Returns to Home from the send status screen or any other page.
Future<void> openBonsaiHome(WidgetTester tester) async {
  if (bonsaiOnPhone) return _openPhoneHome(tester);
  if (!tester.any(find.byKey(_homeKey))) {
    await tapAppWidget(tester, const ValueKey('sidebar_home_button'));
  }
  await waitForBonsaiHome(tester);
}

/// Phone only: taps the top bar's Back and waits until [arrived] holds.
/// [where] names the screen Back should reach, for the failure message.
Future<void> tapPhoneBack(
  WidgetTester tester, {
  required bool Function() arrived,
  required String where,
}) async {
  await tester.tap(find.bySemanticsLabel('Back').first, warnIfMissed: false);
  await mobile.settle(tester, const Duration(milliseconds: 800));
  await pumpUntil(
    tester,
    arrived,
    description: '$where after Back',
    timeout: const Duration(minutes: 1),
  );
  await e2eDemoPause(tester);
}

/// Whether Send's Review is on screen, on either layout.
bool sendReviewShown(WidgetTester tester) =>
    tester.any(find.byKey(_sendConfirmKey));

/// A phone reaches Home through the send status screen's Done button, Back
/// from a pushed page, or the Home tab, whichever the screen offers.
Future<void> _openPhoneHome(WidgetTester tester) async {
  final deadline = DateTime.now().add(const Duration(minutes: 1));
  final done = find.byKey(const ValueKey('mobile_send_status_button'));
  final back = find.bySemanticsLabel('Back');
  while (!tester.any(find.byKey(_homeKey))) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Could not return to Home. Screen: ${_visibleText(tester)}');
    }
    if (tester.any(done)) {
      await tester.tap(done.first, warnIfMissed: false);
    } else if (tester.any(back)) {
      await tester.tap(back.first, warnIfMissed: false);
    } else {
      await _selectPhoneTab(tester, '/home');
    }
    await mobile.settle(tester, const Duration(milliseconds: 800));
  }
  await e2eDemoPause(tester);
}

/// Selects the phone tab at [path] (`/home` or `/activity`) through the
/// handler a tap on the iOS tab bar runs. That bar is a native UIKit view,
/// which Flutter test taps can't reach.
Future<void> _selectPhoneTab(WidgetTester tester, String path) async {
  final bar = find.byType(IosNativeTabBar, skipOffstage: false);
  await pumpUntil(tester, () => tester.any(bar), description: 'tab bar');
  tester.widget<IosNativeTabBar>(bar.first).configuration.onSelect(path);
  await mobile.settle(tester, const Duration(milliseconds: 600));
  e2eLog('selected tab $path');
}

/// Opens Activity and waits for the active account's row for [txid] (as the
/// node reports it) in [role] (`received` or `sent`) to show every text in [shows]. Returns the row's text.
Future<String> waitForActivityRow(
  WidgetTester tester, {
  required String txid,
  required String role,
  required List<String> shows,
  Duration timeout = const Duration(minutes: 2),
}) async {
  bonsaiOnPhone
      ? await _selectPhoneTab(tester, '/activity')
      : await tapAppWidget(tester, const ValueKey('sidebar_activity_button'));
  // Rows are keyed by `txidHex`, the txid bytes in internal order. The node
  // reports txids in display order, which reverses the bytes.
  final internal = [
    for (var i = txid.length - 2; i >= 0; i -= 2) txid.substring(i, i + 2),
  ].join();
  final row = find.byKey(ValueKey('tx:$internal:$role'));
  String rowText() => tester
      .widgetList<Text>(find.descendant(of: row, matching: find.byType(Text)))
      .map((text) => text.data ?? text.textSpan?.toPlainText() ?? '')
      .where((text) => text.isNotEmpty)
      .join(' | ');
  try {
    await pumpUntil(
      tester,
      () => tester.any(row) && shows.every(rowText().contains),
      description: 'Activity row $role $txid showing ${shows.join(', ')}',
      timeout: timeout,
    );
  } on TestFailure catch (e) {
    fail(
      '${e.message} Row: ${tester.any(row) ? rowText() : 'absent'}. '
      'Screen: ${_visibleText(tester)}',
    );
  }
  final text = rowText();
  e2eLog('Activity row $role $txid: $text');
  return text;
}

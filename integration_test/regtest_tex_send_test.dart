import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/core/config/network_config.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import 'package:zcash_wallet/src/core/storage/wallet_paths.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

import 'support/desktop_activity_flow.dart';
import 'support/desktop_onboarding_flow.dart';
import 'support/regtest_progress.dart';
import 'support/regtest_rpc_client.dart';
import 'support/transparent_deposit_flow.dart';

const _rpc = RegtestRpcClient(log: _log, requestId: 'regtest-tex-e2e');
const _network = String.fromEnvironment(
  'ZCASH_E2E_NETWORK',
  defaultValue: 'regtest',
);
const _texAddress = String.fromEnvironment('ZCASH_E2E_TEX_ADDRESS');
const _accountsKey = 'zcash_accounts';
const _firstMnemonic =
    'winter shiver fetch refuse absurd mail pistol eight market lounge manual '
    'roast miracle ethics found child scare curve congress renew salute pig '
    'better used';
const _secondMnemonic =
    'return try reason flat civil wolf dwarf announce toddler uphold equip '
    'range neck proof gauge east rifle swim tray twin venue fossil will '
    'version';
const _password = 'Vizor123!';
const _sendAmount = '0.25';
final _sendZatoshi = BigInt.from(25_000_000);
const _returnAmount = '0.1';
final _returnZatoshi = BigInt.from(10_000_000);
const _defaultBirthdayHeight = int.fromEnvironment('ZCASH_E2E_BIRTHDAY_HEIGHT');
final _currencyTicker = kZcashDefaultCurrencyTicker;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeZcashWalletRuntime();
  });

  testWidgets(
    'sends shielded funds to a regtest TEX address',
    (tester) => runRegtestTexSendTest(
      tester,
      texAddress: _texAddress,
      birthdayHeight: _defaultBirthdayHeight,
    ),
    timeout: const Timeout(Duration(minutes: 20)),
  );
}

Future<void> runRegtestTexSendTest(
  WidgetTester tester, {
  String texAddress = _texAddress,
  int birthdayHeight = _defaultBirthdayHeight,
}) async {
  if (texAddress.isEmpty) {
    fail('Set ZCASH_E2E_TEX_ADDRESS for the regtest TEX send test.');
  }

  addTearDown(() async {
    await _cleanupE2eWalletState();
  });

  final timer = RegtestStepTimer();
  await _cleanupE2eWalletState();
  timer.finish(RegtestStep.walletCleanup);

  _log('pumping app');
  await tester.pumpWidget(await buildBootstrappedZcashWalletApp());
  timer.finish(RegtestStep.appBootstrap);

  await _importFirstWallet(tester, birthdayHeight: birthdayHeight);
  timer.finish(RegtestStep.firstImport);
  await _waitForBalance(tester, shielded: '1.25');
  timer.finish(RegtestStep.initialBalance);

  await _openAddAccountFlow(tester);
  timer.finish(RegtestStep.openAddAccount);
  await _importAdditionalWallet(tester, birthdayHeight: birthdayHeight);
  await _waitForHome(tester);
  timer.finish(RegtestStep.additionalImport);
  final senderAccountUuid = await _accountUuidAtOrder(0);
  final receiverAccountUuid = await _accountUuidAtOrder(1);

  final validation = await rust_sync.validateAddress(
    address: texAddress,
    network: _network,
  );
  expect(validation.isValid, isTrue);
  expect(validation.addressType, 'tex');
  // The same address on the wrong network is well-formed but refused.
  final mainnetTex = await rust_sync.validateAddress(
    address: 'tex1s2rt77ggv6q989lr49rkgzmh5slsksa9khdgte',
    network: _network,
  );
  expect(mainnetTex.isValid, isFalse);
  expect(mainnetTex.wrongNetwork, isTrue);
  expect(texAddress, startsWith('texregtest1'));
  _log('validated receiver TEX address $texAddress');

  await _openWallet(tester);
  await _switchAccount(tester, 0);
  await _waitForBalance(tester, shielded: '1.25');
  final expectedSenderFee = await _estimateSendFee(
    accountUuid: senderAccountUuid,
    toAddress: texAddress,
    amountZatoshi: _sendZatoshi,
  );
  timer.finish(RegtestStep.prepareSend);

  await _sendToAddress(tester, texAddress, _sendAmount);
  timer.finish(RegtestStep.send);
  final paymentTxid = await _waitForHistoryEntry(
    tester,
    accountUuid: senderAccountUuid,
    txKind: 'sent',
    displayAmount: _sendZatoshi,
    pending: true,
    expectedFee: expectedSenderFee,
  );
  await _rpc.mineAfterMempool(10, walletTxidHex: paymentTxid);
  timer.finish(RegtestStep.minePayment);

  await _openWallet(tester);
  await _switchAccount(tester, 1);
  await _waitForBalance(
    tester,
    transparent: 'Transparent: $_sendAmount $_currencyTicker',
    timeout: const Duration(minutes: 5),
  );
  await _waitForHistoryEntry(
    tester,
    accountUuid: receiverAccountUuid,
    txKind: 'received',
    expectedTxid: paymentTxid,
    displayAmount: _sendZatoshi,
    pending: false,
    timeout: const Duration(minutes: 5),
  );
  await _expectActivityRow(
    tester,
    const ValueKey('home_desktop_activity_row_0'),
    title: 'Received',
    amount: '+$_sendAmount $_currencyTicker',
    status: 'Completed',
  );
  await _openActivity(tester);
  await _expectActivityRow(
    tester,
    const ValueKey('activity_screen_row_0'),
    title: 'Received',
    amount: '+$_sendAmount $_currencyTicker',
    status: 'Completed',
  );
  _log('receiver transparent TEX activity matched');
  timer.finish(RegtestStep.confirmedReceipt);

  // ZIP 320: the recipient may return funds to the pair's ephemeral
  // source, and the sender must recognize and be able to spend them.
  final ephemeral = await _texEphemeralSource(paymentTxid);
  _log('TEX ephemeral source $ephemeral');
  final returned = await _rpc.postDriver('/fund-confirmed', {
    'address': ephemeral,
    'amount': _returnAmount,
    'confirmations': 1,
  });
  _log('returned funds txid=${returned['txid']}');
  // The source becomes checkable once the first leg can no longer expire.
  await _rpc.mine(45);
  timer.finish(RegtestStep.fundRefund);

  await _openWallet(tester);
  await _switchAccount(tester, 0);
  final dbPath = await getWalletDbPath();
  Future<rust_sync.ShieldTransparentStatus> readShieldStatus() =>
      rust_sync.getShieldTransparentStatus(
        dbPath: dbPath,
        network: _network,
        accountUuid: senderAccountUuid,
      );
  await waitForTexReturnedFunds(
    tester,
    rpc: _rpc,
    canShield: () async => (await readShieldStatus()).canShield,
  );
  await _waitForShieldBalanceUi(tester);
  timer.finish(RegtestStep.refundReady);

  final shieldStatus = await readShieldStatus();
  expect(shieldStatus.canShield, isTrue);
  final expectedShielded = shieldStatus.shieldedZatoshi;
  expect(expectedShielded, greaterThan(BigInt.zero));
  expect(expectedShielded, lessThanOrEqualTo(_returnZatoshi));
  await _tapWidget(tester, const ValueKey('home_shield_balance_button'));
  final shieldTxid = await _waitForHistoryEntry(
    tester,
    accountUuid: senderAccountUuid,
    txKind: 'shielded',
    displayAmount: expectedShielded,
    pending: true,
    timeout: const Duration(minutes: 4),
  );
  timer.finish(RegtestStep.shield);
  await _rpc.mineAfterMempool(10, walletTxidHex: shieldTxid);
  await _waitForHistoryEntry(
    tester,
    accountUuid: senderAccountUuid,
    txKind: 'shielded',
    displayAmount: expectedShielded,
    expectedTxid: shieldTxid,
    pending: false,
    timeout: const Duration(minutes: 4),
  );
  _log('returned TEX funds detected and shielded');
  timer.finish(RegtestStep.confirmShield);
}

Future<void> _importFirstWallet(
  WidgetTester tester, {
  required int birthdayHeight,
}) async {
  _log('importing first wallet');
  await _tapAppButton(tester, const ValueKey('welcome_import_wallet_button'));
  await _tapWidget(
    tester,
    const ValueKey('desktop_import_secret_passphrase_card'),
  );
  await _enterText(
    tester,
    const ValueKey('import_mnemonic_first_word_field'),
    _firstMnemonic,
  );
  await _tapAppButton(tester, const ValueKey('import_secret_submit_button'));
  await selectDesktopImportBirthday(tester, height: birthdayHeight);
  await finishDesktopAccountCustomisation(tester);
  await _enterText(
    tester,
    const ValueKey('set_password_password_field'),
    _password,
  );
  await _enterText(
    tester,
    const ValueKey('set_password_confirm_field'),
    _password,
  );
  await _tapAppButton(tester, const ValueKey('set_password_submit_button'));

  await _waitForHome(tester);
  _log('first wallet imported');
}

Future<void> _importAdditionalWallet(
  WidgetTester tester, {
  required int birthdayHeight,
}) async {
  _log('importing second wallet');
  await _tapAppButton(tester, const ValueKey('welcome_import_wallet_button'));
  await _tapWidget(
    tester,
    const ValueKey('desktop_import_secret_passphrase_card'),
  );
  await _enterText(
    tester,
    const ValueKey('import_mnemonic_first_word_field'),
    _secondMnemonic,
  );
  await _tapAppButton(tester, const ValueKey('import_secret_submit_button'));
  await selectDesktopImportBirthday(tester, height: birthdayHeight);
  await finishDesktopAccountCustomisation(tester);
  await _waitForHome(tester);
  _log('second wallet imported');
}

Future<void> _openAddAccountFlow(WidgetTester tester) async {
  _log('opening add-account flow');
  // The redesigned sidebar account header opens a popover; "Add account"
  // lives inside it and routes to /add-account.
  await _tapWidget(tester, const ValueKey('sidebar_accounts_button'));
  await _tapWidget(tester, const ValueKey('sidebar_accounts_add'));
  await _pumpUntil(
    tester,
    () =>
        tester.any(find.byKey(const ValueKey('welcome_import_wallet_button'))),
    description: 'add-account welcome import button',
  );
}

Future<void> _sendToAddress(
  WidgetTester tester,
  String address,
  String amount,
) async {
  _log('sending $amount $_currencyTicker to TEX recipient');
  await _tapWidget(tester, const ValueKey('home_desktop_send_button'));
  await _enterText(tester, const ValueKey('send_address_field'), address);
  await _enterText(tester, const ValueKey('send_amount_field'), amount);
  await _tapAppButton(
    tester,
    const ValueKey('send_review_button'),
    timeout: const Duration(minutes: 1),
  );
  await _tapAppButton(
    tester,
    const ValueKey('send_confirm_button'),
    timeout: const Duration(minutes: 1),
  );
  await _pumpUntil(
    tester,
    () => tester.any(find.byKey(const ValueKey('send_status_completed'))),
    description: 'send status to succeed',
    timeout: const Duration(minutes: 4),
  );
  _log('TEX send succeeded');
}

Future<BigInt> _estimateSendFee({
  required String accountUuid,
  required String toAddress,
  required BigInt amountZatoshi,
}) async {
  final dbPath = await getWalletDbPath();
  return rust_sync.estimateFee(
    dbPath: dbPath,
    network: _network,
    accountUuid: accountUuid,
    toAddress: toAddress,
    amountZatoshi: amountZatoshi,
  );
}

/// The ephemeral address that funded the TEX pair's second transaction.
Future<String> _texEphemeralSource(String paymentTxid) async {
  final tx = await _rpc.rpc<Map<String, Object?>>('getrawtransaction', [
    walletTxidToRpcOrder(paymentTxid),
    1,
  ]);
  final input = (tx['vin']! as List<Object?>).single! as Map<String, Object?>;
  final prevout = await _rpc.rpc<Map<String, Object?>>('getrawtransaction', [
    input['txid'],
    1,
  ]);
  final output =
      (prevout['vout']! as List<Object?>)[input['vout']! as int]!
          as Map<String, Object?>;
  final script = output['scriptPubKey']! as Map<String, Object?>;
  return (script['addresses']! as List<Object?>).single! as String;
}

Future<void> _waitForShieldBalanceUi(WidgetTester tester) async {
  await _pumpUntil(
    tester,
    () {
      final button = find.byKey(const ValueKey('home_shield_balance_button'));
      return tester.any(button) &&
          (tester.any(
                find.descendant(of: button, matching: find.text('Shield')),
              ) ||
              tester.any(
                find.descendant(of: button, matching: find.text('Shield now')),
              ));
    },
    description: 'shield balance action to render',
    timeout: const Duration(minutes: 2),
  );
}

Future<void> _openWallet(WidgetTester tester) async {
  if (tester.any(
    find.byKey(const ValueKey('home_desktop_balance_amount_text')),
  )) {
    return;
  }
  await _tapWidget(tester, const ValueKey('sidebar_home_button'));
  await _waitForHome(tester);
}

Future<void> _openActivity(WidgetTester tester) async {
  await _tapWidget(tester, const ValueKey('sidebar_activity_button'));
  await _pumpUntil(
    tester,
    () => tester.any(desktopActivityRowFinder('activity_screen', 0)),
    description: 'activity screen rows to render',
    timeout: const Duration(minutes: 1),
  );
}

Future<void> _switchAccount(WidgetTester tester, int accountOrder) async {
  _log('switching to account order $accountOrder');
  final accountUuid = await _accountUuidAtOrder(accountOrder);
  await _tapWidget(tester, const ValueKey('sidebar_accounts_button'));
  await _tapWidget(
    tester,
    ValueKey('sidebar_account_popover_row_$accountUuid'),
  );
  await _waitForHome(tester);
}

Future<void> _waitForHome(WidgetTester tester) async {
  await _pumpUntil(
    tester,
    () => tester.any(
      find.byKey(const ValueKey('home_desktop_balance_amount_text')),
    ),
    description: 'home balance card to render',
    timeout: const Duration(minutes: 1),
  );
}

Future<String> _accountUuidAtOrder(int order) async {
  final rawAccounts = await AppSecureStore.instance.readString(_accountsKey);
  if (rawAccounts == null || rawAccounts.trim().isEmpty) {
    fail('Expected stored accounts before reading account order $order.');
  }

  final decoded = jsonDecode(rawAccounts);
  if (decoded is! List) {
    fail('Expected stored accounts to be a JSON list.');
  }

  final accounts = <AccountInfo>[];
  for (final entry in decoded) {
    if (entry is! Map) {
      fail('Expected stored account entry to be a JSON object.');
    }
    accounts.add(AccountInfo.fromJson(Map<String, dynamic>.from(entry)));
  }
  accounts.sort((a, b) => a.order.compareTo(b.order));

  if (order >= accounts.length) {
    fail('Expected account order $order, got ${accounts.length} accounts.');
  }
  return accounts[order].uuid;
}

Future<String> _waitForHistoryEntry(
  WidgetTester tester, {
  required String accountUuid,
  required String txKind,
  required BigInt displayAmount,
  required bool pending,
  String? expectedTxid,
  BigInt? expectedFee,
  Duration timeout = const Duration(minutes: 2),
}) async {
  final clock = tester.binding.clock.stopwatch()..start();
  final dbPath = await observeRegtestStep(
    'getWalletDbPath',
    getWalletDbPath(),
    timeout: timeout,
  );
  Object? lastError;
  var lastHistorySummary = '<not read>';

  while (clock.elapsed < timeout) {
    try {
      final history = await readRegtestHistory(
        dbPath: dbPath,
        network: _network,
        limit: 20,
        accountUuid: accountUuid,
        timeout: timeout - clock.elapsed,
      );
      lastHistorySummary = history
          .map(
            (tx) =>
                '${tx.txidHex}:${tx.txKind}:${tx.displayAmount}:'
                'fee=${tx.fee}:mined=${tx.minedHeight}:'
                'expired=${tx.expiredUnmined}',
          )
          .join(', ');
      final match = history
          .where(
            (tx) =>
                tx.txKind == txKind &&
                (expectedTxid == null || tx.txidHex == expectedTxid) &&
                tx.displayAmount == displayAmount &&
                (expectedFee == null || tx.fee == expectedFee) &&
                (tx.minedHeight == BigInt.zero) == pending &&
                !tx.expiredUnmined,
          )
          .firstOrNull;
      if (match != null) {
        final feeText = expectedFee == null ? '' : ' fee=$expectedFee';
        _log('history matched $txKind tx amount=$displayAmount$feeText');
        return match.txidHex;
      }
    } on TimeoutException {
      rethrow;
    } catch (e) {
      lastError = e;
    }

    if (clock.elapsed >= timeout) break;
    await pumpRegtestFrame(tester, timeout: timeout - clock.elapsed);
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }

  final error = lastError == null ? '' : ' Last error: $lastError';
  fail(
    'Timed out waiting for history $txKind amount=$displayAmount '
    'fee=$expectedFee pending=$pending. '
    'Observed history: $lastHistorySummary.$error',
  );
}

Future<void> _waitForBalance(
  WidgetTester tester, {
  String? shielded,
  String? transparent,
  Duration timeout = const Duration(minutes: 4),
}) async {
  if (shielded != null) {
    await _pumpUntil(
      tester,
      () => _keyedTextEquals(
        tester,
        const ValueKey('home_desktop_balance_amount_text'),
        shielded,
      ),
      description: 'shielded balance to show $shielded',
      timeout: timeout,
    );
    _log('shielded balance matched: $shielded');
  }
  if (transparent != null) {
    await waitForConfirmedTransparentBalance(
      tester,
      rpc: _rpc,
      expected: transparent,
      timeout: timeout,
    );
  }
}

/// Pending rows append an ellipsis to the action title ("Receiving ...");
/// completed/other rows use the plain title. Compact home rows convey status
/// via the title/icon and omit the status label, while the full activity
/// screen rows render it. Accept either title form and only enforce the status
/// text when the row actually shows one.
bool _activityRowMatches(
  Set<String> texts,
  String title,
  String amount,
  String status,
) {
  if (!texts.contains(amount)) return false;
  final titleOk = texts.contains(title) || texts.contains('$title ...');
  if (!titleOk) return false;
  const knownStatuses = {'In progress', 'Completed', 'Failed', 'Refunded'};
  final rendered = texts.where(knownStatuses.contains);
  return rendered.isEmpty || rendered.contains(status);
}

Future<void> _expectActivityRow(
  WidgetTester tester,
  Key key, {
  required String title,
  required String amount,
  required String status,
}) async {
  await _pumpUntil(
    tester,
    () => _activityRowMatches(
      _textSetIn(tester, desktopActivityRowFinderForKey(key)),
      title,
      amount,
      status,
    ),
    description: '$key activity row to show $title $amount $status',
    timeout: const Duration(minutes: 2),
  );
  _log('activity row matched: $title $amount $status');
}

Future<void> _cleanupE2eWalletState() async {
  if (kZcashDefaultNetworkName != ZcashNetwork.regtest.name) {
    throw StateError(
      'Refusing to clean wallet state without ZCASH_DEFAULT_NETWORK=regtest.',
    );
  }

  final storage = AppSecureStore.instance;
  final dbName = await getWalletDbName();

  _log('cleaning regtest wallet state');
  await _stopRustWorkForCleanup();

  await storage.deleteAll();

  final supportDir = await getWalletSupportDirectory();
  if (!supportDir.existsSync()) return;

  for (final name in [dbName, '$dbName-shm', '$dbName-wal']) {
    final file = File('${supportDir.path}${Platform.pathSeparator}$name');
    if (file.existsSync()) file.deleteSync();
  }
}

Future<void> _stopRustWorkForCleanup() async {
  rust_sync.setSyncMode(mode: 0);
  rust_sync.cancelFullSync();
  rust_sync.stopMempoolObserver();

  final deadline = DateTime.now().add(const Duration(seconds: 30));
  while ((rust_sync.isSyncRunning() || rust_sync.isMempoolObserverRunning()) &&
      DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }

  if (rust_sync.isSyncRunning() || rust_sync.isMempoolObserverRunning()) {
    _log(
      'timed out waiting for Rust work to stop; continuing E2E storage cleanup',
    );
  }
}

Future<void> _tapAppButton(
  WidgetTester tester,
  Key key, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final finder = find.byKey(key);
  await _pumpUntil(
    tester,
    () =>
        tester.any(finder) &&
        tester.widget<AppButton>(finder).onPressed != null,
    description: '$key button to be enabled',
    timeout: timeout,
  );
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 50));
  await tester.tap(finder);
  await tester.pump(const Duration(milliseconds: 250));
  _log('tapped $key');
}

Future<void> _tapWidget(
  WidgetTester tester,
  Key key, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final finder = find.byKey(key);
  await _pumpUntil(
    tester,
    () => tester.any(finder),
    description: '$key widget to render',
    timeout: timeout,
  );
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 50));
  await tester.tap(finder);
  await tester.pump(const Duration(milliseconds: 250));
  _log('tapped $key');
}

Future<void> _enterText(WidgetTester tester, Key key, String text) async {
  final editable = find.descendant(
    of: find.byKey(key),
    matching: find.byType(EditableText),
  );
  await _pumpUntil(
    tester,
    () => tester.any(editable),
    description: '$key editable text field',
  );
  await tester.tap(editable);
  await tester.enterText(editable, text);
  await tester.pump(const Duration(milliseconds: 100));
  _log('entered text into $key');
}

bool _keyedTextEquals(WidgetTester tester, Key key, String expected) {
  return _textForKey(tester, key) == expected;
}

String? _textForKey(WidgetTester tester, Key key) {
  final finder = find.byKey(key);
  if (!tester.any(finder)) return null;
  final widget = tester.widget<Text>(finder);
  return widget.data;
}

Set<String> _textSetIn(WidgetTester tester, Finder finder) {
  if (!tester.any(finder)) return const {};
  final texts = find.descendant(of: finder, matching: find.byType(Text));
  return tester
      .widgetList<Text>(texts)
      .map((text) => text.data)
      .whereType<String>()
      .toSet();
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  required String description,
  Duration timeout = const Duration(seconds: 20),
}) async {
  final end = DateTime.now().add(timeout);
  Object? lastError;
  var polls = 0;
  while (DateTime.now().isBefore(end)) {
    try {
      if (condition()) return;
    } catch (e) {
      lastError = e;
    }
    await pumpRegtestFrame(tester);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    polls++;
    if (polls % 25 == 0) {
      _log('still waiting for $description');
    }
  }

  final error = lastError == null ? '' : ' Last error: $lastError';
  fail('Timed out waiting for $description.$error');
}

void _log(String message) {
  debugPrint('[regtest-tex-e2e] $message');
}

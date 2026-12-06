import 'package:zcash_wallet/src/core/security/software_wallet_secret.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/core/config/network_config.dart';
import 'package:zcash_wallet/src/core/profile_pictures.dart';
import 'package:zcash_wallet/src/core/storage/wallet_paths.dart';
import 'package:zcash_wallet/src/features/home/providers/nu7_announcement_provider.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_service.dart';
import 'package:zcash_wallet/src/features/receive/widgets/bonsai_receive_button.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

import 'support/desktop_regtest_flow.dart'
    show enterAppText, pumpUntil, tapAppButton;

const _qa = bool.fromEnvironment('VIZOR_BONSAI_LOCAL_QA');
const _password = String.fromEnvironment('VIZOR_BONSAI_QA_PASSWORD');
const _lwd = String.fromEnvironment('ZCASH_E2E_LIGHTWALLETD_URL');
const _capture = ValueKey('bonsai_local_capture');

Future<Map<String, dynamic>> _driver(
  String path, [
  Map<String, dynamic> data = const {},
]) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final request = await client.postUrl(
      Uri.parse('http://127.0.0.1:19333$path'),
    );
    request.headers.contentType = ContentType.json;
    final body = utf8.encode(jsonEncode(data));
    request.contentLength = body.length;
    request.add(body);
    final response = await request.close();
    final result =
        jsonDecode(await utf8.decoder.bind(response).join())
            as Map<String, dynamic>;
    if (response.statusCode != 200) {
      throw StateError('local QA driver: $result');
    }
    return result;
  } finally {
    client.close(force: true);
  }
}

Future<void> _screenshot(WidgetTester tester, String name) async {
  await tester.pump(const Duration(milliseconds: 300));
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_capture),
  );
  final image = await boundary.toImage(pixelRatio: 1);
  final bytes = (await image.toByteData(
    format: ui.ImageByteFormat.png,
  ))!.buffer.asUint8List();
  image.dispose();
  final client = HttpClient();
  try {
    final request = await client.postUrl(
      Uri.parse('http://127.0.0.1:19333/capture/$name'),
    );
    request.contentLength = bytes.length;
    request.add(bytes);
    final response = await request.close();
    await response.drain<void>();
    expect(response.statusCode, 200);
  } finally {
    client.close(force: true);
  }
}

Future<void> _home(WidgetTester tester) async {
  GoRouter.of(tester.element(find.byType(Scaffold).first)).go('/home');
  // Apply account changes before reading the button's account-bound callback.
  await tester.pump(const Duration(milliseconds: 300));
  await pumpUntil(
    tester,
    () => find
        .byKey(const ValueKey('home_quantum_safe_card'))
        .evaluate()
        .isNotEmpty,
    description: 'real Quantum-Safe Home card',
    timeout: const Duration(minutes: 2),
  );
}

Future<String> _receive(WidgetTester tester) async {
  final button = find.descendant(
    of: find.byKey(const ValueKey('home_quantum_safe_card')),
    matching: find.byType(BonsaiReceiveButton),
  );
  await tester.ensureVisible(button);
  await tester.tap(button);
  await pumpUntil(
    tester,
    () => tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .any((w) => w.data?.startsWith('turegtest1') ?? false),
    description: 'actual Bonsai receive address',
  );
  final address = tester
      .widgetList<SelectableText>(find.byType(SelectableText))
      .map((w) => w.data)
      .whereType<String>()
      .firstWhere((s) => s.startsWith('turegtest1'));
  await tester.tap(find.widgetWithText(TextButton, 'Close'));
  await tester.pump(const Duration(milliseconds: 300));
  return address;
}

Future<rust_sync.WalletBalance> _balance(
  WidgetTester tester,
  ProviderContainer container,
  String account,
  BigInt expected, {
  BigInt? spendable,
  BigInt? ironwood,
}) async {
  final status = await _driver('/status');
  container
      .read(syncProvider.notifier)
      .startSync(latestTipHeight: status['height'] as int);
  final path = await getWalletDbPath();
  final end = DateTime.now().add(const Duration(minutes: 3));
  rust_sync.WalletBalance? last;
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 100));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    try {
      last = await rust_sync.getBalance(
        dbPath: path,
        network: 'regtest',
        accountUuid: account,
      );
      if (last.quantumSafeTotal == expected &&
          (spendable == null || last.quantumSafeSpendable == spendable) &&
          (ironwood == null || last.ironwood == ironwood)) {
        await container.read(syncProvider.notifier).refreshAfterSend();
        await tester.pump(const Duration(milliseconds: 300));
        return last;
      }
    } catch (_) {
      /* A scan may temporarily own the database. */
    }
  }
  fail(
    'Quantum-Safe balance did not settle: total=${last?.quantumSafeTotal}, available=${last?.quantumSafeSpendable}, expected=$expected',
  );
}

Map<String, dynamic> _balanceJson(rust_sync.WalletBalance b) => {
  'ordinaryTotal': b.total.toString(),
  'quantumTotal': b.quantumSafeTotal?.toString(),
  'quantumSpendable': b.quantumSafeSpendable?.toString(),
};

Future<rust_sync.TransactionInfo> _sendCrossPool(
  WidgetTester tester,
  String account,
  String recipient,
  String source,
  String amountText,
) async {
  await _home(tester);
  await tapAppButton(tester, const ValueKey('home_desktop_send_button'));
  await enterAppText(tester, const ValueKey('send_address_field'), recipient);
  await pumpUntil(
    tester,
    () => find.byKey(ValueKey('send_funding_$source')).evaluate().isNotEmpty,
    description: 'input family selector',
  );
  await tester.tap(find.byKey(ValueKey('send_funding_$source')));
  await enterAppText(tester, const ValueKey('send_amount_field'), amountText);
  await tapAppButton(tester, const ValueKey('send_review_button'));
  await _screenshot(tester, '${source.replaceAll('_', '-')}-cross-pool-review');
  await tapAppButton(tester, const ValueKey('send_confirm_button'));
  await pumpUntil(
    tester,
    () => find
        .byKey(const ValueKey('send_status_completed'))
        .evaluate()
        .isNotEmpty,
    description: 'cross-pool transaction broadcast',
    timeout: const Duration(minutes: 3),
  );
  final history = await rust_sync.getTransactionHistory(
    dbPath: await getWalletDbPath(),
    network: 'regtest',
    accountUuid: account,
  );
  return history.firstWhere(
    (r) => r.txKind == 'sent' && r.minedHeight == BigInt.zero,
  );
}

Future<void> _resetQaWallet(ProviderContainer container) async {
  // Match the normal reset boundary, including invalidating its randomized DB path.
  final sync = container.read(syncProvider.notifier);
  await sync.pauseForWalletMutation();
  try {
    await container.read(accountProvider.notifier).resetWallet();
  } finally {
    sync.clearCachedWalletDbPath();
    sync.endWalletMutationPause();
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    expect(
      _qa &&
          kZcashDefaultNetworkName == 'regtest' &&
          _lwd == 'http://127.0.0.1:19067',
      isTrue,
      reason:
          'Only the isolated Bonsai QA flavor and disposable loopback node are allowed.',
    );
    expect(_password.length, greaterThanOrEqualTo(8));
    final support = await getApplicationSupportDirectory();
    expect(
      Platform.isMacOS &&
          support.path.endsWith('/com.keplr.vizor.bonsai.qa08f9'),
      isTrue,
      reason: 'Build the isolated QA bundle before accessing wallet storage.',
    );
    await initializeZcashWalletRuntime();
  });

  testWidgets('real local Bonsai receipt, software Send, balances and Activity', (
    tester,
  ) async {
    await tester.pumpWidget(
      RepaintBoundary(
        key: _capture,
        child: await buildBootstrappedZcashWalletApp(),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp).first),
    );
    final accounts = await container.read(accountProvider.future);
    expect(
      accounts.accounts.every((a) => a.name.startsWith('Bonsai ')),
      isTrue,
      reason: 'This dedicated QA app must never reuse an unrelated wallet.',
    );
    if (accounts.accounts.isNotEmpty) await _resetQaWallet(container);
    try {
      final security = container.read(appSecurityProvider.notifier);
      final firstSetup = !container
          .read(appSecurityProvider)
          .isPasswordConfigured;
      if (firstSetup) {
        await security.preparePasswordSetup(_password);
      } else {
        expect(await security.unlock(_password), isTrue);
        await container.read(accountProvider.notifier).restoreAfterUnlock();
      }
      await container.read(nu7AnnouncementStoreProvider).markSeen('regtest');
      container.invalidate(nu7AnnouncementProvider);
      final suffix = DateTime.now().millisecondsSinceEpoch % 10000;
      // Both account seeds are generated randomly by the ordinary production creator.
      await container
          .read(accountProvider.notifier)
          .createAccountForDeferredSetup(
            name: 'Bonsai sender $suffix',
            profilePictureId: kDefaultProfilePictureId,
          );
      if (firstSetup) await security.completePasswordSetup();
      final sender = container.read(accountProvider).value!.activeAccountUuid!;
      await _home(tester);
      final senderAddress = await _receive(tester);
      final funded = await _driver('/fund', {
        'address': senderAddress,
        'amount': 50000000,
      });
      await _driver('/mine', {'blocks': 1});
      final confirming = await _balance(
        tester,
        container,
        sender,
        BigInt.from(50000000),
        spendable: BigInt.zero,
      );
      expect(confirming.total, BigInt.zero);
      await _screenshot(tester, 'receipt-one-confirmation');
      await _driver('/mine', {'blocks': 5});
      final received = await _balance(
        tester,
        container,
        sender,
        BigInt.from(50000000),
        spendable: BigInt.from(50000000),
      );
      await _screenshot(tester, 'receipt-spendable');
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('home_quantum_safe_total')))
            .data,
        '0.50 $kZcashDefaultCurrencyTicker',
      );

      await container
          .read(accountProvider.notifier)
          .createAccountForDeferredSetup(
            name: 'Bonsai receiver $suffix',
            profilePictureId: kDefaultProfilePictureId,
          );
      final receiver = container
          .read(accountProvider)
          .value!
          .activeAccountUuid!;
      await _home(tester);
      final receiverAddress = await _receive(tester);
      await container.read(accountProvider.notifier).switchAccount(sender);
      await _home(tester);
      await _balance(
        tester,
        container,
        sender,
        BigInt.from(50000000),
        spendable: BigInt.from(50000000),
      );
      await tapAppButton(tester, const ValueKey('home_desktop_send_button'));
      await enterAppText(
        tester,
        const ValueKey('send_address_field'),
        receiverAddress,
      );
      await enterAppText(tester, const ValueKey('send_amount_field'), '0.20');
      await tapAppButton(tester, const ValueKey('send_review_button'));
      await _screenshot(tester, 'send-review');
      expect(find.text('Quantum-Safe'), findsWidgets);
      await tapAppButton(tester, const ValueKey('send_confirm_button'));
      await pumpUntil(
        tester,
        () => find
            .byKey(const ValueKey('send_status_completed'))
            .evaluate()
            .isNotEmpty,
        description: 'real v7 payment broadcast',
        timeout: const Duration(minutes: 3),
      );
      await _screenshot(tester, 'send-broadcast');

      final path = await getWalletDbPath();
      var senderHistory = await rust_sync.getTransactionHistory(
        dbPath: path,
        network: 'regtest',
        accountUuid: sender,
      );
      final pending = senderHistory.firstWhere(
        (t) => t.txKind == 'sent' && t.displayAmount == BigInt.from(20000000),
      );
      expect(pending.minedHeight, BigInt.zero);
      expect(pending.displayPool, 'quantum_safe');
      final fee = pending.fee;
      final expectedChange = BigInt.from(30000000) - fee;
      await _driver('/mine', {'blocks': 6});
      await _home(tester);
      final sent = await _balance(
        tester,
        container,
        sender,
        expectedChange,
        spendable: expectedChange,
      );
      await _screenshot(tester, 'sender-home-after-send');
      senderHistory = await rust_sync.getTransactionHistory(
        dbPath: path,
        network: 'regtest',
        accountUuid: sender,
      );
      final outgoing = senderHistory.firstWhere(
        (t) => t.txKind == 'sent' && t.displayAmount == BigInt.from(20000000),
      );
      expect(outgoing.minedHeight, greaterThan(BigInt.zero));
      expect(outgoing.accountBalanceDelta, -(20000000 + fee.toInt()));
      GoRouter.of(tester.element(find.byType(Scaffold).first)).go('/activity');
      await tester.pump(const Duration(seconds: 1));
      await _screenshot(tester, 'sender-activity');
      expect(find.text('Quantum-Safe'), findsWidgets);

      await container.read(accountProvider.notifier).switchAccount(receiver);
      await _home(tester);
      final recipient = await _balance(
        tester,
        container,
        receiver,
        BigInt.from(20000000),
        spendable: BigInt.from(20000000),
      );
      await _screenshot(tester, 'receiver-home');
      final history = await rust_sync.getTransactionHistory(
        dbPath: path,
        network: 'regtest',
        accountUuid: receiver,
      );
      final incoming = history.firstWhere(
        (t) =>
            t.txKind == 'received' && t.displayAmount == BigInt.from(20000000),
      );
      expect(incoming.displayPool, 'quantum_safe');
      expect(incoming.minedHeight, outgoing.minedHeight);
      expect(incoming.txidHex, outgoing.txidHex);
      expect(recipient.total, BigInt.zero);
      GoRouter.of(tester.element(find.byType(Scaffold).first)).go('/activity');
      await tester.pump(const Duration(seconds: 1));
      await _screenshot(tester, 'receiver-activity');
      expect(find.text('Quantum-Safe'), findsWidgets);
      // Explicit own shielding through the Home card's reserved-amount review.
      await container.read(accountProvider.notifier).switchAccount(sender);
      await _home(tester);
      await _balance(
        tester,
        container,
        sender,
        expectedChange,
        spendable: expectedChange,
      );
      await tapAppButton(tester, const ValueKey('home_quantum_safe_shield'));
      await pumpUntil(
        tester,
        () => find
            .byKey(const ValueKey('send_confirm_button'))
            .evaluate()
            .isNotEmpty,
        description: 'Quantum-Safe->Shield review',
      );
      expect(find.text('Quantum-Safe->Shield'), findsWidgets);
      await _screenshot(tester, 'quantum-safe-to-shield-review');
      await tapAppButton(tester, const ValueKey('send_confirm_button'));
      await pumpUntil(
        tester,
        () => find
            .byKey(const ValueKey('send_status_completed'))
            .evaluate()
            .isNotEmpty,
        description: 'self-shield broadcast',
        timeout: const Duration(minutes: 3),
      );
      final selfHistory = await rust_sync.getTransactionHistory(
        dbPath: path,
        network: 'regtest',
        accountUuid: sender,
      );
      final selfShield = selfHistory.firstWhere((r) => r.txKind == 'shielded');
      expect(selfShield.accountBalanceDelta, -selfShield.fee.toInt());
      expect(selfShield.displayAmount + selfShield.fee, expectedChange);
      await _driver('/mine', {'blocks': 6});
      await _home(tester);
      final selfBalance = await _balance(
        tester,
        container,
        sender,
        BigInt.zero,
        spendable: BigInt.zero,
        ironwood: selfShield.displayAmount,
      );
      expect(selfBalance.total, selfShield.displayAmount);
      await _screenshot(tester, 'self-shield-home');

      // Ordinary Send: Ironwood notes -> the other account's Quantum-Safe receiver.
      final unshielded = await _sendCrossPool(
        tester,
        sender,
        receiverAddress,
        'ironwood',
        '0.10',
      );
      final afterIronwood =
          selfShield.displayAmount - BigInt.from(10000000) - unshielded.fee;
      await _driver('/mine', {'blocks': 6});
      await _home(tester);
      await _balance(
        tester,
        container,
        sender,
        BigInt.zero,
        ironwood: afterIronwood,
      );
      await container.read(accountProvider.notifier).switchAccount(receiver);
      await _home(tester);
      await _balance(
        tester,
        container,
        receiver,
        BigInt.from(30000000),
        spendable: BigInt.from(30000000),
      );
      // AccountInfo does not persist a receiver; ask the production address service instead.
      final ownShielded = await rust_sync.getNextAvailableAddress(
        dbPath: path,
        network: 'regtest',
        accountUuid: sender,
        addressRequest: 'shielded',
      );
      final toShielded = await _sendCrossPool(
        tester,
        receiver,
        ownShielded,
        'quantum_safe',
        '0.05',
      );
      final receiverRemainder = BigInt.from(25000000) - toShielded.fee;
      await _driver('/mine', {'blocks': 6});
      await _home(tester);
      await _balance(
        tester,
        container,
        receiver,
        receiverRemainder,
        spendable: receiverRemainder,
      );
      await container.read(accountProvider.notifier).switchAccount(sender);
      await _home(tester);
      final finalShielded = afterIronwood + BigInt.from(5000000);
      await _balance(
        tester,
        container,
        sender,
        BigInt.zero,
        ironwood: finalShielded,
      );
      await _screenshot(tester, 'cross-pool-final-home');
      final finalRows = await rust_sync.getTransactionHistory(
        dbPath: path,
        network: 'regtest',
        accountUuid: sender,
      );
      expect(
        finalRows.where((r) => r.txidHex == selfShield.txidHex),
        hasLength(1),
      );
      final selfDetail = await rust_sync.getTransactionDetail(
        dbPath: path,
        network: 'regtest',
        accountUuid: sender,
        txidHex: selfShield.txidHex,
        txKind: 'shielded',
      );
      expect(selfDetail.networkFee, selfShield.fee);
      GoRouter.of(tester.element(find.byType(Scaffold).first)).go('/activity');
      await tester.pump(const Duration(seconds: 1));
      await _screenshot(tester, 'cross-pool-final-activity');

      // Re-import both random seeds into a new database; no local payment metadata survives.
      final recoveries = <SoftwareWalletSecret>[];
      for (final uuid in [sender, receiver]) {
        final bytes = await container
            .read(accountProvider.notifier)
            .getMnemonicBytesForAccount(uuid);
        expect(bytes, isNotNull);
        try {
          recoveries.add(SoftwareWalletSecret.decode(utf8.decode(bytes!)));
        } finally {
          bytes?.fillRange(0, bytes.length, 0);
        }
      }
      await _resetQaWallet(container);
      await container
          .read(appSecurityProvider.notifier)
          .preparePasswordSetup(_password);
      final restored = <String>[];
      for (var i = 0; i < recoveries.length; i++) {
        final recovery = recoveries[i];
        await container
            .read(accountProvider.notifier)
            .importAccount(
              mnemonic: recovery.mnemonic,
              bip39Passphrase: recovery.bip39Passphrase,
              birthdayHeight: 110,
              name: 'Bonsai restored $i',
            );
        if (i == 0) {
          await container
              .read(appSecurityProvider.notifier)
              .completePasswordSetup();
        }
        restored.add(container.read(accountProvider).value!.activeAccountUuid!);
        await _home(tester);
        await pumpUntil(
          tester,
          () => container.read(syncProvider).value?.isSyncedToTip == true,
          description: 'restored wallet full compact scan',
          timeout: const Duration(minutes: 3),
        );
        await _receive(tester);
      }
      await _balance(
        tester,
        container,
        restored[1],
        receiverRemainder,
        spendable: receiverRemainder,
      );
      await container.read(accountProvider.notifier).switchAccount(restored[0]);
      await _home(tester);
      await _balance(
        tester,
        container,
        restored[0],
        BigInt.zero,
        ironwood: finalShielded,
      );
      final restoredRows = await rust_sync.getTransactionHistory(
        dbPath: await getWalletDbPath(),
        network: 'regtest',
        accountUuid: restored[0],
      );
      final restoredShield = restoredRows
          .where((r) => r.txidHex == selfShield.txidHex)
          .toList();
      expect(restoredShield, hasLength(1));
      expect(restoredShield.single.txKind, 'shielded');
      expect(
        restoredShield.single.accountBalanceDelta,
        -selfShield.fee.toInt(),
      );
      expect(
        restoredRows.where((r) => r.txidHex == unshielded.txidHex),
        hasLength(1),
      );
      expect(
        restoredRows
            .firstWhere((r) => r.txidHex == unshielded.txidHex)
            .displayPool,
        'quantum_safe',
      );
      final restoredOutgoing = await rust_sync.getTransactionDetail(
        dbPath: await getWalletDbPath(),
        network: 'regtest',
        accountUuid: restored[0],
        txidHex: unshielded.txidHex,
        txKind: 'sent',
      );
      expect(restoredOutgoing.sourcePool, 'ironwood');
      expect(restoredOutgoing.outputs.single.pool, 'quantum_safe');
      expect(
        restoredOutgoing.outputs.single.amountZatoshi,
        BigInt.from(10000000),
      );
      expect(restoredOutgoing.networkFee, unshielded.fee);
      final restoredDetail = await rust_sync.getTransactionDetail(
        dbPath: await getWalletDbPath(),
        network: 'regtest',
        accountUuid: restored[0],
        txidHex: selfShield.txidHex,
        txKind: 'shielded',
      );
      expect(restoredDetail.txKind, 'shielded');
      expect(restoredDetail.sourcePool, 'quantum_safe');
      await _screenshot(tester, 'restored-cross-pool-home');
      await _driver('/report', {
        'selfShieldTxid': selfShield.txidHex,
        'ironwoodToQuantumTxid': unshielded.txidHex,
        'quantumToIronwoodTxid': toShielded.txidHex,
        'finalShielded': finalShielded.toString(),
        'receiverRemainder': receiverRemainder.toString(),
        'sender': sender,
        'receiver': receiver,
        'funding': funded,
        'fee': fee.toString(),
        'confirming': _balanceJson(confirming),
        'received': _balanceJson(received),
        'senderAfter': _balanceJson(sent),
        'receiverAfter': _balanceJson(recipient),
        'paymentTxidStorageHex': incoming.txidHex,
        'paymentMinedHeight': incoming.minedHeight.toString(),
      });
      // Let the final account's real recovery read settle before the test binding
      // disposes the app and revokes preparation leases.
      await container.read(paymentLinkServiceProvider).recoverCreatedLinks();
    } finally {
      await _resetQaWallet(container);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 300));
  }, timeout: const Timeout(Duration(minutes: 25)));
}

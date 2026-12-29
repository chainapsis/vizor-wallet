// path_provider / plugin platform fakes back the broadcast flow's wallet DB
// path resolution and Sapling params status checks.
// ignore_for_file: depend_on_referenced_packages

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart'
    show AnyhowException;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:zcash_wallet/src/core/zcash/network_upgrade_hold.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/config/zcash_explorer.dart';
import 'package:zcash_wallet/src/core/formatting/address_display.dart';
import 'package:zcash_wallet/src/core/layout/app_desktop_shell.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/features/address_book/providers/address_book_provider.dart';
import 'package:zcash_wallet/src/features/address_book/models/address_book_contact.dart';
import 'package:zcash_wallet/src/features/donation/widgets/donation_views.dart';
import 'package:zcash_wallet/src/features/send/screens/send_status_screen.dart';
import 'package:zcash_wallet/src/features/ledger/ledger_capability.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_mobile_ble_service.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_signed_operation_service.dart';
import 'package:zcash_wallet/src/features/quantum_safe/quantum_safe_hardware.dart';
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/pending_activity_evidence_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/providers/zec_price_change_provider.dart';
import 'package:zcash_wallet/src/rust/api/ledger.dart'
    show
        LedgerApduCommand,
        LedgerBonsaiPaymentEvent,
        LedgerBonsaiPaymentStep,
        LedgerDeviceApp;
import 'package:zcash_wallet/src/rust/api/sync.dart';
import 'package:zcash_wallet/src/rust/api/vault_send.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../../tool/l10n/korean_arb.dart' show wordJoiner;
import '../../fakes/fake_zec_market_data_cache.dart';
import '../../support/test_l10n.dart';
import '../ledger/ledger_pairing_recovery_test.dart' as fixture;

void main() {
  final rustApi = _RustApiFake();

  setUpAll(() {
    RustLib.initMock(api: rustApi);
  });

  tearDownAll(RustLib.dispose);

  setUp(() async {
    rustApi.reset();
    FlutterSecureStorage.setMockInitialValues({});
    final tempDir = await Directory.systemTemp.createTemp('send_status_test');
    addTearDown(() async {
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    });
    PathProviderPlatform.instance = _FakePathProviderPlatform(tempDir.path);
  });

  testWidgets('software broadcast walks in-progress to sent successfully', (
    tester,
  ) async {
    rustApi.executeResult = _executeResult(status: 'broadcasted');

    await _setDesktopViewport(tester);
    await tester.pumpWidget(_harness(_reviewArgs()));
    await tester.pump();

    // In-progress frame before the broadcast future resolves (the loader
    // animation repeats, so bounded pumps only).
    expect(find.text('Send in progress...'), findsOneWidget);
    expect(find.text('In progress'), findsOneWidget);
    expect(find.text('Tx ID'), findsNothing);
    // An in-flight send must stay blocked for arriving payment URIs.
    expect(_sendStatusTerminal(tester), isFalse);

    await _flushBroadcast(tester);

    expect(find.text('Sent successfully'), findsOneWidget);
    expect(find.text('Completed'), findsOneWidget);
    expect(find.text('Tx ID'), findsOneWidget);
    expect(find.text(truncatedTxid(_txid)), findsOneWidget);
    expect(find.text('Timestamp'), findsOneWidget);
    expect(find.text('15.12 ZEC'), findsOneWidget);
    expect(find.text(r'$1.06K'), findsOneWidget);
    expect(find.text('0.00012 ZEC'), findsOneWidget);
    expect(find.text(truncatedAddress(_address)), findsOneWidget);
    expect(rustApi.discardCalls, isEmpty);
    expect(rustApi.macosExecuteCalls, Platform.isMacOS ? 1 : 0);
    expect(rustApi.mnemonicExecuteCalls, Platform.isMacOS ? 0 : 1);
    expect(_sendStatusTerminal(tester), isTrue);
  });

  Future<void> chooseLedger(
    WidgetTester tester, {
    bool bluetooth = false,
  }) async {
    await _flushBroadcast(tester);
    expect(rustApi.ledgerExecutions, 0);
    await tester.tap(
      find.byKey(
        ValueKey(bluetooth ? 'ledger_choose_bluetooth' : 'ledger_choose_usb'),
      ),
    );
    await _flushBroadcast(tester);
    if (bluetooth) {
      await tester.tap(find.text(fixture.device.name));
      await _flushBroadcast(tester);
    }
    expect(rustApi.ledgerExecutions, 1);
    expect(rustApi.usedBluetooth, bluetooth);
  }

  testWidgets('a Ledger Bonsai payment shows each step of the Ledger', (
    tester,
  ) async {
    final payment = StreamController<LedgerBonsaiPaymentEvent>();
    rustApi.ledgerBonsaiPayment = payment;

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(_reviewArgs(), isHardware: true, isLedger: true),
    );
    await tester.pump();
    await chooseLedger(tester, bluetooth: true);

    payment.add(
      const LedgerBonsaiPaymentEvent(
        step: LedgerBonsaiPaymentStep.awaitingApproval,
        coin: 0,
        coins: 0,
      ),
    );
    await _flushBroadcast(tester);
    expect(find.text('Review on Ledger'), findsOneWidget);

    payment.add(
      const LedgerBonsaiPaymentEvent(
        step: LedgerBonsaiPaymentStep.signing,
        coin: 1,
        coins: 6,
      ),
    );
    await _flushBroadcast(tester);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Finish transaction'), findsOneWidget);
    expect(find.text('Generating post-quantum signatures'), findsOneWidget);
    expect(find.text('Keep your Ledger connected'), findsOneWidget);
    expect(find.textContaining('Signing coin'), findsNothing);
    expect(find.text('About 66 seconds left'), findsOneWidget);

    payment.add(
      const LedgerBonsaiPaymentEvent(
        step: LedgerBonsaiPaymentStep.broadcasting,
        coin: 0,
        coins: 0,
      ),
    );
    await _flushBroadcast(tester);
    expect(
      find.text('Submitting your transaction to the network...'),
      findsOneWidget,
    );

    payment.add(
      LedgerBonsaiPaymentEvent(
        step: LedgerBonsaiPaymentStep.done,
        coin: 0,
        coins: 0,
        result: _executeResult(status: 'broadcasted'),
      ),
    );
    unawaited(payment.close());
    await _flushBroadcast(tester);
    expect(find.text('Sent successfully'), findsOneWidget);
    expect(rustApi.discardCalls, isEmpty);
  });

  testWidgets('Ledger signing survives Back and a rebuilt status route', (
    tester,
  ) async {
    final payment = StreamController<LedgerBonsaiPaymentEvent>();
    rustApi.ledgerBonsaiPayment = payment;
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(_reviewArgs(), isHardware: true, isLedger: true),
    );
    await tester.pump();
    await chooseLedger(tester);
    payment.add(
      const LedgerBonsaiPaymentEvent(
        step: LedgerBonsaiPaymentStep.signing,
        coin: 1,
        coins: 32,
      ),
    );
    await _flushBroadcast(tester);
    final router = GoRouter.of(tester.element(find.byType(SendStatusScreen)));
    await tester.binding.handlePopRoute();
    await _flushBroadcast(tester);
    expect(find.text('Finish transaction'), findsOneWidget);
    router.go('/home');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(SendStatusScreen), findsNothing);
    expect(rustApi.discardCalls, isEmpty);
    router.go('/send/status');
    await tester.pump();
    await _flushBroadcast(tester);
    payment.add(
      const LedgerBonsaiPaymentEvent(
        step: LedgerBonsaiPaymentStep.signing,
        coin: 32,
        coins: 32,
      ),
    );
    await _flushBroadcast(tester);
    expect(find.text('Finish transaction'), findsOneWidget);
    payment.add(
      LedgerBonsaiPaymentEvent(
        step: LedgerBonsaiPaymentStep.done,
        coin: 0,
        coins: 0,
        result: _executeResult(status: 'broadcasted'),
      ),
    );
    unawaited(payment.close());
    await _flushBroadcast(tester);
    expect(find.text('Sent successfully'), findsOneWidget);
    expect(rustApi.discardCalls, isEmpty);
    expect(rustApi.ledgerExecutions, 1);
  });

  testWidgets('restored Ledger status finishes if preparation was cancelled', (
    tester,
  ) async {
    final args = _reviewArgs();
    final session = LedgerPaymentSession();
    final preparation = Completer<SendBroadcastOutcome>();
    final first = session.run(args, () => preparation.future);
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_harness(args, isHardware: true, session: session));
    await tester.pump();
    await _flushBroadcast(tester);
    preparation.complete(
      const SendBroadcastOutcome(
        phase: SendBroadcastPhase.aborted,
        proposalConsumed: true,
      ),
    );
    await first;
    await _flushBroadcast(tester);
    expect(find.text('Send failed'), findsOneWidget);
    expect(
      find.text('Request cancelled. Try again when ready.'),
      findsOneWidget,
    );
    expect(_sendStatusTerminal(tester), isTrue);
    expect(rustApi.ledgerExecutions, 0);
    expect(rustApi.discardCalls, isEmpty);
  });

  testWidgets(
    'Ledger PQ review refusal releases the payment and returns to Send',
    (tester) async {
      final payment = StreamController<LedgerBonsaiPaymentEvent>();
      rustApi.ledgerBonsaiPayment = payment;
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(),
          isHardware: true,
          isLedger: true,
          initialLocation: '/send',
        ),
      );
      await tester.pumpAndSettle();
      final result = tester
          .element(find.text('send-route'))
          .push<LedgerReviewReturn>('/send/status');
      await tester.pump();
      await chooseLedger(tester, bluetooth: true);
      payment.add(
        const LedgerBonsaiPaymentEvent(
          step: LedgerBonsaiPaymentStep.awaitingApproval,
          coin: 1,
          coins: 1,
        ),
      );
      payment.addError(
        AnyhowException('ledger_status_6985: Ledger refused the payment'),
      );
      unawaited(payment.close());
      await _flushBroadcast(tester);
      await tester.pumpAndSettle();
      expect(find.text('send-route'), findsOneWidget);
      expect(find.text('Send failed'), findsNothing);
      expect(await result, LedgerReviewReturn.notAccepted);
      expect(rustApi.discardCalls, [(BigInt.one, 'test-send-flow')]);
    },
  );

  testWidgets('a Ledger Bonsai payment the Ledger refuses fails', (
    tester,
  ) async {
    final payment = StreamController<LedgerBonsaiPaymentEvent>();
    rustApi.ledgerBonsaiPayment = payment;

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(_reviewArgs(), isHardware: true, isLedger: true),
    );
    await tester.pump();
    await chooseLedger(tester);

    payment.addError(AnyhowException('The Ledger refused the payment'));
    unawaited(payment.close());
    await _flushBroadcast(tester);
    await tester.pumpAndSettle();

    expect(find.text('Send failed'), findsOneWidget);
    expect(find.textContaining("couldn't be sent"), findsOneWidget);
  });

  testWidgets('a whitespace-only memo keeps its Message row on the receipt', (
    tester,
  ) async {
    rustApi.executeResult = _executeResult(status: 'broadcasted');

    await _setDesktopViewport(tester);
    await tester.pumpWidget(_harness(_reviewArgs(memo: '   ')));
    await tester.pump();
    await _flushBroadcast(tester);

    expect(find.text('Sent successfully'), findsOneWidget);
    expect(find.text('Message'), findsOneWidget);
    expect(find.text('Whitespace only'), findsOneWidget);
  });

  testWidgets('donation status keeps every sidebar section inactive', (
    tester,
  ) async {
    rustApi.executeResult = _executeResult(status: 'broadcasted');

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(_reviewArgs(flowKind: SendFlowKind.donation)),
    );
    await tester.pump();

    expect(_sidebarItem(tester, 'Home').active, isFalse);
    expect(_sidebarItem(tester, 'Settings').active, isFalse);
    expect(find.text('Donation in progress...'), findsOneWidget);
    expect(find.text('Send in progress...'), findsNothing);
    expect(find.text('Donating to'), findsOneWidget);
    expect(find.text('Vizor Wallet'), findsOneWidget);
    expect(find.byType(DonationVizorBadge), findsOneWidget);
    expect(find.text(truncatedAddress(_address)), findsNothing);
    expect(find.text('Shielded'), findsNothing);
    expect(find.text('Show full address'), findsNothing);

    await _flushBroadcast(tester);

    expect(find.text('Thank you for supporting Vizor'), findsOneWidget);
    expect(_sidebarItem(tester, 'Home').active, isFalse);
    expect(_sidebarItem(tester, 'Settings').active, isFalse);
  });

  testWidgets('failed donation keeps donation-specific copy and recipient', (
    tester,
  ) async {
    rustApi.executeError = Exception('broadcast rejected');

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(_reviewArgs(flowKind: SendFlowKind.donation)),
    );
    await tester.pump();
    await _flushBroadcast(tester);
    await tester.pumpAndSettle();

    expect(find.text('Donation failed'), findsOneWidget);
    expect(find.text('Send failed'), findsNothing);
    expect(find.text('Donating to'), findsOneWidget);
    expect(find.text('Vizor Wallet'), findsOneWidget);
    expect(find.byType(DonationVizorBadge), findsOneWidget);
    expect(find.text(truncatedAddress(_address)), findsNothing);
  });

  testWidgets('tx id row opens the explorer with the display-order txid', (
    tester,
  ) async {
    rustApi.executeResult = _executeResult(status: 'broadcasted');
    final launchedUrls = <String>[];
    _mockUrlLauncher(tester, launchedUrls);

    await _setDesktopViewport(tester);
    await tester.pumpWidget(_harness(_reviewArgs()));
    await tester.pump();
    await _flushBroadcast(tester);

    await tester.tap(find.text(truncatedTxid(_txid)));
    await tester.pump(const Duration(milliseconds: 100));

    final expected = zcashExplorerTransactionUri(
      networkName: defaultRpcEndpointConfig(
        kZcashDefaultNetworkName,
      ).networkName,
      txidHex: _txid,
      txidOrder: ZcashExplorerTxidOrder.display,
    ).toString();
    expect(launchedUrls, [expected]);
  });

  testWidgets('TEX recipient stays distinct on status screens', (tester) async {
    rustApi.executeResult = _executeResult(status: 'broadcasted');

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(_reviewArgs(address: _texAddress, addressType: 'tex')),
    );
    await tester.pump();
    await _flushBroadcast(tester);

    expect(find.text(truncatedAddress(_texAddress)), findsOneWidget);
    expect(find.text('TEX'), findsOneWidget);
    expect(find.text('Transparent'), findsNothing);
    expect(find.text('Shielded'), findsNothing);
  });

  for (final (signer, mined) in [
    for (final signer in ['Ledger', 'Keystone', 'Vault'])
      for (final mined in [false, true]) (signer, mined),
  ]) {
    testWidgets(
      'a queued $signer payment recovers on ${mined ? "mining" : "mempool observation"}',
      (tester) async {
        await _setDesktopViewport(tester);
        if (signer == 'Vault') {
          final payment = _SignedPayment()
            ..failure = null
            ..result = const StoreAndBroadcastPcztsResult(
              notices: [],
              txids: _txid,
              status: 'broadcast_unknown',
              broadcastedCount: 0,
              totalCount: 1,
            );
          await tester.pumpWidget(
            _harness(
              VaultSignedReview(
                _reviewArgs(fundingPool: 'shielded_only'),
                kZcashDefaultNetworkName,
                payment: payment,
              ),
              isHardware: true,
            ),
          );
          await tester.pump();
          await _flushBroadcast(tester);
        } else if (signer == 'Keystone') {
          rustApi.executeResult = _executeResult(status: 'pending_broadcast');
          await tester.pumpWidget(
            _harness(
              _reviewArgs(),
              keystone: KeystoneBroadcastArgs(
                reviewArgs: _reviewArgs(),
                pcztWithProofs: const [
                  [3, 3, 3],
                ],
                pcztWithSignatures: const [
                  [9, 9],
                ],
                quantumSafe: true,
              ),
              isHardware: true,
            ),
          );
          await tester.pump();
          await _flushBroadcast(tester);
        } else {
          final payment = StreamController<LedgerBonsaiPaymentEvent>();
          rustApi.ledgerBonsaiPayment = payment;
          await tester.pumpWidget(
            _harness(_reviewArgs(), isHardware: true, isLedger: true),
          );
          await tester.pump();
          await chooseLedger(tester);
          payment.add(
            LedgerBonsaiPaymentEvent(
              step: LedgerBonsaiPaymentStep.done,
              coin: 0,
              coins: 0,
              result: _executeResult(status: 'pending_broadcast'),
            ),
          );
          unawaited(payment.close());
          await _flushBroadcast(tester);
        }
        final container = ProviderScope.containerOf(
          tester.element(find.byType(MaterialApp)),
          listen: false,
        );
        final sync = container.read(syncProvider.notifier) as _FakeSyncNotifier;
        final evidence = container.read(
          pendingActivityEvidenceProvider.notifier,
        );
        evidence.observe(accountUuid: 'another-account', txids: [_txid]);
        evidence.observe(accountUuid: 'test-account', txids: [_secondTxid]);
        sync.reportPayment(BigInt.zero);
        await tester.pump();
        expect(find.text('In progress'), findsOneWidget);
        expect(_sendStatusTerminal(tester), isFalse);
        if (mined) {
          sync.reportPayment(BigInt.from(42));
        } else {
          final reversed = [
            for (var i = 62; i >= 0; i -= 2) _txid.substring(i, i + 2),
          ].join();
          evidence.observe(accountUuid: 'test-account', txids: [reversed]);
        }
        await _flushBroadcast(tester);
        expect(find.text('Sent successfully'), findsOneWidget);
        expect(_sendStatusTerminal(tester), isTrue);
        expect(rustApi.discardCalls, isEmpty);
      },
    );
  }

  for (final (kind, partial, guidance) in [
    ('unknown', false, testL10n.sendBroadcastLocalRetry),
    ('rejected', false, testL10n.sendBroadcastRejectedLocal),
    ('unknown', true, testL10n.sendBroadcastPartial),
  ]) {
    testWidgets('stored Vault Quantum-Safe payment shows retry guidance '
        '($kind, partial=$partial)', (tester) async {
      await _setDesktopViewport(tester);
      const diagnostic = 'raw network diagnostic';
      final payment = _SignedPayment()
        ..failure = null
        ..result = StoreAndBroadcastPcztsResult(
          notices: const [],
          txids: partial ? '$_txid,$_secondTxid' : _txid,
          status: partial ? 'partial_broadcast' : 'pending_broadcast',
          broadcastedCount: partial ? 1 : 0,
          totalCount: partial ? 2 : 1,
          broadcastFailureKind: kind,
          message: diagnostic,
        );
      final args = VaultSignedReview(
        _reviewArgs(
          fundingPool: 'quantum_safe_only',
          address: partial ? _texAddress : _address,
          addressType: partial ? 'tex' : 'unified',
        ),
        kZcashDefaultNetworkName,
        payment: payment,
      );
      await tester.pumpWidget(_harness(args, isHardware: true));
      await tester.pump();
      await _flushBroadcast(tester);
      expect(find.text(guidance), findsOneWidget);
      expect(find.textContaining(diagnostic), findsNothing);
      expect(_sendStatusTerminal(tester), isFalse);

      final evidence = ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp)),
        listen: false,
      ).read(pendingActivityEvidenceProvider.notifier);
      if (partial) {
        evidence.observe(accountUuid: args.proposalAccountUuid, txids: [_txid]);
        await tester.pump();
        expect(find.text(guidance), findsOneWidget);
      }
      evidence.observe(
        accountUuid: args.proposalAccountUuid,
        txids: [partial ? _secondTxid : _txid],
      );
      await tester.pump();
      await tester.pump();
      expect(find.text(guidance), findsNothing);
      expect(find.text('Sent successfully'), findsOneWidget);
      expect(_sendStatusTerminal(tester), isTrue);
    });
  }

  testWidgets('pending consolidation returns without dropping the stored tx', (
    tester,
  ) async {
    rustApi.executeResult = _executeResult(
      status: 'created',
      message: 'broadcast rejected: mempool full',
      broadcastFailureKind: 'rejected',
    );
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(flowKind: SendFlowKind.consolidation),
        initialLocation: '/send',
      ),
    );
    await tester.pumpAndSettle();
    final router = GoRouter.of(tester.element(find.text('send-route')));
    final result = router.push<Object?>('/send/status');
    await tester.pump();
    await _flushBroadcast(tester);
    expect(find.text(truncatedTxid(_txid)), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('send-route'), findsOneWidget);
    expect(await result, SendBroadcastPhase.pendingBroadcast);
    expect(rustApi.discardCalls, isEmpty);
  });

  testWidgets('pending broadcast keeps in-progress visuals with the notice', (
    tester,
  ) async {
    rustApi.executeResult = _executeResult(
      status: 'created',
      message: 'broadcast rejected: mempool full',
      broadcastFailureKind: 'rejected',
    );

    await _setDesktopViewport(tester);
    await tester.pumpWidget(_harness(_reviewArgs()));
    await tester.pump();
    await _flushBroadcast(tester);

    expect(find.text('Send in progress...'), findsOneWidget);
    expect(find.text('In progress'), findsOneWidget);
    // Explorer affordance stays available like the legacy pending receipt.
    expect(find.text(truncatedTxid(_txid)), findsOneWidget);
    expect(find.textContaining("didn't reach the network"), findsOneWidget);
    expect(rustApi.discardCalls, isEmpty);
    // A pending broadcast still renders as in progress, so it is not terminal.
    expect(_sendStatusTerminal(tester), isFalse);
  });

  testWidgets('failed broadcast shows the failed layout with the reason', (
    tester,
  ) async {
    rustApi.executeError = Exception('broadcast rejected');

    await _setDesktopViewport(tester);
    await tester.pumpWidget(_harness(_reviewArgs()));
    await tester.pump();
    await _flushBroadcast(tester);
    await tester.pumpAndSettle();

    expect(find.text('Send failed'), findsOneWidget);
    expect(find.text('Failed'), findsOneWidget);
    expect(
      find.text('The network rejected this transaction. Try again later.'),
      findsOneWidget,
    );
    expect(find.text('Tx ID'), findsNothing);
    expect(
      tester
          .widgetList<AppIcon>(find.byType(AppIcon))
          .where((icon) => icon.name == AppIcons.uturnUp),
      hasLength(1),
    );
    expect(_sendStatusTerminal(tester), isTrue);
  });

  testWidgets(
    'failed outcome releases an unconsumed proposal before going terminal',
    (tester) async {
      // The software send's missing-mnemonic branch: the broadcast fails and
      // Rust still owns the proposal. It is `!Platform.isMacOS`-only in
      // `runSendBroadcast`, so the outcome is injected rather than provoked.
      final discardGate = Completer<void>();
      rustApi.discardGate = discardGate;

      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(),
          broadcastRunner:
              ({
                required ref,
                required l10n,
                required args,
                keystone,
                ledger,
                required confirmSaplingParamsDownload,
                shouldAbort,
              }) async => const SendBroadcastOutcome(
                phase: SendBroadcastPhase.failed,
                proposalConsumed: false,
                error: 'Mnemonic not found for the proposal account.',
              ),
        ),
      );
      await tester.pump();
      await _flushBroadcast(tester);

      // The receipt already reads as failed, but the proposal — and with it
      // the input lock a parked `zcash:` request would propose against — is
      // still held, so the drain must not be told the send is safe to leave.
      expect(find.text('Send failed'), findsOneWidget);
      expect(rustApi.discardCalls, [(BigInt.one, 'test-send-flow')]);
      expect(_sendStatusTerminal(tester), isFalse);

      discardGate.complete();
      await _flushBroadcast(tester);

      expect(_sendStatusTerminal(tester), isTrue);
      // Leaving the receipt must not release the proposal a second time.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('home-route'), findsOneWidget);
      expect(rustApi.discardCalls, hasLength(1));
    },
  );

  testWidgets('leaving a failed receipt mid-release delays the drain until the '
      'proposal is free', (tester) async {
    final discardGate = Completer<void>();
    rustApi.discardGate = discardGate;

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(),
        broadcastRunner:
            ({
              required ref,
              required l10n,
              required args,
              keystone,
              ledger,
              required confirmSaplingParamsDownload,
              shouldAbort,
            }) async => const SendBroadcastOutcome(
              phase: SendBroadcastPhase.failed,
              proposalConsumed: false,
              error: 'Mnemonic not found for the proposal account.',
            ),
      ),
    );
    await tester.pump();
    await _flushBroadcast(tester);
    expect(find.text('Send failed'), findsOneWidget);
    expect(_sendStatusTerminal(tester), isFalse);

    final published = <bool>[];
    ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
      listen: false,
    ).listen<bool>(
      sendStatusTerminalProvider,
      (_, next) => published.add(next),
    );

    // Back is allowed on a failed receipt; the user leaves while Rust is
    // still releasing the proposal.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('home-route'), findsOneWidget);
    expect(
      published,
      isEmpty,
      reason:
          'publishing terminal here would drain a parked request against '
          'inputs the dead send still locks',
    );

    discardGate.complete();
    await tester.pumpAndSettle();

    expect(published, [true, false]);
    expect(rustApi.discardCalls, hasLength(1));
  });

  testWidgets(
    'a release Rust never confirms keeps the failed receipt non-terminal',
    (tester) async {
      rustApi.discardFailuresRemaining = 3;

      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(),
          broadcastRunner:
              ({
                required ref,
                required l10n,
                required args,
                keystone,
                ledger,
                required confirmSaplingParamsDownload,
                shouldAbort,
              }) async => const SendBroadcastOutcome(
                phase: SendBroadcastPhase.failed,
                proposalConsumed: false,
                error: 'Mnemonic not found for the proposal account.',
              ),
        ),
      );
      await tester.pump();
      await _flushBroadcast(tester);
      // The retries back off 100 ms, then 200 ms.
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();

      expect(find.text('Send failed'), findsOneWidget);
      expect(rustApi.discardCalls, hasLength(3));
      expect(
        _sendStatusTerminal(tester),
        isFalse,
        reason:
            'the inputs are still held until expiry; the drain must keep a '
            'parked request waiting rather than pre-check against them',
      );

      final published = <bool>[];
      ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp)),
        listen: false,
      ).listen<bool>(
        sendStatusTerminalProvider,
        (_, next) => published.add(next),
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('home-route'), findsOneWidget);
      expect(published, isEmpty);

      // One more try after the grace, then the edge is published regardless.
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(rustApi.discardCalls, hasLength(4));
      expect(published, [true, false]);
    },
  );

  for (final deposit in [false, true]) {
    for (final success in [false, true]) {
      testWidgets(
        'Keystone Vault receipt (deposit=$deposit, success=$success)',
        (tester) async {
          final args = _reviewArgs(
            addressType: deposit ? 'quantum_safe' : 'unified',
            fundingPool: deposit ? 'ironwood' : 'quantum_safe_only',
            flowKind: deposit
                ? SendFlowKind.quantumSafeMoveIn
                : SendFlowKind.quantumSafeMoveOut,
          );
          final signed = KeystoneBroadcastArgs(
            reviewArgs: args,
            quantumSafe: true,
            pcztWithProofs: const [],
            pcztWithSignatures: const [
              [1],
            ],
          );
          await _setDesktopViewport(tester);
          await tester.pumpWidget(
            _harness(
              args,
              isHardware: true,
              keystone: signed,
              broadcastRunner:
                  ({
                    required ref,
                    required l10n,
                    required args,
                    keystone,
                    ledger,
                    required confirmSaplingParamsDownload,
                    shouldAbort,
                  }) async {
                    expect(keystone, same(signed));
                    return SendBroadcastOutcome(
                      phase: success
                          ? SendBroadcastPhase.succeeded
                          : SendBroadcastPhase.failed,
                      proposalConsumed: true,
                      txid: success ? 'txid-1' : null,
                      error: success ? null : 'Broadcast failed',
                    );
                  },
            ),
          );
          await tester.pump();
          await _flushBroadcast(tester);
          await tester.pumpAndSettle();
          expect(
            find.text(
              success
                  ? (deposit
                        ? 'Deposited to\npost-quantum vault'
                        : 'Withdrawn from\npost-quantum vault')
                  : (deposit ? 'Deposit failed' : 'Withdrawal failed'),
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(
              ValueKey(
                success ? 'send_status_completed' : 'send_status_failed',
              ),
            ),
            findsOneWidget,
          );
          expect(
            find.text(deposit ? 'Post-quantum vault' : 'Shielded balance'),
            findsOneWidget,
          );
          expect(find.text('Your account'), findsOneWidget);
          await tester.tap(find.text('Back'));
          await tester.pumpAndSettle();
          expect(find.text('vault-route'), findsOneWidget);
        },
      );
    }
  }

  for (final (optIn, status) in [
    for (final optIn in [false, true])
      for (final status in ['pending_broadcast', 'partial_broadcast'])
        (optIn, status),
  ]) {
    testWidgets('Keystone Vault waits for the second transaction '
        '(${optIn ? "Withdraw and send" : "TEX"}, $status)', (tester) async {
      final args = _reviewArgs(
        address: optIn ? _transparentAddress : _texAddress,
        addressType: optIn ? 'transparent' : 'tex',
        requiresTransparentInputs: optIn,
        fundingPool: 'quantum_safe_only',
      );
      expect(args.vaultTex, isTrue);
      final partial = status == 'partial_broadcast';
      final retry = partial
          ? testL10n.sendBroadcastPartial
          : testL10n.sendBroadcastLocalRetry;
      rustApi.executeResult = ExecuteProposalResult(
        notices: const [],
        txids: '$_txid,$_secondTxid',
        status: status,
        broadcastedCount: partial ? 1 : 0,
        totalCount: 2,
      );
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          args,
          isHardware: true,
          keystone: KeystoneBroadcastArgs(
            reviewArgs: args,
            quantumSafe: true,
            pcztWithProofs: const [],
            pcztWithSignatures: const [
              [1],
              [2],
            ],
          ),
        ),
      );
      await tester.pump();
      await _flushBroadcast(tester);
      final evidence = ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp)),
        listen: false,
      ).read(pendingActivityEvidenceProvider.notifier);

      expect(find.text(retry), findsOneWidget);
      expect(_sendStatusTerminal(tester), isFalse);
      evidence.observe(accountUuid: args.proposalAccountUuid, txids: [_txid]);
      await tester.pump();
      await tester.pump();
      expect(find.text(retry), findsOneWidget);
      expect(find.text(truncatedTxid(_txid)), findsOneWidget);
      expect(find.text(truncatedTxid(_secondTxid)), findsNothing);
      expect(_sendStatusTerminal(tester), isFalse);

      evidence.observe(
        accountUuid: args.proposalAccountUuid,
        txids: [_secondTxid],
      );
      await tester.pump();
      await tester.pump();
      expect(find.text(retry), findsNothing);
      expect(find.text(truncatedTxid(_secondTxid)), findsOneWidget);
      expect(find.text(truncatedTxid(_txid)), findsNothing);
      expect(find.text('Sent successfully'), findsOneWidget);
      expect(find.text(truncatedAddress(args.address)), findsOneWidget);
      expect(_sendStatusTerminal(tester), isTrue);
    });
  }

  for (final (kind, pending, done, destination) in [
    (
      SendFlowKind.quantumSafeMoveIn,
      'Depositing to vault...',
      'Deposited to\npost-quantum vault',
      'Post-quantum vault',
    ),
    (
      SendFlowKind.quantumSafeMoveOut,
      'Withdrawing from vault...',
      'Withdrawn from\npost-quantum vault',
      'Shielded balance',
    ),
  ]) {
    testWidgets('desktop $kind identifies the owned destination throughout', (
      tester,
    ) async {
      rustApi.executeResult = _executeResult(status: 'broadcasted');
      await _setDesktopViewport(tester);
      await tester.pumpWidget(_harness(_reviewArgs(flowKind: kind)));
      await tester.pump();
      expect(find.text(pending), findsOneWidget);
      expect(find.text(destination), findsOneWidget);
      expect(find.text('Your account'), findsOneWidget);
      expect(find.text(truncatedAddress(_address)), findsNothing);
      await _flushBroadcast(tester);
      expect(find.text(done), findsOneWidget);
      expect(find.text(destination), findsOneWidget);
      expect(find.text('Sent successfully'), findsNothing);
      expect(find.text(truncatedTxid(_txid)), findsOneWidget);
    });
  }

  testWidgets(
    'a pending vault broadcast keeps its destination and network guidance',
    (tester) async {
      rustApi.executeResult = _executeResult(
        status: 'created',
        message: 'broadcast rejected: mempool full',
        broadcastFailureKind: 'rejected',
      );
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(_reviewArgs(flowKind: SendFlowKind.quantumSafeMoveOut)),
      );
      await tester.pump();
      await _flushBroadcast(tester);
      expect(find.text('Withdrawing from vault...'), findsOneWidget);
      expect(find.text('Shielded balance'), findsOneWidget);
      expect(find.textContaining("didn't reach the network"), findsOneWidget);
      expect(_sendStatusTerminal(tester), isFalse);
    },
  );

  testWidgets('the Vault status toolbar returns to the Vault', (tester) async {
    rustApi.executeResult = _executeResult(status: 'broadcasted');
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(_reviewArgs(fundingPool: 'quantum_safe_only')),
    );
    await tester.pump();
    await _flushBroadcast(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(find.text('vault-route'), findsOneWidget);
    expect(_sendStatusTerminal(tester), isFalse);
  });

  testWidgets('blocked pop routes home instead of popping', (tester) async {
    rustApi.executeResult = _executeResult(status: 'broadcasted');

    await _setDesktopViewport(tester);
    await tester.pumpWidget(_harness(_reviewArgs()));
    await tester.pump();
    await _flushBroadcast(tester);
    await tester.pumpAndSettle();

    expect(_sendStatusTerminal(tester), isTrue);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.text('home-route'), findsOneWidget);
    // Leaving the receipt releases the flag again.
    expect(_sendStatusTerminal(tester), isFalse);
  });

  testWidgets('Keystone broadcast extracts the PCZT pair and succeeds', (
    tester,
  ) async {
    rustApi.storeResult = const StoreAndBroadcastPcztsResult(
      notices: [],
      txids: _txid,
      status: 'broadcasted',
      broadcastedCount: 1,
      totalCount: 1,
    );

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(),
        keystone: KeystoneBroadcastArgs(
          reviewArgs: _reviewArgs(),
          pcztWithProofs: const [
            [3, 3, 3],
          ],
          pcztWithSignatures: const [
            [9, 9],
          ],
        ),
        isHardware: true,
      ),
    );
    await tester.pump();

    // Keystone-while-sending keeps its dedicated submitting screen.
    expect(find.text('Scan your Keystone QR Code'), findsOneWidget);

    await _flushBroadcast(tester);

    expect(find.text('Sent successfully'), findsOneWidget);
    expect(rustApi.storeCalls, hasLength(1));
    expect(rustApi.storeCalls.single.$1, const [
      [3, 3, 3],
    ]);
    expect(rustApi.storeCalls.single.$2, const [
      [9, 9],
    ]);
    // needsSaplingParams=false -> no Sapling params threaded to extraction.
    expect(rustApi.storeCalls.single.$3, isNull);
    expect(rustApi.storeCalls.single.$4, BigInt.one);
    expect(rustApi.storeCalls.single.$5, 'test-send-flow');
    expect(rustApi.discardCalls, isEmpty);
    expect(rustApi.retainCalls, isEmpty);
  });

  testWidgets('TEX reports tx1 uncertainty without claiming nothing was sent', (
    tester,
  ) async {
    rustApi.storeResult = const StoreAndBroadcastPcztsResult(
      notices: [],
      txids: '$_txid,second-txid',
      status: 'broadcast_unknown',
      broadcastedCount: 0,
      totalCount: 2,
    );

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(address: _texAddress, addressType: 'tex'),
        keystone: KeystoneBroadcastArgs(
          reviewArgs: _reviewArgs(address: _texAddress, addressType: 'tex'),
          pcztWithProofs: const [
            [1],
            [2],
          ],
          pcztWithSignatures: const [
            [3],
            [4],
          ],
        ),
        isHardware: true,
      ),
    );
    await tester.pump();
    await _flushBroadcast(tester);

    expect(rustApi.storeCalls, hasLength(1));
    expect(rustApi.storeCalls.single.$1, const [
      [1],
      [2],
    ]);
    expect(rustApi.retainCalls, isEmpty);
    expect(find.textContaining('may have reached the network'), findsOneWidget);
  });

  testWidgets('TEX reports accepted tx1 with dependent tx2 pending', (
    tester,
  ) async {
    rustApi.storeResult = const StoreAndBroadcastPcztsResult(
      notices: [],
      txids: '$_txid,second-txid',
      status: 'partial_broadcast',
      broadcastedCount: 1,
      totalCount: 2,
      message:
          'The first transaction was accepted, but the dependent transaction was rejected and was not stored.',
    );

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(address: _texAddress, addressType: 'tex'),
        keystone: KeystoneBroadcastArgs(
          reviewArgs: _reviewArgs(address: _texAddress, addressType: 'tex'),
          pcztWithProofs: const [
            [1],
            [2],
          ],
          pcztWithSignatures: const [
            [3],
            [4],
          ],
        ),
        isHardware: true,
      ),
    );
    await tester.pump();
    await _flushBroadcast(tester);

    expect(
      find.textContaining('first transaction was accepted'),
      findsOneWidget,
    );
    expect(find.textContaining('was not stored'), findsOneWidget);
  });

  for (final (locale, sentence) in [
    (const Locale('ko'), '전체 2건 중 2번째 거래가 거부되어 저장하지 않았어요: bad-txns-spent'),
    (const Locale('zh'), '第 2 笔交易（共 2 笔）被拒绝，未保存：bad-txns-spent'),
  ]) {
    testWidgets('Keystone broadcast notices read in ${locale.languageCode}', (
      tester,
    ) async {
      const english =
          'Transaction 2 of 2 was rejected and was not stored: bad-txns-spent '
          'The accepted-or-ambiguous transaction prefix was stored locally for '
          'recovery.';
      rustApi.storeResult = const StoreAndBroadcastPcztsResult(
        txids: '$_txid,second-txid',
        status: 'partial_broadcast',
        broadcastedCount: 1,
        totalCount: 2,
        message: english,
        notices: [
          BroadcastNotice(
            kind: 'transaction_rejected',
            index: 2,
            total: 2,
            detail: 'bad-txns-spent',
          ),
          BroadcastNotice(kind: 'stored_locally'),
        ],
      );

      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(address: _texAddress, addressType: 'tex'),
          keystone: KeystoneBroadcastArgs(
            reviewArgs: _reviewArgs(address: _texAddress, addressType: 'tex'),
            pcztWithProofs: const [
              [1],
              [2],
            ],
            pcztWithSignatures: const [
              [3],
              [4],
            ],
          ),
          isHardware: true,
          locale: locale,
        ),
      );
      await tester.pump();
      await _flushBroadcast(tester);

      expect(find.textContaining('was rejected'), findsNothing);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Text &&
              (widget.data ?? '').replaceAll(wordJoiner, '').contains(sentence),
        ),
        findsOneWidget,
      );
    });
  }

  testWidgets('TEX broadcasts both validated steps in dependency order', (
    tester,
  ) async {
    rustApi.storeResult = const StoreAndBroadcastPcztsResult(
      notices: [],
      txids: '$_txid,$_secondTxid',
      status: 'broadcasted',
      broadcastedCount: 2,
      totalCount: 2,
    );

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(address: _texAddress, addressType: 'tex'),
        keystone: KeystoneBroadcastArgs(
          reviewArgs: _reviewArgs(address: _texAddress, addressType: 'tex'),
          pcztWithProofs: const [
            [1],
            [2],
          ],
          pcztWithSignatures: const [
            [3],
            [4],
          ],
        ),
        isHardware: true,
      ),
    );
    await tester.pump();
    await _flushBroadcast(tester);

    expect(rustApi.storeCalls.single.$1, const [
      [1],
      [2],
    ]);
    expect(rustApi.storeCalls.single.$2, const [
      [3],
      [4],
    ]);
    expect(find.text(truncatedTxid(_secondTxid)), findsOneWidget);
    expect(find.text(truncatedTxid(_txid)), findsNothing);
  });

  testWidgets('TEX validates both signatures before broadcasting step 1', (
    tester,
  ) async {
    rustApi.storeError = Exception('missing transparent signature');

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(address: _texAddress, addressType: 'tex'),
        keystone: KeystoneBroadcastArgs(
          reviewArgs: _reviewArgs(address: _texAddress, addressType: 'tex'),
          pcztWithProofs: const [
            [1],
            [2],
          ],
          pcztWithSignatures: const [
            [3],
            [4],
          ],
        ),
        isHardware: true,
      ),
    );
    await tester.pump();
    await _flushBroadcast(tester);

    expect(rustApi.storeCalls, hasLength(1));
    expect(rustApi.discardCalls, isEmpty);
  });

  testWidgets('Ledger broadcast uses the durable signed operation', (
    tester,
  ) async {
    final args = _reviewArgs();
    final operationService = _FakeLedgerSignedOperationService();

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        args,
        ledger: LedgerBroadcastArgs(
          reviewArgs: args,
          operationId: 'send:test-account:test-send-flow',
        ),
        isHardware: true,
        ledgerOperationService: operationService,
      ),
    );
    await tester.pump();

    expect(find.text('Scan your Keystone QR Code'), findsNothing);
    await _flushBroadcast(tester);

    expect(find.text('Sent successfully'), findsOneWidget);
    expect(operationService.broadcasts, ['send:test-account:test-send-flow']);
    expect(rustApi.storeCalls, isEmpty);
  });

  testWidgets('Ledger TEX success shows the dependent transaction txid', (
    tester,
  ) async {
    final args = _reviewArgs(address: _texAddress, addressType: 'tex');
    final operationService = _FakeLedgerSignedOperationService()
      ..broadcastTxid = '$_txid,$_secondTxid';

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        args,
        ledger: LedgerBroadcastArgs(
          reviewArgs: args,
          operationId: 'send:test-account:test-send-flow',
        ),
        isHardware: true,
        ledgerOperationService: operationService,
      ),
    );
    await tester.pump();
    await _flushBroadcast(tester);

    expect(find.text('Sent successfully'), findsOneWidget);
    expect(find.text(truncatedTxid(_secondTxid)), findsOneWidget);
    expect(find.text(truncatedTxid(_txid)), findsNothing);
  });

  for (final terminal in [false, true]) {
    testWidgets(
      'Ledger receipt after endpoint or terminal error, terminal=$terminal',
      (tester) async {
        final args = _reviewArgs();
        final operationService = _FakeLedgerSignedOperationService()
          ..readFailures = 1
          ..broadcastError = terminal
              ? const ApiWalletError(
                  code: ApiWalletErrorCode.ledgerOperationTerminal,
                  message: 'terminal refusal',
                )
              : StateError('No healthy automatic endpoint is available.');
        await _setDesktopViewport(tester);
        await tester.pumpWidget(
          _harness(
            args,
            ledger: LedgerBroadcastArgs(
              reviewArgs: args,
              operationId: 'send:test-account:test-send-flow',
            ),
            isHardware: true,
            ledgerOperationService: operationService,
          ),
        );
        await tester.pump();
        await _flushBroadcast(tester);
        expect(
          find.text(terminal ? 'Send failed' : 'In progress'),
          findsOneWidget,
        );
        expect(operationService.reads, terminal ? 0 : 2);
        expect(operationService.broadcasts, hasLength(1));
        expect(rustApi.retainCalls, terminal ? isEmpty : isNotEmpty);
        expect(rustApi.discardCalls, terminal ? isNotEmpty : isEmpty);
        expect(
          find.text(truncatedTxid(_txid)),
          terminal ? findsNothing : findsOneWidget,
        );
      },
    );
  }

  for (final withIds in [true, false]) {
    testWidgets(
      'Ledger queued TEX waits for the recipient after outbox failure, checkpoint IDs=$withIds',
      (tester) async {
        final args = _reviewArgs(address: _texAddress, addressType: 'tex');
        final operationService = _FakeLedgerSignedOperationService()
          ..readFailures = 1
          ..broadcastTxid = '$_txid,$_secondTxid'
          ..broadcastError = const ApiWalletError(
            code: ApiWalletErrorCode.retryAfterRecovery,
            message: 'forced storage failure',
          );

        await _setDesktopViewport(tester);
        await tester.pumpWidget(
          _harness(
            args,
            ledger: LedgerBroadcastArgs(
              reviewArgs: args,
              checkpointTxids: withIds ? '$_txid,$_secondTxid' : null,
              operationId: 'send:test-account:test-send-flow',
            ),
            isHardware: true,
            ledgerOperationService: operationService,
          ),
        );
        await tester.pump();
        await _flushBroadcast(tester);

        expect(operationService.reads, withIds ? 0 : 2);
        expect(operationService.broadcasts, hasLength(1));
        expect(find.text('In progress'), findsOneWidget);
        expect(find.text('Send failed'), findsNothing);
        expect(rustApi.retainCalls, [(BigInt.one, 'test-send-flow')]);
        expect(rustApi.discardCalls, isEmpty);
        expect(find.text(truncatedTxid(_txid)), findsOneWidget);
        expect(find.text(truncatedTxid(_secondTxid)), findsNothing);
        expect(find.textContaining('Do not send again'), findsOneWidget);

        final evidence = ProviderScope.containerOf(
          tester.element(find.byType(MaterialApp)),
          listen: false,
        ).read(pendingActivityEvidenceProvider.notifier);
        evidence.observe(accountUuid: args.proposalAccountUuid, txids: [_txid]);
        await tester.pump();
        await tester.pump();
        expect(find.textContaining('Do not send again'), findsOneWidget);

        evidence.observe(
          accountUuid: args.proposalAccountUuid,
          txids: [_secondTxid],
        );
        await tester.pump();
        await tester.pump();
        expect(find.text('Sent successfully'), findsOneWidget);
        expect(find.text(truncatedTxid(_secondTxid)), findsOneWidget);
        expect(find.textContaining('Do not send again'), findsNothing);
      },
    );
  }

  testWidgets('Ledger TEX partial status keeps the first transaction visible', (
    tester,
  ) async {
    final args = _reviewArgs(address: _texAddress, addressType: 'tex');
    final operationService = _FakeLedgerSignedOperationService()
      ..broadcastTxid = '$_txid,$_secondTxid'
      ..broadcastStatus = 'partial_broadcast'
      ..broadcastMessage =
          'Transaction 2 of 2 was rejected after transaction 1 was accepted';

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        args,
        ledger: LedgerBroadcastArgs(
          reviewArgs: args,
          operationId: 'send:test-account:test-send-flow',
        ),
        isHardware: true,
        ledgerOperationService: operationService,
      ),
    );
    await tester.pump();
    await _flushBroadcast(tester);

    expect(find.text(truncatedTxid(_txid)), findsOneWidget);
    expect(find.text(truncatedTxid(_secondTxid)), findsNothing);
    expect(find.textContaining('Transaction 2 of 2'), findsOneWidget);

    final evidence = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
      listen: false,
    ).read(pendingActivityEvidenceProvider.notifier);
    evidence.observe(accountUuid: args.proposalAccountUuid, txids: [_txid]);
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Transaction 2 of 2'), findsOneWidget);

    evidence.observe(
      accountUuid: args.proposalAccountUuid,
      txids: [_secondTxid],
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('Sent successfully'), findsOneWidget);
    expect(find.text(truncatedTxid(_secondTxid)), findsOneWidget);
    expect(find.textContaining('Transaction 2 of 2'), findsNothing);
  });

  for (final status in ['broadcast_unknown', 'broadcasted_storage_failed']) {
    testWidgets('Ledger $status retains the input lock without re-signing', (
      tester,
    ) async {
      final args = _reviewArgs();
      final operationService = _FakeLedgerSignedOperationService()
        ..broadcastStatus = status
        ..broadcastMessage = 'broadcast outcome requires reconciliation';

      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          args,
          ledger: LedgerBroadcastArgs(
            reviewArgs: args,
            operationId: 'send:test-account:test-send-flow',
          ),
          isHardware: true,
          ledgerOperationService: operationService,
        ),
      );
      await tester.pump();
      await _flushBroadcast(tester);

      expect(operationService.broadcasts, ['send:test-account:test-send-flow']);
      expect(rustApi.storeCalls, isEmpty);
      expect(rustApi.discardCalls, isEmpty);
      expect(rustApi.retainCalls, [(BigInt.one, 'test-send-flow')]);
      expect(find.text('Confirm with Ledger'), findsNothing);
    });
  }

  for (final isRecoveryRetry in [false, true]) {
    testWidgets(
      isRecoveryRetry
          ? 'Keystone params rejection preserves an existing recovery retry'
          : 'Keystone params rejection releases the input lock before broadcast',
      (tester) async {
        final args = _reviewArgs(needsSaplingParams: true);
        late WidgetRef widgetRef;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appBootstrapProvider.overrideWithValue(_bootstrap(true)),
              appSecurityProvider.overrideWith(_FakeAppSecurityNotifier.new),
              syncProvider.overrideWith(_FakeSyncNotifier.new),
            ],
            child: MaterialApp(
              localizationsDelegates: appLocalizationsDelegates,
              home: Consumer(
                builder: (_, ref, _) {
                  widgetRef = ref;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );
        await tester.pump();
        final outcome = await tester.runAsync(
          () => runSendBroadcast(
            ref: widgetRef,
            l10n: testL10n,
            args: args,
            keystone: KeystoneBroadcastArgs(
              reviewArgs: args,
              pcztWithProofs: const [
                [3, 3, 3],
              ],
              pcztWithSignatures: const [
                [9, 9],
              ],
              isRecoveryRetry: isRecoveryRetry,
            ),
            confirmSaplingParamsDownload: () async => false,
          ),
        );

        expect(rustApi.storeCalls, isEmpty);
        expect(
          rustApi.discardCalls,
          isRecoveryRetry ? isEmpty : [(BigInt.one, 'test-send-flow')],
        );
        expect(outcome?.phase, SendBroadcastPhase.failed);
        // A retained recovery retry is the caller's to release on leaving.
        expect(outcome?.proposalConsumed, !isRecoveryRetry);
        expect(outcome?.canRetryBroadcast, isRecoveryRetry);
      },
    );
  }

  testWidgets('proposal cleanup retries a transient Rust unlock failure', (
    tester,
  ) async {
    rustApi.discardFailuresRemaining = 1;

    await tester.runAsync(
      () => discardSendProposal(
        proposalId: BigInt.one,
        sendFlowId: 'test-send-flow',
        logContext: 'SendStatusTest',
        syncNotifier: _FakeSyncNotifier(),
        accountUuid: 'test-account',
      ),
    );

    expect(rustApi.discardCalls, [
      (BigInt.one, 'test-send-flow'),
      (BigInt.one, 'test-send-flow'),
    ]);
  });

  testWidgets('Keystone broadcast_unknown is stored for pending recovery', (
    tester,
  ) async {
    rustApi.storeResult = const StoreAndBroadcastPcztsResult(
      notices: [],
      txids: _txid,
      status: 'broadcast_unknown',
      broadcastedCount: 0,
      totalCount: 1,
      message: 'broadcast outcome requires conservative locking',
    );

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(),
        keystone: KeystoneBroadcastArgs(
          reviewArgs: _reviewArgs(),
          pcztWithProofs: const [
            [3, 3, 3],
          ],
          pcztWithSignatures: const [
            [9, 9],
          ],
        ),
        isHardware: true,
      ),
    );
    await tester.pump();
    await _flushBroadcast(tester);

    expect(rustApi.discardCalls, isEmpty);
    expect(rustApi.retainCalls, isEmpty);
  });

  for (final exit in ['success', 'leave', 'terminal']) {
    testWidgets('Vault recovery retains the signed payment until $exit', (
      tester,
    ) async {
      final payment = _SignedPayment();
      final args = VaultSignedReview(
        _reviewArgs(fundingPool: 'shielded_only'),
        kZcashDefaultNetworkName,
        payment: payment,
      );
      await _setDesktopViewport(tester);
      await tester.pumpWidget(_harness(args, isHardware: true));
      await tester.pump();
      await _flushBroadcast(tester);
      expect(payment.calls, 1);
      expect(payment.cancels, 0);
      expect(find.text('Retry'), findsOneWidget);
      expect(_sendStatusTerminal(tester), isFalse);
      if (exit == 'leave') {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('home-route'), findsOneWidget);
      } else {
        final paths = PathProviderPlatform.instance;
        try {
          PathProviderPlatform.instance = _FailingPathProviderPlatform();
          await tester.ensureVisible(find.text('Retry'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Retry'));
          await _flushBroadcast(tester);
        } finally {
          PathProviderPlatform.instance = paths;
        }
        expect(payment.calls, 1);
        expect(payment.cancels, 0);
        expect(find.text('Retry'), findsOneWidget);
        payment.failure = exit == 'terminal' ? ApiWalletErrorCode.other : null;
        await tester.ensureVisible(find.text('Retry'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Retry'));
        await _flushBroadcast(tester);
        expect(payment.calls, 2);
        expect(find.text('Retry'), findsNothing);
        expect(
          find.text('Sent successfully'),
          exit == 'success' ? findsOneWidget : findsNothing,
        );
      }
      expect(payment.cancels, exit == 'success' ? 0 : 1);
      expect(rustApi.discardCalls, isEmpty);
    });
  }

  for (final addressType in ['tex', 'unified']) {
    testWidgets(
      'Keystone $addressType recovery retries the same signed payload',
      (tester) async {
        rustApi.storeError = const ApiWalletError(
          code: ApiWalletErrorCode.retryAfterRecovery,
          message:
              'Hardware transaction is awaiting mined-state recovery; retry '
              'after sync',
        );
        final args = _reviewArgs(
          addressType: addressType,
          address: addressType == 'tex' ? _texAddress : _address,
        );
        final payload = KeystoneBroadcastArgs(
          reviewArgs: args,
          pcztWithProofs: addressType == 'tex'
              ? const [
                  [3, 3, 3],
                  [4, 4, 4],
                ]
              : const [
                  [3, 3, 3],
                ],
          pcztWithSignatures: addressType == 'tex'
              ? const [
                  [9, 9],
                  [8, 8],
                ]
              : const [
                  [9, 9],
                ],
        );
        await _setDesktopViewport(tester);
        await tester.pumpWidget(
          _harness(args, keystone: payload, isHardware: true),
        );
        await tester.pump();
        await _flushBroadcast(tester);
        expect(find.text('Retry'), findsOneWidget);
        expect(_sendStatusTerminal(tester), isFalse);
        expect(rustApi.discardCalls, isEmpty);
        final firstCall = rustApi.storeCalls.single;

        // A retry can fail locally before Rust owns the new attempt. The
        // original signed batch must remain reachable and reserved.
        final paths = PathProviderPlatform.instance;
        PathProviderPlatform.instance = _FailingPathProviderPlatform();
        await tester.tap(find.text('Retry'));
        await _flushBroadcast(tester);
        PathProviderPlatform.instance = paths;
        expect(find.text('Retry'), findsOneWidget);
        expect(rustApi.storeCalls, hasLength(1));
        expect(rustApi.discardCalls, isEmpty);
        expect(_sendStatusTerminal(tester), isFalse);
        rustApi.storeError = null;
        final gate = Completer<StoreAndBroadcastPcztsResult>();
        rustApi.storeGate = gate;
        final retry = tester
            .widget<AppButton>(
              find.ancestor(
                of: find.text('Retry'),
                matching: find.byType(AppButton),
              ),
            )
            .onPressed!;
        retry();
        retry(); // A second tap cannot dispatch a parallel broadcast.
        await tester.pump();
        await _flushBroadcast(tester);
        expect(rustApi.storeCalls, hasLength(2));
        expect(rustApi.storeCalls.last.$1, firstCall.$1);
        expect(rustApi.storeCalls.last.$2, firstCall.$2);
        expect(rustApi.storeCalls.last.$4, firstCall.$4);
        expect(rustApi.storeCalls.last.$5, firstCall.$5);
        expect(find.text('Retry'), findsNothing);
        expect(_sendStatusTerminal(tester), isFalse);
        gate.complete(
          StoreAndBroadcastPcztsResult(
            notices: const [],
            txids: addressType == 'tex' ? '$_txid,$_secondTxid' : _txid,
            status: 'broadcasted',
            broadcastedCount: payload.pcztWithProofs.length,
            totalCount: payload.pcztWithProofs.length,
          ),
        );
        await _flushBroadcast(tester);
        expect(find.text('Sent successfully'), findsOneWidget);
        expect(_sendStatusTerminal(tester), isTrue);
        expect(rustApi.discardCalls, isEmpty);
      },
    );
  }

  testWidgets('leaving a Keystone retry releases the retained signed batch '
      'once', (tester) async {
    rustApi.storeError = const ApiWalletError(
      code: ApiWalletErrorCode.retryAfterRecovery,
      message: 'Private transparent recovery is catching up; retry after sync',
    );
    final args = _reviewArgs();
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        args,
        keystone: KeystoneBroadcastArgs(
          reviewArgs: args,
          pcztWithProofs: const [
            [3, 3, 3],
          ],
          pcztWithSignatures: const [
            [9, 9],
          ],
        ),
        isHardware: true,
      ),
    );
    await tester.pump();
    await _flushBroadcast(tester);
    // Kept for a retry while the receipt stays open.
    expect(find.text('Retry'), findsOneWidget);
    expect(rustApi.discardCalls, isEmpty);

    // Leaving without retrying hands the inputs back. Rust keeps them locked
    // if a submission had already started.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('home-route'), findsOneWidget);
    expect(rustApi.discardCalls, [(BigInt.one, 'test-send-flow')]);
  });

  testWidgets('Keystone definite rejection surfaces as a send failure', (
    tester,
  ) async {
    rustApi.storeError = Exception(
      'Broadcast rejected: bad-txns-inputs-spent (code 18)',
    );

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(),
        keystone: KeystoneBroadcastArgs(
          reviewArgs: _reviewArgs(),
          pcztWithProofs: const [
            [3, 3, 3],
          ],
          pcztWithSignatures: const [
            [9, 9],
          ],
        ),
        isHardware: true,
      ),
    );
    await tester.pump();
    await _flushBroadcast(tester);

    expect(find.text('Send failed'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    expect(_sendStatusTerminal(tester), isTrue);
    expect(
      find.text('The network rejected this transaction. Try again later.'),
      findsOneWidget,
    );
    expect(rustApi.discardCalls, isEmpty);
    expect(rustApi.retainCalls, isEmpty);
  });

  testWidgets('Keystone storage failure preserves the network warning', (
    tester,
  ) async {
    rustApi.storeResult = const StoreAndBroadcastPcztsResult(
      notices: [],
      txids: _txid,
      status: 'broadcasted_storage_failed',
      broadcastedCount: 1,
      totalCount: 1,
      message:
          'The transaction is on the network, but local storage failed. Do not send again until sync reconciles it.',
    );

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(),
        keystone: KeystoneBroadcastArgs(
          reviewArgs: _reviewArgs(),
          pcztWithProofs: const [
            [3, 3, 3],
          ],
          pcztWithSignatures: const [
            [9, 9],
          ],
        ),
        isHardware: true,
      ),
    );
    await tester.pump();
    await _flushBroadcast(tester);

    expect(find.textContaining('is on the network'), findsOneWidget);
    expect(find.textContaining('Do not send again'), findsOneWidget);
  });

  testWidgets('expired Keystone signing is terminal and does not promise retry', (
    tester,
  ) async {
    rustApi.storeResult = const StoreAndBroadcastPcztsResult(
      notices: [],
      txids: _txid,
      status: 'expired',
      broadcastedCount: 0,
      totalCount: 1,
      message: 'Hardware signing request expired before broadcast',
    );

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(),
        keystone: KeystoneBroadcastArgs(
          reviewArgs: _reviewArgs(),
          pcztWithProofs: const [
            [3, 3, 3],
          ],
          pcztWithSignatures: const [
            [9, 9],
          ],
        ),
        isHardware: true,
      ),
    );
    await tester.pump();
    await _flushBroadcast(tester);

    expect(find.text('Send failed'), findsOneWidget);
    expect(
      find.text(
        'The hardware signing request expired before broadcast. Return to your wallet, wait for sync, then review the payment and try again.',
      ),
      findsOneWidget,
    );
    expect(find.text('Retry'), findsNothing);
    expect(_sendStatusTerminal(tester), isTrue);
    expect(find.textContaining('will retry automatically'), findsNothing);
    expect(find.text('Tx ID'), findsNothing);
    expect(rustApi.discardCalls, isEmpty);
  });
  testWidgets('Keystone signing outlasted by the upgrade shows the hold copy', (
    tester,
  ) async {
    rustApi.storeResult = const StoreAndBroadcastPcztsResult(
      notices: [],
      txids: _txid,
      status: 'expired',
      broadcastedCount: 0,
      totalCount: 1,
      message:
          "Transactions can't be sent this close to the network upgrade. "
          'Try again after it activates.',
    );

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(),
        keystone: KeystoneBroadcastArgs(
          reviewArgs: _reviewArgs(),
          pcztWithProofs: const [
            [3, 3, 3],
          ],
          pcztWithSignatures: const [
            [9, 9],
          ],
        ),
        isHardware: true,
      ),
    );
    await tester.pump();
    await _flushBroadcast(tester);

    expect(find.text('Send failed'), findsOneWidget);
    expect(find.text(networkUpgradeHoldText(testL10n)), findsOneWidget);
    expect(find.textContaining('expired before broadcast'), findsNothing);
  });
}

const _txid =
    'd6e03b5276de779d532791a82a28da7fb6b60524bf5996f4d7629cd794682c01';

const _secondTxid =
    '1c826497dc926d4f6f99bf42506b6f7bda82a282a89127539d77ed6725b30e6d';

const _address =
    'u1tvg4akwn3gk64h6dfe0000000000000000005j3eds7qfhzek6scgcn8fh5';

const _transparentAddress = 't1VmmGiyjVNeCjxDZzg7vZmd99WyzVby9yC';
const _texAddress = 'tex1s2rt77ggv6q989lr49rkgzmh5slsksa9khdgte';

Future<void> _setDesktopViewport(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(1080, 720));
  addTearDown(() async {
    await tester.binding.setSurfaceSize(null);
  });
}

/// Lets the broadcast chain's real-IO futures (wallet DB path, Sapling
/// params status) resolve — they cannot complete inside the FakeAsync test
/// zone on their own. Bounded pumps afterwards because the in-progress
/// loader animation repeats forever (pumpAndSettle would hang).
/// The "safe to leave this receipt" flag the payment-URI drain reads. Taken
/// from the MaterialApp element so it stays readable after the status screen
/// itself is gone.
bool _sendStatusTerminal(WidgetTester tester) {
  return ProviderScope.containerOf(
    tester.element(find.byType(MaterialApp)),
    listen: false,
  ).read(sendStatusTerminalProvider);
}

Future<void> _flushBroadcast(WidgetTester tester) async {
  // Several rounds because the chain interleaves real-IO awaits with
  // fake-zone microtasks that only run during pump.
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
}

void _mockUrlLauncher(WidgetTester tester, List<String> launchedUrls) {
  const channel = MethodChannel('plugins.flutter.io/url_launcher');
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
    call,
  ) async {
    if (call.method == 'launch') {
      launchedUrls.add(
        (call.arguments as Map<Object?, Object?>)['url']! as String,
      );
    }
    return true;
  });
  addTearDown(() {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      null,
    );
  });
}

ExecuteProposalResult _executeResult({
  required String status,
  String? message,
  String? broadcastFailureKind,
}) {
  return ExecuteProposalResult(
    notices: const [],
    txids: _txid,
    status: status,
    broadcastedCount: status == 'broadcasted' ? 1 : 0,
    totalCount: 1,
    message: message,
    broadcastFailureKind: broadcastFailureKind,
  );
}

Widget _harness(
  SendReviewArgs args, {
  KeystoneBroadcastArgs? keystone,
  LedgerBroadcastArgs? ledger,
  bool isHardware = false,
  bool isLedger = false,
  SendStatusBroadcastRunner? broadcastRunner,
  LedgerPaymentSession? session,
  LedgerSignedOperationService? ledgerOperationService,
  Locale? locale,
  String initialLocation = '/send/status',
}) {
  final router = GoRouter(
    initialLocation: initialLocation,
    routes: [
      GoRoute(path: '/home', builder: (_, _) => const Text('home-route')),
      GoRoute(
        path: '/settings',
        builder: (_, _) => const Text('settings-route'),
      ),
      GoRoute(
        path: '/settings/quantum-safe-storage',
        builder: (_, _) => const Text('vault-route'),
      ),
      GoRoute(path: '/send', builder: (_, _) => const Text('send-route')),
      GoRoute(
        path: '/send/status',
        builder: (_, _) => SendStatusScreen(
          args: args,
          keystone: keystone,
          ledger: ledger,
          broadcastRunner: broadcastRunner,
        ),
      ),
    ],
  );

  return ProviderScope(
    overrides: [
      if (session != null)
        ledgerPaymentSessionProvider.overrideWithValue(session),
      appBootstrapProvider.overrideWithValue(
        _bootstrap(
          isHardware,
          isLedger: isLedger,
          vault: args is VaultSignedReview,
        ),
      ),
      zecMarketDataSourceProvider.overrideWithValue(
        const _FakeMarketDataSource(),
      ),
      zecMarketDataCacheProvider.overrideWithValue(FakeZecMarketDataCache()),
      addressBookRepositoryProvider.overrideWithValue(
        _FakeAddressBookRepository(),
      ),
      accountProvider.overrideWith(_FakeAccountNotifier.new),
      appSecurityProvider.overrideWith(_FakeAppSecurityNotifier.new),
      syncProvider.overrideWith(_FakeSyncNotifier.new),
      ledgerTargetPlatformProvider.overrideWithValue(TargetPlatform.macOS),
      if (isLedger) ...[
        bonsaiHardwareEnabledProvider.overrideWithValue(true),
        ledgerMobileBleServiceProvider.overrideWithValue(fixture.FakeBle()),
      ],
      ledgerSignedOperationServiceProvider.overrideWithValue(
        ledgerOperationService ?? _FakeLedgerSignedOperationService(),
      ),
    ],
    child: MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: appSupportedLocales(preview: true),
      locale: locale,
      routerConfig: router,
      builder: (_, child) => AppTheme(data: AppThemeData.light, child: child!),
    ),
  );
}

class _FakeLedgerSignedOperationService
    implements LedgerSignedOperationService {
  final broadcasts = <String>[];
  String broadcastStatus = 'broadcasted';
  String? broadcastMessage;
  String broadcastTxid = _txid;
  Object? broadcastError;

  @override
  Future<String?> checkpoint({
    required String operationId,
    required String accountUuid,
    required LedgerSignedOperationKind kind,
    required List<int> pcztWithProofsBytes,
    required List<int> pcztWithSignaturesBytes,
    String? externalRef,
  }) async => null;

  int readFailures = 0;
  int reads = 0;

  @override
  Future<List<LedgerSignedOperationMetadata>> list() async {
    reads++;
    if (reads <= readFailures) throw StateError('Outbox unavailable');
    return [
      LedgerSignedOperationMetadata(
        operationId: 'send:test-account:test-send-flow',
        accountUuid: 'test-account',
        kind: LedgerSignedOperationKind.send,
        state: 'signed_pending_broadcast',
        txid: broadcastTxid,
      ),
    ];
  }

  @override
  Future<LedgerSignedOperationBroadcastResult> broadcast({
    required String operationId,
    String? spendParamsPath,
    String? outputParamsPath,
  }) async {
    broadcasts.add(operationId);
    if (broadcastError case final error?) throw error;
    return LedgerSignedOperationBroadcastResult(
      operationId: operationId,
      txid: broadcastTxid,
      status: broadcastStatus,
      message: broadcastMessage,
      requiresAck: false,
    );
  }

  @override
  Future<void> acknowledge(String operationId) async {}
}

AppBootstrapState _bootstrap(
  bool isHardware, {
  bool vault = false,
  bool isLedger = false,
}) {
  // These Ledger scenarios sign Bonsai payments, which mainnet disallows.
  final network = isLedger
      ? ZcashNetwork.regtest.name
      : kZcashDefaultNetworkName;
  return AppBootstrapState(
    initialLocation: '/send/status',
    initialAccountState: AccountState(
      accounts: [
        AccountInfo(
          uuid: 'test-account',
          name: 'Account 1',
          order: 0,
          isHardware: isHardware,
          hardwareSignerKind: vault
              ? HardwareSignerKind.vault
              : isLedger
              ? HardwareSignerKind.ledger
              : null,
          zip32AccountIndex: vault ? 0 : (isLedger ? 3 : null),
          ledgerDeviceId: isLedger ? fixture.device.id : null,
        ),
      ],
      activeAccountUuid: 'test-account',
      activeAddress: 'u1activeaddress',
    ),
    initialSyncSnapshot: AppSyncSnapshot.empty,
    network: network,
    rpcEndpointConfig: _fixedRpcEndpoint(network),
    themeMode: ThemeMode.system,
    privacyModeEnabled: false,
    isPasswordConfigured: true,
    isUnlocked: true,
    passwordRotationRecoveryFailed: false,
  );
}

SendReviewArgs _reviewArgs({
  String? fundingPool,
  String address = _address,
  String addressType = 'unified',
  bool requiresTransparentInputs = false,
  String? memo,
  bool needsSaplingParams = false,
  SendFlowKind flowKind = SendFlowKind.send,
}) {
  return SendReviewArgs(
    proposalId: BigInt.one,
    sendFlowId: 'test-send-flow',
    fundingPool: fundingPool,
    proposalAccountUuid: 'test-account',
    address: address,
    addressType: addressType,
    requiresTransparentInputs: requiresTransparentInputs,
    texAddress: requiresTransparentInputs ? _texAddress : null,
    amountZatoshi: BigInt.from(1512000000),
    feeZatoshi: BigInt.from(12000),
    needsSaplingParams: needsSaplingParams,
    memo: memo,
    flowKind: flowKind,
  );
}

AppSidebarItem _sidebarItem(WidgetTester tester, String label) {
  return tester.widget<AppSidebarItem>(
    find.ancestor(of: find.text(label), matching: find.byType(AppSidebarItem)),
  );
}

class _FakeMarketDataSource implements ZecMarketDataSource {
  const _FakeMarketDataSource();

  @override
  Future<ZecMarketData?> fetchMarketData() async {
    return const ZecMarketData(usdPrice: 70);
  }
}

class _FakePathProviderPlatform extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  _FakePathProviderPlatform(this.root);

  final String root;

  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _FailingPathProviderPlatform extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  @override
  Future<String?> getApplicationSupportPath() async =>
      throw Exception('temporary support directory unavailable');
}

class _FakeAddressBookRepository implements AddressBookRepository {
  @override
  Future<List<AddressBookContact>> loadContacts() async => const [];

  @override
  Future<void> saveContacts(List<AddressBookContact> contacts) async {}
}

class _FakeAppSecurityNotifier extends AppSecurityNotifier {
  @override
  String requireSessionPasswordForNativeSecretUse() => 'test-password';
}

class _FakeAccountNotifier extends AccountNotifier {
  @override
  Future<Uint8List?> getMnemonicBytesForAccount(String uuid) async {
    if (uuid != 'test-account') return null;
    // The production send path zeroizes this buffer after handing it to Rust,
    // so each request needs a fresh mutable list.
    return Uint8List.fromList(const [1, 2, 3]);
  }
}

class _FakeSyncNotifier extends SyncNotifier {
  void reportPayment(BigInt height) {
    state = AsyncData(
      state.requireValue.copyWith(
        recentTransactions: [
          TransactionInfo(
            txidHex: _txid,
            minedHeight: height,
            expiredUnmined: false,
            accountBalanceDelta: 0,
            fee: BigInt.zero,
            feeState: TransactionFeeState.known,
            blockTime: BigInt.zero,
            isTransparent: true,
            txKind: 'sent',
            displayAmount: BigInt.one,
            displayPool: 'transparent',
            createdTime: BigInt.zero,
            detailsComplete: true,
            provisional: false,
            amountIncludesFee: false,
          ),
        ],
      ),
    );
  }

  @override
  Future<SyncState> build() async => SyncState(
    accountUuid: 'test-account',
    hasAccountScopedData: true,
    spendableBalance: BigInt.from(500000000),
    totalBalance: BigInt.from(500000000),
  );

  @override
  Future<void> refreshAfterSend() async {}

  @override
  Future<void> refreshAfterProposalRelease(String accountUuid) async {}

  @override
  Future<void> restartSync() async {}
}

class _RustApiFake implements RustLibApi {
  final discardCalls = <(BigInt, String)>[];
  final retainCalls = <(BigInt, String)>[];
  final storeCalls =
      <(List<List<int>>, List<List<int>>, String?, BigInt, String)>[];
  Object? storeError;
  Completer<StoreAndBroadcastPcztsResult>? storeGate;
  ExecuteProposalResult? executeResult;
  Object? executeError;
  StoreAndBroadcastPcztsResult? storeResult;
  int discardFailuresRemaining = 0;

  /// Holds `discardProposal` open so a test can read the terminal flag while
  /// the release is still in flight.
  Completer<void>? discardGate;
  int macosExecuteCalls = 0;
  int mnemonicExecuteCalls = 0;

  /// The steps of a Ledger Bonsai payment, which makes the proposal one.
  bool usedBluetooth = false;
  int ledgerExecutions = 0;
  StreamController<LedgerBonsaiPaymentEvent>? ledgerBonsaiPayment;
  String unifiedAddress = 'u1ownaccountaddressnotmatchingrecipient';
  String transparentAddress = 't1ownaccountaddressnotmatchingrecipient';

  void reset() {
    discardCalls.clear();
    retainCalls.clear();
    storeCalls.clear();
    storeError = null;
    storeGate = null;
    executeResult = null;
    executeError = null;
    storeResult = null;
    discardFailuresRemaining = 0;
    discardGate = null;
    macosExecuteCalls = 0;
    mnemonicExecuteCalls = 0;
    usedBluetooth = false;
    ledgerExecutions = 0;
    ledgerBonsaiPayment = null;
    unifiedAddress = 'u1ownaccountaddressnotmatchingrecipient';
    transparentAddress = 't1ownaccountaddressnotmatchingrecipient';
  }

  Future<ExecuteProposalResult> _execute() async {
    final error = executeError;
    if (error != null) throw error;
    return executeResult!;
  }

  @override
  Future<ExecuteProposalResult> crateApiSyncBonsaiKeystoneFinish({
    required String dbPath,
    required String lightwalletdUrl,
    required BigInt proposalId,
    required String sendFlowId,
    required List<int> signedPczt,
    Uint8List? paymentPczt,
  }) => _execute();

  @override
  bool crateApiSyncBonsaiHardwareEnabled() => ledgerBonsaiPayment != null;

  @override
  bool crateApiLedgerLedgerBonsaiOwnsProposal({
    required BigInt proposalId,
    required String sendFlowId,
  }) => ledgerBonsaiPayment != null;

  @override
  Future<LedgerDeviceApp> crateApiLedgerLedgerDeviceApp() async =>
      const LedgerDeviceApp(appName: 'Zcash', appVersion: '3.12.0');

  @override
  Stream<LedgerBonsaiPaymentEvent>
  crateApiLedgerLedgerMobileBonsaiExecuteProposal({
    required FutureOr<Uint8List> Function(LedgerApduCommand) exchange,
    required String dbPath,
    required String network,
    required String lightwalletdUrl,
    required BigInt proposalId,
    required String sendFlowId,
    required String appVersion,
  }) {
    usedBluetooth = true;
    ledgerExecutions++;
    return ledgerBonsaiPayment!.stream;
  }

  @override
  Stream<LedgerBonsaiPaymentEvent> crateApiLedgerLedgerBonsaiExecuteProposal({
    required String dbPath,
    required String network,
    required String lightwalletdUrl,
    required BigInt proposalId,
    required String sendFlowId,
    required String appVersion,
  }) {
    ledgerExecutions++;
    return ledgerBonsaiPayment!.stream;
  }

  @override
  Future<void> crateApiSyncDiscardProposal({
    required BigInt proposalId,
    required String sendFlowId,
  }) async {
    discardCalls.add((proposalId, sendFlowId));
    final gate = discardGate;
    if (gate != null) await gate.future;
    if (discardFailuresRemaining > 0) {
      discardFailuresRemaining--;
      throw Exception('transient wallet DB unlock failure');
    }
  }

  @override
  Future<void> crateApiSyncRetainProposalLockUntilExpiry({
    required BigInt proposalId,
    required String sendFlowId,
  }) async {
    retainCalls.add((proposalId, sendFlowId));
  }

  @override
  Future<ExecuteProposalResult> crateApiSyncExecuteProposal({
    required String dbPath,
    required String lightwalletdUrl,
    required BigInt proposalId,
    required String sendFlowId,
    required List<int> mnemonicBytes,
    String? spendParamsPath,
    String? outputParamsPath,
  }) {
    mnemonicExecuteCalls++;
    return _execute();
  }

  @override
  Future<ExecuteProposalResult>
  crateApiSyncExecuteProposalWithMacosStoredMnemonic({
    required String dbPath,
    required String lightwalletdUrl,
    required BigInt proposalId,
    required String sendFlowId,
    required String password,
    String? spendParamsPath,
    String? outputParamsPath,
  }) {
    macosExecuteCalls++;
    return _execute();
  }

  @override
  Future<StoreAndBroadcastPcztsResult>
  crateApiSyncStoreAndBroadcastPcztsWithKeystoneSignaturesForProposal({
    required String dbPath,
    required String lightwalletdUrl,
    required String network,
    required BigInt proposalId,
    required String sendFlowId,
    required List<Uint8List> pcztWithProofs,
    required List<Uint8List> signatureBlobs,
    String? spendParamsPath,
    String? outputParamsPath,
  }) async {
    storeCalls.add((
      pcztWithProofs.map((bytes) => bytes.toList()).toList(),
      signatureBlobs.map((bytes) => bytes.toList()).toList(),
      spendParamsPath,
      proposalId,
      sendFlowId,
    ));
    if (storeError case final error?) throw error;
    if (storeGate case final gate?) return gate.future;
    return storeResult!;
  }

  @override
  Future<StoreAndBroadcastPcztsResult>
  crateApiSyncStoreAndBroadcastSignedPcztsForProposal({
    required String dbPath,
    required String lightwalletdUrl,
    required String network,
    required BigInt proposalId,
    required String sendFlowId,
    required List<Uint8List> pcztWithProofs,
    required List<Uint8List> pcztWithSignatures,
    String? spendParamsPath,
    String? outputParamsPath,
  }) async {
    storeCalls.add((
      pcztWithProofs.map((bytes) => bytes.toList()).toList(),
      pcztWithSignatures.map((bytes) => bytes.toList()).toList(),
      spendParamsPath,
      proposalId,
      sendFlowId,
    ));
    if (storeError case final error?) throw error;
    if (storeGate case final gate?) return gate.future;
    return storeResult!;
  }

  @override
  Future<List<String>> crateApiWalletGetReceiveAddressAliases({
    required String dbPath,
    required String network,
    required String accountUuid,
  }) async => [
    await crateApiWalletGetUnifiedAddress(
      dbPath: dbPath,
      network: network,
      accountUuid: accountUuid,
    ),
  ];

  @override
  Future<String> crateApiWalletGetUnifiedAddress({
    required String dbPath,
    required String network,
    String? accountUuid,
  }) async {
    return unifiedAddress;
  }

  @override
  Future<String> crateApiWalletGetTransparentReceiveAddress({
    required String dbPath,
    required String network,
    String? accountUuid,
  }) async {
    return transparentAddress;
  }

  @override
  Future<List<String>> crateApiWalletGetRecentTransparentReceiveAddresses({
    required String dbPath,
    required String network,
    String? accountUuid,
    required int limit,
  }) async {
    return [transparentAddress];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

// Signing/broadcast fixtures exercise one fixed server; endpoint selection is
// covered separately and must not replace the intended mocked Rust boundary.
RpcEndpointConfig _fixedRpcEndpoint(String networkName) {
  final endpoint = defaultRpcEndpointConfig(networkName);
  return endpoint.network == ZcashNetwork.mainnet
      ? endpoint.copyWith(presetId: kManualUsRpcEndpointPresetId)
      : endpoint;
}

class _SignedPayment implements VaultPayment {
  StoreAndBroadcastPcztsResult result = const StoreAndBroadcastPcztsResult(
    notices: [],
    txids: _txid,
    status: 'broadcasted',
    broadcastedCount: 1,
    totalCount: 1,
  );
  int calls = 0;
  int cancels = 0;
  ApiWalletErrorCode? failure = ApiWalletErrorCode.retryAfterRecovery;

  @override
  Future<StoreAndBroadcastPcztsResult> broadcast({
    required String lightwalletdUrl,
    String? spendParamsPath,
    String? outputParamsPath,
  }) async {
    calls++;
    if (failure case final code?) {
      throw ApiWalletError(code: code, message: 'retry after sync');
    }
    return result;
  }

  @override
  Future<void> cancel() async {
    cancels++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

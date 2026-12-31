// path_provider / plugin platform fakes back the Keystone PCZT preparation
// flow (wallet DB path + Sapling params status).
// ignore_for_file: depend_on_referenced_packages

import '../../support/test_l10n.dart';
import 'dart:async';
import '../../figma_compare/figma_compare_font_loader.dart';
import '../../support/vault_ui_capture.dart';
import 'package:zcash_wallet/src/features/quantum_safe/quantum_safe_hardware.dart';
import 'package:zcash_wallet/src/features/quantum_safe/quantum_safe_navigation.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_vault_flow.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_vault_screens.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_failure_guidance.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_mobile_ble_service.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_connection_service.dart';
import 'dart:io';

import 'package:zcash_wallet/src/features/ledger/services/ledger_signing_progress.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:zcash_wallet/app.dart'
    show buildDesktopSendPage, buildDesktopSendReviewPage;
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/formatting/address_display.dart';
import 'package:zcash_wallet/src/core/navigation/external_action_guard_provider.dart';
import 'package:zcash_wallet/src/core/navigation/windows_update_prompt_policy.dart';
import 'package:zcash_wallet/src/core/layout/app_desktop_shell.dart';
import 'package:zcash_wallet/src/core/layout/app_main_sidebar.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_pane_modal_overlay.dart';
import 'package:zcash_wallet/src/core/widgets/app_profile_picture.dart';
import 'package:zcash_wallet/src/core/widgets/review_info_row.dart';
import 'package:zcash_wallet/src/core/zcash/network_upgrade_hold.dart';
import 'package:zcash_wallet/src/features/address_book/models/address_book_contact.dart';
import 'package:zcash_wallet/src/features/address_book/providers/address_book_provider.dart';
import 'package:zcash_wallet/src/features/airgapped_signing/widgets/airgapped_signing_modal.dart';
import 'package:zcash_wallet/src/features/migration/providers/ironwood_migration_coordinator_provider.dart';
import 'package:zcash_wallet/src/features/ledger/ledger_capability.dart';
import 'package:zcash_wallet/src/features/send/screens/keystone_send_scan_screen.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_signing_service.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_signed_operation_service.dart';
import 'package:zcash_wallet/src/features/ledger/widgets/ledger_signing_modal.dart';
import 'package:zcash_wallet/src/features/ledger/widgets/ledger_procedure.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_device_selection.dart';
import 'package:zcash_wallet/src/features/send/models/send_funding.dart';
import 'package:zcash_wallet/src/features/send/screens/send_review_screen.dart';
import 'package:zcash_wallet/src/features/send/screens/send_status_screen.dart';
import 'package:zcash_wallet/src/rust/wallet/vault/qr_transport.dart'
    show VaultRequestQrProfile;
import 'package:zcash_wallet/src/rust/api/vault_send.dart' show VaultPayment;
import 'package:zcash_wallet/src/features/send/widgets/vault_sign_dialog.dart';
import 'package:zcash_wallet/src/features/send/services/send_flow.dart'
    show
        ConsolidationReviewResult,
        LedgerReviewReturn,
        ledgerPaymentSessionProvider,
        SendBroadcastOutcome,
        SendBroadcastPhase,
        resolveSendReviewRoutePayload,
        sendReviewRouteLocation,
        resolveSendStatusRoutePayload,
        SendFlowKind,
        VaultSignedReview,
        SendStatusRoutePayloadObserver,
        sendStatusRoutePayloadProvider;
import 'package:zcash_wallet/src/features/send/widgets/send_review_content_view.dart';
import 'package:zcash_wallet/src/features/send/widgets/sapling_params_prompt.dart';
import 'package:zcash_wallet/src/features/send/widgets/verify_address_modal.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/privacy_mode_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';
import 'package:zcash_wallet/src/providers/zec_price_change_provider.dart';
import 'package:zcash_wallet/src/rust/api/keystone.dart'
    show KeystoneActionSig, KeystoneMsgSig, KeystoneSigResult;
import 'package:zcash_wallet/src/rust/api/sync.dart'
    show
        ApiSignerLimit,
        ApiWalletError,
        ApiWalletErrorCode,
        ConsolidationBatchProposalResult,
        KeystoneBatchPczt,
        ProposalResult,
        StoreAndBroadcastPcztsResult,
        TexPcztPairResult;
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/rust/wallet/keystone.dart'
    show ZcashBatchMessageInput;
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../fakes/fake_zec_market_data_cache.dart';

void main() {
  final rustApi = _RustApiFake();

  setUpAll(() {
    RustLib.initMock(api: rustApi);
  });

  tearDownAll(RustLib.dispose);

  setUp(() async {
    rustApi.reset();
    FlutterSecureStorage.setMockInitialValues({});
    // Real-IO fakes for the Keystone PCZT preparation flow. Created here
    // because file system futures cannot complete inside the FakeAsync test
    // body.
    final tempDir = await Directory.systemTemp.createTemp('send_review_test');
    addTearDown(() async {
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    });
    PathProviderPlatform.instance = _FakePathProviderPlatform(tempDir.path);
  });

  testWidgets(
    'Testnet Vault registers recovery before preparing the shielded request',
    (tester) async {
      await _setDesktopViewport(tester);
      final args = _reviewArgs(addressType: 'unified');
      await tester.pumpWidget(
        _harness(
          args,
          bootstrap: _bootstrap(
            network: 'test',
            isHardware: true,
            hardwareSignerKind: HardwareSignerKind.vault,
            zip32AccountIndex: 0,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm with Vault'));
      await _flushRealAsync(tester);
      expect(find.byType(VaultSigningPage), findsOneWidget);
      expect(rustApi.recoveryAtPreparation, (args.proposalId, args.sendFlowId));
      expect(rustApi.vaultEndpoints.single.$1, 'test');
      expect(find.textContaining('3.5'), findsNothing);
    },
  );

  testWidgets(
    'Vault retries automatic selection before opening a signing request',
    (tester) async {
      await _setDesktopViewport(tester);
      final endpoint = _RecoveringEndpoint();
      await tester.pumpWidget(
        _harness(
          _reviewArgs(addressType: 'unified'),
          bootstrap: _bootstrap(
            isHardware: true,
            hardwareSignerKind: HardwareSignerKind.vault,
            zip32AccountIndex: 0,
          ),
          endpoint: endpoint,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm with Vault'));
      await _flushRealAsync(tester);
      expect(rustApi.vaultEndpoints, isEmpty);
      expect(endpoint.attempts, 1);
      await tester.tap(find.text('Try again'));
      await _flushRealAsync(tester);
      expect(endpoint.attempts, 2);
      expect(rustApi.vaultEndpoints, [
        ('main', 'https://fallback.example:443'),
      ]);
      // The fake then stops inside Rust with a non-retryable failure.
      expect(find.text('Try again'), findsNothing);
    },
  );

  for (final type in ['unified', 'tex']) {
    testWidgets('Vault $type preparation uses active fallback', (tester) async {
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(addressType: type),
          bootstrap: _bootstrap(
            isHardware: true,
            hardwareSignerKind: HardwareSignerKind.vault,
            zip32AccountIndex: 0,
          ),
          useFallback: true,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm with Vault'));
      await _flushRealAsync(tester);
      expect(rustApi.vaultEndpoints, [
        ('main', 'https://fallback.example:443'),
      ]);
    });

    testWidgets('Ledger $type PCZT uses active fallback', (tester) async {
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(addressType: type),
          bootstrap: _bootstrap(
            isHardware: true,
            hardwareSignerKind: HardwareSignerKind.ledger,
          ),
          ledgerSigner: (_) async => [9, 1],
          useFallback: true,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm with Ledger'));
      await _flushRealAsync(tester);
      expect(rustApi.pcztUrls, ['https://fallback.example:443']);
      expect(rustApi.createPcztCalls, 1);
    });
  }

  testWidgets(
    'proposal signer limit follows privacy changes in a recovery toast',
    (tester) async {
      rustApi.ledgerBonsaiCoins = 1;
      rustApi.proposalError = ApiWalletError(
        code: ApiWalletErrorCode.quantumSafeSignerLimit,
        message: 'Ledger signing limit',
        signerLimit: ApiSignerLimit(
          device: 'Ledger',
          coins: 8,
          needed: 9,
          sendableZatoshi: BigInt.from(79578000),
        ),
      );
      final extras = <Object?>[];
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(addressType: 'unified'),
          bootstrap: _bootstrap(
            isHardware: true,
            hardwareSignerKind: HardwareSignerKind.ledger,
          ),
          statusExtras: extras,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm with Ledger'));
      await tester.pumpAndSettle();
      final first = extras.last as SendReviewArgs;
      rustApi.discardCalls.add((first.proposalId, first.sendFlowId));
      tester
          .element(find.text('status-route'))
          .pop(LedgerReviewReturn.cancelled);
      await _flushRealAsync(tester);
      await tester.pumpAndSettle();
      final privacy = ProviderScope.containerOf(
        tester.element(find.byType(SendReviewScreen)),
      ).read(privacyModeProvider.notifier);
      expect(find.textContaining('0.79578'), findsOneWidget);
      await privacy.set(true);
      await tester.pump();
      expect(find.textContaining('0.79578'), findsNothing);
      expect(find.bySemanticsLabel(RegExp(r'0\.79578')), findsNothing);
      expect(find.textContaining('•••••• ZEC now.'), findsOneWidget);
    },
  );

  testWidgets(
    'Ledger PQ cancellation replaces the released proposal before retry',
    (tester) async {
      rustApi.ledgerBonsaiCoins = 1;
      final extras = <Object?>[];
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(addressType: 'unified'),
          bootstrap: _bootstrap(
            isHardware: true,
            hardwareSignerKind: HardwareSignerKind.ledger,
          ),
          statusExtras: extras,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm with Ledger'));
      await tester.pumpAndSettle();
      final first = extras.last as SendReviewArgs;
      rustApi.discardCalls.add((first.proposalId, first.sendFlowId));
      tester
          .element(find.text('status-route'))
          .pop(LedgerReviewReturn.cancelled);
      await _flushRealAsync(tester);
      await tester.pumpAndSettle();
      expect(rustApi.discardCalls, hasLength(1));
      expect(rustApi.proposedAccounts, hasLength(1));
      await tester.tap(find.text('Confirm with Ledger'));
      await tester.pumpAndSettle();
      final next = extras.last as SendReviewArgs;
      expect(next.proposalId, BigInt.two);
      expect(next.sendFlowId, first.sendFlowId);
      expect(next.amountZatoshi, first.amountZatoshi);
      expect(next.feeZatoshi, BigInt.from(20000));
    },
  );

  testWidgets('a Ledger Bonsai review says how long the Ledger signs', (
    tester,
  ) async {
    rustApi.ledgerBonsaiCoins = 6;

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified'),
        bootstrap: _bootstrap(
          isHardware: true,
          hardwareSignerKind: HardwareSignerKind.ledger,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Signing time'), findsOneWidget);
    expect(find.text('About 66 s'), findsOneWidget);
  });

  testWidgets('a whitespace-only memo keeps its Message row, with a '
      'placeholder', (tester) async {
    // An edited ZIP-321 request can carry a memo made only of whitespace, and
    // the proposal sends it verbatim — so the review must not drop the row.
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(_reviewArgs(addressType: 'unified', memo: '   ')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Message'), findsOneWidget);
    expect(find.text('Whitespace only'), findsOneWidget);
  });

  testWidgets('renders the address-variant review layout', (tester) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(_reviewArgs(addressType: 'unified', memo: _longMemo)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Review send'), findsOneWidget);
    expect(find.text('Amount'), findsOneWidget);
    expect(find.text('15.12 ZEC'), findsOneWidget);
    expect(find.text(r'$1.06K'), findsOneWidget);
    expect(find.text('To'), findsOneWidget);
    expect(find.text(truncatedAddress(_longAddress)), findsOneWidget);
    expect(find.text('Shielded'), findsOneWidget);
    expect(find.text('Show full address'), findsOneWidget);
    expect(find.text('Message'), findsOneWidget);
    expect(find.text(_longMemo), findsOneWidget);
    expect(find.text('Tx fee'), findsOneWidget);
    expect(find.text('0.00012 ZEC'), findsOneWidget);
    expect(find.text('Confirm & send'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
  });

  // The three-line args -> view threading at send_review_screen.dart:402-405.
  // Without a screen-level test, dropping `requestedByLabel` or the
  // `requestedAmountText` ternary leaves every unit, widget and regtest suite
  // green while desktop payers lose the consent information the card promised.
  testWidgets('renders a labelled request whose amount was edited', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(
          addressType: 'unified',
          isPaymentRequest: true,
          requestedBy: 'Acme coffee',
          requestedAmountZatoshi: BigInt.from(2000000000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Review Payment'), findsOneWidget);
    expect(find.text('Review send'), findsNothing);
    expect(
      find.byKey(const ValueKey('send_review_requested_by')),
      findsOneWidget,
    );
    expect(find.text('Requested by'), findsOneWidget);
    expect(
      find.text('Acme coffee'),
      findsNothing,
      reason: "the link's own label never reaches the review",
    );
    expect(
      find.byKey(const ValueKey('send_review_requested_amount')),
      findsOneWidget,
    );
    expect(find.text('Requested 20.00 ZEC'), findsOneWidget);
    expect(
      find.text('15.12 ZEC'),
      findsOneWidget,
      reason: 'the edited amount is still what is being sent',
    );
  });

  testWidgets('a request paid at the amount it asked for states it once', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(
          addressType: 'unified',
          isPaymentRequest: true,
          requestedBy: 'Acme coffee',
          requestedAmountZatoshi: BigInt.from(1512000000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Review Payment'), findsOneWidget);
    expect(find.text('Acme coffee'), findsNothing);
    expect(
      find.byKey(const ValueKey('send_review_requested_amount')),
      findsNothing,
      reason: 'nothing differs, so there is nothing to restate',
    );
  });

  // A labelled request paying someone the wallet already knows: the contact
  // heads the row and the link's own name is nowhere on the screen.
  testWidgets('a labelled request keeps the contact as the recipient', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(
          addressType: 'unified',
          isPaymentRequest: true,
          requestedBy: 'Coinbase Support',
        ),
        addressBookRepository: _FakeAddressBookRepository([
          _contact(
            id: 'coffee',
            label: 'Blue Door Coffee',
            address: _longAddress,
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    final row = tester.widget<ReviewInfoRow>(
      find.byKey(const ValueKey('send_review_requested_by')),
    );
    expect(row.label, 'Requested by');
    expect(row.value, 'Blue Door Coffee');
    expect(
      find.descendant(
        of: find.byType(SendReviewContentView),
        matching: find.byType(AppProfilePicture),
      ),
      findsOneWidget,
    );
    expect(find.text('Coinbase Support'), findsNothing);
    expect(find.text('Label from link'), findsNothing);
  });

  testWidgets(
    'consolidation review re-proposes via proposeConsolidationBatch on hardware cancel',
    (tester) async {
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(
            addressType: 'unified',
            flowKind: SendFlowKind.consolidation,
            amountZatoshi: BigInt.from(1520000),
            consolidationTargetNotesMax: 29,
            consolidationPriorPendingOutputsCount: 1,
          ),
          bootstrap: _bootstrap(
            isHardware: true,
            hardwareSignerKind: HardwareSignerKind.keystone,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Consolidate notes'), findsOneWidget);
      expect(find.text('Your own wallet'), findsOneWidget);
      expect(find.text('Show full address'), findsNothing);

      await tester.tap(find.text('Confirm with Keystone'));
      await _flushRealAsync(tester);
      expect(find.byType(AirgappedSigningModal), findsOneWidget);

      await tester.tap(
        find.descendant(
          of: find.byType(AirgappedSigningModal),
          matching: find.text('Cancel'),
        ),
      );
      await _flushRealAsync(tester);
      await tester.pumpAndSettle();

      expect(find.byType(AirgappedSigningModal), findsNothing);
      expect(rustApi.discardCalls, [(BigInt.one, 'test-send-flow')]);
      expect(rustApi.proposedAccounts, isEmpty);
      expect(rustApi.proposedConsolidationCalls, [('test-account', 1, 29)]);

      await tester.tap(find.text('Confirm with Keystone'));
      await _flushRealAsync(tester);
      expect(rustApi.createdProposalIds, [BigInt.one, BigInt.from(99)]);
    },
  );

  testWidgets('donation review links back to Support Vizor', (tester) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified', flowKind: SendFlowKind.donation),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Review Amount'), findsOneWidget);
    expect(find.text('Support Vizor'), findsOneWidget);
    expect(find.text('Send'), findsNothing);
    expect(find.text('Donation'), findsNothing);
    expect(_sidebarItem(tester, 'Home').active, isFalse);
    expect(_sidebarItem(tester, 'Settings').active, isFalse);

    await tester.tap(find.text('Support Vizor'));
    await tester.pumpAndSettle();

    expect(find.text('donation-route'), findsOneWidget);
    expect(rustApi.discardCalls, [(BigInt.one, 'test-send-flow')]);
  });

  testWidgets('renders the contact variant for an address-book match', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified'),
        addressBookRepository: _FakeAddressBookRepository([
          _contact(id: 'mike', label: 'Mike', address: _longAddress),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Mike'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(SendReviewContentView),
        matching: find.byType(AppProfilePicture),
      ),
      findsOneWidget,
    );
    expect(find.text(truncatedAddress(_longAddress)), findsOneWidget);
    expect(find.text('Shielded'), findsNothing);
    expect(find.text('Show full address'), findsOneWidget);
  });

  testWidgets('message expand toggles between truncated and full memo', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(_reviewArgs(addressType: 'sapling', memo: _veryLongMemo)),
    );
    await tester.pumpAndSettle();

    final collapsedMemo = tester.widget<Text>(find.text(_veryLongMemo));
    expect(collapsedMemo.maxLines, 1);
    expect(find.text('Collapse'), findsNothing);

    await tester.tap(find.text(_veryLongMemo));
    await tester.pumpAndSettle();

    expect(find.text('Collapse'), findsOneWidget);
    final expandedMemo = tester.widget<Text>(find.text(_veryLongMemo));
    expect(expandedMemo.maxLines, isNull);

    await tester.tap(find.text('Collapse'));
    await tester.pumpAndSettle();

    expect(find.text('Collapse'), findsNothing);
    expect(tester.widget<Text>(find.text(_veryLongMemo)).maxLines, 1);
  });

  testWidgets('confirm pushes the status route without discarding', (
    tester,
  ) async {
    final statusExtras = <Object?>[];

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(_reviewArgs(addressType: 'unified'), statusExtras: statusExtras),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Confirm & send'));
    await tester.pumpAndSettle();

    expect(find.text('status-route'), findsOneWidget);
    expect(statusExtras.single, isA<SendReviewArgs>());
    expect(rustApi.discardCalls, isEmpty);
  });

  testWidgets(
    'sidebar account switch during Keystone cancellation leaves review',
    (tester) async {
      final released = Completer<void>();
      rustApi.discardCompleter = released;
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(addressType: 'unified'),
          bootstrap: _bootstrap(isHardware: true, secondAccount: true),
        ),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(SendReviewScreen)),
      );
      await tester.tap(find.text('Confirm with Keystone'));
      await _flushRealAsync(tester);
      await tester.tap(
        find.descendant(
          of: find.byType(AirgappedSigningModal),
          matching: find.text('Cancel'),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('sidebar_accounts_button')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('sidebar_account_popover_row_account-b')),
      );
      await _flushRealAsync(tester);
      await tester.pumpAndSettle();
      expect(
        container.read(accountProvider).value?.activeAccountUuid,
        'account-b',
      );
      expect(find.text('home-route'), findsOneWidget);
      expect(find.byType(SendReviewScreen), findsNothing);
      released.complete();
      await _flushRealAsync(tester);
      await tester.pumpAndSettle();
      expect(find.text('home-route'), findsOneWidget);
      expect(find.byType(SendReviewScreen), findsNothing);
      expect(rustApi.discardCalls, [(BigInt.one, 'test-send-flow')]);
      expect(rustApi.proposedAccounts, isEmpty);
    },
  );

  for (final refreshFailure in [false, true]) {
    testWidgets('Back retries failed review cancellation and awaits cleanup '
        '(refreshFailure=$refreshFailure)', (tester) async {
      final syncNotifier = _FakeSyncNotifier();
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(addressType: 'unified'),
          syncNotifier: syncNotifier,
          initialLocation: '/send',
        ),
      );
      await tester.pumpAndSettle();
      GoRouter.of(tester.element(find.text('send-route'))).push('/send/review');
      await tester.pumpAndSettle();
      if (refreshFailure) {
        syncNotifier.refreshError = StateError('balance unavailable');
      } else {
        rustApi.discardError = StateError('database busy');
      }
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(find.text('Review send'), findsOneWidget);
      expect(find.text('send-route'), findsNothing);
      final discardsBeforeRetry = rustApi.discardCalls.length;
      final refreshesBeforeRetry = syncNotifier.refreshedAccounts.length;
      expect(discardsBeforeRetry, refreshFailure ? 1 : 3);

      final released = Completer<void>();
      final refreshed = Completer<void>();
      rustApi.discardCompleter = released;
      rustApi.discardError = null;
      syncNotifier.refreshCompleter = refreshed;
      syncNotifier.refreshError = null;
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(rustApi.discardCalls, hasLength(discardsBeforeRetry + 1));
      expect(find.text('Review send'), findsOneWidget);
      expect(find.text('send-route'), findsNothing);
      expect(syncNotifier.refreshedAccounts, hasLength(refreshesBeforeRetry));

      released.complete();
      await tester.pumpAndSettle();
      expect(
        syncNotifier.refreshedAccounts,
        hasLength(refreshesBeforeRetry + 1),
      );
      expect(find.text('send-route'), findsNothing);
      expect(
        tester
            .widget<SendReviewContentView>(find.byType(SendReviewContentView))
            .onConfirm,
        isNull,
      );

      refreshed.complete();
      await tester.pumpAndSettle();
      expect(find.text('send-route'), findsOneWidget);
      expect(rustApi.discardCalls, hasLength(discardsBeforeRetry + 1));
      expect(rustApi.proposedAccounts, isEmpty);
    });
  }

  testWidgets('Keystone cancellation closes the stale Sapling params prompt', (
    tester,
  ) async {
    final released = Completer<void>();
    rustApi.discardCompleter = released;
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified', needsSaplingParams: true),
        bootstrap: _bootstrap(isHardware: true),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm with Keystone'));
    await _flushRealAsync(tester);
    final prompt = tester.widget<SaplingParamsPrompt>(
      find.byType(SaplingParamsPrompt),
    );

    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byType(SaplingParamsPrompt), findsNothing);
    expect(rustApi.discardCalls, [(BigInt.one, 'test-send-flow')]);
    expect(rustApi.proposedAccounts, isEmpty);
    expect(find.text('Cancelling…'), findsWidgets);

    released.complete();
    await _flushRealAsync(tester);
    await tester.pumpAndSettle();
    expect(rustApi.proposedAccounts, ['test-account']);
    expect(find.text('Review send'), findsOneWidget);
    expect(find.text('0.0002 ZEC'), findsOneWidget);
    expect(find.byType(AirgappedSigningModal), findsNothing);
    // A delayed event from the removed prompt cannot start a download or
    // release the refreshed proposal.
    prompt.onCancel();
    prompt.onDownload();
    await tester.pumpAndSettle();
    expect(rustApi.discardCalls, [(BigInt.one, 'test-send-flow')]);
    expect(find.byType(AirgappedSigningModal), findsNothing);

    await tester.tap(find.text('Confirm with Keystone'));
    await _flushRealAsync(tester);
    expect(rustApi.createdProposalIds, [BigInt.two]);
    expect(find.text('Get signature'), findsOneWidget);
  });

  testWidgets('declining Sapling params still cancels the current proposal', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified', needsSaplingParams: true),
        bootstrap: _bootstrap(isHardware: true),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm with Keystone'));
    await _flushRealAsync(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(SaplingParamsPrompt),
        matching: find.text('Cancel'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SaplingParamsPrompt), findsNothing);
    expect(rustApi.discardCalls, [(BigInt.one, 'test-send-flow')]);
    expect(rustApi.proposedAccounts, isEmpty);
    expect(rustApi.createdProposalIds, isEmpty);
    expect(
      tester
          .widget<AirgappedSigningModal>(find.byType(AirgappedSigningModal))
          .phase,
      AirgappedSigningModalPhase.failed,
    );
  });

  testWidgets('cancel discards the proposal and returns to send', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_harness(_reviewArgs(addressType: 'unified')));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(find.text('send-route'), findsOneWidget);
    expect(rustApi.discardCalls, hasLength(1));
    expect(rustApi.discardCalls.single, (BigInt.one, 'test-send-flow'));
  });

  testWidgets('disposing review leaves an active Ledger payment reserved', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final args = _reviewArgs(addressType: 'quantum_safe');
    rustApi.ledgerBonsaiCoins = 32;
    await tester.pumpWidget(
      _harness(
        args,
        bootstrap: _bootstrap(
          isHardware: true,
          hardwareSignerKind: HardwareSignerKind.ledger,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final session = ProviderScope.containerOf(
      tester.element(find.byType(SendReviewScreen)),
      listen: false,
    ).read(ledgerPaymentSessionProvider);
    final result = Completer<SendBroadcastOutcome>();
    final pending = session.run(args, () => result.future);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(rustApi.discardCalls, isEmpty);
    result.complete(
      const SendBroadcastOutcome(
        phase: SendBroadcastPhase.succeeded,
        proposalConsumed: true,
      ),
    );
    await pending;
    expect(session.active, isNull);
  });

  testWidgets('dispose discards an unconsumed proposal exactly once', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_harness(_reviewArgs(addressType: 'unified')));
    await tester.pumpAndSettle();

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    expect(rustApi.discardCalls, hasLength(1));
  });

  testWidgets('cancel waits for refreshed balance before exposing Send', (
    tester,
  ) async {
    final syncNotifier = _FakeSyncNotifier();
    final refreshed = Completer<void>();
    syncNotifier.refreshCompleter = refreshed;
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(_reviewArgs(addressType: 'unified'), syncNotifier: syncNotifier),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(rustApi.discardCalls, hasLength(1));
    expect(syncNotifier.refreshedAccounts, ['test-account']);
    expect(find.text('send-route'), findsNothing);
    expect(find.text('Cancelling…'), findsOneWidget);
    expect(
      tester
          .widget<SendReviewContentView>(find.byType(SendReviewContentView))
          .onConfirm,
      isNull,
    );

    refreshed.complete();
    await tester.pumpAndSettle();
    expect(find.text('send-route'), findsOneWidget);
  });

  testWidgets('failed cancellation stays on review and retries cleanup only', (
    tester,
  ) async {
    rustApi.discardError = StateError('database busy');
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_harness(_reviewArgs(addressType: 'unified')));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(find.text('send-route'), findsNothing);
    expect(find.text('Review send'), findsOneWidget);
    expect(rustApi.discardCalls, hasLength(3));
    expect(
      tester
          .widget<SendReviewContentView>(find.byType(SendReviewContentView))
          .onConfirm,
      isNull,
    );

    rustApi.discardError = null;
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(rustApi.discardCalls, hasLength(4));
    expect(find.text('send-route'), findsOneWidget);
  });

  testWidgets(
    'a second request answered onto /send/review replaces the page and '
    'discards the first proposal',
    (tester) async {
      await _setDesktopViewport(tester);
      final first = _reviewArgs(addressType: 'unified');
      final second = SendReviewArgs(
        proposalId: BigInt.two,
        sendFlowId: 'second-send-flow',
        proposalAccountUuid: 'test-account',
        address: _longAddress,
        addressType: 'unified',
        amountZatoshi: BigInt.from(2512000000),
        feeZatoshi: BigInt.from(12000),
        needsSaplingParams: false,
      );
      final router = GoRouter(
        initialLocation: '/home',
        routes: [
          GoRoute(path: '/home', builder: (_, _) => const Text('home-route')),
          GoRoute(path: '/send', pageBuilder: buildDesktopSendPage),
          GoRoute(
            path: '/send/review',
            pageBuilder: buildDesktopSendReviewPage,
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(_routerHarness(router));
      await tester.pumpAndSettle();

      router.go('/send/review', extra: first);
      await tester.pumpAndSettle();
      final firstPageKey =
          (ModalRoute.of(
                    tester.element(find.byType(SendReviewScreen)),
                  )!.settings
                  as Page<dynamic>)
              .key;

      // What the payment-request card's Review does when a review is already
      // on screen: a `go` to the location the user is standing on.
      router.go('/send/review', extra: second);
      await tester.pumpAndSettle();

      final secondPageKey =
          (ModalRoute.of(
                    tester.element(find.byType(SendReviewScreen)),
                  )!.settings
                  as Page<dynamic>)
              .key;
      // A shared page key would have updated the page in place, leaving the
      // first proposal alive: `dispose` is the only thing that releases it.
      expect(secondPageKey, isNot(firstPageKey));
      expect(
        rustApi.discardCalls,
        contains((first.proposalId, first.sendFlowId)),
      );
      expect(
        rustApi.discardCalls,
        isNot(contains((second.proposalId, second.sendFlowId))),
      );
      expect(
        tester
            .widget<SendReviewScreen>(find.byType(SendReviewScreen))
            .args
            .sendFlowId,
        second.sendFlowId,
      );
    },
  );

  testWidgets('verify modal shows the wrapping address for unknown address', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified'),
        addressBookRepository: _FakeAddressBookRepository(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Show full address'));
    await tester.pumpAndSettle();

    expect(find.byType(VerifyAddressModal), findsOneWidget);
    expect(find.text('Unknown shielded address'), findsOneWidget);
    // The add-to-contacts flow is deferred; verification is display-only.
    expect(find.text('Add to contacts'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('verify_address_close_button')));
    await tester.pumpAndSettle();
    expect(find.byType(VerifyAddressModal), findsNothing);
  });

  testWidgets('verify modal marks an unknown transparent address', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'transparent', address: _transparentAddress),
        addressBookRepository: _FakeAddressBookRepository(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Transparent'), findsOneWidget);
    expect(find.text('Shielded'), findsNothing);

    await tester.tap(find.text('Show full address'));
    await tester.pumpAndSettle();

    expect(find.byType(VerifyAddressModal), findsOneWidget);
    expect(find.text('Unknown transparent address'), findsOneWidget);
    expect(find.text('Unknown shielded address'), findsNothing);
  });

  testWidgets('review marks a TEX recipient distinctly from transparent', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'tex', address: _texAddress),
        addressBookRepository: _FakeAddressBookRepository(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('TEX'), findsOneWidget);
    expect(find.text('Transparent'), findsNothing);
    expect(find.text('Shielded'), findsNothing);
  });

  testWidgets('verify modal shows the contact header for a saved address', (
    tester,
  ) async {
    rustApi.previousTransactionCount = 12;
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified'),
        addressBookRepository: _FakeAddressBookRepository([
          _contact(id: 'mike', label: 'Mike', address: _longAddress),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Show full address'));
    await tester.pumpAndSettle();
    await _flushRealAsync(tester);
    await tester.pumpAndSettle();

    expect(find.byType(VerifyAddressModal), findsOneWidget);
    expect(find.text('Unknown shielded address'), findsNothing);
    // Contact name in the modal header AND on the review screen behind it.
    expect(find.text('Mike'), findsNWidgets(2));
    expect(find.text('12 previous transactions'), findsOneWidget);
  });

  testWidgets('verify modal hides a zero previous transaction count', (
    tester,
  ) async {
    rustApi.previousTransactionCount = 0;
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified'),
        addressBookRepository: _FakeAddressBookRepository([
          _contact(id: 'mike', label: 'Mike', address: _longAddress),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Show full address'));
    await tester.pumpAndSettle();
    await _flushRealAsync(tester);
    await tester.pumpAndSettle();

    expect(find.byType(VerifyAddressModal), findsOneWidget);
    expect(find.text('Mike'), findsNWidgets(2));
    expect(find.textContaining('previous transaction'), findsNothing);
  });

  testWidgets(
    'verify modal labels a legacy own-account address without tx count',
    (tester) async {
      rustApi
        ..legacyAddresses = [_longAddress]
        ..previousTransactionCount = 4;
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(addressType: 'unified'),
          addressBookRepository: _FakeAddressBookRepository(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Show full address'));
      await tester.pumpAndSettle();
      await _flushRealAsync(tester);
      await tester.pumpAndSettle();

      expect(find.byType(VerifyAddressModal), findsOneWidget);
      expect(find.text('Unknown shielded address'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(VerifyAddressModal),
          matching: find.text('Account 1'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('previous transaction'), findsNothing);
    },
  );

  testWidgets(
    'transparent own-account address resolves to the account header',
    (tester) async {
      rustApi.transparentAddress = _transparentAddress;
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(addressType: 'transparent', address: _transparentAddress),
          addressBookRepository: _FakeAddressBookRepository(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Show full address'));
      await tester.pumpAndSettle();
      await _flushRealAsync(tester);
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byType(VerifyAddressModal),
          matching: find.text('Account 1'),
        ),
        findsOneWidget,
      );
      expect(find.text('Unknown transparent address'), findsNothing);
      expect(find.textContaining('previous transaction'), findsNothing);
    },
  );

  testWidgets('Vault keeps its signed proposal through endpoint selection '
      'and submission, then allows Home', (tester) async {
    final payment = _PendingVaultPayment();
    final endpoint = _WaitingEndpoint();
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified', fundingPool: 'shielded_only'),
        bootstrap: _bootstrap(
          isHardware: true,
          hardwareSignerKind: HardwareSignerKind.vault,
          zip32AccountIndex: 0,
        ),
        vaultPayment: payment,
        endpoint: endpoint,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm with Vault'));
    await _flushRealAsync(tester);

    Finder home(Type parent) =>
        find.descendant(of: find.byType(parent), matching: find.text('Home'));
    Future<void> tryLeaving() async {
      expect(find.text('Send in progress...'), findsOneWidget);
      expect(home(AppMainSidebar), findsOneWidget);
      // The sidebar absorbs the tap while the signed payment is in flight.
      await tester.tapAt(tester.getCenter(home(AppMainSidebar)));
      await tester.pump();
      await tester.tap(home(AppPaneToolbar));
      await tester.pump();
      await tester.binding.handlePopRoute();
      await _flushRealAsync(tester);
      expect(find.byType(SendStatusScreen), findsOneWidget);
      expect(payment.cancels, 0);
      expect(rustApi.discardCalls, isEmpty);
    }

    expect(endpoint.waiting, isTrue);
    expect(payment.calls, 0);
    await tryLeaving();
    endpoint.ready.complete();
    await _flushRealAsync(tester);
    expect(payment.calls, 1);
    await tryLeaving();

    payment.result.complete(
      StoreAndBroadcastPcztsResult(
        notices: const [],
        txids: 'aa' * 32,
        status: 'broadcasted',
        broadcastedCount: 1,
        totalCount: 1,
      ),
    );
    await _flushRealAsync(tester);
    expect(find.text('Sent successfully'), findsOneWidget);
    await tester.tap(home(AppMainSidebar));
    await tester.pumpAndSettle();
    await _flushRealAsync(tester);
    expect(find.text('home-route'), findsOneWidget);
    expect(payment.calls, 1);
    expect(payment.cancels, 0);
    expect(rustApi.discardCalls, isEmpty);
  });

  testWidgets('Vault review identifies the signer', (tester) async {
    await tester.runAsync(loadFigmaCompareFonts);
    final statusExtras = <Object?>[];
    final scanExtras = <Object?>[];

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey("vault-review"),
        child: _harness(
          _reviewArgs(addressType: 'unified'),
          bootstrap: _bootstrap(
            isHardware: true,
            hardwareSignerKind: HardwareSignerKind.vault,
          ),
          statusExtras: statusExtras,
          scanExtras: scanExtras,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await saveVaultUiCapture(
      tester,
      find.byKey(const ValueKey('vault-review')),
      'review-desktop',
    );
    expect(find.text('Confirm with Vault'), findsOneWidget);
  });

  testWidgets('a Vault donation confirms through the Vault signing page', (
    tester,
  ) async {
    final scanExtras = <Object?>[];

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified', flowKind: SendFlowKind.donation),
        bootstrap: _bootstrap(
          isHardware: true,
          hardwareSignerKind: HardwareSignerKind.vault,
          zip32AccountIndex: 0,
        ),
        scanExtras: scanExtras,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Confirm with Vault'));
    await _flushRealAsync(tester);

    expect(find.byType(VaultSigningPage), findsOneWidget);
    expect(find.byType(AirgappedSigningModal), findsNothing);
    expect(scanExtras, isEmpty);
    expect(rustApi.createPcztCalls, 0);
  });

  testWidgets('hardware confirm opens the Keystone signing modal', (
    tester,
  ) async {
    final statusExtras = <Object?>[];
    final scanExtras = <Object?>[];

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified'),
        bootstrap: _bootstrap(isHardware: true),
        statusExtras: statusExtras,
        scanExtras: scanExtras,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Confirm with Keystone'), findsOneWidget);
    expect(find.text('Confirm & send'), findsNothing);

    await tester.tap(find.text('Confirm with Keystone'));
    await _flushRealAsync(tester);

    expect(find.byType(AirgappedSigningModal), findsOneWidget);
    // The review confirm button behind the scrim shares the same label, so
    // scope the title assertion to the modal.
    expect(
      find.descendant(
        of: find.byType(AirgappedSigningModal),
        matching: find.text('Confirm with Keystone'),
      ),
      findsOneWidget,
    );
    expect(find.text('Get signature'), findsOneWidget);
    expect(find.text('Scanning issues?'), findsOneWidget);
    expect(find.text('status-route'), findsNothing);
    expect(rustApi.createPcztCalls, 1);
    expect(rustApi.prepareBatchCalls, 1);
    expect(rustApi.encodeBatchCalls, 1);
    expect(rustApi.encodeFullPcztCalls, 0);

    // A click outside the modal leaves it open; only Cancel closes it.
    final overlayRect = tester.getRect(find.byType(AppPaneModalOverlay));
    await tester.tapAt(overlayRect.topLeft + const Offset(8, 8));
    await _flushRealAsync(tester);

    expect(find.byType(AirgappedSigningModal), findsOneWidget);
    expect(rustApi.discardCalls, isEmpty);
  });

  testWidgets('review and Keystone signing hold the payment-URI busy latch', (
    tester,
  ) async {
    // Review owns a proposal whose inputs must be released before another
    // request can be checked. The nested modal adds its live-QR hold.
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified'),
        bootstrap: _bootstrap(isHardware: true),
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );
    expect(container.read(externalActionGuardProvider).activeHoldCount, 1);

    await tester.tap(find.text('Confirm with Keystone'));
    await _flushRealAsync(tester);

    expect(find.byType(AirgappedSigningModal), findsOneWidget);
    expect(container.read(externalActionGuardProvider).activeHoldCount, 2);

    await tester.tap(
      find.descendant(
        of: find.byType(AirgappedSigningModal),
        matching: find.text('Cancel'),
      ),
    );
    await _flushRealAsync(tester);
    await tester.pumpAndSettle();

    expect(find.byType(AirgappedSigningModal), findsNothing);
    expect(find.text('Review send'), findsOneWidget);
    expect(container.read(externalActionGuardProvider).activeHoldCount, 1);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('send-route'), findsOneWidget);
    expect(container.read(externalActionGuardProvider).activeHoldCount, 0);
  });

  testWidgets('review keeps the latch held until proposal discard completes', (
    tester,
  ) async {
    final discardCompleter = Completer<void>();
    rustApi.discardCompleter = discardCompleter;
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_harness(_reviewArgs(addressType: 'unified')));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );
    expect(container.read(externalActionGuardProvider).activeHoldCount, 1);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('send-route'), findsNothing);
    expect(find.text('Review send'), findsOneWidget);
    expect(container.read(externalActionGuardProvider).activeHoldCount, 1);

    discardCompleter.complete();
    await tester.pumpAndSettle();
    expect(find.text('send-route'), findsOneWidget);
    expect(container.read(externalActionGuardProvider).activeHoldCount, 0);
  });

  testWidgets('Keystone signature limit fails before showing a QR', (
    tester,
  ) async {
    rustApi.prepareBatchError = const ApiWalletError(
      code: ApiWalletErrorCode.keystoneBatchSignatureLimit,
      message:
          'Keystone batch signing supports at most 96 spend signatures per '
          'transaction; this transaction requires 97',
    );

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified'),
        bootstrap: _bootstrap(isHardware: true),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Confirm with Keystone'));
    await _flushRealAsync(tester);

    expect(
      find.text(
        'This transaction uses too many inputs for Keystone batch signing. '
        'Try a smaller amount.',
      ),
      findsWidgets,
    );
    expect(rustApi.prepareBatchCalls, 1);
    expect(rustApi.encodeBatchCalls, 0);
  });

  for (final code in [
    ApiWalletErrorCode.retryAfterRecovery,
    ApiWalletErrorCode.paymentExpired,
    ApiWalletErrorCode.paymentBranchChanged,
  ]) {
    testWidgets('Keystone request handles $code before showing the QR', (
      tester,
    ) async {
      rustApi.requestFailure = code;
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(addressType: 'unified', fundingPool: 'quantum_safe_only'),
          bootstrap: _bootstrap(isHardware: true),
          vault: true,
        ),
      );
      await tester.pumpAndSettle();
      tester
          .widget<QuantumVaultReviewView>(find.byType(QuantumVaultReviewView))
          .onConfirm!();
      await tester.pump();
      await _flushRealAsync(tester);
      expect(find.text('Get signature'), findsNothing);
      if (code == ApiWalletErrorCode.retryAfterRecovery) {
        expect(rustApi.discardCalls, isEmpty);
        expect(
          find.text('Network error. Check your connection and try again.'),
          findsWidgets,
        );
        rustApi.requestFailure = null;
        await tester.tap(find.text('Retry'));
        await _flushRealAsync(tester);
        expect(rustApi.pcztUrls, hasLength(2));
        expect(rustApi.discardCalls, isEmpty);
        expect(find.text('Get signature'), findsOneWidget);
      } else {
        expect(find.text('Retry'), findsNothing);
        expect(rustApi.discardCalls, [(BigInt.one, 'test-send-flow')]);
        expect(
          find.text(
            code == ApiWalletErrorCode.paymentExpired
                ? 'Transaction expired before it could be signed.'
                : 'This transaction can no longer be signed. Create and review a new transaction.',
          ),
          findsWidgets,
        );
      }
    });
  }

  testWidgets('Keystone handoff carries proofs and signatures to status', (
    tester,
  ) async {
    final statusExtras = <Object?>[];
    final scanExtras = <Object?>[];

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified'),
        bootstrap: _bootstrap(isHardware: true),
        statusExtras: statusExtras,
        scanExtras: scanExtras,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Confirm with Keystone'));
    await _flushRealAsync(tester);
    await tester.tap(find.text('Get signature'));
    await tester.pumpAndSettle();

    expect(find.text('keystone-scan-route'), findsOneWidget);
    final scanArgs = scanExtras.single as KeystoneSendScanArgs;
    expect(scanArgs.expectedUrType, 'zcash-batch-sig-result');
    expect(scanArgs.decodePcztResponse, isFalse);
    await tester.tap(find.text('keystone-scan-route'));
    await tester.pumpAndSettle();

    expect(find.text('status-route'), findsOneWidget);
    final extra = statusExtras.single;
    expect(extra, isA<KeystoneBroadcastArgs>());
    final keystoneArgs = extra! as KeystoneBroadcastArgs;
    expect(keystoneArgs.pcztWithProofs.single, _fakeProofsBytes);
    expect(keystoneArgs.pcztWithSignatures.single, _fakeSignatureBytes);
    expect(keystoneArgs.reviewArgs.proposalId, BigInt.one);
    expect(rustApi.decodeBatchCalls, 1);

    // The proposal was consumed by createPcztFromProposal; the handoff must
    // not discard it.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(rustApi.discardCalls, isEmpty);
  });

  testWidgets(
    'Keystone Vault payment started from Home leaves status to Home',
    (tester) async {
      final args = _reviewArgs(
        addressType: 'unified',
        fundingPool: SendFunding.vault.pool,
      );
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          args,
          bootstrap: _bootstrap(isHardware: true),
          initialLocation: '/home',
        ),
      );
      await tester.pumpAndSettle();
      final home = tester.element(find.text('home-route'));
      final router = GoRouter.of(home);
      // Home opening the vault Send notes where it started.
      vaultSendPrefill(home);
      unawaited(
        router.push(sendReviewRouteLocation(args.sendFlowId), extra: args),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Confirm with Keystone'));
      await _flushRealAsync(tester);
      await tester.tap(find.text('Get signature'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('keystone-scan-route'));
      await tester.pumpAndSettle();
      expect(find.text('status-route'), findsOneWidget);
      // The Windows update gate reads the base route, which must be status
      // while it broadcasts.
      expect(
        canShowWindowsUpdatePromptAtLocation(
          router.routerDelegate.currentConfiguration.uri.path,
        ),
        isFalse,
      );

      returnToQuantumSafeStorage(tester.element(find.text('status-route')));
      await tester.pumpAndSettle();

      expect(find.text('home-route'), findsOneWidget);
    },
  );

  testWidgets('donation Keystone scan preserves suppressed selection', (
    tester,
  ) async {
    final scanExtras = <Object?>[];

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified', flowKind: SendFlowKind.donation),
        bootstrap: _bootstrap(isHardware: true),
        scanExtras: scanExtras,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Confirm with Keystone'));
    await _flushRealAsync(tester);
    await tester.tap(find.text('Get signature'));
    await tester.pumpAndSettle();

    final scanArgs = scanExtras.single as KeystoneSendScanArgs;
    expect(scanArgs.suppressSidebarSelection, isTrue);
  });

  testWidgets('Keystone TEX advances through two explicit signing rounds', (
    tester,
  ) async {
    final statusExtras = <Object?>[];

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'tex'),
        bootstrap: _bootstrap(isHardware: true),
        statusExtras: statusExtras,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Confirm with Keystone'));
    await _flushRealAsync(tester);
    expect(find.text('Transaction 1 of 2'), findsOneWidget);

    await tester.tap(find.text('Get signature'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('keystone-scan-route'));
    await tester.pumpAndSettle();
    expect(find.text('Transaction 2 of 2'), findsOneWidget);

    await tester.tap(find.text('Get signature'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('keystone-scan-route'));
    await tester.pumpAndSettle();

    final handoff = statusExtras.single as KeystoneBroadcastArgs;
    expect(handoff.pcztWithProofs, hasLength(2));
    expect(handoff.pcztWithSignatures, hasLength(2));
    expect(rustApi.prepareBatchCalls, 0);
    expect(rustApi.encodeBatchCalls, 0);
    expect(rustApi.encodeFullPcztCalls, 2);
  });

  for (final flowKind in [SendFlowKind.send, SendFlowKind.donation]) {
    testWidgets(
      'Ledger ${flowKind.name} handoff signs directly and carries the PCZT pair',
      (tester) async {
        final statusExtras = <Object?>[];
        List<int>? signingRequest;
        final operationService = _FakeLedgerSignedOperationService();

        await _setDesktopViewport(tester);
        await tester.pumpWidget(
          _harness(
            _reviewArgs(addressType: 'unified', flowKind: flowKind),
            bootstrap: _bootstrap(
              isHardware: true,
              hardwareSignerKind: HardwareSignerKind.ledger,
            ),
            statusExtras: statusExtras,
            ledgerOperationService: operationService,
            ledgerSigner: (pcztBytes) async {
              signingRequest = [...pcztBytes];
              return _fakeSignatureBytes;
            },
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Confirm with Ledger'), findsOneWidget);
        await tester.tap(find.text('Confirm with Ledger'));
        await _flushRealAsync(tester);

        expect(find.byType(LedgerSigningModal), findsNothing);
        expect(find.text('status-route'), findsOneWidget);
        expect(signingRequest, const [4, 5, 6]);
        final extra = statusExtras.single as LedgerBroadcastArgs;
        expect(extra.reviewArgs.flowKind, flowKind);
        expect(extra.checkpointTxids, 'recipient');
        expect(
          extra.operationId,
          'send:test-account:${extra.reviewArgs.sendFlowId}',
        );
        expect(operationService.checkpoints, hasLength(1));
        expect(operationService.checkpoints.single.proofs, _fakeProofsBytes);
        expect(
          operationService.checkpoints.single.signatures,
          _fakeSignatureBytes,
        );
      },
    );
  }

  for (final failure in [
    LedgerMobileFailure.permissionDenied,
    LedgerMobileFailure.pairingInvalid,
    LedgerMobileFailure.bluetoothOff,
    LedgerMobileFailure.pairingRejected,
  ]) {
    testWidgets(
      'desktop Ledger preserves Bluetooth $failure and retries signing',
      (tester) async {
        final original = LedgerMobileException(
          failure,
          'permission denied diagnostic',
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel(kLedgerMobileMethodChannel),
          (call) async => call.method == 'bluetoothAccessStatus'
              ? {'permission': 'granted'}
              : null,
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel(kLedgerMobileMethodChannel),
            null,
          ),
        );
        final accessRecovery = ledgerFailureGuidance(
          testL10n,
          original,
        )!.bluetoothRecovery;
        var attempts = 0;
        await _setDesktopViewport(tester);
        await tester.pumpWidget(
          _harness(
            _reviewArgs(addressType: 'unified'),
            bootstrap: _bootstrap(
              isHardware: true,
              hardwareSignerKind: HardwareSignerKind.ledger,
            ),
            ledgerSigner: (_) async {
              attempts++;
              if (attempts == 1) {
                throw LedgerConnectionRequiredException(
                  'connection failed',
                  reason: LedgerConnectionRequiredReason.usb,
                  cause: original,
                );
              }
              return _fakeSignatureBytes;
            },
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Confirm with Ledger'));
        await _flushRealAsync(tester);
        if (ledgerFailureGuidance(testL10n, original)!.pairingRecovery) {
          final pairingInvalid = failure == LedgerMobileFailure.pairingInvalid;
          expect(
            find.text(
              pairingInvalid ? 'Pair your Ledger again' : 'Request failed',
            ),
            findsOneWidget,
          );
          expect(
            find.textContaining('remove its saved pairing'),
            pairingInvalid ? findsOneWidget : findsNothing,
          );
        } else {
          expect(
            find.text(
              accessRecovery
                  ? 'Ready to reconnect'
                  : ledgerFailureGuidance(testL10n, original)!.message,
            ),
            findsOneWidget,
          );
        }
        expect(attempts, 1);
        expect(
          find.text(
            'Signing was declined on Ledger. Try again when you’re ready.',
          ),
          findsNothing,
        );
        expect(find.text('Open the Zcash app'), findsNothing);
        final retryLabel = failure == LedgerMobileFailure.pairingInvalid
            ? 'Find Ledger'
            : accessRecovery
            ? 'Find Ledger'
            : 'Try again';
        await tester.tap(find.text(retryLabel));
        await _flushRealAsync(tester);
        expect(attempts, 2);
        expect(find.text('status-route'), findsOneWidget);
        expect(rustApi.createPcztCalls, 1);
      },
    );
  }

  testWidgets(
    'Ledger retry reuses the consumed proposal PCZT and retries only signing',
    (tester) async {
      final statusExtras = <Object?>[];
      final signingRequests = <List<int>>[];

      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(addressType: 'unified'),
          bootstrap: _bootstrap(
            isHardware: true,
            hardwareSignerKind: HardwareSignerKind.ledger,
          ),
          statusExtras: statusExtras,
          ledgerSigner: (pcztBytes) async {
            signingRequests.add([...pcztBytes]);
            if (signingRequests.length == 1) {
              throw StateError(_deviceRejected);
            }
            return _fakeSignatureBytes;
          },
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Confirm with Ledger'));
      await _flushRealAsync(tester);

      expect(find.text('Sign transaction'), findsOneWidget);
      expect(rustApi.createPcztCalls, 1);
      expect(rustApi.redactPcztCalls, 1);
      expect(rustApi.addProofsCalls, 1);

      await tester.tap(find.text('Try again'));
      await _flushRealAsync(tester);

      expect(find.text('status-route'), findsOneWidget);
      expect(rustApi.createPcztCalls, 1);
      expect(rustApi.redactPcztCalls, 1);
      expect(rustApi.addProofsCalls, 1);
      expect(signingRequests, const [
        [4, 5, 6],
        [4, 5, 6],
      ]);
      expect(statusExtras.single, isA<LedgerBroadcastArgs>());
    },
  );

  testWidgets(
    'Ledger memo refused by an older app asks for an update and a retry',
    (tester) async {
      var signerCalls = 0;
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(addressType: 'unified'),
          bootstrap: _bootstrap(
            isHardware: true,
            hardwareSignerKind: HardwareSignerKind.ledger,
          ),
          ledgerSigner: (_) async {
            signerCalls++;
            throw StateError(ledgerMemoHashUnsupportedError);
          },
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Confirm with Ledger'));
      await _flushRealAsync(tester);

      expect(find.text('Ledger app update required'), findsOneWidget);
      expect(find.text(ledgerMemoHashUnsupportedError), findsOneWidget);

      // After updating the app, a retry reads the new version.
      await tester.tap(find.text('Try again'));
      await _flushRealAsync(tester);
      expect(signerCalls, 2);
    },
  );

  for (final (upgrade, error) in [
    ('NU7', ledgerAppUpdateRequiredError),
    ('NU8', ledgerNu8AppUpdateRequiredError),
  ]) {
    testWidgets(
      'Ledger $upgrade transaction an older app cannot sign asks for an '
      'update and a retry',
      (tester) async {
        var signerCalls = 0;
        await _setDesktopViewport(tester);
        await tester.pumpWidget(
          _harness(
            _reviewArgs(addressType: 'unified'),
            bootstrap: _bootstrap(
              isHardware: true,
              hardwareSignerKind: HardwareSignerKind.ledger,
            ),
            ledgerSigner: (_) async {
              signerCalls++;
              throw StateError(error);
            },
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Confirm with Ledger'));
        await _flushRealAsync(tester);

        expect(find.text('Ledger app update required'), findsOneWidget);
        // The copy names the app version that signs this branch.
        expect(find.text(error), findsOneWidget);

        await tester.tap(find.text('Try again'));
        await _flushRealAsync(tester);
        expect(signerCalls, 2);
      },
    );
  }

  testWidgets(
    'Ledger status 0x6a80 asks for a new transaction without blaming the user',
    (tester) async {
      var signerCalls = 0;
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(addressType: 'unified'),
          bootstrap: _bootstrap(
            isHardware: true,
            hardwareSignerKind: HardwareSignerKind.ledger,
          ),
          ledgerSigner: (_) async {
            signerCalls++;
            throw StateError(
              'ledger_status_6a80: Ledger rejected the PCZT data or key path',
            );
          },
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Confirm with Ledger'));
      await _flushRealAsync(tester);

      expect(find.text('Request not accepted'), findsOneWidget);
      expect(
        find.text(testL10n.ledgerFailureMsgRejectedNewRequest),
        findsOneWidget,
      );
      expect(find.textContaining('rejected on your Ledger'), findsNothing);
      expect(
        find.byKey(const ValueKey('ledger_device_app_prompt_mainnet')),
        findsNothing,
      );
      expect(find.text('Try again'), findsNothing);
      expect(find.text('Create new transaction'), findsOneWidget);
      expect(signerCalls, 1);
    },
  );

  for (final tex in [false, true]) {
    for (final approved in [false, true]) {
      for (final proofFails in [false, true]) {
        testWidgets(
          'Ledger sign-out before saving releases inputs (TEX: $tex, approved: $approved, proof fails: $proofFails)',
          (tester) async {
            final proof = Completer<Uint8List>();
            final signature = Completer<List<int>>();
            final operations = _FakeLedgerSignedOperationService();
            final sync = _FakeSyncNotifier();
            var cancels = 0;
            addTearDown(() {
              if (!proof.isCompleted) {
                proof.complete(Uint8List.fromList(_fakeProofsBytes));
              }
              if (!signature.isCompleted) {
                signature.complete(_fakeSignatureBytes);
              }
            });
            rustApi.addProofsHandler = (_) => proof.future;
            await _setDesktopViewport(tester);
            await tester.pumpWidget(
              _harness(
                _reviewArgs(addressType: tex ? 'tex' : 'unified'),
                bootstrap: _bootstrap(
                  isHardware: true,
                  hardwareSignerKind: HardwareSignerKind.ledger,
                ),
                ledgerSigner: (_) => signature.future,
                ledgerCanceller: () async => cancels++,
                ledgerOperationService: operations,
                syncNotifier: sync,
              ),
            );
            await tester.pumpAndSettle();
            await tester.tap(find.text('Confirm with Ledger'));
            await _flushRealAsync(tester);
            expect(rustApi.createPcztCalls, 1);
            expect(rustApi.addProofsCalls, 1);
            if (approved) {
              signature.complete(_fakeSignatureBytes);
              await _flushRealAsync(tester);
              expect(
                find.text(
                  'Approved on Ledger. Vizor is finishing the transaction.',
                ),
                findsOneWidget,
              );
            }
            await tester.tap(
              find.byKey(const ValueKey('sidebar_sign_out_button')),
            );
            await _flushRealAsync(tester);
            expect(find.text('unlock-route'), findsOneWidget);
            expect(sync.lockClears, 1);
            expect(rustApi.discardCalls, hasLength(1));
            expect(cancels, approved ? 0 : 1);
            if (proofFails) {
              proof.completeError(StateError('Late proof failure'));
            } else {
              proof.complete(Uint8List.fromList(_fakeProofsBytes));
            }
            if (!signature.isCompleted) signature.complete(_fakeSignatureBytes);
            await _flushRealAsync(tester);
            expect(operations.checkpoints, isEmpty);
            expect(operations.batchCheckpoints, isEmpty);
            expect(rustApi.addProofsCalls, 1);
            expect(rustApi.discardCalls, hasLength(1));
            expect(find.text('unlock-route'), findsOneWidget);
            expect(tester.takeException(), isNull);
          },
        );
      }
    }

    for (final checkpointFails in [false, true]) {
      testWidgets(
        'Ledger sign-out preserves an accepted checkpoint (TEX: $tex, fails: $checkpointFails)',
        (tester) async {
          final checkpoint = Completer<void>();
          final operations = _FakeLedgerSignedOperationService()
            ..checkpointGate = checkpoint
            ..failuresRemaining = checkpointFails ? 1 : 0;
          var cancels = 0;
          addTearDown(() {
            if (!checkpoint.isCompleted) checkpoint.complete();
          });
          await _setDesktopViewport(tester);
          await tester.pumpWidget(
            _harness(
              _reviewArgs(addressType: tex ? 'tex' : 'unified'),
              bootstrap: _bootstrap(
                isHardware: true,
                hardwareSignerKind: HardwareSignerKind.ledger,
              ),
              ledgerSigner: (_) async => _fakeSignatureBytes,
              ledgerCanceller: () async => cancels++,
              ledgerOperationService: operations,
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Confirm with Ledger'));
          await _flushRealAsync(tester);
          expect(operations.checkpoints, hasLength(tex ? 0 : 1));
          expect(operations.batchCheckpoints, hasLength(tex ? 1 : 0));
          await tester.tap(
            find.byKey(const ValueKey('sidebar_sign_out_button')),
          );
          await _flushRealAsync(tester);
          expect(find.text('unlock-route'), findsOneWidget);
          expect(rustApi.discardCalls, isEmpty);
          checkpoint.complete();
          await _flushRealAsync(tester);
          expect(rustApi.discardCalls, isEmpty);
          expect(operations.checkpoints, hasLength(tex ? 0 : 1));
          expect(operations.batchCheckpoints, hasLength(tex ? 1 : 0));
          expect(cancels, 0);
          expect(find.text('unlock-route'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'Ledger approval runs while proofs are pending and waits before checkpoint',
    (tester) async {
      final proofs = Completer<Uint8List>();
      final approval = Completer<List<int>>();
      final service = _FakeLedgerSignedOperationService();
      var signerCalls = 0;
      addTearDown(() {
        if (!proofs.isCompleted) {
          proofs.complete(Uint8List.fromList(_fakeProofsBytes));
        }
        if (!approval.isCompleted) approval.complete(_fakeSignatureBytes);
      });
      rustApi.addProofsHandler = (_) => proofs.future;
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(addressType: 'unified'),
          bootstrap: _bootstrap(
            isHardware: true,
            hardwareSignerKind: HardwareSignerKind.ledger,
          ),
          ledgerOperationService: service,
          ledgerSigner: (_) {
            signerCalls++;
            return approval.future;
          },
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm with Ledger'));
      await _flushRealAsync(tester);
      expect(signerCalls, 1);
      expect(rustApi.addProofsCalls, 1);
      expect(service.checkpoints, isEmpty);
      approval.complete(_fakeSignatureBytes);
      await _flushRealAsync(tester);
      expect(
        find.text('Approved on Ledger. Vizor is finishing the transaction.'),
        findsOneWidget,
      );
      expect(service.checkpoints, isEmpty);
      expect(
        tester
            .widget<LedgerProcedure>(find.byType(LedgerProcedure))
            .currentStep,
        2,
      );
      proofs.complete(Uint8List.fromList(_fakeProofsBytes));
      await _flushRealAsync(tester);
      expect(find.text('status-route'), findsOneWidget);
      expect(service.checkpoints.single.proofs, _fakeProofsBytes);
      expect(signerCalls, 1);
    },
  );

  testWidgets(
    'Ledger reject retries step 2 with the same unfinished proof job',
    (tester) async {
      final proofs = Completer<Uint8List>();
      var signerCalls = 0;
      addTearDown(() {
        if (!proofs.isCompleted) {
          proofs.complete(Uint8List.fromList(_fakeProofsBytes));
        }
      });
      rustApi.addProofsHandler = (_) => proofs.future;
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(addressType: 'unified'),
          bootstrap: _bootstrap(
            isHardware: true,
            hardwareSignerKind: HardwareSignerKind.ledger,
          ),
          ledgerSigner: (_) async {
            signerCalls++;
            if (signerCalls == 1) throw StateError(_deviceRejected);
            return _fakeSignatureBytes;
          },
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm with Ledger'));
      await _flushRealAsync(tester);
      final procedure = tester.widget<LedgerProcedure>(
        find.byType(LedgerProcedure),
      );
      expect(procedure.currentStep, 1);
      expect(procedure.steps[1].busy, isFalse);
      await tester.tap(find.text('Try again'));
      await _flushRealAsync(tester);
      expect(signerCalls, 2);
      expect(rustApi.addProofsCalls, 1);
      expect(rustApi.createPcztCalls, 1);
      expect(
        find.text('Approved on Ledger. Vizor is finishing the transaction.'),
        findsOneWidget,
      );
      proofs.complete(Uint8List.fromList(_fakeProofsBytes));
      await _flushRealAsync(tester);
      expect(find.text('status-route'), findsOneWidget);
    },
  );

  testWidgets(
    'Ledger TEX proof failure drains round 2 and preserves its first signature on retry',
    (tester) async {
      final proofFailure = Completer<Uint8List>();
      final secondApproval = Completer<List<int>>();
      final cancellation = Completer<void>();
      final service = _FakeLedgerSignedOperationService();
      final scopes = <LedgerConnectionScope?>[];
      final requested = <List<int>>[];
      var proofRound2Calls = 0, cancelCalls = 0;
      addTearDown(() {
        if (!proofFailure.isCompleted) {
          proofFailure.complete(Uint8List.fromList([3, 2]));
        }
        if (!secondApproval.isCompleted) secondApproval.complete([9, 2]);
        if (!cancellation.isCompleted) cancellation.complete();
      });
      rustApi.addProofsHandler = (bytes) async {
        if (bytes.single == 2 && ++proofRound2Calls == 1) {
          return proofFailure.future;
        }
        return Uint8List.fromList([3, bytes.single]);
      };
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(addressType: 'tex', address: _texAddress),
          bootstrap: _bootstrap(
            isHardware: true,
            hardwareSignerKind: HardwareSignerKind.ledger,
          ),
          ledgerOperationService: service,
          ledgerSigner: (bytes) {
            requested.add([...bytes]);
            scopes.add(LedgerConnectionScope.current);
            if (requested.length == 1) return Future.value([9, 1]);
            if (requested.length == 2) return secondApproval.future;
            return Future.value([9, 2]);
          },
          ledgerCanceller: () async {
            cancelCalls++;
            if (!secondApproval.isCompleted) {
              secondApproval.completeError(StateError('Cancelled'));
            }
            await cancellation.future;
          },
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm with Ledger'));
      await _flushRealAsync(tester);
      expect(requested, [
        [1, 4],
        [2, 4],
      ]);
      // A cancelled cached connection must not survive into retry.
      scopes.last!.transport = LedgerConnectionTransport.bluetooth;
      proofFailure.completeError(StateError('proof failed'));
      await _flushRealAsync(tester);
      expect(cancelCalls, 1);
      expect(find.text('Try again'), findsNothing);
      expect(service.batchCheckpoints, isEmpty);
      cancellation.complete();
      await _flushRealAsync(tester);
      expect(find.text('Could not finish transaction'), findsOneWidget);
      expect(scopes.last!.transport, isNull);
      await tester.tap(find.text('Try again'));
      await _flushRealAsync(tester);
      expect(requested, [
        [1, 4],
        [2, 4],
        [2, 4],
      ]);
      expect(rustApi.createPcztCalls, 1);
      expect(rustApi.redactPcztCalls, 2);
      expect(service.batchCheckpoints.single.signatures, [
        [9, 1],
        [9, 2],
      ]);
      expect(service.batchCheckpoints.single.proofs, [
        [3, 1],
        [3, 2],
      ]);
    },
  );

  testWidgets(
    'Ledger proof retry after all approvals never requests another signature',
    (tester) async {
      final proofFailure = Completer<Uint8List>();
      final service = _FakeLedgerSignedOperationService();
      var signerCalls = 0, proofCalls = 0, cancelCalls = 0;
      addTearDown(() {
        if (!proofFailure.isCompleted) {
          proofFailure.complete(Uint8List.fromList(_fakeProofsBytes));
        }
      });
      rustApi.addProofsHandler = (_) async => ++proofCalls == 1
          ? await proofFailure.future
          : Uint8List.fromList(_fakeProofsBytes);
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(addressType: 'unified'),
          bootstrap: _bootstrap(
            isHardware: true,
            hardwareSignerKind: HardwareSignerKind.ledger,
          ),
          ledgerOperationService: service,
          ledgerSigner: (_) async {
            signerCalls++;
            return _fakeSignatureBytes;
          },
          ledgerCanceller: () async => cancelCalls++,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm with Ledger'));
      await _flushRealAsync(tester);
      proofFailure.completeError(StateError('proof failed'));
      await _flushRealAsync(tester);
      expect(
        find.text(
          'Keep Vizor open and try again. No new Ledger approval needed.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Try again'));
      await _flushRealAsync(tester);
      expect(find.text('status-route'), findsOneWidget);
      expect(signerCalls, 1);
      expect(cancelCalls, 0);
      expect(proofCalls, 2);
      expect(service.checkpoints.single.signatures, _fakeSignatureBytes);
    },
  );

  testWidgets(
    'Ledger cancellation ignores late proofs and never starts the next TEX proof',
    (tester) async {
      final proofs = Completer<Uint8List>();
      final approval = Completer<List<int>>();
      final service = _FakeLedgerSignedOperationService();
      addTearDown(() {
        if (!proofs.isCompleted) proofs.complete(Uint8List.fromList([3, 1]));
        if (!approval.isCompleted) approval.complete([9, 1]);
      });
      rustApi.addProofsHandler = (_) => proofs.future;
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(addressType: 'tex', address: _texAddress),
          bootstrap: _bootstrap(
            isHardware: true,
            hardwareSignerKind: HardwareSignerKind.ledger,
          ),
          ledgerOperationService: service,
          ledgerSigner: (_) => approval.future,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm with Ledger'));
      await _flushRealAsync(tester);
      await tester.tap(
        find.descendant(
          of: find.byType(LedgerSigningModal),
          matching: find.text('Cancel'),
        ),
      );
      await _flushRealAsync(tester);
      expect(find.byType(LedgerSigningModal), findsNothing);
      expect(find.text('Review send'), findsOneWidget);
      proofs.complete(Uint8List.fromList([3, 1]));
      approval.complete([9, 1]);
      await _flushRealAsync(tester);
      expect(rustApi.addProofsCalls, 1);
      expect(service.batchCheckpoints, isEmpty);
      expect(find.byType(LedgerSigningModal), findsNothing);
    },
  );

  for (final optIn in [false, true]) {
    testWidgets(
      'Ledger signs two rounds then checkpoints one batch (opt-in: $optIn)',
      (tester) async {
        final statusExtras = <Object?>[];
        final firstApproval = Completer<List<int>>();
        final secondApproval = Completer<List<int>>();
        final operationService = _FakeLedgerSignedOperationService();
        final signingRequests = <List<int>>[];
        addTearDown(() {
          if (!firstApproval.isCompleted) firstApproval.complete([9, 1]);
          if (!secondApproval.isCompleted) secondApproval.complete([9, 2]);
        });

        await _setDesktopViewport(tester);
        await tester.pumpWidget(
          _harness(
            _reviewArgs(
              addressType: optIn ? 'transparent' : 'tex',
              address: optIn ? 't1recipient' : _texAddress,
              requiresTransparentInputs: optIn,
            ),
            bootstrap: _bootstrap(
              isHardware: true,
              hardwareSignerKind: HardwareSignerKind.ledger,
            ),
            statusExtras: statusExtras,
            ledgerOperationService: operationService,
            ledgerSigner: (pczt) {
              signingRequests.add([...pczt]);
              return signingRequests.length == 1
                  ? firstApproval.future
                  : secondApproval.future;
            },
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Confirm with Ledger'));
        await _flushRealAsync(tester);
        expect(find.text('Transaction 1 of 2'), findsOneWidget);
        expect(signingRequests, const [
          [1, 4],
        ]);

        firstApproval.complete([9, 1]);
        await _flushRealAsync(tester);
        expect(find.text('Transaction 2 of 2'), findsOneWidget);
        expect(signingRequests, const [
          [1, 4],
          [2, 4],
        ]);

        secondApproval.complete([9, 2]);
        await _flushRealAsync(tester);
        expect(find.text('status-route'), findsOneWidget);
        expect(
          (statusExtras.single as LedgerBroadcastArgs).checkpointTxids,
          'funding,recipient',
        );
        expect(operationService.checkpoints, isEmpty);
        expect(operationService.batchCheckpoints, hasLength(1));
        expect(operationService.batchCheckpoints.single.proofs, const [
          [3, 1],
          [3, 2],
        ]);
        expect(operationService.batchCheckpoints.single.signatures, const [
          [9, 1],
          [9, 2],
        ]);
        expect(rustApi.createPcztCalls, 1);
        expect(rustApi.redactPcztCalls, 2);
        expect(rustApi.addProofsCalls, 2);
      },
    );
  }

  testWidgets('Ledger TEX second rejection can cancel without checkpointing', (
    tester,
  ) async {
    final operationService = _FakeLedgerSignedOperationService();
    var signerCalls = 0;
    var cancelCalls = 0;

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'tex', address: _texAddress),
        bootstrap: _bootstrap(
          isHardware: true,
          hardwareSignerKind: HardwareSignerKind.ledger,
        ),
        ledgerOperationService: operationService,
        ledgerSigner: (_) async {
          signerCalls++;
          if (signerCalls == 2) {
            throw StateError(_deviceRejected);
          }
          return [9, 1];
        },
        ledgerCanceller: () async => cancelCalls++,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Confirm with Ledger'));
    await _flushRealAsync(tester);
    expect(find.text('Sign transaction'), findsOneWidget);
    expect(
      find.text('Signing was declined on Ledger. Try again when you’re ready.'),
      findsOneWidget,
    );
    expect(signerCalls, 2);
    expect(operationService.batchCheckpoints, isEmpty);

    await tester.tap(
      find.descendant(
        of: find.byType(LedgerSigningModal),
        matching: find.text('Cancel'),
      ),
    );
    await _flushRealAsync(tester);
    expect(find.byType(SendReviewScreen), findsOneWidget);
    expect(find.byType(LedgerSigningModal), findsNothing);
    expect(cancelCalls, 1);
  });

  testWidgets('Ledger TEX checkpoint retry does not request approval again', (
    tester,
  ) async {
    final operationService = _FakeLedgerSignedOperationService()
      ..failuresRemaining = 1;
    var signerCalls = 0;

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'tex', address: _texAddress),
        bootstrap: _bootstrap(
          isHardware: true,
          hardwareSignerKind: HardwareSignerKind.ledger,
        ),
        ledgerOperationService: operationService,
        ledgerSigner: (_) async => [9, ++signerCalls],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Confirm with Ledger'));
    await _flushRealAsync(tester);
    expect(find.text('Could not save signed transaction'), findsOneWidget);
    expect(signerCalls, 2);
    expect(operationService.batchCheckpoints, hasLength(1));

    await tester.tap(find.text('Retry saving'));
    await _flushRealAsync(tester);
    expect(find.text('status-route'), findsOneWidget);
    expect(signerCalls, 2);
    expect(operationService.batchCheckpoints, hasLength(2));
    expect(
      operationService.batchCheckpoints[1].signatures,
      operationService.batchCheckpoints[0].signatures,
    );
  });

  for (final dismissal in ['button', 'scrim', 'escape', 'back']) {
    testWidgets(
      'Ledger $dismissal dismissal keeps the same review and ignores a late signature',
      (tester) async {
        final signerResult = Completer<List<int>>();
        final operationService = _FakeLedgerSignedOperationService();
        var cancelCount = 0;
        addTearDown(() {
          if (!signerResult.isCompleted) {
            signerResult.complete(_fakeSignatureBytes);
          }
        });

        await _setDesktopViewport(tester);
        await tester.pumpWidget(
          _harness(
            _reviewArgs(addressType: 'unified'),
            bootstrap: _bootstrap(
              isHardware: true,
              hardwareSignerKind: HardwareSignerKind.ledger,
            ),
            ledgerOperationService: operationService,
            ledgerSigner: (_) => signerResult.future,
            ledgerCanceller: () async => cancelCount++,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Confirm with Ledger'));
        await _flushRealAsync(tester);
        expect(find.text('Sign transaction'), findsOneWidget);

        switch (dismissal) {
          case 'button':
            await tester.tap(
              find.descendant(
                of: find.byType(LedgerSigningModal),
                matching: find.text('Cancel'),
              ),
            );
          case 'scrim':
            final overlayRect = tester.getRect(
              find.byType(AppPaneModalOverlay),
            );
            await tester.tapAt(overlayRect.topLeft + const Offset(8, 8));
          case 'escape':
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          case 'back':
            await tester.binding.handlePopRoute();
        }
        await _flushRealAsync(tester);

        expect(find.byType(LedgerSigningModal), findsNothing);
        expect(find.byType(SendReviewScreen), findsOneWidget);
        expect(find.text('Confirm with Ledger'), findsOneWidget);
        expect(find.text('15.12 ZEC'), findsOneWidget);
        expect(find.text(truncatedAddress(_longAddress)), findsOneWidget);
        expect(cancelCount, 1);
        expect(rustApi.discardCalls, [(BigInt.one, 'test-send-flow')]);
        expect(operationService.checkpoints, isEmpty);

        signerResult.complete(_fakeSignatureBytes);
        await _flushRealAsync(tester);

        expect(find.byType(SendReviewScreen), findsOneWidget);
        expect(find.text('status-route'), findsNothing);
        expect(operationService.checkpoints, isEmpty);
        expect(rustApi.discardCalls, [(BigInt.one, 'test-send-flow')]);
      },
    );
  }

  testWidgets('Ledger cannot retry while device cancellation is pending', (
    tester,
  ) async {
    final cancellation = Completer<void>();
    var signerCalls = 0;
    addTearDown(() {
      if (!cancellation.isCompleted) cancellation.complete();
    });
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified'),
        bootstrap: _bootstrap(
          isHardware: true,
          hardwareSignerKind: HardwareSignerKind.ledger,
        ),
        ledgerSigner: (_) async {
          signerCalls++;
          throw StateError(_deviceRejected);
        },
        ledgerCanceller: () => cancellation.future,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm with Ledger'));
    await _flushRealAsync(tester);
    final queuedRetry = tester
        .widget<LedgerSigningModal>(find.byType(LedgerSigningModal))
        .onFailureAction!;
    await tester.tap(
      find.descendant(
        of: find.byType(LedgerSigningModal),
        matching: find.text('Cancel'),
      ),
    );
    await tester.pump();
    queuedRetry();
    await tester.pump();
    expect(signerCalls, 1);
    expect(
      tester
          .widget<LedgerSigningModal>(find.byType(LedgerSigningModal))
          .onFailureAction,
      isNull,
    );
    expect(rustApi.discardCalls, isEmpty);
    cancellation.complete();
    await _flushRealAsync(tester);
    expect(find.byType(LedgerSigningModal), findsNothing);
    expect(find.text('Confirm with Ledger'), findsOneWidget);
    expect(rustApi.discardCalls, [(BigInt.one, 'test-send-flow')]);
  });

  testWidgets('Ledger cancellation generation cannot affect the next request', (
    tester,
  ) async {
    final firstSignerResult = Completer<List<int>>();
    final secondSignerResult = Completer<List<int>>();
    final operationService = _FakeLedgerSignedOperationService();
    var signerCalls = 0;
    var cancelCount = 0;
    addTearDown(() {
      if (!firstSignerResult.isCompleted) {
        firstSignerResult.complete(_fakeSignatureBytes);
      }
      if (!secondSignerResult.isCompleted) {
        secondSignerResult.complete(_fakeSignatureBytes);
      }
    });

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified'),
        bootstrap: _bootstrap(
          isHardware: true,
          hardwareSignerKind: HardwareSignerKind.ledger,
        ),
        ledgerOperationService: operationService,
        ledgerSigner: (_) {
          signerCalls++;
          return signerCalls == 1
              ? firstSignerResult.future
              : secondSignerResult.future;
        },
        ledgerCanceller: () async => cancelCount++,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Confirm with Ledger'));
    await _flushRealAsync(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(LedgerSigningModal),
        matching: find.text('Cancel'),
      ),
    );
    await _flushRealAsync(tester);

    await tester.tap(find.text('Confirm with Ledger'));
    await _flushRealAsync(tester);
    expect(signerCalls, 2);

    firstSignerResult.complete(_fakeSignatureBytes);
    await _flushRealAsync(tester);
    expect(find.text('Sign transaction'), findsOneWidget);
    expect(operationService.checkpoints, isEmpty);

    secondSignerResult.complete(_fakeSignatureBytes);
    await _flushRealAsync(tester);
    expect(find.text('status-route'), findsOneWidget);
    expect(operationService.checkpoints, hasLength(1));
    expect(cancelCount, 1);
  });

  testWidgets(
    'Ledger cancellation drains creation before refreshing the review',
    (tester) async {
      final creationGate = Completer<void>();
      final syncNotifier = _FakeSyncNotifier();
      rustApi.createPcztGate = creationGate;
      addTearDown(() {
        if (!creationGate.isCompleted) creationGate.complete();
      });
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(addressType: 'unified'),
          bootstrap: _bootstrap(
            isHardware: true,
            hardwareSignerKind: HardwareSignerKind.ledger,
          ),
          syncNotifier: syncNotifier,
          ledgerSigner: (_) async => _fakeSignatureBytes,
          ledgerCanceller: () async {},
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm with Ledger'));
      await _flushRealAsync(tester);
      expect(rustApi.createPcztCalls, 1);
      await tester.tap(
        find.descendant(
          of: find.byType(LedgerSigningModal),
          matching: find.text('Cancel'),
        ),
      );
      await _flushRealAsync(tester);
      expect(rustApi.discardCalls, isEmpty);
      expect(
        find.descendant(
          of: find.byType(LedgerSigningModal),
          matching: find.text('Cancelling…'),
        ),
        findsOneWidget,
      );
      creationGate.complete();
      await _flushRealAsync(tester);
      expect(rustApi.discardCalls, [(BigInt.one, 'test-send-flow')]);
      expect(syncNotifier.lastPrepareHardwareKeys, isFalse);
      expect(find.byType(LedgerSigningModal), findsNothing);
      expect(find.text('Confirm with Ledger'), findsOneWidget);
      await tester.tap(find.text('Confirm with Ledger'));
      await _flushRealAsync(tester);
      expect(rustApi.createdProposalIds, [BigInt.one, BigInt.two]);
      expect(find.text('status-route'), findsOneWidget);
    },
  );

  group('the signer over another flow', () {
    late List<Object> signed;
    late int cancelled;

    setUp(() {
      signed = [];
      cancelled = 0;
    });

    Future<_FakeLedgerSignedOperationService> pump(
      WidgetTester tester,
      HardwareSignerKind signer, {
      Future<List<int>>? approval,
      Completer<void>? saving,
    }) async {
      final service = _FakeLedgerSignedOperationService()
        ..checkpointGate = saving;
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(
            addressType: 'unified',
            flowKind: SendFlowKind.poolMigration,
          ),
          bootstrap: _bootstrap(isHardware: true, hardwareSignerKind: signer),
          ledgerOperationService: service,
          ledgerSigner: (_) async => approval ?? _fakeSignatureBytes,
          ledgerCanceller: () async {},
          review: (args) => SendReviewScreen.signer(
            args: args,
            hostReview: const Text('host-review'),
            onCancelled: () => cancelled++,
            onSigned: signed.add,
          ),
        ),
      );
      await _flushRealAsync(tester);
      expect(find.text('host-review'), findsOneWidget);
      return service;
    }

    testWidgets('returns what a Keystone signed', (tester) async {
      await pump(tester, HardwareSignerKind.keystone);
      await tester.tap(find.text('Get signature'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('keystone-scan-route'));
      await tester.pumpAndSettle();

      final payload = signed.single as KeystoneBroadcastArgs;
      expect(payload.pcztWithProofs.single, _fakeProofsBytes);
      expect(payload.pcztWithSignatures.single, _fakeSignatureBytes);
      expect(find.text('status-route'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(rustApi.discardCalls, isEmpty);
      expect(cancelled, 0);
    });

    testWidgets('returns what a Ledger signed once it is saved', (
      tester,
    ) async {
      final service = await pump(tester, HardwareSignerKind.ledger);
      final payload = signed.single as LedgerBroadcastArgs;
      expect(payload.operationId, service.checkpoints.single.operationId);
      expect(find.text('status-route'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(rustApi.discardCalls, isEmpty);
      expect(cancelled, 0);
    });

    for (final signer in HardwareSignerKind.values) {
      testWidgets('releases the proposal when ${signer.name} is cancelled', (
        tester,
      ) async {
        final approval = Completer<List<int>>();
        addTearDown(() => approval.complete(_fakeSignatureBytes));
        await pump(tester, signer, approval: approval.future);
        await tester.tap(find.text('Cancel'));
        await _flushRealAsync(tester);

        expect(cancelled, 1);
        expect(signed, isEmpty);
        expect(rustApi.discardCalls, [(BigInt.one, 'test-send-flow')]);
        expect(find.text('host-review'), findsOneWidget);
      });
    }

    testWidgets('keeps the notes of a Ledger transaction it is saving', (
      tester,
    ) async {
      final saving = Completer<void>();
      final service = await pump(
        tester,
        HardwareSignerKind.ledger,
        saving: saving,
      );
      expect(service.checkpoints, hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
      saving.complete();
      await _flushRealAsync(tester);
      expect(rustApi.discardCalls, isEmpty);
      expect(cancelled, 0);
      expect(signed, isEmpty);
    });

    testWidgets('leaves a new transaction to that flow', (tester) async {
      rustApi.createPcztError = StateError('proposal not found');
      await pump(tester, HardwareSignerKind.ledger);
      await tester.tap(find.text('Create new transaction'));
      await _flushRealAsync(tester);

      expect(cancelled, 1);
      expect(find.text('send-route'), findsNothing);
    });
  });

  testWidgets('Ledger expired proposal requires a new transaction', (
    tester,
  ) async {
    final operationService = _FakeLedgerSignedOperationService();
    var signerCalls = 0;
    rustApi.createPcztError = StateError('proposal not found');

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified'),
        bootstrap: _bootstrap(
          isHardware: true,
          hardwareSignerKind: HardwareSignerKind.ledger,
        ),
        ledgerOperationService: operationService,
        ledgerSigner: (_) async {
          signerCalls++;
          return _fakeSignatureBytes;
        },
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Confirm with Ledger'));
    await _flushRealAsync(tester);

    expect(find.text('Transaction expired'), findsOneWidget);
    expect(find.text('Create new transaction'), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
    expect(signerCalls, 0);
    expect(operationService.checkpoints, isEmpty);

    await tester.tap(find.text('Create new transaction'));
    await tester.pumpAndSettle();

    expect(find.text('send-route'), findsOneWidget);
    expect(rustApi.discardCalls, [(BigInt.one, 'test-send-flow')]);
  });

  testWidgets('Ledger upgrade hold shows the hold copy, not the device', (
    tester,
  ) async {
    final operationService = _FakeLedgerSignedOperationService();
    var signerCalls = 0;
    rustApi.createPcztError = StateError(
      "Transactions can't be sent this close to the network upgrade. "
      'Try again after it activates.',
    );

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified'),
        bootstrap: _bootstrap(
          isHardware: true,
          hardwareSignerKind: HardwareSignerKind.ledger,
        ),
        ledgerOperationService: operationService,
        ledgerSigner: (_) async {
          signerCalls++;
          return _fakeSignatureBytes;
        },
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Confirm with Ledger'));
    await _flushRealAsync(tester);

    expect(find.text('Paused for network upgrade'), findsOneWidget);
    expect(find.text(networkUpgradeHoldText(testL10n)), findsOneWidget);
    expect(find.textContaining('Check your device'), findsNothing);
    expect(find.text('Ledger signing failed'), findsNothing);
    expect(find.text('Create new transaction'), findsNothing);
    expect(find.text('New transaction required'), findsNothing);
    expect(find.text('Try again'), findsNothing);
    expect(signerCalls, 0);
    expect(operationService.checkpoints, isEmpty);
  });

  testWidgets('Ledger checkpoint retry preserves bytes without re-signing', (
    tester,
  ) async {
    final operationService = _FakeLedgerSignedOperationService()
      ..failuresRemaining = 1;
    var signerCalls = 0;

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified'),
        bootstrap: _bootstrap(
          isHardware: true,
          hardwareSignerKind: HardwareSignerKind.ledger,
        ),
        ledgerOperationService: operationService,
        ledgerSigner: (_) async {
          signerCalls++;
          return _fakeSignatureBytes;
        },
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Confirm with Ledger'));
    await _flushRealAsync(tester);

    expect(find.text('Could not save signed transaction'), findsOneWidget);
    expect(find.text('Retry saving'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(LedgerSigningModal),
        matching: find.text('Cancel'),
      ),
      findsNothing,
    );
    expect(signerCalls, 1);
    expect(operationService.checkpoints, hasLength(1));

    await tester.tap(find.text('Retry saving'));
    await _flushRealAsync(tester);

    expect(find.text('status-route'), findsOneWidget);
    expect(signerCalls, 1);
    expect(rustApi.createPcztCalls, 1);
    expect(rustApi.redactPcztCalls, 1);
    expect(rustApi.addProofsCalls, 1);
    expect(operationService.checkpoints, hasLength(2));
    expect(
      operationService.checkpoints.map((checkpoint) => checkpoint.operationId),
      everyElement('send:test-account:test-send-flow'),
    );
    expect(
      operationService.checkpoints.map((checkpoint) => checkpoint.accountUuid),
      everyElement('test-account'),
    );
    expect(
      operationService.checkpoints.map((checkpoint) => checkpoint.kind),
      everyElement(LedgerSignedOperationKind.send),
    );
    expect(
      operationService.checkpoints.map((checkpoint) => checkpoint.proofs),
      everyElement(_fakeProofsBytes),
    );
    expect(
      operationService.checkpoints.map((checkpoint) => checkpoint.signatures),
      everyElement(_fakeSignatureBytes),
    );
  });

  testWidgets('Ledger checkpoint integrity failure blocks every retry', (
    tester,
  ) async {
    final operationService = _FakeLedgerSignedOperationService()
      ..failuresRemaining = 1
      ..checkpointError = const ApiWalletError(
        code: ApiWalletErrorCode.ledgerOperationTerminal,
        message:
            'Ledger operation op-1 is already checkpointed with different data',
      );
    var signerCalls = 0;

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified'),
        bootstrap: _bootstrap(
          isHardware: true,
          hardwareSignerKind: HardwareSignerKind.ledger,
        ),
        ledgerOperationService: operationService,
        ledgerSigner: (_) async {
          signerCalls++;
          return _fakeSignatureBytes;
        },
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Confirm with Ledger'));
    await _flushRealAsync(tester);

    expect(find.text('Signed transaction needs attention'), findsOneWidget);
    expect(find.text('Retry saving'), findsNothing);
    expect(find.text('Try again'), findsNothing);
    expect(
      find.descendant(
        of: find.byType(LedgerSigningModal),
        matching: find.text('Cancel'),
      ),
      findsNothing,
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.binding.handlePopRoute();
    await tester.pump();

    expect(find.text('Signed transaction needs attention'), findsOneWidget);
    expect(signerCalls, 1);
    expect(operationService.checkpoints, hasLength(1));
    expect(rustApi.discardCalls, isEmpty);
  });

  testWidgets('Ledger saving state cannot be dismissed after signature', (
    tester,
  ) async {
    final checkpointGate = Completer<void>();
    final operationService = _FakeLedgerSignedOperationService()
      ..checkpointGate = checkpointGate;
    var cancelCount = 0;
    addTearDown(() {
      if (!checkpointGate.isCompleted) checkpointGate.complete();
    });

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified'),
        bootstrap: _bootstrap(
          isHardware: true,
          hardwareSignerKind: HardwareSignerKind.ledger,
        ),
        ledgerOperationService: operationService,
        ledgerSigner: (_) async => _fakeSignatureBytes,
        ledgerCanceller: () async => cancelCount++,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Confirm with Ledger'));
    await _flushRealAsync(tester);
    expect(find.text('Sign transaction'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(LedgerSigningModal),
        matching: find.text('Cancel'),
      ),
      findsNothing,
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.binding.handlePopRoute();
    final overlayRect = tester.getRect(find.byType(AppPaneModalOverlay));
    await tester.tapAt(overlayRect.topLeft + const Offset(8, 8));
    await tester.pump();

    expect(find.text('Sign transaction'), findsOneWidget);
    expect(find.text('send-route'), findsNothing);
    expect(cancelCount, 0);
    expect(rustApi.discardCalls, isEmpty);

    checkpointGate.complete();
    await _flushRealAsync(tester);
    expect(find.text('status-route'), findsOneWidget);
  });

  testWidgets('Ledger Sapling parameter cancellation returns to review', (
    tester,
  ) async {
    var signerCalls = 0;

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified', needsSaplingParams: true),
        bootstrap: _bootstrap(
          isHardware: true,
          hardwareSignerKind: HardwareSignerKind.ledger,
        ),
        ledgerSigner: (_) async {
          signerCalls++;
          return _fakeSignatureBytes;
        },
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Confirm with Ledger'));
    await _flushRealAsync(tester);
    expect(find.byType(SaplingParamsPrompt), findsOneWidget);

    await tester.tap(
      find.descendant(
        of: find.byType(SaplingParamsPrompt),
        matching: find.text('Cancel'),
      ),
    );
    await _flushRealAsync(tester);

    expect(find.byType(SaplingParamsPrompt), findsNothing);
    expect(find.byType(LedgerSigningModal), findsNothing);
    expect(find.byType(SendReviewScreen), findsOneWidget);
    expect(find.text('Confirm with Ledger'), findsOneWidget);
    expect(signerCalls, 0);
    expect(rustApi.discardCalls, isEmpty);
  });

  testWidgets('Ledger review survives route replay while signing waits', (
    tester,
  ) async {
    final args = _reviewArgs(addressType: 'unified');
    final statusExtras = <Object?>[];
    final signerResult = Completer<List<int>>();
    addTearDown(() {
      if (!signerResult.isCompleted) {
        signerResult.complete(_fakeSignatureBytes);
      }
    });

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        args,
        productionReviewRoute: true,
        bootstrap: _bootstrap(
          isHardware: true,
          hardwareSignerKind: HardwareSignerKind.ledger,
        ),
        statusExtras: statusExtras,
        ledgerSigner: (_) => signerResult.future,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Confirm with Ledger'));
    await _flushRealAsync(tester);
    expect(find.byType(LedgerSigningModal), findsOneWidget);

    final reviewContext = tester.element(find.byType(SendReviewScreen));
    ProviderScope.containerOf(
      reviewContext,
    ).read(sendStatusRoutePayloadProvider.notifier).retain(args);
    GoRouter.of(
      reviewContext,
    ).go('/send/review?flow=${args.sendFlowId}&replayed=1');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(SendReviewScreen), findsOneWidget);
    expect(find.byType(LedgerSigningModal), findsOneWidget);
    expect(find.text('send-route'), findsNothing);

    signerResult.complete(_fakeSignatureBytes);
    await _flushRealAsync(tester);

    expect(find.text('status-route'), findsOneWidget);
    expect(statusExtras.single, isA<LedgerBroadcastArgs>());
  });

  testWidgets('cancelling a later batch returns to recheck pending outputs', (
    tester,
  ) async {
    final args = _reviewArgs(
      addressType: 'unified',
      flowKind: SendFlowKind.consolidation,
      consolidationTargetNotesMax: 29,
      consolidationPriorPendingOutputsCount: 1,
    );
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        args,
        bootstrap: _bootstrap(isHardware: true),
        initialLocation: '/send',
        productionReviewRoute: true,
      ),
    );
    await tester.pumpAndSettle();
    final composer = tester.element(find.text('send-route'));
    final result = GoRouter.of(composer).push<ConsolidationReviewResult>(
      sendReviewRouteLocation(args.sendFlowId),
      extra: args,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm with Keystone'));
    await _flushRealAsync(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(AirgappedSigningModal),
        matching: find.text('Cancel'),
      ),
    );
    await _flushRealAsync(tester);
    await tester.pumpAndSettle();
    expect(tester.element(find.text('send-route')), same(composer));
    expect(await result, isNull);
    expect(rustApi.discardCalls, [(args.proposalId, args.sendFlowId)]);
    expect(rustApi.proposedConsolidationCalls, isEmpty);
  });

  testWidgets('consolidation returns the signed batch to the same composer', (
    tester,
  ) async {
    final args = _reviewArgs(
      addressType: 'unified',
      flowKind: SendFlowKind.consolidation,
      consolidationTargetNotesMax: 29,
      consolidationPriorPendingOutputsCount: 1,
    );
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        args,
        bootstrap: _bootstrap(isHardware: true),
        initialLocation: '/send',
        productionReviewRoute: true,
      ),
    );
    await tester.pumpAndSettle();
    final composer = tester.element(find.text('send-route'));
    final router = GoRouter.of(composer);
    final result = router.push<ConsolidationReviewResult>(
      sendReviewRouteLocation(args.sendFlowId),
      extra: args,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm with Keystone'));
    await _flushRealAsync(tester);
    await tester.tap(find.text('Get signature'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('keystone-scan-route'));
    await tester.pumpAndSettle();
    expect(find.text('status-route'), findsOneWidget);
    router.pop(SendBroadcastPhase.succeeded);
    await tester.pumpAndSettle();
    expect(tester.element(find.text('send-route')), same(composer));
    expect(await result, (args: args, phase: SendBroadcastPhase.succeeded));
  });

  testWidgets('Keystone status survives a router refresh after handoff', (
    tester,
  ) async {
    final routerRefresh = ChangeNotifier();
    addTearDown(routerRefresh.dispose);
    final statusExtras = <Object?>[];

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified'),
        bootstrap: _bootstrap(isHardware: true),
        statusExtras: statusExtras,
        routerRefresh: routerRefresh,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Confirm with Keystone'));
    await _flushRealAsync(tester);
    await tester.tap(find.text('Get signature'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('keystone-scan-route'));
    await tester.pumpAndSettle();

    expect(find.text('status-route'), findsOneWidget);
    expect(statusExtras.last, isA<KeystoneBroadcastArgs>());

    routerRefresh.notifyListeners();
    await tester.pumpAndSettle();

    expect(find.text('status-route'), findsOneWidget);
    expect(find.text('send-route'), findsNothing);
    expect(statusExtras.last, isA<KeystoneBroadcastArgs>());
  });

  test('retained status payload cannot restore a different send flow', () {
    final reviewArgs = _reviewArgs(addressType: 'unified');
    final retained = KeystoneBroadcastArgs(
      reviewArgs: reviewArgs,
      pcztWithProofs: [_fakeProofsBytes],
      pcztWithSignatures: [_fakeSignatureBytes],
    );

    expect(
      resolveSendStatusRoutePayload(
        routePayload: null,
        retainedPayload: retained,
        sendFlowId: 'different-send-flow',
      ),
      isNull,
    );
  });

  test('retained review payload restores only its matching send flow', () {
    final reviewArgs = _reviewArgs(addressType: 'unified');

    expect(
      resolveSendReviewRoutePayload(
        routePayload: null,
        retainedPayload: reviewArgs,
        sendFlowId: reviewArgs.sendFlowId,
      ),
      same(reviewArgs),
    );
    expect(
      resolveSendReviewRoutePayload(
        routePayload: null,
        retainedPayload: reviewArgs,
        sendFlowId: 'different-send-flow',
      ),
      isNull,
    );
  });

  test('retained Ledger payload restores only its matching send flow', () {
    final reviewArgs = _reviewArgs(addressType: 'unified');
    final retained = LedgerBroadcastArgs(
      reviewArgs: reviewArgs,
      operationId: 'send:test-account:${reviewArgs.sendFlowId}',
    );

    expect(
      resolveSendStatusRoutePayload(
        routePayload: null,
        retainedPayload: retained,
        sendFlowId: reviewArgs.sendFlowId,
      ),
      same(retained),
    );
    expect(
      resolveSendStatusRoutePayload(
        routePayload: null,
        retainedPayload: retained,
        sendFlowId: 'different-send-flow',
      ),
      isNull,
    );
  });

  test('status route observer clears payload when the route is removed', () {
    var clearCount = 0;
    final observer = SendStatusRoutePayloadObserver(
      onLeaveStatus: () => clearCount++,
    );
    final statusRoute = MaterialPageRoute<void>(
      settings: const RouteSettings(name: '/send/status'),
      builder: (_) => const SizedBox.shrink(),
    );

    observer.didRemove(statusRoute, null);

    expect(clearCount, 1);
  });

  testWidgets('status payload cleanup waits until navigation finishes', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(sendStatusRoutePayloadProvider.notifier);
    final payload = _reviewArgs(addressType: 'unified');
    notifier.retain(payload);

    notifier.clearAfterNavigation();

    expect(container.read(sendStatusRoutePayloadProvider), same(payload));
    await tester.pump(const Duration(milliseconds: 1));
    expect(container.read(sendStatusRoutePayloadProvider), isNull);
  });

  testWidgets('deferred cleanup preserves a newer send flow', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(sendStatusRoutePayloadProvider.notifier);
    final previousPayload = _reviewArgs(addressType: 'unified');
    final nextPayload = _reviewArgs(addressType: 'transparent');
    notifier.retain(previousPayload);

    notifier.clearAfterNavigation();
    notifier.retain(nextPayload);
    await tester.pump(const Duration(milliseconds: 1));

    expect(container.read(sendStatusRoutePayloadProvider), same(nextPayload));
  });

  testWidgets('status back navigation clears payload without a build error', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(sendStatusRoutePayloadProvider.notifier);
    final payload = _reviewArgs(addressType: 'unified');
    notifier.retain(payload);
    final router = GoRouter(
      initialLocation: '/send/status?flow=${payload.sendFlowId}',
      observers: [
        SendStatusRoutePayloadObserver(
          onLeaveStatus: notifier.clearAfterNavigation,
        ),
      ],
      routes: [
        GoRoute(path: '/home', builder: (_, _) => const Text('home-route')),
        GoRoute(
          path: '/send/status',
          builder: (context, _) => TextButton(
            onPressed: () => context.go('/home'),
            child: const Text('back-home'),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('back-home'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('home-route'), findsOneWidget);
    expect(container.read(sendStatusRoutePayloadProvider), isNull);
  });

  test(
    'status route observer preserves payload for same-route replacement',
    () {
      var clearCount = 0;
      final observer = SendStatusRoutePayloadObserver(
        onLeaveStatus: () => clearCount++,
      );
      MaterialPageRoute<void> statusRoute() => MaterialPageRoute<void>(
        settings: const RouteSettings(name: '/send/status'),
        builder: (_) => const SizedBox.shrink(),
      );

      observer.didReplace(oldRoute: statusRoute(), newRoute: statusRoute());

      expect(clearCount, 0);
    },
  );

  testWidgets('Keystone reject while preparing discards the proposal', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        _reviewArgs(addressType: 'unified'),
        bootstrap: _bootstrap(isHardware: true),
      ),
    );
    await tester.pumpAndSettle();

    // Cancel before the PCZT preparation consumed the proposal (real-IO
    // futures are still pending at this point). The review screen behind the
    // scrim has its own Cancel, so scope the tap to the modal.
    await tester.tap(find.text('Confirm with Keystone'));
    await tester.pump();
    await tester.tap(
      find.descendant(
        of: find.byType(AirgappedSigningModal),
        matching: find.text('Cancel'),
      ),
    );
    await _flushRealAsync(tester);
    await tester.pumpAndSettle();

    expect(find.text('send-route'), findsNothing);
    expect(find.text('Review send'), findsOneWidget);
    expect(find.byType(AirgappedSigningModal), findsNothing);
    expect(rustApi.discardCalls, hasLength(1));
    expect(rustApi.createPcztCalls, 0);
  });

  testWidgets(
    'cancelling only signature scanning keeps the signing request live',
    (tester) async {
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(addressType: 'unified'),
          bootstrap: _bootstrap(isHardware: true),
          cancelScan: true,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm with Keystone'));
      await _flushRealAsync(tester);
      await tester.tap(find.text('Get signature'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('keystone-scan-route'));
      await tester.pumpAndSettle();
      expect(find.byType(AirgappedSigningModal), findsOneWidget);
      expect(find.text('Get signature'), findsOneWidget);
      expect(rustApi.discardCalls, isEmpty);
      expect(rustApi.createPcztCalls, 1);
    },
  );

  testWidgets(
    'Keystone cancellation blocks late preparation until release finishes',
    (tester) async {
      final released = Completer<void>();
      rustApi.discardCompleter = released;
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(addressType: 'unified'),
          bootstrap: _bootstrap(isHardware: true),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm with Keystone'));
      await tester.pump();
      await tester.tap(
        find.descendant(
          of: find.byType(AirgappedSigningModal),
          matching: find.text('Cancel'),
        ),
      );
      await _flushRealAsync(tester);
      expect(find.text('send-route'), findsNothing);
      expect(find.text('Cancelling…'), findsWidgets);
      expect(rustApi.createPcztCalls, 0);
      expect(rustApi.discardCalls, hasLength(1));
      expect(
        tester
            .widget<AirgappedSigningModal>(find.byType(AirgappedSigningModal))
            .onPrimary,
        isNull,
      );
      released.complete();
      await _flushRealAsync(tester);
      await tester.pumpAndSettle();
      expect(find.text('send-route'), findsNothing);
      expect(find.text('Review send'), findsOneWidget);
      expect(find.byType(AirgappedSigningModal), findsNothing);
    },
  );

  testWidgets(
    'Vault deposit signs the reviewed proposal before entering status',
    (tester) async {
      final extras = <Object?>[];
      final args = _reviewArgs(
        addressType: 'quantum_safe',
        flowKind: SendFlowKind.quantumSafeMoveIn,
      );
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          args,
          bootstrap: _bootstrap(isHardware: true),
          statusExtras: extras,
          useFallback: true,
          vault: true,
        ),
      );
      await tester.pumpAndSettle();
      tester
          .widget<QuantumVaultReviewView>(find.byType(QuantumVaultReviewView))
          .onConfirm!();
      await tester.pump();
      await _flushRealAsync(tester);
      expect(rustApi.pcztUrls, ['https://fallback.example:443']);
      expect(extras, isEmpty);
      expect(find.byType(AirgappedSigningModal), findsOneWidget);
      // Without a Material the text falls back to the debug underline.
      final title = tester.widget<RichText>(
        find.descendant(
          of: find.text('Confirm with Keystone'),
          matching: find.byType(RichText),
        ),
      );
      expect(title.text.style?.decoration, isNot(TextDecoration.underline));
      expect(
        tester.getRect(find.byType(AppPaneModalOverlay)),
        tester.getRect(find.byType(AppDesktopPane)),
      );
      await tester.tap(find.text('Get signature'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('keystone-scan-route'));
      await tester.pumpAndSettle();
      final signed = extras.last as KeystoneBroadcastArgs;
      expect(signed.reviewArgs, same(args));
      expect(signed.quantumSafe, isTrue);
      expect(signed.pcztWithSignatures.single, _fakeSignatureBytes);
      expect(rustApi.discardCalls, isEmpty);
    },
  );

  for (final optIn in [false, true]) {
    testWidgets(
      'Vault payment to TEX signs both transactions before entering status (opt-in=$optIn)',
      (tester) async {
        final extras = <Object?>[];
        final args = _reviewArgs(
          addressType: optIn ? 'transparent' : 'tex',
          address: optIn ? _transparentAddress : _texAddress,
          requiresTransparentInputs: optIn,
          fundingPool: 'quantum_safe_only',
        );
        expect(args.vaultTex, isTrue);
        expect(args.usesTexFlow, isFalse);
        await _setDesktopViewport(tester);
        await tester.pumpWidget(
          _harness(
            args,
            bootstrap: _bootstrap(isHardware: true),
            statusExtras: extras,
            vault: true,
          ),
        );
        await tester.pumpAndSettle();
        tester
            .widget<QuantumVaultReviewView>(find.byType(QuantumVaultReviewView))
            .onConfirm!();
        await tester.pump();
        await _flushRealAsync(tester);
        for (var round = 0; round < 2; round++) {
          expect(extras, isEmpty);
          if (optIn && round == 0) {
            rustApi.requestFailure = ApiWalletErrorCode.retryAfterRecovery;
          }
          await tester.tap(find.text('Get signature'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('keystone-scan-route'));
          await tester.pumpAndSettle();
          await _flushRealAsync(tester);
          await tester.pumpAndSettle();
          if (optIn && round == 0) {
            expect(rustApi.discardCalls, isEmpty);
            rustApi.requestFailure = null;
            await tester.tap(find.text('Retry'));
            await _flushRealAsync(tester);
            await tester.pumpAndSettle();
            expect(find.text('keystone-scan-route'), findsNothing);
          }
        }
        expect(rustApi.texRequests, [_fakeSignatureBytes]);
        final signed = extras.last as KeystoneBroadcastArgs;
        expect(signed.quantumSafe, isTrue);
        expect(signed.pcztWithSignatures, [
          _fakeSignatureBytes,
          _fakeSignatureBytes,
        ]);
      },
    );
  }

  testWidgets(
    'Keystone cancel then re-sign hands off the fresh proposal and fee',
    (tester) async {
      final statusExtras = <Object?>[];
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          _reviewArgs(addressType: 'unified'),
          bootstrap: _bootstrap(isHardware: true),
          statusExtras: statusExtras,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Confirm with Keystone'));
      await _flushRealAsync(tester);
      expect(rustApi.createPcztCalls, 1);

      await tester.tap(
        find.descendant(
          of: find.byType(AirgappedSigningModal),
          matching: find.text('Cancel'),
        ),
      );
      await _flushRealAsync(tester);
      await tester.pumpAndSettle();

      expect(find.text('send-route'), findsNothing);
      expect(find.text('Review send'), findsOneWidget);
      expect(find.byType(AirgappedSigningModal), findsNothing);
      // createPcztFromProposal consumes the replayable proposal but retains
      // its owner-scoped DB input lock until the hardware flow finishes.
      expect(rustApi.discardCalls, [(BigInt.one, 'test-send-flow')]);
      expect(find.text('0.0002 ZEC'), findsOneWidget);
      await tester.tap(find.text('Confirm with Keystone'));
      await _flushRealAsync(tester);
      expect(rustApi.createdProposalIds, [BigInt.one, BigInt.two]);
      expect(find.text('Get signature'), findsOneWidget);
      await tester.tap(find.text('Get signature'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('keystone-scan-route'));
      await tester.pumpAndSettle();
      final handoff = statusExtras.last as KeystoneBroadcastArgs;
      expect(handoff.reviewArgs.proposalId, BigInt.two);
      expect(handoff.reviewArgs.feeZatoshi, BigInt.from(20000));
    },
  );
}

AppSidebarItem _sidebarItem(WidgetTester tester, String label) {
  return tester.widget<AppSidebarItem>(
    find.ancestor(of: find.text(label), matching: find.byType(AppSidebarItem)),
  );
}

Future<void> _setDesktopViewport(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(1080, 720));
  addTearDown(() async {
    await tester.binding.setSurfaceSize(null);
  });
}

/// Lets real-IO futures (wallet DB path, Sapling params status) resolve —
/// they cannot complete inside the FakeAsync test zone on their own.
/// Several rounds because the chain interleaves real-IO awaits with
/// fake-zone microtasks that only run during pump; bounded pumps because
/// repeating loader animations would hang pumpAndSettle.
Future<void> _flushRealAsync(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 300));
  }
}

/// Everything a `SendReviewScreen` needs from providers, shared by the fixed
/// harness below and by the router harness that drives the real `/send/review`
/// page builder.
List<Override> _harnessOverrides({
  AppBootstrapState? bootstrap,
  AddressBookRepository? addressBookRepository,
  _FakeSyncNotifier? syncNotifier,
}) => [
  appBootstrapProvider.overrideWithValue(bootstrap ?? _bootstrap()),
  zecMarketDataSourceProvider.overrideWithValue(const _FakeMarketDataSource()),
  zecMarketDataCacheProvider.overrideWithValue(FakeZecMarketDataCache()),
  addressBookRepositoryProvider.overrideWithValue(
    addressBookRepository ?? _FakeAddressBookRepository(),
  ),
  syncProvider.overrideWith(() => syncNotifier ?? _FakeSyncNotifier()),
  ironwoodMigrationCoordinatorProvider.overrideWith(
    _FakeMigrationCoordinator.new,
  ),
];

/// Drives [router] — built from the app's own `/send/review` page builder — so
/// a test can navigate onto the route twice the way the payment-request card
/// does.
Widget _routerHarness(GoRouter router) => ProviderScope(
  overrides: _harnessOverrides(),
  child: MaterialApp.router(
    localizationsDelegates: appLocalizationsDelegates,
    routerConfig: router,
    builder: (_, child) => AppTheme(data: AppThemeData.light, child: child!),
  ),
);

Widget _harness(
  SendReviewArgs args, {
  AppBootstrapState? bootstrap,
  AddressBookRepository? addressBookRepository,
  List<Object?>? statusExtras,
  List<Object?>? scanExtras,
  Listenable? routerRefresh,
  Future<List<int>> Function(List<int> pcztBytes)? ledgerSigner,
  LedgerOperationCanceller? ledgerCanceller,
  LedgerSignedOperationService? ledgerOperationService,
  _FakeSyncNotifier? syncNotifier,
  bool cancelScan = false,
  bool vault = false,
  VaultPayment? vaultPayment,
  RpcEndpointFailoverNotifier? endpoint,
  bool productionReviewRoute = false,
  String initialLocation = '/send/review',
  bool useFallback = false,
  Widget Function(SendReviewArgs args)? review,
}) {
  final router = GoRouter(
    initialLocation: initialLocation == '/send/review'
        ? sendReviewRouteLocation(args.sendFlowId)
        : initialLocation,
    initialExtra: args,
    refreshListenable: routerRefresh,
    routes: [
      GoRoute(path: '/home', builder: (_, _) => const Text('home-route')),
      GoRoute(path: '/unlock', builder: (_, _) => const Text('unlock-route')),
      GoRoute(path: '/send', builder: (_, _) => const Text('send-route')),
      GoRoute(
        path: '/donation',
        builder: (_, _) => const Text('donation-route'),
      ),
      GoRoute(
        path: '/send/review',
        pageBuilder: productionReviewRoute ? buildDesktopSendReviewPage : null,
        builder: productionReviewRoute
            ? null
            : (context, state) => switch (resolveSendReviewRoutePayload(
                routePayload:
                    state.extra ??
                    (state.uri.queryParameters['flow'] == null ? args : null),
                retainedPayload: ProviderScope.containerOf(
                  context,
                ).read(sendStatusRoutePayloadProvider),
                sendFlowId: state.uri.queryParameters['flow'],
              )) {
                SendReviewArgs resolved =>
                  review != null
                      ? review(resolved)
                      : vault
                      ? QuantumVaultReviewRoute(args: resolved)
                      : SendReviewScreen(args: resolved),
                _ => const Text('send-route'),
              },
      ),
      GoRoute(
        path: '/send/keystone/scan',
        builder: (context, state) {
          scanExtras?.add(state.extra);
          return GestureDetector(
            onTap: () => context.pop(
              cancelScan ? null : Uint8List.fromList(_fakeSignatureBytes),
            ),
            child: const Text('keystone-scan-route'),
          );
        },
      ),
      GoRoute(
        path: '/send/status',
        builder: (context, state) {
          final resolved = resolveSendStatusRoutePayload(
            routePayload: state.extra,
            retainedPayload: ProviderScope.containerOf(
              context,
            ).read(sendStatusRoutePayloadProvider),
            sendFlowId: state.uri.queryParameters['flow'],
          );
          statusExtras?.add(resolved);
          if (resolved is VaultSignedReview) {
            return SendStatusScreen(args: resolved);
          }
          if (resolved is! SendReviewArgs &&
              resolved is! KeystoneBroadcastArgs &&
              resolved is! LedgerBroadcastArgs) {
            return const Text('send-route');
          }
          return const Text('status-route');
        },
      ),
    ],
  );

  return ProviderScope(
    overrides: [
      ..._harnessOverrides(
        bootstrap: bootstrap,
        addressBookRepository: addressBookRepository,
        syncNotifier: syncNotifier,
      ),
      if (vault) bonsaiHardwareEnabledProvider.overrideWithValue(true),
      if (vaultPayment != null)
        vaultSignerProvider.overrideWithValue(
          (ref, {required accountUuid, required open, valid, guidance}) async =>
              vaultPayment,
        ),
      if (endpoint != null)
        rpcEndpointFailoverProvider.overrideWith(() => endpoint),
      if (useFallback)
        rpcEndpointFailoverProvider.overrideWith(_FallbackRoute.new),
      if (ledgerSigner != null)
        ledgerPcztSignerProvider.overrideWith(
          (ref) => (accountUuid, pcztBytes) {
            ref.read(ledgerSigningProgressProvider.notifier).begin(accountUuid)(
              'reviewing',
            );
            return ledgerSigner(pcztBytes);
          },
        ),
      if (ledgerCanceller != null)
        ledgerOperationCancellerProvider.overrideWithValue(ledgerCanceller),
      ledgerSignedOperationServiceProvider.overrideWithValue(
        ledgerOperationService ?? _FakeLedgerSignedOperationService(),
      ),
    ],
    child: MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: router,
      builder: (_, child) => AppTheme(data: AppThemeData.light, child: child!),
    ),
  );
}

class _LedgerCheckpoint {
  const _LedgerCheckpoint({
    required this.operationId,
    required this.accountUuid,
    required this.kind,
    required this.proofs,
    required this.signatures,
  });

  final String operationId;
  final String accountUuid;
  final LedgerSignedOperationKind kind;
  final List<int> proofs;
  final List<int> signatures;
}

class _LedgerBatchCheckpoint {
  const _LedgerBatchCheckpoint({
    required this.operationId,
    required this.accountUuid,
    required this.kind,
    required this.proofs,
    required this.signatures,
  });

  final String operationId;
  final String accountUuid;
  final LedgerSignedOperationKind kind;
  final List<List<int>> proofs;
  final List<List<int>> signatures;
}

class _FakeLedgerSignedOperationService
    implements
        LedgerSignedOperationService,
        LedgerSignedOperationBatchCheckpointService {
  final checkpoints = <_LedgerCheckpoint>[];
  final batchCheckpoints = <_LedgerBatchCheckpoint>[];
  int failuresRemaining = 0;
  Object checkpointError = StateError('checkpoint failed');
  Completer<void>? checkpointGate;

  @override
  Future<String?> checkpoint({
    required String operationId,
    required String accountUuid,
    required LedgerSignedOperationKind kind,
    required List<int> pcztWithProofsBytes,
    required List<int> pcztWithSignaturesBytes,
    String? externalRef,
  }) async {
    checkpoints.add(
      _LedgerCheckpoint(
        operationId: operationId,
        accountUuid: accountUuid,
        kind: kind,
        proofs: [...pcztWithProofsBytes],
        signatures: [...pcztWithSignaturesBytes],
      ),
    );
    final gate = checkpointGate;
    if (gate != null) await gate.future;
    if (failuresRemaining > 0) {
      failuresRemaining--;
      throw checkpointError;
    }
    return 'recipient';
  }

  @override
  Future<String?> checkpointBatch({
    required String operationId,
    required String accountUuid,
    required LedgerSignedOperationKind kind,
    required List<List<int>> pcztsWithProofs,
    required List<List<int>> pcztsWithSignatures,
    String? externalRef,
  }) async {
    batchCheckpoints.add(
      _LedgerBatchCheckpoint(
        operationId: operationId,
        accountUuid: accountUuid,
        kind: kind,
        proofs: pcztsWithProofs.map((pczt) => [...pczt]).toList(),
        signatures: pcztsWithSignatures.map((pczt) => [...pczt]).toList(),
      ),
    );
    final gate = checkpointGate;
    if (gate != null) await gate.future;
    if (failuresRemaining > 0) {
      failuresRemaining--;
      throw checkpointError;
    }
    return 'funding,recipient';
  }

  @override
  Future<void> acknowledge(String operationId) async {}

  @override
  Future<LedgerSignedOperationBroadcastResult> broadcast({
    required String operationId,
    String? spendParamsPath,
    String? outputParamsPath,
  }) => throw UnimplementedError();

  @override
  Future<List<LedgerSignedOperationMetadata>> list() async => const [];
}

AppBootstrapState _bootstrap({
  String? network,
  bool isHardware = false,
  bool secondAccount = false,
  HardwareSignerKind? hardwareSignerKind,
  int? zip32AccountIndex,
}) {
  network ??= kZcashDefaultNetworkName;
  return AppBootstrapState(
    initialLocation: '/send/review',
    initialAccountState: AccountState(
      accounts: [
        AccountInfo(
          uuid: 'test-account',
          name: 'Account 1',
          order: 0,
          isHardware: isHardware,
          hardwareSignerKind: hardwareSignerKind,
          zip32AccountIndex: zip32AccountIndex,
        ),
        if (secondAccount)
          const AccountInfo(uuid: 'account-b', name: 'Account B', order: 1),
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

AddressBookContact _contact({
  required String id,
  required String label,
  required String address,
}) {
  return AddressBookContact(
    id: id,
    label: label,
    network: AddressBookNetwork.zcash,
    address: address,
    profilePictureId: 'pfp-01',
    createdAtMs: 1,
    updatedAtMs: 1,
  );
}

class _FakeAddressBookRepository implements AddressBookRepository {
  _FakeAddressBookRepository([List<AddressBookContact> contacts = const []])
    : contacts = [...contacts];

  final List<AddressBookContact> contacts;

  @override
  Future<List<AddressBookContact>> loadContacts() async => [...contacts];

  @override
  Future<void> saveContacts(List<AddressBookContact> contacts) async {
    this.contacts
      ..clear()
      ..addAll(contacts);
  }
}

SendReviewArgs _reviewArgs({
  required String addressType,
  bool requiresTransparentInputs = false,
  bool needsSaplingParams = false,
  String? memo,
  String address = _longAddress,
  BigInt? amountZatoshi,
  bool isPaymentRequest = false,
  String? requestedBy,
  BigInt? requestedAmountZatoshi,
  SendFlowKind flowKind = SendFlowKind.send,
  String? fundingPool,
  int? consolidationTargetNotesMax,
  int consolidationPriorPendingOutputsCount = 0,
}) {
  return SendReviewArgs(
    proposalId: BigInt.one,
    sendFlowId: 'test-send-flow',
    proposalAccountUuid: 'test-account',
    address: address,
    addressType: addressType,
    requiresTransparentInputs: requiresTransparentInputs,
    texAddress: requiresTransparentInputs ? _texAddress : null,
    amountZatoshi: amountZatoshi ?? BigInt.from(1512000000),
    feeZatoshi: BigInt.from(12000),
    needsSaplingParams: needsSaplingParams,
    memo: memo,
    isPaymentRequest: isPaymentRequest,
    requestedBy: requestedBy,
    requestedAmountZatoshi: requestedAmountZatoshi,
    flowKind: flowKind,
    fundingPool: fundingPool,
    consolidationTargetNotesMax: consolidationTargetNotesMax,
    consolidationPriorPendingOutputsCount:
        consolidationPriorPendingOutputsCount,
  );
}

class _FakeMarketDataSource implements ZecMarketDataSource {
  const _FakeMarketDataSource();

  @override
  Future<ZecMarketData?> fetchMarketData() async {
    return const ZecMarketData(usdPrice: 70);
  }
}

const _longMemo =
    'Zcash is a privacy-focused cryptocurrency which features an encrypted '
    'ledger using zero-knowledge proofs.';

const _longAddress =
    'u1tvg4akwn3gk64h6dfe0000000000000000005j3eds7qfhzek6scgcn8fh5';

const _transparentAddress = 't1PV7nyJ3J6pZBh6sCrd5dSDd6uhXGVSpEX';

const _texAddress = 'tex1s2rt77ggv6q989lr49rkgzmh5slsksa9khdgte';

const _veryLongMemo =
    'Zcash is a privacy-focused cryptocurrency which features an encrypted '
    'ledger using zero-knowledge proofs. Launched in October 2016, Zcash was '
    'developed by cryptographers at Johns Hopkins University and MIT and '
    'derived its code from bitcoin. This message should be visible after '
    'the preview expands.';

const _fakeProofsBytes = <int>[3, 3, 3];
const _fakeSignatureBytes = <int>[9, 9];

class _FakePathProviderPlatform extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  _FakePathProviderPlatform(this.root);

  final String root;

  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _FakeSyncNotifier extends SyncNotifier {
  @override
  Future<void> refreshAfterSend() async {}

  bool? lastPrepareHardwareKeys;
  int lockClears = 0;
  @override
  Future<void> clearSensitiveStateForLock() async {
    lockClears++;
  }

  Completer<void>? refreshCompleter;
  Object? refreshError;
  final refreshedAccounts = <String>[];

  @override
  Future<void> refreshAfterAccountSwitch() async {}

  @override
  Future<void> refreshAfterProposalRelease(String accountUuid) async {
    refreshedAccounts.add(accountUuid);
    await refreshCompleter?.future;
    if (refreshError != null) throw refreshError!;
  }

  @override
  Future<T> runWithAuthoritativeSpendable<T>({
    required String accountUuid,
    required Future<T> Function() operation,
    bool quantumSafe = false,
    bool prepareHardwareKeys = false,
  }) {
    lastPrepareHardwareKeys = prepareHardwareKeys;
    return operation();
  }

  @override
  Future<SyncState> build() async => SyncState(
    accountUuid: 'test-account',
    hasAccountScopedData: true,
    spendableBalance: BigInt.from(500000000),
    totalBalance: BigInt.from(500000000),
  );
}

class _FakeMigrationCoordinator extends IronwoodMigrationCoordinator {
  @override
  IronwoodMigrationCoordinatorState build() =>
      const IronwoodMigrationCoordinatorState();
}

class _RustApiFake implements RustLibApi {
  final discardCalls = <(BigInt, String)>[];
  ApiWalletError? proposalError;
  final proposedAccounts = <String>[];
  final proposedConsolidationCalls = <(String, int, int?)>[];
  final pcztUrls = <String>[];
  ApiWalletErrorCode? requestFailure;
  final vaultEndpoints = <(String, String)>[];
  (BigInt, String)? registeredRecovery;
  (BigInt, String)? recoveryAtPreparation;

  @override
  Future<void> crateApiPoolMigrationSetIronwoodRecoveryPrompt({
    required BigInt proposalId,
    required String sendFlowId,
    required FutureOr<bool> Function() confirmPublic,
  }) async {
    registeredRecovery = (proposalId, sendFlowId);
  }

  @override
  Future<VaultPayment> crateApiVaultSendPrepareVaultPayment({
    required String dbPath,
    required String lightwalletdUrl,
    required String network,
    required String accountUuid,
    required BigInt proposalId,
    required String sendFlowId,
    required VaultRequestQrProfile qrProfile,
    String? depositIntentId,
  }) async {
    expect(depositIntentId, isNull);
    recoveryAtPreparation = registeredRecovery;
    vaultEndpoints.add((network, lightwalletdUrl));
    throw StateError('Stop at Vault preparation');
  }

  int createPcztCalls = 0;
  final createdProposalIds = <BigInt>[];
  int prepareBatchCalls = 0;
  int encodeBatchCalls = 0;
  int encodeFullPcztCalls = 0;
  final texRequests = <List<int>>[];
  int decodeBatchCalls = 0;
  int redactPcztCalls = 0;
  int addProofsCalls = 0;
  Future<Uint8List> Function(List<int>)? addProofsHandler;
  Object? createPcztError;
  Completer<void>? createPcztGate;
  int previousTransactionCount = 0;
  Object? prepareBatchError;
  Completer<void>? discardCompleter;
  Object? discardError;
  String unifiedAddress = 'u1ownaccountaddressnotmatchingrecipient';
  List<String> legacyAddresses = [];
  String transparentAddress = 't1ownaccountaddressnotmatchingrecipient';

  /// The Quantum-Safe coins of a Ledger Bonsai proposal; 0 for any other.
  int ledgerBonsaiCoins = 0;

  void reset() {
    ledgerBonsaiCoins = 0;
    texRequests.clear();
    discardCalls.clear();
    proposalError = null;
    proposedAccounts.clear();
    proposedConsolidationCalls.clear();
    pcztUrls.clear();
    requestFailure = null;
    vaultEndpoints.clear();
    registeredRecovery = recoveryAtPreparation = null;
    createPcztCalls = 0;
    createdProposalIds.clear();
    prepareBatchCalls = 0;
    encodeBatchCalls = 0;
    encodeFullPcztCalls = 0;
    decodeBatchCalls = 0;
    redactPcztCalls = 0;
    addProofsCalls = 0;
    addProofsHandler = null;
    createPcztError = null;
    createPcztGate = null;
    previousTransactionCount = 0;
    prepareBatchError = null;
    discardCompleter = null;
    discardError = null;
    unifiedAddress = 'u1ownaccountaddressnotmatchingrecipient';
    legacyAddresses = [];
    transparentAddress = 't1ownaccountaddressnotmatchingrecipient';
  }

  @override
  bool crateApiSyncBonsaiHardwareEnabled() => ledgerBonsaiCoins > 0;

  @override
  bool crateApiLedgerLedgerBonsaiOwnsProposal({
    required BigInt proposalId,
    required String sendFlowId,
  }) =>
      ledgerBonsaiCoins > 0 && !discardCalls.contains((proposalId, sendFlowId));

  @override
  int crateApiLedgerLedgerBonsaiProposalCoins({
    required BigInt proposalId,
    required String sendFlowId,
  }) => ledgerBonsaiCoins;

  @override
  Future<ProposalResult> crateApiSyncProposeSend({
    required String dbPath,
    required String network,
    required String accountUuid,
    required String sendFlowId,
    required String toAddress,
    required BigInt amountZatoshi,
    String? memo,
    String? fundingPool,
  }) async {
    proposedAccounts.add(accountUuid);
    if (proposalError case final error?) throw error;
    return ProposalResult(
      proposalId: BigInt.two,
      feeZatoshi: BigInt.from(20000),
      needsSaplingParams: false,
    );
  }

  @override
  Future<ConsolidationBatchProposalResult>
  crateApiSyncProposeConsolidationBatch({
    required String dbPath,
    required String network,
    required String accountUuid,
    required String sendFlowId,
    required int priorPendingOutputsCount,
    int? targetNotesMax,
    List<String>? nu9Approval,
    String? lightwalletdUrl,
  }) async {
    proposedConsolidationCalls.add((
      accountUuid,
      priorPendingOutputsCount,
      targetNotesMax,
    ));
    return ConsolidationBatchProposalResult(
      proposalId: BigInt.from(99),
      poolName: 'ironwood',
      inputsCount: 16,
      outputZatoshi: BigInt.from(1440000),
      feeZatoshi: BigInt.from(80000),
      remainingSpendableNoteCount: 31,
      needsMoreBatches: true,
      needsMoreAfterConfirmation: false,
    );
  }

  @override
  Future<void> crateApiSyncDiscardProposal({
    required BigInt proposalId,
    required String sendFlowId,
  }) async {
    discardCalls.add((proposalId, sendFlowId));
    await discardCompleter?.future;
    if (discardError != null) throw discardError!;
  }

  @override
  Future<int> crateApiSyncGetPreviousTransactionCountForAddress({
    required String dbPath,
    required String network,
    required String accountUuid,
    required String address,
  }) async {
    return previousTransactionCount;
  }

  @override
  Future<List<String>> crateApiWalletGetReceiveAddressAliases({
    required String dbPath,
    required String network,
    required String accountUuid,
  }) async => [
    ...legacyAddresses,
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
  Future<Uint8List> crateApiSyncCreatePcztFromProposal({
    required String dbPath,
    required String lightwalletdUrl,
    required String network,
    required BigInt proposalId,
    required String sendFlowId,
  }) async {
    pcztUrls.add(lightwalletdUrl);
    createPcztCalls++;
    createdProposalIds.add(proposalId);
    final gate = createPcztGate;
    if (gate != null) await gate.future;
    final error = createPcztError;
    if (error != null) throw error;
    return Uint8List.fromList([1, 2, 3]);
  }

  @override
  Future<TexPcztPairResult> crateApiSyncCreateTexPcztsFromProposal({
    required String dbPath,
    required String lightwalletdUrl,
    required String network,
    required BigInt proposalId,
    required String sendFlowId,
  }) async {
    pcztUrls.add(lightwalletdUrl);
    createPcztCalls++;
    return TexPcztPairResult(
      pczts: [
        Uint8List.fromList([1]),
        Uint8List.fromList([2]),
      ],
      signerPczts: [
        Uint8List.fromList([4]),
        Uint8List.fromList([5]),
      ],
    );
  }

  @override
  Future<Uint8List> crateApiSyncRedactPcztForSigner({
    required List<int> pcztBytes,
  }) async {
    redactPcztCalls++;
    if (pcztBytes.length == 1) {
      return Uint8List.fromList([pcztBytes.single, 4]);
    }
    return Uint8List.fromList([4, 5, 6]);
  }

  @override
  Future<KeystoneBatchPczt> crateApiSyncPreparePcztForKeystoneBatch({
    required List<int> pcztBytes,
  }) async {
    prepareBatchCalls++;
    final error = prepareBatchError;
    if (error != null) throw error;
    return KeystoneBatchPczt(
      redactedPczt: Uint8List.fromList([4, 5, 6]),
      expectedSignatureCount: 1,
    );
  }

  @override
  Future<Uint8List?> crateApiSyncBonsaiKeystoneSignRequest({
    required String dbPath,
    required String lightwalletdUrl,
    required BigInt proposalId,
    required String sendFlowId,
    Uint8List? signedPczt,
  }) async {
    pcztUrls.add(lightwalletdUrl);
    if (requestFailure case final code?) {
      throw ApiWalletError(code: code, message: 'diagnostic');
    }
    if (signedPczt == null) return Uint8List.fromList([1, 2, 3]);
    texRequests.add(signedPczt);
    return Uint8List.fromList([4, 5, 6]);
  }

  @override
  Future<List<String>> crateApiKeystoneEncodePcztUrParts({
    required List<int> pcztBytes,
    required BigInt maxFragmentLen,
  }) async {
    encodeFullPcztCalls++;
    return const ['UR:ZCASH-PCZT/TESTPART'];
  }

  @override
  Future<List<String>> crateApiKeystoneEncodeZcashSignBatchUrParts({
    required String requestId,
    required List<ZcashBatchMessageInput> messages,
    required BigInt maxFragmentLen,
  }) async {
    encodeBatchCalls++;
    return const ['UR:ZCASH-SIGN-BATCH/TESTPART'];
  }

  @override
  Future<KeystoneSigResult> crateApiKeystoneDecodeZcashBatchSignResponse({
    required List<int> cbor,
    required String expectedRequestId,
    required List<String> messageIds,
  }) async {
    decodeBatchCalls++;
    return KeystoneSigResult(
      firmwareVersion: Uint8List.fromList([1, 0, 0]),
      requestId: Uint8List.fromList(expectedRequestId.codeUnits),
      results: [
        for (final id in messageIds)
          KeystoneMsgSig(
            messageId: Uint8List.fromList(id.codeUnits),
            sigs: [
              KeystoneActionSig(pool: 0, actionIndex: 0, sig: Uint8List(64)),
            ],
          ),
      ],
    );
  }

  @override
  Future<Uint8List> crateApiKeystoneEncodeKeystoneActionSigs({
    required List<KeystoneActionSig> sigs,
  }) async {
    return Uint8List.fromList(_fakeSignatureBytes);
  }

  @override
  Future<Uint8List> crateApiKeystoneDecodePcztFromCbor({
    required List<int> cbor,
  }) async {
    return Uint8List.fromList(_fakeSignatureBytes);
  }

  @override
  Future<Uint8List> crateApiSyncAddProofsToPczt({
    required List<int> pcztBytes,
    String? spendParamsPath,
    String? outputParamsPath,
  }) async {
    addProofsCalls++;
    if (addProofsHandler case final handler?) return handler(pcztBytes);
    if (pcztBytes.length == 1) {
      return Uint8List.fromList([3, pcztBytes.single]);
    }
    return Uint8List.fromList(_fakeProofsBytes);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _PendingVaultPayment extends Fake implements VaultPayment {
  final result = Completer<StoreAndBroadcastPcztsResult>();
  int calls = 0;
  int cancels = 0;

  @override
  Future<StoreAndBroadcastPcztsResult> broadcast({
    required String lightwalletdUrl,
    String? spendParamsPath,
    String? outputParamsPath,
  }) {
    calls++;
    return result.future;
  }

  @override
  Future<void> cancel() async => cancels++;
}

class _RecoveringEndpoint extends _FallbackRoute {
  int attempts = 0;

  @override
  Future<RpcEndpointConfig> ensureReady() async {
    if (++attempts == 1) {
      throw StateError('No healthy automatic endpoint is available.');
    }
    return state.current;
  }
}

class _WaitingEndpoint extends _FallbackRoute {
  final ready = Completer<void>();
  bool waiting = false;

  @override
  Future<RpcEndpointConfig> ensureReady() async {
    waiting = true;
    await ready.future;
    return state.current;
  }
}

class _FallbackRoute extends RpcEndpointFailoverNotifier {
  @override
  RpcEndpointFailoverState build() => RpcEndpointFailoverState(
    primary: _fixedRpcEndpoint('main'),
    current: const RpcEndpointConfig(
      networkName: 'main',
      lightwalletdUrl: 'https://fallback.example:443',
    ),
    fallbackCandidates: const [],
  );
}

const _deviceRejected =
    'ledger_status_6985: Ledger request was rejected or the PCZT was not finalized';

// Signing/broadcast fixtures exercise one fixed server; endpoint selection is
// covered separately and must not replace the intended mocked Rust boundary.
RpcEndpointConfig _fixedRpcEndpoint(String networkName) {
  final endpoint = defaultRpcEndpointConfig(networkName);
  return endpoint.network == ZcashNetwork.mainnet
      ? endpoint.copyWith(presetId: kManualUsRpcEndpointPresetId)
      : endpoint;
}

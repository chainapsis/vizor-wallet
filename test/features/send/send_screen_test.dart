import 'package:zcash_wallet/src/core/config/bonsai_regtest.dart';
import 'package:zcash_wallet/src/features/quantum_safe/quantum_safe_hardware.dart';
import 'dart:async';
import 'dart:ui' show CheckedState;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    as frb;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_back_link.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/widgets/app_tooltip.dart';
import 'package:zcash_wallet/src/core/widgets/comma_to_dot_input_formatter.dart';
import 'package:zcash_wallet/src/core/widgets/decimal_amount_input_formatter.dart';
import 'package:zcash_wallet/src/core/zcash/spendable_wait.dart';
import 'package:zcash_wallet/src/features/address_book/models/address_book_contact.dart';
import 'package:zcash_wallet/src/features/address_book/providers/address_book_provider.dart';
import 'package:zcash_wallet/src/features/migration/providers/ironwood_migration_announcement_provider.dart';
import 'package:zcash_wallet/src/features/send/models/send_prefill_args.dart';
import 'package:zcash_wallet/src/features/send/screens/send_screen.dart';
import 'package:zcash_wallet/src/features/send/screens/send_review_screen.dart';
import 'package:zcash_wallet/src/features/send/widgets/send_recipient_resolver.dart';
import 'package:zcash_wallet/src/features/send/services/payment_request_precheck.dart';
import 'package:zcash_wallet/src/features/send/services/send_proving_key_warmup.dart';
import 'package:zcash_wallet/src/providers/post_quantum_activation_provider.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';
import 'package:zcash_wallet/src/providers/payment_request_flow_provider.dart';
import 'package:zcash_wallet/src/providers/privacy_mode_provider.dart';
import 'package:zcash_wallet/src/providers/spendable_wait_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/providers/zec_price_change_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../support/leading_decimal_input.dart';
import '../../support/test_l10n.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _RustApiFake rustApi;

  setUpAll(() {
    rustApi = _RustApiFake();
    RustLib.initMock(api: rustApi);
  });

  setUp(() {
    rustApi.reset();
  });

  tearDownAll(RustLib.dispose);

  // TODO(bonsai-merge): owners to choose the Send funding model (selector vs fixed sources).
  // This asserts main's fixed Shielded source; bonsai's selector offers PQ.
  testWidgets('Ordinary Send never switches to a funded vault', skip: true, (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final sync = _FakeSyncNotifier(
      spendableBalance: BigInt.zero,
      displaySpendableBalance: BigInt.zero,
      ironwoodBalance: BigInt.zero,
      displaySpendableFreshness: SpendableBalanceFreshness.authoritative,
      transparentBalance: BigInt.zero,
    );
    await tester.pumpWidget(
      _sendHarness(postQuantumActive: true, syncNotifier: sync),
    );
    await tester.pumpAndSettle();
    sync.setFunding(pq: 300000000, ironwood: 0);
    await tester.enterText(_editableIn('send_address_field'), _shieldedAddress);
    await tester.pumpAndSettle();
    final selector = find.byKey(const ValueKey('send_funding_pool'));
    expect(selector, findsNothing);
    await tester.enterText(_editableIn('send_amount_field'), '1');
    await tester.pumpAndSettle();
    expect(rustApi.lastFeePool, isNull);
    expect(find.text('Insufficient shielded balance'), findsOneWidget);
    sync.setFunding(pq: 300000000, ironwood: 200000000);
    await tester.pumpAndSettle();
    expect(selector, findsNothing);
    expect(rustApi.lastFeePool, 'shielded_only');
    await tester.enterText(_editableIn('send_address_field'), 'pq-test');
    await tester.pumpAndSettle();
    expect(rustApi.lastFeePool, 'ironwood');
    expect(sync.discoveryRequests.last, isFalse);
    await tester.tap(find.text(testL10n.sendUseMax));
    await tester.pumpAndSettle();
    expect(rustApi.lastMaxPool, 'ironwood');
    expect(sync.discoveryRequests, isNot(contains(true)));
  });

  testWidgets('Vault Send uses PQ only and rejects TEX at entry', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final sync = _FakeSyncNotifier(
      spendableBalance: BigInt.zero,
      displaySpendableBalance: BigInt.zero,
      ironwoodBalance: BigInt.zero,
      displaySpendableFreshness: SpendableBalanceFreshness.authoritative,
      transparentBalance: BigInt.zero,
    );
    await tester.pumpWidget(
      _sendHarness(
        postQuantumActive: true,
        syncNotifier: sync,
        prefill: const SendPrefillArgs(
          id: 'vault',
          source: 'post-quantum-vault',
          address: _transparentAddress,
        ),
      ),
    );
    await tester.pumpAndSettle();
    sync.setFunding(pq: 300000000, ironwood: 200000000);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('send_transparent_inputs_checkbox')),
      findsNothing,
    );
    await tester.enterText(_editableIn('send_amount_field'), '1');
    await tester.pumpAndSettle();
    expect(rustApi.lastFeePool, 'quantum_safe_only');
    await tester.tap(find.text(testL10n.sendUseMax));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(rustApi.lastMaxPool, 'quantum_safe_only');
    expect(sync.discoveryRequests, everyElement(isTrue));
    expect(rustApi.lastEstimateSendMaxToAddress, _transparentAddress);
    await tester.enterText(_editableIn('send_address_field'), _texAddress);
    await tester.pumpAndSettle();
    expect(find.text('For TEX, withdraw to Shielded first.'), findsOneWidget);
    expect(rustApi.proposeSendCalls, 0);
  });

  testWidgets('editing a PQ payment request cannot silently discard its memo', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _sendHarness(
        postQuantumActive: true,
        prefill: const SendPrefillArgs(
          id: 'pq-memo',
          source: kPaymentUriPrefillSource,
          address: 'pq-test',
          memoText: 'invoice',
          amountText: '1',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Messages aren’t supported for this post-quantum transfer.'),
      findsOneWidget,
    );
    expect(rustApi.proposeSendCalls, 0);
  });

  testWidgets('Vault Send cannot spend a legacy-only balance', (tester) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _sendHarness(
        postQuantumActive: true,
        prefill: const SendPrefillArgs(
          id: 'vault-send',
          source: 'post-quantum-vault',
          address: _shieldedAddress,
        ),
        // A known empty PQ balance; an unknown one reads as finishing sync.
        quantumSafeBalance: BigInt.zero,
        transparentBalance: BigInt.from(500000000),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(_editableIn('send_amount_field'), '1');
    await tester.pumpAndSettle();
    expect(find.text('Insufficient post-quantum balance'), findsOneWidget);
    expect(rustApi.proposeSendCalls, 0);
  });

  testWidgets(
    'transparent input option appears only for eligible validated recipients',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await _setDesktopViewport(tester);
        await tester.pumpWidget(_sendHarness());
        await tester.pumpAndSettle();
        final option = find.byKey(
          const ValueKey('send_transparent_inputs_checkbox'),
        );
        expect(option, findsNothing);
        await tester.enterText(
          _editableIn('send_address_field'),
          _transparentAddress,
        );
        await tester.pumpAndSettle();
        expect(
          tester.getSemantics(option).flagsCollection.isChecked,
          CheckedState.isFalse,
        );
        await tester.tap(option);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('send_transparent_inputs_hint')),
          findsOneWidget,
        );
        for (final address in [
          _texAddress,
          _shieldedAddress,
          _otherNetworkAddress,
          _malformedAddress,
          '',
        ]) {
          await tester.enterText(_editableIn('send_address_field'), address);
          await tester.pumpAndSettle();
          expect(option, findsNothing, reason: address);
        }
        await tester.enterText(
          _editableIn('send_address_field'),
          _transparentAddress,
        );
        await tester.pumpAndSettle();
        expect(
          tester.getSemantics(option).flagsCollection.isChecked,
          CheckedState.isFalse,
        );
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'Quantum-Safe recipient keeps the existing composer and hides memo/TEX controls',
    (tester) async {
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _sendHarness(
          postQuantumActive: true,
          prefill: const SendPrefillArgs(
            id: 'pq-recipient',
            source: 'test',
            address: _quantumSafeAddress,
            amountText: '0.1',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Post-quantum'), findsWidgets);
      expect(find.text('Add a memo'), findsNothing);
      expect(find.byKey(const ValueKey('send_memo_field')), findsNothing);
      expect(
        find.byKey(const ValueKey('send_transparent_inputs_checkbox')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Shielded to Quantum-Safe accepts a completed Ironwood snapshot',
    (tester) async {
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _sendHarness(
          quantumSafe: true,
          ironwoodBalance: BigInt.zero,
          displayIronwoodBalance: BigInt.from(200000000),
          displaySpendableBalance: BigInt.from(200000000),
          displaySpendableFreshness:
              SpendableBalanceFreshness.lastCompletedSync,
          prefill: const SendPrefillArgs(
            id: 'pq-cached-source',
            source: 'test',
            address: _quantumSafeAddress,
            amountText: '0.25',
          ),
        ),
      );
      await tester.pumpAndSettle();
      final button = tester.widget<AppButton>(
        find.byKey(const ValueKey('send_review_button')),
      );
      expect(button.onPressed, isNotNull);
    },
  );

  testWidgets('Quantum-Safe funding choice reaches fee, Max and proposal', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    SendReviewArgs? captured;
    await tester.pumpWidget(
      _sendHarness(
        quantumSafe: true,
        quantumSafeBalance: BigInt.from(200000000),
        ironwoodBalance: BigInt.from(100000000),
        onReviewArgs: (args) => captured = args,
        prefill: const SendPrefillArgs(
          id: 'source-choice',
          source: 'test',
          address: _quantumSafeAddress,
          amountText: '0.1',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(rustApi.lastFundingPool, 'quantum_safe');
    await tester.tap(find.byKey(const ValueKey('send_funding_ironwood')));
    await tester.pumpAndSettle();
    expect(rustApi.lastFundingPool, 'ironwood');
    // Editing the source invalidates the preceding quote, then resolves Max for that source.
    await tester.tap(find.text('Use Max'));
    await tester.pumpAndSettle();
    expect(rustApi.lastFundingPool, 'ironwood');
    expect(rustApi.estimateSendMaxCalls, 1);
    await tester.enterText(_editableIn('send_amount_field'), '0.1');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('send_review_button')));
    await tester.pumpAndSettle();
    expect(captured?.fundingPool, 'ironwood');
    expect(rustApi.lastFundingPool, 'ironwood');
    expect(captured?.amountZatoshi, BigInt.from(10000000));
  });

  testWidgets(
    'ordinary Shielded send keeps memos when Quantum-Safe funds exist',
    (tester) async {
      await _setDesktopViewport(tester);
      SendReviewArgs? captured;
      await tester.pumpWidget(
        _sendHarness(
          quantumSafe: true,
          quantumSafeBalance: BigInt.from(200000000),
          ironwoodBalance: BigInt.from(100000000),
          onReviewArgs: (args) => captured = args,
          prefill: const SendPrefillArgs(
            id: 'ordinary-shielded-source',
            source: 'test',
            address: _shieldedAddress,
            amountText: '0.1',
            memoText: 'Keep this memo',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('send_funding_ironwood')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('send_memo_field')), findsOneWidget);
      expect(rustApi.lastFundingPool, isNull);
      await tester.tap(find.text('Use Max'));
      await tester.pumpAndSettle();
      expect(rustApi.estimateSendMaxCalls, 1);
      expect(rustApi.lastFundingPool, isNull);
      expect(rustApi.lastEstimateSendMaxMemo, 'Keep this memo');
      await tester.enterText(_editableIn('send_amount_field'), '0.1');
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('send_review_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('send_review_button')));
      await tester.pumpAndSettle();
      expect(captured, isNotNull);
      expect(captured!.fundingPool, isNull);
      expect(rustApi.lastProposeMemo, 'Keep this memo');
      expect(rustApi.lastFundingPool, isNull);
    },
  );

  for (final (kind, name, ownAccount) in [
    ('unnamed', null, false),
    ('contact', 'Exchange deposit', false),
    ('own account', 'Loyal Envoy', true),
    (
      'long contact',
      'Exchange deposit account with a very long saved recipient name that exceeds the input width',
      false,
    ),
  ]) {
    testWidgets('transparent input option clears the $kind address message', (
      tester,
    ) async {
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _sendHarness(
          prefill: const SendPrefillArgs(
            id: 'matched-transparent-recipient',
            source: 'test',
            address: _transparentAddress,
          ),
          addressBookRepository: _FakeAddressBookRepository([
            if (name != null && !ownAccount)
              _contact(
                id: 'recipient',
                label: name,
                network: AddressBookNetwork.zcash,
                address: _transparentAddress,
              ),
          ]),
          ownAccounts: Future.value({
            if (ownAccount)
              _transparentAddress: AccountInfo(
                uuid: 'own-recipient',
                name: name!,
                order: 1,
              ),
          }),
        ),
      );
      await tester.pumpAndSettle();
      final field = find.byKey(const ValueKey('send_address_field'));
      final message = find.descendant(
        of: field,
        matching: find.byKey(const ValueKey('app-text-field-message-row')),
      );
      final option = find.byKey(
        const ValueKey('send_transparent_inputs_checkbox'),
      );
      for (var selected = 0; selected < 2; selected++) {
        if (name == null) {
          expect(message, findsNothing);
          expect(
            tester.getTopLeft(option).dy - tester.getBottomLeft(field).dy,
            AppSpacing.xs,
          );
        } else {
          expect(
            find.descendant(of: field, matching: find.text(name)),
            findsOneWidget,
          );
          expect(
            tester.getTopLeft(option).dy,
            greaterThanOrEqualTo(
              tester.getBottomLeft(message).dy + AppSpacing.xs,
            ),
          );
        }
        if (selected == 0) {
          await tester.tap(option);
          await tester.pumpAndSettle();
        }
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final ownAccount in [false, true]) {
    testWidgets(
      'transparent input spacing updates when ${ownAccount ? 'own accounts' : 'contacts'} finish loading',
      (tester) async {
        await _setDesktopViewport(tester);
        final contacts = _DelayedAddressBookRepository();
        final accounts = Completer<Map<String, AccountInfo>>();
        await tester.pumpWidget(
          _sendHarness(
            prefill: const SendPrefillArgs(
              id: 'loading-recipient',
              source: 'test',
              address: _transparentAddress,
            ),
            addressBookRepository: contacts,
            ownAccounts: accounts.future,
          ),
        );
        await tester.pumpAndSettle();
        final field = find.byKey(const ValueKey('send_address_field'));
        final option = find.byKey(
          const ValueKey('send_transparent_inputs_checkbox'),
        );
        expect(
          tester.getTopLeft(option).dy - tester.getBottomLeft(field).dy,
          AppSpacing.xs,
        );
        contacts.complete([
          if (!ownAccount)
            _contact(
              id: 'recipient',
              label: 'Exchange deposit',
              network: AddressBookNetwork.zcash,
              address: _transparentAddress,
            ),
        ]);
        accounts.complete({
          if (ownAccount)
            _transparentAddress: const AccountInfo(
              uuid: 'own-recipient',
              name: 'Loyal Envoy',
              order: 1,
            ),
        });
        await tester.pumpAndSettle();
        final message = find.descendant(
          of: field,
          matching: find.byKey(const ValueKey('app-text-field-message-row')),
        );
        expect(message, findsOneWidget);
        expect(
          tester.getTopLeft(option).dy,
          greaterThanOrEqualTo(
            tester.getBottomLeft(message).dy + AppSpacing.xs,
          ),
        );
      },
    );
  }

  testWidgets('recipient without the option keeps the existing field spacing', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _sendHarness(
        prefill: const SendPrefillArgs(
          id: 'shielded-spacing',
          source: 'test',
          address: _shieldedAddress,
        ),
        addressBookRepository: _FakeAddressBookRepository([
          _contact(
            id: 'recipient',
            label: 'Saved recipient',
            network: AddressBookNetwork.zcash,
            address: _shieldedAddress,
          ),
        ]),
        ownAccounts: Future.value(const {}),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Saved recipient'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('send_transparent_inputs_checkbox')),
      findsNothing,
    );
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('send_amount_field'))).dy -
          tester
              .getBottomLeft(find.byKey(const ValueKey('send_address_field')))
              .dy,
      20 + AppSpacing.s,
    );
  });

  testWidgets(
    'opt-in t1 quotes and proposes TEX while review keeps the original address',
    (tester) async {
      await _setDesktopViewport(tester);
      SendReviewArgs? reviewed;
      await tester.pumpWidget(
        _sendHarness(
          prefill: const SendPrefillArgs(
            id: 'opt-in',
            source: 'test',
            address: _transparentAddress,
            amountText: '1',
          ),
          onReviewArgs: (args) => reviewed = args,
        ),
      );
      await tester.pumpAndSettle();
      expect(rustApi.lastEstimateFeeToAddress, _transparentAddress);
      await tester.tap(
        find.byKey(const ValueKey('send_transparent_inputs_checkbox')),
      );
      await tester.pumpAndSettle();
      expect(rustApi.lastEstimateFeeToAddress, _texAddress);
      await tester.tap(find.text(testL10n.sendUseMax));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(rustApi.lastEstimateSendMaxToAddress, _texAddress);
      // TODO(bonsai-merge): main fixes ordinary sends to shielded_only; the
      // selector model leaves the pool to Rust's ordinary routing.
      expect(rustApi.lastMaxPool, isNull);
      await tester.tap(find.byKey(const ValueKey('send_review_button')));
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
      expect(rustApi.lastProposeToAddress, _texAddress);
      expect(reviewed?.address, _transparentAddress);
      expect(reviewed?.requiresTransparentInputs, isTrue);
      expect(reviewed?.usesTexFlow, isTrue);
    },
  );

  testWidgets(
    'changing the payee while an opted-in proposal waits discards it',
    (tester) async {
      await _setDesktopViewport(tester);
      final gate = Completer<void>();
      rustApi.proposalGate = gate;
      SendReviewArgs? reviewed;
      await tester.pumpWidget(
        _sendHarness(
          prefill: const SendPrefillArgs(
            id: 'held-opt-in',
            source: 'test',
            address: _transparentAddress,
            amountText: '1',
          ),
          onReviewArgs: (args) => reviewed = args,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('send_transparent_inputs_checkbox')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('send_review_button')));
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      expect(rustApi.proposeSendCalls, 1);
      await tester.enterText(
        _editableIn('send_address_field'),
        _shieldedAddress,
      );
      await tester.pump();
      gate.complete();
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(reviewed, isNull);
      expect(rustApi.discardCalls, 1);
    },
  );

  testWidgets('starts Orchard proving-key warmup when send loads', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    var calls = 0;

    await tester.pumpWidget(_sendHarness(warmProvingKey: () => calls++));
    await tester.pumpAndSettle();

    expect(calls, 1);
    expect(find.byType(SendScreen), findsOneWidget);
  });

  group('a payment link in the address field', () {
    const link =
        'zcash:$_shieldedAddress?amount=0.25&label=Coffee%20shop&memo=aGk_';
    const batch =
        'zcash:$_shieldedAddress?amount=0.1'
        '&address.1=$_otherShieldedAddress&amount.1=0.2';

    PaymentRequestFlowState? flow(WidgetTester tester) =>
        ProviderScope.containerOf(
          tester.element(find.byType(SendScreen)),
        ).read(paymentRequestFlowProvider);

    Future<void> pumpScreen(WidgetTester tester) async {
      await _setDesktopViewport(tester);
      await tester.pumpWidget(_sendHarness(precheck: _readyPrecheck()));
      await tester.pumpAndSettle();
    }

    testWidgets('pasting it opens the payment request card', (tester) async {
      await pumpScreen(tester);

      await tester.enterText(_editableIn('send_address_field'), link);
      await tester.pumpAndSettle();

      expect(flow(tester)?.prefill.address, _shieldedAddress);
      expect(flow(tester)?.prefill.amountText, '0.25');
      expect(flow(tester)?.prefill.memoText, 'hi?');
      expect(
        flow(tester)?.prefill.requestSource,
        PaymentRequestSource.pastedLink,
      );
      expect(_fieldText(tester, 'send_address_field'), isEmpty);
    });

    testWidgets('Cmd+V opens it', (tester) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => switch (call.method) {
          'Clipboard.getData' => {'text': link},
          'Clipboard.hasStrings' => {'value': true},
          _ => null,
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await pumpScreen(tester);

      await tester.tap(_editableIn('send_address_field'));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();

      expect(flow(tester)?.prefill.address, _shieldedAddress);
      expect(_fieldText(tester, 'send_address_field'), isEmpty);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('a link that names only an address leaves the address', (
      tester,
    ) async {
      await pumpScreen(tester);

      await tester.enterText(
        _editableIn('send_address_field'),
        'zcash:$_shieldedAddress',
      );
      await tester.pumpAndSettle();

      expect(flow(tester), isNull);
      expect(_fieldText(tester, 'send_address_field'), _shieldedAddress);
    });

    testWidgets('a pasted batch leaves an empty composer alone', (
      tester,
    ) async {
      await pumpScreen(tester);

      await tester.enterText(_editableIn('send_address_field'), batch);
      await tester.pumpAndSettle();

      expect(flow(tester), isNull);
      expect(_fieldText(tester, 'send_address_field'), isEmpty);
      expect(
        find.text(testL10n.sendScanMultipleRecipientsUnsupported),
        findsOneWidget,
      );
    });

    testWidgets('Cmd+V over part of an address leaves all send fields intact', (
      tester,
    ) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => switch (call.method) {
          'Clipboard.getData' => {'text': batch},
          'Clipboard.hasStrings' => {'value': true},
          _ => null,
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _sendHarness(
          prefill: const SendPrefillArgs(
            id: 'existing-send',
            source: kPaymentUriPrefillSource,
            address: _otherShieldedAddress,
            amountText: '0.75',
            memoText: 'Existing memo',
          ),
        ),
      );
      await tester.pumpAndSettle();
      final addressInput = _editableIn('send_address_field');
      await tester.tap(addressInput);
      await tester.pump();
      final controller = tester.widget<EditableText>(addressInput).controller;
      const selection = TextSelection(baseOffset: 4, extentOffset: 12);
      controller.selection = selection;

      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();

      expect(
        find.text(testL10n.sendScanMultipleRecipientsUnsupported),
        findsOneWidget,
      );
      expect(controller.text, _otherShieldedAddress);
      expect(controller.selection, selection);
      expect(_fieldText(tester, 'send_amount_field'), '0.75');
      expect(_fieldText(tester, 'send_memo_field'), 'Existing memo');
      expect(flow(tester), isNull);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('an edit that completes a link opens it', (tester) async {
      await pumpScreen(tester);

      await tester.enterText(
        _editableIn('send_address_field'),
        link.substring(1),
      );
      await tester.enterText(_editableIn('send_address_field'), link);
      await tester.pumpAndSettle();

      expect(flow(tester)?.prefill.address, _shieldedAddress);
      expect(_fieldText(tester, 'send_address_field'), isEmpty);
    });
  });

  testWidgets(
    'an amount covered by confirming funds states the wait instead of a shortfall',
    (tester) async {
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _sendHarness(
          spendableBalance: BigInt.from(120000000),
          spendableWait: _receivedWaiting,
        ),
      );
      await tester.pumpAndSettle();

      // Use Max states the balance it fills; the clock beside it opens what
      // is waiting, in place of the help tooltip.
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('send_max_spendable')))
            .data,
        '1.2 ZEC',
      );
      expect(
        find.byKey(const ValueKey('send_spendable_tooltip')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey('send_spendable_wait_button')),
      );
      await tester.pumpAndSettle();
      final popover = find.byKey(const ValueKey('send_spendable_wait_popover'));
      expect(popover, findsOneWidget);
      expect(
        find.descendant(of: popover, matching: find.text('1.2 ZEC')),
        findsOneWidget,
      );
      expect(find.text('Just received'), findsOneWidget);
      expect(find.text('+1.3 ZEC'), findsOneWidget);
      expect(find.text('2.5 ZEC'), findsOneWidget);
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(popover, findsNothing);

      await tester.enterText(
        _editableIn('send_address_field'),
        _shieldedAddress,
      );
      await tester.enterText(_editableIn('send_amount_field'), '2');
      await tester.pumpAndSettle();
      expect(find.text('Insufficient shielded balance'), findsNothing);
      expect(find.text('Available in 1–3 min'), findsOneWidget);
      expect(
        tester
            .widget<AppButton>(find.byKey(const ValueKey('send_review_button')))
            .onPressed,
        isNull,
      );

      // An amount the whole balance cannot cover is still a shortfall.
      await tester.enterText(_editableIn('send_amount_field'), '9');
      await tester.pumpAndSettle();
      expect(find.text('Insufficient shielded balance'), findsOneWidget);

      // The wait does not outlive the amount that caused it.
      await tester.enterText(_editableIn('send_amount_field'), '2');
      await tester.pumpAndSettle();
      expect(find.text('Available in 1–3 min'), findsOneWidget);
      await tester.enterText(_editableIn('send_amount_field'), '');
      await tester.pumpAndSettle();
      expect(find.text('Available in 1–3 min'), findsNothing);
    },
  );

  testWidgets('funds that start or stop confirming re-read an amount above the '
      'spendable balance', (tester) async {
    await _setDesktopViewport(tester);
    final source = NotifierProvider<_SpendableWaitSource, SpendableWait?>(
      _SpendableWaitSource.new,
    );
    await tester.pumpWidget(
      _sendHarness(
        spendableBalance: BigInt.from(120000000),
        spendableWaitSource: source,
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(_editableIn('send_address_field'), _shieldedAddress);
    await tester.enterText(_editableIn('send_amount_field'), '2');
    await tester.pumpAndSettle();
    expect(find.text('Insufficient shielded balance'), findsOneWidget);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SendScreen)),
    );
    container.read(source.notifier).set(_receivedWaiting);
    await tester.pumpAndSettle();
    expect(find.text('Insufficient shielded balance'), findsNothing);
    expect(find.text('Available in 1–3 min'), findsOneWidget);

    container.read(source.notifier).set(null);
    await tester.pumpAndSettle();
    expect(find.text('Available in 1–3 min'), findsNothing);
    expect(find.text('Insufficient shielded balance'), findsOneWidget);
  });

  testWidgets('a wait that changes leaves an amount that already fits alone', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final source = NotifierProvider<_SpendableWaitSource, SpendableWait?>(
      _SpendableWaitSource.new,
    );
    await tester.pumpWidget(
      _sendHarness(
        spendableBalance: BigInt.from(120000000),
        spendableWaitSource: source,
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(_editableIn('send_address_field'), _shieldedAddress);
    await tester.enterText(_editableIn('send_amount_field'), '1');
    await tester.pumpAndSettle();
    AppButton review() => tester.widget<AppButton>(
      find.byKey(const ValueKey('send_review_button')),
    );
    expect(review().onPressed, isNotNull);

    ProviderScope.containerOf(
      tester.element(find.byType(SendScreen)),
    ).read(source.notifier).set(_receivedWaiting);
    // The frame after the change, before any re-quote could finish.
    await tester.pump();
    await tester.pump();
    expect(review().onPressed, isNotNull);
  });

  testWidgets('Use Max keeps its plain tooltip when nothing is waiting', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _sendHarness(spendableBalance: BigInt.from(120000000)),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('send_max_spendable')), findsOneWidget);
    final tooltip = _spendableTooltipText(tester);
    expect(
      tooltip,
      startsWith(
        'Your spendable balance may be lower than your total balance.',
      ),
    );
    expect(tooltip, isNot(contains('Available now')));
  });

  testWidgets('Use Max masks its balance and popover in privacy mode', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _sendHarness(
        spendableBalance: BigInt.from(120000000),
        spendableWait: _receivedWaiting,
        privacyModeEnabled: true,
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('send_max_spendable')))
          .data,
      '•••••• ZEC',
    );
    await tester.tap(find.byKey(const ValueKey('send_spendable_wait_button')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('send_spendable_wait_popover')),
      findsOneWidget,
    );
    expect(find.textContaining('1.2'), findsNothing);
    expect(find.textContaining('1.3'), findsNothing);
    expect(find.textContaining('2.5'), findsNothing);
  });

  testWidgets(
    'released spendable balance clears the visible amount error and permits retry',
    (tester) async {
      await _setDesktopViewport(tester);
      final syncNotifier = _FakeSyncNotifier(
        spendableBalance: BigInt.zero,
        displaySpendableBalance: null,
        ironwoodBalance: BigInt.zero,
        displaySpendableFreshness: SpendableBalanceFreshness.authoritative,
        transparentBalance: BigInt.zero,
      );
      await tester.pumpWidget(_sendHarness(syncNotifier: syncNotifier));
      await tester.pumpAndSettle();
      await tester.enterText(
        _editableIn('send_address_field'),
        _shieldedAddress,
      );
      await tester.enterText(_editableIn('send_amount_field'), '1');
      await tester.pumpAndSettle();
      expect(find.text('Insufficient shielded balance'), findsOneWidget);

      syncNotifier.restoreSpendable(BigInt.from(500000000));
      await tester.pumpAndSettle();
      expect(find.text('Insufficient shielded balance'), findsNothing);
      expect(_fieldText(tester, 'send_amount_field'), '1');
      await tester.tap(find.byKey(const ValueKey('send_review_button')));
      await tester.pumpAndSettle();
      expect(rustApi.proposeSendCalls, 1);
      expect(rustApi.lastProposeAmountZatoshi, BigInt.from(100000000));
    },
  );

  testWidgets(
    'Max is requoted when proposal release restores spendable balance',
    (tester) async {
      await _setDesktopViewport(tester);
      final syncNotifier = _FakeSyncNotifier(
        spendableBalance: BigInt.from(500000000),
        displaySpendableBalance: null,
        ironwoodBalance: BigInt.zero,
        displaySpendableFreshness: SpendableBalanceFreshness.authoritative,
        transparentBalance: BigInt.zero,
      );
      await tester.pumpWidget(_sendHarness(syncNotifier: syncNotifier));
      await tester.pumpAndSettle();
      await tester.enterText(
        _editableIn('send_address_field'),
        _shieldedAddress,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use Max'));
      await tester.pumpAndSettle();
      final initialQuotes = rustApi.estimateSendMaxCalls;
      expect(initialQuotes, greaterThan(0));

      syncNotifier.restoreSpendable(BigInt.from(600000000));
      await tester.pumpAndSettle();
      expect(rustApi.estimateSendMaxCalls, greaterThan(initialQuotes));
      expect(_fieldText(tester, 'send_amount_field'), isNotEmpty);
      expect(find.text('Max amount unavailable'), findsNothing);
    },
  );

  testWidgets(
    'review Back releases its lock and restores the same amount for another review',
    (tester) async {
      await _setDesktopViewport(tester);
      final syncNotifier = _FakeSyncNotifier(
        spendableBalance: BigInt.from(500000000),
        displaySpendableBalance: null,
        ironwoodBalance: BigInt.zero,
        displaySpendableFreshness: SpendableBalanceFreshness.authoritative,
        transparentBalance: BigInt.zero,
      );
      syncNotifier.balanceAfterRelease = BigInt.from(500000000);
      await tester.pumpWidget(
        _sendHarness(
          syncNotifier: syncNotifier,
          realReview: true,
          addressBookRepository: _FakeAddressBookRepository([]),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        _editableIn('send_address_field'),
        _shieldedAddress,
      );
      await tester.enterText(_editableIn('send_amount_field'), '1');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('send_review_button')));
      await tester.pumpAndSettle();
      expect(find.text('Review send'), findsOneWidget);

      syncNotifier.restoreSpendable(BigInt.zero);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AppBackLink),
          matching: find.text('Send'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SendScreen), findsOneWidget);
      expect(_fieldText(tester, 'send_amount_field'), '1');
      expect(find.text('Insufficient shielded balance'), findsNothing);
      expect(rustApi.discardCalls, 1);

      await tester.tap(find.byKey(const ValueKey('send_review_button')));
      await tester.pumpAndSettle();
      expect(find.text('Review send'), findsOneWidget);
      expect(rustApi.proposeSendCalls, 2);
      expect(rustApi.lastProposeAmountZatoshi, BigInt.from(100000000));
    },
  );

  testWidgets('a balance update while Review is prepared still opens it', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final gate = Completer<void>();
    rustApi.proposalGate = gate;
    final syncNotifier = _FakeSyncNotifier(
      spendableBalance: BigInt.from(500000000),
      displaySpendableBalance: null,
      ironwoodBalance: BigInt.zero,
      displaySpendableFreshness: SpendableBalanceFreshness.authoritative,
      transparentBalance: BigInt.zero,
    );
    SendReviewArgs? reviewed;
    await tester.pumpWidget(
      _sendHarness(
        syncNotifier: syncNotifier,
        onReviewArgs: (args) => reviewed = args,
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(_editableIn('send_address_field'), _shieldedAddress);
    await tester.enterText(_editableIn('send_amount_field'), '1');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('send_review_button')));
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    expect(rustApi.proposeSendCalls, 1);

    // A block lands while the proposal is being built.
    syncNotifier.restoreSpendable(BigInt.from(400000000));
    await tester.pump();
    await tester.pump();
    gate.complete();
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(reviewed, isNotNull);
    expect(rustApi.discardCalls, 0);
  });

  testWidgets('keeps rendering if Orchard warmup cannot start', (tester) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _sendHarness(
        warmProvingKey: () => throw StateError('warmup unavailable'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(SendScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('amount input displays a leading zero and keeps the cursor', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_sendHarness());
    await tester.pumpAndSettle();
    await tester.enterText(_editableIn('send_address_field'), _shieldedAddress);
    await tester.pumpAndSettle();
    for (var mode = 0; mode < 2; mode++) {
      if (mode == 1) {
        await tester.tap(find.byKey(const ValueKey('send_amount_mode_toggle')));
        await tester.pumpAndSettle();
      }
      await expectLeadingDecimalInput(
        tester,
        find.byKey(const ValueKey('send_amount_field')),
        onIncompleteAmount: () {
          expect(
            tester
                .widget<AppButton>(
                  find.byKey(const ValueKey('send_review_button')),
                )
                .onPressed,
            isNull,
          );
        },
      );
    }
  });

  testWidgets('amount input preserves a middle selection while editing', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_sendHarness());
    await tester.pumpAndSettle();

    final textField = tester.widget<TextField>(
      find.descendant(
        of: find.byKey(const ValueKey('send_amount_field')),
        matching: find.byType(TextField),
      ),
    );
    final formatters = textField.inputFormatters!;
    expect(formatters.first, isA<CommaToDotInputFormatter>());
    final formatter = formatters.last as DecimalAmountInputFormatter;
    expect(formatter.maxFractionDigits, 8);
    expect(formatter.maxLength, 17);

    const edit = TextEditingValue(
      text: '1293.45',
      selection: TextSelection.collapsed(offset: 3),
    );
    expect(
      formatter.formatEditUpdate(
        const TextEditingValue(
          text: '123.45',
          selection: TextSelection.collapsed(offset: 2),
        ),
        edit,
      ),
      edit,
    );
  });

  testWidgets('uses shell window backing behind the send sidebar and pane', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(_sendHarness());
    await tester.pumpAndSettle();

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(
      scaffold.backgroundColor,
      AppThemeData.light.colors.macosUtility.window,
    );
  });

  testWidgets('prefills imported payment request into send compose', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _sendHarness(
        prefill: const SendPrefillArgs(
          id: 'zip321-1',
          source: 'ZIP-321',
          address: _shieldedAddress,
          amountText: '1.25',
          memoText: 'Donation note',
          label: 'Invoice #42',
          message: 'Thank you',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    // The imported-request banner was removed; the prefill applies silently.
    expect(find.byKey(const ValueKey('send_prefill_notice')), findsNothing);
    expect(find.text('Imported request'), findsNothing);
    expect(_fieldText(tester, 'send_address_field'), _shieldedAddress);
    expect(_fieldText(tester, 'send_amount_field'), '1.25');
    expect(find.text('Donation note'), findsOneWidget);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('send_review_button')), findsOneWidget);
  });

  testWidgets('preserves ZIP-321 memo whitespace when proposing send', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    const rawMemo = '  Donation note  ';
    await tester.pumpWidget(
      _sendHarness(
        prefill: const SendPrefillArgs(
          id: 'zip321-whitespace',
          source: 'zcash-uri',
          address: _shieldedAddress,
          amountText: '1.25',
          memoText: rawMemo,
          preserveMemoText: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('send_review_button')));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();

    expect(rustApi.proposeSendCalls, 1);
    expect(rustApi.lastProposeMemo, rawMemo);
  });

  testWidgets('keeps ZIP-321 memo whitespace when the memo field is focused', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    const rawMemo = '  Donation note  ';
    await tester.pumpWidget(
      _sendHarness(
        prefill: const SendPrefillArgs(
          id: 'zip321-whitespace-focus',
          source: 'zcash-uri',
          address: _shieldedAddress,
          amountText: '1.25',
          memoText: rawMemo,
          preserveMemoText: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    // Clicking into the memo field moves the caret, which notifies the
    // controller without changing a single character. That must not count as
    // the user editing the memo away from the link's exact text.
    await tester.tap(find.byKey(const ValueKey('send_memo_field')));
    await tester.pumpAndSettle();

    expect(find.text(rawMemo), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('send_review_button')));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();

    expect(rustApi.proposeSendCalls, 1);
    expect(rustApi.lastProposeMemo, rawMemo);
  });

  testWidgets('contacts label fills the send address from zcash contacts', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _sendHarness(
        addressBookRepository: _FakeAddressBookRepository([
          _contact(
            id: 'alice',
            label: 'Alice',
            network: AddressBookNetwork.zcash,
            address: _shieldedAddress,
          ),
          _contact(
            id: 'sol',
            label: 'Sol Friend',
            network: AddressBookNetwork.solana,
            address: 'solana-address',
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('send_contacts_button')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('address_book_contact_picker_modal')),
      findsOneWidget,
    );
    final contactModal = tester.widget<Container>(
      find.byKey(const ValueKey('address_book_contact_picker_modal')),
    );
    final contactDecoration = contactModal.decoration as BoxDecoration;
    expect(contactModal.clipBehavior, Clip.antiAlias);
    expect(
      contactModal.padding,
      const EdgeInsets.fromLTRB(AppSpacing.sm, AppSpacing.md, AppSpacing.sm, 0),
    );
    expect(contactDecoration.color, AppThemeData.light.colors.background.base);
    expect(
      contactDecoration.borderRadius,
      BorderRadius.circular(AppRadii.large),
    );
    expect(contactDecoration.boxShadow, _figmaModalSurfaceShadows);
    expect(find.bySemanticsLabel('Close contacts'), findsOneWidget);
    expect(find.text('Cancel'), findsNothing);
    final contactScrollbar = tester.widget<RawScrollbar>(
      find.byKey(const ValueKey('address_book_contact_picker_scrollbar')),
    );
    expect(contactScrollbar.thickness, 6);
    expect(contactScrollbar.mainAxisMargin, 6);
    expect(contactScrollbar.crossAxisMargin, 6);
    final contactListGutter = tester.widget<Padding>(
      find.byKey(const ValueKey('address_book_contact_picker_list_gutter')),
    );
    expect(contactListGutter.padding, const EdgeInsets.only(right: 22));
    expect(
      tester
          .getSize(
            find.byKey(
              const ValueKey('address_book_contact_picker_contact_alice'),
            ),
          )
          .height,
      44,
    );
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Sol Friend'), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey('address_book_contact_picker_contact_alice')),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('address_book_contact_picker_modal')),
      findsNothing,
    );
    expect(_fieldText(tester, 'send_address_field'), _shieldedAddress);
    // The matched contact's name stays visible under the field so the user
    // knows the filled address is the intended one.
    expect(find.text('Alice'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('app-text-field-message-row')),
        matching: find.text('Alice'),
      ),
      findsOneWidget,
    );
    expect(find.text('Contacts'), findsOneWidget);
  });

  testWidgets('typing a contact name autocompletes the send address', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _sendHarness(
        addressBookRepository: _FakeAddressBookRepository([
          _contact(
            id: 'alice',
            label: 'Alice',
            network: AddressBookNetwork.zcash,
            address: _shieldedAddress,
          ),
          _contact(
            id: 'alina',
            label: 'Alina',
            network: AddressBookNetwork.solana,
            address: 'solana-address',
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(_editableIn('send_address_field'));
    await tester.enterText(_editableIn('send_address_field'), 'ALI');
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('send_contact_autocomplete_options')),
      findsOneWidget,
    );
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Alina'), findsNothing);
    expect(find.text('u1testshielde ... 00000000000'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('send_contact_autocomplete_alice')),
    );
    await tester.pumpAndSettle();

    expect(_fieldText(tester, 'send_address_field'), _shieldedAddress);
    expect(
      find.byKey(const ValueKey('send_contact_autocomplete_options')),
      findsNothing,
    );
  });

  testWidgets('typing a contact address does not autocomplete the contact', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _sendHarness(
        addressBookRepository: _FakeAddressBookRepository([
          _contact(
            id: 'alice',
            label: 'Alice',
            network: AddressBookNetwork.zcash,
            address: _shieldedAddress,
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(_editableIn('send_address_field'));
    await tester.enterText(_editableIn('send_address_field'), 'testshielded');
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('send_contact_autocomplete_options')),
      findsNothing,
    );
    expect(find.text('Alice'), findsNothing);
  });

  testWidgets('refreshes autocomplete when contacts finish loading', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final repository = _DelayedAddressBookRepository();

    await tester.pumpWidget(_sendHarness(addressBookRepository: repository));
    await tester.pump();

    await tester.tap(_editableIn('send_address_field'));
    await tester.enterText(_editableIn('send_address_field'), 'ali');
    await tester.pump();
    expect(
      find.byKey(const ValueKey('send_contact_autocomplete_options')),
      findsNothing,
    );

    repository.complete([
      _contact(
        id: 'alice',
        label: 'Alice',
        network: AddressBookNetwork.zcash,
        address: _shieldedAddress,
      ),
    ]);
    await tester.pumpAndSettle();

    expect(_fieldText(tester, 'send_address_field'), 'ali');
    expect(
      find.byKey(const ValueKey('send_contact_autocomplete_options')),
      findsOneWidget,
    );
    expect(find.text('Alice'), findsOneWidget);
  });

  testWidgets('contact autocomplete follows the mnemonic popover styling', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _sendHarness(
        addressBookRepository: _FakeAddressBookRepository([
          for (var index = 0; index < 5; index++)
            _contact(
              id: 'alice-$index',
              label: 'Alice $index',
              network: AddressBookNetwork.zcash,
              address: '$_shieldedAddress$index',
            ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(_editableIn('send_address_field'));
    await tester.enterText(_editableIn('send_address_field'), 'ali');
    await tester.pumpAndSettle();

    final field = find.byKey(const ValueKey('send_address_field'));
    final options = find.byKey(
      const ValueKey('send_contact_autocomplete_options'),
    );
    expect(tester.getTopLeft(options).dy - tester.getBottomLeft(field).dy, 8);
    expect(tester.getSize(options), const Size(396, 212));

    final surface = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('send_contact_autocomplete_surface')),
    );
    final decoration = surface.decoration as BoxDecoration;
    expect(decoration.color, AppThemeData.light.colors.background.ground);
    expect(decoration.borderRadius, BorderRadius.circular(AppRadii.medium));
    expect(
      decoration.border,
      Border.all(
        color: AppThemeData.light.colors.border.subtle,
        strokeAlign: BorderSide.strokeAlignInside,
      ),
    );
    expect(decoration.boxShadow, _mnemonicPopoverShadows);

    final scrollbar = tester.widget<Scrollbar>(
      find.byKey(const ValueKey('send_contact_autocomplete_scrollbar')),
    );
    expect(scrollbar.thumbVisibility, isTrue);
  });

  testWidgets('keyboard highlight keeps autocomplete options visible', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _sendHarness(
        addressBookRepository: _FakeAddressBookRepository([
          for (var index = 0; index < 6; index++)
            _contact(
              id: 'alice-$index',
              label: 'Alice $index',
              network: AddressBookNetwork.zcash,
              address: '$_shieldedAddress$index',
            ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(_editableIn('send_address_field'));
    await tester.enterText(_editableIn('send_address_field'), 'ali');
    await tester.pumpAndSettle();

    for (var index = 0; index < 4; index++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
    }

    final scrollbar = tester.widget<Scrollbar>(
      find.byKey(const ValueKey('send_contact_autocomplete_scrollbar')),
    );
    expect(scrollbar.controller!.offset, greaterThan(0));

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(_fieldText(tester, 'send_address_field'), '${_shieldedAddress}4');
  });

  testWidgets('equal-sized result changes reset stale autocomplete scroll', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _sendHarness(
        addressBookRepository: _FakeAddressBookRepository([
          for (final prefix in ['Alpha', 'Beta'])
            for (var index = 0; index < 6; index++)
              _contact(
                id: '${prefix.toLowerCase()}-$index',
                label: '$prefix $index',
                network: AddressBookNetwork.zcash,
                address: '$_shieldedAddress$prefix$index',
              ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(_editableIn('send_address_field'));
    await tester.enterText(_editableIn('send_address_field'), 'alpha');
    await tester.pumpAndSettle();

    final scrollbarFinder = find.byKey(
      const ValueKey('send_contact_autocomplete_scrollbar'),
    );
    var scrollbar = tester.widget<Scrollbar>(scrollbarFinder);
    scrollbar.controller!.jumpTo(
      scrollbar.controller!.position.maxScrollExtent,
    );
    await tester.pump();
    expect(scrollbar.controller!.offset, greaterThan(0));

    await tester.enterText(_editableIn('send_address_field'), 'beta');
    await tester.pumpAndSettle();

    scrollbar = tester.widget<Scrollbar>(scrollbarFinder);
    expect(scrollbar.controller!.offset, lessThanOrEqualTo(AppSpacing.xxs));
    expect(find.text('Beta 0'), findsOneWidget);
  });

  testWidgets('keeps contacts label for prefilled and cleared addresses', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _sendHarness(
        addressBookRepository: _FakeAddressBookRepository([
          _contact(
            id: 'alice',
            label: 'Alice',
            network: AddressBookNetwork.zcash,
            address: _shieldedAddress,
          ),
        ]),
        prefill: const SendPrefillArgs(
          id: 'address-book-alice',
          source: 'address-book',
          address: _shieldedAddress,
          label: 'Alice',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(_fieldText(tester, 'send_address_field'), _shieldedAddress);
    // Prefilled address matches the saved contact, so the match line names it.
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Contacts'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('send_address_field')),
      '',
    );
    await tester.pumpAndSettle();
    expect(find.text('Alice'), findsNothing);
    expect(find.text('Contacts'), findsOneWidget);
  });

  testWidgets('contact picker shares scrollbar controller for long lists', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _sendHarness(
        addressBookRepository: _FakeAddressBookRepository([
          for (var index = 0; index < 8; index++)
            _contact(
              id: 'zcash-$index',
              label: 'Contact $index',
              network: AddressBookNetwork.zcash,
              address: '$_shieldedAddress$index',
            ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('send_contacts_button')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final scrollbar = tester.widget<RawScrollbar>(
      find.byKey(const ValueKey('address_book_contact_picker_scrollbar')),
    );
    final listView = tester.widget<ListView>(
      find.descendant(
        of: find.byKey(const ValueKey('address_book_contact_picker_modal')),
        matching: find.byType(ListView),
      ),
    );

    expect(scrollbar.thumbVisibility, isTrue);
    expect(scrollbar.controller, same(listView.controller));
  });

  testWidgets('memo input only opens after a valid shielded address', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(_sendHarness());
    await tester.pumpAndSettle();

    expect(find.text('Add a memo'), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('send_add_memo_card'))),
      const Size(396, 128),
    );

    await tester.tap(find.text('Add a memo'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('send_memo_field')), findsNothing);

    await tester.enterText(_editableIn('send_address_field'), _shieldedAddress);
    await tester.pumpAndSettle();

    expect(find.text('Shielded → Shielded'), findsNothing);
    expect(find.text('Shielded → Transparent'), findsNothing);
    expect(find.text('Add a memo'), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('send_add_memo_card'))),
      const Size(396, 128),
    );

    await tester.tap(find.text('Add a memo'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('send_memo_field')), findsOneWidget);
  });

  testWidgets('hides imported memo controls for transparent recipients', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _sendHarness(
        prefill: const SendPrefillArgs(
          id: 'zip321-transparent',
          source: 'ZIP-321',
          address: _transparentAddress,
          amountText: '0.5',
          memoText: 'Transparent memo',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Shielded → Shielded'), findsNothing);
    expect(find.text('Shielded → Transparent'), findsNothing);
    expect(find.text('Transparent memo'), findsNothing);
    expect(find.text('Add a memo'), findsNothing);
    expect(find.text('Encrypted, for shielded addresses only.'), findsNothing);
    expect(find.byKey(const ValueKey('send_add_memo_card')), findsNothing);
    expect(find.byKey(const ValueKey('send_memo_field')), findsNothing);
  });

  testWidgets('transparent recipient Max fills amount without memo', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _sendHarness(spendableBalance: BigInt.from(500000000)),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      _editableIn('send_address_field'),
      _transparentAddress,
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Use Max'));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(rustApi.estimateSendMaxCalls, 1);
    expect(rustApi.lastEstimateSendMaxToAddress, _transparentAddress);
    expect(rustApi.lastEstimateSendMaxMemo, isNull);
    expect(_fieldText(tester, 'send_amount_field'), isNotEmpty);
    expect(find.text('Max amount unavailable'), findsNothing);
  });

  Future<void> quoteAboveCarriedBalance(WidgetTester tester) async {
    await _setDesktopViewport(tester);
    rustApi.maxAmountZatoshi = BigInt.from(149980000);
    await tester.pumpWidget(
      _sendHarness(
        spendableBalance: BigInt.from(100000000),
        displaySpendableBalance: BigInt.from(100000000),
        displaySpendableFreshness: SpendableBalanceFreshness.lastCompletedSync,
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(_editableIn('send_address_field'), _shieldedAddress);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Use Max'));
    await tester.pumpAndSettle();
    expect(rustApi.estimateSendMaxCalls, 1);
    expect(_fieldText(tester, 'send_amount_field'), '1.4998');
  }

  testWidgets('current Max reaches Review above a carried balance', (
    tester,
  ) async {
    await quoteAboveCarriedBalance(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SendScreen)),
    );
    final before = container.read(syncProvider).requireValue;
    await tester.tap(find.byKey(const ValueKey('send_review_button')));
    await tester.pumpAndSettle();

    expect(rustApi.proposeSendCalls, 1);
    expect(rustApi.lastProposeAmountZatoshi, BigInt.from(149980000));
    expect(find.text('Insufficient shielded balance.'), findsNothing);
    expect(container.read(syncProvider).requireValue, same(before));
    expect(before.isUsingCompletedSpendableSnapshot, isTrue);
    expect(before.displaySpendableBalance, BigInt.from(100000000));
  });

  testWidgets('current Max still reports a native proposal shortfall', (
    tester,
  ) async {
    await quoteAboveCarriedBalance(tester);
    rustApi.proposalError = StateError('Insufficient funds');
    await tester.tap(find.byKey(const ValueKey('send_review_button')));
    await tester.pumpAndSettle();

    expect(rustApi.proposeSendCalls, 1);
    expect(find.byType(SendScreen), findsOneWidget);
    expect(
      find.text('Insufficient shielded balance to cover amount and fee.'),
      findsOneWidget,
    );
  });

  testWidgets('edited Max cannot authorize an amount above the display', (
    tester,
  ) async {
    await quoteAboveCarriedBalance(tester);
    await tester.enterText(_editableIn('send_amount_field'), '1.4');
    await tester.pumpAndSettle();

    expect(find.text('Insufficient shielded balance'), findsOneWidget);
    expect(
      tester
          .widget<AppButton>(find.byKey(const ValueKey('send_review_button')))
          .onPressed,
      isNull,
    );
    expect(rustApi.proposeSendCalls, 0);
  });

  testWidgets('amount field keeps the native ticker suffix while editing', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(_sendHarness());
    await tester.pumpAndSettle();

    _expectAmountIcon(
      tester,
      AppIcons.zcash,
      AppThemeData.light.colors.icon.regular,
    );

    await tester.enterText(_editableIn('send_amount_field'), '1.25');
    await tester.pumpAndSettle();

    _expectAmountIcon(
      tester,
      AppIcons.zcash,
      AppThemeData.light.colors.icon.accent,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('send_amount_field')),
        matching: find.text(kZcashDefaultCurrencyTicker),
      ),
      findsOneWidget,
    );
  });

  testWidgets('zero amount disables review without showing amount error', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _sendHarness(spendableBalance: BigInt.from(1000000000)),
    );
    await tester.pumpAndSettle();

    await tester.enterText(_editableIn('send_address_field'), _shieldedAddress);
    await tester.pumpAndSettle();
    await tester.enterText(_editableIn('send_amount_field'), '0');
    await tester.pumpAndSettle();

    expect(find.text('Invalid amount'), findsNothing);
    expect(find.byKey(const ValueKey('send_amount_error_text')), findsNothing);
    final reviewButton = tester.widget<AppButton>(
      find.byKey(const ValueKey('send_review_button')),
    );
    expect(reviewButton.onPressed, isNull);

    await tester.tap(
      find.byKey(const ValueKey('send_review_button')),
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();

    expect(rustApi.proposeSendCalls, 0);
    expect(find.text('Review Send'), findsNothing);
  });

  testWidgets('amount error appears before recipient is entered', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _sendHarness(spendableBalance: BigInt.from(4258463)),
    );
    await tester.pumpAndSettle();

    await tester.enterText(_editableIn('send_amount_field'), '111111');
    await tester.pumpAndSettle();

    expect(find.text('Insufficient shielded balance'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('send_amount_error_text')),
      findsOneWidget,
    );
    expect(_fieldText(tester, 'send_address_field'), isEmpty);
    expect(find.text('Review'), findsOneWidget);
    expect(rustApi.proposeSendCalls, 0);
  });

  testWidgets(
    'completed sync snapshot stays available while live value is zero',
    (tester) async {
      await _setDesktopViewport(tester);

      await tester.pumpWidget(
        _sendHarness(
          spendableBalance: BigInt.zero,
          displaySpendableBalance: BigInt.from(100000000),
          displaySpendableFreshness:
              SpendableBalanceFreshness.lastCompletedSync,
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(_editableIn('send_amount_field'), '0.5');
      await tester.pumpAndSettle();

      expect(find.text('Insufficient shielded balance'), findsNothing);
      expect(
        find.byKey(const ValueKey('send_amount_error_text')),
        findsNothing,
      );
    },
  );

  testWidgets('active migration exposes only the Ironwood send balance', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _sendHarness(
        spendableBalance: BigInt.from(500000000),
        ironwoodBalance: BigInt.from(100000000),
        migrationCta: IronwoodHomeMigrationCtaState.resume(
          network: kZcashDefaultNetworkName,
          accountUuid: 'account-1',
          status: _migrationStatus('broadcast_scheduled'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(_editableIn('send_amount_field'), '2');
    await tester.pumpAndSettle();

    expect(find.text('Insufficient shielded balance'), findsOneWidget);
  });

  testWidgets(
    'migration sync keeps Ironwood visible and Max waits for authority',
    (tester) async {
      await _setDesktopViewport(tester);
      final authoritativeReady = Completer<void>();
      final syncNotifier = _FakeSyncNotifier(
        spendableBalance: BigInt.zero,
        displaySpendableBalance: BigInt.from(500000000),
        ironwoodBalance: BigInt.zero,
        displayIronwoodBalance: BigInt.from(100000000),
        displaySpendableFreshness: SpendableBalanceFreshness.lastCompletedSync,
        transparentBalance: BigInt.zero,
        authoritativeSpendableReady: authoritativeReady.future,
      );

      await tester.pumpWidget(
        _sendHarness(
          syncNotifier: syncNotifier,
          migrationCta: IronwoodHomeMigrationCtaState.resume(
            network: kZcashDefaultNetworkName,
            accountUuid: 'account-1',
            status: _migrationStatus('broadcast_scheduled'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(_editableIn('send_amount_field'), '0.5');
      await tester.pumpAndSettle();
      expect(find.text('Insufficient shielded balance'), findsNothing);
      await tester.enterText(_editableIn('send_amount_field'), '');
      await tester.pumpAndSettle();
      await tester.enterText(
        _editableIn('send_address_field'),
        _shieldedAddress,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use Max'));
      await tester.pump();

      expect(syncNotifier.authoritativeSpendableWaitCalls, 1);
      expect(rustApi.estimateSendMaxCalls, 0);

      authoritativeReady.complete();
      await tester.pumpAndSettle();

      expect(rustApi.estimateSendMaxCalls, 1);
      expect(_fieldText(tester, 'send_amount_field'), isNotEmpty);
    },
  );

  testWidgets('hides imported memo controls for TEX recipients', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _sendHarness(
        prefill: const SendPrefillArgs(
          id: 'zip321-tex',
          source: 'ZIP-321',
          address: _texAddress,
          amountText: '0.5',
          memoText: 'TEX memo',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    expect(find.text('Shielded → Shielded'), findsNothing);
    expect(find.text('Shielded → Transparent'), findsNothing);
    expect(find.text('TEX memo'), findsNothing);
    expect(find.text('Add a message'), findsNothing);
    expect(find.text('Encrypted, for Shielded Addresses only.'), findsNothing);
  });

  testWidgets('TEX review uses shielded balance and raw address', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _sendHarness(
        spendableBalance: BigInt.from(2000000000),
        transparentBalance: BigInt.from(2000000000),
        prefill: const SendPrefillArgs(
          id: 'zip321-tex-balance',
          source: 'ZIP-321',
          address: _texAddress,
          amountText: '1.0',
          memoText: 'Dropped memo',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    expect(find.text('Insufficient shielded balance'), findsNothing);
    expect(find.text('Insufficient balance'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('send_review_button')));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(rustApi.proposeSendCalls, 1);
    expect(rustApi.lastProposeToAddress, _texAddress);
    expect(rustApi.lastProposeMemo, isNull);
  });

  testWidgets('TEX ignores transparent balance for availability', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _sendHarness(
        spendableBalance: BigInt.from(50000000),
        transparentBalance: BigInt.from(2000000000),
        prefill: const SendPrefillArgs(
          id: 'zip321-tex-transparent-ignored',
          source: 'ZIP-321',
          address: _texAddress,
          amountText: '1.0',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    expect(find.text('Insufficient balance'), findsOneWidget);
    expect(find.text('Insufficient shielded balance'), findsNothing);
    expect(find.text(r'$ 70.00'), findsOneWidget);
    expect(find.text('Review'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('send_review_button')));
    await tester.pumpAndSettle();

    expect(rustApi.proposeSendCalls, 0);
  });

  testWidgets('an address for another network says so, and blocks review', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(_sendHarness());
    await tester.pumpAndSettle();

    await tester.enterText(
      _editableIn('send_address_field'),
      _otherNetworkAddress,
    );
    await tester.pumpAndSettle();

    expect(
      rustApi.lastValidateNetwork,
      kZcashDefaultNetworkName,
      reason: 'validation has to be asked about the network we actually pay on',
    );
    expect(find.text(testL10n.sendRecipientWrongNetwork), findsOneWidget);
    expect(
      find.text('Invalid address'),
      findsNothing,
      reason: 'the address is well-formed, so "invalid" would misdirect',
    );

    await tester.enterText(_editableIn('send_amount_field'), '0.5');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('send_review_button')));
    await tester.pumpAndSettle();

    expect(
      rustApi.proposeSendCalls,
      0,
      reason: 'review stays gated exactly as for any unusable address',
    );
  });

  testWidgets('a malformed address keeps the plain invalid copy', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(_sendHarness());
    await tester.pumpAndSettle();

    await tester.enterText(
      _editableIn('send_address_field'),
      _malformedAddress,
    );
    await tester.pumpAndSettle();

    expect(find.text('Invalid address'), findsOneWidget);
    expect(find.text(testL10n.sendRecipientWrongNetwork), findsNothing);
  });

  testWidgets('fee-specific balance error copy is preserved', (tester) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _sendHarness(spendableBalance: BigInt.from(100000000)),
    );
    await tester.pumpAndSettle();

    await tester.enterText(_editableIn('send_address_field'), _shieldedAddress);
    await tester.pumpAndSettle();
    await tester.enterText(_editableIn('send_amount_field'), '0.99995');
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Insufficient shielded balance (fee:'),
      findsOneWidget,
    );
    expect(find.text('Review'), findsOneWidget);
    expect(rustApi.proposeSendCalls, 0);
  });

  testWidgets('a hardware wallet limit masks what fits while hidden', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    rustApi.estimateFeeError = ApiWalletError(
      code: ApiWalletErrorCode.quantumSafeSignerLimit,
      message: 'Your Keystone can sign up to 8 coins in one payment.',
      signerLimit: ApiSignerLimit(
        device: 'Keystone',
        coins: 8,
        needed: 9,
        sendableZatoshi: BigInt.from(79578000),
      ),
    );

    await tester.pumpWidget(
      _sendHarness(
        spendableBalance: BigInt.from(100000000),
        privacyModeEnabled: true,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(_editableIn('send_address_field'), _shieldedAddress);
    await tester.pumpAndSettle();
    await tester.enterText(_editableIn('send_amount_field'), '0.9');
    await tester.pumpAndSettle();

    expect(
      find.textContaining('You can send up to •••••• ZEC now.'),
      findsOneWidget,
    );
    expect(find.textContaining('0.79578'), findsNothing);
    // The message runs past one line, so it wraps instead of being cut off.
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(
        of: find.byKey(const ValueKey('send_amount_error_text')),
        matching: find.byType(RichText),
      ),
    );
    expect(paragraph.didExceedMaxLines, isFalse);

    // Showing amounts again redraws the same error with its amount.
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SendScreen)),
    );
    await container.read(privacyModeProvider.notifier).set(false);
    await tester.pumpAndSettle();

    expect(
      find.textContaining('You can send up to 0.79578 ZEC now.'),
      findsOneWidget,
    );
  });

  testWidgets('USD amount error stays below the amount field', (tester) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _sendHarness(spendableBalance: BigInt.from(50000000), zecUsdPrice: 100),
    );
    await tester.pumpAndSettle();

    await tester.enterText(_editableIn('send_address_field'), _shieldedAddress);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('send_amount_mode_toggle')));
    await tester.pumpAndSettle();

    await tester.enterText(_editableIn('send_amount_field'), '250');
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('send_amount_error_text')),
      findsOneWidget,
    );
    expect(find.text('Insufficient shielded balance'), findsOneWidget);
    expect(find.text('2.5 $kZcashDefaultCurrencyTicker'), findsOneWidget);
    expect(find.text('Review'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('send_review_button')));
    await tester.pumpAndSettle();

    expect(rustApi.proposeSendCalls, 0);
  });

  testWidgets('USD amount input proposes the converted canonical amount', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _sendHarness(spendableBalance: BigInt.from(1000000000), zecUsdPrice: 100),
    );
    await tester.pumpAndSettle();

    await tester.enterText(_editableIn('send_address_field'), _shieldedAddress);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('send_amount_mode_toggle')));
    await tester.pumpAndSettle();
    _expectAmountIcon(
      tester,
      AppIcons.moneyBag,
      AppThemeData.light.colors.icon.regular,
    );

    await tester.enterText(_editableIn('send_amount_field'), '250');
    await tester.pumpAndSettle();

    _expectAmountIcon(
      tester,
      AppIcons.moneyBag,
      AppThemeData.light.colors.icon.accent,
    );
    expect(_fieldText(tester, 'send_amount_field'), '250');
    expect(find.text('2.5 $kZcashDefaultCurrencyTicker'), findsOneWidget);

    await tester.tap(find.text('Review'));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(rustApi.proposeSendCalls, 1);
    expect(rustApi.lastProposeAmountZatoshi, BigInt.from(250000000));
  });

  testWidgets('USD amount input recomputes when the ZEC price changes', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final zecUsdPriceProvider =
        NotifierProvider<_TestZecUsdPriceNotifier, double?>(
          _TestZecUsdPriceNotifier.new,
        );

    await tester.pumpWidget(
      _sendHarness(
        spendableBalance: BigInt.from(1000000000),
        zecUsdPriceProvider: zecUsdPriceProvider,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(_editableIn('send_address_field'), _shieldedAddress);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('send_amount_mode_toggle')));
    await tester.pumpAndSettle();
    await tester.enterText(_editableIn('send_amount_field'), '250');
    await tester.pumpAndSettle();

    expect(_fieldText(tester, 'send_amount_field'), '250');
    expect(find.text('2.5 $kZcashDefaultCurrencyTicker'), findsOneWidget);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SendScreen)),
      listen: false,
    );
    container.read(zecUsdPriceProvider.notifier).setPrice(200);
    await tester.pumpAndSettle();

    expect(_fieldText(tester, 'send_amount_field'), '250');
    expect(find.text('1.25 $kZcashDefaultCurrencyTicker'), findsOneWidget);

    await tester.tap(find.text('Review'));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(rustApi.proposeSendCalls, 1);
    expect(rustApi.lastProposeAmountZatoshi, BigInt.from(125000000));
  });

  testWidgets('native amount remains reviewable while USD price is loading', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _sendHarness(
        spendableBalance: BigInt.from(1000000000),
        zecUsdPrice: null,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(_editableIn('send_address_field'), _shieldedAddress);
    await tester.pumpAndSettle();
    await tester.enterText(_editableIn('send_amount_field'), '1.25');
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('send_amount_price_loading')),
      findsOneWidget,
    );

    await tester.tap(find.text('Review'));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(rustApi.proposeSendCalls, 1);
    expect(rustApi.lastProposeAmountZatoshi, BigInt.from(125000000));
  });

  testWidgets('hardware TEX sends can proceed to proposal', (tester) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _sendHarness(
        bootstrap: _hardwareBootstrap,
        spendableBalance: BigInt.from(2000000000),
        prefill: const SendPrefillArgs(
          id: 'hardware-tex',
          source: 'ZIP-321',
          address: _texAddress,
          amountText: '0.5',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('send_cta_warning')), findsNothing);

    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();

    expect(rustApi.proposeSendCalls, 1);
  });

  for (final pools in <List<String>>[
    [],
    ['ironwood'],
    ['transparent'],
    ['quantum_safe'],
    ['ironwood', 'transparent'],
    ['ironwood', 'quantum_safe'],
    ['quantum_safe', 'transparent'],
    ['ironwood', 'quantum_safe', 'transparent'],
  ]) {
    testWidgets('Ledger PQ recipient offers only spendable sources $pools', (
      tester,
    ) async {
      await _setDesktopViewport(tester);
      BigInt balance(String pool) =>
          pools.contains(pool) ? BigInt.from(10000000) : BigInt.zero;
      final sync = _FakeSyncNotifier(
        spendableBalance: balance('ironwood'),
        displaySpendableBalance: null,
        ironwoodBalance: balance('ironwood'),
        displaySpendableFreshness: SpendableBalanceFreshness.authoritative,
        transparentBalance: balance('transparent'),
        quantumSafeBalance: balance('quantum_safe'),
        quantumSafeTotalBalance: BigInt.from(20000000),
      );
      SendReviewArgs? captured;
      rustApi.maxAmountZatoshi = BigInt.from(9900000);
      await tester.pumpWidget(
        _sendHarness(
          bootstrap: _ledgerHardwareBootstrap,
          quantumSafe: true,
          syncNotifier: sync,
          onReviewArgs: (args) => captured = args,
          prefill: const SendPrefillArgs(
            id: 'ledger-sources',
            source: 'test',
            address: _quantumSafeAddress,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(testL10n.sendFundingSource),
        pools.length > 1 ? findsOneWidget : findsNothing,
      );
      for (final source in ['ironwood', 'quantum_safe', 'transparent']) {
        expect(
          find.byKey(ValueKey('send_funding_$source')),
          pools.length > 1 && pools.contains(source)
              ? findsOneWidget
              : findsNothing,
        );
      }
      if (pools.isEmpty) {
        expect(
          tester
              .widget<AppButton>(
                find.byKey(const ValueKey('send_review_button')),
              )
              .onPressed,
          isNull,
        );
        return;
      }
      final expected = pools.contains('quantum_safe')
          ? 'quantum_safe'
          : pools.first;
      await tester.tap(find.text(testL10n.sendUseMax));
      await tester.pumpAndSettle();
      expect(rustApi.lastFundingPool, expected);
      await tester.tap(find.byKey(const ValueKey('send_review_button')));
      await tester.pumpAndSettle();
      expect(captured?.fundingPool, expected);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  }

  testWidgets(
    'Ledger updates Max when the selected source stops being spendable',
    (tester) async {
      await _setDesktopViewport(tester);
      final sync = _FakeSyncNotifier(
        spendableBalance: BigInt.zero,
        displaySpendableBalance: null,
        ironwoodBalance: BigInt.zero,
        displaySpendableFreshness: SpendableBalanceFreshness.authoritative,
        transparentBalance: BigInt.from(20000000),
        quantumSafeBalance: BigInt.from(5577000),
      );
      rustApi.maxAmountZatoshi = BigInt.from(5567000);
      await tester.pumpWidget(
        _sendHarness(
          bootstrap: _ledgerHardwareBootstrap,
          quantumSafe: true,
          syncNotifier: sync,
          prefill: const SendPrefillArgs(
            id: 'refresh',
            source: 'test',
            address: _quantumSafeAddress,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(testL10n.sendUseMax));
      await tester.pumpAndSettle();
      expect(rustApi.lastFundingPool, 'quantum_safe');
      expect(_fieldText(tester, 'send_amount_field'), '0.05567');
      rustApi.maxAmountZatoshi = BigInt.from(19998000);
      sync.updatePqBalance(BigInt.zero);
      await tester.pumpAndSettle();
      expect(find.text(testL10n.sendFundingSource), findsNothing);
      expect(rustApi.lastFundingPool, 'transparent');
      expect(_fieldText(tester, 'send_amount_field'), '0.19998');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  for (final pool in ['transparent', 'ironwood']) {
    testWidgets('Ledger $pool funding choice reaches fee, Max and proposal', (
      tester,
    ) async {
      await _setDesktopViewport(tester);
      SendReviewArgs? captured;
      final sync = _FakeSyncNotifier(
        spendableBalance: BigInt.from(68935000),
        displaySpendableBalance: null,
        ironwoodBalance: BigInt.from(68935000),
        displaySpendableFreshness: SpendableBalanceFreshness.authoritative,
        transparentBalance: BigInt.from(20000000),
        quantumSafeBalance: BigInt.from(5577000),
      );
      rustApi.maxAmountZatoshi = BigInt.from(
        pool == 'ironwood' ? 68931000 : 19998000,
      );
      await tester.pumpWidget(
        _sendHarness(
          bootstrap: _ledgerHardwareBootstrap,
          syncNotifier: sync,
          quantumSafe: true,
          onReviewArgs: (args) => captured = args,
          prefill: const SendPrefillArgs(
            id: 'source-choice',
            source: 'test',
            address: _quantumSafeAddress,
            amountText: '0.01',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(rustApi.lastFundingPool, 'quantum_safe');
      sync.discoveryRequests.clear();
      await tester.tap(find.byKey(ValueKey('send_funding_$pool')));
      await tester.pumpAndSettle();
      expect(rustApi.lastFundingPool, pool);
      // Editing the source invalidates the preceding quote, then resolves Max for that source.
      await tester.tap(find.text('Use Max'));
      await tester.pumpAndSettle();
      expect(rustApi.lastFundingPool, pool);
      expect(rustApi.estimateSendMaxCalls, 1);
      expect(sync.discoveryRequests, isNotEmpty);
      expect(sync.discoveryRequests, everyElement(pool != 'ironwood'));
      await tester.tap(find.byKey(const ValueKey('send_review_button')));
      await tester.pumpAndSettle();
      expect(captured?.fundingPool, pool);
      expect(rustApi.lastFundingPool, pool);
      expect(sync.discoveryRequests.last, isTrue);
      expect(captured?.amountZatoshi, rustApi.maxAmountZatoshi);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  }

  testWidgets('Ledger PQ payment carries the Max quote into review', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    SendReviewArgs? captured;
    rustApi.maxAmountZatoshi = BigInt.from(5620000);
    await tester.pumpWidget(
      _sendHarness(
        bootstrap: _ledgerHardwareBootstrap,
        quantumSafe: true,
        quantumSafeBalance: BigInt.from(5630000),
        spendableBalance: BigInt.zero,
        onReviewArgs: (args) => captured = args,
        prefill: const SendPrefillArgs(
          id: 'ledger-max',
          source: 'test',
          address: _quantumSafeAddress,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(testL10n.sendUseMax));
    await tester.pumpAndSettle();
    expect(rustApi.lastEstimateSendMaxToAddress, _quantumSafeAddress);
    expect(rustApi.lastFundingPool, 'quantum_safe');
    await tester.tap(find.byKey(const ValueKey('send_review_button')));
    await tester.pumpAndSettle();
    expect(captured?.amountZatoshi, rustApi.maxAmountZatoshi);
    expect(captured?.fundingPool, 'quantum_safe');
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  for (final hasShielded in [false, true]) {
    testWidgets('Ledger shields PQ funds with shielded balance $hasShielded', (
      tester,
    ) async {
      await _setDesktopViewport(tester);
      SendReviewArgs? captured;
      final balance = hasShielded ? BigInt.from(100000000) : BigInt.zero;
      await tester.pumpWidget(
        _sendHarness(
          bootstrap: _ledgerHardwareBootstrap,
          quantumSafe: true,
          quantumSafeBalance: BigInt.from(200000000),
          spendableBalance: balance,
          ironwoodBalance: balance,
          transparentBalance: BigInt.from(500000000),
          onReviewArgs: (args) => captured = args,
          prefill: const SendPrefillArgs(
            id: 'ledger-shield',
            source: 'test',
            address: _shieldedAddress,
            amountText: '0.1',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(rustApi.lastFundingPool, hasShielded ? isNull : 'quantum_safe');
      final pq = find.byKey(const ValueKey('send_funding_quantum_safe'));
      expect(pq, hasShielded ? findsOneWidget : findsNothing);
      if (hasShielded) {
        await tester.tap(pq);
        await tester.pumpAndSettle();
      }
      expect(rustApi.lastFundingPool, 'quantum_safe');
      expect(find.byKey(const ValueKey('send_memo_field')), findsNothing);
      await tester.enterText(_editableIn('send_amount_field'), '3');
      await tester.pumpAndSettle();
      expect(
        find.text('Not enough spendable Quantum-Safe funds.'),
        findsOneWidget,
      );
      rustApi.estimateFeeError = 'This path requires an Ironwood receiver';
      await tester.enterText(_editableIn('send_amount_field'), '0.2');
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Choose a unified address with an Ironwood receiver to send Quantum-Safe funds.',
        ),
        findsOneWidget,
      );
      rustApi.estimateFeeError = null;
      await tester.tap(find.text('Use Max'));
      await tester.pumpAndSettle();
      expect(rustApi.lastFundingPool, 'quantum_safe');
      expect(rustApi.estimateSendMaxCalls, 1);
      await tester.enterText(_editableIn('send_amount_field'), '0.1');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('send_review_button')));
      await tester.pumpAndSettle();
      expect(captured?.fundingPool, 'quantum_safe');
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  }

  for (final (address, pool) in [
    (_quantumSafeAddress, 'ironwood'),
    (_shieldedAddress, 'quantum_safe'),
  ]) {
    testWidgets('Keystone sends from $pool through Review', (tester) async {
      await _setDesktopViewport(tester);
      SendReviewArgs? captured;
      await tester.pumpWidget(
        _sendHarness(
          bootstrap: _hardwareBootstrap,
          quantumSafe: true,
          quantumSafeBalance: BigInt.from(200000000),
          spendableBalance: BigInt.from(100000000),
          ironwoodBalance: BigInt.from(100000000),
          onReviewArgs: (args) => captured = args,
          prefill: SendPrefillArgs(
            id: 'keystone-cross-pool',
            source: 'test',
            address: address,
            amountText: '0.1',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(testL10n.sendFundingPublic), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('send_funding_$pool')));
      await tester.pumpAndSettle();
      expect(rustApi.lastFundingPool, pool);
      await tester.tap(find.byKey(const ValueKey('send_review_button')));
      await tester.pumpAndSettle();
      expect(captured?.fundingPool, pool);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  }

  testWidgets('Ledger TEX sends can proceed to proposal', (tester) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _sendHarness(
        bootstrap: _ledgerHardwareBootstrap,
        spendableBalance: BigInt.from(2000000000),
        prefill: const SendPrefillArgs(
          id: 'ledger-tex',
          source: 'ZIP-321',
          address: _texAddress,
          amountText: '0.5',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('send_cta_warning')), findsNothing);
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    expect(rustApi.proposeSendCalls, 1);
  });

  testWidgets('hardware TEX address remains available before amount', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _sendHarness(
        bootstrap: _hardwareBootstrap,
        spendableBalance: BigInt.from(2000000000),
        prefill: const SendPrefillArgs(
          id: 'hardware-tex-no-amount',
          source: 'ZIP-321',
          address: _texAddress,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    expect(_fieldText(tester, 'send_amount_field'), isEmpty);
    expect(find.byKey(const ValueKey('send_cta_warning')), findsNothing);
    expect(find.text('Shielded → Shielded'), findsNothing);
    expect(find.text('Shielded → Transparent'), findsNothing);
    expect(rustApi.proposeSendCalls, 0);
  });

  testWidgets('explains the external receive confirmation policy', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(_sendHarness());
    await tester.pumpAndSettle();

    final tooltip = tester.widget<Tooltip>(
      find.byWidgetPredicate(
        (widget) =>
            widget is Tooltip &&
            widget.richMessage?.toPlainText().contains(
                  'Your spendable balance may be lower',
                ) ==
                true,
      ),
    );

    expect(
      tooltip.richMessage?.toPlainText(),
      contains('6 for funds received from others'),
    );
  });

  // The desktop mirror of mobile_send_screen_test's request-framing group.
  // `_activePaymentRequest` decides whether the review screen says "Requested
  // by <label>", and the label is attacker-controlled: it must not survive
  // being pointed at a recipient the request never named.
  group('payment-request framing on the desktop composer', () {
    Future<SendReviewArgs?> pumpAndReview(
      WidgetTester tester, {
      required SendPrefillArgs prefill,
      Future<void> Function(WidgetTester tester)? edit,
    }) async {
      await _setDesktopViewport(tester);
      SendReviewArgs? captured;

      await tester.pumpWidget(
        _sendHarness(prefill: prefill, onReviewArgs: (args) => captured = args),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();

      if (edit != null) {
        await edit(tester);
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pumpAndSettle();
      }

      await tester.tap(find.byKey(const ValueKey('send_review_button')));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();

      return captured;
    }

    const request = SendPrefillArgs(
      id: 'payment-uri-framing',
      source: kPaymentUriPrefillSource,
      address: _shieldedAddress,
      amountText: '1.25',
      label: 'Acme coffee',
    );

    testWidgets('an accepted request reaches review as a request', (
      tester,
    ) async {
      final args = await pumpAndReview(tester, prefill: request);

      expect(args, isNotNull);
      expect(args!.isPaymentRequest, isTrue);
      expect(args.requestedBy, 'Acme coffee');
      expect(args.requestedAmountZatoshi, BigInt.from(125000000));
      expect(args.amountZatoshi, BigInt.from(125000000));
    });

    testWidgets('the framing survives editing the amount', (tester) async {
      final args = await pumpAndReview(
        tester,
        prefill: request,
        edit: (tester) async {
          await tester.enterText(_editableIn('send_amount_field'), '0.5');
        },
      );

      expect(args, isNotNull);
      expect(args!.isPaymentRequest, isTrue);
      expect(args.requestedBy, 'Acme coffee');
      expect(
        args.requestedAmountZatoshi,
        BigInt.from(125000000),
        reason: 'the review states what was asked for beside what is sent',
      );
      expect(args.amountZatoshi, BigInt.from(50000000));
    });

    testWidgets('retyping the recipient drops the framing', (tester) async {
      // Otherwise the review says "Requested by Acme coffee" over an address
      // that merchant never named — an attacker-controlled label attached to
      // an unrelated recipient.
      final args = await pumpAndReview(
        tester,
        prefill: request,
        edit: (tester) async {
          await tester.enterText(
            _editableIn('send_address_field'),
            _otherShieldedAddress,
          );
        },
      );

      expect(args, isNotNull);
      expect(args!.address, _otherShieldedAddress);
      expect(args.isPaymentRequest, isFalse);
      expect(args.requestedBy, isNull);
      expect(args.requestedAmountZatoshi, isNull);
    });
  });
}

const _figmaModalSurfaceShadows = [
  BoxShadow(color: Color(0x14000000), offset: Offset(0, 14), blurRadius: 28),
  BoxShadow(color: Color(0x08000000), offset: Offset(0, -6), blurRadius: 12),
  BoxShadow(color: Color(0x0F000000), offset: Offset(0, 2), blurRadius: 8),
];

MigrationStatus _migrationStatus(String phase) {
  return MigrationStatus(
    phase: phase,
    activeRunId: 'run-1',
    targetValuesZatoshi: frb.Uint64List(0),
    preparedNoteCount: 0,
    denominationConfirmationCount: 0,
    denominationConfirmationTarget: 0,
    denominationSplitCompletedCount: 0,
    denominationSplitTotalCount: 0,
    pendingTxCount: 1,
    broadcastedTxCount: 0,
    confirmedTxCount: 0,
    totalCount: 1,
    signedChildPcztCount: 1,
    pendingSplitStageCount: 0,
    canAbandon: false,
    signingBatchLimit: 0,
    scheduleMeanDelayBlocks: 144,
    scheduleMaxDelayBlocks: 576,
    scheduledBroadcasts: const [],
    parts: const [],
  );
}

Widget _sendHarness({
  bool? postQuantumActive,
  SendPrefillArgs? prefill,
  AddressBookRepository? addressBookRepository,
  Future<Map<String, AccountInfo>>? ownAccounts,
  AppBootstrapState? bootstrap,
  BigInt? spendableBalance,
  BigInt? displaySpendableBalance,
  BigInt? ironwoodBalance,
  BigInt? displayIronwoodBalance,
  SpendableBalanceFreshness displaySpendableFreshness =
      SpendableBalanceFreshness.authoritative,
  BigInt? transparentBalance,
  double? zecUsdPrice = 70,
  NotifierProvider<_TestZecUsdPriceNotifier, double?>? zecUsdPriceProvider,
  IronwoodHomeMigrationCtaState migrationCta =
      const IronwoodHomeMigrationCtaState.hidden(),
  _FakeSyncNotifier? syncNotifier,
  void Function()? warmProvingKey,
  void Function(SendReviewArgs?)? onReviewArgs,
  bool realReview = false,
  PaymentRequestPrecheck? precheck,
  SpendableWait? spendableWait,
  NotifierProvider<_SpendableWaitSource, SpendableWait?>? spendableWaitSource,
  bool privacyModeEnabled = false,
  bool quantumSafe = false,
  BigInt? quantumSafeBalance,
}) {
  final router = GoRouter(
    initialLocation: '/send',
    routes: [
      GoRoute(
        path: '/send',
        builder: (_, _) => SendScreen(prefill: prefill),
      ),
      GoRoute(
        path: '/send/review',
        builder: (_, state) {
          onReviewArgs?.call(state.extra as SendReviewArgs?);
          if (realReview) {
            return SendReviewScreen(args: state.extra! as SendReviewArgs);
          }
          return const SizedBox.shrink();
        },
      ),
    ],
  );

  return ProviderScope(
    overrides: [
      bonsaiConfiguredProvider.overrideWithValue(quantumSafe),
      bonsaiHardwareEnabledProvider.overrideWithValue(quantumSafe),
      appBootstrapProvider.overrideWithValue(bootstrap ?? _bootstrap),
      // Bonsai's Quantum-Safe fixtures predate activation gating, so they
      // stand for an active Post-quantum chain unless a test says otherwise.
      if (postQuantumActive != null || quantumSafe)
        postQuantumActiveProvider.overrideWithValue(postQuantumActive ?? true),
      if (spendableWait != null)
        spendableWaitProvider.overrideWith((ref, accountUuid) => spendableWait),
      if (spendableWaitSource != null)
        spendableWaitProvider.overrideWith(
          (ref, accountUuid) => ref.watch(spendableWaitSource),
        ),
      if (privacyModeEnabled)
        privacyModeProvider.overrideWith(() => _FixedPrivacy(true)),
      if (realReview || ownAccounts != null)
        ownAccountAddressesProvider.overrideWith(
          (ref) => ownAccounts ?? Future.value(const <String, AccountInfo>{}),
        ),
      if (realReview)
        zecHomeUsdUnitPriceProvider.overrideWithValue(zecUsdPrice),
      sendWalletDbPathProvider.overrideWithValue(() async => '/tmp/test.db'),
      sendProvingKeyWarmupProvider.overrideWithValue(warmProvingKey ?? () {}),
      ironwoodHomeMigrationCtaProvider.overrideWithValue(
        AsyncValue.data(migrationCta),
      ),
      zecUsdPriceProvider == null
          ? zecLiveUsdUnitPriceProvider.overrideWithValue(zecUsdPrice)
          : zecLiveUsdUnitPriceProvider.overrideWith(
              (ref) => ref.watch(zecUsdPriceProvider),
            ),
      syncProvider.overrideWith(
        () =>
            syncNotifier ??
            _FakeSyncNotifier(
              spendableBalance: spendableBalance ?? BigInt.from(500000000),
              displaySpendableBalance: displaySpendableBalance,
              ironwoodBalance: ironwoodBalance ?? BigInt.zero,
              quantumSafeBalance: quantumSafeBalance,
              displayIronwoodBalance: displayIronwoodBalance,
              displaySpendableFreshness: displaySpendableFreshness,
              transparentBalance: transparentBalance ?? BigInt.zero,
            ),
      ),
      if (addressBookRepository != null)
        addressBookRepositoryProvider.overrideWithValue(addressBookRepository),
      if (precheck != null)
        paymentRequestPrecheckProvider.overrideWithValue(precheck),
    ],
    child: MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: router,
      builder: (_, child) => AppTheme(data: AppThemeData.light, child: child!),
    ),
  );
}

const _mnemonicPopoverShadows = [
  BoxShadow(color: Color(0x0F000000), blurRadius: 8, offset: Offset(0, 2)),
  BoxShadow(color: Color(0x08000000), blurRadius: 12, offset: Offset(0, -6)),
  BoxShadow(color: Color(0x14000000), blurRadius: 28, offset: Offset(0, 14)),
];

AddressBookContact _contact({
  required String id,
  required String label,
  required AddressBookNetwork network,
  required String address,
}) {
  return AddressBookContact(
    id: id,
    label: label,
    network: network,
    address: address,
    profilePictureId: 'pfp-01',
    createdAtMs: 1,
    updatedAtMs: 1,
  );
}

class _FakeAddressBookRepository implements AddressBookRepository {
  _FakeAddressBookRepository(List<AddressBookContact> contacts)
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

class _DelayedAddressBookRepository implements AddressBookRepository {
  final _contacts = Completer<List<AddressBookContact>>();

  void complete(List<AddressBookContact> contacts) {
    _contacts.complete([...contacts]);
  }

  @override
  Future<List<AddressBookContact>> loadContacts() => _contacts.future;

  @override
  Future<void> saveContacts(List<AddressBookContact> contacts) async {}
}

Future<void> _setDesktopViewport(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(1080, 720));
  addTearDown(() async {
    await tester.binding.setSurfaceSize(null);
  });
}

String _fieldText(WidgetTester tester, String keyValue) {
  final editable = tester.widget<EditableText>(_editableIn(keyValue));
  return editable.controller.text;
}

final _receivedWaiting = SpendableWait(
  availableNow: BigInt.from(120000000),
  changeWaiting: BigInt.zero,
  receivedWaiting: BigInt.from(130000000),
  receivedWait: const AvailableIn.minutes(1, 3),
);

class _SpendableWaitSource extends Notifier<SpendableWait?> {
  @override
  SpendableWait? build() => null;

  void set(SpendableWait? wait) => state = wait;
}

/// The plain text of the tooltip beside Use Max.
String _spendableTooltipText(WidgetTester tester) => tester
    .widget<AppTooltip>(find.byKey(const ValueKey('send_spendable_tooltip')))
    .richMessage!
    .toPlainText();

class _FixedPrivacy extends PrivacyModeNotifier {
  _FixedPrivacy(this.enabled);

  final bool enabled;

  @override
  bool build() => enabled;

  /// Applies the change at once, without the secure storage a real toggle
  /// writes.
  @override
  Future<void> set(bool hidden) async => state = hidden;
}

Finder _editableIn(String keyValue) {
  return find.descendant(
    of: find.byKey(ValueKey(keyValue)),
    matching: find.byType(EditableText),
  );
}

void _expectAmountIcon(WidgetTester tester, String name, Color color) {
  final icon = tester.widget<AppIcon>(
    find.descendant(
      of: find.byKey(const ValueKey('send_amount_field')),
      matching: find.byWidgetPredicate(
        (widget) => widget is AppIcon && widget.name == name,
      ),
    ),
  );

  expect(icon.name, name);
  expect(icon.size, 20);
  expect(icon.color, color);
}

final _bootstrap = AppBootstrapState(
  initialLocation: '/send',
  initialAccountState: const AccountState(
    accounts: [AccountInfo(uuid: 'account-1', name: 'Account 1', order: 0)],
    activeAccountUuid: 'account-1',
    activeAddress: 'u1activeaddress',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: kZcashDefaultNetworkName,
  rpcEndpointConfig: defaultRpcEndpointConfig(kZcashDefaultNetworkName),
  themeMode: ThemeMode.system,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

final _hardwareBootstrap = AppBootstrapState(
  initialLocation: '/send',
  initialAccountState: const AccountState(
    accounts: [
      AccountInfo(
        uuid: 'account-1',
        name: 'Keystone',
        order: 0,
        isHardware: true,
      ),
    ],
    activeAccountUuid: 'account-1',
    activeAddress: 'u1activeaddress',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: kZcashDefaultNetworkName,
  rpcEndpointConfig: defaultRpcEndpointConfig(kZcashDefaultNetworkName),
  themeMode: ThemeMode.system,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

final _ledgerHardwareBootstrap = AppBootstrapState(
  initialLocation: '/send',
  initialAccountState: const AccountState(
    accounts: [
      AccountInfo(
        uuid: 'account-1',
        name: 'Ledger',
        order: 0,
        isHardware: true,
        hardwareSignerKind: HardwareSignerKind.ledger,
      ),
    ],
    activeAccountUuid: 'account-1',
    activeAddress: 'u1activeaddress',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: kZcashDefaultNetworkName,
  rpcEndpointConfig: defaultRpcEndpointConfig(kZcashDefaultNetworkName),
  themeMode: ThemeMode.system,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

class _FakeSyncNotifier extends SyncNotifier {
  void updatePqBalance(BigInt amount) {
    state = AsyncData(
      SyncState(
        accountUuid: 'account-1',
        hasAccountScopedData: true,
        quantumSafeBalance: amount,
        quantumSafeTotalBalance: amount,
        spendableBalance: spendableBalance,
        ironwoodBalance: ironwoodBalance,
        transparentBalance: transparentBalance,
      ),
    );
  }

  BigInt? balanceAfterRelease;
  void setFunding({required int pq, required int ironwood}) {
    final notes = BigInt.from(ironwood);
    state = AsyncData(
      state.requireValue.copyWith(
        quantumSafeBalance: BigInt.from(pq),
        hasQuantumSafeBalanceData: true,
        ironwoodBalance: notes,
        displayIronwoodBalance: notes,
        spendableBalance: notes,
        displaySpendableBalance: notes,
      ),
    );
  }

  void restoreSpendable(BigInt balance) {
    state = AsyncData(
      state.requireValue.copyWith(
        spendableBalance: balance,
        displaySpendableBalance: balance,
      ),
    );
  }

  @override
  Future<void> refreshAfterProposalRelease(String accountUuid) async {
    final balance = balanceAfterRelease;
    if (balance != null && ref.mounted) restoreSpendable(balance);
  }

  _FakeSyncNotifier({
    required this.spendableBalance,
    required this.displaySpendableBalance,
    required this.ironwoodBalance,
    this.quantumSafeBalance,
    this.quantumSafeTotalBalance,
    this.displayIronwoodBalance,
    required this.displaySpendableFreshness,
    required this.transparentBalance,
    this.authoritativeSpendableReady,
  });

  final BigInt spendableBalance;
  final BigInt? displaySpendableBalance;
  final BigInt ironwoodBalance;
  final BigInt? quantumSafeBalance;
  final BigInt? quantumSafeTotalBalance;
  final BigInt? displayIronwoodBalance;
  final SpendableBalanceFreshness displaySpendableFreshness;
  final BigInt transparentBalance;
  final Future<void>? authoritativeSpendableReady;
  int authoritativeSpendableWaitCalls = 0;
  final discoveryRequests = <bool>[];

  @override
  Future<SyncState> build() async => SyncState(
    accountUuid: 'account-1',
    hasAccountScopedData: true,
    quantumSafeBalance: quantumSafeBalance,
    quantumSafeTotalBalance: quantumSafeTotalBalance ?? quantumSafeBalance,
    hasQuantumSafeBalanceData: quantumSafeBalance != null,
    spendableBalance: spendableBalance,
    displaySpendableBalance: displaySpendableBalance,
    ironwoodBalance: ironwoodBalance,
    displayIronwoodBalance: displayIronwoodBalance,
    displaySpendableFreshness: displaySpendableFreshness,
    transparentBalance: transparentBalance,
    totalBalance: spendableBalance + transparentBalance,
  );

  @override
  Future<T> runWithAuthoritativeSpendable<T>({
    required String accountUuid,
    required Future<T> Function() operation,
    bool quantumSafe = false,
    bool prepareHardwareKeys = false,
  }) async {
    discoveryRequests.add(quantumSafe);
    await waitForAuthoritativeSpendable(accountUuid: accountUuid);
    await waitForAuthoritativeSpendable(accountUuid: accountUuid);
    return operation();
  }

  @override
  Future<void> waitForAuthoritativeSpendable({
    required String accountUuid,
    Duration timeout = const Duration(seconds: 30),
    bool requireScanComplete = false,
  }) async {
    authoritativeSpendableWaitCalls++;
    await authoritativeSpendableReady;
  }
}

class _TestZecUsdPriceNotifier extends Notifier<double?> {
  @override
  double? build() => 100;

  void setPrice(double? price) {
    state = price;
  }
}

class _RustApiFake implements RustLibApi {
  String? lastFundingPool;
  int discardCalls = 0;

  @override
  Future<void> crateApiSyncDiscardProposal({
    required BigInt proposalId,
    required String sendFlowId,
  }) async {
    discardCalls++;
  }

  int proposeSendCalls = 0;
  String? lastValidateNetwork;
  int estimateSendMaxCalls = 0;
  Object? maxError;
  BigInt maxAmountZatoshi = BigInt.from(499990000);
  Object? proposalError;
  Object? estimateFeeError;
  Completer<void>? proposalGate;
  String? lastProposeToAddress;
  String? lastEstimateFeeToAddress;
  String? lastFeePool;
  String? lastMaxPool;
  String? lastProposeMemo;
  BigInt? lastProposeAmountZatoshi;
  String? lastEstimateSendMaxToAddress;
  String? lastEstimateSendMaxMemo;

  void reset() {
    discardCalls = 0;
    lastValidateNetwork = null;
    proposeSendCalls = 0;
    estimateSendMaxCalls = 0;
    maxError = null;
    maxAmountZatoshi = BigInt.from(499990000);
    proposalError = null;
    estimateFeeError = null;
    proposalGate = null;
    lastProposeToAddress = null;
    lastEstimateFeeToAddress = null;
    lastFeePool = null;
    lastMaxPool = null;
    lastProposeMemo = null;
    lastProposeAmountZatoshi = null;
    lastEstimateSendMaxToAddress = null;
    lastEstimateSendMaxMemo = null;
  }

  @override
  Future<AddressValidationResult> crateApiSyncValidateAddress({
    required String address,
    required String network,
  }) async {
    lastValidateNetwork = network;
    if (address == _quantumSafeAddress) {
      return const AddressValidationResult(
        isValid: true,
        addressType: 'quantum_safe',
        wrongNetwork: false,
      );
    }
    if (address == _otherNetworkAddress) {
      return const AddressValidationResult(
        isValid: false,
        addressType: 'unified',
        wrongNetwork: true,
      );
    }
    if (address == _malformedAddress) {
      return const AddressValidationResult(
        isValid: false,
        addressType: 'invalid',
        wrongNetwork: false,
      );
    }
    if (address == 'pq-test') {
      return const AddressValidationResult(
        isValid: true,
        addressType: 'quantum_safe',
        wrongNetwork: false,
      );
    }
    if (address == _texAddress) {
      return const AddressValidationResult(
        isValid: true,
        addressType: 'tex',
        wrongNetwork: false,
      );
    }
    if (address == _transparentAddress) {
      return const AddressValidationResult(
        isValid: true,
        addressType: 'transparent',
        wrongNetwork: false,
        texAddress: _texAddress,
      );
    }
    return const AddressValidationResult(
      isValid: true,
      addressType: 'unified',
      wrongNetwork: false,
    );
  }

  @override
  Future<BigInt> crateApiSyncEstimateFee({
    required String dbPath,
    required String network,
    required String accountUuid,
    required String toAddress,
    required BigInt amountZatoshi,
    String? memo,
    String? fundingPool,
  }) async {
    lastEstimateFeeToAddress = toAddress;
    lastFundingPool = fundingPool;
    lastFeePool = fundingPool;
    final error = estimateFeeError;
    if (error != null) throw error;
    return BigInt.from(10000);
  }

  @override
  Future<SendMaxEstimateResult> crateApiSyncEstimateSendMax({
    required String dbPath,
    required String network,
    required String accountUuid,
    required String toAddress,
    String? memo,
    String? fundingPool,
  }) async {
    estimateSendMaxCalls++;
    lastMaxPool = fundingPool;
    lastEstimateSendMaxToAddress = toAddress;
    lastFundingPool = fundingPool;
    lastEstimateSendMaxMemo = memo;
    if (maxError case final error?) throw error;
    return SendMaxEstimateResult(
      amountZatoshi: maxAmountZatoshi,
      feeZatoshi: BigInt.from(10000),
      needsSaplingParams: false,
    );
  }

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
    proposeSendCalls++;
    lastProposeToAddress = toAddress;
    lastFundingPool = fundingPool;
    lastProposeMemo = memo;
    lastProposeAmountZatoshi = amountZatoshi;
    await proposalGate?.future;
    if (proposalError case final error?) throw error;
    return ProposalResult(
      proposalId: BigInt.one,
      needsSaplingParams: false,
      feeZatoshi: BigInt.from(10000),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _shieldedAddress =
    'u1testshieldedaddress000000000000000000000000000000000000000000000000000';

/// A second address the fake validates as an ordinary unified recipient, so a
/// test can retype the recipient away from the one a request named.
const _otherShieldedAddress =
    'u1othershieldedaddress00000000000000000000000000000000000000000000000000';
const _transparentAddress = 't1transparentdestination0000000000000000000';
const _texAddress = 'tex1s2rt77ggv6q989lr49rkgzmh5slsksa9khdgte';

/// A real address that this build cannot pay because it belongs to another
/// Zcash network — Rust reports it as not-valid plus `wrongNetwork`.
const _otherNetworkAddress =
    'utest1testnetshieldedaddress0000000000000000000000000000000000000000000';
const _malformedAddress = 'not-an-address';

PaymentRequestPrecheck _readyPrecheck() => PaymentRequestPrecheck(
  readNetworkName: () => kZcashDefaultNetworkName,
  spendableIsAuthoritativeNow: () => true,
  validateAddress: ({required String address, required String network}) async =>
      const AddressValidationResult(
        isValid: true,
        addressType: 'unified',
        wrongNetwork: false,
      ),
  proposeTransfer:
      ({
        required String accountUuid,
        required String sendFlowId,
        required String address,
        required String addressType,
        required BigInt amountZatoshi,
        String? memo,
        bool isPaymentRequest = false,
        String? requestedBy,
        BigInt? requestedAmountZatoshi,
        required String fundingPool,
      }) async => SendReviewArgs(
        proposalId: BigInt.from(77),
        sendFlowId: sendFlowId,
        proposalAccountUuid: accountUuid,
        address: address,
        addressType: addressType,
        amountZatoshi: amountZatoshi,
        feeZatoshi: BigInt.from(10000),
        needsSaplingParams: false,
        isPaymentRequest: isPaymentRequest,
      ),
  discardProposal:
      ({
        required BigInt proposalId,
        required String sendFlowId,
        required String logContext,
        required String accountUuid,
      }) async => true,
);

const _quantumSafeAddress =
    'turegtest1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq';

import 'package:flutter/material.dart' show MaterialApp;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/formatting/address_display.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/widgets/app_profile_picture.dart';
import 'package:zcash_wallet/src/core/widgets/review_buttons_stack.dart';
import 'package:zcash_wallet/src/core/widgets/review_info_row.dart';
import 'package:zcash_wallet/src/core/widgets/review_list_row.dart';
import 'package:zcash_wallet/src/core/widgets/review_wrap_card.dart';
import 'package:zcash_wallet/src/features/send/screens/keystone_send_scan_screen.dart';
import 'package:zcash_wallet/src/features/send/widgets/send_review_content_view.dart';
import 'package:zcash_wallet/src/features/send/widgets/send_review_layout.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

import '../../support/test_l10n.dart';

const _address =
    'u1950915183f0fed838d6d2dd92d6f4111ed3c6dd4e3eb19a3702b'
    '73d57f73c6dc05121591a83861cd190591';

const _transparentAddress = 't1PV7nyJ3J6pZBh6sCrd5dSDd6uhXGVSpEX';

const _texAddress = 'tex1s2rt77ggv6q989lr49rkgzmh5slsksa9khdgte';

const _memo = 'Zcash is a privacy-focused ...';

void main() {
  testWidgets('only validated recipients requesting discovery show PIR', (
    tester,
  ) async {
    for (final (address, validated, showPir) in [
      ('zutest1example', true, false),
      ('zpirtest1invalid', false, false),
      ('zpirtest1example', true, true),
    ]) {
      await _pump(
        tester,
        SendReviewContentView(
          amountText: '0.01 TAZ',
          hybridEncryption: validated,
          recipient: SendReviewAddressRecipient(address: address),
          feeText: '0.00064 TAZ',
        ),
      );
      expect(find.text('PIR'), showPir ? findsOneWidget : findsNothing);
      if (showPir) {
        expect(find.text(testL10n.hybridEncryption), findsOneWidget);
        await tester.tap(find.text('PIR'));
        await tester.pumpAndSettle();
        expect(find.text(testL10n.pirDiscoveryRequestTooltip), findsOneWidget);
        expect(find.text(testL10n.pirDiscoveryTooltip), findsNothing);
        await tester.pump(const Duration(seconds: 9));
        await tester.pumpAndSettle();
      }
    }
  });

  testWidgets('labels only payments with hybrid encryption', (tester) async {
    for (final enabled in [true, false]) {
      await _pump(
        tester,
        SendReviewContentView(
          amountText: '0.10 TAZ',
          hybridEncryption: enabled,
          recipient: const SendReviewAddressRecipient(address: _address),
          feeText: '0.00064 TAZ',
        ),
      );
      expect(
        find.text('Post-quantum encryption'),
        enabled ? findsOneWidget : findsNothing,
      );
      if (enabled) {
        await tester.tap(find.text('Post-quantum encryption'));
        await tester.pumpAndSettle();
        expect(find.text(testL10n.hybridEncryptionTooltip), findsOneWidget);
        await tester.pump(const Duration(seconds: 9));
        await tester.pumpAndSettle();
      }
    }
  });

  testWidgets('address variant renders the full review layout', (tester) async {
    var confirms = 0;
    var cancels = 0;
    var reveals = 0;
    await _pump(
      tester,
      SendReviewContentView(
        amountText: '123.12 ZEC',
        fiatText: r'$250.12',
        recipient: const SendReviewAddressRecipient(address: _address),
        memoText: _memo,
        feeText: '0.012 ZEC',
        onConfirm: () => confirms++,
        onCancel: () => cancels++,
        onShowFullAddress: () => reveals++,
      ),
    );

    expect(find.text('Review send'), findsOneWidget);
    expect(find.text('Amount'), findsOneWidget);
    expect(find.text('123.12 ZEC'), findsOneWidget);
    expect(find.text(r'$250.12'), findsOneWidget);
    expect(find.text('To'), findsOneWidget);
    expect(find.text(truncatedAddress(_address)), findsOneWidget);
    expect(find.text('Shielded'), findsOneWidget);
    expect(find.text('Message'), findsOneWidget);
    expect(find.text(_memo), findsOneWidget);
    expect(find.text('Tx fee'), findsOneWidget);
    expect(find.text('0.012 ZEC'), findsOneWidget);
    expect(find.byType(ReviewWrapDivider), findsOneWidget);

    await tester.tap(find.text('Show full address'));
    await tester.tap(find.text('Confirm & send'));
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    expect(reveals, 1);
    expect(confirms, 1);
    expect(cancels, 1);
  });

  testWidgets('address variant can render the transparent badge', (
    tester,
  ) async {
    await _pump(
      tester,
      SendReviewContentView(
        amountText: '123.12 ZEC',
        recipient: const SendReviewAddressRecipient(
          address: _transparentAddress,
        ),
        isShieldedRecipient: false,
        feeText: '0.012 ZEC',
        onConfirm: () {},
        onCancel: () {},
      ),
    );

    expect(find.text(truncatedAddress(_transparentAddress)), findsOneWidget);
    expect(find.text('Transparent'), findsOneWidget);
    expect(find.text('Shielded'), findsNothing);
  });

  for (final (type, label) in [
    ('quantum_safe', 'Post-quantum'),
    ('transparent', 'Transparent'),
    ('unified', 'Shielded'),
  ]) {
    testWidgets('review labels the selected $type receiver', (tester) async {
      await _pump(
        tester,
        SendReviewContentView(
          amountText: '1 ZEC',
          recipient: const SendReviewAddressRecipient(address: _address),
          recipientAddressType: type,
          feeText: '0.001 ZEC',
          onConfirm: () {},
          onCancel: () {},
        ),
      );
      expect(find.text(label), findsOneWidget);
      for (final other in [
        'Post-quantum',
        'Transparent',
        'Shielded',
      ].where((v) => v != label)) {
        expect(find.text(other), findsNothing);
      }
    });
  }

  testWidgets('address variant can render the TEX badge', (tester) async {
    await _pump(
      tester,
      SendReviewContentView(
        amountText: '123.12 ZEC',
        recipient: const SendReviewAddressRecipient(address: _texAddress),
        isShieldedRecipient: false,
        recipientAddressType: 'tex',
        feeText: '0.012 ZEC',
        onConfirm: () {},
        onCancel: () {},
      ),
    );

    expect(find.text(truncatedAddress(_texAddress)), findsOneWidget);
    expect(find.text('TEX'), findsOneWidget);
    expect(find.text('Transparent'), findsNothing);
    expect(find.text('Shielded'), findsNothing);
  });

  testWidgets('pins the title to the Figma content top inset', (tester) async {
    await _pump(
      tester,
      SendReviewContentView(
        amountText: '123.12 ZEC',
        recipient: const SendReviewAddressRecipient(address: _address),
        feeText: '0.012 ZEC',
        onConfirm: () {},
        onCancel: () {},
      ),
    );

    expect(
      tester.getTopLeft(find.text('Review send')).dy,
      moreOrLessEquals(AppSpacing.sm),
    );
  });

  testWidgets('keeps the title pinned inside scroll min-height constraints', (
    tester,
  ) async {
    const contentHeight = 656.0;
    await _pump(
      tester,
      SizedBox(
        width: AppWindowSizing.contentAreaMaxWidth,
        height: contentHeight,
        child: SingleChildScrollView(
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: contentHeight),
            child: SendReviewContentView(
              amountText: '123.12 ZEC',
              recipient: const SendReviewAddressRecipient(address: _address),
              feeText: '0.012 ZEC',
              onConfirm: () {},
              onCancel: () {},
            ),
          ),
        ),
      ),
    );

    expect(
      tester.getTopLeft(find.text('Review send')).dy,
      moreOrLessEquals(AppSpacing.sm),
    );
    expect(find.byType(SingleChildScrollView), findsOneWidget);
  });

  testWidgets('contact variant swaps the recipient row presentation', (
    tester,
  ) async {
    await _pump(
      tester,
      SendReviewContentView(
        amountText: '123.12 ZEC',
        recipient: const SendReviewContactRecipient(
          address: _address,
          name: 'Mike',
          profilePictureId: 'pfp-02',
        ),
        feeText: '0.012 ZEC',
        onConfirm: () {},
        onCancel: () {},
      ),
    );

    expect(find.text('Mike'), findsOneWidget);
    expect(find.byType(AppProfilePicture), findsOneWidget);
    // The truncated address moves to the sub-line; the Shielded badge and
    // the wallet icon circle are replaced.
    expect(find.text(truncatedAddress(_address)), findsOneWidget);
    expect(find.text('Shielded'), findsNothing);
    expect(find.byType(ReviewInfoIconCircle), findsNothing);
    expect(find.text('Show full address'), findsOneWidget);
  });

  testWidgets('TEX contact recipient keeps a TEX label', (tester) async {
    await _pump(
      tester,
      SendReviewContentView(
        amountText: '123.12 ZEC',
        recipient: const SendReviewContactRecipient(
          address: _texAddress,
          name: 'Mike',
          profilePictureId: 'pfp-02',
        ),
        isShieldedRecipient: false,
        recipientAddressType: 'tex',
        feeText: '0.012 ZEC',
        onConfirm: () {},
        onCancel: () {},
      ),
    );

    expect(find.text('Mike'), findsOneWidget);
    expect(find.byType(AppProfilePicture), findsOneWidget);
    expect(find.text('TEX - ${truncatedAddress(_texAddress)}'), findsOneWidget);
    expect(find.text('Transparent'), findsNothing);
    expect(find.text('Shielded'), findsNothing);
    expect(find.byType(ReviewInfoIconCircle), findsNothing);
  });

  testWidgets('hides the fiat sub-label and memo row when null', (
    tester,
  ) async {
    await _pump(
      tester,
      SendReviewContentView(
        amountText: '123.12 ZEC',
        recipient: const SendReviewAddressRecipient(address: _address),
        feeText: '0.012 ZEC',
        onConfirm: () {},
        onCancel: () {},
      ),
    );

    expect(find.text(r'$250.12'), findsNothing);
    expect(find.text('Message'), findsNothing);
    expect(find.byType(ReviewWrapDivider), findsNothing);
    expect(find.text('Tx fee'), findsOneWidget);
  });

  testWidgets('shows how long a Keystone takes over a Quantum-Safe payment', (
    tester,
  ) async {
    const eightCoins = rust_sync.ApiKeystoneSigningTime(
      coins: 8,
      signSeconds: 120,
      scanSeconds: 183,
    );
    expect(keystoneSigningTimeText(testL10n, eightCoins), 'About 5 min');
    await _pump(
      tester,
      SendReviewContentView(
        amountText: '0.1 ZEC',
        recipient: const SendReviewAddressRecipient(address: _address),
        feeText: '0.00053 ZEC',
        signingTimeText: keystoneSigningTimeText(
          testL10n,
          const rust_sync.ApiKeystoneSigningTime(
            coins: 1,
            signSeconds: 15,
            scanSeconds: 24,
          ),
        ),
        onConfirm: () {},
        onCancel: () {},
      ),
    );

    expect(find.text('Signing time'), findsOneWidget);
    expect(find.text('About 39 s'), findsOneWidget);
  });

  testWidgets('shows what a payment also moves to new keys', (tester) async {
    await _pump(
      tester,
      SendReviewContentView(
        amountText: '2.5 ZEC',
        recipient: const SendReviewAddressRecipient(address: _address),
        feeText: '0.0012 ZEC',
        movedText: '9.9988 ZEC',
        signingTimeText: 'About 4 min',
        onConfirm: () {},
        onCancel: () {},
      ),
    );

    expect(find.text(testL10n.sendReviewMovedToNewKeys), findsOneWidget);
    expect(find.text('9.9988 ZEC'), findsOneWidget);
    expect(find.text('About 4 min'), findsOneWidget);
  });

  testWidgets('memo expand affordance fires its callback', (tester) async {
    var expands = 0;
    await _pump(
      tester,
      SendReviewContentView(
        amountText: '123.12 ZEC',
        recipient: const SendReviewAddressRecipient(address: _address),
        memoText: _memo,
        feeText: '0.012 ZEC',
        onConfirm: () {},
        onCancel: () {},
        onExpandMemo: () => expands++,
      ),
    );

    await tester.tap(find.text(_memo));
    await tester.pump();
    expect(expands, 1);
  });

  testWidgets('expanded memo renders the full text with a collapse toggle', (
    tester,
  ) async {
    var toggles = 0;
    await _pump(
      tester,
      SendReviewContentView(
        amountText: '123.12 ZEC',
        recipient: const SendReviewAddressRecipient(address: _address),
        memoText: _memo,
        memoExpanded: true,
        feeText: '0.012 ZEC',
        onConfirm: () {},
        onCancel: () {},
        onExpandMemo: () => toggles++,
      ),
    );

    expect(find.text('Collapse'), findsOneWidget);
    expect(tester.widget<Text>(find.text(_memo)).maxLines, isNull);

    await tester.tap(find.text('Collapse'));
    await tester.pump();
    expect(toggles, 1);
  });

  testWidgets('hardware props swap the primary CTA label and icon', (
    tester,
  ) async {
    await _pump(
      tester,
      SendReviewContentView(
        amountText: '123.12 ZEC',
        recipient: const SendReviewAddressRecipient(address: _address),
        feeText: '0.012 ZEC',
        confirmLabel: 'Confirm with Keystone',
        confirmLeadingIconName: AppIcons.qr,
        onConfirm: () {},
        onCancel: () {},
      ),
    );

    expect(find.text('Confirm with Keystone'), findsOneWidget);
    expect(find.text('Confirm & send'), findsNothing);
    final stack = tester.widget<ReviewButtonsStack>(
      find.byType(ReviewButtonsStack),
    );
    expect(stack.primaryLeadingIconName, AppIcons.qr);
  });

  testWidgets('null onConfirm renders a disabled primary CTA', (tester) async {
    await _pump(
      tester,
      SendReviewContentView(
        amountText: '123.12 ZEC',
        recipient: const SendReviewAddressRecipient(address: _address),
        feeText: '0.012 ZEC',
        onConfirm: null,
        onCancel: () {},
      ),
    );

    final stack = tester.widget<ReviewButtonsStack>(
      find.byType(ReviewButtonsStack),
    );
    expect(stack.onPrimaryPressed, isNull);
  });

  group('payment request framing', () {
    testWidgets('retitles the screen and keeps the verified recipient', (
      tester,
    ) async {
      await _pump(
        tester,
        const SendReviewContentView(
          amountText: '0.50 ZEC',
          recipient: SendReviewAddressRecipient(address: _address),
          feeText: '0.012 ZEC',
          isPaymentRequest: true,
        ),
      );

      expect(find.text('Review Payment'), findsOneWidget);
      expect(find.text('Review send'), findsNothing);
      expect(find.text('Requested by'), findsOneWidget);
      expect(
        find.text('To'),
        findsNothing,
        reason: 'the row is retitled, not duplicated',
      );

      final row = tester.widget<ReviewInfoRow>(
        find.byKey(const ValueKey('send_review_requested_by')),
      );
      expect(
        row.value,
        truncatedAddress(_address),
        reason: 'the request only renames the row it does not fill it',
      );
      expect(row.bottomLeftText, 'Shielded');
    });

    testWidgets('a contact recipient still heads the request row', (
      tester,
    ) async {
      await _pump(
        tester,
        const SendReviewContentView(
          amountText: '0.50 ZEC',
          recipient: SendReviewContactRecipient(
            address: _address,
            name: 'Blue Door Coffee',
            profilePictureId: 'pfp-02',
          ),
          feeText: '0.012 ZEC',
          isPaymentRequest: true,
        ),
      );

      final row = tester.widget<ReviewInfoRow>(
        find.byKey(const ValueKey('send_review_requested_by')),
      );
      expect(row.label, 'Requested by');
      expect(row.value, 'Blue Door Coffee');
      expect(
        find.descendant(
          of: find.byType(SendReviewInfoSection),
          matching: find.byType(AppProfilePicture),
        ),
        findsOneWidget,
      );
      // The link's `label=` belongs to the payment request card only.
      expect(find.text('Label from link'), findsNothing);
      expect(find.byType(ReviewListRow), findsOneWidget);
    });

    testWidgets('states the requested amount when it was edited', (
      tester,
    ) async {
      await _pump(
        tester,
        const SendReviewContentView(
          amountText: '0.75 ZEC',
          recipient: SendReviewAddressRecipient(address: _address),
          feeText: '0.012 ZEC',
          isPaymentRequest: true,
          requestedAmountText: '0.50 ZEC',
        ),
      );

      expect(find.text('0.75 ZEC'), findsOneWidget);
      expect(find.text('Requested 0.50 ZEC'), findsOneWidget);
    });

    testWidgets('an ordinary send is untouched', (tester) async {
      await _pump(
        tester,
        const SendReviewContentView(
          amountText: '0.50 ZEC',
          recipient: SendReviewAddressRecipient(address: _address),
          feeText: '0.012 ZEC',
        ),
      );

      expect(find.text('Review send'), findsOneWidget);
      expect(find.text('To'), findsOneWidget);
      expect(find.textContaining('Requested'), findsNothing);
      expect(find.text('Label from link'), findsNothing);
    });
  });
}

Future<void> _pump(WidgetTester tester, Widget child) async {
  tester.view.physicalSize = const Size(1080, 720);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      home: AppTheme(data: AppThemeData.light, child: child),
    ),
  );
  await tester.pump();
}

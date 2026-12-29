import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_toast.dart';
import 'package:zcash_wallet/src/features/payment_links/models/vizor_payment_link.dart';

import '../../integration_test/support/desktop_regtest_flow.dart';
import '../../integration_test/support/payment_link_regtest_flow.dart';
import '../support/test_l10n.dart';

const _copyKey = ValueKey('payment_link_copy_link_button');
const _passwordKey = ValueKey('unlock_password_field');

Future<void> _showCopy(
  WidgetTester tester,
  void Function(BuildContext) onCopy,
) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      home: AppTheme(
        data: AppThemeData.dark,
        child: AppToastHost(
          child: Center(
            child: Builder(
              builder: (context) => TextButton(
                key: _copyKey,
                onPressed: () => onCopy(context),
                child: const Text('Copy'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

Matcher _failure(String reason) => throwsA(
  isA<TestFailure>().having((e) => e.message, 'message', contains(reason)),
);

void main() {
  group('Gift Card copy', () {
    var reads = 0;
    var clipboard = '';
    setUp(() {
      reads = 0;
      clipboard = '';
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method != 'Clipboard.getData') return null;
            reads++;
            return {'text': clipboard};
          });
    });

    testWidgets('ignores old feedback and waits for the new copy', (
      tester,
    ) async {
      final link = VizorPaymentLink(
        network: 'main',
        address: 'u1exampleaddress',
        amountZatoshi: BigInt.one,
        mnemonic:
            'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about',
        birthdayHeight: 3456789,
        label: 'Test link',
        createdAt: DateTime.utc(2026, 6, 21),
      );
      var taps = 0;
      await _showCopy(tester, (context) {
        taps++;
        Timer(const Duration(seconds: 1), () {
          clipboard = link.toRecoveryUri().toString();
          showAppToast(context, testL10n.paymentLinkLinkCopied);
        });
      });
      showAppToast(
        tester.element(find.byKey(_copyKey)),
        testL10n.paymentLinkLinkCopied,
      );
      await tester.pump();
      final result = await copyPaymentLinkForRegtest(tester);
      expect(result.link.hasSameCanonicalPayload(link), isTrue);
      expect(taps, 1);
      expect(reads, 1);
      await tester.pump(AppToast.defaultDuration);
      await tester.pumpAndSettle();
    });

    for (final error in [
      testL10n.paymentLinkLinkCopyFailed,
      testL10n.paymentLinkLinkCopiedStatusFailed,
    ]) {
      testWidgets('fails on "$error" without reading the clipboard', (
        tester,
      ) async {
        await _showCopy(tester, (context) => showAppToast(context, error));
        await expectLater(
          () => copyPaymentLinkForRegtest(tester),
          _failure(error),
        );
        expect(reads, 0);
        await tester.pump(AppToast.defaultDuration);
        await tester.pumpAndSettle();
      });
    }

    testWidgets('fails if feedback never arrives', (tester) async {
      await _showCopy(tester, (_) {});
      await expectLater(
        () => copyPaymentLinkForRegtest(tester),
        _failure('Timed out'),
      );
      expect(reads, 0);
    });

    testWidgets('checks the clipboard even after a success toast', (
      tester,
    ) async {
      await _showCopy(
        tester,
        (context) => showAppToast(context, testL10n.paymentLinkLinkCopied),
      );
      await expectLater(
        () => copyPaymentLinkForRegtest(tester),
        _failure('no valid link'),
      );
      expect(reads, 1);
      await tester.pump(AppToast.defaultDuration);
      await tester.pumpAndSettle();
    });
  });

  for (final useStub in [true, false]) {
    testWidgets('enters text in the focused unlock field (stub=$useStub)', (
      tester,
    ) async {
      if (!useStub) {
        // Match IntegrationTestWidgetsFlutterBinding.registerTestTextInput.
        tester.testTextInput.unregister();
        addTearDown(tester.testTextInput.register);
      }
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TextField(
              key: _passwordKey,
              controller: controller,
              autofocus: true,
              obscureText: true,
            ),
          ),
        ),
      );
      await enterAppText(tester, _passwordKey, 'test-only');
      expect(controller.text, 'test-only');
    });
  }

  testWidgets('does not inject input into an unready field', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: TextField(key: _passwordKey, readOnly: true)),
      ),
    );
    await expectLater(
      () => enterAppText(tester, _passwordKey, 'test-only'),
      _failure('writable=false'),
    );
  });

  testWidgets('distinguishes an ignored edit from a later clear', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TextField(
            key: _passwordKey,
            inputFormatters: [
              TextInputFormatter.withFunction((before, _) => before),
            ],
          ),
        ),
      ),
    );
    await expectLater(
      () => enterAppText(tester, _passwordKey, 'test-only'),
      _failure('did not receive text input'),
    );
  });

  testWidgets('diagnoses input cleared after delivery without exposing it', (
    tester,
  ) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TextField(
            key: _passwordKey,
            controller: controller,
            obscureText: true,
            onChanged: (_) => controller.clear(),
          ),
        ),
      ),
    );
    await expectLater(
      () => enterAppText(tester, _passwordKey, 'test-only'),
      throwsA(
        isA<TestFailure>().having(
          (e) => e.message,
          'message',
          allOf(
            contains('lost text after delivery'),
            isNot(contains('test-only')),
          ),
        ),
      ),
    );
  });
}

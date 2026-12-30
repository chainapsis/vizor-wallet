import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/zcash/spendable_wait.dart';
import 'package:zcash_wallet/src/features/send/widgets/spendable_wait_breakdown.dart';
import 'package:zcash_wallet/src/providers/privacy_mode_provider.dart';

final _wait = SpendableWait(
  availableNow: BigInt.from(100000000),
  changeWaiting: BigInt.from(120000000),
  receivedWaiting: BigInt.from(130000000),
  changeWait: const AvailableIn.minutes(1, 2),
  receivedWait: const AvailableIn.minutes(1, 3),
);

final _reservedOnly = SpendableWait(
  availableNow: BigInt.zero,
  changeWaiting: BigInt.zero,
  receivedWaiting: BigInt.zero,
  reserved: BigInt.from(200000000),
);

final _mixedWithReserved = SpendableWait(
  availableNow: BigInt.from(100000000),
  changeWaiting: BigInt.from(120000000),
  receivedWaiting: BigInt.zero,
  changeWait: const AvailableIn.minutes(1, 2),
  reserved: BigInt.from(250000000),
);

Widget _app(Widget child, {bool privacyMode = false}) => ProviderScope(
  key: ValueKey(privacyMode),
  overrides: [
    privacyModeProvider.overrideWith(() => _FixedPrivacyMode(privacyMode)),
  ],
  child: MaterialApp(
    localizationsDelegates: appLocalizationsDelegates,
    home: AppTheme(
      data: AppThemeData.light,
      child: Center(child: SizedBox(width: 360, child: child)),
    ),
  ),
);

class _FixedPrivacyMode extends PrivacyModeNotifier {
  _FixedPrivacyMode(this._enabled);
  final bool _enabled;

  @override
  bool build() => _enabled;
}

void main() {
  testWidgets('lists what is spendable, each wait and the total', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(SpendableWaitBreakdown(wait: _wait, compact: true)),
    );

    expect(find.text('Available now'), findsOneWidget);
    expect(find.text('1 ZEC'), findsOneWidget);
    expect(find.text('Finishing your last payment'), findsOneWidget);
    expect(find.text('Available in 1–2 min'), findsOneWidget);
    expect(find.text('+1.2 ZEC'), findsOneWidget);
    expect(find.text('Just received'), findsOneWidget);
    expect(find.text('Available in 1–3 min'), findsOneWidget);
    expect(find.text('+1.3 ZEC'), findsOneWidget);
    expect(find.text('3.5 ZEC'), findsOneWidget);
  });

  testWidgets('shows reserved funds row and footnote when only notes are locked', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(SpendableWaitBreakdown(wait: _reservedOnly, compact: true)),
    );

    expect(find.byKey(const ValueKey('spendable_wait_row_reserved')), findsOneWidget);
    expect(find.text('Reserved'), findsOneWidget);
    expect(find.text('Pending transaction'), findsOneWidget);
    expect(find.text('2 ZEC'), findsNWidgets(2));
    expect(
      find.text(
        'Reserved funds unlock automatically if the transaction does not go through.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('combines confirming and reserved rows in total', (tester) async {
    await tester.pumpWidget(
      _app(SpendableWaitBreakdown(wait: _mixedWithReserved, compact: true)),
    );

    expect(find.byKey(const ValueKey('spendable_wait_row_change')), findsOneWidget);
    expect(find.byKey(const ValueKey('spendable_wait_row_reserved')), findsOneWidget);
    expect(find.text('4.7 ZEC'), findsOneWidget);
    expect(
      find.text('Funds are available after a few network confirmations.'),
      findsOneWidget,
    );
  });

  testWidgets('spendableWaitLine summarizes reserved funds and masks in privacy mode', (
    tester,
  ) async {
    String? line;
    await tester.pumpWidget(
      _app(
        Consumer(
          builder: (context, ref, _) {
            line = spendableWaitLine(context, ref, _reservedOnly);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(line, '2 ZEC reserved');

    String? masked;
    await tester.pumpWidget(
      _app(
        Consumer(
          builder: (context, ref, _) {
            masked = spendableWaitLine(context, ref, _reservedOnly);
            return const SizedBox.shrink();
          },
        ),
        privacyMode: true,
      ),
    );
    expect(masked, isNotNull);
    expect(masked, isNot(contains('2')));
    expect(masked, contains('reserved'));
  });

  testWidgets('the sheet titles the amount and lists the same rows', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(SpendableWaitSheetContent(wait: _wait, onClose: () {})),
    );

    // The title is the sheet's; the amount under it is one serif figure.
    expect(find.text('Available now'), findsOneWidget);
    expect(find.text('1 ZEC', findRichText: true), findsOneWidget);
    expect(find.text('Finishing your last payment'), findsOneWidget);
    expect(find.text('+1.2 ZEC'), findsOneWidget);
    expect(find.text('3.5 ZEC'), findsOneWidget);
    expect(find.text('Close'), findsOneWidget);
  });

  testWidgets('the sheet masks every amount in privacy mode', (tester) async {
    await tester.pumpWidget(
      _app(
        SpendableWaitSheetContent(
          wait: _wait,
          privacyModeEnabled: true,
          onClose: () {},
        ),
      ),
    );

    expect(find.text('1 ZEC', findRichText: true), findsNothing);
    expect(find.textContaining('1.2', findRichText: true), findsNothing);
    expect(find.textContaining('1.3', findRichText: true), findsNothing);
    expect(find.textContaining('3.5', findRichText: true), findsNothing);
    expect(find.text('Available in 1–3 min'), findsOneWidget);
  });

  testWidgets('privacy mode masks every amount', (tester) async {
    await tester.pumpWidget(
      _app(
        SpendableWaitBreakdown(
          wait: _mixedWithReserved,
          privacyModeEnabled: true,
          compact: true,
        ),
      ),
    );

    for (final amount in ['1 ZEC', '+1.2 ZEC', '2.5 ZEC', '4.7 ZEC']) {
      expect(find.text(amount), findsNothing);
    }
    expect(find.textContaining('1.2'), findsNothing);
    expect(find.textContaining('2.5'), findsNothing);
    expect(find.textContaining('4.7'), findsNothing);
    expect(find.text('Pending transaction'), findsOneWidget);
  });
}

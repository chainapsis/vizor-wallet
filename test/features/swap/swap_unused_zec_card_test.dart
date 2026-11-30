import 'package:flutter/material.dart' show MaterialApp;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_activity_status_mapper.dart';
import 'package:zcash_wallet/src/features/swap/widgets/swap_unused_zec_card.dart';

const _unused = SwapUnusedZecPresentation(
  amountText: '14.21902126 ZEC',
  walletTxidHex: 'abc123',
);

Widget _slot(
  SwapUnusedZecPresentation? unusedZec, {
  ValueChanged<String>? onOpen,
  bool reduceMotion = false,
}) => MaterialApp(
  localizationsDelegates: appLocalizationsDelegates,
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduceMotion),
    child: AppTheme(
      data: AppThemeData.light,
      child: Align(
        alignment: Alignment.topCenter,
        child: SizedBox(
          width: 360,
          child: SwapUnusedZecSlot(
            unusedZec: unusedZec,
            onOpenReceipt: onOpen ?? (_) {},
          ),
        ),
      ),
    ),
  ),
);

double _opacity(WidgetTester tester) => tester
    .widget<FadeTransition>(
      find
          .ancestor(
            of: find.byType(SwapUnusedZecCard),
            matching: find.byType(FadeTransition),
          )
          .first,
    )
    .opacity
    .value;

void main() {
  testWidgets('a record that opens with its unused ZEC shows it at once', (
    tester,
  ) async {
    await tester.pumpWidget(_slot(_unused));

    expect(find.text('Unused ZEC'), findsOneWidget);
    expect(find.text('14.21902126 ZEC'), findsOneWidget);
    expect(_opacity(tester), 1);
  });

  testWidgets('unused ZEC that arrives while the record is open eases in', (
    tester,
  ) async {
    await tester.pumpWidget(_slot(null));
    expect(find.byType(SwapUnusedZecCard), findsNothing);

    await tester.pumpWidget(_slot(_unused));
    expect(_opacity(tester), 0);
    expect(
      find.ancestor(
        of: find.byType(SwapUnusedZecCard),
        matching: find.byType(SizeTransition),
      ),
      findsOneWidget,
    );

    await tester.pump(SwapUnusedZecSlot.enterDuration);
    expect(_opacity(tester), 1);
  });

  testWidgets('under Reduce Motion it only fades in', (tester) async {
    await tester.pumpWidget(_slot(null, reduceMotion: true));
    await tester.pumpWidget(_slot(_unused, reduceMotion: true));

    expect(
      find.ancestor(
        of: find.byType(SwapUnusedZecCard),
        matching: find.byType(SizeTransition),
      ),
      findsNothing,
    );
    expect(_opacity(tester), 0);
    await tester.pump(SwapUnusedZecSlot.enterDuration);
    expect(_opacity(tester), 1);
  });

  testWidgets('tapping it opens the receipt of the returning transaction', (
    tester,
  ) async {
    final opened = <String>[];
    await tester.pumpWidget(_slot(_unused, onOpen: opened.add));

    await tester.tap(find.byType(SwapUnusedZecCard));
    expect(opened, ['abc123']);
    expect(
      tester.getSemantics(find.byType(SwapUnusedZecCard)),
      matchesSemantics(
        label: 'Unused ZEC, 14.21902126 ZEC',
        isButton: true,
        hasTapAction: true,
        hasEnabledState: true,
        isEnabled: true,
      ),
    );
  });
}

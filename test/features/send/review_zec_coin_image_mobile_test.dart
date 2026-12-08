@Tags(['mobile'])
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/features/send/widgets/send_review_layout.dart';

void main() {
  // Phone builds leave out assets/icons/desktop/, so an image from there
  // shows as a broken placeholder in the Quantum-Safe conversion review.
  testWidgets('a phone draws the review coin without the desktop image', (
    tester,
  ) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: AppTheme(
          data: AppThemeData.light,
          child: Center(child: ReviewZecCoinImage()),
        ),
      ),
    );

    expect(find.byType(Image), findsNothing);
    expect(find.byType(AppIcon), findsOneWidget);
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zcash_wallet/src/features/ledger/ledger_bonsai.dart';
import 'package:zcash_wallet/src/features/ledger/widgets/ledger_bonsai_progress_panel.dart';
import 'package:zcash_wallet/src/rust/api/ledger.dart';

void main() {
  testWidgets('syncing does not prompt for Ledger approval', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: AppTheme(
            data: AppThemeData.dark,
            child: const Center(
              child: LedgerBonsaiSigningModal(
                accountUuid: 'test',
                progress: LedgerBonsaiPaymentProgress(
                  sendFlowId: 'payment',
                  step: LedgerBonsaiPaymentStep.sending,
                  isSyncing: true,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final strings = lookupAppLocalizations(const Locale('en'));
    expect(find.text(strings.syncCatchingUp), findsOneWidget);
    expect(find.text(strings.sendStatusLedgerReviewAndHold), findsNothing);
  });

  for (final locale in appSupportedLocales(preview: true)) {
    testWidgets(
      'Signing stays below completion while waiting for Ledger in $locale',
      (tester) async {
        final start = DateTime.now().subtract(const Duration(minutes: 1));
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: appSupportedLocales(preview: true),
            locale: locale,
            home: AppTheme(
              data: AppThemeData.dark,
              child: Center(
                child: LedgerBonsaiProgressPanel(
                  progress: LedgerBonsaiPaymentProgress(
                    sendFlowId: 'payment',
                    step: LedgerBonsaiPaymentStep.signing,
                    coin: 1,
                    coins: 1,
                    coinStartedAt: start,
                    signingStartedAt: start,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final strings = lookupAppLocalizations(locale);
        expect(find.text(strings.sendStatusLedgerAlmostDone), findsOneWidget);
        expect(
          find.text(strings.sendStatusLedgerSigningDetail),
          findsOneWidget,
        );
        final bar = find.descendant(
          of: find.byType(LedgerBonsaiProgressPanel),
          matching: find.byType(FractionallySizedBox),
        );
        expect(
          tester.widget<FractionallySizedBox>(bar).widthFactor,
          lessThan(1),
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}

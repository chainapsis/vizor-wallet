import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/l10n/app_localizations.dart';
import 'package:zcash_wallet/src/core/config/network_config.dart';
import 'package:zcash_wallet/src/features/migration/models/pool_crossing.dart';
import 'package:zcash_wallet/src/features/migration/providers/ironwood_migration_announcement_provider.dart';
import 'package:zcash_wallet/src/features/migration/providers/optional_orchard_migration_provider.dart';
import 'package:zcash_wallet/src/features/migration/providers/pool_migration_provider.dart';
import 'package:zcash_wallet/src/features/migration/services/pool_migration_service.dart';
import 'package:zcash_wallet/src/providers/privacy_mode_provider.dart';
import 'package:zcash_wallet/src/rust/api/pool_migration.dart' as rust_pool;

import '../../support/app_test_fonts.dart';

void runOrchardSettingsTests(
  Widget Function(List<Override>, Locale) harness,
  Size size,
) {
  group('Settings', () {
    setUpAll(loadAppTestFonts);
    for (final (tag, hidden) in [
      ('en', false),
      ('en', true),
      ('ko', false),
      ('zh', false),
    ]) {
      final locale = Locale(tag);
      final copy = lookupAppLocalizations(locale);
      testWidgets(
        'optional Orchard review returns to Settings, $tag hidden=$hidden',
        (tester) async {
          await tester.binding.setSurfaceSize(
            size.width < 400 && tag != "en" ? const Size(320, 700) : size,
          );
          addTearDown(() => tester.binding.setSurfaceSize(null));
          final amount = tag == 'en' ? 500000 : 500001;
          await tester.pumpWidget(
            harness([
              privacyModeProvider.overrideWithBuild((_, _) => hidden),
              optionalOrchardMigrationProvider.overrideWith(
                (_) async => (
                  account: const IronwoodMigrationStatusRequest(
                    network: 'main',
                    accountUuid: 'account-1',
                  ),
                  orchardBalance: BigInt.from(amount),
                ),
              ),
              poolMigrationReviewPlanProvider(
                PoolCrossing.orchardToIronwood,
              ).overrideWith(
                (_) async => PoolMigrationPlan(
                  accountUuid: 'account-1',
                  crossing: PoolCrossing.orchardToIronwood,
                  batches: [
                    rust_pool.PoolMigrationBatch(
                      inputZatoshi: BigInt.from(amount),
                      feeZatoshi: BigInt.from(3000),
                      noteCount: 1,
                      needsNoteRecovery: false,
                      publicZatoshi: BigInt.from(amount - 3000),
                    ),
                  ],
                ),
              ),
            ], locale),
          );
          await tester.pumpAndSettle();
          final row = find.byKey(const ValueKey('settings_orchard_migration'));
          await tester.ensureVisible(row);
          await tester.pumpAndSettle();
          expect(
            find.text(
              '${tag == 'en' ? '0.005' : '0.00500001'} '
              '$kZcashDefaultCurrencyTicker',
            ),
            hidden ? findsNothing : findsOneWidget,
          );
          if (hidden) {
            expect(
              find.descendant(
                of: row,
                matching: find.text('•••••• $kZcashDefaultCurrencyTicker'),
              ),
              findsOneWidget,
            );
          }
          await tester.tap(row);
          await tester.pumpAndSettle();
          expect(
            find.textContaining(
              copy.migrationImmediateOptional,
              findRichText: true,
            ),
            findsOneWidget,
          );
          expect(
            find.textContaining(
              copy.migrationMobileFastPrivacyConsiderPrivate,
              findRichText: true,
            ),
            findsNothing,
          );
          if (hidden) {
            expect(
              find.textContaining('0.00497', findRichText: true),
              findsNothing,
            );
          }
          await tester.tap(find.text(copy.commonBack).last);
          await tester.pumpAndSettle();
          expect(row, findsOneWidget);
        },
      );
    }
  });
}

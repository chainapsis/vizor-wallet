import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/features/migration/models/pool_crossing.dart';
import 'package:zcash_wallet/src/features/migration/providers/pool_migration_provider.dart';

import 'support/desktop_regtest_flow.dart';
import 'support/one_step_migration_flow.dart';

const _driverUrl = String.fromEnvironment('ZCASH_E2E_DRIVER_URL');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(initializeZcashWalletRuntime);

  testWidgets(
    'moves a whole balance out of a closing pool in the desktop app',
    (tester) async {
      addTearDown(cleanupDesktopRegtestWallet);
      await cleanupDesktopRegtestWallet();
      await tester.pumpWidget(await buildBootstrappedZcashWalletApp());
      await importDesktopRegtestWallet(tester);
      final container = ProviderScope.containerOf(
        tester.element(
          find.byKey(const ValueKey('home_desktop_balance_amount_text')),
        ),
      );
      Future<void> wait(bool Function() done, String description) => pumpUntil(
        tester,
        done,
        description: description,
        timeout: const Duration(minutes: 5),
      );
      Future<int> tip() async =>
          ((await ironwoodDriverGet(_driverUrl, '/status'))['zcashdHeight']
                  as num)
              .toInt();

      switch (oneStepCrossing) {
        case PoolCrossing.orchardToIronwood:
          final funded = await tip();
          await wait(() => syncedTo(container, funded), 'the funded wallet');
          await ironwoodDriverPost(_driverUrl, '/activate');
          final activated = await tip();
          await wait(
            () => syncedTo(container, activated) && ironwoodActive(container),
            'the wallet to pass the upgrades',
          );
          await openMigrationOptions(tester);
          await tapAppWidget(
            tester,
            const ValueKey('ironwood_migration_fast_option'),
          );
          await tapAppButton(
            tester,
            const ValueKey('ironwood_migration_select_review_button'),
          );
        case PoolCrossing.saplingToIronwood:
          final banner = ValueKey(
            'pool_migration_banner_${oneStepCrossing.id}',
          );
          await wait(() => tester.any(find.byKey(banner)), 'the Home banner');
          expect(
            textForKey(
              tester,
              const ValueKey('home_desktop_balance_amount_text'),
            ),
            '0',
            reason: 'Sapling funds are named by the banner only',
          );
          await tapAppWidget(tester, banner);
          await tapAppButton(tester, const ValueKey('pool_migration_continue'));
        case PoolCrossing.orchardToNewKeys || PoolCrossing.ironwoodToNewKeys:
          fail('This chain stops before NU9');
      }

      const confirm = ValueKey('pool_migration_confirm');
      final review = poolMigrationReviewPlanProvider(oneStepCrossing);
      await wait(
        () =>
            tester.any(find.byKey(confirm)) &&
            (container.read(review).value?.batches.isNotEmpty ?? false),
        'a plan to approve',
      );
      final plan = container.read(review).value!;
      e2eLog(
        'approving ${plan.batches.length} transaction(s): '
        '${plan.batches.map((b) => '${b.noteCount} notes').join(', ')}, '
        'input ${plan.inputZatoshi}, fee ${plan.feeZatoshi}',
      );
      await tapAppButton(tester, confirm);
      await wait(() {
        final download = find.text('Download').hitTestable();
        if (tester.any(download)) return true;
        return tester.any(
          find.byKey(const ValueKey('home_desktop_balance_amount_text')),
        );
      }, 'Home, or the question about Sapling parameters');
      final download = find.text('Download').hitTestable();
      if (tester.any(download)) await tester.tap(download);
      await wait(
        () => tester.any(
          find.byKey(const ValueKey('home_desktop_balance_amount_text')),
        ),
        'Home after the move was sent',
      );
      e2eLog('sent');

      await ironwoodDriverPost(
        _driverUrl,
        '/mine',
        payload: const {'blocks': 10},
      );
      final mined = await tip();
      await wait(() => syncedTo(container, mined), 'the mined move');
      await expectMovedEverything(
        plan,
        (await desktopRegtestAccounts()).single.uuid,
      );
      await wait(
        () =>
            !tester.any(
              find.byKey(
                const ValueKey('home_desktop_ironwood_migration_cta_button'),
              ),
            ) &&
            !tester.any(
              find.byKey(
                ValueKey('pool_migration_banner_${oneStepCrossing.id}'),
              ),
            ),
        'nothing left to offer on Home',
      );
      expect(
        textForKey(tester, const ValueKey('home_desktop_balance_amount_text')),
        shownBalance(plan),
      );
    },
    timeout: const Timeout(Duration(minutes: 20)),
  );
}

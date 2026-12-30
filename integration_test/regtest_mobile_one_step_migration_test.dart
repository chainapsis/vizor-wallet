import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/features/migration/models/pool_crossing.dart';
import 'package:zcash_wallet/src/features/migration/providers/pool_migration_provider.dart';

import 'support/mobile_regtest_flow.dart';
import 'support/one_step_migration_flow.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(initializeZcashWalletRuntime);

  testWidgets('moves a whole balance out of a closing pool in the mobile app', (
    tester,
  ) async {
    tolerateRenderOverflows();
    addTearDown(cleanupE2eWalletState);
    await cleanupE2eWalletState();
    await tester.pumpWidget(await buildBootstrappedZcashWalletApp());
    await importWalletViaPaste(
      tester,
      mnemonic: mobileIronwoodE2eMnemonic,
      birthdayHeight: 1,
      isFirstWallet: true,
    );
    await waitForHome(tester);
    const balance = ValueKey('mobile_home_shielded_balance');
    final container = ProviderScope.containerOf(
      tester.element(find.byKey(balance)),
    );
    Future<void> wait(bool Function() done, String description) => pumpUntil(
      tester,
      done,
      description: description,
      timeout: const Duration(minutes: 5),
    );
    Future<int> tip() async =>
        ((await getDriver('/status'))['zcashdHeight'] as num).toInt();

    switch (oneStepCrossing) {
      case PoolCrossing.orchardToIronwood:
        final funded = await tip();
        await wait(() => syncedTo(container, funded), 'the funded wallet');
        await postDriver('/activate', const {});
        final activated = await tip();
        await wait(
          () => syncedTo(container, activated) && ironwoodActive(container),
          'the wallet to pass the upgrades',
        );
        await openMobileMigrationOptions(tester);
        await tapWidget(
          tester,
          const ValueKey('mobile_ironwood_immediate_option'),
        );
        await tapAppButton(
          tester,
          const ValueKey('mobile_ironwood_options_continue_button'),
        );
      case PoolCrossing.saplingToIronwood:
        final banner = ValueKey('pool_migration_banner_${oneStepCrossing.id}');
        await wait(() => tester.any(find.byKey(banner)), 'the Home banner');
        await tapWidget(tester, banner);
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
    logE2e(
      'approving ${plan.batches.length} transaction(s): '
      '${plan.batches.map((b) => '${b.noteCount} notes').join(', ')}, '
      'input ${plan.inputZatoshi}, fee ${plan.feeZatoshi}',
    );
    await tapAppButton(tester, confirm);
    final submitted = find.text('Migration submitted');
    final download = find.text('Download').hitTestable();
    await wait(
      () => tester.any(submitted) || tester.any(download),
      'the sent page, or the question about Sapling parameters',
    );
    if (tester.any(download)) await tester.tap(download);
    await wait(() => tester.any(submitted), 'the page that says it is sent');
    await tapUntilVisible(
      tester,
      trigger: find.text('Done').hitTestable(),
      outcome: find.byKey(balance),
      description: 'Home after the move was sent',
    );
    logE2e('sent');

    await postDriver('/mine', const {'blocks': 10});
    final mined = await tip();
    await wait(() => syncedTo(container, mined), 'the mined move');
    await expectMovedEverything(plan, await accountUuidAtOrder(0));
    await waitForShieldedBalance(
      tester,
      '${shownBalance(plan)} $mobileE2eTicker',
    );
    await wait(
      () =>
          !tester.any(
            find.byKey(const ValueKey('mobile_home_ironwood_migration_banner')),
          ) &&
          !tester.any(
            find.byKey(ValueKey('pool_migration_banner_${oneStepCrossing.id}')),
          ),
      'nothing left to offer on Home',
    );
  }, timeout: const Timeout(Duration(minutes: 20)));
}

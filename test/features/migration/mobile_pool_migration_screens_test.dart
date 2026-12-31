@Tags(['mobile'])
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/navigation/mobile_page.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_transaction_progress_screen.dart';
import 'package:zcash_wallet/src/features/migration/models/pool_crossing.dart';
import 'package:zcash_wallet/src/features/migration/screens/mobile/mobile_ironwood_migration_flow_screen.dart';
import 'package:zcash_wallet/src/features/migration/services/pool_migration_service.dart';
import 'package:zcash_wallet/src/features/send/screens/mobile/mobile_send_screen.dart'
    show MobileSaplingParamsSheet;
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart'
    show ApiKeystoneSigningTime;
import 'package:zcash_wallet/src/rust/api/vault_send.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';

import '../../support/app_test_fonts.dart';
import '../../support/pool_migration_harness.dart';
import '../../support/widget_test_viewport.dart';

const _crossing = poolMigrationTestCrossing;

class _Payment extends Fake implements VaultPayment {}

void main() {
  final rust = PoolMigrationRustApi();
  late PoolMigrationHarness harness;

  setUpAll(() async {
    RustLib.initMock(api: rust);
    // The shared layouts are measured for the app's own fonts.
    await loadAppTestFonts();
  });
  tearDownAll(RustLib.dispose);

  setUp(() {
    harness = PoolMigrationHarness(
      intro: const MobilePoolMigrationIntroScreen(crossing: _crossing),
      review: (broadcast) => MobilePoolMigrationReviewScreen(
        crossing: _crossing,
        broadcast: broadcast,
      ),
    );
    rust.harness = harness;
  });

  Future<void> pump(WidgetTester tester, {String? location}) async {
    await setWidgetTestViewport(tester, const Size(393, 852));
    await harness.pump(tester, location: location);
  }

  final next = find.byKey(const ValueKey('pool_migration_continue'));
  final confirm = find.byKey(const ValueKey('pool_migration_confirm'));

  testWidgets('review passes the signed Vault payment to broadcast', (
    tester,
  ) async {
    const crossing = PoolCrossing.orchardToNewKeys;
    final payment = _Payment();
    harness =
        PoolMigrationHarness(
            crossing: crossing,
            intro: const MobilePoolMigrationIntroScreen(crossing: crossing),
            review: (broadcast) => MobilePoolMigrationReviewScreen(
              crossing: crossing,
              broadcast: broadcast,
            ),
          )
          ..nu9 = true
          ..plan = poolMigrationTestPlan([300004000], crossing: crossing)
          ..vaultSigner =
              (
                ref, {
                required accountUuid,
                required open,
                valid,
                guidance,
              }) async {
                expect(accountUuid, 'account');
                expect(valid!(), isTrue);
                return payment;
              }
          ..outcomes = [
            PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded),
          ];
    rust.harness = harness;
    await pump(tester, location: crossing.reviewRoute);
    await tester.tap(confirm);
    await harness.settleVault(tester, () => harness.broadcasts.isNotEmpty);
    final signed = harness.broadcasts.single as VaultSignedReview;
    expect(signed.payment, same(payment));
    expect(signed.needsSaplingParams, isFalse);
  });

  testWidgets('canceling the second Vault round keeps the first transfer', (
    tester,
  ) async {
    harness.installParams();
    var rounds = 0;
    harness
      ..plan = poolMigrationTestPlan([200004000, 50004000])
      ..vaultSigner =
          (ref, {required accountUuid, required open, valid, guidance}) async {
            if (++rounds == 1) return _Payment();
            harness.plan = poolMigrationTestPlan([50004000]);
            return null;
          }
      ..outcomes = [PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded)];
    await pump(tester, location: _crossing.reviewRoute);
    await tester.tap(confirm);
    await harness.settleVault(tester, () => rounds == 2);
    expect(rounds, 2);
    expect(harness.broadcasts.single, isA<VaultSignedReview>());
    expect(harness.discarded, [BigInt.two]);
    expect(harness.location, _crossing.reviewRoute);
    expect(find.textContaining('0.50 ZEC'), findsWidgets);
  });

  testWidgets('leads from Home to a sent move and back', (tester) async {
    harness
      ..plan = poolMigrationTestPlan([200004000, 50004000])
      ..outcomes = [
        PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded),
        PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded),
      ];
    await pump(tester);
    await tester.tap(find.text('Migrate 2.50008 ZEC from Sapling'));
    await tester.pumpAndSettle();
    expect(find.text('Sapling Pool'), findsOneWidget);
    expect(find.text('2.50008 ZEC'), findsNWidgets(2));

    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(find.text('2.50 ZEC'), findsOneWidget);
    expect(find.text('0.00008 ZEC'), findsOneWidget);

    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(find.text('Migration submitted'), findsOneWidget);
    expect(find.text('2.50 ZEC is on its way to Ironwood.'), findsOneWidget);
    expect(harness.proposed, harness.plan.batches);

    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(harness.location, '/home');
  });

  testWidgets('names the post-quantum vault from NU9 on', (tester) async {
    harness
      ..nu9 = true
      ..outcomes = [PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded)];
    await pump(tester, location: _crossing.introRoute);
    expect(find.text('Post-quantum vault'), findsOneWidget);
    expect(find.textContaining('visible to anyone'), findsOneWidget);
    expect(find.textContaining('Private queries'), findsOneWidget);
    expect(find.textContaining('Ironwood'), findsNothing);

    await tester.tap(next);
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(
      find.text('3.00 ZEC is on its way to your post-quantum vault.'),
      findsOneWidget,
    );
  });

  testWidgets('moves one group of old notes and leaves the rest', (
    tester,
  ) async {
    const keys = PoolCrossing.ironwoodToNewKeys;
    rust.harness = harness = PoolMigrationHarness(
      crossing: keys,
      intro: const MobilePoolMigrationIntroScreen(crossing: keys),
      review: (broadcast) =>
          MobilePoolMigrationReviewScreen(crossing: keys, broadcast: broadcast),
    );
    final all = poolMigrationTestPlan([200004000, 50004000]).batches;
    harness
      ..plan = PoolMigrationPlan.nextKeySwitch(
        crossing: keys,
        accountUuid: 'account',
        all: all,
        done: 1,
        confirming: false,
      )
      ..outcomes = [PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded)];
    await pump(tester);
    await tester.tap(find.text('Ironwood: 1 of 3 upgraded'));
    await tester.pumpAndSettle();
    expect(find.text('Upgrade 2 of 3 moves 2.00004 ZEC now.'), findsOneWidget);
    expect(find.textContaining('Your 2.50008 ZEC in Ironwood'), findsOneWidget);

    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(find.text('2.00 ZEC'), findsOneWidget);
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(harness.proposed, [all.first]);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(harness.location, '/home');
  });

  testWidgets('returns to the payment that waited for the move', (
    tester,
  ) async {
    harness.outcomes = [
      PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded),
    ];
    await pump(tester);
    await harness.openFromPayment(tester);
    await tester.tap(next);
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('payment'), findsOneWidget);
  });

  testWidgets('Back steps through the pages', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Migrate 3.00004 ZEC from Sapling'));
    await tester.pumpAndSettle();
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(find.text('Review Migration Plan'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Sapling Pool'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('keeps the introduction under the review until it is sent', (
    tester,
  ) async {
    harness.outcomes = [
      PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded),
    ];
    await pump(tester);
    await tester.tap(find.text('Migrate 3.00004 ZEC from Sapling'));
    await tester.pumpAndSettle();
    await tester.tap(next);
    await tester.pumpAndSettle();
    bool swipes() => ModalRoute.of(
      tester.element(find.byType(Scaffold).last),
    )!.popGestureEnabled;
    expect(harness.router.canPop(), isTrue);
    expect(swipes(), isTrue);

    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(find.text('Migration submitted'), findsOneWidget);
    expect(swipes(), isFalse);
  });

  testWidgets('ends in the success effect once the page is in', (tester) async {
    harness
      ..reduceMotion = false
      ..outcomes = [PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded)];
    final haptics = <String>[];
    const channel = MethodChannel('com.zcash.wallet/haptics');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      haptics.add(call.method);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await pump(tester, location: _crossing.reviewRoute);
    await tester.tap(confirm);
    await tester.pump();
    final badge = find.byType(MobileTransactionProgressBadge);
    MobileTransactionProgressPhase phase() =>
        tester.widget<MobileTransactionProgressBadge>(badge).phase;

    await tester.pump(MobilePageSwitcher.duration ~/ 2);
    expect(find.text('Migration submitted'), findsOneWidget);
    expect(phase(), MobileTransactionProgressPhase.inProgress);
    expect(haptics, isNot(contains('sendSuccess')));

    await tester.pump(MobilePageSwitcher.duration);
    await tester.pump(const Duration(milliseconds: 200));
    expect(phase(), MobileTransactionProgressPhase.succeeded);
    expect(haptics.where((name) => name == 'sendSuccess'), hasLength(1));
    expect(
      find.byKey(const ValueKey('mobile_transaction_progress_success_ripple')),
      findsOneWidget,
    );
    expect(find.text('Review Migration Plan'), findsNothing);
    await tester.pumpAndSettle();
  });

  for (final (name, outcome) in [
    ('sent', PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded)),
    (
      'refused',
      PoolMigrationHarness.outcome(
        SendBroadcastPhase.pendingBroadcast,
        frozenPool: 'sapling',
      ),
    ),
  ]) {
    testWidgets('Back leads home once the move was $name', (tester) async {
      harness.outcomes = [outcome];
      await pump(tester);
      await tester.tap(find.text('Migrate 3.00004 ZEC from Sapling'));
      await tester.pumpAndSettle();
      await tester.tap(next);
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      await tester.pumpAndSettle();

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(harness.location, '/home');
    });
  }

  testWidgets('holds the page until the transaction is out', (tester) async {
    harness.plan = poolMigrationTestPlan([300, 200]);
    await pump(tester, location: _crossing.reviewRoute);
    await tester.tap(confirm);
    await tester.pump();
    expect(find.text('Sending... 1/2'), findsOneWidget);
    for (final button in tester.widgetList<AppButton>(find.byType(AppButton))) {
      expect(button.onPressed, isNull);
    }

    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(harness.location, _crossing.reviewRoute);
  });

  for (final (name, pool, text) in [
    ('a frozen pool', 'sapling', 'Sapling withdrawals look paused.'),
    (
      'an unreachable network',
      null,
      'Not confirmed yet. Vizor will keep trying.',
    ),
  ]) {
    testWidgets('stops at $name and leads home', (tester) async {
      harness
        ..plan = poolMigrationTestPlan([300, 200, 100])
        ..outcomes = [
          PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded),
          PoolMigrationHarness.outcome(
            SendBroadcastPhase.pendingBroadcast,
            frozenPool: pool,
            txid: 'last',
          ),
        ];
      await pump(tester, location: _crossing.reviewRoute);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(find.text(text), findsOneWidget);
      expect(find.text('Migration submitted'), findsNothing);
      expect(find.widgetWithText(AppButton, 'Return home'), findsOneWidget);
      expect(harness.proposed, hasLength(2));
      expect(
        harness.reportedPauses,
        pool == null ? isEmpty : [(height: 4000000, txid: 'last')],
      );

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(harness.location, '/home');
    });
  }

  testWidgets('can be approved again after a failure', (tester) async {
    harness.outcomes = [
      PoolMigrationHarness.outcome(SendBroadcastPhase.failed),
      PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded),
    ];
    await pump(tester, location: _crossing.reviewRoute);
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(find.text("Couldn't start migration. Try again."), findsOneWidget);
    expect(harness.discarded, [BigInt.one]);

    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(find.text('Migration submitted'), findsOneWidget);
  });

  testWidgets('asks for the parameters in a sheet', (tester) async {
    harness
      ..askForParams = true
      ..outcomes = [PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded)];
    await pump(tester, location: _crossing.reviewRoute);
    await tester.tap(confirm);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(MobileSaplingParamsSheet), findsOneWidget);
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    expect(harness.paramsAnswer, [true]);
    expect(find.text('Migration submitted'), findsOneWidget);
  });

  testWidgets('says how long a Keystone takes over all of it', (tester) async {
    const time = ApiKeystoneSigningTime(
      coins: 0,
      signSeconds: 150,
      scanSeconds: 60,
    );
    harness
      ..signer = HardwareSignerKind.keystone
      ..plan = poolMigrationTestPlan([300004000, 200004000], signingTime: time);
    await pump(tester, location: _crossing.reviewRoute);
    await tester.pumpAndSettle();
    expect(find.text('Signing time'), findsOneWidget);
    expect(find.text('About 7 min'), findsOneWidget);
  });

  testWidgets('grows with large text instead of clipping', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pump(tester);
    expect(tester.takeException(), isNull);
    for (final (route, action) in [
      ('/home', find.text('Migrate 3.00004 ZEC from Sapling')),
      (_crossing.introRoute, next),
      (_crossing.reviewRoute, confirm),
    ]) {
      if (route != harness.location) harness.router.go(route);
      await tester.pumpAndSettle();
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      expect(action.hitTestable(), findsOneWidget, reason: route);
      expect(tester.takeException(), isNull, reason: route);
    }
  });

  testWidgets('a Keystone signs a key switch', (tester) async {
    const keys = PoolCrossing.ironwoodToNewKeys;
    rust.harness = harness = PoolMigrationHarness(
      crossing: keys,
      intro: const SizedBox(),
      review: (broadcast) =>
          MobilePoolMigrationReviewScreen(crossing: keys, broadcast: broadcast),
    );
    final signed = KeystoneBroadcastArgs(
      reviewArgs: SendReviewArgs(
        proposalId: BigInt.one,
        sendFlowId: 'flow',
        proposalAccountUuid: 'account',
        address: '',
        addressType: 'unified',
        amountZatoshi: BigInt.one,
        feeZatoshi: BigInt.one,
        needsSaplingParams: false,
      ),
      quantumSafe: true,
      pcztWithProofs: const [],
      pcztWithSignatures: const [],
    );
    harness
      ..signer = HardwareSignerKind.keystone
      ..signatures = [null, signed]
      ..outcomes = [PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded)];
    await pump(tester, location: keys.reviewRoute);

    // Cancelled on the first page.
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(harness.discarded, [BigInt.one]);
    expect(harness.payloads, isEmpty);
    expect(tester.widget<AppButton>(confirm).onPressed, isNotNull);

    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(harness.payloads, [signed]);
    expect(find.textContaining('to your new keys'), findsOneWidget);
  });

  group('a move out of Orchard', () {
    const orchard = PoolCrossing.orchardToIronwood;

    setUp(() {
      rust.harness = harness = PoolMigrationHarness(
        crossing: orchard,
        intro: const SizedBox(),
        review: (broadcast) => MobilePoolMigrationReviewScreen(
          crossing: orchard,
          broadcast: broadcast,
        ),
      );
    });

    testWidgets('points to the more private way', (tester) async {
      await pump(tester, location: orchard.reviewRoute);
      expect(find.text('Privacy trade-off'), findsOneWidget);
      expect(
        find.textContaining('Consider choosing a Private Migration option.'),
        findsOneWidget,
      );
      expect(find.text('Continue anyway'), findsOneWidget);
      await tester.tap(find.text('Consider another option'));
      await tester.pumpAndSettle();
      expect(harness.location, orchard.optionsRoute);
    });

    testWidgets('keeps the trade-off readable in the dark', (tester) async {
      harness.theme = AppThemeData.dark;
      await pump(tester, location: orchard.reviewRoute);
      final colors = AppThemeData.dark.colors;
      expect(
        tester.widget<Text>(find.text('Privacy trade-off')).style?.color,
        colors.text.inverse,
      );
      final card = find.byKey(
        const ValueKey('mobile_ironwood_fast_privacy_card'),
      );
      expect(tester.getSize(card).height, 189);
      final decoration = tester
          .widget<DecoratedBox>(
            find.descendant(of: card, matching: find.byType(DecoratedBox)),
          )
          .decoration;
      expect((decoration as BoxDecoration).color, colors.background.inverse);
    });

    testWidgets('masks the amount and keeps the fee in privacy mode', (
      tester,
    ) async {
      harness
        ..privacyMode = true
        ..plan = poolMigrationTestPlan([14222504000], crossing: orchard);
      await pump(tester, location: orchard.reviewRoute);
      expect(find.text('•••••• ZEC'), findsOneWidget);
      expect(find.text('0.00004 ZEC'), findsOneWidget);
      expect(
        find.textContaining('The amount (•••••• ZEC) and timing'),
        findsOneWidget,
      );
      expect(find.textContaining('142.2'), findsNothing);
    });

    testWidgets('shows the exact amount and how long it takes', (tester) async {
      harness.plan = poolMigrationTestPlan([14222504000], crossing: orchard);
      await pump(tester, location: orchard.reviewRoute);
      expect(find.text('142.225 ZEC'), findsOneWidget);
      expect(find.text('~4 mins'), findsOneWidget);
    });

    testWidgets('Back returns to the options', (tester) async {
      await pump(tester, location: orchard.reviewRoute);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(harness.location, orchard.optionsRoute);
    });

    testWidgets(
      'a final Orchard batch returns to Settings without offering Private',
      (tester) async {
        harness.settingsAccount = 'account';
        await pump(tester, location: orchard.reviewRoute);
        expect(
          find.textContaining('Consider choosing a Private Migration option.'),
          findsNothing,
        );
        expect(find.text('Consider another option'), findsNothing);
        await tester.tap(find.text('Back'));
        await tester.pumpAndSettle();
        expect(harness.location, '/settings');
      },
    );

    testWidgets('a Settings review cannot sign for a different account', (
      tester,
    ) async {
      harness
        ..settingsAccount = 'another-account'
        ..signer = HardwareSignerKind.keystone;
      await pump(tester, location: orchard.reviewRoute);
      expect(find.text('Authorise anyway'), findsNothing);
      expect(find.text('Return home'), findsOneWidget);
      expect(harness.proposed, isEmpty);
    });

    testWidgets('Vault signs each Orchard batch without a Sapling download', (
      tester,
    ) async {
      final payments = <VaultPayment>[];
      harness
        ..plan = poolMigrationTestPlan([
          300004000,
          100004000,
        ], crossing: orchard)
        ..vaultSigner =
            (
              ref, {
              required accountUuid,
              required open,
              valid,
              guidance,
            }) async {
              payments.add(_Payment());
              return payments.last;
            }
        ..outcomes = List.filled(
          2,
          PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded),
        );
      await pump(tester, location: orchard.reviewRoute);
      expect(find.text('Consider another option'), findsNothing);
      await tester.tap(confirm);
      await harness.settleVault(tester, () => harness.broadcasts.length == 2);
      expect(payments, hasLength(2));
      expect(
        harness.broadcasts.cast<VaultSignedReview>().map((a) => a.payment),
        payments,
      );
    });

    for (final signer in [
      HardwareSignerKind.keystone,
      HardwareSignerKind.ledger,
    ]) {
      final args = SendReviewArgs(
        proposalId: BigInt.one,
        sendFlowId: 'flow',
        proposalAccountUuid: 'account',
        address: '',
        addressType: 'unified',
        amountZatoshi: BigInt.one,
        feeZatoshi: BigInt.one,
        needsSaplingParams: false,
      );
      Object payload() => switch (signer) {
        HardwareSignerKind.keystone => KeystoneBroadcastArgs(
          reviewArgs: args,
          pcztWithProofs: const [],
          pcztWithSignatures: const [],
        ),
        HardwareSignerKind.ledger => LedgerBroadcastArgs(
          reviewArgs: args,
          operationId: 'operation',
        ),
        HardwareSignerKind.vault ||
        HardwareSignerKind.unavailable => throw StateError('Unexpected signer'),
      };

      testWidgets('has a ${signer.name} sign each transaction', (tester) async {
        harness
          ..signer = signer
          ..plan = poolMigrationTestPlan([300, 200], crossing: orchard)
          ..signatures = [payload(), payload()]
          ..outcomes = [
            PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded),
            PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded),
          ];
        await pump(tester, location: orchard.reviewRoute);
        await tester.tap(confirm);
        await tester.pumpAndSettle();
        expect(harness.signed.map((args) => args.sendFlowId), [
          'flow-1',
          'flow-2',
        ]);
        expect(harness.payloads, harness.signatures);
        expect(harness.discarded, isEmpty);
        expect(find.text('Migration submitted'), findsOneWidget);
        expect(find.byType(MobileTransactionProgressScreen), findsOneWidget);
      });

      testWidgets('keeps the Settings entry when ${signer.name} is cancelled', (
        tester,
      ) async {
        harness.settingsAccount = 'account';
        harness
          ..signer = signer
          ..signatures = [null];
        await pump(tester, location: orchard.reviewRoute);
        await tester.tap(confirm);
        await tester.pumpAndSettle();
        expect(harness.signed.single.proposalAccountUuid, 'account');
        expect(harness.payloads, isEmpty);
        expect(harness.discarded, [BigInt.one]);
        expect(
          find.textContaining(
            'Moving your remaining Orchard balance is optional.',
            findRichText: true,
          ),
          findsOneWidget,
        );
        await tester.tap(find.text('Back'));
        await tester.pumpAndSettle();
        expect(harness.location, '/settings');
      });

      testWidgets('returns to a new review when ${signer.name} is cancelled', (
        tester,
      ) async {
        harness
          ..signer = signer
          ..signatures = [null];
        await pump(tester, location: orchard.reviewRoute);
        await tester.tap(confirm);
        await tester.pumpAndSettle();
        expect(harness.payloads, isEmpty);
        expect(harness.discarded, [BigInt.one]);
        expect(harness.reviews, 2);
        expect(find.text('Review Migration Plan'), findsOneWidget);
        expect(tester.widget<AppButton>(confirm).onPressed, isNotNull);
      });
    }
  });
}

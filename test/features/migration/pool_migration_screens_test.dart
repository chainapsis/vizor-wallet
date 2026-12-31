import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/features/migration/models/pool_crossing.dart';
import 'package:zcash_wallet/src/features/migration/providers/note_recovery_provider.dart';
import 'package:zcash_wallet/src/features/migration/screens/ironwood_migration_flow_screen.dart';
import 'package:zcash_wallet/src/features/send/screens/send_review_screen.dart'
    show SendReviewScreen;
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';
import 'package:zcash_wallet/src/features/send/widgets/sapling_params_prompt.dart';
import 'package:zcash_wallet/src/features/migration/services/pool_migration_service.dart';
import 'package:zcash_wallet/src/features/send/widgets/vault_sign_dialog.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';
import 'package:zcash_wallet/src/rust/api/pool_migration.dart' as rust_pool;
import 'package:zcash_wallet/src/rust/api/sync.dart'
    show ApiKeystoneSigningTime;
import 'package:zcash_wallet/src/rust/api/vault_send.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/rust/wallet/vault/qr_transport.dart';

import '../../support/app_test_fonts.dart';
import '../../support/pool_migration_harness.dart';
import '../../support/test_l10n.dart';
import '../../support/widget_test_viewport.dart';

const _crossing = poolMigrationTestCrossing;

class _Download extends NoteRecovery {
  final counts = StreamController<int>();

  @override
  Future<String> walletPath() async => 'test';

  @override
  Stream<int> download(PoolCrossing crossing, String path) => counts.stream;

  @override
  void cancelDownloads() => unawaited(counts.close());
}

class _Payment extends Fake implements VaultPayment {}

/// A move of 3.50 ZEC, of which [public] zatoshis leave another pool.
PoolMigrationPlan _planLeaving(int public, {bool recover = false}) =>
    PoolMigrationPlan(
      crossing: _crossing,
      accountUuid: 'account',
      batches: [
        rust_pool.PoolMigrationBatch(
          inputZatoshi: BigInt.from(350000000),
          feeZatoshi: BigInt.from(188000),
          noteCount: 2,
          needsNoteRecovery: recover,
          publicZatoshi: BigInt.from(public),
        ),
      ],
    );

class _RecoveryApi extends PoolMigrationRustApi {
  FutureOr<bool> Function()? confirm;
  bool? allowed;

  @override
  Future<void> crateApiPoolMigrationSetIronwoodRecoveryPrompt({
    required BigInt proposalId,
    required String sendFlowId,
    required FutureOr<bool> Function() confirmPublic,
  }) async {
    expect((proposalId, sendFlowId), (BigInt.one, 'flow-1'));
    confirm = confirmPublic;
  }

  @override
  Future<VaultPayment> crateApiVaultSendPrepareVaultPayment({
    required String dbPath,
    required String lightwalletdUrl,
    required String network,
    required String accountUuid,
    required BigInt proposalId,
    required String sendFlowId,
    required VaultRequestQrProfile qrProfile,
    String? depositIntentId,
  }) async {
    expect((network, accountUuid), ('test', 'account'));
    expect((proposalId, sendFlowId), (BigInt.one, 'flow-1'));
    allowed = await confirm!();
    throw StateError('Recovery unavailable');
  }
}

void main() {
  final rust = _RecoveryApi();
  late PoolMigrationHarness harness;

  setUpAll(() async {
    RustLib.initMock(api: rust);
    // The shared layouts are measured for the app's own fonts.
    await loadAppTestFonts();
  });
  tearDownAll(RustLib.dispose);

  setUp(() {
    harness = PoolMigrationHarness(
      intro: const PoolMigrationIntroScreen(crossing: _crossing),
      review: (broadcast) =>
          PoolMigrationReviewScreen(crossing: _crossing, broadcast: broadcast),
    );
    rust.harness = harness;
  });

  Future<void> pump(WidgetTester tester, {String? location}) async {
    await setWidgetTestViewport(tester, const Size(1080, 720));
    await harness.pump(tester, location: location);
  }

  final next = find.byKey(const ValueKey('pool_migration_continue'));
  final confirm = find.byKey(const ValueKey('pool_migration_confirm'));

  testWidgets('review passes the signed Vault payment to broadcast', (
    tester,
  ) async {
    const crossing = PoolCrossing.ironwoodToNewKeys;
    final payment = _Payment();
    harness =
        PoolMigrationHarness(
            crossing: crossing,
            intro: const PoolMigrationIntroScreen(crossing: crossing),
            review: (broadcast) => PoolMigrationReviewScreen(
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

  testWidgets(
    'declining public recovery while opening Vault returns to review',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      const crossing = PoolCrossing.ironwoodToNewKeys;
      harness =
          PoolMigrationHarness(
              crossing: crossing,
              intro: const PoolMigrationIntroScreen(crossing: crossing),
              review: (broadcast) => PoolMigrationReviewScreen(
                crossing: crossing,
                broadcast: broadcast,
              ),
            )
            ..nu9 = true
            ..plan = poolMigrationTestPlan([300004000], crossing: crossing)
            ..vaultSigner = signWithVault
            ..installParams();
      rust.harness = harness;
      await pump(tester, location: crossing.reviewRoute);
      await tester.tap(confirm);
      final prompt = find.text(testL10n.keySwitchPublicRecoveryTitle);
      await harness.settleVault(tester, () => prompt.evaluate().isNotEmpty);
      expect(prompt, findsOneWidget);
      await tester.tap(find.text(testL10n.commonCancel).last);
      await harness.settleVault(tester, () => harness.discarded.isNotEmpty);
      expect(rust.allowed, isFalse);
      expect(harness.discarded, [BigInt.one]);
      expect(harness.broadcasts, isEmpty);
      expect(find.byType(VaultSigningPage), findsNothing);
      expect(harness.location, crossing.reviewRoute);
      expect(confirm.hitTestable(), findsOneWidget);
    },
  );

  testWidgets('waiting for paths refreshes review without proposing a spend', (
    tester,
  ) async {
    final job = _Download();
    harness.recovery = job;
    harness.plan = _planLeaving(100, recover: true);
    await pump(tester, location: _crossing.reviewRoute);
    job.counts.add(400);
    await tester.pumpAndSettle();
    expect(find.textContaining('Processed 400 blocks'), findsOneWidget);
    expect(harness.proposed, isEmpty);
    harness.plan = poolMigrationTestPlan([300004000]);
    await job.counts.close();
    await tester.pumpAndSettle();
    expect(harness.reviews, 2);
    expect(find.textContaining('Processed 400 blocks'), findsNothing);
    expect(harness.proposed, isEmpty);
    expect(harness.broadcasts, isEmpty);
  });

  for (final download in [false, true]) {
    testWidgets(
      'missing proof files release the batch before Vault signs (download=$download)',
      (tester) async {
        harness.installParams(missing: true, blockDownload: download);
        var approvals = 0;
        harness.vaultSigner =
            (
              ref, {
              required accountUuid,
              required open,
              valid,
              guidance,
            }) async {
              approvals++;
              return _Payment();
            };
        await pump(tester, location: _crossing.reviewRoute);
        await tester.tap(confirm);
        final prompt = find.byType(SaplingParamsPrompt);
        await harness.settleVault(tester, () => prompt.evaluate().isNotEmpty);
        expect(prompt, findsOneWidget);
        expect(approvals, 0);
        await tester.tap(find.text(download ? 'Download' : 'Cancel'));
        await harness.settleVault(tester, () => harness.discarded.isNotEmpty);
        expect(harness.discarded, [BigInt.one]);
        expect(harness.broadcasts, isEmpty);
        expect(approvals, 0);
        expect(harness.location, _crossing.reviewRoute);
      },
    );
  }

  testWidgets('Vault signs each batch separately', (tester) async {
    harness.installParams();
    final payments = <VaultPayment>[];
    harness
      ..plan = poolMigrationTestPlan([300004000, 100004000])
      ..vaultSigner =
          (ref, {required accountUuid, required open, valid, guidance}) async {
            expect(accountUuid, 'account');
            expect(valid!(), isTrue);
            payments.add(_Payment());
            return payments.last;
          }
      ..outcomes = List.filled(
        2,
        PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded),
      );
    await pump(tester, location: _crossing.reviewRoute);
    await tester.tap(confirm);
    await harness.settleVault(tester, () => payments.length == 2);
    expect(payments, hasLength(2));
    expect(
      harness.broadcasts.cast<VaultSignedReview>().map((a) => a.payment),
      payments,
    );
  });

  testWidgets('canceling Vault releases the proposal without sending', (
    tester,
  ) async {
    harness.installParams();
    harness.vaultSigner =
        (ref, {required accountUuid, required open, valid, guidance}) async =>
            null;
    await pump(tester, location: _crossing.reviewRoute);
    await tester.tap(confirm);
    await harness.settleVault(tester, () => harness.discarded.isNotEmpty);
    expect(harness.discarded, hasLength(1));
    expect(harness.broadcasts, isEmpty);
    expect(harness.location, _crossing.reviewRoute);
  });

  group('Home', () {
    testWidgets('names the amount and opens the introduction', (tester) async {
      await pump(tester);
      await tester.tap(find.text('Migrate 3.00004 ZEC from Sapling'));
      await tester.pumpAndSettle();
      expect(harness.location, _crossing.introRoute);
    });

    testWidgets('keeps the way in after a refusal', (tester) async {
      harness.paused = true;
      await pump(tester);
      await tester.tap(find.text('Retry 3.00004 ZEC from Sapling'));
      await tester.pumpAndSettle();
      expect(harness.location, _crossing.introRoute);
    });

    testWidgets('says nothing without anything to move', (tester) async {
      harness.offered = false;
      await pump(tester);
      expect(find.textContaining('Sapling'), findsNothing);
    });

    testWidgets('names funds that cannot move now', (tester) async {
      harness
        ..offered = false
        ..unmovable = BigInt.from(100000000);
      await pump(tester);
      await tester.tap(find.text("Can't move 1.00 ZEC from Sapling"));
      await tester.pump();
      expect(harness.location, '/home');
    });

    testWidgets('hides the amount in privacy mode', (tester) async {
      harness.privacyMode = true;
      await pump(tester);
      expect(find.text('Migrate •••••• ZEC from Sapling'), findsOneWidget);
    });
  });

  testWidgets('names the post-quantum vault from NU9 on', (tester) async {
    harness.nu9 = true;
    await pump(tester, location: _crossing.introRoute);
    expect(find.text('Post-quantum vault'), findsOneWidget);
    expect(find.textContaining('visible to anyone'), findsOneWidget);
    expect(find.textContaining('Private queries'), findsOneWidget);
    expect(find.textContaining('Ironwood'), findsNothing);
  });

  testWidgets('leads from the introduction to a sent move', (tester) async {
    harness
      ..plan = poolMigrationTestPlan([200004000, 50004000])
      ..outcomes = [
        PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded),
        PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded),
      ];
    await pump(tester, location: _crossing.introRoute);
    expect(find.text('The Sapling pool is closing'), findsOneWidget);
    expect(find.text('Sapling Pool'), findsOneWidget);
    expect(find.text('Ironwood Pool'), findsOneWidget);
    expect(find.text('2.50008 ZEC'), findsNWidgets(2));

    await tester.tap(find.byKey(const ValueKey('pool_migration_continue')));
    await tester.pumpAndSettle();
    expect(harness.location, _crossing.reviewRoute);
    expect(find.text('2.50 ZEC'), findsOneWidget);
    expect(find.text('0.00008 ZEC'), findsOneWidget);

    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(harness.proposed, harness.plan.batches);
    expect(harness.reportedPauses, isEmpty);
    expect(harness.location, '/home');
  });

  testWidgets('moves one group of old notes and leaves the rest', (
    tester,
  ) async {
    const keys = PoolCrossing.ironwoodToNewKeys;
    rust.harness = harness = PoolMigrationHarness(
      crossing: keys,
      intro: const PoolMigrationIntroScreen(crossing: keys),
      review: (broadcast) =>
          PoolMigrationReviewScreen(crossing: keys, broadcast: broadcast),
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
    await tester.tap(find.byKey(const ValueKey('pool_migration_continue')));
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(harness.sent, 1);
    expect(find.text('payment'), findsOneWidget);
  });

  group('the review', () {
    Future<void> approve(WidgetTester tester) async {
      await pump(tester, location: _crossing.reviewRoute);
      await tester.tap(confirm);
      await tester.pump();
      await tester.pump();
      await tester.pump();
    }

    testWidgets('offers a retry when the wallet is not ready', (tester) async {
      harness.reviewError = StateError(
        'Wallet sync is still finishing. Try again.',
      );
      await pump(tester, location: _crossing.reviewRoute);
      expect(
        find.text('Wait for sync to finish, then try again.'),
        findsOneWidget,
      );

      harness.reviewError = null;
      await tester.tap(find.widgetWithText(AppButton, 'Retry calculation'));
      await tester.pump();
      await tester.pump();
      expect(harness.reviews, 2);
      expect(find.text('3.00 ZEC'), findsOneWidget);
      expect(harness.proposed, isEmpty);
    });

    testWidgets('has nothing to confirm for an empty plan', (tester) async {
      harness.plan = poolMigrationTestPlan([]);
      await pump(tester, location: _crossing.reviewRoute);
      expect(
        find.text("There's nothing to migrate from Sapling right now."),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(AppButton, 'Return home'));
      await tester.pumpAndSettle();
      expect(harness.location, '/home');
    });

    testWidgets('says what one transaction makes public', (tester) async {
      await pump(tester, location: _crossing.reviewRoute);
      expect(
        find.text(
          '3.00004 ZEC leaves the Sapling pool, so that amount is public.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('names only the amount that leaves another pool', (
      tester,
    ) async {
      harness.plan = _planLeaving(150000000);
      await pump(tester, location: _crossing.reviewRoute);
      expect(
        find.text(
          '1.50 ZEC leaves the Sapling pool, so that amount is public.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('has no note when no amount becomes public', (tester) async {
      harness.plan = _planLeaving(0);
      await pump(tester, location: _crossing.reviewRoute);
      expect(find.text('3.49812 ZEC'), findsOneWidget);
      expect(find.textContaining('is public'), findsNothing);
    });

    testWidgets('says how long a Keystone takes over all of it', (
      tester,
    ) async {
      const time = ApiKeystoneSigningTime(
        coins: 0,
        signSeconds: 150,
        scanSeconds: 60,
      );
      harness
        ..signer = HardwareSignerKind.keystone
        ..plan = poolMigrationTestPlan([
          300004000,
          200004000,
        ], signingTime: time);
      await pump(tester, location: _crossing.reviewRoute);
      await tester.pumpAndSettle();
      expect(find.text('Signing time'), findsOneWidget);
      expect(find.text('About 7 min'), findsOneWidget);
    });

    testWidgets('shows which transaction it is on', (tester) async {
      harness
        ..plan = poolMigrationTestPlan([300, 200, 100])
        ..outcomes = [
          PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded),
        ];
      await approve(tester);
      expect(find.text('Authorising… 2/3'), findsOneWidget);
      expect(tester.widget<AppButton>(confirm).onPressed, isNull);
    });

    testWidgets('stops when the pool is frozen and remembers it', (
      tester,
    ) async {
      harness
        ..plan = poolMigrationTestPlan([300, 200, 100])
        ..outcomes = [
          PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded),
          PoolMigrationHarness.outcome(
            SendBroadcastPhase.pendingBroadcast,
            frozenPool: 'sapling',
            txid: 'refused',
          ),
        ];
      await approve(tester);
      expect(find.text('Sapling withdrawals look paused.'), findsOneWidget);
      expect(harness.proposed, hasLength(2));
      expect(harness.reportedPauses, [(height: 4000000, txid: 'refused')]);

      await tester.tap(find.widgetWithText(AppButton, 'Return home'));
      await tester.pumpAndSettle();
      expect(harness.location, '/home');
    });

    testWidgets('stops, but suspects no pause, when no server takes it', (
      tester,
    ) async {
      harness
        ..plan = poolMigrationTestPlan([300, 200])
        ..outcomes = [
          PoolMigrationHarness.outcome(SendBroadcastPhase.pendingBroadcast),
        ];
      await approve(tester);
      expect(
        find.text('Not confirmed yet. Vizor will keep trying.'),
        findsOneWidget,
      );
      expect(find.widgetWithText(AppButton, 'Return home'), findsOneWidget);
      expect(harness.proposed, hasLength(1));
      expect(harness.reportedPauses, isEmpty);
    });

    testWidgets('shows the new amounts when the balance changed', (
      tester,
    ) async {
      harness.proposeError =
          'POOL_MIGRATION_PLAN_CHANGED: The balance changed.';
      await pump(tester, location: _crossing.reviewRoute);
      harness.plan = poolMigrationTestPlan([200004000]);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(
        find.text('The amount or fee changed. Review the updated details.'),
        findsOneWidget,
      );
      expect(harness.reviews, 2);
      expect(find.text('2.00 ZEC'), findsOneWidget);
      expect(tester.widget<AppButton>(confirm).onPressed, isNotNull);
    });

    testWidgets('releases the notes of a transaction that was not made', (
      tester,
    ) async {
      harness.outcomes = [
        PoolMigrationHarness.outcome(
          SendBroadcastPhase.failed,
          message: 'No key.',
        ),
      ];
      await approve(tester);
      expect(find.text('No key.'), findsOneWidget);
      expect(harness.discarded, [BigInt.one]);
    });

    testWidgets('goes back to the review when the broadcast is aborted', (
      tester,
    ) async {
      harness.outcomes = [
        PoolMigrationHarness.outcome(SendBroadcastPhase.aborted),
      ];
      await approve(tester);
      await tester.pumpAndSettle();
      expect(harness.discarded, [BigInt.one]);
      expect(harness.reviews, 2);
      expect(tester.widget<AppButton>(confirm).onPressed, isNotNull);
    });

    testWidgets('releases the notes when the screen closes first', (
      tester,
    ) async {
      final gate = harness.proposeGate = Completer<void>();
      await approve(tester);
      harness.router.go('/home');
      await tester.pumpAndSettle();
      gate.complete();
      await tester.pump();
      await tester.pump();
      expect(harness.discarded, [BigInt.one]);
      expect(harness.sent, 0);
    });

    for (final download in [true, false]) {
      testWidgets('asks before downloading parameters: $download', (
        tester,
      ) async {
        harness
          ..askForParams = true
          ..outcomes = [
            PoolMigrationHarness.outcome(
              download
                  ? SendBroadcastPhase.succeeded
                  : SendBroadcastPhase.failed,
            ),
          ];
        await approve(tester);
        expect(find.byType(SaplingParamsPrompt), findsOneWidget);
        await tester.tap(find.text(download ? 'Download' : 'Cancel'));
        await tester.pumpAndSettle();
        expect(harness.paramsAnswer, [download]);
        expect(find.byType(SaplingParamsPrompt), findsNothing);
        expect(harness.location, download ? '/home' : _crossing.reviewRoute);
      });
    }
  });

  group('the review of a move out of Orchard', () {
    const orchard = PoolCrossing.orchardToIronwood;

    setUp(() {
      rust.harness = harness = PoolMigrationHarness(
        crossing: orchard,
        intro: const SizedBox(),
        review: (broadcast) =>
            PoolMigrationReviewScreen(crossing: orchard, broadcast: broadcast),
      );
    });

    Future<void> open(WidgetTester tester, {HardwareSignerKind? signer}) {
      harness.signer = signer;
      return pump(tester, location: orchard.reviewRoute);
    }

    testWidgets('points to the more private way', (tester) async {
      await open(tester);
      expect(find.text('Privacy trade-off'), findsOneWidget);
      expect(
        find.textContaining('Consider choosing a Private Migration option.'),
        findsOneWidget,
      );
      expect(find.text('Authorise anyway'), findsOneWidget);
      await tester.tap(find.text('Consider another option'));
      await tester.pumpAndSettle();
      expect(harness.location, orchard.optionsRoute);
    });

    testWidgets('says when a Ledger has no more private way', (tester) async {
      await open(tester, signer: HardwareSignerKind.ledger);
      expect(
        find.textContaining(
          'Private migration is not available for Ledger accounts.',
        ),
        findsOneWidget,
      );
      expect(find.widgetWithText(AppButton, 'Back'), findsOneWidget);
    });

    testWidgets('needs no device on a software account', (tester) async {
      harness.outcomes = [
        PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded),
      ];
      await open(tester);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(harness.payloads, [null]);
      expect(harness.location, '/home');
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
      SendReviewScreen? signing(WidgetTester tester) => tester
          .widgetList<SendReviewScreen>(find.byType(SendReviewScreen))
          .firstOrNull;

      Object payload(SendReviewArgs args) => switch (signer) {
        HardwareSignerKind.keystone => KeystoneBroadcastArgs(
          reviewArgs: args,
          pcztWithProofs: const [],
          pcztWithSignatures: const [],
        ),
        HardwareSignerKind.ledger => LedgerBroadcastArgs(
          reviewArgs: args,
          operationId: args.sendFlowId,
        ),
        HardwareSignerKind.vault ||
        HardwareSignerKind.unavailable => throw StateError('Unexpected signer'),
      };

      testWidgets('has a ${signer.name} sign each transaction', (tester) async {
        harness
          ..plan = poolMigrationTestPlan([300, 200], crossing: orchard)
          ..outcomes = [
            PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded),
            PoolMigrationHarness.outcome(SendBroadcastPhase.succeeded),
          ];
        await open(tester, signer: signer);
        await tester.tap(confirm);
        final payloads = <Object>[];
        for (var i = 1; i <= 2; i++) {
          await tester.pump();
          await tester.pump();
          final screen = signing(tester)!;
          expect(screen.args.proposalId, BigInt.from(i));
          payloads.add(payload(screen.args));
          screen.onSigned!(payloads.last);
        }
        await tester.pumpAndSettle();
        expect(harness.payloads, payloads);
        expect(harness.location, '/home');
      });

      testWidgets('leaves the notes to a ${signer.name} signer that closes', (
        tester,
      ) async {
        await open(tester, signer: signer);
        await tester.tap(confirm);
        await tester.pump();
        await tester.pump();
        expect(signing(tester), isNotNull);
        harness.router.go('/home');
        await tester.pumpAndSettle();
        // Once, by the signer.
        expect(harness.discarded, [BigInt.one]);
        expect(harness.payloads, isEmpty);
      });

      testWidgets('keeps the Settings entry when ${signer.name} is cancelled', (
        tester,
      ) async {
        harness.settingsAccount = 'account';
        await open(tester, signer: signer);
        await tester.tap(confirm);
        await tester.pump();
        await tester.pump();
        final screen = signing(tester)!;
        expect(screen.args.proposalAccountUuid, 'account');
        screen.onCancelled!();
        await tester.pumpAndSettle();
        expect(harness.payloads, isEmpty);
        // The desktop signer and the host both release the same proposal.
        expect(harness.discarded, [BigInt.one, BigInt.one]);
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
        await open(tester, signer: signer);
        await tester.tap(confirm);
        await tester.pump();
        await tester.pump();
        harness.plan = poolMigrationTestPlan([200004000], crossing: orchard);
        signing(tester)!.onCancelled!();
        await tester.pumpAndSettle();

        expect(signing(tester), isNull);
        expect(harness.payloads, isEmpty);
        expect(harness.discarded, contains(BigInt.one));
        expect(harness.location, orchard.reviewRoute);
        expect(find.text('2.00 ZEC'), findsOneWidget);
        expect(tester.widget<AppButton>(confirm).onPressed, isNotNull);
      });
    }
  });
}

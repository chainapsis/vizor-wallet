@Tags(['mobile'])
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:zcash_wallet/src/features/ledger/services/ledger_signing_progress.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/profile_pictures.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/mobile_keystone_pczt_signing_flow.dart';
import 'package:zcash_wallet/src/features/migration/providers/ironwood_migration_announcement_provider.dart';
import 'package:zcash_wallet/src/features/migration/providers/ironwood_migration_coordinator_provider.dart';
import 'package:zcash_wallet/src/features/payment_links/models/vizor_payment_link.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_hardware_signing_service.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_received_store.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_recovery_store.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_service.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';

import '../../fakes/fake_sync_notifier.dart';
import '../../support/widget_test_viewport.dart';
import '../../support/app_test_fonts.dart';
import '../../fakes/fake_zec_market_data_cache.dart';
import 'package:zcash_wallet/src/providers/zec_price_change_provider.dart';

import 'package:zcash_wallet/src/features/ledger/services/ledger_signing_service.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_ledger_funding_service.dart';
import 'package:zcash_wallet/src/features/payment_links/widgets/payment_link_ledger_signing_overlay.dart';
import '../../support/ledger_gift_card_support.dart';

void main() {
  setUpAll(loadAppTestFonts);

  testWidgets(
    'Ledger Gift Card uses device approval instead of Keystone QR on mobile',
    (tester) async {
      final ledger = LedgerGiftHarness();
      final signing = Completer<List<int>>();
      await _pumpMobilePaymentLinks(
        tester,
        ledger: ledger,
        signer: (_, _) => signing.future,
      );
      await _walkToApproveAndCreate(tester, settle: false);
      expect(find.byType(PaymentLinkLedgerSigningOverlay), findsOneWidget);
      expect(find.byType(MobileKeystonePcztSigningFlow), findsNothing);
      expect(find.text('Review on Ledger'), findsOneWidget);
      ledger.storage.writeGate = Completer<void>();
      signing.complete([3]);
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(ledger.operations.acks, 0);
      expect(await tester.binding.handlePopRoute(), isTrue);
      await tester.pump();
      expect(find.byType(PaymentLinkLedgerSigningOverlay), findsOneWidget);
      ledger.storage.writeGate!.complete();
      await tester.pumpAndSettle();
      expect(ledger.operations.acks, 1);
      expect(ledger.operations.broadcasts, 1);
      expect(find.byType(PaymentLinkLedgerSigningOverlay), findsNothing);
    },
  );

  testWidgets(
    'a hardware account reaches the Keystone signing round on mobile',
    (tester) async {
      final hardwareSigning = _FakePaymentLinkHardwareSigningService();
      final operations = _FakePaymentLinkOperations();
      await _pumpMobilePaymentLinks(
        tester,
        operations: operations,
        hardwareSigning: hardwareSigning,
      );

      await _walkToApproveAndCreate(tester);

      // The review CTA must not be left spinning on "Creating…" — the
      // Keystone round trip owns the surface from here.
      expect(
        find.byKey(
          const ValueKey('payment_link_keystone_signing_overlay_surface'),
        ),
        findsOneWidget,
      );
      expect(find.byType(MobileKeystonePcztSigningFlow), findsOneWidget);
      expect(
        find.byKey(const ValueKey('payment_link_keystone_sign_screen')),
        findsOneWidget,
      );
      expect(hardwareSigning.createdAmounts, [BigInt.from(10000000)]);
      expect(hardwareSigning.createdFromAccounts, ['hardware-account']);
      expect(operations.createdAmounts, isEmpty);
    },
  );

  testWidgets('a card from new keys scans the reply to its own request', (
    tester,
  ) async {
    await _pumpMobilePaymentLinks(
      tester,
      operations: _FakePaymentLinkOperations(),
      hardwareSigning: _FakePaymentLinkHardwareSigningService()
        ..keystoneRequest = Uint8List(1),
    );
    await _walkToApproveAndCreate(tester);

    expect(
      tester
          .widget<MobileKeystonePcztSigningFlow>(
            find.byType(MobileKeystonePcztSigningFlow),
          )
          .expectedSignedUrType,
      'zcash-pczt',
    );
  });

  testWidgets(
    'cancelled gift card review remains inspectable when fee refresh fails',
    (tester) async {
      final signing = _FakePaymentLinkHardwareSigningService();
      final operations = _FakePaymentLinkOperations();
      await _pumpMobilePaymentLinks(
        tester,
        hardwareSigning: signing,
        operations: operations,
      );
      await _walkToApproveAndCreate(tester);
      operations.failQuote = true;
      final semantics = tester.ensureSemantics();
      await tester.tap(find.bySemanticsLabel('Back').last);
      await tester.pumpAndSettle();
      semantics.dispose();
      expect(find.byType(MobileKeystonePcztSigningFlow), findsNothing);
      expect(find.text('Approve & create'), findsOneWidget);
      expect(
        tester
            .widget<AppButton>(
              find.byKey(
                const ValueKey('payment_link_mobile_review_continue_button'),
              ),
            )
            .onPressed,
        isNull,
      );
      expect(signing.discardedDrafts, [BigInt.one]);
    },
  );

  testWidgets('cancelling the mobile Keystone round returns a usable review', (
    tester,
  ) async {
    final hardwareSigning = _FakePaymentLinkHardwareSigningService();
    final operations = _FakePaymentLinkOperations();
    await _pumpMobilePaymentLinks(
      tester,
      hardwareSigning: hardwareSigning,
      operations: operations,
    );

    await _walkToApproveAndCreate(tester);
    expect(find.byType(MobileKeystonePcztSigningFlow), findsOneWidget);
    final quotesBeforeCancel = operations.quoteCount;
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MobileKeystonePcztSigningFlow)),
    );
    final sync = container.read(syncProvider.notifier) as FakeSyncNotifier;
    final refreshesBeforeCancel = sync.balanceRefreshes;

    final semantics = tester.ensureSemantics();
    final release = Completer<void>();
    hardwareSigning.releaseCompleter = release;
    await tester.tap(find.bySemanticsLabel('Back').last);
    await tester.pump();
    expect(find.byType(MobileKeystonePcztSigningFlow), findsOneWidget);
    release.complete();
    await tester.pumpAndSettle();
    semantics.dispose();

    expect(find.byType(MobileKeystonePcztSigningFlow), findsNothing);
    expect(hardwareSigning.discardedDrafts, [BigInt.one]);
    expect(sync.balanceRefreshes, refreshesBeforeCancel + 1);
    expect(operations.quoteCount, quotesBeforeCancel + 1);
    final cta = tester.widget<AppButton>(
      find.byKey(const ValueKey('payment_link_mobile_review_continue_button')),
    );
    expect(cta.onPressed, isNotNull);
    expect(find.text('Approve & create'), findsOneWidget);
  });
  testWidgets('iOS swipe cancels only signing and releases its PCZT', (
    tester,
  ) async {
    final hardwareSigning = _FakePaymentLinkHardwareSigningService();
    await _pumpMobilePaymentLinks(tester, hardwareSigning: hardwareSigning);
    await _walkToApproveAndCreate(tester);
    final route =
        ModalRoute.of(
              tester.element(find.byType(MobileKeystonePcztSigningFlow)),
            )!
            as PageRoute;
    expect(route.popGestureEnabled, isTrue);
    await tester.dragFrom(const Offset(1, 150), const Offset(1000, 0));
    await tester.pumpAndSettle();
    expect(find.byType(MobileKeystonePcztSigningFlow), findsNothing);
    expect(hardwareSigning.discardedDrafts, [BigInt.one]);
    expect(find.text('Approve & create'), findsOneWidget);
    final cta = tester.widget<AppButton>(
      find.byKey(const ValueKey('payment_link_mobile_review_continue_button')),
    );
    expect(cta.onPressed, isNotNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}

Future<void> _walkToApproveAndCreate(
  WidgetTester tester, {
  bool settle = true,
}) async {
  await tester.tap(
    find.byKey(const ValueKey('payment_links_mobile_create_button')),
  );
  await tester.pumpAndSettle();

  await tester.enterText(
    find.byKey(const ValueKey('payment_link_amount_editor')),
    '0.1',
  );
  await tester.pump(const Duration(milliseconds: 350));
  // The gift card preview has a repeating caret animation. Wait for the
  // debounce/quote, not for every animation on the amount page to settle.
  await tester.pump(const Duration(milliseconds: 400));
  expect(
    tester
        .widget<AppButton>(
          find.byKey(
            const ValueKey('payment_link_mobile_amount_continue_button'),
          ),
        )
        .onPressed,
    isNotNull,
  );

  await tester.tap(
    find.byKey(const ValueKey('payment_link_mobile_amount_continue_button')),
  );
  await tester.pumpAndSettle();
  await tester.tap(
    find.byKey(const ValueKey('payment_link_mobile_message_continue_button')),
  );
  await tester.pumpAndSettle();

  expect(find.text('Approve & create'), findsOneWidget);
  await tester.tap(
    find.byKey(const ValueKey('payment_link_mobile_review_continue_button')),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }
}

Future<void> _pumpMobilePaymentLinks(
  WidgetTester tester, {
  _FakePaymentLinkOperations? operations,
  PaymentLinkHardwareSigningService? hardwareSigning,
  LedgerGiftHarness? ledger,
  LedgerPcztSigner? signer,
}) async {
  await setWidgetTestViewport(tester, const Size(393, 852));

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        zecMarketDataSourceProvider.overrideWithValue(
          _KeystoneTestMarketData(),
        ),
        zecMarketDataCacheProvider.overrideWithValue(FakeZecMarketDataCache()),
        appBootstrapProvider.overrideWithValue(
          ledger == null ? _hardwareBootstrap : _ledgerBootstrap,
        ),
        if (ledger != null)
          paymentLinkLedgerFundingServiceProvider.overrideWithValue(
            ledger.service,
          ),
        if (signer != null)
          ledgerPcztSignerProvider.overrideWith(
            (ref) => (accountUuid, pcztBytes) {
              ref
                  .read(ledgerSigningProgressProvider.notifier)
                  .begin(accountUuid)('reviewing');
              return signer(accountUuid, pcztBytes);
            },
          ),
        ledgerOperationCancellerProvider.overrideWithValue(() async {}),
        paymentLinkOperationsProvider.overrideWithValue(
          operations ?? _FakePaymentLinkOperations(),
        ),
        if (hardwareSigning != null)
          paymentLinkHardwareSigningServiceProvider.overrideWithValue(
            hardwareSigning,
          ),
        syncProvider.overrideWith(
          () => FakeSyncNotifier(
            SyncState(
              accountUuid: ledger == null ? 'hardware-account' : 'account-1',
              hasAccountScopedData: true,
              isSyncComplete: true,
              percentage: 1,
              displayTargetPercentage: 1,
              spendableBalance: BigInt.from(14223000000),
              displaySpendableBalance: BigInt.from(14223000000),
            ),
          ),
        ),
        ironwoodHomeMigrationCtaProvider.overrideWith((ref) async {
          return const IronwoodHomeMigrationCtaState.hidden();
        }),
        ironwoodHomeMigrationPresentationProvider.overrideWithValue(
          const IronwoodHomeMigrationCtaState.hidden(),
        ),
        ironwoodPostMigrationStateProvider.overrideWith((ref) async {
          return const IronwoodPostMigrationState.unavailable();
        }),
        ironwoodMigrationCoordinatorProvider.overrideWith(
          _FakeMigrationCoordinator.new,
        ),
      ],
      child: const ZcashWalletApp(),
    ),
  );
  await tester.pump();
  for (var i = 0; i < 20; i++) {
    if (find
        .byKey(const ValueKey('payment_links_mobile_screen'))
        .evaluate()
        .isNotEmpty) {
      break;
    }
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}

class _KeystoneTestMarketData implements ZecMarketDataSource {
  @override
  Future<ZecMarketData?> fetchMarketData() async =>
      const ZecMarketData(usdPrice: 100);
}

const _hardwareAccountState = AccountState(
  accounts: [
    AccountInfo(
      uuid: 'hardware-account',
      name: 'Keystone',
      order: 0,
      profilePictureId: kDefaultProfilePictureId,
      isHardware: true,
    ),
  ],
  activeAccountUuid: 'hardware-account',
  activeAddress: 'u1hardwareaddress',
);

final _hardwareBootstrap = AppBootstrapState(
  initialLocation: '/payment-links',
  initialAccountState: _hardwareAccountState,
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: defaultRpcEndpointConfig('main'),
  themeMode: ThemeMode.dark,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

final _ledgerBootstrap = AppBootstrapState(
  initialLocation: '/payment-links',
  initialAccountState: const AccountState(
    accounts: [
      AccountInfo(
        uuid: 'account-1',
        name: 'Ledger',
        order: 0,
        profilePictureId: kDefaultProfilePictureId,
        isHardware: true,
        hardwareSignerKind: HardwareSignerKind.ledger,
      ),
    ],
    activeAccountUuid: 'account-1',
    activeAddress: 'u1hardwareaddress',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: defaultRpcEndpointConfig('main'),
  themeMode: ThemeMode.dark,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

final _hardwareLink = VizorPaymentLink(
  network: 'main',
  address: 'u1hardwarepaymentlinkaddress',
  amountZatoshi: BigInt.from(10000000),
  mnemonic: List.filled(24, 'abandon').join(' '),
  birthdayHeight: 3000000,
  label: 'Payment link',
  createdAt: DateTime.utc(2026, 8, 6),
);

class _FakePaymentLinkOperations implements PaymentLinkOperations {
  final List<BigInt> createdAmounts = [];
  int quoteCount = 0;
  bool failQuote = false;

  @override
  Future<void> setReceivedCardArchived(String address, bool archived) async {}

  @override
  Future<void> removeReceivedCard(String address) async {}

  @override
  Future<void> retainPendingClaim(PaymentLinkClaimSession session) async {}

  @override
  Future<void> keepReceivedLink(VizorPaymentLink link) async {}

  @override
  Future<PaymentLinkFundingQuote> quoteMaxFunding({
    required String sourceAccountUuid,
  }) async {
    return PaymentLinkFundingQuote(
      sourceAccountUuid: sourceAccountUuid,
      recipientAmountZatoshi: BigInt.from(14222980000),
      fundingFeeZatoshi: BigInt.from(10000),
      claimFeeReserveZatoshi: BigInt.from(kPaymentLinkClaimFeeReserveZatoshi),
    );
  }

  @override
  Future<PaymentLinkFundingQuote> quoteFunding({
    required BigInt amountZatoshi,
    required String sourceAccountUuid,
  }) async {
    quoteCount++;
    if (failQuote) throw StateError('fee unavailable');
    return PaymentLinkFundingQuote(
      sourceAccountUuid: sourceAccountUuid,
      recipientAmountZatoshi: amountZatoshi,
      fundingFeeZatoshi: BigInt.from(10000),
      claimFeeReserveZatoshi: BigInt.from(kPaymentLinkClaimFeeReserveZatoshi),
    );
  }

  @override
  Future<PaymentLinkFundingResult> createFundedLink({
    required BigInt amountZatoshi,
    required String sourceAccountUuid,
    PaymentLinkPresentation? presentation,
    PaymentLinkFundingQuote? expectedQuote,
  }) async {
    createdAmounts.add(amountZatoshi);
    throw StateError('Keystone payment links require the hardware flow.');
  }

  @override
  Future<void> retryFundingMetadata({
    required String address,
    required String fundingTxids,
  }) async {}

  @override
  Future<List<PaymentLinkRecoveryRecord>> recoverCreatedLinks() =>
      loadCreatedLinkRecoveries();

  @override
  Future<List<PaymentLinkRecoveryRecord>> loadCreatedLinks() async => const [];

  @override
  Future<List<PaymentLinkRecoveryRecord>> loadCreatedLinkRecoveries() async =>
      const [];

  @override
  Future<PaymentLinkRecoveryRecord> markCreatedLinkShared(
    VizorPaymentLink link,
  ) async {
    throw UnimplementedError();
  }

  @override
  Future<Map<String, PaymentLinkFundingProgress>> inspectCreatedLinkFundings(
    List<PaymentLinkRecoveryRecord> records,
  ) async => const {};

  @override
  Future<List<PaymentLinkReceivedRecord>> loadReceivedLinkRecoveries() async =>
      const [];

  @override
  Future<List<PaymentLinkReceivedRecord>> inspectReceivedLinkClaims(
    List<PaymentLinkReceivedRecord> records, {
    bool allowResubmit = true,
  }) async => const [];

  @override
  Future<PaymentLinkClaimInspection> inspectClaim(
    VizorPaymentLink link, {
    bool allowLongSync = false,
  }) => throw UnimplementedError();

  @override
  Future<PaymentLinkClaimSession> bindClaimDestination(
    PaymentLinkClaimInspection inspection, {
    required String destinationAccountUuid,
  }) => throw UnimplementedError();

  @override
  Future<void> discardClaimInspection(PaymentLinkClaimInspection inspection) =>
      throw UnimplementedError();

  @override
  Future<PaymentLinkClaimSession> prepareClaim(
    VizorPaymentLink link, {
    bool allowLongSync = false,
  }) async {
    throw UnimplementedError();
  }

  @override
  Future<PaymentLinkClaimResult> claimPreparedLink(
    PaymentLinkClaimSession session,
  ) async {
    throw UnimplementedError();
  }

  @override
  Future<void> discardClaimSession(PaymentLinkClaimSession session) async {}
}

class _FakePaymentLinkHardwareSigningService
    implements PaymentLinkHardwareSigningService {
  @override
  Future<PaymentLinkHardwarePcztDraft> createBatchFundingPczt(
    PaymentLinkBatchDraft batch,
  ) => throw UnimplementedError();

  final createdAmounts = <BigInt>[];
  final createdFromAccounts = <String>[];
  final discardedDrafts = <BigInt>[];
  Completer<void>? releaseCompleter;
  Uint8List? keystoneRequest;

  PaymentLinkHardwarePcztDraft get draft => PaymentLinkHardwarePcztDraft(
    link: _hardwareLink,
    pcztBytes: const [1, 2, 3],
    needsSaplingParams: false,
    feeZatoshi: BigInt.from(10000),
    proposalId: BigInt.one,
    sendFlowId: 'test-payment-link-hardware',
    keystoneRequest: keystoneRequest,
  );

  @override
  Future<PaymentLinkHardwarePcztDraft> createFundingPczt({
    required BigInt amountZatoshi,
    required String sourceAccountUuid,
    PaymentLinkPresentation? presentation,
    PaymentLinkFundingQuote? expectedQuote,
  }) async {
    createdAmounts.add(amountZatoshi);
    createdFromAccounts.add(sourceAccountUuid);
    return draft;
  }

  @override
  Future<List<String>> encodeSigningUrParts({
    required PaymentLinkHardwarePcztDraft draft,
  }) async => const ['ur:zcash-sign-batch/test'];

  @override
  Future<List<int>> decodeSigningResponse({
    required PaymentLinkHardwarePcztDraft draft,
    required List<int> responseCbor,
  }) async => const [10, 11];

  @override
  Future<List<int>> addProofsForSigning({
    required PaymentLinkHardwarePcztDraft draft,
    String? spendParamsPath,
    String? outputParamsPath,
  }) async => const [7, 8, 9];

  @override
  Future<void> discardPcztDraft({
    required PaymentLinkHardwarePcztDraft draft,
  }) async {
    discardedDrafts.add(draft.proposalId);
    await releaseCompleter?.future;
  }

  @override
  Future<PaymentLinkHardwareFundingResult> broadcastSignedPczt({
    required PaymentLinkHardwarePcztDraft draft,
    required List<int> pcztWithProofsBytes,
    required List<int> pcztWithSignaturesBytes,
    String? spendParamsPath,
    String? outputParamsPath,
    void Function()? onSubmissionStarted,
  }) async {
    return const PaymentLinkHardwareFundingResult(
      txids: 'hardware-funding-txid',
      status: 'broadcasted',
      fundingMetadataSaved: true,
    );
  }
}

class _FakeMigrationCoordinator extends IronwoodMigrationCoordinator {
  @override
  IronwoodMigrationCoordinatorState build() =>
      const IronwoodMigrationCoordinatorState();
}

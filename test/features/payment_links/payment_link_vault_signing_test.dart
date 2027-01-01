import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/payment_links/models/vizor_payment_link.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_batch_limits.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_hardware_signing_service.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_service.dart';
import 'package:zcash_wallet/src/features/payment_links/widgets/payment_link_vault_signing_overlay.dart';
import 'package:zcash_wallet/src/features/send/widgets/vault_sign_dialog.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/rust/api/vault_send.dart';
import 'package:zcash_wallet/src/rust/wallet/vault/qr_transport.dart';

import '../../fakes/fake_sync_notifier.dart';
import '../../support/test_l10n.dart';

void main() {
  test('Vault groups reach the largest group', () {
    // Rust signs the largest group through Vault from either pool
    // (`the_largest_vault_gift_card_group_fits_four_change_outputs_from_either_pool`).
    expect(
      paymentLinkBatchMaxCount(HardwareSignerKind.vault, newKeys: false),
      kPaymentLinkBatchMaxCount,
    );
    expect(
      paymentLinkBatchMaxCount(HardwareSignerKind.unavailable, newKeys: false),
      0,
    );
  });

  test('Vault group refusals have their own copy', () {
    for (final (code, text) in [
      (
        rust_sync.ApiWalletErrorCode.paymentLinkBatchVaultSapling,
        testL10n.paymentLinkBatchRejectedVaultSapling,
      ),
      (
        rust_sync.ApiWalletErrorCode.paymentLinkBatchVaultTooLarge,
        testL10n.paymentLinkBatchRejectedVaultTooLarge,
      ),
    ]) {
      final rejected = PaymentLinkBatchRejected.from(
        rust_sync.ApiWalletError(code: code, message: 'rust'),
      );
      expect(rejected?.text(testL10n), text);
    }
  });

  for (final group in [false, true]) {
    final kind = group ? 'group' : 'card';
    testWidgets('a Vault $kind records its prepared txid before broadcasting', (
      tester,
    ) async {
      final service = _FakeVaultFundingService();
      VizorPaymentLink? funded;
      await _pump(
        tester,
        service: service,
        batch: group ? _batch : null,
        signer: _signing,
        onFundingBroadcast: (link, _) async => funded = link,
      );

      expect(service.calls, [
        group ? 'createBatch' : 'create',
        'open',
        'markPrepared',
        'submissionStarted',
        'broadcast',
      ]);
      expect(funded, _link);
      expect(service.discarded, isEmpty);
    });
  }

  testWidgets('leaving the Vault round releases the card and returns to '
      'review', (tester) async {
    final service = _FakeVaultFundingService();
    var cancelled = 0;
    await _pump(
      tester,
      service: service,
      signer:
          (ref, {required accountUuid, required open, valid, guidance}) async =>
              null,
      onCancel: () => cancelled++,
    );

    expect(service.calls, ['create', 'discard']);
    expect(cancelled, 1);
  });

  testWidgets('a group Vault cannot sign returns before any draft', (
    tester,
  ) async {
    final service = _FakeVaultFundingService(
      refusal: const PaymentLinkBatchRejected(
        rust_sync.ApiWalletErrorCode.paymentLinkBatchVaultTooLarge,
        'too large',
      ),
    );
    Object? refused;
    await _pump(
      tester,
      service: service,
      batch: _batch,
      signer: _signing,
      onBatchRefused: (refusal) => refused = refusal,
    );

    expect(refused, isA<PaymentLinkBatchRejected>());
    expect(service.calls, ['createBatch']);
  });

  // A group's size is refused with its code before any draft (above). A
  // request that then fails to open is left like any other failed round, not
  // read from Rust's wording.
  testWidgets('a Vault request that fails to open is cancelled, not refused '
      'as too large', (tester) async {
    final service = _FakeVaultFundingService(
      openError: 'Vault request refused: TransportCapacity',
    );
    Object? refused;
    var cancelled = 0;
    await _pump(
      tester,
      service: service,
      batch: _batch,
      signer:
          (ref, {required accountUuid, required open, valid, guidance}) async {
            // The signing page shows the failure; leaving it returns null.
            await expectLater(
              open(VaultRequestQrProfile.desktop),
              throwsA(anything),
            );
            return null;
          },
      onCancel: () => cancelled++,
      onBatchRefused: (refusal) => refused = refusal,
    );

    expect(service.calls, ['createBatch', 'open', 'discard']);
    expect(refused, isNull);
    expect(cancelled, 1);
  });

  testWidgets('a broadcast that fails before submission releases the card', (
    tester,
  ) async {
    final service = _FakeVaultFundingService(failBeforeSubmission: true);
    await _pump(tester, service: service, signer: _signing);

    expect(service.calls, [
      'create',
      'open',
      'markPrepared',
      'broadcast',
      'discard',
    ]);
    expect(find.text(testL10n.paymentLinkBackToGiftCard), findsOneWidget);
  });
}

Future<VaultPayment?> _signing(
  WidgetRef ref, {
  required String accountUuid,
  required VaultPaymentOpener open,
  bool Function()? valid,
  String? guidance,
}) {
  expect(accountUuid, 'vault-account');
  return open(VaultRequestQrProfile.desktop);
}

Future<void> _pump(
  WidgetTester tester, {
  required _FakeVaultFundingService service,
  required VaultSigner signer,
  PaymentLinkBatchDraft? batch,
  FutureOr<void> Function()? onCancel,
  FutureOr<void> Function(Object refusal)? onBatchRefused,
  Future<void> Function(VizorPaymentLink, PaymentLinkHardwareFundingResult)?
  onFundingBroadcast,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        paymentLinkVaultFundingServiceProvider.overrideWithValue(service),
        vaultSignerProvider.overrideWithValue(signer),
        syncProvider.overrideWith(FakeSyncNotifier.new),
      ],
      child: MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        builder: (_, child) =>
            AppTheme(data: AppThemeData.light, child: child!),
        home: Scaffold(
          body: PaymentLinkVaultSigningOverlay(
            amountZatoshi: _link.amountZatoshi,
            sourceAccountUuid: 'vault-account',
            batch: batch,
            onCancel: onCancel ?? () {},
            onBatchRefused: onBatchRefused,
            onFundingBroadcast: onFundingBroadcast ?? (_, _) async {},
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

final _link = VizorPaymentLink(
  network: 'main',
  address: 'u1paymentlinkaddress',
  amountZatoshi: BigInt.from(10000000),
  mnemonic: List.filled(24, 'abandon').join(' '),
  birthdayHeight: 3000000,
  label: 'Payment link',
  createdAt: DateTime.utc(2026, 12, 17),
);

final _batch = PaymentLinkBatchDraft(
  id: 'vault-batch',
  links: [_link, _link],
  quote: PaymentLinkBatchQuote(
    sourceAccountUuid: 'vault-account',
    count: 2,
    recipientAmountZatoshi: _link.amountZatoshi,
    fundingFeeZatoshi: BigInt.from(15000),
  ),
);

class _FakeVaultPayment implements VaultPayment {
  @override
  Future<void> cancel() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeVaultFundingService implements PaymentLinkVaultFundingService {
  _FakeVaultFundingService({
    this.refusal,
    this.openError,
    this.failBeforeSubmission = false,
  });

  final Object? refusal;
  final Object? openError;
  final bool failBeforeSubmission;
  final calls = <String>[];
  final discarded = <PaymentLinkHardwarePcztDraft>[];

  PaymentLinkHardwarePcztDraft _draft(PaymentLinkBatchDraft? batch) =>
      PaymentLinkHardwarePcztDraft(
        link: _link,
        batch: batch,
        sourceAccountUuid: 'vault-account',
        pcztBytes: const [],
        needsSaplingParams: false,
        feeZatoshi: BigInt.from(10000),
        proposalId: BigInt.one,
        sendFlowId: 'vault-flow',
      );

  @override
  Future<PaymentLinkHardwarePcztDraft> createVaultFundingDraft({
    required BigInt amountZatoshi,
    required String sourceAccountUuid,
    PaymentLinkPresentation? presentation,
    PaymentLinkFundingQuote? expectedQuote,
  }) async {
    calls.add('create');
    if (refusal case final refusal?) throw refusal;
    return _draft(null);
  }

  @override
  Future<PaymentLinkHardwarePcztDraft> createVaultBatchFundingDraft(
    PaymentLinkBatchDraft batch,
  ) async {
    calls.add('createBatch');
    if (refusal case final refusal?) throw refusal;
    return _draft(batch);
  }

  @override
  VaultPaymentOpener vaultOpener(PaymentLinkHardwarePcztDraft draft) =>
      (_) async {
        calls.add('open');
        if (openError case final error?) throw error;
        calls.add('markPrepared');
        return _FakeVaultPayment();
      };

  @override
  Future<void> discardPcztDraft({
    required PaymentLinkHardwarePcztDraft draft,
  }) async {
    calls.add('discard');
    discarded.add(draft);
  }

  @override
  Future<PaymentLinkHardwareFundingResult> broadcastVaultPayment({
    required PaymentLinkHardwarePcztDraft draft,
    required VaultPayment payment,
    String? spendParamsPath,
    String? outputParamsPath,
    FutureOr<void> Function()? onSubmissionStarted,
  }) async {
    if (failBeforeSubmission) {
      calls.add('broadcast');
      throw StateError('endpoint unavailable');
    }
    calls.add('submissionStarted');
    await onSubmissionStarted?.call();
    calls.add('broadcast');
    return const PaymentLinkHardwareFundingResult(
      txids: 'vault-txid',
      status: 'broadcasted',
      fundingMetadataSaved: true,
    );
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../main.dart' show log;
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/navigation/external_action_guard_hold.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_pane_modal_overlay.dart';
import '../../../core/zcash/broadcast_notice_text.dart';
import '../../../core/zcash/network_upgrade_hold.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/vault_send.dart';
import '../../send/services/sapling_params.dart';
import '../../send/widgets/sapling_params_prompt.dart';
import '../../send/widgets/vault_sign_dialog.dart';
import '../models/vizor_payment_link.dart';
import '../services/payment_link_hardware_signing_service.dart';
import '../services/payment_link_service.dart';

/// Funds one Gift Card or a group from a Vizor Vault account.
///
/// Vault's own page carries the QR round (`signWithVault`). This surface
/// stays behind it to show preparation, submission and failure, with the
/// same callbacks as the Keystone and Ledger overlays.
class PaymentLinkVaultSigningOverlay extends ConsumerStatefulWidget {
  const PaymentLinkVaultSigningOverlay({
    required this.amountZatoshi,
    required this.sourceAccountUuid,
    required this.onCancel,
    required this.onFundingBroadcast,
    this.presentation,
    this.expectedQuote,
    this.batch,
    this.onBatchRefused,
    super.key,
  });

  final BigInt amountZatoshi;
  final String sourceAccountUuid;
  final PaymentLinkPresentation? presentation;
  final PaymentLinkFundingQuote? expectedQuote;
  final PaymentLinkBatchDraft? batch;

  /// A card or group whose proposal no longer matches its quote, or that
  /// Vault cannot sign, returns here before a draft exists.
  final FutureOr<void> Function(Object refusal)? onBatchRefused;
  final FutureOr<void> Function() onCancel;
  final Future<void> Function(
    VizorPaymentLink link,
    PaymentLinkHardwareFundingResult result,
  )
  onFundingBroadcast;

  @override
  ConsumerState<PaymentLinkVaultSigningOverlay> createState() =>
      _PaymentLinkVaultSigningOverlayState();
}

enum _Phase { preparing, signing, broadcasting, failed }

class _PaymentLinkVaultSigningOverlayState
    extends ConsumerState<PaymentLinkVaultSigningOverlay> {
  _Phase _phase = _Phase.preparing;

  /// Back pressed while preparing. The round stops at its next step, after
  /// the draft is released and the balance refreshed.
  bool _cancelRequested = false;
  String? _error;
  late final SyncNotifier _syncNotifier;

  @override
  void initState() {
    super.initState();
    _syncNotifier = ref.read(syncProvider.notifier);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_run());
    });
  }

  Future<void> _run() async {
    final l10n = context.l10n;
    final service = ref.read(paymentLinkVaultFundingServiceProvider);
    final PaymentLinkHardwarePcztDraft draft;
    try {
      draft = widget.batch == null
          ? await service.createVaultFundingDraft(
              amountZatoshi: widget.amountZatoshi,
              sourceAccountUuid: widget.sourceAccountUuid,
              presentation: widget.presentation,
              expectedQuote: widget.expectedQuote,
            )
          : await service.createVaultBatchFundingDraft(widget.batch!);
    } catch (error) {
      log('PaymentLinkVaultSigning: preparation failed: $error');
      final refused = widget.onBatchRefused;
      if (refused != null && mounted && isPaymentLinkBatchRefusal(error)) {
        await refused(error);
        return;
      }
      _fail(
        networkUpgradeHoldMessage(l10n, error) ??
            l10n.paymentLinkKeystoneSigningFailed,
      );
      return;
    }

    // Nothing has been signed until signWithVault returns a payment; every
    // exit before then releases the draft.
    VaultPayment? payment;
    try {
      SaplingParamsStatus? saplingParams;
      if (draft.needsSaplingParams && mounted) {
        saplingParams = await confirmSaplingParams(
          context,
          log: (message) => log('PaymentLinkVaultSigning: $message'),
        );
      }
      if (!mounted ||
          _cancelRequested ||
          (draft.needsSaplingParams && saplingParams == null)) {
        await _release(service, draft);
        if (mounted) await widget.onCancel();
        return;
      }
      setState(() => _phase = _Phase.signing);
      // A group too large for one request was already refused with
      // `paymentLinkBatchVaultTooLarge` when its draft was built.
      payment = await ref.read(vaultSignerProvider)(
        ref,
        accountUuid: widget.sourceAccountUuid,
        open: service.vaultOpener(draft),
      );
      if (payment == null) {
        await _release(service, draft);
        if (mounted) await widget.onCancel();
        return;
      }
      if (mounted) setState(() => _phase = _Phase.broadcasting);
      await _broadcast(service, draft, payment, saplingParams, l10n);
    } catch (error, stackTrace) {
      log('PaymentLinkVaultSigning: $error\n$stackTrace');
      if (payment == null) {
        try {
          await _release(service, draft);
        } catch (cleanupError) {
          log('PaymentLinkVaultSigning: cleanup failed: $cleanupError');
        }
      }
      _fail(
        error is _FundingFailure
            ? error.message
            : networkUpgradeHoldMessage(l10n, error) ??
                  (payment == null
                      ? l10n.paymentLinkKeystoneSigningFailed
                      : l10n.paymentLinkKeystoneBroadcastFailed),
      );
    }
  }

  Future<void> _broadcast(
    PaymentLinkVaultFundingService service,
    PaymentLinkHardwarePcztDraft draft,
    VaultPayment payment,
    SaplingParamsStatus? saplingParams,
    AppLocalizations l10n,
  ) async {
    var submissionStarted = false;
    final PaymentLinkHardwareFundingResult result;
    try {
      result = await service.broadcastVaultPayment(
        draft: draft,
        payment: payment,
        spendParamsPath: draft.needsSaplingParams
            ? saplingParams!.spendPath
            : null,
        outputParamsPath: draft.needsSaplingParams
            ? saplingParams!.outputPath
            : null,
        onSubmissionStarted: () => submissionStarted = true,
      );
    } catch (error) {
      // Rust keeps the inputs locked once a submission started; only the
      // owner's slot is released here.
      try {
        await payment.cancel();
      } catch (cancelError) {
        log('PaymentLinkVaultSigning: release failed: $cancelError');
      }
      try {
        if (!submissionStarted) {
          // Nothing reached the network, so the drafts go too.
          await service.discardPcztDraft(draft: draft);
        }
      } finally {
        // The failure page offers a retry; it must see the released funds.
        try {
          await _syncNotifier.refreshAfterProposalRelease(
            widget.sourceAccountUuid,
          );
        } catch (refreshError) {
          log('PaymentLinkVaultSigning: balance refresh failed: $refreshError');
        }
      }
      rethrow;
    }
    if (result.status == 'expired') {
      // Refused before submission; the service removed the drafts.
      throw _FundingFailure(
        networkUpgradeHoldMessage(l10n, result.message ?? '') ??
            l10n.paymentLinkLedgerFundingExpired,
      );
    }
    if (!isPaymentLinkFundingSubmitted(
      status: result.status,
      txids: result.txids,
    )) {
      // The network may hold it already, so the drafts stay for recovery.
      throw _FundingFailure(
        broadcastResultText(
              l10n,
              notices: result.notices,
              message: result.message,
            ) ??
            l10n.paymentLinkKeystoneFundingUncertain,
      );
    }
    await widget.onFundingBroadcast(draft.link, result);
  }

  Future<void> _release(
    PaymentLinkVaultFundingService service,
    PaymentLinkHardwarePcztDraft draft,
  ) async {
    await service.discardPcztDraft(draft: draft);
    await _syncNotifier.refreshAfterProposalRelease(widget.sourceAccountUuid);
  }

  void _fail(String message) {
    if (!mounted) return;
    setState(() {
      _phase = _Phase.failed;
      _error = message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    final failed = _phase == _Phase.failed;
    final title = switch (_phase) {
      _Phase.broadcasting => l10n.paymentLinkKeystoneBroadcastingTitle,
      _Phase.failed => l10n.paymentLinkConfirmGiftCardTitle,
      _ => l10n.vaultConfirmWithVizorVault,
    };
    final body = switch (_phase) {
      _Phase.preparing => l10n.commonPreparing,
      _Phase.signing => l10n.vaultScanWithVizorVault,
      _Phase.broadcasting => l10n.commonKeepVizorOpenWhileTheTransaction,
      _Phase.failed => _error ?? l10n.paymentLinkKeystoneSigningFailed,
    };
    final card = Container(
      key: const ValueKey('payment_link_vault_signing_surface'),
      constraints: const BoxConstraints(maxWidth: 396),
      margin: const EdgeInsets.all(AppSpacing.md),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: colors.background.ground,
        borderRadius: BorderRadius.circular(AppRadii.large),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            textAlign: TextAlign.center,
            style: AppTypography.bodyLarge.copyWith(
              fontWeight: FontWeight.w600,
              color: colors.text.accent,
            ),
          ),
          const SizedBox(height: AppSpacing.s),
          Text(
            body,
            textAlign: TextAlign.center,
            style: AppTypography.bodyMedium.copyWith(
              color: colors.text.secondary,
            ),
          ),
          if (failed) ...[
            const SizedBox(height: AppSpacing.md),
            AppButton(
              expand: true,
              growWithContent: true,
              constrainContent: true,
              onPressed: () => unawaited(Future.sync(widget.onCancel)),
              child: Text(
                l10n.paymentLinkBackToGiftCard,
                textAlign: TextAlign.center,
              ),
            ),
          ] else ...[
            const SizedBox(height: AppSpacing.md),
            const Center(child: CircularProgressIndicator.adaptive()),
          ],
        ],
      ),
    );
    // The Vault camera reads the QR above this surface; keep arriving links
    // parked until the round ends, as the Keystone overlay does.
    // System Back must not leave while funding work is in flight: during
    // preparation it asks the round to stop after its cleanup, and during
    // the broadcast it waits. Vault's own page handles Back while signing.
    return PopScope<Object?>(
      canPop: failed,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _phase == _Phase.preparing) _cancelRequested = true;
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          ExternalActionGuardHold(
            child: kAppFormFactor == AppFormFactor.mobile
                ? Center(child: card)
                : AppPaneModalOverlay(
                    barrierDismissible: false,
                    onDismiss: () {},
                    child: card,
                  ),
          ),
        ],
      ),
    );
  }
}

class _FundingFailure implements Exception {
  const _FundingFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

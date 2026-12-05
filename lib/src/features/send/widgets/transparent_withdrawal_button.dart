import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/formatting/zec_amount.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/navigation/external_action_guard_provider.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../core/storage/wallet_paths.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/app_security_provider.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/sync.dart' as rust;
import '../services/send_flow.dart';

class TransparentWithdrawalButton extends ConsumerStatefulWidget {
  const TransparentWithdrawalButton({super.key, this.actionBuilder});

  final Widget Function(VoidCallback? onPressed)? actionBuilder;

  @override
  ConsumerState<TransparentWithdrawalButton> createState() =>
      _WithdrawalState();
}

class _WithdrawalState extends ConsumerState<TransparentWithdrawalButton> {
  bool _busy = false;
  int _generation = 0;

  @override
  Widget build(BuildContext context) {
    ref.listen(accountProvider.select((v) => v.value?.activeAccountUuid), (
      previous,
      next,
    ) {
      if (previous != next) _generation++;
    });
    ref.listen(rpcEndpointProvider, (previous, next) {
      if (previous != next) _generation++;
    });
    ref.listen(appSecurityProvider.select((v) => v.requiresUnlock), (
      _,
      locked,
    ) {
      if (locked) _generation++;
    });
    final account = ref.watch(
      accountProvider.select((v) => v.value?.activeAccount),
    );
    if (account == null || account.hardwareSignerKind != null) {
      return const SizedBox.shrink();
    }
    final onPressed = _busy ? null : _open;
    final actionBuilder = widget.actionBuilder;
    if (actionBuilder != null) return actionBuilder(onPressed);
    return TextButton(
      onPressed: onPressed,
      child: _busy
          ? const SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Text(context.l10n.withdrawalTitle),
    );
  }

  Future<void> _open() async {
    if (_busy) return;
    final account = ref.read(accountProvider).value?.activeAccountUuid;
    if (account == null) return;
    final generation = _generation;
    final endpoint = ref.read(rpcEndpointProvider);
    final notifier = ref.read(syncProvider.notifier);
    final flow = newSendFlowId();
    final guard = ref.read(externalActionGuardProvider.notifier).acquire();
    final router = GoRouter.of(context);
    final route = ModalRoute.of(context);
    final flowScope = ProviderScope.containerOf(context);
    bool current() =>
        mounted &&
        _generation == generation &&
        !ref.read(appSecurityProvider).requiresUnlock &&
        (route?.isCurrent ?? true) &&
        ref.read(accountProvider).value?.activeAccountUuid == account &&
        ref.read(rpcEndpointProvider) == endpoint;
    setState(() => _busy = true);
    rust.TransparentWithdrawalReview? pending;
    try {
      final review = await notifier.runWithAuthoritativeSpendable(
        accountUuid: account,
        operation: () async => rust.prepareTransparentWithdrawal(
          dbPath: await getWalletDbPath(),
          network: endpoint.networkName,
          accountUuid: account,
          sendFlowId: flow,
          lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
        ),
      );
      pending = review;
      if (!mounted || !current()) return;
      final approved = await showDialog<bool>(
        context: context,
        builder: (context) => Consumer(
          builder: (context, ref, _) {
            final sameAccount =
                ref.watch(
                  accountProvider.select((v) => v.value?.activeAccountUuid),
                ) ==
                account;
            final sameEndpoint = ref.watch(rpcEndpointProvider) == endpoint;
            final locked = ref.watch(
              appSecurityProvider.select((v) => v.requiresUnlock),
            );
            final valid =
                sameAccount &&
                sameEndpoint &&
                !locked &&
                generation == _generation;
            final l = context.l10n;
            return AlertDialog(
              scrollable: true,
              title: Text(l.withdrawalTitle),
              content: valid
                  ? WithdrawalAmounts(review: review, includeDestination: true)
                  : Text(l.withdrawalChanged),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(l.commonCancel),
                ),
                FilledButton(
                  onPressed: valid ? () => Navigator.pop(context, true) : null,
                  child: Text(l.withdrawalConfirm),
                ),
              ],
            );
          },
        ),
      );
      if (approved != true || !current()) return;
      final args = SendReviewArgs(
        proposalId: review.proposalId,
        sendFlowId: flow,
        proposalAccountUuid: account,
        address: review.address,
        addressType: 'transparent',
        amountZatoshi: review.amountZatoshi,
        feeZatoshi: review.feeZatoshi,
        needsSaplingParams: review.needsSaplingParams,
        withdrawal: review,
      );
      if (kAppFormFactor == AppFormFactor.desktop) {
        flowScope.read(sendStatusRoutePayloadProvider.notifier).retain(args);
      }
      router.go(sendStatusRouteLocation(flow), extra: args);
      pending = null;
    } catch (error) {
      if (!mounted || !current()) return;
      final text = error.toString();
      final l = context.l10n;
      final message =
          text.contains('history') ||
              text.contains('unused') ||
              text.contains('fresh address')
          ? l.withdrawalFreshnessUnavailable
          : text.contains('cannot be included') ||
                text.contains('unsupported transparent input')
          ? l.withdrawalTooLarge
          : friendlyProposeSendError(l, text);
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l.withdrawalTitle),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(l.commonClose),
            ),
          ],
        ),
      );
    } finally {
      try {
        if (pending != null) {
          await discardSendProposal(
            proposalId: pending.proposalId,
            sendFlowId: flow,
            accountUuid: account,
            syncNotifier: notifier,
            logContext: 'Withdrawal review',
          );
        }
      } finally {
        guard.releaseAfterNavigation();
        if (mounted) setState(() => _busy = false);
      }
    }
  }
}

class WithdrawalAmounts extends ConsumerWidget {
  const WithdrawalAmounts({
    super.key,
    required this.review,
    this.includeDestination = false,
  });
  final rust.TransparentWithdrawalReview review;
  final bool includeDestination;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    final hidden = ref.watch(privacyModeProvider);
    String amount(BigInt value) => hideAmountIfPrivacyMode(
      ZecAmount.fromZatoshi(value).activityDetail.toString(),
      privacyModeEnabled: hidden,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (includeDestination) ...[
          Text(l.withdrawalDisclosure),
          SelectableText(review.address),
          Text(l.withdrawalHistory(review.checkedHeight.toString())),
          const SizedBox(height: 12),
          Text(l.withdrawalShielded(amount(review.shieldedZatoshi))),
          Text(l.withdrawalTransparent(amount(review.transparentZatoshi))),
          Text('${l.commonNetworkFee}  ${amount(review.feeZatoshi)}'),
        ],
        Text(l.withdrawalReceived(amount(review.amountZatoshi))),
        Text(
          l.withdrawalRemaining(
            amount(review.pendingZatoshi),
            amount(review.lockedZatoshi),
          ),
        ),
      ],
    );
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/navigation/external_action_guard_provider.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_modal_shape.dart';
import '../../../core/widgets/app_profile_picture.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../core/widgets/mobile/mobile_radio_card.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/app_security_provider.dart';
import '../../../providers/voting/voting_state.dart';
import '../voting_flow_models.dart';
import '../voting_message.dart';
import '../voting_request_flow.dart';
import '../voting_request_link.dart';
import '../voting_routes.dart';
import 'voting_proposal_detail_screen.dart';

const _mobile = kAppFormFactor == AppFormFactor.mobile;
typedef VerifiedVotingRequest = ({
  VotingRequestBallot ballot,
  VotingSessionState session,
});

String votingRequestRoundLabel(VotingRoundDetails round) =>
    round.title.trim().isEmpty ? round.roundId : round.title;

Future<void> openVotingRequest(BuildContext context, String raw) async {
  final link = VotingRequestLink.parse(raw);
  if (link == null) {
    showAppToast(context, context.l10n.votingRequestInvalid);
    return;
  }
  final router = GoRouter.of(context);
  final result = await verifyVotingRequest(context, link);
  if (!context.mounted || result == null) return;
  unawaited(router.push<void>(votingReviewRoute(link.roundId), extra: result));
}

Future<VerifiedVotingRequest?> verifyVotingRequest(
  BuildContext context,
  VotingRequestLink link, {
  VotingRequestBallot? reviewed,
}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final router = GoRouter.of(context);
  final origin = router.routerDelegate.currentConfiguration;
  final guard = container.read(externalActionGuardProvider.notifier);
  final lease = guard.tryProtect();
  if (lease == null || container.read(appSecurityProvider).requiresUnlock) {
    lease?.release();
    return null;
  }
  final flow = VotingRequestFlow(container, link, reviewed: reviewed);
  bool current() =>
      context.mounted &&
      !flow.cancelled &&
      !container.read(appSecurityProvider).requiresUnlock &&
      identical(origin, router.routerDelegate.currentConfiguration);
  try {
    unawaited(flow.run());
    await Future.any([
      flow.present.future,
      Future<void>.delayed(const Duration(milliseconds: 300)),
    ]);
    if (!context.mounted || !current()) return null;
    if (flow.step != RequestStep.ready) {
      Widget buildPanel(BuildContext context) => _RequestModal(flow: flow);
      final result = _mobile
          ? await showAppMobileSheet<RequestStep>(
              context: context,
              builder: buildPanel,
            )
          : await showDialog<RequestStep>(
              context: context,
              builder: buildPanel,
            );
      if (!current() || result == null) return null;
      if (result == RequestStep.closed) {
        router.go(votingResultsRoute(link.roundId));
        return null;
      }
      if (result == RequestStep.voted || result == RequestStep.unfinished) {
        router.go(votingPollRoute(link.roundId));
        return null;
      }
      if (result != RequestStep.ready) return null;
    }
    final ballot = flow.ballot!;
    if (reviewed == null) {
      final total = proposalsFromRound(ballot.round).length;
      final skipped = total - ballot.draft.choices.length;
      if (skipped > 0) {
        if (!context.mounted) return null;
        final accepted = await showDialog<bool>(
          context: context,
          builder: (_) => VotingSkippedQuestionsDialog(
            skippedCount: skipped,
            totalCount: total,
          ),
        );
        if (accepted != true) return null;
      }
    }
    if (!current() ||
        container.read(accountProvider).value?.activeAccountUuid !=
            ballot.key.accountUuid) {
      return null;
    }
    return (ballot: ballot, session: flow.session!);
  } finally {
    flow.dispose();
    lease.releaseAfterNavigation();
  }
}

class _RequestModal extends StatefulWidget {
  const _RequestModal({required this.flow});
  final VotingRequestFlow flow;
  @override
  State<_RequestModal> createState() => _RequestModalState();
}

class _RequestModalState extends State<_RequestModal> {
  @override
  void initState() {
    super.initState();
    widget.flow.addListener(_update);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _update();
    });
  }

  @override
  void dispose() {
    widget.flow.removeListener(_update);
    super.dispose();
  }

  void _update() {
    final step = widget.flow.step;
    if (step == RequestStep.ready || step == RequestStep.cancelled) {
      scheduleMicrotask(() {
        if (mounted && ModalRoute.of(context)?.isCurrent == true) {
          Navigator.of(context).pop(step);
        }
      });
    } else {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final flow = widget.flow;
    return VotingRequestPanel(
      step: flow.step,
      roundTitle: flow.round == null
          ? null
          : votingRequestRoundLabel(flow.round!),
      accounts: flow.accounts,
      selected: flow.selected,
      onSelect: flow.select,
      onCancel: () => Navigator.of(context).pop(),
      onChooseAgain: flow.canChoose ? flow.chooseAgain : null,
      onOpenPoll: () => Navigator.of(context).pop(flow.step),
      onContinue: () {
        if (flow.step == RequestStep.conflict) {
          flow.acceptConflict();
          return;
        }
        unawaited(
          flow.run(
            choose:
                flow.step != RequestStep.choose &&
                flow.ballot == null &&
                flow.selected == null,
          ),
        );
      },
    );
  }
}

class VotingRequestPanel extends StatelessWidget {
  const VotingRequestPanel({
    super.key,
    required this.step,
    required this.accounts,
    required this.selected,
    required this.roundTitle,
    required this.onSelect,
    required this.onCancel,
    required this.onContinue,
    required this.onChooseAgain,
    required this.onOpenPoll,
  });
  final RequestStep step;
  final AccountState accounts;
  final AccountInfo? selected;
  final String? roundTitle;
  final ValueChanged<AccountInfo> onSelect;
  final VoidCallback onCancel, onContinue, onOpenPoll;
  final VoidCallback? onChooseAgain;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final colors = context.colors;
    final choosing = step == RequestStep.choose;
    final title = choosing ? l.votingRequestAccount : l.votingRequestTitle;
    final progress = const {
      RequestStep.checking,
      RequestStep.sync,
      RequestStep.eligibility,
    }.contains(step);
    final message = switch (step) {
      RequestStep.checking => l.votingRequestChecking,
      RequestStep.sync => l.votingRequestSync,
      RequestStep.eligibility => l.votingRequestEligibility,
      RequestStep.network => l.votingRequestNetwork,
      RequestStep.invalid => l.votingRequestInvalid,
      RequestStep.failed => l.votingRequestFailed,
      RequestStep.timeout => l.votingRequestTimeout,
      RequestStep.ineligible => l.votingRequestIneligible,
      RequestStep.voted => l.votingRequestVoted,
      RequestStep.unfinished => l.votingRequestPending,
      RequestStep.changed => l.votingRequestChanged,
      RequestStep.conflict => l.votingRequestConflict,
      RequestStep.closed => l.votingStatusClosed,
      _ => null,
    };
    final retry = step == RequestStep.timeout || step == RequestStep.failed;
    final open =
        step == RequestStep.voted ||
        step == RequestStep.unfinished ||
        step == RequestStep.closed;
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (roundTitle?.isNotEmpty == true) ...[
          Text(
            roundTitle!,
            textAlign: TextAlign.center,
            style: AppTypography.bodyMedium.copyWith(
              color: colors.text.secondary,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
        ],
        if (choosing)
          for (final account in accounts.accounts)
            Padding(
              padding: const EdgeInsets.only(
                bottom: _mobile ? AppSpacing.s : AppSpacing.xs,
              ),
              child: _account(context, account),
            )
        else if (selected != null) ...[
          VotingRequestOwner(account: selected!),
          const SizedBox(height: AppSpacing.sm),
          Divider(color: colors.border.subtle),
          const SizedBox(height: AppSpacing.xs),
        ],
        if (message != null)
          Semantics(
            liveRegion: true,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (progress) ...[
                  SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: colors.text.accent,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                ],
                Flexible(
                  child: Text(
                    message,
                    textAlign: TextAlign.center,
                    style: AppTypography.bodyMedium.copyWith(
                      color: colors.text.primary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: AppSpacing.md),
        if (open) ...[
          AppButton(
            onPressed: onOpenPoll,
            child: Text(
              step == RequestStep.closed
                  ? l.votingActionViewResults
                  : l.votingActionReview,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
        ],
        if (onChooseAgain != null &&
            (step == RequestStep.ineligible ||
                step == RequestStep.voted ||
                step == RequestStep.unfinished)) ...[
          AppButton(
            onPressed: onChooseAgain,
            variant: AppButtonVariant.secondary,
            child: Text(l.votingRequestAccount),
          ),
          const SizedBox(height: AppSpacing.xs),
        ],
        Row(
          children: [
            if (!_mobile || !choosing)
              Expanded(
                child: AppButton(
                  variant: AppButtonVariant.secondary,
                  onPressed: onCancel,
                  child: Text(l.commonCancel),
                ),
              ),
            if (choosing || retry || step == RequestStep.conflict) ...[
              if (!_mobile || !choosing) const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: AppButton(
                  onPressed: onContinue,
                  child: Text(retry ? l.commonRetry : l.commonContinue),
                ),
              ),
            ],
          ],
        ),
      ],
    );
    if (_mobile) {
      return MobileModalScaffold(
        title: title,
        onClose: onCancel,
        showClose: choosing,
        child: body,
      );
    }
    return Dialog(
      backgroundColor: colors.background.ground,
      shape: appModalShape(BorderRadius.circular(AppRadii.large)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                textAlign: TextAlign.center,
                style: AppTypography.headlineMedium.copyWith(
                  color: colors.text.accent,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              body,
            ],
          ),
        ),
      ),
    );
  }

  Widget _account(BuildContext context, AccountInfo account) {
    final colors = context.colors;
    final active = account.uuid == accounts.activeAccountUuid;
    final chosen = account.uuid == selected?.uuid;
    final type = account.hardwareSignerKind;
    final signer = type == null
        ? context.l10n.votingRequestSoftware
        : votingHardwareSignerName(type);
    final avatar = AppProfilePicture(
      profilePictureId: account.profilePictureId,
      size: AppProfilePictureSize.navLarge,
    );
    final current = active ? context.l10n.votingRequestCurrent : null;
    final badge = current == null
        ? null
        : Container(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xxs),
            decoration: BoxDecoration(
              color: colors.state.hover,
              borderRadius: BorderRadius.circular(AppRadii.small),
            ),
            child: Text(
              current,
              style: AppTypography.bodySmall.copyWith(
                color: colors.text.primary,
              ),
            ),
          );
    if (_mobile) {
      return MobileRadioCard(
        title: account.name,
        leading: avatar,
        titleTrailing: badge,
        details: [signer],
        semanticsLabel: [account.name, ?current, signer].join(', '),
        selected: chosen,
        onTap: () => onSelect(account),
      );
    }
    final radius = BorderRadius.circular(AppRadii.medium);
    return Semantics(
      selected: chosen,
      button: true,
      inMutuallyExclusiveGroup: true,
      child: Material(
        borderRadius: radius,
        color: chosen ? colors.state.hover : colors.background.ground,
        child: InkWell(
          borderRadius: radius,
          onTap: () => onSelect(account),
          child: Container(
            padding: const EdgeInsets.all(AppSpacing.sm),
            decoration: BoxDecoration(
              borderRadius: radius,
              border: Border.all(
                color: chosen ? colors.text.accent : colors.border.subtle,
              ),
            ),
            child: Row(
              children: [
                avatar,
                const SizedBox(width: AppSpacing.s),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: AppSpacing.xs,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            account.name,
                            style: AppTypography.bodyMediumStrong.copyWith(
                              color: colors.text.accent,
                            ),
                          ),
                          ?badge,
                        ],
                      ),
                      Text(
                        signer,
                        style: AppTypography.bodySmall.copyWith(
                          color: colors.text.secondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.xs),
                Icon(
                  chosen ? Icons.radio_button_checked : Icons.radio_button_off,
                  size: 20,
                  color: chosen ? colors.text.accent : colors.text.secondary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class VotingRequestOwner extends StatelessWidget {
  const VotingRequestOwner({required this.account, super.key});
  final AccountInfo account;
  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      AppProfilePicture(profilePictureId: account.profilePictureId),
      const SizedBox(width: AppSpacing.xs),
      Flexible(
        child: Text(
          account.name,
          style: AppTypography.bodyMediumStrong.copyWith(
            color: context.colors.text.accent,
          ),
        ),
      ),
    ],
  );
}

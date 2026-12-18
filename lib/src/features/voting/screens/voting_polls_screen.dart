import 'dart:async';
import 'package:flutter/services.dart';
import 'voting_request_modal.dart';
import '../../../core/widgets/app_toast.dart';

import '../../../core/l10n/l10n.dart';
import '../../../providers/voting/voting_participation_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/formatting/date_format.dart';
import '../../../core/layout/app_desktop_shell.dart';
import '../../../core/layout/app_main_sidebar.dart';
import '../../../core/layout/mobile/mobile_top_nav.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon_hover_button.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/untranslated_details.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_pane_modal_overlay.dart';
import '../../../providers/voting/voting_config_provider.dart';
import '../../../providers/voting/voting_pir_warmup_provider.dart';
import '../../../providers/voting/voting_poll_eligibility_provider.dart';
import '../../../providers/voting/voting_rounds_provider.dart';
import '../../../providers/voting/voting_state.dart';
import '../../../providers/voting/voting_tree_sync_provider.dart';
import '../voting_error_messages.dart';
import '../voting_poll_ordering.dart';
import '../voting_flow_models.dart';
import '../voting_routes.dart';
import '../widgets/voting_config_settings_panel.dart';
import '../widgets/voting_metadata_widgets.dart';
import '../widgets/voting_pane_scroll_area.dart';
import '../../../core/widgets/mobile/mobile_surface_card.dart';

const _votingBetaLabelAsset =
    'assets/illustrations/desktop/voting_beta_label.webp';
const _votingBetaLabelWidth = 42.0;
const _votingBetaLabelHeight = 24.0;
const _votingBetaLabelCenterDx = 34.0;
const _votingBetaLabelTopOffset = -10.0;
const _votingHeaderTitleHeight = 33.0;

final votingLinkClipboardProvider = Provider<Future<String> Function()>(
  (ref) =>
      () async => (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '',
);

class VotingPollsScreen extends StatelessWidget {
  const VotingPollsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const AppDesktopShell(
      sidebar: AppMainSidebar(),
      pane: AppDesktopPane(
        padding: EdgeInsets.zero,
        child: VotingPollsView(showDesktopChrome: true),
      ),
    );
  }
}

/// Shared poll-list behavior and cards. Platform screens own the surrounding
/// navigation chrome.
class VotingPollsView extends ConsumerStatefulWidget {
  const VotingPollsView({required this.showDesktopChrome, super.key});

  final bool showDesktopChrome;

  @override
  ConsumerState<VotingPollsView> createState() => _VotingPollsViewState();
}

class _VotingPollsViewState extends ConsumerState<VotingPollsView> {
  bool _pasteBusy = false;

  Future<void> _pasteVotingLink() async {
    if (!mounted ||
        _showSettings ||
        _pasteBusy ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _pasteBusy = true;
    try {
      final raw = await ref.read(votingLinkClipboardProvider)();
      if (!mounted ||
          _showSettings ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      await openVotingRequest(context, raw);
    } on PlatformException {
      if (mounted) showAppToast(context, context.l10n.votingRequestInvalid);
    } finally {
      _pasteBusy = false;
    }
  }

  bool _showSettings = false;
  bool _entryRefreshInFlight = true;
  bool _pollListRefreshInFlight = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Background nullifier-proof warm-up for active rounds; needs no hotkey
      // or bundles, dedupes its own in-flight work, and never surfaces errors.
      unawaited(ref.read(votingPirWarmupProvider).maybeWarmActiveRounds());
      if (_wasPollListRecentlyRefreshed()) {
        setState(() {
          _entryRefreshInFlight = false;
        });
        _preSyncLoadedRounds();
        return;
      }
      if (_isInitialPollListLoadInFlight()) {
        _awaitInitialPollListLoad();
        return;
      }
      _reloadRoundsWithFreshConfig(entryRefresh: true);
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(votingPollListRefreshRequestProvider, (_, _) {
      _handleExternalRefreshRequest();
    });
    final rounds = ref.watch(votingRoundsProvider);
    final content = Stack(
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.showDesktopChrome) ...[
              const AppPaneToolbar(backLinkMinWidth: 60),
              _VotingHeader(
                onSettings: _openSettings,
                onPaste: _pasteVotingLink,
              ),
            ],
            Expanded(
              child: _entryRefreshInFlight && !rounds.hasValue
                  ? const VotingPaneLoading()
                  : (_pollListRefreshInFlight || _entryRefreshInFlight) &&
                        rounds.hasValue
                  ? _buildRoundList(rounds.requireValue)
                  : rounds.when(
                      skipLoadingOnRefresh: false,
                      skipLoadingOnReload: false,
                      loading: () => const VotingPaneLoading(),
                      error: (error, _) => _VotingMessage(
                        title: context.l10n.votingPollsLoadFailedTitle,
                        message: friendlyVotingLoadErrorMessage(
                          context.l10n,
                          error,
                        ),
                        details: friendlyVotingErrorDetails(error),
                        actionLabel: context.l10n.commonTryAgain,
                        onAction: () => _reloadRoundsWithFreshConfig(),
                      ),
                      data: _buildRoundList,
                    ),
            ),
          ],
        ),
        if (_showSettings)
          AppPaneModalOverlay(
            onDismiss: _closeSettings,
            child: VotingConfigSettingsPanel(
              onClose: _closeSettings,
              onUpdated: _closeSettings,
            ),
          ),
      ],
    );
    if (!widget.showDesktopChrome || _showSettings) return content;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyV, meta: true):
            _pasteVotingLink,
        const SingleActivator(LogicalKeyboardKey.keyV, control: true):
            _pasteVotingLink,
      },
      child: Focus(autofocus: true, child: content),
    );
  }

  Widget _buildRoundList(List<VotingRoundView> items) {
    if (items.isEmpty) {
      return _VotingMessage(
        title: context.l10n.votingPollsEmptyTitle,
        message: context.l10n.votingPollsEmptyBody,
      );
    }
    final sortedItems = sortVotingRoundsForPollList(items);
    final horizontalPadding = widget.showDesktopChrome
        ? AppSpacing.md
        : kMobilePageMargin;
    _preSyncVisibleRoundTrees(sortedItems);
    return VotingPaneListView.separated(
      maxWidth: 560,
      padding: EdgeInsets.fromLTRB(
        horizontalPadding,
        widget.showDesktopChrome ? AppSpacing.sm : AppSpacing.s,
        horizontalPadding,
        40,
      ),
      itemCount: sortedItems.length,
      separatorBuilder: (_, _) => SizedBox(
        height: widget.showDesktopChrome ? AppSpacing.base : AppSpacing.md,
      ),
      itemBuilder: (context, index) {
        final round = sortedItems[index];
        void onAction() => _openRoundAction(round);
        return widget.showDesktopChrome
            ? _DesktopPollCard(round: round, onAction: onAction)
            : _MobilePollCard(round: round, onAction: onAction);
      },
    );
  }

  void _preSyncVisibleRoundTrees(Iterable<VotingRoundView> rounds) {
    for (final round in rounds) {
      if (!shouldPreSyncVotingTree(round.status)) continue;
      unawaited(
        ref.read(votingTreePreSyncProvider).preSyncRound(round.roundId),
      );
      return;
    }
  }

  void _preSyncLoadedRounds() {
    unawaited(
      ref
          .read(votingRoundsProvider.future)
          .then((rounds) {
            if (!mounted) return;
            _preSyncVisibleRoundTrees(rounds);
          })
          .catchError((Object error) {
            debugPrint(
              '[zcash] Voting: vote tree pre-sync skipped '
              'reason=rounds-load-failed error=$error',
            );
          }),
    );
  }

  bool _isInitialPollListLoadInFlight() {
    final rounds = ref.read(votingRoundsProvider);
    if (!rounds.isLoading || rounds.hasValue) return false;
    if (!ref.exists(votingConfigProvider)) return false;
    final config = ref.read(votingConfigProvider);
    return config.isLoading && !config.hasValue;
  }

  void _awaitInitialPollListLoad() {
    unawaited(() async {
      try {
        final rounds = await ref.read(votingRoundsProvider.future);
        markVotingPollListRecentlyRefreshed();
        if (mounted) {
          _preSyncVisibleRoundTrees(rounds);
        }
      } catch (_) {
        // The provider state already carries the load error for the UI.
      } finally {
        if (mounted) {
          setState(() {
            _entryRefreshInFlight = false;
          });
        }
      }
    }());
  }

  void _openRoundAction(VotingRoundView round) {
    final state = _pollCardState(round);
    final route =
        state == _PollCardState.tallying || state == _PollCardState.closed
        ? votingResultsRoute(round.roundId)
        : votingPollRoute(round.roundId);
    _pushRoundRoute(route);
  }

  void _pushRoundRoute(String route) {
    unawaited(
      context.push(route).whenComplete(() {
        if (!mounted) return;
        _reloadRoundsWithFreshConfig();
      }),
    );
  }

  void _reloadRoundsWithFreshConfig({bool entryRefresh = false}) {
    if (!entryRefresh && (_entryRefreshInFlight || _pollListRefreshInFlight)) {
      return;
    }
    if (!entryRefresh && ref.read(votingRoundsProvider).hasValue) {
      setState(() {
        _pollListRefreshInFlight = true;
      });
    }
    unawaited(
      _refreshConfigAndReloadRounds().whenComplete(() {
        if (!mounted) return;
        setState(() {
          if (entryRefresh) {
            _entryRefreshInFlight = false;
          }
          _pollListRefreshInFlight = false;
        });
      }),
    );
  }

  void _handleExternalRefreshRequest() {
    if (!mounted) return;
    _reloadRoundsWithFreshConfig();
  }

  bool _wasPollListRecentlyRefreshed() {
    return wasVotingPollListRecentlyRefreshed();
  }

  Future<void> _refreshConfigAndReloadRounds() async {
    await refreshVotingPollList(
      config: ref.read(votingConfigProvider.notifier),
      readRounds: () => ref.read(votingRoundsProvider.notifier),
      shouldReload: () => mounted,
    );
    if (!mounted) return;
    _preSyncLoadedRounds();
  }

  void _openSettings() {
    setState(() {
      _showSettings = true;
    });
  }

  void _closeSettings() {
    setState(() {
      _showSettings = false;
    });
  }
}

class _VotingHeader extends StatelessWidget {
  const _VotingHeader({required this.onSettings, required this.onPaste});
  final VoidCallback onPaste;

  final VoidCallback onSettings;

  // Matches the poll list track (VotingPaneListView.maxWidth) so the title and
  // the gear align with the list below.
  static const _contentMaxWidth = 560.0;

  @override
  Widget build(BuildContext context) {
    // Keep the title centered independently of the paste and settings actions.
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _contentMaxWidth),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            AppSpacing.xs,
            AppSpacing.md,
            AppSpacing.sm,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                key: const ValueKey('voting_header_title_row'),
                height: _votingHeaderTitleHeight,
                child: Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.topCenter,
                  children: [
                    Text(
                      context.l10n.navVote,
                      key: const ValueKey('voting_header_title'),
                      style: AppTypography.headlineLarge.copyWith(
                        color: context.colors.text.accent,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    Positioned(
                      top: _votingBetaLabelTopOffset,
                      child: Transform.translate(
                        offset: const Offset(_votingBetaLabelCenterDx, 0),
                        child: const _VotingBetaLabel(),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              SizedBox(
                height: 24,
                child: Row(
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: AppButton(
                            variant: AppButtonVariant.ghost,
                            size: AppButtonSize.small,
                            key: const ValueKey('voting_paste_link'),
                            leading: const AppIcon(AppIcons.paste),
                            onPressed: onPaste,
                            child: Text(context.l10n.votingRequestPaste),
                          ),
                        ),
                      ),
                    ),
                    AppIconHoverButton(
                      icon: AppIcons.cog,
                      tooltip: context.l10n.votingConfigTooltip,
                      semanticLabel: context.l10n.votingConfigSettings,
                      onTap: onSettings,
                      size: 24,
                      iconSize: 16,
                      borderRadius: BorderRadius.circular(AppRadii.xSmall),
                      hoverColor: context.colors.state.hover,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _VotingBetaLabel extends StatelessWidget {
  const _VotingBetaLabel();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: const ValueKey('voting_header_beta_label'),
      width: _votingBetaLabelWidth,
      height: _votingBetaLabelHeight,
      child: Image(
        image: AssetImage(_votingBetaLabelAsset),
        fit: BoxFit.contain,
        semanticLabel: context.l10n.votingBetaSemantics,
      ),
    );
  }
}

class _MobilePollCard extends StatelessWidget {
  const _MobilePollCard({required this.round, required this.onAction});

  final VotingRoundView round;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    // Ink decorations are clipped to their Material's rectangular bounds.
    // Paint the surface outside it so the shadow can extend past the card.
    return MobileSurfaceCard(
      key: ValueKey('voting_poll_card_${round.roundId}'),
      cornerRadius: AppRadii.large,
      padding: EdgeInsets.zero,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: ValueKey('voting_poll_card_tap_${round.roundId}'),
          onTap: onAction,
          borderRadius: BorderRadius.circular(AppRadii.large),
          splashFactory: NoSplash.splashFactory,
          overlayColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.pressed)
                ? Colors.transparent
                : null,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.md,
            ),
            child: _MobilePollCardContent(round: round, onAction: onAction),
          ),
        ),
      ),
    );
  }
}

class _DesktopPollCard extends StatelessWidget {
  const _DesktopPollCard({required this.round, required this.onAction});

  final VotingRoundView round;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0x00000000),
      child: Ink(
        key: ValueKey('voting_poll_card_${round.roundId}'),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: AppSpacing.sm,
        ),
        decoration: _desktopPollCardDecoration(context),
        child: _PollCardContent(
          round: round,
          onAction: onAction,
          titleGap: AppSpacing.sm,
          descriptionGap: AppSpacing.md,
          actionGap: AppSpacing.md,
        ),
      ),
    );
  }
}

class _MobilePollCardContent extends ConsumerWidget {
  const _MobilePollCardContent({required this.round, required this.onAction});

  final VotingRoundView round;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.colors;
    final title = round.title.isEmpty ? round.roundId : round.title;
    final description = _roundDescription(round.rawJson);
    final previewDescription = _mobileRoundDescription(description);
    final forumUri = votingRoundForumUriFromJson(round.rawJson);
    final state = _pollCardState(round);
    final dateLabel = _roundDateLabel(
      context.l10n,
      round.rawJson,
      state,
    )?.mobileText;
    final eligibility = state == _PollCardState.active
        ? ref.watch(votingPollEligibilityProvider(round.roundId))
        : null;
    final alreadyUsed =
        state == _PollCardState.active &&
        ref.watch(votingParticipationUnavailableProvider(round.roundId));
    final ineligible =
        eligibility != null &&
        !eligibility.isLoading &&
        !eligibility.hasError &&
        eligibility.value == VotingPollEligibility.ineligible;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (ineligible || alreadyUsed) ...[
          Text(
            alreadyUsed
                ? context.l10n.votingPollAlreadyUsed
                : context.l10n.votingPollNotEligible,
            key: ValueKey('voting_poll_ineligible_${round.roundId}'),
            style: AppTypography.labelLarge.copyWith(
              color: colors.text.destructive,
              fontWeight: FontWeight.w400,
              letterSpacing: -0.04,
            ),
          ),
          const SizedBox(height: 10),
        ],
        Text(
          title,
          style: AppTypography.bodyLarge.copyWith(
            color: colors.text.accent,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: AppSpacing.s),
        Text(
          previewDescription.isEmpty ? round.roundId : previewDescription,
          key: ValueKey('voting_poll_description_${round.roundId}'),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: AppTypography.bodyMedium.copyWith(color: colors.text.primary),
        ),
        if (forumUri != null) ...[
          const SizedBox(height: AppSpacing.s),
          Align(
            alignment: Alignment.centerRight,
            child: VotingForumLinkButton(
              uri: forumUri,
              mobilePollList: true,
              contentPadding: const EdgeInsets.only(left: AppSpacing.xs),
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.s),
        Container(
          height: 1.5,
          decoration: BoxDecoration(
            color: colors.border.subtle,
            borderRadius: BorderRadius.circular(AppRadii.medium),
          ),
        ),
        const SizedBox(height: AppSpacing.s),
        Row(
          children: [
            Expanded(
              child: _MobilePollStatus(state: state, dateLabel: dateLabel),
            ),
            const SizedBox(width: AppSpacing.xs),
            AppButton(
              key: ValueKey('voting_poll_action_${round.roundId}'),
              onPressed: onAction,
              variant: _actionButtonVariant(state),
              size: AppButtonSize.mediumLarge,
              trailing: const AppIcon(AppIcons.chevronForward),
              child: Text(
                ineligible || alreadyUsed
                    ? context.l10n.commonView
                    : _actionLabel(context.l10n, state),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _MobilePollStatus extends StatelessWidget {
  const _MobilePollStatus({required this.state, required this.dateLabel});

  final _PollCardState state;
  final String? dateLabel;

  @override
  Widget build(BuildContext context) {
    final voted = state == _PollCardState.voted;
    final displayedDate = dateLabel;
    final statusColor = voted
        ? context.colors.text.positiveStrong
        : state == _PollCardState.closed
        ? context.colors.text.primary
        : context.colors.text.accent;
    final status = Text(
      _statusLabel(context.l10n, state),
      style: AppTypography.labelLarge.copyWith(
        color: statusColor,
        letterSpacing: -0.04,
      ),
    );
    // The parent gives this footer all space left beside the action button.
    // Use intrinsic text widths on one line, then wrap instead of hiding dates.
    return Wrap(
      spacing: 7,
      runSpacing: AppSpacing.xxs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (voted)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppIcon(AppIcons.checkCircle, size: 20, color: statusColor),
              const SizedBox(width: 7),
              Flexible(child: status),
            ],
          )
        else
          status,
        if (displayedDate != null)
          Text(
            displayedDate,
            style: AppTypography.labelLarge.copyWith(
              color: context.colors.text.primary,
              fontWeight: FontWeight.w400,
              letterSpacing: -0.04,
            ),
          ),
      ],
    );
  }
}

BoxDecoration _desktopPollCardDecoration(BuildContext context) => BoxDecoration(
  color: context.colors.background.ground,
  borderRadius: BorderRadius.circular(AppRadii.medium),
  border: Border.all(color: context.colors.border.subtle),
  boxShadow: const [
    BoxShadow(
      color: Color(0x0A231F20),
      offset: Offset(0, 1),
      blurRadius: 1,
      spreadRadius: -0.5,
    ),
  ],
);

class _PollCardContent extends StatelessWidget {
  const _PollCardContent({
    required this.round,
    required this.onAction,
    required this.titleGap,
    required this.descriptionGap,
    required this.actionGap,
  });

  final VotingRoundView round;
  final VoidCallback onAction;
  final double titleGap;
  final double descriptionGap;
  final double actionGap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final title = round.title.isEmpty ? round.roundId : round.title;
    final description = _roundDescription(round.rawJson);
    final forumUri = votingRoundForumUriFromJson(round.rawJson);
    final state = _pollCardState(round);
    final dateLabel = _roundDateLabel(context.l10n, round.rawJson, state)?.text;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _StatusBadge(state: state),
            const Spacer(),
            if (dateLabel != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  dateLabel,
                  textAlign: TextAlign.right,
                  style: AppTypography.bodyMediumStrong.copyWith(
                    color: colors.text.secondary,
                    height: 20 / 14,
                    letterSpacing: 0,
                  ),
                ),
              ),
          ],
        ),
        SizedBox(height: titleGap),
        Text(
          title,
          style: AppTypography.headlineSmall.copyWith(
            color: colors.text.accent,
            fontWeight: FontWeight.w600,
            height: 24 / 16,
            letterSpacing: 0,
          ),
        ),
        SizedBox(height: descriptionGap),
        Text(
          description.isEmpty ? round.roundId : description,
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
          style: AppTypography.bodyMediumStrong.copyWith(
            color: colors.text.primary,
            height: 20 / 14,
            letterSpacing: 0,
          ),
        ),
        if (forumUri != null) ...[
          const SizedBox(height: AppSpacing.xs),
          Align(
            alignment: Alignment.centerRight,
            child: VotingForumLinkButton(uri: forumUri),
          ),
        ],
        SizedBox(height: actionGap),
        Align(
          alignment: Alignment.centerRight,
          child: AppButton(
            key: ValueKey('voting_poll_action_${round.roundId}'),
            onPressed: onAction,
            variant: _actionButtonVariant(state),
            size: AppButtonSize.medium,
            child: Text(_actionLabel(context.l10n, state)),
          ),
        ),
      ],
    );
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.state});

  final _PollCardState state;

  @override
  Widget build(BuildContext context) {
    final label = _statusLabel(context.l10n, state);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      decoration: BoxDecoration(
        color: _statusBackground(state),
        border: Border.all(color: _statusBorder(state)),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppIcon(_statusIcon(state), size: 14, color: _statusText(state)),
          const SizedBox(width: AppSpacing.xxs),
          Text(
            label,
            style: AppTypography.labelLarge.copyWith(
              color: _statusText(state),
              height: 20 / 14,
              letterSpacing: 0,
            ),
          ),
        ],
      ),
    );
  }
}

class _VotingMessage extends StatelessWidget {
  const _VotingMessage({
    required this.title,
    required this.message,
    this.details,
    this.actionLabel,
    this.onAction,
  });

  final String title;
  final String message;
  final String? details;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              textAlign: TextAlign.center,
              style: AppTypography.headlineSmall.copyWith(
                color: context.colors.text.accent,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              message,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                color: context.colors.text.secondary,
              ),
            ),
            ...untranslatedDetailsButton(details),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: AppSpacing.sm),
              AppButton(
                onPressed: onAction,
                variant: AppButtonVariant.primary,
                child: Text(actionLabel!),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

String _roundDescription(Map<String, dynamic> json) {
  for (final key in const ['description', 'body', 'summary']) {
    final value = json[key];
    if (value != null && value.toString().trim().isNotEmpty) {
      return value.toString().trim();
    }
  }
  return '';
}

String _mobileRoundDescription(String description) {
  final normalized = description
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .trim();
  if (normalized.isEmpty) return '';

  return normalized
      .split(RegExp(r'\n(?:[ \t]*\n)+'))
      .map((paragraph) => paragraph.replaceAll(RegExp(r'[ \t\n]+'), ' ').trim())
      .where((paragraph) => paragraph.isNotEmpty)
      .join('\n');
}

/// The date line of a round card. [mobileText] drops the "Closed" word for
/// finished rounds because the mobile status label already says it.
class _PollDateLabel {
  const _PollDateLabel(this.text, {String? mobileText})
    : mobileText = mobileText ?? text;

  final String text;
  final String mobileText;
}

_PollDateLabel? _roundDateLabel(
  AppLocalizations l10n,
  Map<String, dynamic> json,
  _PollCardState state,
) {
  final start = votingRoundStartDate(json);
  final end = votingRoundEndDate(json);
  if (end != null) {
    final date = formatMonthDay(end, l10n.localeName);
    return switch (state) {
      _PollCardState.inProgress ||
      _PollCardState.active ||
      _PollCardState.voted => _PollDateLabel(l10n.votingPollCloses(date)),
      _PollCardState.tallying || _PollCardState.closed => _PollDateLabel(
        l10n.votingPollClosed(date),
        mobileText: date,
      ),
    };
  }
  if (start != null) {
    return _PollDateLabel(
      l10n.votingPollStarts(formatMonthDay(start, l10n.localeName)),
    );
  }
  return null;
}

String _statusLabel(AppLocalizations l10n, _PollCardState state) {
  return switch (state) {
    _PollCardState.inProgress => l10n.commonInProgress,
    _PollCardState.active => l10n.votingStatusActive,
    _PollCardState.voted => l10n.votingStatusVoted,
    _PollCardState.tallying => l10n.votingStatusTallying,
    _PollCardState.closed => l10n.votingStatusClosed,
  };
}

String _statusIcon(_PollCardState state) {
  return switch (state) {
    _PollCardState.voted => AppIcons.check,
    _ => AppIcons.time,
  };
}

Color _statusBackground(_PollCardState state) {
  return switch (state) {
    _PollCardState.inProgress ||
    _PollCardState.active ||
    _PollCardState.voted => const Color(0xFFECFDF3),
    _PollCardState.tallying => const Color(0xFFFFFAEB),
    _PollCardState.closed => const Color(0xFFF4F4F0),
  };
}

Color _statusBorder(_PollCardState state) {
  return switch (state) {
    _PollCardState.inProgress ||
    _PollCardState.active ||
    _PollCardState.voted => const Color(0xFFABEFC6),
    _PollCardState.tallying => const Color(0xFFFEDF89),
    _PollCardState.closed => const Color(0xFFEBEBE6),
  };
}

Color _statusText(_PollCardState state) {
  return switch (state) {
    _PollCardState.inProgress ||
    _PollCardState.active ||
    _PollCardState.voted => const Color(0xFF067647),
    _PollCardState.tallying => const Color(0xFFB54708),
    _PollCardState.closed => const Color(0xFF716C5D),
  };
}

String _actionLabel(AppLocalizations l10n, _PollCardState state) {
  return switch (state) {
    _PollCardState.inProgress => l10n.commonResume,
    _PollCardState.active => l10n.navVote,
    _PollCardState.voted => l10n.votingActionReview,
    _PollCardState.tallying ||
    _PollCardState.closed => l10n.votingActionViewResults,
  };
}

AppButtonVariant _actionButtonVariant(_PollCardState state) {
  return switch (state) {
    _PollCardState.inProgress ||
    _PollCardState.active => AppButtonVariant.primary,
    _PollCardState.voted ||
    _PollCardState.tallying ||
    _PollCardState.closed => AppButtonVariant.secondary,
  };
}

enum _PollCardState { inProgress, active, voted, tallying, closed }

_PollCardState _pollCardState(VotingRoundView round) {
  return switch (votingPollListStatus(round.status)) {
    VotingPollListStatus.active =>
      round.inProgress
          ? _PollCardState.inProgress
          : round.voted
          ? _PollCardState.voted
          : _PollCardState.active,
    VotingPollListStatus.tallying => _PollCardState.tallying,
    VotingPollListStatus.closed => _PollCardState.closed,
  };
}

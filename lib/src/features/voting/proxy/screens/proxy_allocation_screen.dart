import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/l10n/l10n.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_icon.dart';
import '../../../../core/widgets/app_icon_hover_button.dart';
import '../../../../core/widgets/app_segmented_control.dart';
import '../../../../core/widgets/app_text_field.dart';
import '../../../../core/widgets/comma_to_dot_input_formatter.dart';
import '../../../../core/widgets/decimal_amount_input_formatter.dart';
import '../../voting_flow_models.dart';
import '../../voting_routes.dart';
import '../../widgets/voting_pane_scroll_area.dart';
import '../proxy_delegation_presentation.dart';
import '../proxy_delegation_providers.dart';
import '../proxy_delegation_models.dart';
import '../proxy_delegation_routes.dart';
import '../widgets/proxy_delegate_widgets.dart';

/// PD-5 editor: how much to delegate, split evenly between the chosen
/// delegates or set per delegate, previewed by the planner. Done returns to
/// the round's questions with the split.
class ProxyAllocationView extends ConsumerStatefulWidget {
  /// Creates the view for [roundId].
  const ProxyAllocationView({
    required this.roundId,
    required this.showDesktopToolbar,
    super.key,
  });

  /// Round being delegated.
  final String roundId;

  /// Whether the desktop toolbar and title show.
  final bool showDesktopToolbar;

  @override
  ConsumerState<ProxyAllocationView> createState() =>
      _ProxyAllocationViewState();
}

class _ProxyAllocationViewState extends ConsumerState<ProxyAllocationView> {
  final _controllers = <int, TextEditingController>{};

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  /// The amount field controller for [delegate], created on first use
  /// holding the delegate's current share of [eligible].
  TextEditingController _controllerFor(
    ProxyDraftDelegate delegate,
    BigInt eligible,
  ) => _controllers.putIfAbsent(
    delegate.entry.index,
    () => TextEditingController(
      text: switch (delegate.percentBps) {
        final bps? => formatProxyBallotsNumber(
          proxyBallotsOfBps(eligible, bps),
        ),
        null => '',
      },
    ),
  );

  /// Disposes controllers of removed rows after their fields unmount.
  void _dropStaleControllers(ProxyAllocationDraft draft) {
    final stale = [
      for (final index in _controllers.keys)
        if (!draft.contains(index)) index,
    ];
    if (stale.isEmpty) return;
    final controllers = [
      for (final index in stale) _controllers.remove(index)!,
    ];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final controller in controllers) {
        controller.dispose();
      }
    });
  }

  /// Switches between an even split and amounts per delegate. Switching to
  /// amounts fills each field with the delegate's current amount.
  void _setCustom(VotingSessionKey key, BigInt eligible, bool custom) {
    final notifier = ref.read(proxyAllocationDraftProvider(key).notifier);
    notifier.setCustom(custom);
    if (!custom) return;
    for (final delegate
        in ref.read(proxyAllocationDraftProvider(key)).delegates) {
      _controllerFor(delegate, eligible).text = formatProxyBallotsNumber(
        proxyBallotsOfBps(eligible, delegate.percentBps ?? 0),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final roundId = widget.roundId;
    final key = ref.watch(proxyActiveSessionKeyProvider(roundId));
    if (key == null) return const VotingPaneLoading();
    final draft = ref.watch(proxyAllocationDraftProvider(key));
    _dropStaleControllers(draft);
    final round = ref.watch(proxyRoundContextProvider(key));
    final preview = ref.watch(proxyAllocationPreviewProvider(key));
    final now = ref.watch(proxyClockProvider)();
    final closed =
        round.value != null &&
        proxyDelegationWindowAt(now: now, voteEnd: round.value!.voteEndTime) ==
            ProxyDelegationWindow.closed;
    final canUse =
        draft.issue == null &&
        preview.value != null &&
        !preview.hasError &&
        !closed;
    return VotingPaneLayout(
      showDesktopToolbar: widget.showDesktopToolbar,
      title: context.l10n.proxyAllocationTitle,
      // The split is part of the ballot: it goes back to the round's
      // questions, and the vote review confirms it.
      action: AppButton(
        key: const ValueKey('proxy_allocation_done'),
        onPressed: canUse ? () => context.go(votingPollRoute(roundId)) : null,
        expand: true,
        growWithContent: true,
        constrainContent: true,
        child: Text(context.l10n.commonDone),
      ),
      child: round.when(
        loading: () => const VotingPaneLoading(),
        error: (error, _) => ProxyNotice(
          message: proxyErrorCopy(context.l10n, error),
          tone: ProxyNoticeTone.error,
          actionLabel: context.l10n.commonTryAgain,
          onAction: () => ref.invalidate(proxyRoundContextProvider(key)),
        ),
        data: (round) => _content(context, key, round, draft, preview, now),
      ),
    );
  }

  /// The editor's body once [round] has loaded.
  Widget _content(
    BuildContext context,
    VotingSessionKey key,
    ProxyRoundContext round,
    ProxyAllocationDraft draft,
    AsyncValue<ProxyAllocationPreview?> preview,
    DateTime now,
  ) {
    final notifier = ref.read(proxyAllocationDraftProvider(key).notifier);
    final colors = context.colors;
    final l10n = context.l10n;
    final eligible = round.eligibleBallots;
    final planned = preview.value;
    final issue = draft.issue;
    // The planner's exact split once the current draft is previewed, since
    // it can award a tied remainder to a delegate; the floored bps until
    // then.
    final exact = preview.isLoading ? null : planned;
    final delegated = exact == null
        ? proxyBallotsOfBps(eligible, draft.assignedBps)
        : exact.delegations.fold(
            BigInt.zero,
            (sum, delegation) => sum + delegation.ballots,
          );
    final kept = exact?.keptBallots ?? eligible - delegated;
    final secondary = AppTypography.bodySmall.copyWith(
      color: colors.text.secondary,
    );
    const gap = SizedBox(height: AppSpacing.s);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ProxyBodyText(l10n.proxySplitQuestion, strong: true),
        gap,
        ProxyCard(
          key: const ValueKey('proxy_split_amount_card'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    formatProxyBallotsNumber(delegated),
                    key: const ValueKey('proxy_split_amount'),
                    style: AppTypography.headlineMedium.copyWith(
                      color: colors.text.accent,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xxs),
                  Expanded(
                    child: Text(
                      l10n.proxySplitOfTotal(formatProxyBallots(eligible)),
                      style: AppTypography.bodyMedium.copyWith(
                        color: colors.text.secondary,
                      ),
                    ),
                  ),
                  if (!draft.custom) ...[
                    _Preset(
                      key: const ValueKey('proxy_split_half'),
                      label: l10n.proxySplitHalfLabel,
                      onPressed: () =>
                          notifier.setDelegated(kProxyFullBps ~/ 2),
                    ),
                    const SizedBox(width: AppSpacing.xxs),
                    _Preset(
                      key: const ValueKey('proxy_split_all'),
                      label: l10n.proxySplitAllLabel,
                      onPressed: () => notifier.setDelegated(kProxyFullBps),
                    ),
                  ],
                ],
              ),
              if (!draft.custom)
                _AmountSlider(
                  eligible: eligible,
                  delegates: draft.delegates.length,
                  bps: draft.delegatedBps,
                  onChanged: notifier.setDelegated,
                ),
              const SizedBox(height: AppSpacing.xxs),
              Text(
                kept > BigInt.zero
                    ? l10n.proxySplitRestForYou(formatProxyBallots(kept))
                    : l10n.proxySplitAllToDelegates,
                key: const ValueKey('proxy_split_rest'),
                style: secondary,
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Row(
          children: [
            Expanded(
              child: Text(
                l10n.proxySplitBetween(draft.delegates.length),
                style: secondary,
              ),
            ),
            AppSegmentedControl<bool>(
              key: const ValueKey('proxy_split_mode'),
              height: 32,
              width: 200,
              selected: draft.custom,
              onChanged: (custom) => _setCustom(key, eligible, custom),
              segments: [
                AppSegment(
                  key: const ValueKey('proxy_split_mode_evenly'),
                  value: false,
                  label: l10n.proxySplitModeEvenly,
                ),
                AppSegment(
                  key: const ValueKey('proxy_split_mode_custom'),
                  value: true,
                  label: l10n.swapSlippageCustom,
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        ProxyDelegateGroup(
          rows: [
            for (final (position, delegate) in draft.delegates.indexed)
              _AllocationRow(
                delegate: delegate,
                custom: draft.custom,
                controller: _controllerFor(delegate, eligible),
                amount:
                    _plannedBallots(planned, delegate.entry.index) ??
                    proxyBallotsOfBps(eligible, delegate.percentBps ?? 0),
                onChanged: (text) {
                  final ballots = parseProxyZecBallots(text);
                  notifier.setPercent(
                    position,
                    ballots == null
                        ? null
                        : proxyBpsOfBallots(eligible, ballots),
                  );
                },
                onRemove: () => notifier.toggle(delegate.entry),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        Center(
          child: AppButton(
            key: const ValueKey('proxy_allocation_add_delegate'),
            onPressed: draft.isFull
                ? null
                : () {
                    if (context.canPop()) {
                      context.pop();
                    } else {
                      context.go(proxyDelegateDirectoryRoute(key.roundId));
                    }
                  },
            variant: AppButtonVariant.ghost,
            size: AppButtonSize.small,
            growWithContent: true,
            constrainContent: true,
            leading: const AppIcon(AppIcons.plus),
            child: Text(l10n.proxyAddAnotherDelegateLabel),
          ),
        ),
        // The review names the vote end; here only its passing shows.
        if (proxyDelegationWindowAt(now: now, voteEnd: round.voteEndTime) ==
            ProxyDelegationWindow.closed) ...[
          gap,
          ProxyDelegationTimingNotice(now: now, voteEnd: round.voteEndTime),
        ],
        if (issue != null) ...[
          gap,
          ProxyNotice(
            key: const ValueKey('proxy_allocation_issue'),
            message: proxyDraftIssueCopy(l10n, issue),
            tone: issue == ProxyDraftIssue.overAllocated
                ? ProxyNoticeTone.error
                : ProxyNoticeTone.info,
          ),
        ] else if (preview.hasError) ...[
          gap,
          ProxyNotice(
            key: const ValueKey('proxy_allocation_preview_error'),
            message: proxyErrorCopy(l10n, preview.error!),
            tone: ProxyNoticeTone.error,
            actionLabel: l10n.commonTryAgain,
            onAction: () => ref.invalidate(proxyAllocationPreviewProvider(key)),
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        Center(
          child: AppButton(
            key: const ValueKey('proxy_allocation_remove_delegation'),
            onPressed: () {
              notifier.clear();
              context.go(votingPollRoute(key.roundId));
            },
            variant: AppButtonVariant.ghost,
            size: AppButtonSize.small,
            child: Text(
              l10n.proxyDontDelegateLabel,
              style: TextStyle(color: colors.text.destructive),
            ),
          ),
        ),
      ],
    );
  }

  /// The planned ballots for delegate [index], if previewed.
  BigInt? _plannedBallots(ProxyAllocationPreview? preview, int index) {
    if (preview == null) return null;
    for (final delegation in preview.delegations) {
      if (delegation.delegateIndex == index) return delegation.ballots;
    }
    return null;
  }
}

/// A small preset button beside the amount, such as Half or All.
class _Preset extends StatelessWidget {
  const _Preset({required this.label, required this.onPressed, super.key});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => AppButton(
    onPressed: onPressed,
    variant: AppButtonVariant.secondary,
    size: AppButtonSize.small,
    child: Text(label),
  );
}

/// The slider for the amount to delegate, in whole ballots from one per
/// delegate up to all of [eligible].
class _AmountSlider extends StatelessWidget {
  const _AmountSlider({
    required this.eligible,
    required this.delegates,
    required this.bps,
    required this.onChanged,
  });

  final BigInt eligible;
  final int delegates;
  final int bps;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final max = eligible.toDouble();
    final min = delegates.toDouble().clamp(0, max).toDouble();
    final value = proxyBallotsOfBps(
      eligible,
      bps,
    ).toDouble().clamp(min, max).toDouble();
    return Semantics(
      label: context.l10n.proxySplitAmountLabel,
      child: SliderTheme(
        data: SliderThemeData(
          trackHeight: 4,
          activeTrackColor: colors.text.accent,
          inactiveTrackColor: colors.border.subtle,
          thumbColor: colors.text.accent,
          overlayShape: SliderComponentShape.noOverlay,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
          child: Material(
            type: MaterialType.transparency,
            child: Slider(
              key: const ValueKey('proxy_split_slider'),
              min: min,
              max: max <= min ? min + 1 : max,
              divisions: max > min && max - min <= 100000
                  ? (max - min).round()
                  : null,
              value: value,
              onChanged: max <= min
                  ? null
                  : (ballots) => onChanged(
                      proxyBpsOfBallots(eligible, BigInt.from(ballots.round())),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One delegate in the split: its identity, its amount (a field while the
/// user sets each amount), and a remove button.
class _AllocationRow extends StatelessWidget {
  const _AllocationRow({
    required this.delegate,
    required this.custom,
    required this.controller,
    required this.amount,
    required this.onChanged,
    required this.onRemove,
  });

  final ProxyDraftDelegate delegate;
  final bool custom;
  final TextEditingController controller;
  final BigInt amount;
  final ValueChanged<String> onChanged;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final entry = delegate.entry;
    return Padding(
      key: ValueKey('proxy_allocation_row_${entry.index}'),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.s,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ProxyDelegateSummary(
            entry: entry,
            identiconSize: 32,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (custom)
                  SizedBox(
                    width: 120,
                    child: AppTextField(
                      key: ValueKey('proxy_allocation_amount_${entry.index}'),
                      label: l10n.proxyAmountLabel(
                        entry.displayName ?? proxyListingName(entry),
                      ),
                      showLabel: false,
                      surface: AppTextFieldSurface.secondary,
                      controller: controller,
                      inlineSuffixText: 'ZEC', // l10n-ignore: currency ticker
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      inputFormatters: const <TextInputFormatter>[
                        CommaToDotInputFormatter(),
                        DecimalAmountInputFormatter(maxFractionDigits: 3),
                      ],
                      onChanged: onChanged,
                    ),
                  )
                else
                  Text(
                    formatProxyBallots(amount),
                    key: ValueKey('proxy_allocation_amount_${entry.index}'),
                    style: AppTypography.bodyMediumStrong.copyWith(
                      color: colors.text.accent,
                    ),
                  ),
                const SizedBox(width: AppSpacing.xxs),
                AppIconHoverButton(
                  key: ValueKey('proxy_allocation_remove_${entry.index}'),
                  icon: AppIcons.cross,
                  semanticLabel: l10n.commonRemove,
                  size: 28,
                  onTap: onRemove,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/bonsai_regtest.dart';
import '../../../core/feedback/app_haptics.dart';
import '../../../core/formatting/sync_status_label.dart';
import '../../../core/formatting/zec_amount.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/sync.dart' show TransparentBalanceAuthority;
import 'quantum_safe_conversion_actions.dart';
import '../../quantum_safe/quantum_safe_move_in.dart'
    show kQuantumSafeStorageRoute;

/// Whether Home shows the Quantum-Safe row: Bonsai Regtest with an active
/// software account.
bool homeShowsQuantumSafe(WidgetRef ref) {
  final account = ref.watch(accountProvider).value?.activeAccount;
  return ref.watch(bonsaiRegtestConfiguredProvider) &&
      account != null &&
      !account.isHardware;
}

/// The active account's Quantum-Safe total when Home shows it and an
/// account-scoped read exists. Null when unknown, never zero.
BigInt? homeQuantumSafeTotal(WidgetRef ref) {
  if (!homeShowsQuantumSafe(ref)) return null;
  final account = ref.watch(accountProvider).value?.activeAccountUuid;
  final sync = ref.watch(syncProvider).value;
  return sync != null &&
          sync.accountUuid == account &&
          sync.hasQuantumSafeBalanceData
      ? sync.quantumSafeTotalBalance
      : null;
}

/// Available Quantum-Safe funds, known only once sync establishes the
/// current tip; null otherwise. [total] comes from [homeQuantumSafeTotal].
BigInt? homeQuantumSafeAvailable(WidgetRef ref, BigInt? total) {
  final sync = ref.watch(syncProvider).value;
  final current =
      total != null &&
      sync!.isSyncedToTip &&
      !sync.isSyncing &&
      sync.failure == null;
  return current ? sync.quantumSafeBalance : null;
}

/// Confirmed Quantum-Safe holdings not currently spendable; null when unknown.
BigInt? homeQuantumSafeUnspendable(BigInt? total, BigInt? available) =>
    available == null
    ? null
    : (total! > available ? total - available : BigInt.zero);

/// A pool amount in a breakdown row: `—` when unknown, masked in privacy mode.
String homeBreakdownAmount(BigInt? value, {required bool privacyModeEnabled}) =>
    value == null
    ? '—'
    : hideAmountIfPrivacyMode(
        ZecAmount.fromZatoshi(
          value,
        ).compactBalancePretty(denomStyle: ZecDenomStyle.upper).toString(),
        privacyModeEnabled: privacyModeEnabled,
      );

const _breakdownMotion = Duration(milliseconds: 240);

/// The "Breakdown" toggle under the Home total, revealing one row per pool
/// inside the dark card. Collapsed on every visit.
class HomeBalanceBreakdown extends StatefulWidget {
  const HomeBalanceBreakdown({required this.rows, super.key});

  final List<Widget> rows;

  @override
  State<HomeBalanceBreakdown> createState() => _HomeBalanceBreakdownState();
}

class _HomeBalanceBreakdownState extends State<HomeBalanceBreakdown> {
  bool _expanded = false;

  void _toggle() {
    unawaited(AppHaptics.selection());
    setState(() => _expanded = !_expanded);
  }

  @override
  Widget build(BuildContext context) {
    final cardText = context.colors.text.homeCard;
    final label = context.l10n.homeBalanceBreakdown;
    final rows = _expanded
        ? Column(
            key: const ValueKey('home_balance_breakdown_rows'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(height: 1, color: cardText.withValues(alpha: 0.12)),
              const SizedBox(height: AppSpacing.xs),
              ...widget.rows,
              const SizedBox(height: AppSpacing.xs),
            ],
          )
        : const SizedBox(width: double.infinity);
    final toggleColor = cardText.withValues(alpha: 0.8);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Reduce Motion skips AnimatedSize: at zero duration it re-dirties
        // its own layout.
        if (MediaQuery.disableAnimationsOf(context))
          rows
        else
          AnimatedSize(
            duration: _breakdownMotion,
            curve: const Cubic(0.77, 0, 0.175, 1),
            alignment: Alignment.topCenter,
            child: rows,
          ),
        // The toggle closes the card: "Expand" pointing down, "Collapse" up.
        Semantics(
          button: true,
          expanded: _expanded,
          label: label,
          excludeSemantics: true,
          onTap: _toggle,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              key: const ValueKey('home_balance_breakdown_toggle'),
              behavior: HitTestBehavior.opaque,
              onTap: _toggle,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      _expanded
                          ? context.l10n.homeBalanceCollapse
                          : context.l10n.homeBalanceExpand,
                      style: AppTypography.labelLarge.copyWith(
                        color: toggleColor,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xxs),
                    RotatedBox(
                      quarterTurns: _expanded ? 3 : 1,
                      child: AppIcon(
                        AppIcons.chevronForward,
                        size: 16,
                        color: toggleColor,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// One pool in the breakdown: icon, label over its private/public qualifier,
/// the amount on the right, then optional detail lines and an action.
class HomeBalanceBreakdownRow extends StatelessWidget {
  const HomeBalanceBreakdownRow({
    required this.icon,
    required this.label,
    required this.qualifier,
    required this.value,
    this.details = const [],
    this.action,
    super.key,
  });

  final String icon;
  final String label;
  final String qualifier;

  /// The amount, already formatted and masked.
  final Widget value;
  final List<String> details;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final cardText = context.colors.text.homeCard;
    final secondary = AppTypography.bodyMedium.copyWith(
      color: cardText.withValues(alpha: 0.64),
    );
    const indent = 20.0 + AppSpacing.xs;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AppIcon(icon, size: 20, color: cardText),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: AppTypography.labelLarge.copyWith(color: cardText),
                    ),
                    Text(qualifier, style: secondary),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Flexible(
                child: Align(
                  alignment: AlignmentDirectional.topEnd,
                  child: DefaultTextStyle.merge(
                    textAlign: TextAlign.end,
                    style: withTabularFigures(
                      AppTypography.labelLarge,
                    ).copyWith(color: cardText),
                    child: value,
                  ),
                ),
              ),
            ],
          ),
          for (final detail in details)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: indent),
              child: Text(detail, style: secondary),
            ),
          if (action != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: indent),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: action,
              ),
            ),
        ],
      ),
    );
  }
}

/// The Quantum-Safe breakdown row, or nothing when Home does not show it.
/// Its holdings are public; available funds show only at the current tip.
class HomeQuantumSafeBreakdownRow extends ConsumerWidget {
  const HomeQuantumSafeBreakdownRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!homeShowsQuantumSafe(ref)) return const SizedBox.shrink();
    final total = homeQuantumSafeTotal(ref);
    final available = homeQuantumSafeAvailable(ref, total);
    final hidden = ref.watch(privacyModeProvider);
    String amount(BigInt? value) =>
        homeBreakdownAmount(value, privacyModeEnabled: hidden);
    final l10n = context.l10n;
    final account = ref.watch(accountProvider).value?.activeAccountUuid;
    final sync = ref.watch(syncProvider).value;
    final ready =
        sync != null &&
        sync.accountUuid == account &&
        sync.isSyncedToTip &&
        !sync.isSyncing &&
        sync.failure == null;
    return HomeBalanceBreakdownRow(
      key: const ValueKey('home_quantum_safe_row'),
      icon: AppIcons.transparentBalance,
      label: l10n.poolQuantumSafe,
      qualifier: l10n.homeBalancePublic,
      value: Text(
        amount(total),
        key: const ValueKey('home_quantum_safe_total'),
      ),
      details: [
        available != null
            ? l10n.homeQuantumSafeAvailable(amount(available))
            : l10n.homeQuantumSafeChecking,
        l10n.homeQuantumSafeUnspendable(
          amount(homeQuantumSafeUnspendable(total, available)),
        ),
      ],
      // The card is dark in both themes; the dark palette keeps the ghost
      // button's label readable on it.
      action: AppTheme(
        data: AppThemeData.dark,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            AppButton(
              key: const ValueKey('home_quantum_safe_open_storage'),
              variant: AppButtonVariant.ghost,
              size: AppButtonSize.medium,
              growWithContent: true,
              constrainContent: true,
              onPressed: () {
                unawaited(AppHaptics.action());
                unawaited(context.push(kQuantumSafeStorageRoute));
              },
              child: Text(l10n.homeOpenStorage),
            ),
            const SizedBox(height: AppSpacing.xxs),
            // Same-account conversions between the three pools.
            QuantumSafeConversionActions(
              quantumSafeEnabled: available != null && available > BigInt.zero,
              ironwoodEnabled: ready && sync.ironwoodBalance > BigInt.zero,
              transparentEnabled:
                  ready &&
                  sync.transparentAuthority ==
                      TransparentBalanceAuthority.current &&
                  sync.transparentBalance > BigInt.zero,
            ),
          ],
        ),
      ),
    );
  }
}

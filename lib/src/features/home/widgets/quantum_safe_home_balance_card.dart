import 'quantum_safe_conversion_actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/bonsai_regtest.dart';
import '../../../core/formatting/zec_amount.dart';
import '../../../core/formatting/sync_status_label.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/mobile/mobile_surface_card.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/sync.dart' show TransparentBalanceAuthority;
import '../../ledger/ledger_bonsai.dart';
import '../../receive/widgets/bonsai_receive_button.dart';

/// A separate balance surface. Never feeds the Shielded hero or its fiat value.
class QuantumSafeHomeBalanceCard extends ConsumerStatefulWidget {
  const QuantumSafeHomeBalanceCard({super.key});

  @override
  ConsumerState<QuantumSafeHomeBalanceCard> createState() =>
      _QuantumSafeHomeBalanceCardState();
}

class _QuantumSafeHomeBalanceCardState
    extends ConsumerState<QuantumSafeHomeBalanceCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final account = ref.watch(accountProvider).value?.activeAccount;
    if (!ref.watch(bonsaiRegtestConfiguredProvider) ||
        account == null ||
        !quantumSafeAccountSupported(
          account,
          ref.watch(ledgerBonsaiEnabledProvider),
        )) {
      return const SizedBox.shrink();
    }
    final sync = ref.watch(syncProvider).value;
    final known =
        sync?.accountUuid == account.uuid &&
        (sync?.hasQuantumSafeBalanceData ?? false);
    final current =
        known && sync!.isSyncedToTip && !sync.isSyncing && sync.failure == null;
    final hidden = ref.watch(privacyModeProvider);
    final total = known ? sync!.quantumSafeTotalBalance : null;
    final available = current ? sync.quantumSafeBalance : null;
    String amount(BigInt? value) => value == null
        ? '—'
        : hideAmountIfPrivacyMode(
            ZecAmount.fromZatoshi(
              value,
            ).compactBalancePretty(denomStyle: ZecDenomStyle.upper).toString(),
            privacyModeEnabled: hidden,
          );
    final colors = context.colors;
    final l10n = context.l10n;
    final mobile = kAppFormFactor == AppFormFactor.mobile;
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: AppSpacing.s,
          runSpacing: AppSpacing.xs,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppIcon(
                  AppIcons.transparentBalance,
                  size: AppIconSize.medium,
                  color: colors.icon.muted,
                ),
                const SizedBox(width: AppSpacing.xs),
                Text(
                  l10n.poolQuantumSafe,
                  style: AppTypography.labelLarge.copyWith(
                    color: colors.text.secondary,
                  ),
                ),
              ],
            ),
            Text(
              amount(total),
              key: const ValueKey('home_quantum_safe_total'),
              style: withTabularFigures(
                AppTypography.headlineSmall,
              ).copyWith(color: colors.text.accent),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          l10n.homeQuantumSafePublic,
          style: AppTypography.bodyMedium.copyWith(
            color: colors.text.secondary,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          current
              ? l10n.homeQuantumSafeAvailable(amount(available))
              : l10n.homeQuantumSafeChecking,
          key: const ValueKey('home_quantum_safe_available'),
          style: AppTypography.bodyMedium.copyWith(
            color: colors.text.secondary,
          ),
        ),
        Wrap(
          spacing: AppSpacing.xs,
          runSpacing: AppSpacing.xxs,
          children: [
            AppButton(
              key: const ValueKey('home_quantum_safe_details'),
              variant: AppButtonVariant.ghost,
              size: AppButtonSize.medium,
              growWithContent: true,
              onPressed: () => setState(() => _expanded = !_expanded),
              child: Text(
                _expanded
                    ? l10n.homeQuantumSafeHideDetails
                    : l10n.homeQuantumSafeDetails,
              ),
            ),
            BonsaiReceiveButton(compact: true),
          ],
        ),
        // A Ledger signs only Quantum-Safe coins, so it can't convert pools.
        if (!account.isLedger)
          QuantumSafeConversionActions(
            quantumSafeEnabled:
                current && available != null && available > BigInt.zero,
            ironwoodEnabled:
                sync?.accountUuid == account.uuid &&
                sync!.isSyncedToTip &&
                !sync.isSyncing &&
                sync.failure == null &&
                sync.ironwoodBalance > BigInt.zero,
            transparentEnabled:
                sync?.accountUuid == account.uuid &&
                sync!.isSyncedToTip &&
                !sync.isSyncing &&
                sync.failure == null &&
                sync.transparentAuthority ==
                    TransparentBalanceAuthority.current &&
                sync.transparentBalance > BigInt.zero,
          ),
        if (_expanded) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            l10n.homeQuantumSafeUnspendable(
              amount(
                total != null && available != null
                    ? (total > available ? total - available : BigInt.zero)
                    : null,
              ),
            ),
            style: AppTypography.bodyMedium.copyWith(
              color: colors.text.secondary,
            ),
          ),
        ],
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s),
      child: mobile
          ? MobileSurfaceCard(
              key: const ValueKey('home_quantum_safe_card'),
              cornerRadius: AppRadii.large,
              child: content,
            )
          : Container(
              key: const ValueKey('home_quantum_safe_card'),
              padding: const EdgeInsets.all(AppSpacing.sm),
              decoration: BoxDecoration(
                color: colors.background.ground,
                borderRadius: BorderRadius.circular(AppRadii.large),
              ),
              child: content,
            ),
    );
  }
}

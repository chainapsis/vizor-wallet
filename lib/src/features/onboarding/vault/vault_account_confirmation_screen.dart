import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../core/widgets/mobile/mobile_section.dart';
import '../../../core/widgets/mobile/mobile_surface_card.dart';
import '../../../core/widgets/pool_badge.dart';
import '../../../providers/receive_address_provider.dart';
import '../../../core/widgets/vault_app_icon.dart';
import '../import/desktop_import_navigation.dart';
import '../mobile/mobile_onboarding_progress.dart';
import '../mobile/mobile_onboarding_progress_scope.dart';
import '../mobile/mobile_onboarding_scaffold.dart';
import '../shared/onboarding_chrome.dart';
import '../shared/onboarding_flow_args.dart';
import 'vault_account_scan_controller.dart';
import 'vault_desktop_widgets.dart';
import 'vault_account_scan_screen.dart';
import 'vault_new_keys_provider.dart';

/// The vault whose account QR was scanned, and what connecting it allows. For an
/// existing account, confirm the keys to update from the QR.
class VaultAccountConfirmationScreen extends ConsumerStatefulWidget {
  const VaultAccountConfirmationScreen({required this.args, super.key});

  final VaultBirthdayArgs args;

  @override
  ConsumerState<VaultAccountConfirmationScreen> createState() =>
      _VaultAccountConfirmationScreenState();
}

class _VaultAccountConfirmationScreenState
    extends ConsumerState<VaultAccountConfirmationScreen> {
  bool _adding = false;
  String? _error;

  VaultBirthdayArgs get args => widget.args;

  void _continue(BuildContext context) {
    if (args.addQuantumSafeTo != null) {
      unawaited(_addQuantumSafe());
    } else if (kAppFormFactor == AppFormFactor.mobile) {
      context.pushOnboarding('/onboarding/vault/birthday', extra: args);
    } else {
      context.go(
        desktopImportLocation(context, '/onboarding/vault/birthday'),
        extra: args,
      );
    }
  }

  Future<void> _addQuantumSafe() async {
    if (_adding) return;
    final l10n = context.l10n;
    setState(() {
      _adding = true;
      _error = null;
    });
    try {
      final account = await ref.read(vaultQuantumSafeKeysAddProvider)(
        args.draft,
        args.addQuantumSafeTo!,
      );
      await ref.read(vaultExistingAccountOpenProvider)(account);
      if (!mounted) return;
      ref.invalidate(vaultShieldedKeysMissingProvider(account));
      if (args.fromHome) {
        ref.invalidate(bonsaiReceiveAddressProvider(account));
        context.go('/home');
        return;
      }
      if (args.shieldedOnly) {
        context.go('/receive');
        return;
      }
      // A Receive page left open under the scan still holds the old answer.
      ref.invalidate(bonsaiReceiveAddressProvider(account));
      showAppToast(context, l10n.vaultQuantumSafeAdded);
      context.go(kQuantumSafeReceiveLocation);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _adding = false;
        _error = error == 'vault_keys_differ'
            ? l10n.vaultQuantumSafeKeysDiffer
            : l10n.vaultCouldNotConnectThisAccountTryAgain;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    final l10n = context.l10n;
    final adding = args.addQuantumSafeTo != null;
    final available = ref.watch(vaultQuantumSafeAvailableProvider);
    final quantumSafe = !args.shieldedOnly && args.draft.quantumSafeKeys > 0;
    final updatingShielded = adding && (args.shieldedOnly || args.fromHome);
    final addingPublic = adding && quantumSafe;
    final (title, actionLabel, hint) = switch ((
      updatingShielded,
      addingPublic,
    )) {
      (true, _) => (
        l10n.vaultUpdateKeysTitle,
        l10n.vaultUpdateKeysAction,
        l10n.vaultUpdateKeysHint,
      ),
      (_, true) => (
        l10n.vaultAddQuantumSafe,
        l10n.vaultAddQuantumSafe,
        l10n.vaultAddQuantumSafeHint,
      ),
      _ => (
        l10n.vaultFoundTitle,
        l10n.commonContinue,
        adding || quantumSafe ? null : l10n.vaultQuantumSafeLaterHint,
      ),
    };
    final cards = [
      _VaultCard(args.draft),
      if (adding || available) ...[
        const SizedBox(height: AppSpacing.md),
        _Connected(
          adding: adding,
          quantumSafe: quantumSafe,
          updatingShielded: updatingShielded,
          hint: hint,
        ),
      ],
      if (!adding) ...[
        const SizedBox(height: AppSpacing.sm),
        MobileSurfaceCard(
          cornerRadius: AppRadii.large,
          padding: const EdgeInsets.all(AppSpacing.sm + AppSpacing.xxs),
          child: Column(
            children: [
              _Fact(
                icon: AppIcons.eye,
                title: l10n.vaultFoundSeeTitle,
                body: l10n.vaultFoundSeeBody,
              ),
              const SizedBox(height: AppSpacing.sm + AppSpacing.xxs),
              _Fact(
                icon: AppIcons.lock,
                title: l10n.vaultFoundSendTitle,
                body: l10n.vaultFoundSendBody,
              ),
            ],
          ),
        ),
      ],
      if (_error != null) ...[
        const SizedBox(height: AppSpacing.sm),
        Text(
          _error!,
          key: const ValueKey('vault_account_confirmation_error'),
          textAlign: TextAlign.center,
          style: AppTypography.bodyMediumStrong.copyWith(
            color: context.colors.text.destructive,
          ),
        ),
      ],
    ];
    final action = AppButton(
      key: const ValueKey('vault_account_confirmation_continue'),
      expand: mobile,
      minWidth: mobile ? null : 196,
      onPressed: _adding ? null : () => _continue(context),
      trailing: mobile && !adding
          ? const AppIcon(AppIcons.chevronForward)
          : null,
      child: Text(actionLabel),
    );
    if (mobile) {
      return MobileOnboardingStepScaffold(
        progress: MobileOnboardingProgressScope.of(
          context,
        ).at(OnboardingFlow.vault, OnboardingStage.accountSelection).value,
        title: title,
        // The small title of the Customise Account step.
        titleStyle: MediaQuery.textScalerOf(context).scale(1) > 1.3
            ? AppTypography.headlineSmall
            : null,
        onBack: () => Navigator.of(context).maybePop(),
        bottomArea: action,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: AppSpacing.xs),
            ...cards,
          ],
        ),
      );
    }
    return OnboardingPaneChrome(
      overlay: const VaultDesktopBrandOverlay(),
      backTarget: OnboardingBackTarget.route(
        label: l10n.vaultScanAccountQR,
        routePath: args.fromHome
            ? kVaultHomeScanLocation
            : adding
            ? kVaultQuantumSafeScanLocation
            : desktopImportLocation(context, '/onboarding/vault/scan'),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                VaultDesktopHeading(title: title),
                const SizedBox(height: AppSpacing.md),
                ...cards,
                const SizedBox(height: AppSpacing.md),
                Center(child: action),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// What the QR connects, or adds to an account Vizor has: shielded funds and,
/// when the Vault shared its keys, Quantum-Safe.
class _Connected extends StatelessWidget {
  const _Connected({
    required this.adding,
    required this.quantumSafe,
    required this.updatingShielded,
    required this.hint,
  });

  final bool adding;
  final bool quantumSafe;
  final bool updatingShielded;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    Widget pool({required bool quantumSafe}) => MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: PoolBadge(
                      emphasized: true,
                      isShielded: !quantumSafe,
                      isQuantumSafe: quantumSafe,
                      label: updatingShielded && !quantumSafe
                          ? l10n.vaultShieldedKeysLabel
                          : quantumSafe
                          ? l10n.vaultQuantumSafeLabel
                          : null,
                      maxLines: null,
                    ),
                  ),
                ),
                AppIcon(
                  AppIcons.check,
                  size: 20,
                  color: updatingShielded
                      ? colors.icon.success
                      : colors.icon.accent,
                ),
              ],
            ),
            if (quantumSafe) ...[
              const SizedBox(height: AppSpacing.xxs),
              Text(
                l10n.vaultQuantumSafePublic,
                style: AppTypography.bodyMedium.copyWith(
                  color: colors.text.secondary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
    return Column(
      key: const ValueKey('vault_account_confirmation_connected'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MobileSection(
          title: updatingShielded
              ? l10n.vaultUpdatingSection
              : adding
              ? l10n.vaultAddingSection
              : l10n.vaultConnectedSection,
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm + AppSpacing.xxs,
            vertical: AppSpacing.xs,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!adding || !quantumSafe || updatingShielded)
                pool(quantumSafe: false),
              if (quantumSafe) pool(quantumSafe: true),
            ],
          ),
        ),
        if (hint != null) ...[
          const SizedBox(height: AppSpacing.s),
          Text(
            hint!,
            style: AppTypography.bodyMedium.copyWith(
              color: colors.text.secondary,
            ),
          ),
        ],
      ],
    );
  }
}

/// The vault, on the same card as the account in the Customise Account step.
class _VaultCard extends StatelessWidget {
  const _VaultCard(this.draft);

  final VaultAccountDraft draft;

  @override
  Widget build(BuildContext context) {
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    const product = 'Vizor Vault'; // l10n-ignore: product name
    final colors = context.colors;
    final ink = colors.text.homeCard;
    final detailStyle = AppTypography.labelLarge.copyWith(
      color: ink.withValues(alpha: 0.6),
      fontWeight: FontWeight.w400,
    );
    final name = draft.displayName?.trim() ?? '';
    return MergeSemantics(
      child: Container(
        key: const ValueKey('vault_account_confirmation_card'),
        constraints: const BoxConstraints(minHeight: mobile ? 123 : 140),
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: colors.background.homeCard,
          borderRadius: BorderRadius.circular(mobile ? 28 : AppRadii.large),
        ),
        child: Row(
          children: [
            const VaultAppIcon(size: 72),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (name.isNotEmpty) ...[
                    Text(product, style: detailStyle),
                    const SizedBox(height: 2),
                  ],
                  Text(
                    name.isEmpty ? product : name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.headlineSmall.copyWith(color: ink),
                  ),
                  if (draft.walletNetwork == 'test') ...[
                    const SizedBox(height: AppSpacing.xs),
                    Text(context.l10n.vaultZcashTestnet, style: detailStyle),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact({required this.icon, required this.title, required this.body});

  final String icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final titleStyle = AppTypography.bodyMediumStrong.copyWith(
      color: colors.text.accent,
    );
    final titleLine =
        MediaQuery.textScalerOf(context).scale(titleStyle.fontSize!) *
        titleStyle.height!;
    return MergeSemantics(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Centers the icon on the title's first line at any text size.
          SizedBox(
            width: 24,
            height: titleLine,
            child: Center(
              child: AppIcon(icon, size: 20, color: colors.icon.accent),
            ),
          ),
          const SizedBox(width: AppSpacing.s),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: titleStyle),
                const SizedBox(height: 2),
                Text(
                  body,
                  style: AppTypography.bodyMedium.copyWith(
                    color: colors.text.secondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

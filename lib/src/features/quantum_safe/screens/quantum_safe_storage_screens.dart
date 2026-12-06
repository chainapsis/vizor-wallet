/// Quantum-Safe storage (Bonsai Regtest, Option A): the storage page, its
/// "How it works" page and the move-in Overview and "Before you move" steps.
/// Review, authentication and the result are the Send flow's screens.
///
/// Chrome follows the Explorer settings sub-page on each form factor
/// (`settings_explorer_screen.dart`, `mobile_explorer_screen.dart`); content
/// uses the shared mobile surfaces and rows on both.
library;

import 'dart:async';

import 'package:flutter/material.dart' show Scaffold;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/network_config.dart';
import '../../../core/feedback/app_haptics.dart';
import '../../../core/formatting/address_display.dart';
import '../../../core/formatting/sync_status_label.dart';
import '../../../core/formatting/zec_amount.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_desktop_shell.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/layout/app_main_sidebar.dart';
import '../../../core/layout/app_pane_scroll_scaffold.dart';
import '../../../core/layout/mobile/mobile_sticky_bottom_action.dart';
import '../../../core/layout/mobile/mobile_top_nav.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/mobile/mobile_list_row.dart';
import '../../../core/widgets/mobile/mobile_radio_card.dart';
import '../../../core/widgets/mobile/mobile_section.dart';
import '../../../core/widgets/mobile/mobile_serif_amount.dart';
import '../../../core/widgets/mobile/mobile_surface_card.dart';
import '../../../core/widgets/pool_badge.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../home/widgets/home_balance_breakdown.dart';
import '../../receive/widgets/bonsai_receive_button.dart';
import '../quantum_safe_move_in.dart';

const _mobile = kAppFormFactor == AppFormFactor.mobile;

/// Settings › Quantum-Safe storage.
class QuantumSafeStorageScreen extends ConsumerWidget {
  const QuantumSafeStorageScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    if (!homeShowsQuantumSafe(ref)) return const _UnavailablePage();
    final total = homeQuantumSafeTotal(ref);
    final available = homeQuantumSafeAvailable(ref, total);
    final hidden = ref.watch(privacyModeProvider);
    String amount(BigInt? value) =>
        homeBreakdownAmount(value, privacyModeEnabled: hidden);
    final empty = total == BigInt.zero;
    final account = ref.watch(accountProvider).value?.activeAccountUuid;
    void moveIn() {
      unawaited(AppHaptics.action());
      unawaited(context.push(kQuantumSafeMoveInRoute));
    }

    return _QuantumSafePage(
      title: l10n.quantumSafeStorageTitle,
      children: [
        if (!empty) ...[
          _Hero(
            key: const ValueKey('quantum_safe_storage_total'),
            amount: total,
            caption: l10n.quantumSafeStorageInStorage,
          ),
          const SizedBox(height: AppSpacing.xs),
          _Note(
            available != null
                ? l10n.homeQuantumSafeAvailable(amount(available))
                : l10n.homeQuantumSafeChecking,
            center: true,
          ),
          _Note(
            l10n.homeQuantumSafeUnspendable(
              amount(homeQuantumSafeUnspendable(total, available)),
            ),
            center: true,
          ),
          const SizedBox(height: AppSpacing.lg),
        ],
        _Note(l10n.quantumSafeStorageIntro),
        const SizedBox(height: AppSpacing.xs),
        _Note(l10n.quantumSafeStorageSpendNote),
        const SizedBox(height: AppSpacing.lg),
        if (empty) ...[
          AppButton(
            key: const ValueKey('quantum_safe_storage_move_in_button'),
            expand: true,
            onPressed: moveIn,
            child: Text(l10n.quantumSafeStorageMoveIn),
          ),
          const SizedBox(height: AppSpacing.lg),
        ],
        MobileSurfaceCard(
          cornerRadius: AppRadii.large,
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: AppSpacing.xs,
          ),
          child: MobileSectionRows(
            rows: [
              if (!empty)
                MobileListRow(
                  key: const ValueKey('quantum_safe_storage_move_in_row'),
                  leading: const _RowIcon(AppIcons.arrowDownCircle),
                  label: l10n.quantumSafeStorageMoveIn,
                  textStyle: AppTypography.labelLarge,
                  showChevron: true,
                  onTap: moveIn,
                ),
              MobileListRow(
                key: const ValueKey('quantum_safe_storage_move_out_row'),
                leading: const _RowIcon(AppIcons.arrowUpward, enabled: false),
                label: l10n.quantumSafeStorageMoveOut,
                // A trailing label rather than a value: the row label wraps
                // instead of truncating "Not supported yet" on phones.
                trailing: Text(
                  l10n.quantumSafeStorageNotSupported,
                  style: AppTypography.labelLarge.copyWith(
                    color: context.colors.text.disabled,
                  ),
                ),
                textStyle: AppTypography.labelLarge,
                enabled: false,
              ),
              MobileListRow(
                key: const ValueKey('quantum_safe_storage_address_row'),
                leading: const _RowIcon(AppIcons.qr),
                label: l10n.quantumSafeStorageShowAddress,
                value: l10n.quantumSafeStorageAdvanced,
                textStyle: AppTypography.labelLarge,
                showChevron: true,
                onTap: account == null
                    ? null
                    : () => showBonsaiReceiveDialog(context, ref, account),
              ),
              MobileListRow(
                key: const ValueKey('quantum_safe_storage_how_row'),
                leading: const _RowIcon(AppIcons.help),
                label: l10n.quantumSafeStorageHowItWorks,
                textStyle: AppTypography.labelLarge,
                showChevron: true,
                onTap: () =>
                    unawaited(context.push(kQuantumSafeHowItWorksRoute)),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Storage › How it works.
class QuantumSafeHowItWorksScreen extends StatelessWidget {
  const QuantumSafeHowItWorksScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return _QuantumSafePage(
      title: l10n.quantumSafeStorageHowItWorks,
      children: [
        _Note(l10n.quantumSafeHowItWorksKeys),
        const SizedBox(height: AppSpacing.sm),
        _Note(l10n.quantumSafeHowItWorksPublic),
        const SizedBox(height: AppSpacing.sm),
        _Note(l10n.quantumSafeHowItWorksLimits),
      ],
    );
  }
}

/// Move-in Overview: what moves (confirmed transparent funds), what doesn't
/// (shielded), and where it goes.
class QuantumSafeMoveInScreen extends ConsumerStatefulWidget {
  const QuantumSafeMoveInScreen({super.key});

  @override
  ConsumerState<QuantumSafeMoveInScreen> createState() =>
      _QuantumSafeMoveInScreenState();
}

class _QuantumSafeMoveInScreenState
    extends ConsumerState<QuantumSafeMoveInScreen> {
  String? _loadKey;
  QuantumSafeMoveIn? _move;
  Object? _error;

  void _load(String key, String account) {
    _loadKey = key;
    _move = null;
    _error = null;
    final loader = ref.read(quantumSafeMoveInLoaderProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || _loadKey != key) return;
      try {
        final move = await loader(ref, account);
        if (mounted && _loadKey == key) setState(() => _move = move);
      } catch (error) {
        if (mounted && _loadKey == key) setState(() => _error = error);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (!homeShowsQuantumSafe(ref)) return const _UnavailablePage();
    final account = ref.watch(accountProvider).value?.activeAccountUuid;
    final sync = ref.watch(syncProvider).value;
    final ready =
        account != null &&
        sync != null &&
        sync.accountUuid == account &&
        sync.isSyncedToTip;
    final transparent = ready ? sync.transparentBalance : null;
    final confirming = ready ? sync.transparentPendingBalance : BigInt.zero;
    final shielded = ready ? sync.displayShieldedBalance : null;
    final hidden = ref.watch(privacyModeProvider);
    String amount(BigInt? value) =>
        homeBreakdownAmount(value, privacyModeEnabled: hidden);

    final movable = transparent != null && transparent > BigInt.zero;
    if (movable) {
      final key = '$account:$transparent';
      if (key != _loadKey) _load(key, account!);
    } else {
      _loadKey = null;
    }
    final move = movable ? _move : null;
    final error = movable ? _error : null;
    final insufficient =
        (move != null && move.amountZatoshi <= BigInt.zero) ||
        (error != null && '$error'.toLowerCase().contains('not enough'));
    final String? status = switch (null) {
      _ when !ready => l10n.quantumSafeMoveInSyncing,
      _ when !movable => l10n.quantumSafeMoveInNothing,
      _ when insufficient => l10n.quantumSafeMoveInDust(amount(transparent)),
      _ when error != null => l10n.quantumSafeMoveInFailed,
      _ => null,
    };
    final canContinue = status == null && move != null;

    return _QuantumSafePage(
      title: l10n.quantumSafeMoveInTitle,
      footer: AppButton(
        key: const ValueKey('quantum_safe_move_in_continue'),
        expand: true,
        onPressed: canContinue
            ? () {
                unawaited(AppHaptics.action());
                unawaited(
                  context.push(kQuantumSafeBeforeMoveRoute, extra: move),
                );
              }
            : null,
        child: Text(l10n.commonContinue),
      ),
      children: [
        _Hero(
          key: const ValueKey('quantum_safe_move_in_amount'),
          amount: transparent,
          caption: l10n.quantumSafeMoveInAmountEverything,
        ),
        const SizedBox(height: AppSpacing.xs),
        const Center(child: PoolBadge(isShielded: false, isQuantumSafe: true)),
        const SizedBox(height: AppSpacing.md),
        _Note(l10n.quantumSafeMoveInIntro, center: true),
        const SizedBox(height: AppSpacing.lg),
        MobileSurfaceCard(
          cornerRadius: AppRadii.large,
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: AppSpacing.xs,
          ),
          child: MobileSectionRows(
            rows: [
              MobileListRow(
                key: const ValueKey('quantum_safe_move_in_transparent'),
                leading: const _RowIcon(AppIcons.transparentBalance),
                label: l10n.poolTransparent,
                value: amount(transparent),
                textStyle: AppTypography.labelLarge,
                valueTextStyle: withTabularFigures(AppTypography.labelLarge),
              ),
              MobileListRow(
                key: const ValueKey('quantum_safe_move_in_shielded'),
                leading: const _RowIcon(AppIcons.shieldKeyhole, enabled: false),
                label: l10n.poolShielded,
                value: shielded == null || shielded == BigInt.zero
                    ? amount(shielded)
                    : l10n.quantumSafeMoveInShieldedCantMove(amount(shielded)),
                textStyle: AppTypography.labelLarge,
                enabled: false,
              ),
              MobileListRow(
                key: const ValueKey('quantum_safe_move_in_to'),
                leading: const _RowIcon(AppIcons.arrowDownCircle),
                label: l10n.commonTo,
                value: move == null ? '—' : truncatedLongAddress(move.address),
                textStyle: AppTypography.labelLarge,
              ),
              MobileListRow(
                key: const ValueKey('quantum_safe_move_in_fee'),
                leading: const _RowIcon(AppIcons.coins),
                label: l10n.commonNetworkFee,
                value: amount(move?.feeZatoshi),
                textStyle: AppTypography.labelLarge,
                valueTextStyle: withTabularFigures(AppTypography.labelLarge),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.s),
        _Note(l10n.quantumSafeMoveInShieldedNote),
        if (confirming > BigInt.zero) ...[
          const SizedBox(height: AppSpacing.xs),
          _Note(l10n.quantumSafeMoveInConfirming(amount(confirming))),
        ],
        if (status != null) ...[
          const SizedBox(height: AppSpacing.md),
          Semantics(
            key: const ValueKey('quantum_safe_move_in_status'),
            liveRegion: true,
            child: _Note(status, center: true, accent: true),
          ),
        ],
      ],
    );
  }
}

/// Move-in "Before you move": the trade-offs and the acknowledgement that
/// opens Review.
class QuantumSafeBeforeMoveScreen extends ConsumerStatefulWidget {
  const QuantumSafeBeforeMoveScreen({required this.move, super.key});

  final QuantumSafeMoveIn move;

  @override
  ConsumerState<QuantumSafeBeforeMoveScreen> createState() =>
      _QuantumSafeBeforeMoveScreenState();
}

class _QuantumSafeBeforeMoveScreenState
    extends ConsumerState<QuantumSafeBeforeMoveScreen> {
  bool _understood = false;
  bool _opening = false;
  String? _error;

  Future<void> _continue() async {
    unawaited(AppHaptics.action());
    setState(() {
      _opening = true;
      _error = null;
    });
    final error = await openQuantumSafeMoveInReview(context, ref, widget.move);
    if (!mounted) return;
    setState(() {
      _opening = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (!homeShowsQuantumSafe(ref)) return const _UnavailablePage();
    final colors = context.colors;
    final tradeOffs = [
      (
        AppIcons.eye,
        l10n.quantumSafeBeforePublicTitle,
        l10n.quantumSafeBeforePublicBody,
      ),
      (
        AppIcons.coins,
        l10n.quantumSafeBeforeFeeTitle,
        l10n.quantumSafeBeforeFeeBody,
      ),
      (
        AppIcons.time,
        l10n.quantumSafeBeforeConfirmedTitle,
        l10n.quantumSafeBeforeConfirmedBody,
      ),
      (
        AppIcons.uturnUp,
        l10n.quantumSafeBeforeNoReturnTitle,
        l10n.quantumSafeBeforeNoReturnBody,
      ),
    ];
    return _QuantumSafePage(
      title: l10n.quantumSafeBeforeTitle,
      footer: AppButton(
        key: const ValueKey('quantum_safe_before_continue'),
        expand: true,
        onPressed: _understood && !_opening ? _continue : null,
        child: Text(l10n.commonContinue),
      ),
      children: [
        MobileSurfaceCard(
          cornerRadius: AppRadii.large,
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: AppSpacing.xs,
          ),
          child: MobileSectionRows(
            rows: [
              for (final (icon, title, body) in tradeOffs)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _RowIcon(icon),
                      const SizedBox(width: AppSpacing.s),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              style: AppTypography.labelLarge.copyWith(
                                color: colors.text.accent,
                              ),
                            ),
                            const SizedBox(height: AppSpacing.xxs),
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
                ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.s),
        MobileRadioCard(
          key: const ValueKey('quantum_safe_before_understand'),
          title: l10n.quantumSafeBeforeUnderstand,
          selected: _understood,
          onTap: _opening
              ? null
              : () {
                  unawaited(AppHaptics.selection());
                  setState(() => _understood = !_understood);
                },
        ),
        if (_error != null) ...[
          const SizedBox(height: AppSpacing.sm),
          Semantics(
            liveRegion: true,
            child: Text(
              _error!,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.destructive,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _UnavailablePage extends StatelessWidget {
  const _UnavailablePage();

  @override
  Widget build(BuildContext context) => _QuantumSafePage(
    title: context.l10n.quantumSafeStorageTitle,
    children: [_Note(context.l10n.quantumSafeStorageUnavailable, center: true)],
  );
}

/// The Explorer settings sub-page chrome of each form factor, with an
/// optional primary action docked under the content.
class _QuantumSafePage extends StatelessWidget {
  const _QuantumSafePage({
    required this.title,
    required this.children,
    this.footer,
  });

  final String title;
  final List<Widget> children;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    if (_mobile) {
      return Scaffold(
        backgroundColor: colors.background.window,
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              MobileTopNav.back(title: title, onBack: () => context.pop()),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(
                    kMobilePageMargin,
                    AppSpacing.xs,
                    kMobilePageMargin,
                    AppSpacing.lg,
                  ),
                  children: children,
                ),
              ),
              if (footer != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    kMobilePageMargin,
                    AppSpacing.s,
                    kMobilePageMargin,
                    kMobileFooterGap,
                  ),
                  child: footer,
                ),
            ],
          ),
        ),
      );
    }
    return AppDesktopShell(
      sidebar: const AppMainSidebar(),
      pane: AppDesktopPane(
        padding: EdgeInsets.zero,
        child: AppPaneScrollScaffold(
          toolbar: const AppPaneToolbar(backLinkMinWidth: 60),
          child: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: 420,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.s,
                  vertical: AppSpacing.sm,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      style: AppTypography.headlineLarge.copyWith(
                        color: colors.text.accent,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.base),
                    ...children,
                    if (footer != null) ...[
                      const SizedBox(height: AppSpacing.md),
                      footer!,
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The Quantum-Safe amount in the Home balance card's serif, `—` when
/// unknown, masked in privacy mode, shrinking to fit.
class _Hero extends ConsumerWidget {
  const _Hero({required this.amount, required this.caption, super.key});

  final BigInt? amount;
  final String caption;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.colors;
    final value = amount;
    final text = value == null
        ? '—'
        : hideAmountIfPrivacyMode(
            ZecAmount.fromZatoshi(value).pretty().amountText,
            privacyModeEnabled: ref.watch(privacyModeProvider),
          );
    return Column(
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text.rich(
            TextSpan(
              children: [
                serifPrivacyMaskSpan(
                  '$text ',
                  kMobileSerifAmountStyle.copyWith(color: colors.text.accent),
                ),
                TextSpan(
                  text: kZcashDefaultCurrencyTicker,
                  style: kMobileSerifTickerStyle.copyWith(
                    color: colors.text.accent,
                  ),
                ),
              ],
            ),
            maxLines: 1,
          ),
        ),
        const SizedBox(height: AppSpacing.xxs),
        Text(
          caption,
          textAlign: TextAlign.center,
          style: AppTypography.bodyMedium.copyWith(
            color: colors.text.secondary,
          ),
        ),
      ],
    );
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text, {this.center = false, this.accent = false});

  final String text;
  final bool center;
  final bool accent;

  @override
  Widget build(BuildContext context) => Text(
    text,
    textAlign: center ? TextAlign.center : TextAlign.start,
    style: AppTypography.bodyMedium.copyWith(
      color: accent
          ? context.colors.text.accent
          : context.colors.text.secondary,
    ),
  );
}

/// The Settings row glyph: accent, muted when its row is disabled.
class _RowIcon extends StatelessWidget {
  const _RowIcon(this.name, {this.enabled = true});

  final String name;
  final bool enabled;

  @override
  Widget build(BuildContext context) => AppIcon(
    name,
    size: 20,
    color: enabled ? context.colors.icon.accent : context.colors.icon.disabled,
  );
}

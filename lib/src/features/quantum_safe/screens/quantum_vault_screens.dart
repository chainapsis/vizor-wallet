/// Quantum vault (Bonsai Regtest) v2 pages as presentational desktop views.
///
/// Every view takes display-ready values and draws the page the v2
/// wireframes specify, built from the shared desktop pieces (settings
/// sub-page chrome, Send review/status layouts, Receive widgets, Pay's amount
/// card). They hold no wallet logic: `quantum_vault_flow.dart` feeds them
/// wallet state and routes them on desktop, and the capture scenarios show
/// them with fixtures.
library;

import 'package:flutter/material.dart'
    show InputDecoration, TextField, TextInputType;
import 'package:flutter/widgets.dart';

import '../../../core/config/network_config.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_desktop_shell.dart';
import '../../../core/layout/app_main_sidebar.dart';
import '../../../core/layout/app_pane_scroll_scaffold.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_loading_icon.dart';
import '../../../core/widgets/app_segmented_control.dart';
import '../../../core/widgets/mobile/mobile_list_row.dart';
import '../../../core/widgets/mobile/mobile_radio_card.dart';
import '../../../core/widgets/mobile/mobile_section.dart';
import '../../../core/widgets/mobile/mobile_surface_card.dart';
import '../../../core/widgets/review_buttons_stack.dart';
import '../../../core/widgets/review_info_row.dart';
import '../../../core/widgets/review_list_row.dart';
import '../../../core/widgets/review_wrap_card.dart';
import '../../activity/models/activity_row_data.dart';
import '../../activity/widgets/activity_feed.dart';
import '../../receive/widgets/receive_address_widgets.dart';
import '../../send/widgets/send_review_layout.dart';
import '../../send/widgets/send_status_content_view.dart';

final _ticker = kZcashDefaultCurrencyTicker;

/// Settings sub-page chrome (same as the live Quantum vault page): sidebar,
/// toolbar back link, centered serif title over a 420px column.
class QuantumVaultPage extends StatelessWidget {
  const QuantumVaultPage({
    required this.title,
    required this.children,
    this.footer,
    super.key,
  });

  final String title;
  final List<Widget> children;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return _DesktopFrame(
      child: Align(
        alignment: Alignment.topCenter,
        child: SizedBox(
          width: AppWindowSizing.contentAreaMaxWidth,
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
    );
  }
}

class _DesktopFrame extends StatelessWidget {
  const _DesktopFrame({required this.child, this.padding});

  final Widget child;
  final EdgeInsets? padding;

  @override
  Widget build(BuildContext context) => AppDesktopShell(
    sidebar: const AppMainSidebar(),
    pane: AppDesktopPane(
      padding: EdgeInsets.zero,
      child: AppPaneScrollScaffold(
        toolbar: const AppPaneToolbar(backLinkMinWidth: 60),
        padding: padding ?? EdgeInsets.zero,
        child: child,
      ),
    ),
  );
}

/// 1a · First visit: what the vault is, before anything has moved in.
class QuantumVaultEmptyView extends StatelessWidget {
  const QuantumVaultEmptyView({this.onMoveIn, this.onHowItWorks, super.key});

  final VoidCallback? onMoveIn;
  final VoidCallback? onHowItWorks;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return QuantumVaultPage(
      title: l10n.quantumSafeStorageTitle,
      children: [
        Text(
          l10n.quantumVaultEmptyTitle,
          style: AppTypography.bodyLarge.copyWith(
            color: context.colors.text.accent,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        _Note(l10n.quantumVaultEmptyBody),
        const SizedBox(height: AppSpacing.xs),
        _Note(l10n.quantumVaultEmptyProtected),
        const SizedBox(height: AppSpacing.sm),
        _Callout(icon: AppIcons.eye, text: l10n.quantumVaultEmptyPublic),
        const SizedBox(height: AppSpacing.md),
        AppButton(
          expand: true,
          onPressed: onMoveIn,
          child: Text(l10n.quantumSafeStorageMoveIn),
        ),
        const SizedBox(height: AppSpacing.md),
        _RowsCard(
          rows: [
            MobileListRow(
              leading: const _RowIcon(AppIcons.help),
              label: l10n.quantumSafeStorageHowItWorks,
              textStyle: AppTypography.labelLarge,
              showChevron: true,
              onTap: onHowItWorks,
            ),
          ],
        ),
      ],
    );
  }
}

/// One Vault activity entry.
class QuantumVaultActivity {
  const QuantumVaultActivity({
    required this.amountText,
    required this.timestampText,
  });

  final String amountText;
  final String timestampText;
}

/// 1b · The vault with funds: balance card, move actions, address, activity.
class QuantumVaultView extends StatelessWidget {
  const QuantumVaultView({
    required this.amountText,
    required this.fiatText,
    required this.activity,
    this.onMoveIn,
    this.onMoveOut,
    this.onShowAddress,
    this.onHowItWorks,
    super.key,
  });

  final String amountText;
  final String fiatText;
  final List<QuantumVaultActivity> activity;
  final VoidCallback? onMoveIn;
  final VoidCallback? onMoveOut;
  final VoidCallback? onShowAddress;
  final VoidCallback? onHowItWorks;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    return QuantumVaultPage(
      title: l10n.quantumSafeStorageTitle,
      children: [
        _VaultBalanceCard(amountText: amountText, fiatText: fiatText),
        const SizedBox(height: AppSpacing.s),
        Row(
          children: [
            Expanded(
              child: AppButton(
                expand: true,
                onPressed: onMoveIn,
                leading: const AppIcon(AppIcons.arrowBottomLeft),
                child: Text(l10n.quantumVaultMoveInShort),
              ),
            ),
            const SizedBox(width: AppSpacing.s),
            Expanded(
              child: AppButton(
                variant: AppButtonVariant.secondary,
                expand: true,
                onPressed: onMoveOut,
                leading: const AppIcon(AppIcons.arrowTopRight),
                child: Text(l10n.quantumVaultMoveOutShort),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        _RowsCard(
          rows: [
            MobileListRow(
              leading: const _RowIcon(AppIcons.qr),
              label: l10n.quantumSafeStorageShowAddress,
              textStyle: AppTypography.labelLarge,
              showChevron: true,
              onTap: onShowAddress,
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        // Home's Recent activity card, with How it works in See all's place.
        Container(
          padding: const EdgeInsets.all(AppSpacing.sm),
          decoration: BoxDecoration(
            color: context.appTheme == AppThemeData.dark
                ? colors.surface.card
                : const Color(0xFFFFFFFF),
            borderRadius: BorderRadius.circular(AppRadii.large),
            boxShadow: appSurfaceShadow(colors),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Text(
                    l10n.quantumVaultActivityTitle,
                    style: AppTypography.labelLarge.copyWith(
                      color: colors.text.accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  Semantics(
                    button: true,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: onHowItWorks,
                      child: Row(
                        children: [
                          Text(
                            l10n.quantumSafeStorageHowItWorks,
                            style: AppTypography.labelLarge.copyWith(
                              color: colors.button.ghost.label,
                            ),
                          ),
                          const SizedBox(width: AppSpacing.xxs),
                          AppIcon(
                            AppIcons.chevronForward,
                            size: 16,
                            color: colors.icon.regular,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              for (final entry in activity)
                ActivityFeedRow(
                  compact: true,
                  row: ActivityRowData(
                    title: l10n.quantumVaultActivityMovedIn,
                    leadingIconName: AppIcons.arrowDownCircle,
                    leadingBackgroundColor:
                        colors.background.neutralSubtleOpacity,
                    leadingIconColor: colors.icon.regular,
                    subtitle: l10n.quantumVaultActivityFromTransparent,
                    subtitleIconName: AppIcons.transparentBalance,
                    amountText: '+${entry.amountText} $_ticker',
                    amountColor: colors.text.accent,
                    statusText: l10n.commonCompleted,
                    statusIsRoutine: true,
                    timestampText: entry.timestampText,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The Home balance card's surface and type, holding the vault total.
class _VaultBalanceCard extends StatelessWidget {
  const _VaultBalanceCard({required this.amountText, required this.fiatText});

  final String amountText;
  final String fiatText;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final radius = BorderRadius.circular(AppRadii.large);
    final label = AppTypography.labelLarge.copyWith(
      color: colors.text.homeCard,
      fontWeight: FontWeight.w400,
    );
    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: colors.background.homeCard,
        borderRadius: radius,
      ),
      foregroundDecoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(
          color: const Color(0xFFFFFFFF).withValues(alpha: 0.07),
          width: 1.5,
        ),
      ),
      child: SizedBox(
        height: 168,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                AppIcon(
                  AppIcons.transparentBalance,
                  size: 20,
                  color: colors.text.homeCard,
                ),
                const SizedBox(width: AppSpacing.xs),
                Text(context.l10n.quantumSafeStorageInStorage, style: label),
              ],
            ),
            const Spacer(),
            Text(fiatText, style: label),
            const SizedBox(height: AppSpacing.xs),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    amountText,
                    style: AppTypography.displayMedium.copyWith(
                      color: colors.text.homeCard,
                      fontWeight: FontWeight.w400,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Text(
                    _ticker,
                    style: AppTypography.headlineLarge.copyWith(
                      color: colors.text.homeCard,
                      fontWeight: FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              context.l10n.quantumVaultCardCaption,
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.homeCard.withValues(alpha: 0.64),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 1b → Show vault address: the vault's tu1 address on Receive's layout.
class QuantumVaultReceiveView extends StatelessWidget {
  const QuantumVaultReceiveView({
    required this.address,
    this.onCopy,
    this.onRequest,
    super.key,
  });

  final String address;
  final VoidCallback? onCopy;

  /// Request ZEC; hidden when null.
  final VoidCallback? onRequest;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    const type = ReceiveAddressType.transparent;
    return QuantumVaultPage(
      title: l10n.receiveTitle(_ticker),
      children: [
        Center(
          child: ReceiveQrSurface(
            address: address,
            size: 230,
            paddingX: AppSpacing.sm,
            paddingY: AppSpacing.md,
            type: type,
          ),
        ),
        const SizedBox(height: AppSpacing.s),
        ReceiveAddressLine(type: type, address: address, onShowHelp: () {}),
        const SizedBox(height: AppSpacing.xs),
        Text(
          l10n.quantumVaultReceiveNote,
          textAlign: TextAlign.center,
          style: AppTypography.bodyMedium.copyWith(
            color: colors.text.secondary,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Center(
          child: SizedBox(
            width: 230,
            height: 44,
            child: ReceiveCopyAddressButton(
              label: l10n.commonCopyAddress,
              type: type,
              enabled: onCopy != null,
              onTap: onCopy ?? () {},
            ),
          ),
        ),
        if (onRequest != null) ...[
          const SizedBox(height: AppSpacing.xs),
          Center(
            child: AppButton(
              variant: AppButtonVariant.ghost,
              height: 44,
              minWidth: 230,
              onPressed: onRequest,
              child: Text(l10n.receiveRequestZecButton),
            ),
          ),
        ],
      ],
    );
  }
}

/// Which balance the move-in amount is taken from.
enum QuantumVaultSource { shielded, transparent }

/// 2 · Move in: Pay's amount card with a Shielded / Transparent source switch,
/// plus a separate Move all.
class QuantumVaultMoveInView extends StatefulWidget {
  const QuantumVaultMoveInView({
    required this.source,
    required this.shieldedText,
    required this.transparentText,
    required this.totalText,
    required this.amountText,
    required this.fiatText,
    required this.vaultAddress,
    this.controller,
    this.focusNode,
    this.onSourceChanged,
    this.onMax,
    this.onMoveAll,
    this.onContinue,
    this.status,
    this.statusBusy = false,
    super.key,
  });

  /// The amount input's controller; the view owns one when null.
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final ValueChanged<QuantumVaultSource>? onSourceChanged;
  final VoidCallback? onMax;

  /// Moves both balances; the button is hidden when null.
  final VoidCallback? onMoveAll;
  final VoidCallback? onContinue;

  /// A line under the title (sync, errors), with a spinner when [statusBusy].
  final String? status;
  final bool statusBusy;
  final QuantumVaultSource source;
  final String shieldedText;
  final String transparentText;
  final String totalText;

  /// The typed amount shown in the input.
  final String amountText;
  final String fiatText;
  final String vaultAddress;

  @override
  State<QuantumVaultMoveInView> createState() => _QuantumVaultMoveInViewState();
}

class _QuantumVaultMoveInViewState extends State<QuantumVaultMoveInView> {
  late final _ownController = widget.controller == null
      ? TextEditingController(text: widget.amountText)
      : null;
  TextEditingController get _controller => widget.controller ?? _ownController!;

  @override
  void dispose() {
    _ownController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    final secondary = AppTypography.labelLarge.copyWith(
      fontWeight: FontWeight.w400,
      color: colors.text.secondary,
    );
    final available = widget.source == QuantumVaultSource.shielded
        ? widget.shieldedText
        : widget.transparentText;
    final amountStyle = AppTypography.displayLarge.copyWith(
      color: colors.text.accent,
    );
    return QuantumVaultPage(
      title: l10n.quantumSafeMoveInTitle,
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          AppButton(
            size: AppButtonSize.large,
            minWidth: 196,
            onPressed: widget.onContinue,
            child: Text(l10n.commonContinue),
          ),
          if (widget.onMoveAll != null) ...[
            const SizedBox(height: AppSpacing.xs),
            AppButton(
              variant: AppButtonVariant.ghost,
              minWidth: 196,
              onPressed: widget.onMoveAll,
              child: Text(
                l10n.quantumVaultMoveAll('${widget.totalText} $_ticker'),
              ),
            ),
          ],
        ],
      ),
      children: [
        if (widget.status != null) ...[
          QuantumVaultStatusLine(text: widget.status!, busy: widget.statusBusy),
          const SizedBox(height: AppSpacing.md),
        ],
        Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: AppSpacing.md,
          ),
          decoration: BoxDecoration(
            color: colors.background.ground,
            borderRadius: BorderRadius.circular(AppRadii.xLarge),
            boxShadow: appSurfaceShadow(colors),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(l10n.quantumVaultMoveFrom, style: secondary),
                  const SizedBox(height: AppSpacing.xs),
                  // Drive the indicator, colours and label mask together, as
                  // Receive does with its pager's fractional position.
                  TweenAnimationBuilder<double>(
                    tween: Tween(
                      begin: widget.source.index.toDouble(),
                      end: widget.source.index.toDouble(),
                    ),
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : const Duration(milliseconds: 160),
                    curve: Curves.easeOut,
                    builder: (context, position, _) =>
                        AppSegmentedControl<QuantumVaultSource>(
                          segments: [
                            AppSegment(
                              value: QuantumVaultSource.shielded,
                              label:
                                  '${l10n.poolShielded} · ${widget.shieldedText}',
                              icon: AppIcons.shieldKeyhole,
                            ),
                            AppSegment(
                              value: QuantumVaultSource.transparent,
                              label:
                                  '${l10n.poolTransparent} · ${widget.transparentText}',
                              icon: AppIcons.transparentBalance,
                            ),
                          ],
                          selected: widget.source,
                          onChanged: widget.onSourceChanged ?? (_) {},
                          position: position,
                          selectedBackground: Color.lerp(
                            colors.background.inverse,
                            colors.background.ground,
                            position,
                          ),
                          selectedForeground: Color.lerp(
                            colors.text.inverse,
                            colors.text.accent,
                            position,
                          ),
                          height: 36,
                        ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.s),
              SizedBox(
                height: 132,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(
                      height: 64,
                      child: Center(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            IntrinsicWidth(
                              child: TextField(
                                controller: _controller,
                                focusNode: widget.focusNode,
                                autofocus: true,
                                style: amountStyle,
                                cursorColor: colors.text.accent,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                decoration: InputDecoration.collapsed(
                                  hintText: '0',
                                  hintStyle: AppTypography.displayLarge
                                      .copyWith(color: colors.text.muted),
                                ),
                              ),
                            ),
                            const SizedBox(width: AppSpacing.xs),
                            Text(
                              _ticker,
                              style: AppTypography.displaySmall.copyWith(
                                color: colors.text.muted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        AppIcon(
                          AppIcons.doubleArrowVertical,
                          size: 20,
                          color: colors.icon.regular,
                        ),
                        const SizedBox(width: AppSpacing.xxs),
                        Text(widget.fiatText, style: secondary),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.s),
              SizedBox(
                height: 56,
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.homeQuantumSafeAvailable('$available $_ticker'),
                        style: secondary,
                      ),
                    ),
                    AppButton(
                      variant: AppButtonVariant.secondary,
                      size: AppButtonSize.small,
                      onPressed: widget.onMax,
                      child: Text(l10n.sendMaxButton),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                l10n.commonTo,
                style: AppTypography.labelLarge.copyWith(
                  fontWeight: FontWeight.w400,
                  color: colors.text.primary,
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              AppIcon(
                AppIcons.transparentBalance,
                size: 20,
                color: colors.icon.regular,
              ),
              const SizedBox(width: AppSpacing.xs),
              Text(
                l10n.quantumSafeStorageTitle,
                style: AppTypography.labelLarge.copyWith(
                  color: colors.text.accent,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 2c · Before you move: the trade-offs and the acknowledgement.
class QuantumVaultBeforeMoveView extends StatelessWidget {
  const QuantumVaultBeforeMoveView({
    required this.amountText,
    this.understood = true,
    this.onUnderstoodChanged,
    this.onContinue,
    this.onBack,
    this.error,
    super.key,
  });

  final String amountText;
  final bool understood;
  final VoidCallback? onUnderstoodChanged;
  final VoidCallback? onContinue;
  final VoidCallback? onBack;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    final risks = [
      (
        AppIcons.eye,
        l10n.quantumSafeBeforePublicTitle,
        l10n.quantumSafeBeforePublicBody,
      ),
      (
        AppIcons.wallet,
        l10n.quantumVaultBeforeWalletsTitle,
        l10n.quantumVaultBeforeWalletsBody,
      ),
      (
        AppIcons.coins,
        l10n.quantumSafeBeforeFeeTitle,
        l10n.quantumSafeBeforeFeeBody,
      ),
    ];
    return QuantumVaultPage(
      title: l10n.quantumSafeBeforeTitle,
      footer: Column(
        children: [
          AppButton(
            size: AppButtonSize.large,
            minWidth: 196,
            onPressed: understood ? onContinue : null,
            child: Text(l10n.commonContinue),
          ),
          const SizedBox(height: AppSpacing.xs),
          AppButton(
            variant: AppButtonVariant.ghost,
            minWidth: 196,
            onPressed: onBack,
            child: Text(l10n.commonBack),
          ),
        ],
      ),
      children: [
        _Note(
          l10n.quantumVaultBeforeIntro('$amountText $_ticker'),
          center: true,
        ),
        const SizedBox(height: AppSpacing.md),
        _RowsCard(
          rows: [
            for (final (icon, title, body) in risks)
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
        const SizedBox(height: AppSpacing.s),
        MobileRadioCard(
          title: l10n.quantumSafeBeforeUnderstand,
          selected: understood,
          onTap: onUnderstoodChanged,
        ),
        if (error != null) ...[
          const SizedBox(height: AppSpacing.sm),
          _ErrorText(error!),
        ],
      ],
    );
  }
}

/// What a move-in review sends.
enum QuantumVaultMoveKind { shielded, transparent, all }

/// 4 · Review move: Send's review layout with the vault as recipient.
class QuantumVaultReviewView extends StatelessWidget {
  const QuantumVaultReviewView({
    required this.kind,
    required this.amountText,
    required this.fiatText,
    required this.shieldedText,
    required this.transparentText,
    required this.feeText,
    required this.vaultAddressText,
    this.onCopyAddress,
    this.onConfirm,
    this.onCancel,
    this.cancelling = false,
    super.key,
  });

  final VoidCallback? onCopyAddress;
  final VoidCallback? onConfirm;
  final VoidCallback? onCancel;
  final bool cancelling;
  final QuantumVaultMoveKind kind;
  final String amountText;
  final String fiatText;
  final String shieldedText;
  final String transparentText;
  final String feeText;

  /// Shortened tu1 address.
  final String vaultAddressText;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    return _DesktopFrame(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      child: SendReviewContentColumn(
        title: l10n.quantumVaultReviewTitle,
        children: [
          SendReviewInfoSection(
            amountText: '$amountText $_ticker',
            fiatText: fiatText,
            recipient: null,
            recipientRow: QuantumVaultRecipientRow(
              address: vaultAddressText,
              onCopy: onCopyAddress,
            ),
          ),
          ReviewWrapCard(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ...switch (kind) {
                    QuantumVaultMoveKind.shielded => [
                      ReviewListRow(
                        label: l10n.activityReceiptFrom,
                        value: l10n.commonShieldedBalance,
                      ),
                    ],
                    QuantumVaultMoveKind.transparent => [
                      ReviewListRow(
                        label: l10n.activityReceiptFrom,
                        value: l10n.activityBalanceTransparent,
                      ),
                    ],
                    QuantumVaultMoveKind.all => [
                      ReviewListRow(
                        label: l10n.quantumVaultFromShielded,
                        value: '$shieldedText $_ticker',
                      ),
                      ReviewListRow(
                        label: l10n.quantumVaultFromTransparent,
                        value: '$transparentText $_ticker',
                      ),
                    ],
                  },
                  ReviewListRow(
                    label: l10n.quantumVaultTransactions,
                    value: kind == QuantumVaultMoveKind.all ? '2' : '1',
                  ),
                ],
              ),
              const ReviewWrapDivider(),
              ReviewListRow(
                label: l10n.txFeeInfoTitle,
                value: '$feeText $_ticker',
                trailingIconName: AppIcons.help,
                trailingIconColor: colors.text.secondary,
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
            child: _Note(l10n.quantumVaultReviewNote, center: true),
          ),
          ReviewButtonsStack(
            primaryLabel: l10n.quantumVaultConfirmMove,
            primaryLeadingIconName: AppIcons.arrowDownCircle,
            onPrimaryPressed: onConfirm,
            secondaryLabel: cancelling
                ? l10n.commonCancelling
                : l10n.commonCancel,
            onSecondaryPressed: onCancel,
          ),
        ],
      ),
    );
  }
}

/// The review/status "To" row for the vault: this account's tu1 address.
class QuantumVaultRecipientRow extends StatelessWidget {
  const QuantumVaultRecipientRow({
    required this.address,
    this.onCopy,
    super.key,
  });

  final String address;
  final VoidCallback? onCopy;

  @override
  Widget build(BuildContext context) => ReviewInfoRow(
    label: context.l10n.commonTo,
    value: context.l10n.quantumSafeStorageTitle,
    leading: const ReviewInfoIconCircle(iconName: AppIcons.transparentBalance),
    bottomLeftIconName: AppIcons.transparentBalance,
    bottomLeftText: context.l10n.quantumVaultInThisAccount(address),
    bottomLeftAccessory: QuantumVaultCopyAddressButton(onTap: onCopy),
  );
}

/// The sidebar's 16px copy glyph, after the vault address.
class QuantumVaultCopyAddressButton extends StatelessWidget {
  const QuantumVaultCopyAddressButton({this.onTap, super.key});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: context.l10n.commonCopyAddress,
    child: MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap ?? () {},
        child: SizedBox.square(
          dimension: 24,
          child: Center(
            child: AppIcon(
              AppIcons.copy,
              size: 16,
              color: context.colors.icon.regular.withValues(alpha: 0.72),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Progress and Done: Send's status layout with vault titles.
class QuantumVaultStatusView extends StatelessWidget {
  const QuantumVaultStatusView({
    required this.completed,
    required this.amountText,
    required this.fiatText,
    required this.feeText,
    required this.timestampText,
    required this.vaultAddressText,
    this.txIdText,
    super.key,
  });

  final bool completed;
  final String amountText;
  final String fiatText;
  final String feeText;
  final String timestampText;
  final String vaultAddressText;
  final String? txIdText;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return _DesktopFrame(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      child: SendStatusContentView(
        phase: completed
            ? SendStatusPhase.completed
            : SendStatusPhase.inProgress,
        titleOverride: completed
            ? l10n.quantumVaultDoneTitle
            : l10n.quantumVaultProgressTitle,
        amountText: '$amountText $_ticker',
        fiatText: fiatText,
        recipient: null,
        recipientRow: QuantumVaultRecipientRow(address: vaultAddressText),
        timestampText: timestampText,
        txIdText: completed ? txIdText : null,
        feeText: '$feeText $_ticker',
        noticeText: completed
            ? l10n.quantumVaultDoneNotice
            : l10n.ledgerSigningKeepVizorOpen,
      ),
    );
  }
}

/// 6 · Move out to shielded: the review of a move back out of the vault.
class QuantumVaultMoveOutView extends StatelessWidget {
  const QuantumVaultMoveOutView({
    required this.amountText,
    required this.fiatText,
    required this.coins,
    required this.feeText,
    required this.receiveText,
    this.onConfirm,
    this.onCancel,
    this.cancelling = false,
    this.status,
    this.statusBusy = false,
    super.key,
  });

  final VoidCallback? onConfirm;
  final VoidCallback? onCancel;
  final bool cancelling;

  /// A line under the title (loading, errors), spinning when [statusBusy].
  final String? status;
  final bool statusBusy;
  final String amountText;
  final String fiatText;

  /// Hidden when unknown.
  final int? coins;
  final String feeText;
  final String receiveText;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    return _DesktopFrame(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      child: SendReviewContentColumn(
        title: l10n.quantumVaultMoveOutTitle,
        children: [
          if (status != null)
            QuantumVaultStatusLine(text: status!, busy: statusBusy),
          SendReviewInfoSection(
            amountText: '$amountText $_ticker',
            fiatText: fiatText,
            recipient: null,
            recipientRow: ReviewInfoRow(
              label: l10n.commonTo,
              value: l10n.commonShieldedBalance,
              leading: const ReviewInfoIconCircle(
                iconName: AppIcons.shieldKeyhole,
              ),
              bottomLeftIconName: AppIcons.shieldKeyhole,
              bottomLeftIconColor: colors.text.brandCrimson,
              bottomLeftText: l10n.sendPaymentRequestYourAccount,
            ),
          ),
          ReviewWrapCard(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ReviewListRow(
                    label: l10n.activityReceiptFrom,
                    value: l10n.quantumSafeStorageTitle,
                  ),
                  if (coins != null)
                    ReviewListRow(
                      label: l10n.quantumVaultCoins,
                      value: '$coins',
                    ),
                ],
              ),
              const ReviewWrapDivider(),
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ReviewListRow(
                    label: l10n.txFeeInfoTitle,
                    value: '$feeText $_ticker',
                    trailingIconName: AppIcons.help,
                    trailingIconColor: colors.text.secondary,
                  ),
                  ReviewListRow(
                    label: l10n.quantumVaultYouReceive,
                    value: '$receiveText $_ticker',
                  ),
                ],
              ),
            ],
          ),
          ReviewButtonsStack(
            primaryLabel: l10n.quantumVaultConfirmMoveOut,
            primaryLeadingIconName: AppIcons.arrowUpward,
            onPrimaryPressed: onConfirm,
            secondaryLabel: cancelling
                ? l10n.commonCancelling
                : l10n.commonCancel,
            onSecondaryPressed: onCancel,
          ),
        ],
      ),
    );
  }
}

/// A grey status line under a page title, with a spinner while [busy].
class QuantumVaultStatusLine extends StatelessWidget {
  const QuantumVaultStatusLine({
    required this.text,
    this.busy = false,
    super.key,
  });

  final String text;
  final bool busy;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (busy) ...[
          AppLoadingIcon(size: 16, color: context.colors.icon.muted),
          const SizedBox(width: AppSpacing.xs),
        ],
        Flexible(child: _Note(text, center: true)),
      ],
    ),
  );
}

class _ErrorText extends StatelessWidget {
  const _ErrorText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    textAlign: TextAlign.center,
    style: AppTypography.bodyMedium.copyWith(
      color: context.colors.text.destructive,
    ),
  );
}

class _RowsCard extends StatelessWidget {
  const _RowsCard({required this.rows});

  final List<Widget> rows;

  @override
  Widget build(BuildContext context) => MobileSurfaceCard(
    cornerRadius: AppRadii.large,
    padding: const EdgeInsets.symmetric(
      horizontal: AppSpacing.sm,
      vertical: AppSpacing.xs,
    ),
    child: MobileSectionRows(rows: rows),
  );
}

class _Callout extends StatelessWidget {
  const _Callout({required this.icon, required this.text});

  final String icon;
  final String text;

  @override
  Widget build(BuildContext context) => _RowsCard(
    rows: [
      Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _RowIcon(icon),
            const SizedBox(width: AppSpacing.s),
            Expanded(
              child: Text(
                text,
                style: AppTypography.bodyMedium.copyWith(
                  color: context.colors.text.accent,
                ),
              ),
            ),
          ],
        ),
      ),
    ],
  );
}

class _Note extends StatelessWidget {
  const _Note(this.text, {this.center = false});

  final String text;
  final bool center;

  @override
  Widget build(BuildContext context) => Text(
    text,
    textAlign: center ? TextAlign.center : TextAlign.start,
    style: AppTypography.bodyMedium.copyWith(
      color: context.colors.text.secondary,
    ),
  );
}

class _RowIcon extends StatelessWidget {
  const _RowIcon(this.name);

  final String name;

  @override
  Widget build(BuildContext context) =>
      AppIcon(name, size: 20, color: context.colors.icon.accent);
}

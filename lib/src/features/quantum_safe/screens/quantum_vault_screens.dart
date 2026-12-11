/// Responsive Post-quantum flow views built from the shared app components.
/// Wallet state and navigation live in `quantum_vault_flow.dart`.
library;

import 'package:flutter/widgets.dart';
import '../../../core/layout/app_form_factor.dart';
import 'post_quantum_vault_views.dart';
import 'post_quantum_amount_view.dart';
import '../../../core/layout/mobile/mobile_sticky_bottom_action.dart';

import '../../../core/config/network_config.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_loading_icon.dart';
import '../../../core/widgets/mobile/mobile_radio_card.dart';
import '../../../core/widgets/mobile/mobile_section.dart';
import '../../../core/widgets/mobile/mobile_surface_card.dart';
import '../../../core/widgets/review_buttons_stack.dart';
import '../../../core/widgets/review_info_row.dart';
import '../../../core/widgets/review_list_row.dart';
import '../../../core/widgets/review_wrap_card.dart';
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
    this.step,
    super.key,
  });

  final String title;
  final List<Widget> children;
  final Widget? footer;
  final int? step;

  @override
  Widget build(BuildContext context) {
    final mobile = kAppFormFactor == AppFormFactor.mobile;
    final content = Padding(
      padding: EdgeInsets.symmetric(horizontal: mobile ? 16 : 20, vertical: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!mobile) ...[
            Text(
              title,
              textAlign: TextAlign.center,
              style: AppTypography.headlineLarge.copyWith(
                color: context.colors.text.accent,
              ),
            ),
            const SizedBox(height: 24),
            if (step != null) ...[
              PostQuantumSteps(stage: step!),
              const SizedBox(height: 24),
            ],
          ],
          ...children,
          if (!mobile && footer != null) ...[
            const SizedBox(height: 24),
            footer!,
          ],
        ],
      ),
    );
    return PostQuantumPageShell(
      title: mobile ? title : '',
      child: mobile
          ? Column(
              children: [
                Expanded(child: SingleChildScrollView(child: content)),
                if (footer != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      16,
                      12,
                      16,
                      kMobileFooterGap,
                    ),
                    child: footer!,
                  ),
              ],
            )
          : SingleChildScrollView(
              child: Center(child: SizedBox(width: 420, child: content)),
            ),
    );
  }
}

class _DesktopFrame extends StatelessWidget {
  const _DesktopFrame({required this.child, this.padding});

  final Widget child;
  final EdgeInsets? padding;

  @override
  Widget build(BuildContext context) => PostQuantumPageShell(
    child: SingleChildScrollView(
      child: Padding(padding: padding ?? EdgeInsets.zero, child: child),
    ),
  );
}

/// 1a · First visit: what the vault is, before anything has moved in.
class QuantumVaultEmptyView extends StatelessWidget {
  const QuantumVaultEmptyView({this.onMoveIn, this.onHowItWorks, super.key});
  final VoidCallback? onMoveIn, onHowItWorks;
  @override
  Widget build(BuildContext context) =>
      PostQuantumIntroView(onContinue: onMoveIn, onAbout: onHowItWorks);
}

class QuantumVaultActivity {
  const QuantumVaultActivity({
    required this.amountText,
    required this.timestampText,
  });
  final String amountText, timestampText;
}

class QuantumVaultView extends StatelessWidget {
  const QuantumVaultView({
    required this.amountText,
    required this.fiatText,
    required this.activity,
    this.onMoveIn,
    this.onMoveOut,
    this.onShowAddress,
    this.onHowItWorks,
    this.onSend,
    this.hasFunds = true,
    super.key,
  });
  final String amountText, fiatText;
  final List<QuantumVaultActivity> activity;
  final VoidCallback? onMoveIn, onMoveOut, onShowAddress, onHowItWorks, onSend;
  final bool hasFunds;
  @override
  Widget build(BuildContext context) => PostQuantumVaultView(
    amountText: amountText,
    hasFunds: hasFunds,
    onDeposit: onMoveIn,
    onWithdraw: onMoveOut,
    onReceive: onShowAddress,
    onAbout: onHowItWorks,
    onSend: onSend,
  );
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
enum QuantumVaultSource { shielded, transparent, entireBalance }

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
    final l = context.l10n;
    final sourceLabel = switch (widget.source) {
      QuantumVaultSource.shielded => l.poolShielded,
      QuantumVaultSource.transparent => l.poolTransparent,
      QuantumVaultSource.entireBalance => l.postQuantumEntireBalance,
    };
    final available = switch (widget.source) {
      QuantumVaultSource.shielded => widget.shieldedText,
      QuantumVaultSource.transparent => widget.transparentText,
      QuantumVaultSource.entireBalance => widget.totalText,
    };
    return PostQuantumAmountView(
      title: l.quantumSafeMoveInTitle,
      sourceLabel: sourceLabel,
      sourceIcon: widget.source == QuantumVaultSource.shielded
          ? AppIcons.shieldKeyhole
          : AppIcons.transparentBalance,
      controller: _controller,
      focusNode: widget.focusNode,
      fiatText: widget.fiatText,
      availableText: '$available $_ticker',
      destinationLabel: l.quantumSafeStorageTitle,
      destinationIcon: AppIcons.postQuantum,
      destinationAddress: widget.vaultAddress,
      onChooseSource: () async {
        final source = await choosePostQuantumSource(
          context,
          selected: widget.source,
          shielded: widget.shieldedText,
          transparent: widget.transparentText,
          entire: widget.totalText,
        );
        if (mounted && source != null) widget.onSourceChanged?.call(source);
      },
      onMax: widget.onMax,
      onContinue: widget.onContinue,
      status: widget.status,
      busy: widget.statusBusy,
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
      step: 1,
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
        titleStyle: AppTypography.headlineLarge,
        children: [
          if (kAppFormFactor != AppFormFactor.mobile)
            const PostQuantumSteps(stage: 2),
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
    leading: const ReviewInfoIconCircle(iconName: AppIcons.postQuantum),
    bottomLeftIconName: AppIcons.postQuantum,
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

class PostQuantumSteps extends StatelessWidget {
  const PostQuantumSteps({required this.stage, super.key});
  final int stage;
  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final labels = [l.commonAmount, l.postQuantumConfirm, l.payStepReview];
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < labels.length; i++) ...[
          if (i > 0)
            Expanded(
              child: Container(height: 1, color: context.colors.border.subtle),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              '${i + 1}  ${labels[i]}',
              style: AppTypography.bodySmall.copyWith(
                color: i == stage
                    ? context.colors.text.accent
                    : context.colors.text.secondary,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

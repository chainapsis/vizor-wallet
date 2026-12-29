/// Responsive Post-quantum flow views built from the shared app components.
/// Wallet state and navigation live in `quantum_vault_flow.dart`.
library;

import 'package:flutter/widgets.dart';

import '../../../core/config/network_config.dart';
import '../../../core/formatting/address_display.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/layout/mobile/mobile_sticky_bottom_action.dart';
import '../../../core/profile_pictures.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/address_line_text.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_loading_icon.dart';
import '../../../core/widgets/app_profile_picture.dart';
import '../../../core/widgets/app_tappable.dart';
import '../../../core/widgets/mobile/mobile_address_verify_sheet.dart';
import '../../../core/widgets/mobile/mobile_surface_card.dart';
import '../../../core/widgets/review_info_row.dart';
import '../../../core/widgets/review_list_row.dart';
import '../../receive/widgets/receive_address_widgets.dart';
import '../../send/widgets/send_status_content_view.dart';
import '../../send/widgets/spendable_wait_breakdown.dart';
import '../../send/widgets/verify_address_modal.dart';
import 'post_quantum_amount_view.dart';
import 'post_quantum_move_page.dart';
import 'post_quantum_vault_views.dart';

const _mobile = kAppFormFactor == AppFormFactor.mobile;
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
    this.balanceTooltip,
    this.onMoveIn,
    this.onMoveOut,
    this.onShowAddress,
    this.onHowItWorks,
    this.onSend,
    this.hasFunds = true,
    super.key,
  });
  final String amountText, fiatText;
  final String? balanceTooltip;
  final List<QuantumVaultActivity> activity;
  final VoidCallback? onMoveIn, onMoveOut, onShowAddress, onHowItWorks, onSend;
  final bool hasFunds;
  @override
  Widget build(BuildContext context) => PostQuantumVaultView(
    amountText: amountText,
    hasFunds: hasFunds,
    balanceTooltip: balanceTooltip,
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
enum QuantumVaultSource { shielded, transparent }

/// 2 · Move in: Pay's amount card with a Shielded / Transparent source switch.
class QuantumVaultMoveInView extends StatefulWidget {
  const QuantumVaultMoveInView({
    required this.source,
    required this.shieldedText,
    required this.transparentText,
    required this.amountText,
    required this.fiatText,
    this.priceLoading = false,
    required this.vaultAddress,
    this.vaultBalance = '',
    this.controller,
    this.focusNode,
    this.onSourceChanged,
    this.watchBalances,
    this.onMax,
    this.wait,
    this.waitLabel,
    this.onContinue,
    this.notice,
    super.key,
  });

  /// The amount input's controller; the view owns one when null.
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final ValueChanged<QuantumVaultSource>? onSourceChanged;
  final WatchDepositBalances? watchBalances;
  final FundingWait? wait;
  final String? waitLabel;
  final VoidCallback? onMax;
  final VoidCallback? onContinue;

  final VaultAmountNotice? notice;
  final QuantumVaultSource source;
  final String shieldedText;
  final String transparentText;

  /// The typed amount shown in the input.
  final String amountText;
  final String fiatText;
  final bool priceLoading;
  final String vaultAddress;
  final String vaultBalance;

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
    };
    final available = switch (widget.source) {
      QuantumVaultSource.shielded => widget.shieldedText,
      QuantumVaultSource.transparent => widget.transparentText,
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
      priceLoading: widget.priceLoading,
      availableText: '$available $_ticker',
      destinationLabel: l.quantumSafeStorageTitle,
      destinationIcon: AppIcons.postQuantum,
      destinationAddress: widget.vaultAddress,
      destinationBalance: widget.vaultBalance,
      onChooseSource: widget.onSourceChanged == null
          ? null
          : () async {
              FocusScope.of(context).unfocus();
              final source = await choosePostQuantumSource(
                context,
                selected: widget.source,
                watchBalances:
                    widget.watchBalances ??
                    (_) => (
                      shielded: widget.shieldedText,
                      transparent: widget.transparentText,
                    ),
              );
              if (mounted && source != null) {
                widget.onSourceChanged?.call(source);
              }
            },
      wait: widget.wait,
      waitLabel: widget.waitLabel,
      onMax: widget.onMax,
      onContinue: widget.onContinue,
      notice: widget.notice,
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
    this.error,
    super.key,
  });

  final String amountText;
  final bool understood;
  final VoidCallback? onUnderstoodChanged;
  final VoidCallback? onContinue;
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
        AppIcons.warningCircle,
        l10n.quantumVaultBeforeWalletsTitle,
        l10n.quantumVaultBeforeWalletsBody,
      ),
      (
        AppIcons.zcash,
        l10n.quantumSafeBeforeFeeTitle,
        l10n.quantumSafeBeforeFeeBody,
      ),
    ];
    return PostQuantumMovePage(
      title: l10n.quantumSafeBeforeTitle,
      step: 1,
      onContinue: understood ? onContinue : null,
      children: [
        _RowsCard(
          rows: [
            for (final (icon, title, body) in risks)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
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
                          const SizedBox(height: AppSpacing.xs),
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
        Padding(
          padding: const EdgeInsets.only(
            top: _mobile ? AppSpacing.md + AppSpacing.xxs : AppSpacing.md,
            left: _mobile ? AppSpacing.s : 0,
            right: _mobile ? AppSpacing.s : 0,
          ),
          child: Semantics(
            checked: understood,
            child: AppTappable(
              onTap: onUnderstoodChanged,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 20,
                    height: 20,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppRadii.xSmall),
                      color: understood
                          ? colors.background.inverse
                          : colors.background.raised,
                    ),
                    child: understood
                        ? AppIcon(
                            AppIcons.check,
                            size: 14,
                            color: colors.background.ground,
                          )
                        : null,
                  ),
                  const SizedBox(width: AppSpacing.s),
                  Expanded(
                    child: Text(
                      l10n.quantumSafeBeforeUnderstand,
                      style: AppTypography.bodyMedium.copyWith(
                        color: colors.text.secondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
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
    this.pictureId,
    this.onConfirm,
    this.onCancel,
    this.cancelling = false,
    super.key,
  });

  final String? pictureId;
  final VoidCallback? onConfirm;
  final VoidCallback? onCancel;
  final bool cancelling;
  final QuantumVaultMoveKind kind;
  final String amountText;
  final String fiatText;
  final String shieldedText;
  final String transparentText;
  final String feeText;

  /// Full receiver from the proposal, shortened only at the point of display.
  final String vaultAddressText;

  @override
  Widget build(BuildContext context) => _MoveReview(
    kind: kind,
    amount: amountText,
    fiat: fiatText,
    address: vaultAddressText,
    fee: feeText,
    pictureId: pictureId,
    shielded: shieldedText,
    transparent: transparentText,
    onConfirm: onConfirm,
    onCancel: onCancel,
    cancelling: cancelling,
  );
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
    required this.address,
    this.pictureId,
    required this.feeText,
    required this.receiveText,
    this.signingTime,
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

  final String address;
  final String? pictureId;
  final String feeText;
  final String receiveText;
  final String? signingTime;

  @override
  Widget build(BuildContext context) => _MoveReview(
    amount: amountText,
    fiat: fiatText,
    address: address,
    fee: feeText,
    pictureId: pictureId,
    receive: receiveText,
    signingTime: signingTime,
    onConfirm: onConfirm,
    onCancel: onCancel,
    cancelling: cancelling,
    status: status,
    statusBusy: statusBusy,
  );
}

class _MoveReview extends StatelessWidget {
  const _MoveReview({
    required this.amount,
    required this.fiat,
    required this.address,
    required this.fee,
    required this.pictureId,
    required this.onConfirm,
    required this.onCancel,
    required this.cancelling,
    this.kind,
    this.receive,
    this.signingTime,
    this.status,
    this.statusBusy = false,
    this.shielded,
    this.transparent,
  });
  final String amount, fiat, address, fee;
  final String? pictureId, receive, status, shielded, transparent, signingTime;
  final VoidCallback? onConfirm, onCancel;
  final bool cancelling, statusBusy;
  final QuantumVaultMoveKind? kind;
  bool get withdrawing => kind == null;

  void _showAddress(BuildContext context) {
    if (_mobile) {
      showMobileAddressVerifySheet(
        context,
        title: withdrawing
            ? context.l10n.commonShieldedBalance
            : context.l10n.quantumSafeStorageTitle,
        address: address,
        leading: AppIcon(
          withdrawing ? AppIcons.shieldKeyhole : AppIcons.postQuantum,
        ),
      );
      return;
    }
    showPostQuantumMoveDialog<void>(
      context: context,
      builder: (dialog) => VerifyAddressModal(
        variant: VerifyAddressModalVariant.unknown,
        address: address,
        unknownAddressKind: withdrawing
            ? VerifyAddressModalAddressKind.shielded
            : VerifyAddressModalAddressKind.quantumSafe,
        onClose: () => Navigator.of(dialog).pop(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n, c = context.colors;
    final avatar = AppProfilePicture(
      profilePictureId: pictureId ?? kDefaultProfilePictureId,
      size: _mobile
          ? AppProfilePictureSize.navLarge
          : AppProfilePictureSize.large,
    );
    const vault = ReviewInfoIconCircle(iconName: AppIcons.postQuantum);
    final source = switch (kind) {
      QuantumVaultMoveKind.shielded => l.commonShieldedBalance,
      QuantumVaultMoveKind.transparent => l.activityBalanceTransparent,
      QuantumVaultMoveKind.all => l.postQuantumEntireBalance,
      null => l.quantumSafeStorageTitle,
    };
    final style = AppTypography.headlineLarge.copyWith(
      fontSize: _mobile ? 30 : null,
      color: c.text.accent,
    );
    return PostQuantumMovePage(
      title: withdrawing
          ? l.quantumVaultMoveOutTitle
          : l.quantumVaultReviewTitle,
      step: withdrawing ? null : 2,
      actionLabel: withdrawing
          ? l.quantumVaultConfirmMoveOut
          : l.quantumVaultConfirmMove,
      onContinue: onConfirm,
      cancelLabel: cancelling ? l.commonCancelling : l.commonCancel,
      onCancel: onCancel,
      children: [
        if (status != null)
          QuantumVaultStatusLine(text: status!, busy: statusBusy),
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: _mobile ? 0 : AppSpacing.sm,
          ),
          child: ReviewInfoFlow(
            connector: _mobile && !withdrawing
                ? const SizedBox(height: AppSpacing.xs)
                : null,
            rows: [
              ReviewInfoRow(
                label: l.postQuantumFromPool(source),
                value: '$amount $_ticker',
                leading: withdrawing ? vault : avatar,
                valueStyle: style,
                valueFit: BoxFit.scaleDown,
                bottomLeftText: fiat,
              ),
              ReviewInfoRow(
                label: l.commonTo,
                value: withdrawing
                    ? l.commonShieldedBalance
                    : l.quantumSafeStorageTitle,
                leading: withdrawing ? avatar : vault,
                valueStyle: style,
                valueFit: BoxFit.scaleDown,
                bottomLeftIconName: withdrawing ? AppIcons.shieldKeyhole : null,
                bottomLeftIconColor: c.text.brandCrimson,
                bottomLeftAddress: AddressLine(
                  address: truncatedAddress(address),
                ),
                trailingActionLabel: _mobile
                    ? l.commonFullAddress
                    : l.commonShowFullAddress,
                onTrailingAction: () => _showAddress(context),
              ),
            ],
          ),
        ),
        SizedBox(height: _mobile ? (withdrawing ? 40 : 48) : AppSpacing.md),
        MobileSurfaceCard(
          cornerRadius: AppRadii.large,
          shadows: appSurfaceShadow(c),
          padding: const EdgeInsets.symmetric(
            horizontal: 20,
            vertical: AppSpacing.sm,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: _mobile ? AppSpacing.s : AppSpacing.xxs,
            children: [
              if (kind == QuantumVaultMoveKind.all) ...[
                ReviewListRow(
                  label: l.quantumVaultFromShielded,
                  value: '$shielded $_ticker',
                ),
                ReviewListRow(
                  label: l.quantumVaultFromTransparent,
                  value: '$transparent $_ticker',
                ),
              ],
              ReviewListRow(
                label: l.quantumVaultTransactions,
                value: kind == QuantumVaultMoveKind.all ? '2' : '1',
              ),
              ReviewListRow(
                label: l.txFeeInfoTitle,
                value: '$fee $_ticker',
                scaleValueToFit: true,
              ),
              if (signingTime != null)
                ReviewListRow(
                  label: l.sendReviewSigningTime,
                  value: signingTime!,
                  scaleValueToFit: true,
                ),
              if (receive != null)
                ReviewListRow(
                  label: l.quantumVaultYouReceive,
                  value: '$receive $_ticker',
                  scaleValueToFit: true,
                ),
            ],
          ),
        ),
        if (!withdrawing) ...[
          const SizedBox(height: AppSpacing.md),
          Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: _mobile ? 320 : 260),
              child: Text(
                l.quantumVaultReviewNote,
                textAlign: TextAlign.center,
                style: AppTypography.bodyMedium.copyWith(color: c.text.muted),
              ),
            ),
          ),
        ],
      ],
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
        Flexible(
          child: Text(
            text,
            textAlign: TextAlign.center,
            style: AppTypography.bodyMedium.copyWith(
              color: context.colors.text.secondary,
            ),
          ),
        ),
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
    shadows: appSurfaceShadow(context.colors),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, row) in rows.indexed) ...[
          if (i > 0)
            Padding(
              padding: const EdgeInsets.only(left: AppSpacing.md),
              child: Container(height: 1, color: context.colors.border.subtle),
            ),
          row,
        ],
      ],
    ),
  );
}

class _RowIcon extends StatelessWidget {
  const _RowIcon(this.name);

  final String name;

  @override
  Widget build(BuildContext context) {
    // warning_circle fills its viewBox. The other glyphs have a 2px inset.
    return SizedBox.square(
      dimension: 20,
      child: Center(
        child: AppIcon(
          name,
          size: name == AppIcons.warningCircle ? 16 : 20,
          color: context.colors.icon.accent,
        ),
      ),
    );
  }
}

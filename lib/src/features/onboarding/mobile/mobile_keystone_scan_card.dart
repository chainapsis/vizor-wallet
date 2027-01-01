import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../../../main.dart' show log;
import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/zcash/wallet_error_code.dart';
import '../../../rust/api/keystone.dart' as rust_keystone;
import '../../../rust/wallet/keystone.dart' show KeystoneAccountInfo;
import '../../../services/qr_scanner.dart'
    show AnimatedUrScannerView, ScanResult;
import '../../address_scan/widgets/address_qr_scan_modal.dart'
    show AddressQrCameraStatus;
import '../../address_scan/widgets/mobile_address_scan_card.dart';

const _keystoneScannerCardHeight = 464.0;
const _keystoneScannerFooterHeight = 68.0;

/// The camera card that reads the connect code a Keystone shows for its
/// accounts.
class MobileKeystoneAccountsScanCard extends StatefulWidget {
  const MobileKeystoneAccountsScanCard({
    required this.onAccounts,
    required this.onClose,
    this.caption,
    this.cameraHeight,
    this.controller,
    super.key,
  });

  /// Takes the accounts in the code, and returns why it can't use them, or
  /// null. The card scans again once it completes.
  final Future<String?> Function(List<KeystoneAccountInfo> accounts) onAccounts;
  final VoidCallback onClose;
  final String? caption;

  /// The default leaves room for the status bar, so a caller that has already
  /// consumed the safe area passes its own.
  final double? cameraHeight;
  final MobileScannerController? controller;

  @override
  State<MobileKeystoneAccountsScanCard> createState() =>
      _MobileKeystoneAccountsScanCardState();
}

class _MobileKeystoneAccountsScanCardState
    extends State<MobileKeystoneAccountsScanCard> {
  bool _decoding = false;
  String? _error;
  int _scanProgress = 0;
  int _scanSessionResetToken = 0;

  Future<void> _handleScanComplete(ScanResult result) async {
    if (_decoding) return;
    setState(() {
      _decoding = true;
      _error = null;
      _scanProgress = 100;
    });

    String? error;
    try {
      final accounts = await rust_keystone.decodeAccountsFromCbor(
        cbor: result.data,
      );
      if (!mounted) return;
      error = accounts.isEmpty
          ? context.l10n.keystoneScanNoAccounts
          : await widget.onAccounts(accounts);
    } catch (e, st) {
      log('MobileKeystoneScan: account decode error: $e\n$st');
      if (!mounted) return;
      error = context.l10n.keystoneScanDecodeFailed;
    }
    if (!mounted) return;
    setState(() {
      _decoding = false;
      _error = error;
      _scanProgress = 0;
      _scanSessionResetToken++;
    });
  }

  void _handleScanProgress(int progress) {
    final clamped = progress.clamp(0, 100);
    if (!mounted || _scanProgress == clamped) return;
    setState(() {
      _scanProgress = clamped;
      if (clamped > 0) _error = null;
    });
  }

  void _handleDecodeError(Object error) {
    if (!mounted || _decoding) return;
    final message = isUnexpectedUrTypeError(error)
        ? context.l10n.keystoneScanOpenAccountQr
        : context.l10n.commonKeepQrSteady;
    if (_error == message) return;
    setState(() => _error = message);
  }

  String? get _captionOverride {
    if (_decoding) return context.l10n.keystoneScanReadingAccounts;
    if (_error != null) return _error;
    if (_scanProgress > 0 && _scanProgress < 100) {
      return context.l10n.keystoneScanProgress(_scanProgress);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final cameraHeight =
        widget.cameraHeight ??
        MobileAddressScanCardContent.modalCameraHeight(context);
    return MobileQrScanCard(
      key: const ValueKey('mobile_keystone_scan_card'),
      controller: widget.controller,
      cameraHeight: cameraHeight,
      caption: widget.caption ?? context.l10n.keystoneScanCaption,
      captionBelowViewfinder: widget.caption != null,
      permissionTitle: context.l10n.commonScanQrCode,
      error: _captionOverride,
      unavailableDescription: context.l10n.keystoneScanCameraRequired,
      onClose: widget.onClose,
      permissionBuilder:
          (context, status, unavailableDescription, onRetry, onClose) =>
              MobileKeystoneScanPermissionCard(
                status: status,
                unavailableDescription: unavailableDescription,
                onRetry: onRetry,
                cameraHeight: cameraHeight,
              ),
      cameraViewBuilder: (context, controller) => AnimatedUrScannerView(
        key: const ValueKey('mobile_keystone_scan_camera'),
        controller: controller,
        expectedUrType: 'zcash-accounts',
        scanSessionResetToken: _scanSessionResetToken,
        errorBuilder: (context, error) => const SizedBox.shrink(),
        onProgress: _handleScanProgress,
        onDecodeError: _handleDecodeError,
        onComplete: (result) => unawaited(_handleScanComplete(result)),
      ),
    );
  }
}

class MobileKeystoneScanCardContent extends StatelessWidget {
  const MobileKeystoneScanCardContent({
    required this.status,
    required this.onTorch,
    required this.onClose,
    required this.onRetry,
    this.cameraView,
    this.error,
    this.unavailableDescription,
    this.cameraHeight,
    super.key,
  });

  final AddressQrCameraStatus status;
  final Widget? cameraView;
  final String? error;
  final String? unavailableDescription;
  final double? cameraHeight;
  final VoidCallback onTorch;
  final VoidCallback onClose;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return MobileAddressScanCardContent(
      status: status,
      cameraView: cameraView,
      caption: context.l10n.keystoneScanCaption,
      error: error,
      unavailableDescription: unavailableDescription,
      cameraHeight: cameraHeight ?? _keystoneScannerCardHeight,
      onTorch: onTorch,
      onClose: onClose,
      onRetry: onRetry,
      permissionBuilder:
          (context, status, unavailableDescription, onRetry, onClose) =>
              MobileKeystoneScanPermissionCard(
                status: status,
                unavailableDescription: unavailableDescription,
                onRetry: onRetry,
                cameraHeight: cameraHeight ?? _keystoneScannerCardHeight,
              ),
    );
  }
}

class MobileKeystoneScanPermissionCard extends StatelessWidget {
  const MobileKeystoneScanPermissionCard({
    required this.status,
    required this.onRetry,
    this.unavailableDescription,
    this.cameraHeight = _keystoneScannerCardHeight,
    super.key,
  });

  final AddressQrCameraStatus status;
  final String? unavailableDescription;
  final VoidCallback onRetry;
  final double cameraHeight;

  bool get _showsRetry =>
      status == AddressQrCameraStatus.denied ||
      status == AddressQrCameraStatus.restricted ||
      status == AddressQrCameraStatus.unavailable;

  String _title(AppLocalizations l10n) {
    switch (status) {
      case AddressQrCameraStatus.denied:
        return l10n.commonCameraDeniedTitle;
      case AddressQrCameraStatus.restricted:
        return l10n.commonCameraRestrictedTitle;
      case AddressQrCameraStatus.unavailable:
        return l10n.commonCameraUnavailable;
      case AddressQrCameraStatus.requesting:
      case AddressQrCameraStatus.active:
      case AddressQrCameraStatus.loading:
        return l10n.keystoneCameraEnableTitle;
    }
  }

  String _description(AppLocalizations l10n) {
    switch (status) {
      case AddressQrCameraStatus.denied:
        return l10n.commonCameraRequestAgainHint;
      case AddressQrCameraStatus.restricted:
        return l10n.commonCameraRestrictedBody;
      case AddressQrCameraStatus.unavailable:
        return unavailableDescription ?? l10n.keystoneCameraUnavailableBody;
      case AddressQrCameraStatus.requesting:
      case AddressQrCameraStatus.active:
      case AddressQrCameraStatus.loading:
        return l10n.keystoneCameraEnableBody;
    }
  }

  String _retryLabel(AppLocalizations l10n) =>
      status == AddressQrCameraStatus.denied
      ? l10n.commonRequestAgain
      : l10n.commonTryAgain;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SizedBox(
      key: const ValueKey('mobile_keystone_scan_permission_card'),
      height: cameraHeight,
      child: Column(
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(28),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.background.ground,
                  borderRadius: BorderRadius.circular(AppRadii.large),
                  boxShadow: const [
                    BoxShadow(color: Color(0x00000000), blurRadius: 1),
                    BoxShadow(
                      color: Color(0x00000000),
                      blurRadius: 2,
                      offset: Offset(0, 1),
                    ),
                    BoxShadow(
                      color: Color(0x00000000),
                      blurRadius: 4,
                      offset: Offset(0, 2),
                    ),
                  ],
                ),
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.only(
                      left: AppSpacing.s,
                      right: AppSpacing.s,
                      top: AppSpacing.md,
                    ),
                    child: _KeystonePermissionMessage(
                      title: _title(context.l10n),
                      description: _description(context.l10n),
                      denied:
                          status == AddressQrCameraStatus.denied ||
                          status == AddressQrCameraStatus.restricted,
                      action: _showsRetry
                          ? AppButton(
                              key: const ValueKey(
                                'mobile_keystone_scan_retry_button',
                              ),
                              variant: AppButtonVariant.secondary,
                              size: AppButtonSize.medium,
                              minWidth: 96,
                              leading: const AppIcon(AppIcons.renew),
                              onPressed: onRetry,
                              child: Text(_retryLabel(context.l10n)),
                            )
                          : null,
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: _keystoneScannerFooterHeight),
        ],
      ),
    );
  }
}

class _KeystonePermissionMessage extends StatelessWidget {
  const _KeystonePermissionMessage({
    required this.title,
    required this.description,
    required this.denied,
    this.action,
  });

  final String title;
  final String description;
  final bool denied;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            // Requesting sits on the inverse tile, denied on the neutral
            // raised tile (Figma 4654:72631 / 4654:72955) — both theme-aware.
            color: denied
                ? colors.background.raised
                : colors.background.inverse,
            borderRadius: BorderRadius.circular(AppRadii.small),
          ),
          child: Center(
            child: AppIcon(
              AppIcons.cameraDenied,
              size: 24,
              color: denied ? colors.icon.accent : colors.icon.inverse,
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Text(
          title,
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppTypography.bodyLarge.copyWith(
            color: colors.text.accent,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: AppSpacing.xxs),
        for (final (index, line) in description.split('\n').indexed)
          Text(
            line,
            textAlign: TextAlign.center,
            // The first line may wrap: a translation can be longer than the
            // English the design was drawn with. Later lines stay on one line
            // so the card keeps its height.
            maxLines: index == 0 ? 2 : 1,
            softWrap: index == 0,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.bodyMedium.copyWith(
              color: colors.text.secondary,
            ),
          ),
        if (action != null) ...[const SizedBox(height: AppSpacing.md), action!],
      ],
    );
  }
}

/// Scan failure card for errors that end the camera session: a warning tile,
/// a wrapping title with an optional body, and a retry action. It fills the
/// same modal card as the camera so the step keeps its geometry.
class MobileScanErrorCard extends StatelessWidget {
  const MobileScanErrorCard({
    required this.title,
    required this.height,
    required this.retryLabel,
    required this.onRetry,
    this.body,
    this.retryKey,
    this.secondaryAction,
    this.onClose,
    this.retryVariant = AppButtonVariant.secondary,
    super.key,
  });

  final String title;
  final String? body;
  final double? height;
  final Widget? secondaryAction;
  final VoidCallback? onClose;
  final String retryLabel;
  final Key? retryKey;
  final AppButtonVariant retryVariant;

  /// Null disables the retry while the previous camera is still closing.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SizedBox(
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.background.ground,
          borderRadius: BorderRadius.circular(AppRadii.xLarge),
        ),
        child: Stack(
          fit: height == null ? StackFit.loose : StackFit.expand,
          children: [
            Padding(
              padding: EdgeInsets.only(top: onClose == null ? 0 : 56),
              child: Center(
                heightFactor: height == null ? 1 : null,
                child: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.md),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: colors.background.raised,
                            borderRadius: BorderRadius.circular(AppRadii.small),
                          ),
                          child: Center(
                            child: AppIcon(
                              AppIcons.warning,
                              size: 24,
                              color: colors.icon.warning,
                            ),
                          ),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        Text(
                          title,
                          textAlign: TextAlign.center,
                          style: AppTypography.bodyLarge.copyWith(
                            color: colors.text.accent,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (body case final body?) ...[
                          const SizedBox(height: AppSpacing.xxs),
                          Text(
                            body,
                            textAlign: TextAlign.center,
                            style: AppTypography.bodyMedium.copyWith(
                              color: colors.text.secondary,
                            ),
                          ),
                        ],
                        const SizedBox(height: AppSpacing.md),
                        AppButton(
                          key: retryKey,
                          variant: retryVariant,
                          size: AppButtonSize.medium,
                          minWidth: 108,
                          constrainContent: true,
                          growWithContent: true,
                          leading: const AppIcon(AppIcons.renew),
                          onPressed: onRetry,
                          child: Text(retryLabel),
                        ),
                        if (secondaryAction case final action?) ...[
                          const SizedBox(height: AppSpacing.s),
                          action,
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (onClose case final onClose?)
              Positioned(
                top: AppSpacing.base,
                right: AppSpacing.base,
                child: MobileScanCloseButton(
                  onClose: onClose,
                  onErrorCard: true,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

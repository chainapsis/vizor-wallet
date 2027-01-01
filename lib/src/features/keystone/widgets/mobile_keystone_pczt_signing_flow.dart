import '../../../core/navigation/mobile_sidebar_exit.dart';
import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart' show Colors, Icons, TextDecoration;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'scanner_torch.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';

import '../../../../main.dart' show log;
import '../../../core/layout/mobile/mobile_top_nav.dart'
    show kMobilePageMargin, kMobileTopNavHeight;
import '../../../core/layout/mobile/mobile_sticky_bottom_action.dart';
import '../../../core/layout/mobile/mobile_scroll_edge_fades.dart';
import '../../../core/l10n/inline_spans.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/scan_progress_caption.dart';
import '../../../core/zcash/wallet_error_code.dart';
import '../../../rust/api/keystone.dart' as rust_keystone;
import '../../../rust/api/sync.dart' as rust_sync;
import '../../../services/camera_permission_settings.dart';
import '../../../services/qr_scanner.dart';
import '../../address_scan/widgets/mobile_address_scan_view.dart'
    show MobileScanCameraErrorOverlay, MobileScanViewfinderCorners;
import '../services/keystone_qr_sizing.dart';
import 'keystone_pczt_qr_stage.dart';
import 'keystone_prompt_lines.dart';

class MobileKeystonePcztSigningAborted implements Exception {
  const MobileKeystonePcztSigningAborted();
}

class MobileKeystonePcztSigningPayload {
  const MobileKeystonePcztSigningPayload({
    required this.urParts,
    required this.pcztWithProofs,
    this.requestSummary,
    this.nextLabel,
  });

  final List<String> urParts;
  final Future<List<int>> pcztWithProofs;
  final String? requestSummary;
  final String? nextLabel;
}

typedef MobileKeystonePcztPrepare =
    Future<MobileKeystonePcztSigningPayload> Function(
      BuildContext context,
      WidgetRef ref,
    );

typedef MobileKeystonePcztSigned =
    Future<void> Function(
      BuildContext context,
      WidgetRef ref,
      List<int> pcztWithProofs,
      Uint8List signedPczt,
    );

typedef MobileKeystonePcztFriendlyError = String Function(Object error);

typedef MobileKeystonePcztDecoder = Future<Uint8List> Function(List<int> cbor);

typedef MobileKeystonePcztScannerBuilder =
    Widget Function(
      BuildContext context,
      ValueChanged<ScanResult> onComplete,
      ValueChanged<int> onProgress,
      Object? scanSessionResetToken,
    );

enum _SignStage { preparing, showQr, scanning, failed }

const _mobileKeystoneQrFrameSize = 320.0;
const _mobileKeystoneDesignWidth = 393.0;
const _mobileKeystoneDesignHeight = 852.0;
const _mobileKeystoneScanWindowSize = 285.0;
const _mobileKeystoneScanWindowTop = 293.0;
const _mobileKeystoneScanWindowCenterXOffset = 1.0;
const _mobileKeystoneScanCaptionTop = 628.0;
const _mobileKeystoneScanCaptionHeight = 75.0;
const _mobileKeystoneScanCaptionWidth = 263.0;
const _mobileKeystoneScanActionTop = 762.0;
const _mobileKeystoneScanActionInset = AppSpacing.base;
const _mobileKeystoneScanActionSize = 40.0;
const _mobileKeystoneScanMinCaptionGap = 12.0;
const _mobileKeystoneScanMinActionGap = AppSpacing.sm;
const _mobileKeystoneFlashlightIconSize = 30.0;
const _mobileKeystoneQrActionIconSize = 26.0;
const _mobileKeystoneProgressTrackWidth = 196.0;
const _mobileKeystoneStepOneProgress = 0.5;
const _mobileKeystoneStepTwoProgress = 1.0;
const _mobileKeystoneTitleTopGap = AppSpacing.s;
const _mobileKeystoneQrPromptGap = AppSpacing.base;
const _mobileKeystonePromptBlockHeight = 56.0;
const _mobileKeystoneScanProgressHold = Duration(milliseconds: 360);
const _mobileKeystoneLightText = Color(0xFFFFFFFF);
const _mobileKeystoneOrange = Color(0xFFF98F0E);

/// Thrown by a [MobileKeystonePcztDecoder] for a reply to another request. The
/// user can scan again.
class KeystoneReplyMismatch implements Exception {
  const KeystoneReplyMismatch(this.cause);

  final Object cause;

  @override
  String toString() => 'KeystoneReplyMismatch: $cause'; // l10n-ignore: goes to the log
}

/// Shared mobile Keystone PCZT round trip.
///
/// Callers own domain-specific PCZT creation and broadcast; this widget owns the
/// common mobile UX: animated transaction QR, camera scan for the signed PCZT,
/// decode, and waiting for the locally-proved PCZT clone.
class MobileKeystonePcztSigningFlow extends ConsumerStatefulWidget {
  const MobileKeystonePcztSigningFlow({
    required this.title,
    required this.description,
    required this.preparePczt,
    required this.onSigned,
    required this.friendlyError,
    this.failedTitle,
    this.keyPrefix = 'mobile_keystone_sign',
    this.readingSignatureLabel,
    this.finalizingSignatureLabel,
    this.scanCaption,
    this.stepOneProgress = _mobileKeystoneStepOneProgress,
    this.stepTwoProgress = _mobileKeystoneStepTwoProgress,
    this.logTag = 'MobileKeystonePcztSigningFlow',
    this.onCancel,
    this.signedPcztDecoder,
    this.scannerBuilder,
    this.expectedSignedUrType = 'zcash-pczt',
    this.unexpectedUrMessage,
    this.recoverSignedCallbackErrorInScanner = false,
    this.signingContextLabel,
    this.requestDetails,
    this.requestAuxiliaryActionLabel,
    this.onRequestAuxiliaryAction,
    this.showCancelAction = true,
    this.allowQrContentScrolling = true,
    this.wholePixelModules = true,
    this.minimumQrModulePixels = 3,
    this.forceScannerActiveForTesting = false,
    this.startInScannerForTesting = false,
    this.onScanWindowForTesting,
    super.key,
  });

  final String title;
  final String? failedTitle;
  final String description;
  final String keyPrefix;
  final String? readingSignatureLabel;
  final String? finalizingSignatureLabel;
  final String? scanCaption;
  final double stepOneProgress;
  final double stepTwoProgress;
  final String logTag;
  final VoidCallback? onCancel;
  final MobileKeystonePcztPrepare preparePczt;
  final MobileKeystonePcztSigned onSigned;
  final MobileKeystonePcztFriendlyError friendlyError;
  final MobileKeystonePcztDecoder? signedPcztDecoder;
  final MobileKeystonePcztScannerBuilder? scannerBuilder;
  final String expectedSignedUrType;
  final String? unexpectedUrMessage;
  final bool recoverSignedCallbackErrorInScanner;
  final String? signingContextLabel;
  final Widget? requestDetails;
  final String? requestAuxiliaryActionLabel;
  final VoidCallback? onRequestAuxiliaryAction;
  final bool showCancelAction;

  /// Scroll the title, request details, and QR together while keeping actions
  /// visible, including when system text scaling enlarges the request details.
  final bool allowQrContentScrolling;
  final bool wholePixelModules;

  /// The minimum physical pitch, calculated from this request's QR versions.
  final int? minimumQrModulePixels;
  final bool forceScannerActiveForTesting;
  final bool startInScannerForTesting;
  final ValueChanged<Rect>? onScanWindowForTesting;

  @override
  ConsumerState<MobileKeystonePcztSigningFlow> createState() =>
      _MobileKeystonePcztSigningFlowState();
}

class _MobileKeystonePcztSigningFlowState
    extends ConsumerState<MobileKeystonePcztSigningFlow>
    with WidgetsBindingObserver {
  var _stage = _SignStage.preparing;
  String? _error;
  bool _canRetryRequest = false;
  String? _requestSummary;
  String? _nextLabel;
  List<String> _urParts = const [];
  KeystoneQrSizing? _qrSizing;
  List<int>? _pcztWithProofs;
  bool _proofsFailed = false;
  bool _decoding = false;
  bool _restartCameraOnResume = false;
  bool _scanProgressStarted = false;
  int _scanProgress = 0;
  int _scanSessionResetToken = 0;
  String? _scanHint;

  MobileScannerController? _scanController;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_preparePczt());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    if (!_restartCameraOnResume) return;
    _restartCameraOnResume = false;
    unawaited(_restartCameraAfterSettings());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_scanController?.dispose());
    super.dispose();
  }

  Future<void> _preparePczt() async {
    try {
      final payload = await widget.preparePczt(context, ref);
      if (!mounted) return;
      setState(() {
        _stage = widget.startInScannerForTesting
            ? _SignStage.scanning
            : _SignStage.showQr;
        _urParts = payload.urParts;
        _requestSummary = payload.requestSummary;
        _nextLabel = payload.nextLabel;
        _qrSizing =
            !widget.wholePixelModules && widget.minimumQrModulePixels == null
            ? null
            : KeystoneQrSizing.fromParts(_urParts);
        _error = null;
        if (widget.startInScannerForTesting) _ensureScanController();
      });
      unawaited(_waitForProofs(payload.pcztWithProofs));
    } on MobileKeystonePcztSigningAborted {
      if (!mounted) return;
      _dismiss();
    } catch (e, st) {
      log('${widget.logTag}._preparePczt: ERROR: $e\n$st');
      if (!mounted) return;
      setState(() {
        _canRetryRequest =
            walletErrorCode(e) ==
            rust_sync.ApiWalletErrorCode.retryAfterRecovery;
        _stage = _SignStage.failed;
        _error = widget.friendlyError(e);
      });
    }
  }

  Future<void> _waitForProofs(Future<List<int>> pcztWithProofs) async {
    try {
      final proofs = await pcztWithProofs;
      if (!mounted) return;
      setState(() => _pcztWithProofs = proofs);
    } catch (e, st) {
      log('${widget.logTag}._waitForProofs: ERROR: $e\n$st');
      if (!mounted) return;
      setState(() {
        _proofsFailed = true;
        _stage = _SignStage.failed;
        _error = widget.friendlyError(e);
      });
    }
  }

  void _retryRequest() {
    if (!_canRetryRequest) return;
    setState(() {
      _canRetryRequest = false;
      _stage = _SignStage.preparing;
      _error = null;
    });
    unawaited(_preparePczt());
  }

  void _startScanning() {
    _ensureScanController();
    setState(() {
      _stage = _SignStage.scanning;
      _scanHint = null;
      _scanProgressStarted = false;
      _scanProgress = 0;
    });
  }

  void _ensureScanController() {
    _scanController ??= MobileScannerController(
      facing: CameraFacing.back,
      formats: QrScanner.formats,
      detectionSpeed: QrScanner.detectionSpeed,
    );
  }

  void _handleScanProgress(int progress) {
    final clamped = progress.clamp(0, 100);
    if (!mounted ||
        (_scanProgressStarted &&
            _scanProgress == clamped &&
            _scanHint == null)) {
      return;
    }
    setState(() {
      _scanProgressStarted = true;
      _scanProgress = clamped;
      _scanHint = null;
    });
  }

  Future<void> _handleScanComplete(ScanResult result) async {
    if (_decoding || _stage != _SignStage.scanning) return;
    setState(() {
      _decoding = true;
      _scanProgressStarted = true;
      _scanProgress = 100;
      _scanHint = null;
    });
    await Future<void>.delayed(_mobileKeystoneScanProgressHold);
    if (!mounted || _stage != _SignStage.scanning) return;
    setState(() {
      _scanProgressStarted = false;
      _scanHint =
          widget.readingSignatureLabel ?? context.l10n.commonReadingSignature;
    });

    late final Uint8List signedPczt;
    try {
      final decoder = widget.signedPcztDecoder ?? _decodeSignedPcztFromCbor;
      signedPczt = await decoder(result.data);
    } catch (e, st) {
      log('${widget.logTag}: signed PCZT decode error: $e\n$st');
      if (!mounted) return;
      setState(() {
        _decoding = false;
        _scanSessionResetToken++;
        _scanProgressStarted = false;
        _scanProgress = 0;
        _scanHint = e is KeystoneReplyMismatch
            ? context.l10n.commonThisQRCodeDoesNotMatch
            : context.l10n.commonThisQRCodeCouldNotBe;
      });
      return;
    }

    while (mounted && _pcztWithProofs == null && !_proofsFailed) {
      if (_stage == _SignStage.failed) break;
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }

    final pcztWithProofs = _pcztWithProofs;
    if (!mounted) return;
    if (pcztWithProofs == null) {
      setState(() {
        _decoding = false;
        _stage = _SignStage.failed;
        _error ??= context.l10n.commonKeystoneSigningCouldNotBePrepared;
      });
      return;
    }

    final finalizingLabel = widget.finalizingSignatureLabel;
    if (finalizingLabel != null) {
      setState(() => _scanHint = finalizingLabel);
    }

    try {
      await widget.onSigned(context, ref, pcztWithProofs, signedPczt);
    } catch (e, st) {
      log('${widget.logTag}._onSigned: ERROR: $e\n$st');
      if (!mounted) return;
      if (widget.recoverSignedCallbackErrorInScanner) {
        setState(() {
          _decoding = false;
          _scanSessionResetToken++;
          _scanProgressStarted = false;
          _scanProgress = 0;
          _scanHint = widget.friendlyError(e);
        });
        return;
      }
      _stopScannerIfActive();
      setState(() {
        _decoding = false;
        _stage = _SignStage.failed;
        _error = widget.friendlyError(e);
      });
    }
  }

  void _handleDecodeError(Object error) {
    if (!mounted || _decoding) return;
    final message = isUnexpectedUrTypeError(error)
        ? widget.unexpectedUrMessage ??
              context.l10n.commonOpenTheSignedTransactionQROn
        : context.l10n.commonKeepQrSteady;
    if (_scanHint == message && !_scanProgressStarted) return;
    setState(() {
      _scanHint = message;
      _scanProgressStarted = false;
      _scanProgress = 0;
    });
  }

  void _cancel() {
    if (_decoding) return;
    _dismiss();
  }

  void _dismiss() {
    final onCancel = widget.onCancel;
    if (onCancel != null) {
      onCancel();
      return;
    }
    context.pop();
  }

  void _backToQr() {
    if (_decoding) return;
    _stopScannerIfActive();
    setState(() {
      _stage = _SignStage.showQr;
      _scanHint = null;
      _scanProgressStarted = false;
      _scanProgress = 0;
      _scanSessionResetToken++;
    });
  }

  Future<void> _openCameraSettings() async {
    _restartCameraOnResume = true;
    final opened = await CameraPermissionSettings.open();
    if (!opened) {
      _restartCameraOnResume = false;
      log('${widget.logTag}: failed to open camera permission settings');
    }
  }

  Future<void> _restartCameraAfterSettings() async {
    final scanController = _scanController;
    if (scanController == null ||
        !QrScanner.isAvailable ||
        scanController.value.isStarting ||
        scanController.value.isRunning) {
      return;
    }

    try {
      await scanController.start();
    } catch (e, st) {
      log('${widget.logTag}: camera settings return retry error: $e\n$st');
    }
  }

  void _stopScannerIfActive() {
    final scanController = _scanController;
    if (scanController == null) return;
    // Also stop a controller that is still starting: tapping back-to-QR right
    // after entering Step 2 would otherwise leave the camera finishing its
    // start in the background, active on the QR page until the flow disposes.
    if (!scanController.value.isRunning && !scanController.value.isStarting) {
      return;
    }
    unawaited(
      scanController.stop().catchError((Object e, StackTrace st) {
        log(
          '${widget.logTag}: scanner stop error after signing failure: $e\n$st',
        );
      }),
    );
  }

  Future<void> _toggleTorchIfRunning() async {
    final scanController = _scanController;
    if (scanController == null) return;
    try {
      await scanController.toggleTorch();
    } catch (e, st) {
      log('${widget.logTag}: flashlight toggle error: $e\n$st');
    }
  }

  ValueKey<String> _key(String suffix) {
    return ValueKey('${widget.keyPrefix}_$suffix');
  }

  double get _activeProgress {
    return switch (_stage) {
      _SignStage.scanning => widget.stepTwoProgress,
      _ => widget.stepOneProgress,
    };
  }

  @override
  Widget build(BuildContext context) {
    final child = _stage == _SignStage.scanning
        ? _buildScannerPage()
        : _buildQrPage();
    return MobileSidebarExitScope(
      canNavigate: !_decoding,
      child: PopScope<void>(
        canPop: !_decoding,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _cancel();
        },
        child: DefaultTextStyle.merge(
          style: const TextStyle(decoration: TextDecoration.none),
          child: SizedBox.expand(key: _key('screen'), child: child),
        ),
      ),
    );
  }

  Widget _buildQrPage() {
    final actionEnabled = _stage == _SignStage.showQr;
    final isPreparing = _stage == _SignStage.preparing;
    final isFailed = _stage == _SignStage.failed;
    final title = isFailed
        ? widget.failedTitle ?? widget.title
        : context.l10n.commonStepOneOfTwo;
    final subtitle = isFailed
        ? context.l10n.keystoneTryAgainWithKeystone
        : context.l10n.commonScanWithKeystone;
    final message = isPreparing
        ? context.l10n.commonLoadingQRCode
        : isFailed
        ? _error ?? widget.friendlyError(StateError('Keystone signing failed.'))
        : null;
    return MobileSigningRequest(
      title: title,
      subtitle: subtitle,
      message: message,
      isFailed: isFailed,
      keyPrefix: widget.keyPrefix,
      progress: _activeProgress,
      onCancel: _cancel,
      onNext: _canRetryRequest
          ? _retryRequest
          : actionEnabled
          ? _startScanning
          : null,
      nextLabel: _canRetryRequest ? context.l10n.commonRetry : _nextLabel,
      sizing: _qrSizing,
      qrBuilder: (size) => _buildQrFrame(frameSize: size),
      minimumQrModulePixels: widget.minimumQrModulePixels,
      wholePixelModules: widget.wholePixelModules,
      allowQrContentScrolling: widget.allowQrContentScrolling,
      signingContextLabel: widget.signingContextLabel,
      requestDetails: _requestSummary != null && actionEnabled
          ? Text(
              _requestSummary!,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                color: context.colors.text.primary,
              ),
            )
          : widget.requestDetails,
      requestAuxiliaryActionLabel: widget.requestAuxiliaryActionLabel,
      onRequestAuxiliaryAction: widget.onRequestAuxiliaryAction,
      showCancelAction: widget.showCancelAction,
    );
  }

  Widget _buildQrFrame({required double frameSize}) {
    final showPlaceholder =
        _stage == _SignStage.preparing ||
        (_stage == _SignStage.failed && _urParts.isEmpty);
    if (showPlaceholder) {
      return ClipRRect(
        key: _key('qr_frame'),
        borderRadius: BorderRadius.circular(24),
        child: SizedBox.square(
          dimension: frameSize,
          child: _MobileKeystoneQrPlaceholder(
            key: _key('qr_placeholder'),
            size: frameSize,
          ),
        ),
      );
    }

    return ColoredBox(
      key: _key('qr_frame'),
      color: Colors.white,
      child: SizedBox.square(
        dimension: frameSize,
        child: _buildQrContent(size: frameSize),
      ),
    );
  }

  Widget _buildQrContent({required double size}) {
    if (_stage == _SignStage.preparing ||
        (_stage == _SignStage.failed && _urParts.isEmpty)) {
      return _MobileKeystoneQrPlaceholder(
        key: _key('qr_placeholder'),
        size: size,
      );
    }

    return KeystonePcztQrStage(
      key: _key('qr_stage'),
      phase: switch (_stage) {
        _SignStage.showQr => KeystonePcztQrStagePhase.ready,
        _SignStage.failed => KeystonePcztQrStagePhase.ready,
        _ => KeystonePcztQrStagePhase.preparing,
      },
      urParts: _urParts,
      error: null,
      size: size,
      scanOptimized: true,
      wholePixelModules: widget.wholePixelModules,
      quietZone: widget.wholePixelModules
          ? null
          : const PrettyQrQuietZone.modules(3),
    );
  }

  Widget _buildScannerPage() {
    final scanController = _scanController;
    if (scanController == null) return const SizedBox.shrink();
    final scanSessionResetToken = (_stage, _scanSessionResetToken);

    return MobileSigningScanner(
      keyPrefix: widget.keyPrefix,
      progress: _activeProgress,
      onCancel: _cancel,
      subtitle: context.l10n.commonConfirmWithKeystone,
      signingContextLabel: widget.signingContextLabel,
      caption: _scannerCaption,
      percent: _showScannerProgressCaption ? _scanProgress : null,
      torchState: widget.forceScannerActiveForTesting ? null : scanController,
      onToggleTorch: () => unawaited(_toggleTorchIfRunning()),
      onShowQr: _decoding ? null : _backToQr,
      preview: (context, scanWindow) {
        assert(() {
          widget.onScanWindowForTesting?.call(scanWindow);
          return true;
        }());
        return widget.scannerBuilder?.call(
              context,
              (result) => unawaited(_handleScanComplete(result)),
              _handleScanProgress,
              scanSessionResetToken,
            ) ??
            AnimatedUrScannerView(
              controller: scanController,
              expectedUrType: widget.expectedSignedUrType,
              scanSessionResetToken: scanSessionResetToken,
              // Constrain detection to the visible viewfinder (this full-screen
              // scanner's viewfinder is positioned, not centred), so a QR is
              // only accepted when aimed at the bracket.
              scanWindow: scanWindow,
              errorBuilder: (context, error) => const SizedBox.shrink(),
              onProgress: _handleScanProgress,
              onDecodeError: _handleDecodeError,
              onComplete: (result) => unawaited(_handleScanComplete(result)),
            );
      },
      errorOverlay: widget.forceScannerActiveForTesting
          ? null
          : (viewfinderSize) => MobileScanCameraErrorOverlay(
              controller: scanController,
              maxWidth: viewfinderSize,
              permissionDeniedMessage: context.l10n.keystoneCameraOffAllow,
              unavailableMessage: context.l10n.commonCameraUnavailableNow,
              onOpenSettings: _openCameraSettings,
            ),
    );
  }

  String get _scannerCaption {
    final l10n = context.l10n;
    if (_decoding) {
      return _scanHint ??
          widget.readingSignatureLabel ??
          l10n.commonReadingSignature;
    }
    if (_scanHint != null) return _scanHint!;
    return widget.scanCaption ?? l10n.keystoneScanCaptionConfirm;
  }

  bool get _showScannerProgressCaption =>
      _scanHint == null && _scanProgressStarted;
}

class MobileSigningRequest extends StatelessWidget {
  const MobileSigningRequest({
    this.qrAction,
    this.fillQrSurface = false,
    required this.keyPrefix,
    required this.progress,
    required this.onCancel,
    required this.subtitle,
    this.signingContextLabel,
    required this.title,
    this.message,
    required this.isFailed,
    this.onNext,
    this.nextLabel,
    this.sizing,
    required this.qrBuilder,
    this.minimumQrModulePixels,
    required this.wholePixelModules,
    required this.allowQrContentScrolling,
    this.requestDetails,
    this.requestAuxiliaryActionLabel,
    this.onRequestAuxiliaryAction,
    required this.showCancelAction,
    super.key,
  });
  final String keyPrefix;
  final double progress;
  final VoidCallback onCancel;
  final String subtitle;
  final String? signingContextLabel;
  final String title;
  final String? message;
  final bool isFailed;
  final VoidCallback? onNext;
  final String? nextLabel;
  final KeystoneQrSizing? sizing;
  final Widget Function(double) qrBuilder;
  final Widget? qrAction;
  final bool fillQrSurface;
  final int? minimumQrModulePixels;
  final bool wholePixelModules;
  final bool allowQrContentScrolling;
  final Widget? requestDetails;
  final String? requestAuxiliaryActionLabel;
  final VoidCallback? onRequestAuxiliaryAction;
  final bool showCancelAction;
  ValueKey<String> _key(String suffix) => ValueKey('${keyPrefix}_$suffix');

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final header = Column(
      children: [
        const SizedBox(height: _mobileKeystoneTitleTopGap),
        _KeystoneSigningTitle(
          title: title,
          subtitle: subtitle,
          titleColor: colors.text.accent,
          subtitleColor: colors.text.accent,
        ),
        if (signingContextLabel != null) ...[
          const SizedBox(height: AppSpacing.xxs),
          _KeystoneSigningContextBadge(
            label: signingContextLabel!,
            foreground: colors.text.accent,
            background: colors.background.neutralSubtleOpacity,
          ),
        ],
        if (requestDetails != null) ...[
          const SizedBox(height: AppSpacing.xs),
          requestDetails!,
        ],
      ],
    );

    Widget qrRegion(double width, double height, {double? viewportHeight}) {
      final availableForQr =
          height -
          _mobileKeystoneQrPromptGap -
          _mobileKeystonePromptBlockHeight;
      final minimumSize = minimumQrModulePixels;
      final minimumLogicalSize = minimumSize == null
          ? 120.0
          : math
                .min(
                  math.min(width, viewportHeight ?? height),
                  math.max(
                    120.0,
                    sizing?.minimumSize(
                          MediaQuery.devicePixelRatioOf(context),
                          pixelsPerModule: minimumSize,
                        ) ??
                        120.0,
                  ),
                )
                .clamp(0.0, _mobileKeystoneQrFrameSize);
      var frameSize = math
          .min(_mobileKeystoneQrFrameSize, math.min(width, availableForQr))
          .clamp(minimumLogicalSize, _mobileKeystoneQrFrameSize)
          .toDouble();
      if (fillQrSurface && allowQrContentScrolling) {
        // Hold the square and its controls still while live frames change
        // density. The renderer still snaps modules to whole physical pixels.
        frameSize = math.min(360.0, math.min(width, viewportHeight ?? height));
      } else if (wholePixelModules &&
          allowQrContentScrolling &&
          sizing != null) {
        // Spend scrollable room on the next whole-pixel pitch rather than
        // paying for the wider border by making the data pattern smaller.
        frameSize = math.min(
          math.min(width, viewportHeight ?? height),
          sizing!.sizePreservingPattern(
            frameSize,
            MediaQuery.devicePixelRatioOf(context),
          ),
        );
      }
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            qrBuilder(frameSize),
            if (qrAction case final action?) ...[
              const SizedBox(height: AppSpacing.xs),
              action,
            ],
            const SizedBox(height: _mobileKeystoneQrPromptGap),
            if (message != null)
              _KeystoneSigningPromptText(
                text: message!,
                color: isFailed ? colors.text.destructive : colors.text.primary,
              )
            else
              _KeystoneScanPrompt(color: colors.text.primary),
          ],
        ),
      );
    }

    // Camera-facing modules and their quiet zone must remain solid while scrolling.
    return MobileScrollEdgeFades.off(
      child: ColoredBox(
        color: colors.background.window,
        child: SafeArea(
          child: Column(
            children: [
              // Warm the flutter_svg cache for the scanner's return-to-QR icon
              // while Step 1 is on screen. It is an async SvgPicture.asset (unlike
              // the flashlight's synchronous font glyph), so without this it paints
              // blank on the first, uncached frame of Step 2 and looks "missing".
              const Offstage(
                child: AppIcon(
                  AppIcons.qr,
                  size: _mobileKeystoneQrActionIconSize,
                ),
              ),
              _KeystoneSigningTopNav(
                color: colors.icon.accent,
                trackColor: colors.background.overlay,
                fillColor: colors.background.inverse,
                progress: progress,
                trackKey: _key('progress_track'),
                fillKey: _key('progress_fill'),
                onBack: onCancel,
              ),
              if (allowQrContentScrolling)
                Expanded(
                  child: CustomScrollView(
                    slivers: [
                      SliverToBoxAdapter(child: header),
                      SliverLayoutBuilder(
                        builder: (context, constraints) => SliverFillRemaining(
                          hasScrollBody: false,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: kMobilePageMargin,
                            ),
                            child: qrRegion(
                              constraints.crossAxisExtent -
                                  2 * kMobilePageMargin,
                              constraints.viewportMainAxisExtent -
                                  constraints.precedingScrollExtent,
                              viewportHeight:
                                  constraints.viewportMainAxisExtent,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              else ...[
                header,
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: kMobilePageMargin,
                    ),
                    child: LayoutBuilder(
                      builder: (context, constraints) =>
                          qrRegion(constraints.maxWidth, constraints.maxHeight),
                    ),
                  ),
                ),
              ],
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  kMobilePageMargin,
                  0,
                  kMobilePageMargin,
                  kMobileFooterGap,
                ),
                child: Column(
                  key: _key('actions'),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    AppButton(
                      key: _key('get_signature'),
                      expand: true,
                      constrainContent: allowQrContentScrolling,
                      growWithContent: allowQrContentScrolling,
                      onPressed: onNext,
                      trailing: const AppIcon(
                        AppIcons.chevronForward,
                        size: 20,
                      ),
                      child: Text(nextLabel ?? context.l10n.commonNextStep),
                    ),
                    if (requestAuxiliaryActionLabel != null &&
                        onRequestAuxiliaryAction != null) ...[
                      const SizedBox(height: AppSpacing.s),
                      AppButton(
                        key: _key('auxiliary_action'),
                        expand: true,
                        constrainContent: true,
                        growWithContent: allowQrContentScrolling,
                        variant: AppButtonVariant.secondary,
                        onPressed: onRequestAuxiliaryAction,
                        child: Text(requestAuxiliaryActionLabel!),
                      ),
                    ],
                    if (showCancelAction) ...[
                      const SizedBox(height: AppSpacing.s),
                      AppButton(
                        key: _key('cancel'),
                        expand: true,
                        variant: AppButtonVariant.ghost,
                        onPressed: onCancel,
                        child: Text(context.l10n.commonCancel),
                      ),
                    ],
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

class MobileSigningScanner extends StatelessWidget {
  const MobileSigningScanner({
    required this.keyPrefix,
    required this.progress,
    required this.onCancel,
    required this.subtitle,
    this.signingContextLabel,
    required this.caption,
    this.percent,
    this.torchState,
    this.onToggleTorch,
    this.onShowQr,
    this.errorOverlay,
    required this.preview,
    super.key,
  });
  final String keyPrefix;
  final double progress;
  final VoidCallback onCancel;
  final String subtitle;
  final String? signingContextLabel;
  final String caption;
  final int? percent;
  final ValueListenable<MobileScannerState>? torchState;
  final VoidCallback? onToggleTorch;
  final VoidCallback? onShowQr;
  final Widget Function(double)? errorOverlay;
  final Widget Function(BuildContext, Rect) preview;
  ValueKey<String> _key(String suffix) => ValueKey('${keyPrefix}_$suffix');

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      key: _key('scanner_card'),
      color: Colors.black,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final topInset = MediaQuery.paddingOf(context).top;
          // Reserve the header block drawn above the scanner (top nav + Step
          // title + subtitle) so the viewfinder never tucks under it on short
          // screens.
          final headerReserve =
              topInset +
              kMobileTopNavHeight +
              _mobileKeystoneTitleTopGap +
              (AppTypography.displayLarge.fontSize ?? 40) *
                  (AppTypography.displayLarge.height ?? 1) +
              AppSpacing.s +
              (AppTypography.bodyLarge.fontSize ?? 18) *
                  (AppTypography.bodyLarge.height ?? 1) +
              (signingContextLabel == null ? 0 : 30);
          // Space reserved for the caption + action row below the viewfinder.
          const chromeReserve =
              _mobileKeystoneScanMinCaptionGap +
              _mobileKeystoneScanCaptionHeight +
              _mobileKeystoneScanMinActionGap +
              _mobileKeystoneScanActionSize +
              AppSpacing.xxs;
          // Shrink the viewfinder on short screens so it clears the header and
          // still leaves room for the caption/action below it. Tall screens
          // keep the full design size.
          final viewfinderSize = math
              .min(
                _mobileKeystoneScanWindowSize,
                constraints.maxHeight - headerReserve - chromeReserve,
              )
              .clamp(160.0, _mobileKeystoneScanWindowSize)
              .toDouble();
          final rawViewfinderLeft =
              ((constraints.maxWidth - viewfinderSize) / 2) +
              _mobileKeystoneScanWindowCenterXOffset;
          final captionLeft =
              (constraints.maxWidth - _mobileKeystoneScanCaptionWidth) / 2;
          final actionInset =
              ((constraints.maxWidth - _mobileKeystoneDesignWidth) / 2) +
              _mobileKeystoneScanActionInset;
          final viewfinderLeft = rawViewfinderLeft
              .clamp(0.0, math.max(0.0, constraints.maxWidth - viewfinderSize))
              .toDouble();
          final desiredViewfinderTop = _scannerTopFor(
            constraints,
            designTop: _mobileKeystoneScanWindowTop,
            height: viewfinderSize,
          );
          final desiredCaptionTop = _scannerTopFor(
            constraints,
            designTop: _mobileKeystoneScanCaptionTop,
            height: _mobileKeystoneScanCaptionHeight,
          );
          final desiredActionTop = _scannerTopFor(
            constraints,
            designTop: _mobileKeystoneScanActionTop,
            height: _mobileKeystoneScanActionSize,
          );
          final maxActionTop = math.max(
            0.0,
            constraints.maxHeight -
                _mobileKeystoneScanActionSize -
                AppSpacing.xxs,
          );
          final maxViewfinderTop = math.max(
            0.0,
            maxActionTop -
                _mobileKeystoneScanMinActionGap -
                _mobileKeystoneScanCaptionHeight -
                _mobileKeystoneScanMinCaptionGap -
                viewfinderSize,
          );
          final viewfinderTop = desiredViewfinderTop
              .clamp(
                math.min(headerReserve, maxViewfinderTop),
                maxViewfinderTop,
              )
              .toDouble();
          final minCaptionTop =
              viewfinderTop + viewfinderSize + _mobileKeystoneScanMinCaptionGap;
          final maxCaptionTop = math.max(
            minCaptionTop,
            maxActionTop -
                _mobileKeystoneScanMinActionGap -
                _mobileKeystoneScanCaptionHeight,
          );
          final captionTop = desiredCaptionTop
              .clamp(minCaptionTop, maxCaptionTop)
              .toDouble();
          final actionTop = math
              .max(
                desiredActionTop,
                captionTop +
                    _mobileKeystoneScanCaptionHeight +
                    _mobileKeystoneScanMinActionGap,
              )
              .clamp(0.0, maxActionTop)
              .toDouble();
          final scanWindow = Rect.fromLTWH(
            viewfinderLeft,
            viewfinderTop,
            viewfinderSize,
            viewfinderSize,
          );
          final scannerView = preview(context, scanWindow);

          return Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(child: scannerView),
              _KeystoneScannerScrim(
                holeRect: scanWindow,
                holeKey: _key('scan_scrim_hole'),
              ),
              Positioned(
                left: viewfinderLeft,
                top: viewfinderTop,
                width: viewfinderSize,
                height: viewfinderSize,
                child: SizedBox(
                  key: _key('scan_viewfinder'),
                  width: viewfinderSize,
                  height: viewfinderSize,
                  child: const MobileScanViewfinderCorners(
                    cornerLength: 60,
                    cornerRadius: 32,
                    strokeWidth: 6,
                  ),
                ),
              ),
              if (errorOverlay != null) errorOverlay!(viewfinderSize),
              SafeArea(
                child: Column(
                  children: [
                    _KeystoneSigningTopNav(
                      color: _mobileKeystoneLightText,
                      trackColor: _mobileKeystoneLightText.withValues(
                        alpha: 0.32,
                      ),
                      fillColor: _mobileKeystoneLightText,
                      progress: progress,
                      trackKey: _key('progress_track'),
                      fillKey: _key('progress_fill'),
                      onBack: onCancel,
                    ),
                    SizedBox(
                      height: math.max(
                        0,
                        viewfinderTop - topInset - kMobileTopNavHeight,
                      ),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.topCenter,
                        child: SizedBox(
                          width: constraints.maxWidth,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const SizedBox(
                                height: _mobileKeystoneTitleTopGap,
                              ),
                              _KeystoneSigningTitle(
                                title: context.l10n.commonStepTwoOfTwo,
                                subtitle: subtitle,
                                titleColor: _mobileKeystoneLightText,
                                subtitleColor: _mobileKeystoneLightText,
                              ),
                              if (signingContextLabel != null) ...[
                                const SizedBox(height: AppSpacing.xxs),
                                _KeystoneSigningContextBadge(
                                  label: signingContextLabel!,
                                  foreground: _mobileKeystoneLightText,
                                  background: _mobileKeystoneLightText
                                      .withValues(alpha: 0.16),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Positioned(
                left: captionLeft.clamp(
                  AppSpacing.sm,
                  math.max(
                    AppSpacing.sm,
                    constraints.maxWidth -
                        _mobileKeystoneScanCaptionWidth -
                        AppSpacing.sm,
                  ),
                ),
                top: captionTop,
                width: _mobileKeystoneScanCaptionWidth,
                child: SizedBox(
                  key: _key('scan_caption'),
                  width: _mobileKeystoneScanCaptionWidth,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: actionTop - captionTop,
                    ),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: SizedBox(
                        width: MediaQuery.textScalerOf(
                          context,
                        ).scale(_mobileKeystoneScanCaptionWidth),
                        child: percent != null
                            ? ScanProgressCaption(
                                percent: percent!,
                                builder: (text) => _KeystoneSigningPromptText(
                                  text: text,
                                  color: _mobileKeystoneLightText,
                                  maxLines: 3,
                                ),
                              )
                            : _KeystoneSigningPromptText(
                                text: caption,
                                color: _mobileKeystoneLightText,
                              ),
                      ),
                    ),
                  ),
                ),
              ),
              if (onToggleTorch != null)
                Positioned(
                  top: actionTop,
                  left: actionInset.clamp(
                    AppSpacing.sm,
                    math.max(
                      AppSpacing.sm,
                      constraints.maxWidth -
                          (AppSpacing.sm * 2) -
                          _mobileKeystoneScanActionSize,
                    ),
                  ),
                  child: ScannerTorch(
                    state: torchState,
                    child: _KeystoneScannerIconButton(
                      controlKey: _key('flashlight_action'),
                      semanticLabel: context.l10n.commonToggleFlashlight,
                      onTap: onToggleTorch,
                      child: const Icon(
                        Icons.flashlight_on_outlined,
                        color: _mobileKeystoneLightText,
                        size: _mobileKeystoneFlashlightIconSize,
                      ),
                    ),
                  ),
                ),
              Positioned(
                top: actionTop,
                right: actionInset.clamp(
                  AppSpacing.sm,
                  math.max(
                    AppSpacing.sm,
                    constraints.maxWidth -
                        (AppSpacing.sm * 2) -
                        _mobileKeystoneScanActionSize,
                  ),
                ),
                child: _KeystoneScannerIconButton(
                  controlKey: _key('qr_action'),
                  semanticLabel: context.l10n.commonShowTransactionQR,
                  onTap: onShowQr,
                  child: AppIcon(
                    AppIcons.qr,
                    color: _mobileKeystoneLightText.withValues(
                      alpha: onShowQr == null ? 0.4 : 1,
                    ),
                    size: _mobileKeystoneQrActionIconSize,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  double _scannerTopFor(
    BoxConstraints constraints, {
    required double designTop,
    required double height,
  }) {
    final scaledTop =
        designTop * (constraints.maxHeight / _mobileKeystoneDesignHeight);
    return scaledTop.clamp(
      0.0,
      math.max(0.0, constraints.maxHeight - height - AppSpacing.xxs),
    );
  }
}

class _MobileKeystoneQrPlaceholder extends StatefulWidget {
  const _MobileKeystoneQrPlaceholder({required this.size, super.key});

  final double size;

  @override
  State<_MobileKeystoneQrPlaceholder> createState() =>
      _MobileKeystoneQrPlaceholderState();
}

class _MobileKeystoneQrPlaceholderState
    extends State<_MobileKeystoneQrPlaceholder>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        const base = Color(0x26E1E1E1);
        const highlight = Color(0xFFD4D4D4);
        final bandHeight = widget.size * 0.78;
        final travel = widget.size + bandHeight * 2;
        final top = -bandHeight + travel * _controller.value;
        return SizedBox(
          width: widget.size,
          height: widget.size,
          child: Stack(
            fit: StackFit.expand,
            children: [
              const DecoratedBox(
                decoration: BoxDecoration(color: Color(0x40FFFFFF)),
              ),
              Positioned(
                left: 0,
                right: 0,
                top: top,
                height: bandHeight,
                child: const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [base, highlight, base],
                      stops: [0, 0.5, 1],
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _KeystoneSigningTopNav extends StatelessWidget {
  const _KeystoneSigningTopNav({
    required this.color,
    required this.trackColor,
    required this.fillColor,
    required this.progress,
    required this.onBack,
    this.trackKey,
    this.fillKey,
  });

  final Color color;
  final Color trackColor;
  final Color fillColor;
  final double progress;
  final VoidCallback onBack;
  final Key? trackKey;
  final Key? fillKey;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: kMobileTopNavHeight,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Center(
            child: SizedBox(
              key: trackKey,
              width: _mobileKeystoneProgressTrackWidth,
              height: 6,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: trackColor,
                  borderRadius: BorderRadius.circular(AppRadii.full),
                ),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FractionallySizedBox(
                    widthFactor: progress.clamp(0.0, 1.0).toDouble(),
                    heightFactor: 1,
                    child: DecoratedBox(
                      key: fillKey,
                      decoration: BoxDecoration(
                        color: fillColor,
                        borderRadius: BorderRadius.circular(AppRadii.full),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: AppSpacing.s,
            child: Semantics(
              label: context.l10n.commonBack,
              button: true,
              excludeSemantics: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onBack,
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: Center(
                    child: AppIcon(
                      AppIcons.chevronBackward,
                      size: 24,
                      color: color,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _KeystoneSigningTitle extends StatelessWidget {
  const _KeystoneSigningTitle({
    required this.title,
    required this.subtitle,
    required this.titleColor,
    required this.subtitleColor,
  });

  final String title;
  final String subtitle;
  final Color titleColor;
  final Color subtitleColor;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: kMobilePageMargin),
      child: Column(
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: AppTypography.displayLarge.copyWith(color: titleColor),
            ),
          ),
          const SizedBox(height: AppSpacing.s),
          Text(
            subtitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: AppTypography.bodyLarge.copyWith(
              color: subtitleColor,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _KeystoneSigningContextBadge extends StatelessWidget {
  const _KeystoneSigningContextBadge({
    required this.label,
    required this.foreground,
    required this.background,
  });

  final String label;
  final Color foreground;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(AppRadii.full),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.xs,
          vertical: AppSpacing.xxs,
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppTypography.bodySmall.copyWith(
            color: foreground,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _KeystoneSigningPromptText extends StatelessWidget {
  const _KeystoneSigningPromptText({
    required this.text,
    required this.color,
    this.maxLines,
  });

  final String text;
  final Color color;
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      maxLines: maxLines,
      overflow: maxLines == null ? TextOverflow.visible : TextOverflow.ellipsis,
      textAlign: TextAlign.center,
      style: AppTypography.bodyMediumStrong.copyWith(color: color),
    );
  }
}

const _mobileKeystonePromptLineGap = 2.0;
const _mobileKeystonePromptInlineGap = 6.0;

class _KeystoneScanPrompt extends StatelessWidget {
  const _KeystoneScanPrompt({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    final textStyle = AppTypography.bodyMediumStrong.copyWith(color: color);
    return KeystonePromptLines(
      text: context.l10n.commonKeystoneScanPrompt(kInlineSlot),
      icon: const _KeystoneScanPromptIcon(),
      style: textStyle,
      inlineGap: _mobileKeystonePromptInlineGap,
      lineGap: _mobileKeystonePromptLineGap,
    );
  }
}

class _KeystoneScanPromptIcon extends StatelessWidget {
  const _KeystoneScanPromptIcon();

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: _mobileKeystoneOrange,
        borderRadius: BorderRadius.circular(8.615),
      ),
      child: const SizedBox(
        width: 28,
        height: 28,
        child: Center(
          child: SizedBox.square(
            dimension: 22,
            child: Center(
              child: AppIcon(
                AppIcons.keystoneScan,
                color: _mobileKeystoneLightText,
                size: 18.3335,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _KeystoneScannerScrim extends StatelessWidget {
  const _KeystoneScannerScrim({required this.holeRect, required this.holeKey});

  final Rect holeRect;
  final Key holeKey;

  @override
  Widget build(BuildContext context) {
    return ColorFiltered(
      colorFilter: const ColorFilter.mode(Color(0x99000000), BlendMode.srcOut),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Container(
            decoration: const BoxDecoration(
              color: Colors.black,
              backgroundBlendMode: BlendMode.dstOut,
            ),
          ),
          Positioned.fromRect(
            rect: holeRect,
            child: Container(
              key: holeKey,
              width: _mobileKeystoneScanWindowSize,
              height: _mobileKeystoneScanWindowSize,
              decoration: BoxDecoration(
                color: Colors.black,
                borderRadius: BorderRadius.circular(32),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _KeystoneScannerIconButton extends StatelessWidget {
  const _KeystoneScannerIconButton({
    required this.semanticLabel,
    required this.child,
    required this.onTap,
    this.controlKey,
  });

  final String semanticLabel;
  final Widget child;
  final VoidCallback? onTap;
  final Key? controlKey;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: semanticLabel,
      button: true,
      enabled: onTap != null,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox.square(
          key: controlKey,
          dimension: _mobileKeystoneScanActionSize,
          child: Center(child: child),
        ),
      ),
    );
  }
}

Future<Uint8List> _decodeSignedPcztFromCbor(List<int> cbor) async {
  final signedPcztBytes = await rust_keystone.decodePcztFromCbor(cbor: cbor);
  return Uint8List.fromList(signedPcztBytes);
}

import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../../../main.dart' show log;
import '../../../core/l10n/l10n.dart';
import '../../../core/l10n/untranslated_text_log.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_pane_modal_overlay.dart';
import '../../../services/camera_permission_settings.dart';
import '../../../services/qr_scanner.dart';
import 'keystone_transaction_progress_panel.dart';

enum _CameraAccessStatus { active, requesting, denied, restricted, unavailable }

// The mobile Keystone Scan frames diverge from the desktop pane in the
// permission states: Body L titles, the slashed camera glyph on a dark
// square for both requesting and denied, a "Request again" retry label,
// and no footer until the camera feed is live.
const _mobileFormFactor = kAppFormFactor == AppFormFactor.mobile;

/// Camera actions exposed by [KeystoneQrScannerCard] to full-screen shells.
///
/// The card keeps ownership of its scanner controller; parents receive only
/// the two operations the mobile scanner chrome is allowed to invoke.
class KeystoneQrScannerControls {
  const KeystoneQrScannerControls({
    required this.toggleTorch,
    required this.focusCenter,
  });

  final Future<void> Function() toggleTorch;
  final Future<void> Function() focusCenter;
}

class SigningCameraFrame extends StatelessWidget {
  const SigningCameraFrame({
    required this.child,
    this.fullBleed = false,
    super.key,
  });
  final Widget child;
  final bool fullBleed;
  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final surfaceColor =
        _mobileFormFactor || context.appTheme != AppThemeData.dark
        ? colors.background.ground
        : colors.background.base;
    final outerPadding = _mobileFormFactor
        ? EdgeInsets.zero
        : const EdgeInsets.all(AppSpacing.xxs);
    final outerRadius = fullBleed
        ? 0.0
        : _mobileFormFactor
        ? AppRadii.xLarge
        : _KeystoneQrScannerCardState._outerRadius;
    return Container(
      padding: outerPadding,
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(outerRadius),
        boxShadow: _mobileFormFactor
            ? null
            : [
                BoxShadow(color: colors.shadows.subtle, blurRadius: 1),
                BoxShadow(
                  color: colors.shadows.subtle,
                  offset: const Offset(0, 1),
                  blurRadius: 2,
                ),
                BoxShadow(
                  color: colors.shadows.subtle,
                  offset: const Offset(0, 2),
                  blurRadius: 4,
                ),
                BoxShadow(color: colors.shadows.subtle, blurRadius: 1),
              ],
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

/// For transports that already own their camera and decoder.
class SigningCameraPreview extends StatelessWidget {
  const SigningCameraPreview({
    required this.previewBuilder,
    required this.progress,
    super.key,
  });

  /// The camera owner places its controls above the guide.
  final Widget Function(Widget guide) previewBuilder;
  final double? progress;
  @override
  Widget build(BuildContext context) => SizedBox(
    width: _KeystoneQrScannerCardState._cardWidth,
    child: SigningCameraFrame(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(
          _KeystoneQrScannerCardState._cameraRadius,
        ),
        child: SizedBox(
          height: _KeystoneQrScannerCardState._cameraHeight,
          child: previewBuilder(
            Stack(
              fit: StackFit.expand,
              children: [
                const _ScanOverlay(),
                if (progress case final value?)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 20,
                    child: IgnorePointer(
                      child: Center(child: _QrScanProgressBar(progress: value)),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class KeystoneQrScannerCard extends StatefulWidget {
  const KeystoneQrScannerCard({
    required this.expectedUrType,
    required this.decoding,
    required this.error,
    required this.onProgress,
    required this.onDecodeError,
    required ValueChanged<ScanResult> onComplete,
    required this.unavailableMessage,
    this.decodingLabel,
    this.cardWidth,
    this.cameraHeight,
    this.fullBleedMobile = false,
    this.showScanOverlay = true,
    this.showScanProgress = true,
    this.onControlsReady,
    super.key,
  }) : _onComplete = onComplete,
       onPlainComplete = null,
       scanSessionResetToken = null,
       controller = null,
       cameraViewBuilder = null,
       permissionDescription = null,
       troubleScanningTips = null;

  /// Uses the existing camera card and controls for single-frame QR payloads.
  const KeystoneQrScannerCard.plain({
    required ValueChanged<String> this.onPlainComplete,
    required this.error,
    required this.unavailableMessage,
    this.permissionDescription,
    this.troubleScanningTips,
    this.scanSessionResetToken,
    this.controller,
    this.cameraViewBuilder,
    super.key,
  }) : expectedUrType = null,
       decoding = false,
       onProgress = null,
       onDecodeError = null,
       _onComplete = null,
       decodingLabel = null,
       cardWidth = null,
       cameraHeight = null,
       fullBleedMobile = false,
       showScanOverlay = true,
       showScanProgress = false,
       onControlsReady = null;

  final String? expectedUrType;
  final bool decoding;
  final String? error;
  final ValueChanged<int>? onProgress;
  final ValueChanged<Object>? onDecodeError;
  final ValueChanged<ScanResult>? _onComplete;

  /// The UR completion callback of the default constructor.
  ValueChanged<ScanResult> get onComplete => _onComplete!;
  final ValueChanged<String>? onPlainComplete;
  final Object? scanSessionResetToken;

  /// Null shows the default explanation for this scanner kind.
  final String? permissionDescription;

  /// Null shows the default tips for this scanner kind.
  final List<String>? troubleScanningTips;

  /// An injected controller remains owned by the caller.
  final MobileScannerController? controller;
  final Widget Function(BuildContext, MobileScannerController)?
  cameraViewBuilder;
  final String unavailableMessage;
  final String? decodingLabel;

  /// Layout overrides for the mobile single-pane flow; the defaults keep
  /// the desktop pane dimensions.
  final double? cardWidth;
  final double? cameraHeight;

  /// Lets a mobile flow provide its own full-screen chrome around the camera.
  /// Desktop rendering is intentionally unchanged.
  final bool fullBleedMobile;

  /// Set to false when the parent owns the viewfinder treatment.
  final bool showScanOverlay;

  /// Set to false when the parent renders its own multi-part scan progress
  /// indicator from [onProgress]. Default keeps the built-in bar, so every
  /// other call site renders unchanged.
  final bool showScanProgress;

  /// Exposes torch and center-focus actions without leaking the scanner
  /// controller. A full-screen parent can wire these into its own chrome.
  final ValueChanged<KeystoneQrScannerControls>? onControlsReady;

  @override
  State<KeystoneQrScannerCard> createState() => _KeystoneQrScannerCardState();
}

class _KeystoneQrScannerCardState extends State<KeystoneQrScannerCard>
    with WidgetsBindingObserver {
  static const _cardWidth = 396.0;
  static const _mobileCardWidth = 464.0;
  static const _cameraHeight = 310.0;
  static const _outerRadius = 28.0;
  static const _cameraRadius = 24.0;

  late MobileScannerController _controller;
  late final CameraRestrictionProbe _restriction;
  StreamSubscription<List<MobileScannerCameraInfo>>? _camerasSubscription;
  List<MobileScannerCameraInfo> _cameras = const [];
  String? _selectedCameraId;
  bool _loadingCameras = false;
  bool _cameraPickerOpen = false;
  bool _troubleScanningPopoverOpen = false;
  bool _restartCameraOnResume = false;
  int _scanProgress = 0;
  int _scanSessionResetToken = 0;
  bool _awaitingScanOutcome = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = widget.controller ?? _createController();
    _restriction = CameraRestrictionProbe(_controller)
      ..addListener(_handleRestrictionChanged);
    _camerasSubscription = _controller.camerasStream.listen(_applyCameras);
    _loadCameras();
    _notifyControlsReady();
  }

  @override
  void didUpdateWidget(covariant KeystoneQrScannerCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onControlsReady != widget.onControlsReady) {
      _notifyControlsReady();
    }
    // A screen leaves after a payload it can use, so staying here without
    // `decoding` means it could not. Start a new scan session, or the
    // scanner, already complete, would ignore every later QR.
    if (_awaitingScanOutcome && !widget.decoding) {
      _awaitingScanOutcome = false;
      _scanSessionResetToken++;
      _scanProgress = 0;
    }
  }

  void _handleRestrictionChanged() {
    if (mounted) setState(() {});
  }

  void _notifyControlsReady() {
    final callback = widget.onControlsReady;
    if (callback == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || callback != widget.onControlsReady) return;
      callback(
        KeystoneQrScannerControls(
          toggleTorch: _toggleTorch,
          focusCenter: _focusCenter,
        ),
      );
    });
  }

  Future<void> _toggleTorch() async {
    if (!_controller.value.isRunning) return;
    try {
      await _controller.toggleTorch();
    } catch (e, st) {
      log('KeystoneQrScannerCard: torch toggle error: $e\n$st');
    }
  }

  Future<void> _focusCenter() async {
    if (!_controller.value.isRunning) return;
    try {
      await _controller.setFocusPoint(const Offset(0.5, 0.5));
    } catch (e, st) {
      log('KeystoneQrScannerCard: center focus error: $e\n$st');
    }
  }

  MobileScannerController _createController({String? cameraId}) {
    return MobileScannerController(
      cameraId: cameraId,
      facing: defaultQrScannerFacing,
      formats: QrScanner.formats,
      detectionSpeed: QrScanner.detectionSpeed,
    );
  }

  Future<void> _loadCameras() async {
    if (!QrScanner.isAvailable) return;

    setState(() {
      _loadingCameras = true;
    });

    try {
      final cameras = await _controller.getAvailableCameras();
      if (!mounted) return;
      _applyCameras(cameras);
    } catch (e, st) {
      log('KeystoneQrScannerCard: camera list error: $e\n$st');
      if (!mounted) return;
      setState(() {
        _loadingCameras = false;
      });
    }
  }

  void _applyCameras(List<MobileScannerCameraInfo> cameras) {
    if (!mounted) return;

    final selectedCameraStillAvailable =
        _selectedCameraId == null ||
        cameras.any((camera) => camera.id == _selectedCameraId);

    setState(() {
      _cameras = cameras;
      _loadingCameras = false;
      if (!selectedCameraStillAvailable) {
        _selectedCameraId = null;
        _cameraPickerOpen = false;
      } else if (cameras.length < 2) {
        _cameraPickerOpen = false;
      }
    });
  }

  MobileScannerCameraInfo? _cameraById(String? id) {
    if (id == null) return null;
    for (final camera in _cameras) {
      if (camera.id == id) return camera;
    }
    return null;
  }

  MobileScannerCameraInfo? get _defaultCamera {
    for (final camera in _cameras) {
      if (camera.isDefault) return camera;
    }
    return _cameras.isEmpty ? null : _cameras.first;
  }

  void _toggleCameraPicker() {
    if (_cameras.length < 2 || widget.decoding) return;
    setState(() {
      _troubleScanningPopoverOpen = false;
      _cameraPickerOpen = !_cameraPickerOpen;
    });
  }

  void _toggleTroubleScanning() {
    setState(() {
      _cameraPickerOpen = false;
      _troubleScanningPopoverOpen = !_troubleScanningPopoverOpen;
    });
  }

  void _dismissTroubleScanning() {
    setState(() {
      _troubleScanningPopoverOpen = false;
    });
  }

  Future<void> _selectCamera(MobileScannerCameraInfo camera) async {
    if (_selectedCameraId == camera.id) {
      setState(() {
        _cameraPickerOpen = false;
      });
      return;
    }

    setState(() {
      _selectedCameraId = camera.id;
      _cameraPickerOpen = false;
      _scanProgress = 0;
      _scanSessionResetToken++;
    });

    try {
      await _controller.switchCamera(SelectCamera(cameraId: camera.id));
    } catch (e, st) {
      log('KeystoneQrScannerCard: camera switch error: $e\n$st');
      if (!mounted) return;
      setState(() {
        _selectedCameraId = _controller.value.camera?.id;
        _scanProgress = 0;
      });
    }
  }

  void _handleScanProgress(int progress) {
    final clamped = progress.clamp(0, 100);
    widget.onProgress?.call(clamped);
    if (!mounted || _scanProgress == clamped) return;
    setState(() {
      _scanProgress = clamped;
    });
  }

  void _handleScanComplete(ScanResult result) {
    if (mounted && _scanProgress != 100) {
      setState(() {
        _scanProgress = 100;
      });
    }
    _awaitingScanOutcome = true;
    widget.onComplete(result);
  }

  String _cameraLabel(MobileScannerState state) {
    final l10n = context.l10n;
    if (!QrScanner.isAvailable) return l10n.commonNoCameraFound;
    if (_loadingCameras && _cameras.isEmpty) return l10n.commonLoadingCamera;

    final selectedCamera = _cameraById(_selectedCameraId);
    final camera = selectedCamera ?? state.camera ?? _defaultCamera;
    final name = camera?.name ?? l10n.commonDefaultCamera;
    // Platform camera names may already carry this English marker.
    if (camera?.isDefault == true && !name.contains('(Default)')) {
      // l10n-ignore: matches platform camera names
      return l10n.keystoneCameraNameDefault(name);
    }
    return name;
  }

  _CameraAccessStatus _cameraAccessStatus(MobileScannerState state) {
    if (!QrScanner.isAvailable) return _CameraAccessStatus.unavailable;
    if (state.error?.errorCode == MobileScannerErrorCode.permissionDenied) {
      return _restriction.restricted
          ? _CameraAccessStatus.restricted
          : _CameraAccessStatus.denied;
    }
    if (state.error != null && !state.isRunning) {
      return _CameraAccessStatus.unavailable;
    }
    if (state.hasCameraPermission && state.isRunning) {
      return _CameraAccessStatus.active;
    }
    return _CameraAccessStatus.requesting;
  }

  String _cameraUnavailableDescription(MobileScannerState state) {
    // The plugin's message is untranslated, so only the log keeps it.
    logUntranslatedText(state.error?.errorDetails?.message ?? '');
    return context.l10n.commonNoCameraCouldBeOpenedCheck;
  }

  String get _cameraDeniedTitle => Platform.isWindows
      ? context.l10n.commonEnableWindowsCameraAccess
      : context.l10n.keystoneCameraDeniedTitle;

  String get _cameraDeniedDescription => Platform.isWindows
      ? context.l10n.commonTurnOnCameraAccessAndLet
      : context.l10n.commonCameraRequestAgainHint;

  Future<void> _retryCameraStart({required bool openSettingsOnDenied}) async {
    if (!QrScanner.isAvailable ||
        _controller.value.isStarting ||
        _controller.value.isRunning) {
      return;
    }

    try {
      await _controller.start();
    } catch (e, st) {
      log('KeystoneQrScannerCard: camera start retry error: $e\n$st');
    }

    if (!mounted || !openSettingsOnDenied) return;
    if (_cameraAccessStatus(_controller.value) != _CameraAccessStatus.denied) {
      return;
    }

    await _openCameraSettings();
  }

  Future<void> _openCameraSettings() async {
    _restartCameraOnResume = true;
    final opened = await CameraPermissionSettings.open();
    if (!opened) {
      _restartCameraOnResume = false;
      log('KeystoneQrScannerCard: failed to open camera permission settings');
    }
  }

  Widget _cameraDeniedActions() {
    if (!_mobileFormFactor) {
      return AppButton(
        onPressed: () =>
            unawaited(_retryCameraStart(openSettingsOnDenied: true)),
        variant: AppButtonVariant.secondary,
        size: AppButtonSize.medium,
        minWidth: 96,
        leading: const AppIcon(AppIcons.renew),
        child: Text(context.l10n.keystoneAllowCamera),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppButton(
          key: const ValueKey('keystone_scan_retry_button'),
          onPressed: () =>
              unawaited(_retryCameraStart(openSettingsOnDenied: false)),
          variant: AppButtonVariant.secondary,
          size: AppButtonSize.medium,
          minWidth: 128,
          leading: const AppIcon(AppIcons.renew),
          child: Text(context.l10n.commonRequestAgain),
        ),
        const SizedBox(height: AppSpacing.xs),
        AppButton(
          key: const ValueKey('keystone_scan_open_settings_button'),
          onPressed: () => unawaited(_openCameraSettings()),
          variant: AppButtonVariant.secondary,
          size: AppButtonSize.medium,
          minWidth: 128,
          leading: const AppIcon(AppIcons.cog),
          child: Text(context.l10n.commonOpenSettings),
        ),
      ],
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    // Desktop restores the prior retry-on-any-resume behavior; mobile only
    // retries after returning from the OS camera-settings trip.
    if (_mobileFormFactor && !_restartCameraOnResume) return;
    _restartCameraOnResume = false;
    unawaited(_retryCameraStart(openSettingsOnDenied: false));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _camerasSubscription?.cancel();
    _restriction.dispose();
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final cardSurface = context.appTheme == AppThemeData.dark
        ? colors.background.base
        : colors.background.ground;
    // The mobile Keystone Scan frames draw the viewfinder as a white
    // (ground) card on the page background; the desktop pane keeps the
    // desktop light/dark card surface above.
    final surfaceColor = _mobileFormFactor
        ? colors.background.ground
        : cardSurface;
    final fullBleed = _mobileFormFactor && widget.fullBleedMobile;
    // Mobile draws a single full-bleed rounded camera card (Figma
    // `Keystone Scan`, radius 32, no inner frame and no camera-picker
    // footer — the back camera is the only camera). Desktop keeps the
    // 4 px inset frame around the feed and the camera controls.
    final cameraRadius = fullBleed
        ? 0.0
        : _mobileFormFactor
        ? AppRadii.xLarge
        : _cameraRadius;
    final cardWidth =
        widget.cardWidth ?? (_mobileFormFactor ? _mobileCardWidth : _cardWidth);
    final cameraAreaWidth = _mobileFormFactor
        ? double.infinity
        : cardWidth - AppSpacing.xxs * 2;
    return SizedBox(
      width: cardWidth,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SigningCameraFrame(
            fullBleed: fullBleed,
            child: Stack(
              children: [
                Column(
                  children: [
                    SizedBox(
                      key: const ValueKey(
                        'keystone_qr_scanner_camera_viewport',
                      ),
                      width: cameraAreaWidth,
                      height: widget.cameraHeight ?? _cameraHeight,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(cameraRadius),
                            clipBehavior: Clip.antiAliasWithSaveLayer,
                            child: DecoratedBox(
                              decoration: BoxDecoration(color: surfaceColor),
                              child: ValueListenableBuilder<MobileScannerState>(
                                valueListenable: _controller,
                                builder: (context, scannerState, _) {
                                  final accessStatus = _cameraAccessStatus(
                                    scannerState,
                                  );
                                  final canScan =
                                      accessStatus ==
                                      _CameraAccessStatus.active;
                                  final restricted =
                                      accessStatus ==
                                      _CameraAccessStatus.restricted;

                                  return Stack(
                                    fit: StackFit.expand,
                                    clipBehavior: Clip.none,
                                    children: [
                                      if (QrScanner.isAvailable)
                                        widget.cameraViewBuilder?.call(
                                              context,
                                              _controller,
                                            ) ??
                                            (widget.onPlainComplete != null
                                                ? PlainQrScannerView(
                                                    controller: _controller,
                                                    scanSessionResetToken: (
                                                      _scanSessionResetToken,
                                                      widget
                                                          .scanSessionResetToken,
                                                    ),
                                                    onComplete:
                                                        widget.onPlainComplete!,
                                                  )
                                                : AnimatedUrScannerView(
                                                    controller: _controller,
                                                    expectedUrType:
                                                        widget.expectedUrType!,
                                                    scanSessionResetToken:
                                                        _scanSessionResetToken,
                                                    onProgress:
                                                        _handleScanProgress,
                                                    onDecodeError:
                                                        widget.onDecodeError,
                                                    onComplete:
                                                        _handleScanComplete,
                                                  ))
                                      else
                                        Center(
                                          child: Padding(
                                            padding: const EdgeInsets.all(
                                              AppSpacing.md,
                                            ),
                                            child: Text(
                                              widget.unavailableMessage,
                                              style: AppTypography
                                                  .bodyMediumStrong
                                                  .copyWith(
                                                    color: colors.text.accent,
                                                  ),
                                              textAlign: TextAlign.center,
                                            ),
                                          ),
                                        ),
                                      if (canScan && widget.showScanOverlay)
                                        const _ScanOverlay(),
                                      if (canScan &&
                                          widget.showScanProgress &&
                                          _scanProgress > 0 &&
                                          _scanProgress < 100 &&
                                          !widget.decoding)
                                        Positioned(
                                          left: 0,
                                          right: 0,
                                          bottom: 20,
                                          child: Center(
                                            child: _QrScanProgressBar(
                                              progress: _scanProgress / 100,
                                            ),
                                          ),
                                        ),
                                      if (canScan &&
                                          widget.decoding &&
                                          !fullBleed)
                                        Positioned(
                                          left: -2,
                                          top: -2,
                                          right: -2,
                                          bottom: -2,
                                          child:
                                              KeystoneTransactionProgressOverlay(
                                                label:
                                                    widget.decodingLabel ??
                                                    context
                                                        .l10n
                                                        .keystoneReadingQr,
                                                borderRadius:
                                                    BorderRadius.circular(
                                                      cameraRadius,
                                                    ),
                                              ),
                                        ),
                                      if (canScan &&
                                          _cameraPickerOpen &&
                                          !_mobileFormFactor)
                                        AppPaneModalOverlay(
                                          onDismiss: _toggleCameraPicker,
                                          borderRadius: BorderRadius.circular(
                                            _cameraRadius,
                                          ),
                                          child: QrCameraPickerModal(
                                            cameras: _cameras,
                                            selectedCameraId:
                                                _selectedCameraId ??
                                                _controller.value.camera?.id,
                                            onSelect: _selectCamera,
                                            onCancel: _toggleCameraPicker,
                                          ),
                                        ),
                                      if (accessStatus ==
                                          _CameraAccessStatus.requesting)
                                        CameraPermissionPrompt(
                                          backgroundColor: cardSurface,
                                          icon: _mobileFormFactor
                                              ? AppIcons.cameraDenied
                                              : AppIcons.camera,
                                          title: context
                                              .l10n
                                              .keystoneCameraEnableTitle,
                                          description:
                                              widget.permissionDescription ??
                                              (widget.onPlainComplete != null
                                                  ? context
                                                        .l10n
                                                        .keystoneCameraGiftBody
                                                  : context
                                                        .l10n
                                                        .keystoneCameraEnableBody),
                                          iconStyle:
                                              CameraPermissionIconStyle.inverse,
                                        ),
                                      if (restricted ||
                                          accessStatus ==
                                              _CameraAccessStatus.unavailable)
                                        CameraPermissionPrompt(
                                          backgroundColor: cardSurface,
                                          icon: AppIcons.cameraDenied,
                                          title: restricted
                                              ? context
                                                    .l10n
                                                    .commonCameraRestrictedTitle
                                              : context
                                                    .l10n
                                                    .commonCameraUnavailable,
                                          description: restricted
                                              ? context
                                                    .l10n
                                                    .commonCameraRestrictedBody
                                              : _cameraUnavailableDescription(
                                                  scannerState,
                                                ),
                                          iconStyle:
                                              CameraPermissionIconStyle.raised,
                                          action: AppButton(
                                            onPressed: () => unawaited(
                                              _retryCameraStart(
                                                openSettingsOnDenied: false,
                                              ),
                                            ),
                                            variant: AppButtonVariant.secondary,
                                            size: AppButtonSize.medium,
                                            minWidth: 96,
                                            leading: const AppIcon(
                                              AppIcons.renew,
                                            ),
                                            child: Text(
                                              context.l10n.commonTryAgain,
                                            ),
                                          ),
                                        ),
                                      if (accessStatus ==
                                          _CameraAccessStatus.denied)
                                        CameraPermissionPrompt(
                                          backgroundColor: cardSurface,
                                          icon: AppIcons.cameraDenied,
                                          title: _cameraDeniedTitle,
                                          description: _cameraDeniedDescription,
                                          // Denied draws the slashed glyph on a
                                          // raised (grey) square on both
                                          // platforms — Figma `Keystone Scan`
                                          // denied state.
                                          iconStyle:
                                              CameraPermissionIconStyle.raised,
                                          action: _cameraDeniedActions(),
                                        ),
                                    ],
                                  );
                                },
                              ),
                            ),
                          ),
                          // The viewfinder edge ring outlines the live
                          // camera feed; the mobile permission states are
                          // a plain white card without it.
                          Positioned.fill(
                            child: IgnorePointer(
                              child: ValueListenableBuilder<MobileScannerState>(
                                valueListenable: _controller,
                                builder: (context, scannerState, _) {
                                  final active =
                                      _cameraAccessStatus(scannerState) ==
                                      _CameraAccessStatus.active;
                                  if (fullBleed ||
                                      (_mobileFormFactor && !active)) {
                                    return const SizedBox.shrink();
                                  }
                                  return DecoratedBox(
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(
                                        cameraRadius,
                                      ),
                                      border: Border.all(
                                        color: colors.border.subtleOpacity,
                                        width: 2,
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    ValueListenableBuilder<MobileScannerState>(
                      valueListenable: _controller,
                      builder: (context, scannerState, _) {
                        final active =
                            _cameraAccessStatus(scannerState) ==
                            _CameraAccessStatus.active;
                        // Mobile has no footer at all — the scan screen is a
                        // single camera workflow, and the back camera is the
                        // only camera. Desktop keeps the link + camera
                        // controls in every state.
                        if (_mobileFormFactor) {
                          return const SizedBox.shrink();
                        }
                        return Column(
                          children: [
                            const SizedBox(height: AppSpacing.xs),
                            _TroubleScanningDisclosure(
                              onToggle: _toggleTroubleScanning,
                            ),
                            ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 56),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: AppSpacing.s,
                                  vertical: AppSpacing.sm,
                                ),
                                child: !active
                                    ? const SizedBox.shrink()
                                    : QrCameraControlRow(
                                        label: _cameraLabel(scannerState),
                                        canChooseCamera:
                                            _cameras.length > 1 &&
                                            !widget.decoding &&
                                            scannerState.isInitialized,
                                        disabled: widget.decoding,
                                        onTap: _toggleCameraPicker,
                                      ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
                if (_troubleScanningPopoverOpen)
                  AppPaneModalOverlay(
                    onDismiss: _dismissTroubleScanning,
                    borderRadius: BorderRadius.circular(_cameraRadius),
                    child: _TroubleScanningPopover(
                      tips:
                          widget.troubleScanningTips ??
                          (widget.onPlainComplete != null
                              ? _giftTroubleScanningTips(context.l10n)
                              : _troubleScanningTips(context.l10n)),
                      onDismiss: _dismissTroubleScanning,
                    ),
                  ),
              ],
            ),
          ),
          if (widget.error != null) ...[
            const SizedBox(height: AppSpacing.s),
            Text(
              widget.error!,
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.destructive,
              ),
              textAlign: TextAlign.center,
            ),
          ],
          if (!QrScanner.isAvailable) ...[
            const SizedBox(height: AppSpacing.s),
            AppButton(
              onPressed: null,
              variant: AppButtonVariant.primary,
              minWidth: 256,
              child: Text(context.l10n.commonContinue),
            ),
          ],
        ],
      ),
    );
  }
}

List<String> _troubleScanningTips(AppLocalizations l10n) => [
  l10n.keystoneTipTapFullScreen,
  l10n.keystoneTipMoveKeystoneFurther,
  l10n.commonMakeSureTheRoomIsWell,
  l10n.commonOnAMacYouCanUse,
];

List<String> _giftTroubleScanningTips(AppLocalizations l10n) => [
  l10n.keystoneTipGiftFullScreen,
  l10n.commonMoveTheQRCodeAFew,
  l10n.commonMakeSureTheRoomIsWell,
  l10n.commonOnAMacYouCanUse,
];

class _TroubleScanningDisclosure extends StatelessWidget {
  const _TroubleScanningDisclosure({required this.onToggle});

  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final labelColor = colors.button.ghost.label;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.center,
            child: Semantics(
              button: true,
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onToggle,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xxs,
                      vertical: AppSpacing.xxs,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          context.l10n.keystoneTroubleScanning,
                          style: AppTypography.labelLarge.copyWith(
                            color: labelColor,
                          ),
                        ),
                        const SizedBox(width: AppSpacing.xxs),
                        AppIcon(
                          AppIcons.expand,
                          size: AppIconSize.medium,
                          color: labelColor,
                        ),
                      ],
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

class _TroubleScanningPopover extends StatelessWidget {
  const _TroubleScanningPopover({required this.onDismiss, required this.tips});

  final VoidCallback onDismiss;
  final List<String> tips;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      width: 360,
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: colors.background.ground,
        borderRadius: BorderRadius.circular(AppRadii.large),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  context.l10n.keystoneTroubleScanning,
                  style: AppTypography.bodyMediumStrong.copyWith(
                    color: colors.text.accent,
                  ),
                ),
              ),
              MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onDismiss,
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.xxs),
                    child: AppIcon(
                      AppIcons.cross,
                      size: AppIconSize.medium,
                      color: colors.icon.muted,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          for (final tip in tips) _TroubleScanningTip(text: tip),
        ],
      ),
    );
  }
}

class _TroubleScanningTip extends StatelessWidget {
  const _TroubleScanningTip({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final style = AppTypography.bodyMedium.copyWith(
      color: colors.text.secondary,
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xxs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('•', style: style),
          const SizedBox(width: AppSpacing.xxs),
          Expanded(child: Text(text, style: style)),
        ],
      ),
    );
  }
}

enum CameraPermissionIconStyle { inverse, raised }

class CameraPermissionPrompt extends StatelessWidget {
  const CameraPermissionPrompt({
    super.key,
    required this.backgroundColor,
    required this.icon,
    required this.title,
    required this.description,
    required this.iconStyle,
    this.action,
  });

  final Color backgroundColor;
  final String icon;
  final String title;
  final String description;
  final CameraPermissionIconStyle iconStyle;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final iconBackground = switch (iconStyle) {
      CameraPermissionIconStyle.inverse => colors.background.inverse,
      CameraPermissionIconStyle.raised => colors.background.raised,
    };
    final iconColor = switch (iconStyle) {
      CameraPermissionIconStyle.inverse => colors.icon.inverse,
      CameraPermissionIconStyle.raised => colors.icon.regular,
    };

    return DecoratedBox(
      decoration: BoxDecoration(color: backgroundColor),
      child: Padding(
        padding: const EdgeInsets.only(top: AppSpacing.md),
        child: Center(
          child: Padding(
            // The narrower mobile card keeps the prompt copy on the
            // designed two lines.
            padding: const EdgeInsets.symmetric(
              horizontal: _mobileFormFactor ? AppSpacing.sm : AppSpacing.lg,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: iconBackground,
                    borderRadius: BorderRadius.circular(AppRadii.small),
                  ),
                  child: Center(
                    child: AppIcon(icon, size: 24, color: iconColor),
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      // Mobile prompt titles are Body L SemiBold in the
                      // Keystone Scan frames; desktop keeps Body M Strong.
                      style: _mobileFormFactor
                          ? AppTypography.bodyLarge.copyWith(
                              color: colors.text.accent,
                              fontWeight: FontWeight.w600,
                            )
                          : AppTypography.bodyMediumStrong.copyWith(
                              color: colors.text.accent,
                            ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: AppSpacing.xxs),
                    Text(
                      description,
                      style: AppTypography.bodyMedium.copyWith(
                        color: colors.text.secondary,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
                if (action != null) ...[
                  const SizedBox(height: AppSpacing.md),
                  action!,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class QrCameraControlRow extends StatelessWidget {
  const QrCameraControlRow({
    super.key,
    required this.label,
    required this.canChooseCamera,
    required this.disabled,
    required this.onTap,
  });

  static const _labelMaxWidth = 304.0;

  final String label;
  final bool canChooseCamera;
  final bool disabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final cameraLabelColor = disabled
        ? colors.text.disabled
        : colors.text.primary;
    final cameraIconColor = disabled ? colors.text.disabled : colors.icon.muted;
    final controlLabelColor = disabled
        ? colors.button.disabled.label
        : colors.button.ghost.label;
    return Row(
      children: [
        Expanded(
          child: Container(
            constraints: const BoxConstraints(minWidth: 80),
            padding: const EdgeInsets.all(AppSpacing.xxs),
            child: Row(
              children: [
                AppIcon(AppIcons.camera, size: 20, color: cameraIconColor),
                const SizedBox(width: AppSpacing.xxs),
                Text(
                  context.l10n.commonCamera,
                  style: AppTypography.labelLarge.copyWith(
                    color: cameraLabelColor,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 10),
        MouseRegion(
          cursor: canChooseCamera
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: canChooseCamera ? onTap : null,
            child: Container(
              height: 32,
              constraints: const BoxConstraints(minWidth: 96),
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppRadii.full),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: _labelMaxWidth),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.xxs,
                      ),
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.labelLarge.copyWith(
                          color: controlLabelColor,
                        ),
                      ),
                    ),
                  ),
                  AppIcon(
                    AppIcons.expand,
                    size: AppIconSize.medium,
                    color: controlLabelColor,
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _QrScanProgressBar extends StatelessWidget {
  const _QrScanProgressBar({required this.progress});

  static const _width = 128.0;
  static const _height = 6.0;

  final double progress;

  @override
  Widget build(BuildContext context) {
    final normalized = progress.clamp(0.0, 1.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadii.full),
      child: SizedBox(
        width: _width,
        height: _height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0xFFFFFFFF).withValues(alpha: 0.4),
              ),
            ),
            FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: normalized,
              child: DecoratedBox(
                decoration: BoxDecoration(color: const Color(0xFFFFFFFF)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class QrCameraPickerModal extends StatelessWidget {
  const QrCameraPickerModal({
    super.key,
    required this.cameras,
    required this.selectedCameraId,
    required this.onSelect,
    required this.onCancel,
  });

  static const _cardWidth = 344.0;
  static const _buttonWidth = 280.0;

  final List<MobileScannerCameraInfo> cameras;
  final String? selectedCameraId;
  final ValueChanged<MobileScannerCameraInfo> onSelect;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      width: _cardWidth,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: colors.background.ground,
        borderRadius: BorderRadius.circular(AppRadii.large),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const _CameraPickerHeader(),
          const SizedBox(height: AppSpacing.sm),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 152),
            child: ListView.separated(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              itemCount: cameras.length,
              separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.xs),
              itemBuilder: (context, index) {
                final camera = cameras[index];
                return _CameraOptionCard(
                  camera: camera,
                  selected: camera.id == selectedCameraId,
                  onTap: () => onSelect(camera),
                );
              },
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          AppButton(
            onPressed: onCancel,
            variant: AppButtonVariant.ghost,
            minWidth: _buttonWidth,
            child: Text(context.l10n.commonCancel),
          ),
        ],
      ),
    );
  }
}

class _CameraPickerHeader extends StatelessWidget {
  const _CameraPickerHeader();

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Row(
      children: [
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: colors.background.neutralSubtleOpacity,
            shape: BoxShape.circle,
          ),
          child: Center(
            child: AppIcon(
              AppIcons.monitor,
              size: AppIconSize.medium,
              color: colors.icon.accent,
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.xs),
        Expanded(
          child: Text(
            context.l10n.keystoneSelectCamera,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.bodyLarge.copyWith(
              color: colors.text.accent,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }
}

class _CameraOptionCard extends StatelessWidget {
  const _CameraOptionCard({
    required this.camera,
    required this.selected,
    required this.onTap,
  });

  final MobileScannerCameraInfo camera;
  final bool selected;
  final VoidCallback onTap;

  String _detailLabel(AppLocalizations l10n) {
    final parts = <String>[];
    if (camera.isDefault) parts.add(l10n.commonDefault);
    if (camera.isExternal || camera.facing == CameraFacing.external) {
      parts.add(l10n.keystoneCameraExternal);
    }
    switch (camera.facing) {
      case CameraFacing.front:
        parts.add(l10n.keystoneCameraFront);
      case CameraFacing.back:
        parts.add(l10n.commonBack);
      case CameraFacing.external:
      case CameraFacing.unknown:
        break;
    }
    switch (camera.lensType) {
      case CameraLensType.normal:
        parts.add(l10n.keystoneCameraNormal);
      case CameraLensType.wide:
        parts.add(l10n.keystoneCameraWide);
      case CameraLensType.zoom:
        parts.add(l10n.keystoneCameraZoom);
      case CameraLensType.any:
        break;
    }
    return parts.isEmpty ? l10n.commonCamera : parts.join(' / ');
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: 56,
          padding: const EdgeInsets.only(
            left: AppSpacing.xs,
            right: AppSpacing.s,
          ),
          decoration: BoxDecoration(
            color: selected
                ? colors.background.neutralSubtleOpacity
                : colors.background.ground.withValues(alpha: 0),
            borderRadius: BorderRadius.circular(AppRadii.medium),
            border: Border.all(
              color: selected ? colors.border.strong : colors.border.regular,
              width: selected ? 2 : 1.5,
              strokeAlign: BorderSide.strokeAlignInside,
            ),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 32,
                height: 32,
                child: Center(
                  child: AppIcon(
                    AppIcons.monitor,
                    size: 18,
                    color: colors.icon.accent,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      camera.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.labelLarge.copyWith(
                        color: colors.text.accent,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _detailLabel(context.l10n),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.labelMedium.copyWith(
                        color: colors.text.secondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              _CameraOptionIndicator(selected: selected),
            ],
          ),
        ),
      ),
    );
  }
}

class _CameraOptionIndicator extends StatelessWidget {
  const _CameraOptionIndicator({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      width: 16,
      height: 16,
      decoration: BoxDecoration(
        color: selected
            ? colors.background.inverse
            : colors.background.neutralSubtleOpacity,
        shape: BoxShape.circle,
      ),
      child: selected
          ? Center(
              child: AppIcon(
                AppIcons.check,
                size: 12,
                color: colors.background.ground,
              ),
            )
          : null,
    );
  }
}

class _ScanOverlay extends StatelessWidget {
  const _ScanOverlay();

  static const _inset = -2.0;

  @override
  Widget build(BuildContext context) {
    return const Positioned(
      left: _inset,
      top: _inset,
      right: _inset,
      bottom: _inset,
      child: IgnorePointer(child: CustomPaint(painter: _ScanOverlayPainter())),
    );
  }
}

class _ScanOverlayPainter extends CustomPainter {
  const _ScanOverlayPainter();

  static const _cutoutSize = 250.0;
  static const _cutoutRadius = 32.0;
  static const _strokeWidth = 5.0;
  static const _cornerArmLength = 12.0;

  @override
  void paint(Canvas canvas, Size size) {
    final cutout = Rect.fromCenter(
      center: size.center(Offset.zero),
      width: _cutoutSize,
      height: _cutoutSize,
    );
    final cutoutRRect = RRect.fromRectAndRadius(
      cutout,
      const Radius.circular(_cutoutRadius),
    );

    final dimPath = Path()
      ..addRect(Offset.zero & size)
      ..addRRect(cutoutRRect)
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(dimPath, Paint()..color = const Color(0xB3000000));

    final borderPaint = Paint()
      ..color = const Color(0xFFFFFFFF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = _strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    _drawCornerMarkers(canvas, cutout, borderPaint);
  }

  void _drawCornerMarkers(Canvas canvas, Rect cutout, Paint paint) {
    final rect = cutout.deflate(_strokeWidth / 2);
    final radius = _cutoutRadius - _strokeWidth / 2;
    final diameter = radius * 2;

    canvas
      ..drawPath(_topLeftCorner(rect, radius, diameter), paint)
      ..drawPath(_topRightCorner(rect, radius, diameter), paint)
      ..drawPath(_bottomRightCorner(rect, radius, diameter), paint)
      ..drawPath(_bottomLeftCorner(rect, radius, diameter), paint);
  }

  Path _topLeftCorner(Rect rect, double radius, double diameter) {
    return Path()
      ..moveTo(rect.left + radius + _cornerArmLength, rect.top)
      ..lineTo(rect.left + radius, rect.top)
      ..arcTo(
        Rect.fromLTWH(rect.left, rect.top, diameter, diameter),
        -math.pi / 2,
        -math.pi / 2,
        false,
      )
      ..lineTo(rect.left, rect.top + radius + _cornerArmLength);
  }

  Path _topRightCorner(Rect rect, double radius, double diameter) {
    return Path()
      ..moveTo(rect.right - radius - _cornerArmLength, rect.top)
      ..lineTo(rect.right - radius, rect.top)
      ..arcTo(
        Rect.fromLTWH(rect.right - diameter, rect.top, diameter, diameter),
        -math.pi / 2,
        math.pi / 2,
        false,
      )
      ..lineTo(rect.right, rect.top + radius + _cornerArmLength);
  }

  Path _bottomRightCorner(Rect rect, double radius, double diameter) {
    return Path()
      ..moveTo(rect.right, rect.bottom - radius - _cornerArmLength)
      ..lineTo(rect.right, rect.bottom - radius)
      ..arcTo(
        Rect.fromLTWH(
          rect.right - diameter,
          rect.bottom - diameter,
          diameter,
          diameter,
        ),
        0,
        math.pi / 2,
        false,
      )
      ..lineTo(rect.right - radius - _cornerArmLength, rect.bottom);
  }

  Path _bottomLeftCorner(Rect rect, double radius, double diameter) {
    return Path()
      ..moveTo(rect.left + radius + _cornerArmLength, rect.bottom)
      ..lineTo(rect.left + radius, rect.bottom)
      ..arcTo(
        Rect.fromLTWH(rect.left, rect.bottom - diameter, diameter, diameter),
        math.pi / 2,
        math.pi / 2,
        false,
      )
      ..lineTo(rect.left, rect.bottom - radius - _cornerArmLength);
  }

  @override
  bool shouldRepaint(covariant _ScanOverlayPainter oldDelegate) => false;
}

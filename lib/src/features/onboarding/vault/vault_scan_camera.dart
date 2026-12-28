import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../../core/formatting/vault_qr_frame.dart';
import '../../../services/qr_scanner.dart';
import '../../../services/camera_permission_settings.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_pane_modal_overlay.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../keystone/widgets/keystone_qr_scanner_card.dart'
    show QrCameraPickerModal, QrScanOverlay;

enum VaultCameraFailure {
  permissionDenied,
  restricted,
  unavailable;

  String title(AppLocalizations l10n) => switch (this) {
    permissionDenied => l10n.vaultCameraAccessIsOff,
    restricted => l10n.commonCameraRestrictedTitle,
    unavailable => l10n.commonCameraUnavailable,
  };

  String message(AppLocalizations l10n) => switch (this) {
    permissionDenied => l10n.vaultAllowCameraAccessInSettingsThenTry,
    restricted => l10n.vaultCheckScreenTimeOrDeviceManagementSettings,
    unavailable =>
      kAppFormFactor == AppFormFactor.mobile
          ? l10n.vaultCloseOtherAppsUsingTheCameraThen
          : l10n.vaultCheckThatACameraIsConnectedAnd,
  };
}

class VaultCameraException implements Exception {
  const VaultCameraException(this.failure);
  final VaultCameraFailure failure;
}

abstract interface class VaultScanCamera {
  Widget get view;

  /// Single scan owner. Each delivery is a fresh, writable buffer whose
  /// recipient clears it after native ingress or when discarded.
  Stream<Uint8List> get frames;
  Future<void> get initialized;
  bool get isRunning;
  VaultCameraFailure get failure;
  Future<bool> retire();
}

abstract interface class VaultSigningCamera implements VaultScanCamera {
  ValueListenable<MobileScannerState> get scannerState;
  Future<void> toggleTorch();
}

/// The supplied controller captures the widget's initial start and teardown.
/// Its initialization includes the pinned SDK's forced-stop drain barrier.
class NativeVaultScanCamera implements VaultSigningCamera {
  NativeVaultScanCamera() : this._(false);

  NativeVaultScanCamera.signingResponse() : this._(true);

  NativeVaultScanCamera._(bool signingResponse)
    : _controller = _OwnedMobileScannerController(signingResponse) {
    _subscription = _controller.barcodes.listen(
      (capture) {
        if (_retiring) return;
        for (final barcode in capture.barcodes) {
          final decoded = barcode.rawDecodedBytes;
          if (decoded is! DecodedBarcodeBytes) continue;
          final bytes = decoded.bytes;
          if (bytes.isEmpty || bytes.length > maxVaultFrameBytes) continue;
          _frames.add(Uint8List.fromList(bytes));
          return;
        }
      },
      onError: (Object _) {
        if (!_retiring) {
          _reportFailure(VaultCameraFailure.unavailable);
        }
      },
    );
  }

  final _OwnedMobileScannerController _controller;
  final _frames = StreamController<Uint8List>.broadcast(sync: true);
  late final StreamSubscription<BarcodeCapture> _subscription;
  bool _retiring = false;
  bool _viewCreated = false;
  Future<bool>? _retirement;

  @override
  Stream<Uint8List> get frames => _frames.stream;
  @override
  Future<void> get initialized => _controller.initialized;
  @override
  bool get isRunning => _controller.value.isRunning;
  @override
  VaultCameraFailure get failure => _controller.failure;

  @override
  ValueListenable<MobileScannerState> get scannerState => _controller;

  @override
  Future<void> toggleTorch() async {
    if (_retiring || !isRunning) return;
    try {
      await _controller.toggleTorch();
    } on Exception {
      // A camera without a torch can still scan the response.
    }
  }

  void _reportFailure(VaultCameraFailure failure) {
    if (!_retiring) _frames.addError(VaultCameraException(failure));
  }

  @override
  Widget get view {
    _viewCreated = true;
    return ValueListenableBuilder<bool>(
      key: ObjectKey(_controller),
      valueListenable: _controller.retirementStarted,
      builder: (_, retiring, child) =>
          retiring ? const SizedBox.shrink() : child!,
      child: MobileScanner(
        controller: _controller,
        onDetect: null,
        errorBuilder: (_, _) => const SizedBox.shrink(),
        placeholderBuilder: (_) => const SizedBox.shrink(),
        fit: BoxFit.cover,
      ),
    );
  }

  @override
  Future<bool> retire() {
    _retiring = true;
    _controller.beginRetirement(neverMounted: !_viewCreated);
    return _retirement ??= () async {
      var stopped = true;
      try {
        await _subscription.cancel();
      } catch (_) {
        stopped = false;
      }
      if (!await _controller.retire()) stopped = false;
      try {
        await _frames.close();
      } catch (_) {
        stopped = false;
      }
      return stopped;
    }();
  }
}

/// Both desktop Vault flows keep camera controls outside the clear QR area.
/// A device change must not remount the scanner or push another route.
class VaultDesktopScanner extends StatelessWidget {
  const VaultDesktopScanner({
    required this.camera,
    required this.percent,
    this.signing = false,
    this.ready = true,
    super.key,
  });

  final VaultScanCamera? camera;
  final int? percent;
  final bool signing;
  final bool ready;

  @override
  Widget build(BuildContext context) {
    final camera = this.camera;
    final colors = context.colors;
    final preview = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(AppRadii.large),
          child: AspectRatio(
            aspectRatio: signing ? 1 : 1.06,
            child: ColoredBox(
              color: colors.background.neutralSubtleOpacity,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  camera?.view ?? const SizedBox.shrink(),
                  if (ready)
                    const QrScanOverlay()
                  else
                    ColoredBox(
                      color: colors.background.ground,
                      child: Center(
                        child: AppIcon(
                          AppIcons.loader,
                          size: 24,
                          color: colors.icon.regular,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        // Reserve the track before the first frame to keep the camera still.
        const SizedBox(height: AppSpacing.sm),
        SizedBox(
          height: 5,
          child: percent == null
              ? null
              : Semantics(
                  label: context.l10n.keystoneScanProgress(percent!),
                  child: FractionallySizedBox(
                    widthFactor: signing ? .66 : .5,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(AppRadii.full),
                      child: ColoredBox(
                        color: colors.background.neutralSubtleOpacity,
                        child: FractionallySizedBox(
                          alignment: AlignmentDirectional.centerStart,
                          widthFactor: percent! / 100,
                          child: ColoredBox(
                            color: colors.background.brandCrimsonStrong,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
        ),
      ],
    );
    if (!_desktopCameraPicker || camera is! NativeVaultScanCamera) {
      return preview;
    }
    return _DesktopCameraPicker(
      key: ObjectKey(camera._controller),
      controller: camera._controller,
      signing: signing,
      onFailure: camera._reportFailure,
      child: preview,
    );
  }
}

class _DesktopCameraPicker extends StatefulWidget {
  const _DesktopCameraPicker({
    super.key,
    required this.controller,
    required this.signing,
    required this.onFailure,
    required this.child,
  });

  final Widget child;
  final bool signing;
  final _OwnedMobileScannerController controller;
  final ValueChanged<VaultCameraFailure> onFailure;

  @override
  State<_DesktopCameraPicker> createState() => _DesktopCameraPickerState();
}

class _DesktopCameraPickerState extends State<_DesktopCameraPicker> {
  List<MobileScannerCameraInfo> _cameras = const [];
  bool _switching = false;
  bool _cameraPickerOpen = false;

  @override
  void initState() {
    super.initState();
    _cameras = widget.controller.cameras.value;
    widget.controller.cameras.addListener(_applyCameras);
    widget.controller.retirementStarted.addListener(_applyCameras);
  }

  void _applyCameras() {
    if (!mounted) return;
    setState(() {
      _cameras = widget.controller.cameras.value;
      if (_cameras.length < 2) _cameraPickerOpen = false;
    });
  }

  Future<void> _selectCamera(String? id) async {
    if (id == null || _switching) return;
    setState(() {
      _switching = true;
      _cameraPickerOpen = false;
    });
    try {
      await widget.controller.selectCamera(id);
      if (!widget.controller._retiring && !widget.controller.value.isRunning) {
        widget.onFailure(widget.controller.failure);
      }
    } catch (_) {
      if (!widget.controller._retiring) {
        widget.onFailure(VaultCameraFailure.unavailable);
      }
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  @override
  void dispose() {
    widget.controller.cameras.removeListener(_applyCameras);
    widget.controller.retirementStarted.removeListener(_applyCameras);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.controller._retiring) return const SizedBox.shrink();
    return Stack(
      alignment: Alignment.center,
      children: [
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            widget.child,
            if (_cameras.length > 1)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.sm),
                child: ValueListenableBuilder<MobileScannerState>(
                  valueListenable: widget.controller,
                  builder: _buildSelector,
                ),
              ),
          ],
        ),
        if (_cameraPickerOpen)
          AppPaneModalOverlay(
            scrimColor: context.colors.background.base,
            onDismiss: () => setState(() => _cameraPickerOpen = false),
            child: SingleChildScrollView(
              child: QrCameraPickerModal(
                cameras: _cameras,
                maxListHeight: widget.signing
                    ? QrCameraPickerModal.threeRowHeight
                    : QrCameraPickerModal.defaultListHeight,
                selectedCameraId: widget.controller.value.camera?.id,
                onSelect: (camera) => _selectCamera(camera.id),
                onCancel: () => setState(() => _cameraPickerOpen = false),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildSelector(
    BuildContext context,
    MobileScannerState state,
    Widget? child,
  ) {
    final selected = _cameras
        .where((c) => c.id == state.camera?.id)
        .firstOrNull;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360),
      child: IntrinsicWidth(
        child: Semantics(
          label: context.l10n.commonCamera,
          child: AppButton(
            key: const ValueKey('vault_scan_camera_picker'),
            variant: AppButtonVariant.secondary,
            size: AppButtonSize.mediumLarge,
            height: 40,
            growWithContent: true,
            constrainContent: true,
            leading: const AppIcon(AppIcons.camera),
            trailing: const AppIcon(AppIcons.expand),
            onPressed: !_switching && state.isInitialized
                ? () => setState(() => _cameraPickerOpen = true)
                : null,
            child: Text(
              selected?.name ?? context.l10n.vaultSelectCamera,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ),
    );
  }
}

bool get _desktopCameraPicker =>
    kAppFormFactor == AppFormFactor.desktop &&
    switch (defaultTargetPlatform) {
      TargetPlatform.macOS ||
      TargetPlatform.windows ||
      TargetPlatform.linux => true,
      _ => false,
    };

class _OwnedMobileScannerController extends MobileScannerController {
  _OwnedMobileScannerController(bool signingResponse)
    : super(
        autoStart: true,
        facing: defaultQrScannerFacing,
        formats: QrScanner.formats,
        payloadMode: BarcodePayloadMode.binary,
        detectionSpeed: DetectionSpeed.noDuplicates,
        detectionTimeoutMs: signingResponse ? 50 : 250,
      );

  final _initialization = Completer<void>();
  Future<void> get initialized => _initialization.future;
  bool _retiring = false;
  Future<bool>? _retirement;
  Future<void>? _cameraSwitch;
  bool _switchStopFailed = false;
  VaultCameraFailure failure = VaultCameraFailure.unavailable;
  final cameras = ValueNotifier<List<MobileScannerCameraInfo>>(const []);
  final retirementStarted = ValueNotifier(false);
  StreamSubscription<List<MobileScannerCameraInfo>>? _camerasSubscription;

  Future<void> _watchCameras() async {
    await _camerasSubscription?.cancel();
    if (_retiring) return;
    // Subscribe after the SDK's force-stop/start barrier. Its stop replaces
    // the shared platform event stream, so each switch needs a fresh listener.
    _camerasSubscription = camerasStream.listen((available) {
      if (!_retiring) cameras.value = available;
    });
    try {
      final available = await getAvailableCameras();
      if (!_retiring) cameras.value = available;
    } catch (_) {
      // Scanning still works when device enumeration is unavailable.
    }
  }

  Future<void> selectCamera(String id) {
    if (_retiring || _cameraSwitch != null || value.camera?.id == id) {
      return Future.value();
    }
    final switching = () async {
      await initialized;
      if (_retiring) return;
      // The SDK's SelectCamera also stops then starts by exact camera ID.
      // Use super.stop here: our stop() means permanent owner retirement.
      try {
        await _camerasSubscription?.cancel();
        _camerasSubscription = null;
        await super.stop();
      } catch (_) {
        _switchStopFailed = true;
        rethrow;
      }
      if (!_retiring) await start(cameraId: id);
    }();
    _cameraSwitch = switching;
    return switching.whenComplete(() => _cameraSwitch = null);
  }

  @override
  Future<void> start({
    String? cameraId,
    CameraFacing? cameraDirection,
    CameraLensType? cameraLensType,
  }) async {
    try {
      if (!_desktopCameraPicker) {
        cameraId = null;
        cameraDirection = CameraFacing.back;
      }
      if (_desktopCameraPicker &&
          !_retiring &&
          cameraId == null &&
          defaultTargetPlatform == TargetPlatform.macOS) {
        try {
          final cameras = await getAvailableCameras();
          for (final camera in cameras) {
            if (!camera.isExternal && camera.facing == CameraFacing.front) {
              cameraId = camera.id;
              break;
            }
          }
        } catch (_) {
          // Retain normal scanner startup if enumeration is unsupported.
        }
      }
      if (!_retiring) {
        await super.start(
          cameraId: cameraId,
          cameraDirection: cameraDirection,
          cameraLensType: cameraLensType,
        );
        if (value.isRunning && !_retiring) await _watchCameras();
      }
    } catch (_) {
      // The screen reports a fixed camera error, never platform diagnostics.
    } finally {
      if (value.error?.errorCode == MobileScannerErrorCode.permissionDenied) {
        failure = await CameraPermissionSettings.isRestricted()
            ? VaultCameraFailure.restricted
            : VaultCameraFailure.permissionDenied;
      } else {
        failure = VaultCameraFailure.unavailable;
      }
      if (!_initialization.isCompleted) _initialization.complete();
    }
  }

  @override
  Future<void> stop() async {
    await retire();
  }

  void beginRetirement({required bool neverMounted}) {
    _retiring = true;
    retirementStarted.value = true;
    if (neverMounted && !_initialization.isCompleted) {
      _initialization.complete();
    }
  }

  Future<bool> retire() {
    beginRetirement(neverMounted: false);
    return _retirement ??= () async {
      var stopped = true;
      try {
        // stop() is a no-op during start in the pinned SDK. Wait through its
        // forced-stop/permission/start work before acknowledging retirement.
        await initialized;
        await _cameraSwitch;
        await _camerasSubscription?.cancel();
        _camerasSubscription = null;
        await super.stop();
      } catch (_) {
        // The SDK marks its controller stopped/disposed before platform ACK.
        // Retrying those methods cannot prove cleanup; retain a sticky failure.
        stopped = false;
      }
      try {
        await super.dispose();
        cameras.dispose();
        retirementStarted.dispose();
      } catch (_) {
        stopped = false;
      }
      return stopped && !_switchStopFailed;
    }();
  }
}

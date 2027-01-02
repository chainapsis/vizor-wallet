import 'dart:async';

import 'package:flutter/material.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart' show QrImage;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/network_config.dart';
import '../../../core/formatting/vault_qr_frame.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/l10n/vault_copy.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/layout/mobile/mobile_page_viewport.dart';
import '../../../core/navigation/external_action_guard_hold.dart';
import '../../../core/navigation/mobile_page.dart';
import '../../../core/storage/wallet_paths.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/mobile/sync_keep_awake_native_host.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/app_security_provider.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../providers/signer_capabilities.dart';
import '../../../rust/api/vault_batch.dart';
import '../../../rust/api/vault_send.dart';
import '../../../rust/wallet/vault/qr_transport.dart';
import '../../keystone/widgets/keystone_pczt_qr_stage.dart';
import '../../keystone/widgets/mobile_keystone_pczt_signing_flow.dart';
import 'vault_desktop_signing.dart';
import 'vault_qr_playback.dart';
import '../../keystone/widgets/keystone_qr_scanner_card.dart'
    show CameraPermissionPrompt, CameraPermissionIconStyle;
import '../../hardware_wallet/services/vault_signing_lifecycle.dart';
import '../../onboarding/vault/vault_scan_camera.dart';
import '../services/send_flow.dart';

/// Ledger and Keystone complete their own device routes before this handoff.
Future<SendReviewArgs?> prepareSendStatus(
  WidgetRef ref,
  SendReviewArgs args,
  HardwareSignerKind? signer,
) async {
  if (signer == null) return args;
  if (signer != HardwareSignerKind.vault) return null;
  final network = ref.read(rpcEndpointProvider).networkName;
  final failover = ref.read(rpcEndpointFailoverProvider.notifier);
  // The review discards its proposal when this returns null.
  final payment = await ref.read(vaultSignerProvider)(
    ref,
    accountUuid: args.proposalAccountUuid,
    // A send signs only for the account whose review is on screen.
    valid: () =>
        ref.read(accountProvider).value?.activeAccountUuid ==
        args.proposalAccountUuid,
    open: (profile, signingPage) async {
      final dbPath = await getWalletDbPath();
      // Automatic stores a placeholder URL. Only the active route can prepare a payment.
      // Automatic discovery can fail before Rust sees the proposal. It is
      // safe to try selection again because no owner was created.
      final ready = await failover.ensureReady().onError<Object>(
        (_, _) => throw _requestNetworkUnavailable,
      );
      if (ready.networkName != network) {
        throw StateError('Vault account changed');
      }
      // The review is covered now. Ask for public recovery only while the
      // signing page itself is current, before Rust claims the transfer.
      var declined = false;
      if (network == ZcashNetwork.testnet.name) {
        if (!signingPage.context.mounted) {
          throw StateError('Vault signing closed');
        }
        await registerIronwoodRecoveryPrompt(
          signingPage,
          proposalId: args.proposalId,
          sendFlowId: args.sendFlowId,
          accountUuid: args.proposalAccountUuid,
          onDeclined: () => declined = true,
        );
      }
      try {
        return await prepareVaultPayment(
          dbPath: dbPath,
          lightwalletdUrl: ready.normalizedLightwalletdUrl,
          network: network,
          accountUuid: args.proposalAccountUuid,
          proposalId: args.proposalId,
          sendFlowId: args.sendFlowId,
          qrProfile: profile,
        );
      } catch (_) {
        if (declined) throw const PublicRecoveryCancelled();
        rethrow;
      }
    },
  );
  return payment == null
      ? null
      : VaultSignedReview(args, network, payment: payment);
}

const _requestNetworkUnavailable = 'vault_request_network_unavailable';

/// Opens the Vault owner for one signing round at the QR profile the page
/// picked. A transient preflight failure leaves the proposal ready to reopen.
typedef VaultPaymentOpener =
    Future<VaultPayment> Function(
      VaultRequestQrProfile profile,
      WidgetRef signingPage,
    );

/// [signWithVault]'s shape, for features that take it from
/// [vaultSignerProvider].
typedef VaultSigner =
    Future<VaultPayment?> Function(
      WidgetRef ref, {
      required String accountUuid,
      required VaultPaymentOpener open,
      bool Function()? valid,
      String? guidance,
    });

/// The Vault signing round features run; tests replace the QR round.
final vaultSignerProvider = Provider<VaultSigner>((_) => signWithVault);

/// Shows the Vizor Vault signing QR round for the owner [open] returns and
/// returns that owner once Vault has signed everything it holds.
///
/// A returned payment belongs to the caller, who must `broadcast` or `cancel`
/// it. On null (the user left, the app locked, the network changed, the
/// account stopped being a usable Vault account, [valid] failed, or [open]
/// threw) any opened owner is already cancelled; whatever the caller
/// prepared for [open], such as a stored proposal, is the caller's to
/// release. Record what recovery needs inside [open], before the first QR.
/// [guidance] tells the user what to check on Vault; it defaults to the
/// payment text.
Future<VaultPayment?> signWithVault(
  WidgetRef ref, {
  required String accountUuid,
  required VaultPaymentOpener open,
  bool Function()? valid,
  String? guidance,
  VaultScanCamera Function() camera = NativeVaultScanCamera.signingResponse,
}) async {
  final host = ref.context;
  final network = ref.read(rpcEndpointProvider).networkName;
  bool stillValid() {
    if (!host.mounted ||
        ref.read(appSecurityProvider).requiresUnlock ||
        ref.read(rpcEndpointProvider).networkName != network) {
      return false;
    }
    final account = ref
        .read(accountProvider)
        .value
        ?.accounts
        .where((account) => account.uuid == accountUuid)
        .firstOrNull;
    return account != null &&
        SignerCapabilities.of(account, network: network).isUsableVault &&
        (valid?.call() ?? true);
  }

  Future<VaultPayment> start(
    VaultRequestQrProfile profile,
    WidgetRef scope,
  ) async {
    if (!stillValid()) throw StateError('Vault account changed');
    return open(profile, scope);
  }

  // One owner survives QR decoder replacement and provider rebuilds.
  Future<VaultPayment>? pending;
  VaultPayment? payment;
  Future<VaultRoundPlan> prepare(
    VaultRequestQrProfile profile,
    WidgetRef scope,
  ) async {
    try {
      payment = await (pending ??= start(profile, scope));
    } catch (error) {
      // Only a failed preflight, before Rust handed us an owner, can reopen.
      if (error == _requestNetworkUnavailable) pending = null;
      rethrow;
    }
    return payment!.request();
  }

  VaultPayment? signed;
  try {
    if (!stillValid()) return null;
    // Every Vault signing surface (send, swap, Gift Card, shield, Quantum-Safe,
    // migration, voting) holds incoming payment requests and app reviews off
    // the round here, as Keystone's and Ledger's signing surfaces do.
    final result = await showVaultSigningPage(
      context: host,
      builder: (_) => ExternalActionGuardHold(
        child: Consumer(
          builder: (context, scope, _) {
            scope.watch(accountProvider.select((s) => s.value));
            scope.watch(appSecurityProvider.select((s) => s.requiresUnlock));
            scope.watch(rpcEndpointProvider.select((s) => s.networkName));
            return VaultSigningPage(
              camera: camera,
              guidance: guidance,
              prepare: (profile) => prepare(profile, scope),
              valid: stillValid,
              accept: (transport, progress) async {
                final owner = payment!;
                return await owner.accept(
                      transport: transport,
                      response: progress.response,
                    )
                    ? owner
                    : null;
              },
            );
          },
        ),
      ),
    );
    if (!stillValid() || result == null) return null;
    return signed = result;
  } finally {
    if (signed == null) {
      try {
        final owner = await pending;
        await owner?.cancel();
      } catch (_) {
        // The caller retries its own release and refreshes balances.
      }
    }
  }
}

Future<VaultPayment?> showVaultSigningPage({
  required BuildContext context,
  required WidgetBuilder builder,
}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  if (kAppFormFactor == AppFormFactor.mobile) {
    return SyncKeepAwakeNativeHost.keepAwakeDuring(
      context,
      () => navigator.push(
        MobilePage<VaultPayment>(
          key: UniqueKey(),
          child: MobilePageViewport(
            constrainContent: false,
            child: Builder(builder: builder),
          ),
        ).createRoute(context),
      ),
    );
  }
  return showDialog<VaultPayment>(
    context: context,
    barrierDismissible: false,
    builder: builder,
  );
}

class VaultSigningPage extends StatefulWidget {
  const VaultSigningPage({
    super.key,
    required this.prepare,
    required this.valid,
    required this.accept,
    this.camera = NativeVaultScanCamera.signingResponse,
    this.guidance,
  });

  /// What to check on Vault before signing; null shows the payment text.
  final String? guidance;
  final Future<VaultRoundPlan> Function(VaultRequestQrProfile) prepare;
  final bool Function() valid;

  /// The signed payment once every original is authorized, or null to show
  /// the next request.
  final Future<VaultPayment?> Function(
    VaultRoundTransport,
    VaultRoundResponseProgress,
  )
  accept;
  final VaultScanCamera Function() camera;

  @override
  State<VaultSigningPage> createState() => _VaultSigningPageState();
}

class _VaultSigningPageState extends State<VaultSigningPage>
    with WidgetsBindingObserver {
  VaultRoundTransport? _transport;
  int _round = 1, _total = 1;
  VaultScanCamera? _camera;
  StreamSubscription<Uint8List>? _frames;
  QrImage? _frame;
  Timer? _timer;
  bool _cameraReady = false;
  VaultQrPlayback? _position;
  VaultQrPlayback? _displayed;
  // The native camera suppresses consecutive duplicates. A static response
  // may arrive just once while startup or the last request frame is pending.
  Uint8List? _pendingResponse;
  bool _busy = false, _closed = false, _failed = false, _scanning = false;
  double? _progress;
  bool _requestTooLarge = false;
  bool _updateRequired = false;
  bool _expired = false;
  bool _retryableRequest = false;
  bool _branchChanged = false;
  bool _retryableResponse = false;
  Future<bool>? _retiring;

  /// Retain a completed response until the signing route is visible again.
  VaultPayment? _approval;
  bool _cleanupFailed = false;
  late final VaultRequestQrProfile _profile;
  int? get _percent {
    final progress = _progress;
    if (progress == null) return null;
    final value = progress * 100;
    return value.floor().clamp(0, 99);
  }

  VaultCameraFailure? _cameraError;
  bool get _foreground =>
      isVaultSigningForeground(WidgetsBinding.instance.lifecycleState);
  bool get _active => mounted && !_closed && !_failed && widget.valid();

  static bool _isUnsupportedVaultRequest(Object error) =>
      error == VaultRoundTransportError.unsupportedRequest ||
      error ==
          'Vault request unavailable: UnsupportedRequest'; // l10n-ignore: matched Rust diagnostic

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _profile = kAppFormFactor == AppFormFactor.mobile
        ? VaultRequestQrProfile.mobile
        : VaultRequestQrProfile.desktop;
    unawaited(_prepare());
  }

  Future<void> _prepare() async {
    try {
      final plan = await widget.prepare(_profile);
      final transport = plan.transport;
      _total = plan.roundCount;
      _round = plan.roundNumber;
      if (!_active) {
        await transport.cancel();
        return;
      }
      _transport = transport;
      final layout = await transport.requestPlayback();
      if (!_active || !identical(transport, _transport)) return;
      _position = VaultQrPlayback(layout);
      await _next();
    } on PublicRecoveryCancelled {
      _close();
    } catch (error) {
      _requestTooLarge =
          error == 'vault_request_too_large' ||
          error == VaultRoundTransportError.requestTooLarge;
      _updateRequired = _isUnsupportedVaultRequest(error);
      _expired = error == 'vault_response_expired';
      _branchChanged = error == 'vault_request_branch_changed';
      _retryableRequest =
          _transport == null && error == _requestNetworkUnavailable;
      _retryableResponse = false;
      _fail();
    }
  }

  bool get _showingQr => _active && _foreground && !_scanning;

  void _select(VaultQrAction action) {
    final position = _position;
    if (!_showingQr || position == null || _frame == null) return;
    _timer?.cancel();
    _position = action(position);
    unawaited(_next());
  }

  Future<void> _next({bool advance = false}) async {
    final transport = _transport;
    if (!_showingQr || _busy || transport == null || _position == null) return;
    _busy = true;
    try {
      // Keep one read in flight. A manual action supersedes an autoplay
      // tick, so pausing always freezes the visible frame, not the next one.
      while (_showingQr) {
        final selected = _position!;
        final target = advance ? selected.advance() : selected;
        advance = false;
        final frame = await transport.requestFrame(
          index: target.index,
          lowDensity: target.low,
        );
        try {
          if (!_showingQr) return;
          if (_position != selected) continue;
          final image = encodeVaultRequest(frame);
          setState(() {
            _frame = image;
            _displayed = _position = target;
          });
        } finally {
          frame.fillRange(0, frame.length, 0);
        }
        if (target.playing) {
          _timer = Timer(
            const Duration(milliseconds: 140),
            () => _next(advance: true),
          );
        }
        break;
      }
    } catch (error) {
      _requestTooLarge = error == VaultRoundTransportError.requestTooLarge;
      _updateRequired = _isUnsupportedVaultRequest(error);
      _retryableResponse = false;
      _fail();
    } finally {
      _busy = false;
      _resumeSigning();
    }
  }

  Future<void> _scan() async {
    if (!_active || !_foreground || _scanning) return;
    _timer?.cancel();
    setState(() => _scanning = true);
    await _startCamera();
  }

  /// Scans again after the app was away. The request is still open in Rust,
  /// with the parts of the answer that were read before.
  Future<void> _resumeScan() async {
    bool wanted() =>
        _active &&
        _foreground &&
        _scanning &&
        !_busy &&
        _camera == null &&
        _approval == null;
    if (!wanted()) return;
    if (!await (_retiring ?? Future.value(true))) return _failCleanup();
    if (wanted()) await _startCamera();
  }

  Future<void> _startCamera() async {
    VaultScanCamera? starting;
    try {
      final camera = starting = widget.camera();
      // The camera starts when its view is mounted.
      setState(() => _camera = camera);
      _frames = camera.frames.listen(
        (frame) {
          if (!_active || !identical(_camera, camera)) {
            frame.fillRange(0, frame.length, 0);
            return;
          }
          _clearPending();
          _pendingResponse = frame;
          _drainResponse();
        },
        onError: (Object error) {
          if (!_active || !identical(_camera, camera)) return;
          if (error is VaultCameraException) _cameraError = error.failure;
          _retryableResponse = true;
          _fail();
        },
      );
      // The native controller completes initialization even when the
      // permission dialog was denied and no frame will ever arrive.
      await camera.initialized;
      if (!_active || !identical(camera, _camera)) return;
      if (!camera.isRunning) {
        _cameraError = camera.failure;
        _retryableResponse = true;
        _fail();
        return;
      }
      setState(() => _cameraReady = true);
      _drainResponse();
    } catch (_) {
      if (!_active || !identical(starting, _camera)) return;
      _cameraError = VaultCameraFailure.unavailable;
      _retryableResponse = true;
      _fail();
    }
  }

  Future<void> _retryRequest() async {
    if (!_failed || !_retryableRequest || _closed || !widget.valid()) return;
    setState(() {
      _failed = false;
      _retryableRequest = false;
    });
    await _prepare();
  }

  Future<void> _retryScan() async {
    if (!mounted ||
        _closed ||
        !_failed ||
        !_retryableResponse ||
        _busy ||
        !_foreground ||
        !widget.valid() ||
        _transport == null) {
      return;
    }
    _busy = true;
    late final bool retired;
    try {
      retired = await (_retiring ?? Future.value(true));
    } finally {
      _busy = false;
    }
    if (!mounted ||
        _closed ||
        !_failed ||
        !_retryableResponse ||
        !_foreground ||
        !widget.valid() ||
        _transport == null) {
      return;
    }
    if (!retired) {
      _failCleanup();
      return;
    }
    setState(() {
      _failed = false;
      _retryableResponse = false;
      _scanning = false;
      _cameraReady = false;
      _cameraError = null;
      _progress = null;
    });
    await _scan();
  }

  Future<void> _showRequest() async {
    if (!_active || !_scanning || _busy || _camera == null) return;
    _busy = true;
    final stopped = await _stop();
    _busy = false;
    if (!stopped) return _failCleanup();
    if (!_active) return;
    setState(() => _scanning = false);
    await _next();
  }

  void _clearPending() {
    final pending = _pendingResponse;
    _pendingResponse = null;
    pending?.fillRange(0, pending.length, 0);
  }

  /// True once every camera of this page has confirmed its stop.
  Future<bool> _stop() {
    final camera = _camera;
    _camera = null;
    _cameraReady = false;
    _clearPending();
    final subscription = _frames;
    _frames = null;
    unawaited(subscription?.cancel());
    // A replacement starts only after the previous retirement succeeded.
    if (camera != null) _retiring = camera.retire();
    return _retiring ?? Future.value(true);
  }

  void _failCleanup() {
    if (!mounted || _closed) return;
    setState(() {
      _cleanupFailed = true;
      _retryableResponse = false;
      _cameraError = null;
    });
    _fail();
  }

  void _resumeSigning() {
    if (!_active || !_foreground || _busy) return;
    if (_approval != null) {
      _close(_approval);
      return;
    }
    if (_scanning && _camera == null) {
      unawaited(_resumeScan());
    } else {
      _drainResponse();
    }
  }

  void _drainResponse() {
    final frame = _pendingResponse;
    if (frame == null) return;
    if (!_active || !_foreground || !_cameraReady || _busy || _camera == null) {
      return;
    }
    _pendingResponse = null;
    unawaited(_receive(frame));
  }

  Future<void> _receive(Uint8List frame) async {
    _busy = true;
    try {
      late final VaultRoundResponseProgress result;
      late final VaultRoundTransport transport;
      try {
        transport = _transport!;
        result = await transport.receiveResponseFrame(frame: frame);
      } finally {
        frame.fillRange(0, frame.length, 0);
      }
      if (!_active) return;
      if (result.response == null && !result.nativeReceipt) {
        if (result.expectedFragments > 0) {
          setState(
            () =>
                _progress = (result.uniqueFragments / result.expectedFragments)
                    .clamp(0.0, .99),
          );
        }
        return;
      }
      if (!await _stop()) return _failCleanup();
      // The answer is complete. What follows needs neither the camera nor the
      // user, so it goes on while the app is away.
      if (!_active) return;
      final approval = await widget.accept(transport, result);
      if (!_active) return;
      if (approval != null) {
        setState(() => _approval = approval);
        return;
      }
      await transport.cancel();
      if (!_active) return;
      setState(() {
        _scanning = _cameraReady = false;
        _transport = null;
        _displayed = _position = null;
        _frame = null;
        _progress = null;
      });
      _busy = false;
      await _prepare();
    } catch (error) {
      _updateRequired = _isUnsupportedVaultRequest(error);
      _expired = error == 'vault_response_expired';
      _retryableResponse = error == VaultRoundTransportError.invalidResponse;
      _fail();
    } finally {
      _busy = false;
      _resumeSigning();
    }
  }

  void _fail() {
    if (!mounted || _closed || _failed) return;
    setState(() => _failed = true);
    _timer?.cancel();
    unawaited(_stop());
  }

  void _close([VaultPayment? approval]) {
    if (!mounted || _closed || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _closed = true;
    Navigator.of(context).pop(approval);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!isVaultSigningOwnerRetained(state)) {
      setState(() {
        _retryableRequest = false;
        _retryableResponse = false;
      });
      _fail();
      return;
    }
    if (_failed) return;
    // A system permission prompt can temporarily make the app inactive.
    if (state == AppLifecycleState.inactive && _scanning && !_cameraReady) {
      return;
    }
    _timer?.cancel();
    if (_foreground) {
      _resumeSigning();
      unawaited(_next());
    } else {
      if (_scanning) unawaited(_stop());
      setState(() => _frame = null);
    }
  }

  @override
  void dispose() {
    _closed = true;
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    unawaited(_stop());
    unawaited(_transport?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.valid()) {
      // An enlarged desktop QR can still be above this route. Retire only
      // our own route, even when another screen covers it.
      final route = ModalRoute.of(context);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _closed || route == null || !route.isActive) return;
        _closed = true;
        route.navigator?.removeRoute(route);
      });
      return const SizedBox.shrink();
    }
    // Rebuild when an overlay above a completed signing round closes.
    if (_approval != null && ModalRoute.isCurrentOf(context) == true) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _resumeSigning());
    }

    final l = context.l10n;
    final guidance =
        widget.guidance ?? l.vaultVizorVaultWillShowTheSameTransaction;
    final mobile = kAppFormFactor == AppFormFactor.mobile;
    final round = _total > 1
        ? l.migrationKeystoneRound('$_round', '$_total')
        : null;
    final frame = _frame;
    final camera = _camera;
    final failure = _cameraError;
    final ready = frame != null && !_failed;

    final error = _cleanupFailed
        ? l.vaultCameraCleanupFailedCloseAndReopenVizor
        : _retryableRequest
        ? l.sendErrorNetwork
        : _branchChanged
        ? l.sendLedgerExpiredMessage
        : _expired
        ? _scanning
              ? l.vaultResponseExpired
              : l.commonSigningExpired
        : _requestTooLarge
        ? l.vaultPaymentRequestTooLarge
        : _updateRequired
        ? VaultCopy.updateVizorToReadThisQR.text(l)
        : _scanning
        ? l.vaultCouldNotReadThisResponseTryAgain
        : l.vaultCouldNotShowTheSigningRequestGo;
    final caption = _cameraReady
        ? l.vaultScanTheQROnVizorVault
        : l.vaultCameraPermissionHint;
    final Widget content;
    if (_failed) {
      // Camera failures keep Back to review in the footer.
      final canRetry = _retryableRequest || _retryableResponse;
      final footerRetry = !mobile && failure == null && canRetry;
      final retryAction = canRetry
          ? AppButton(
              onPressed: () =>
                  unawaited(_retryableRequest ? _retryRequest() : _retryScan()),
              variant: footerRetry
                  ? AppButtonVariant.primary
                  : AppButtonVariant.secondary,
              size: footerRetry ? AppButtonSize.large : AppButtonSize.medium,
              minWidth: 96,
              expand: footerRetry,
              growWithContent: footerRetry,
              constrainContent: footerRetry,
              leading: const AppIcon(AppIcons.renew),
              child: Text(l.commonTryAgain),
            )
          : null;
      final prompt = CameraPermissionPrompt(
        backgroundColor: mobile
            ? context.colors.background.window
            : context.colors.background.base,
        icon: failure == null ? AppIcons.qr : AppIcons.cameraDenied,
        title: _expired
            ? l.commonTransactionExpired
            : _requestTooLarge
            ? l.vaultPaymentRequestTooLargeTitle
            : failure?.title(l) ??
                  (footerRetry && !_retryableRequest
                      ? l.vaultDesktopResponseTitle
                      : _scanning
                      ? l.vaultScanTheSignedResponse
                      : l.vaultScanWithVizorVault),
        description: failure?.message(l) ?? error,
        iconStyle: CameraPermissionIconStyle.raised,
        action: footerRetry ? null : retryAction,
      );
      final exitAction = AppButton(
        expand: true,
        growWithContent: true,
        constrainContent: true,
        onPressed: () => _close(),
        child: Text(
          failure == null ? l.commonCancel : l.vaultBackToReview,
          textAlign: TextAlign.center,
        ),
      );
      content = mobile
          ? SafeArea(
              child: Column(
                children: [
                  Expanded(
                    child: Center(child: SingleChildScrollView(child: prompt)),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(20),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 396),
                      child: exitAction,
                    ),
                  ),
                ],
              ),
            )
          : VaultDesktopSigningModal.failure(
              onCancel: footerRetry ? () => _close() : null,
              action: footerRetry ? retryAction : exitAction,
              child: prompt,
            );
    } else if (mobile && _scanning) {
      content = MobileSigningScanner(
        keyPrefix: 'vault_sign',
        progress: 1,
        signingContextLabel: round,
        subtitle: l.vaultConfirmWithVizorVault,
        caption: caption,
        percent: _percent,
        onCancel: () => _close(),
        torchState: camera is VaultSigningCamera ? camera.scannerState : null,
        onToggleTorch: _cameraReady && camera is VaultSigningCamera
            ? camera.toggleTorch
            : null,
        onShowQr: _showRequest,
        preview: (_, _) => camera?.view ?? const SizedBox.shrink(),
      );
    } else if (mobile) {
      content = MobileSigningRequest(
        keyPrefix: 'vault_sign',
        progress: .5,
        signingContextLabel: round,
        title: l.commonStepOneOfTwo,
        subtitle: l.vaultScanWithVizorVault,
        message: ready ? guidance : l.commonLoadingQRCode,
        isFailed: false,
        onCancel: () => _close(),
        onNext: ready ? _scan : null,
        qrAction: Visibility(
          visible: ready,
          maintainSize: true,
          maintainAnimation: true,
          maintainState: true,
          child: VaultQrControls(position: _displayed, onChanged: _select),
        ),
        allowQrContentScrolling: true,
        wholePixelModules: true,
        fillQrSurface: true,
        showCancelAction: true,
        qrBuilder: (size) => Semantics(
          label: l.vaultAnimatedVaultSigningRequestQR,
          child: KeystonePcztQrStage(
            // Keep the same four-module integer grid as the desktop dialog.
            wholePixelModules: true,
            phase: ready
                ? KeystonePcztQrStagePhase.ready
                : KeystonePcztQrStagePhase.preparing,
            liveImage: frame,
            error: null,
            size: size,
          ),
        ),
      );
    } else {
      content = VaultDesktopSigningModal(
        onCancel: () => _close(),
        scanning: _scanning,
        round: round,
        description: _scanning
            ? (_cameraReady
                  ? l.vaultDesktopResponseHint
                  : l.vaultCameraPermissionHint)
            : widget.guidance ?? l.vaultDesktopRequestHint,
        stage: _scanning
            ? VaultDesktopScanner(
                camera: camera,
                percent: _percent,
                signing: true,
              )
            : VaultDesktopRequest(
                frame: frame,
                position: _displayed,
                onChanged: _select,
              ),
        action: _scanning
            ? null
            : AppButton(
                expand: true,
                growWithContent: true,
                constrainContent: true,
                leading: const AppIcon(AppIcons.keystoneScan),
                onPressed: ready ? _scan : null,
                child: Text(
                  ready ? l.vaultDesktopResponseAction : l.commonPreparing,
                  textAlign: TextAlign.center,
                ),
              ),
      );
    }
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () => _close(),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: mobile
              ? context.colors.background.window
              : Colors.transparent,
          body: content,
        ),
      ),
    );
  }
}

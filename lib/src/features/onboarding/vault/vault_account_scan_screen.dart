import 'package:zcash_wallet/src/core/l10n/vault_copy.dart';
import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/navigation/app_route_predicates.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/config/network_config.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import 'vault_desktop_widgets.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/vault.dart' show VaultAccountMatch;
import '../../../services/camera_permission_settings.dart';
import '../../hardware_wallet/services/vault_signing_lifecycle.dart';
import '../../address_scan/widgets/address_qr_scan_modal.dart'
    show AddressQrCameraStatus;
import '../../address_scan/widgets/mobile_address_scan_card.dart';
import '../import/desktop_import_navigation.dart';
import '../mobile/mobile_keystone_scan_card.dart';
import '../mobile/mobile_onboarding_progress.dart';
import '../mobile/mobile_onboarding_progress_scope.dart';
import '../mobile/mobile_onboarding_scaffold.dart';
import '../shared/onboarding_chrome.dart';
import '../shared/onboarding_flow_args.dart';
import 'vault_account_scan_controller.dart';
import 'vault_scan_camera.dart';

final vaultAccountScanApiProvider = Provider<VaultAccountScanApi>(
  (_) => const NativeVaultAccountScanApi(),
);
final vaultAccountScanRetirementsProvider =
    Provider<VaultAccountScanRetirements>(
      (_) => VaultAccountScanRetirements.process,
    );
final vaultScanCameraFactoryProvider = Provider<VaultScanCamera Function()>(
  (_) => NativeVaultScanCamera.new,
);
final vaultCameraRetirementsProvider = Provider<VaultAccountScanRetirements>(
  (_) => _cameraRetirements,
);
final _cameraRetirements = VaultAccountScanRetirements.cameras;

final vaultExistingAccountLookupProvider =
    Provider<Future<VaultAccountMatch?> Function(VaultAccountDraft)>(
      (ref) =>
          (draft) => ref
              .read(accountProvider.notifier)
              .findExistingVaultAccount(
                canonicalBytes: draft.canonicalBytes,
                walletNetwork: draft.walletNetwork,
              ),
    );

/// What a rescanned QR's Quantum-Safe keys mean for the account Vizor has.
final vaultQuantumSafeKeysLookupProvider =
    Provider<Future<String> Function(VaultAccountDraft)>(
      (ref) =>
          (draft) => ref
              .read(accountProvider.notifier)
              .vaultQuantumSafeKeysStatus(
                canonicalBytes: draft.canonicalBytes,
                walletNetwork: draft.walletNetwork,
              ),
    );

/// Adds a rescanned QR's Quantum-Safe keys and returns the account.
final vaultQuantumSafeKeysAddProvider =
    Provider<Future<String> Function(VaultAccountDraft, String)>(
      (ref) =>
          (draft, uuid) => ref
              .read(accountProvider.notifier)
              .addVaultQuantumSafeKeys(
                accountUuid: uuid,
                canonicalBytes: draft.canonicalBytes,
                walletNetwork: draft.walletNetwork,
              ),
    );

/// The current Vault export can include public keys on both public networks.
final vaultQuantumSafeAvailableProvider = Provider<bool>(
  (ref) => supportsVaultWalletNetwork(
    ref.watch(rpcEndpointProvider.select((s) => s.networkName)),
  ),
);

/// Where Receive opens the scan to add Quantum-Safe to an existing account.
const kVaultQuantumSafeScanLocation = '/onboarding/vault/scan?entry=receive';

/// The Home key upgrade always rescans the selected account.
const kVaultHomeScanLocation = '/onboarding/vault/scan?entry=home';

/// Receive, on its Quantum-Safe address.
const kQuantumSafeReceiveLocation = '/receive?pool=transparent';

final vaultExistingAccountOpenProvider =
    Provider<Future<void> Function(String)>(
      (ref) => (uuid) async {
        await ref.read(accountProvider.notifier).switchAccount(uuid);
        await ref.read(syncProvider.notifier).refreshAfterAccountSwitch();
      },
    );

/// Router departures, including external redirects, drain the visible scan.
class VaultScanRouteOwner {
  Object? _owner;
  Future<bool> Function()? _retire;
  VoidCallback? _stay;
  Future<bool>? _closing;
  int _navigation = 0;
  bool navigationPending = false;

  void register(
    Object owner,
    Future<bool> Function() retire,
    VoidCallback stay,
  ) {
    ++_navigation;
    _owner = owner;
    _retire = retire;
    _stay = stay;
    _closing = null;
    navigationPending = false;
  }

  void remove(Object owner) {
    if (_owner != owner) return;
    _owner = null;
    _retire = null;
    _stay = null;
    _closing = null;
  }

  int? beginNavigation() {
    if (_owner == null) return null;
    navigationPending = true;
    return ++_navigation;
  }

  FutureOr<bool> retireBeforeNavigation(String path) {
    if (_owner == null) return true;
    navigationPending = true;
    if (path == '/onboarding/vault/scan') {
      return _closing?.then((_) => true) ?? true;
    }
    final retire = _retire;
    if (retire == null) return true;
    _closing ??= retire();
    return _closing!;
  }

  void parsedNavigation(GoRouter router, int? navigation) {
    if (navigation != null) _navigationSettled(router, navigation);
  }

  void settleUnparsedPop(GoRouter router) {
    // System/Navigator pops may bypass restore parsing. An imperative pop can
    // already have a parser in flight; only that parser may settle its owner.
    if (!navigationPending) _navigationSettled(router, _navigation);
  }

  void _navigationSettled(GoRouter router, int navigation) {
    if (_owner == null || navigation != _navigation) return;
    final owner = _owner;
    // Parsing resolves all redirects before the Router commits its match list.
    // Observe that exact navigation on the next frame, including a no-op result.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (owner != _owner || navigation != _navigation) return;
      navigationPending = false;
      if (router.state.matchedLocation == '/onboarding/vault/scan') {
        _closing = null;
        _stay?.call();
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  bool prepareFreshScan(Object owner) {
    if (owner != _owner || navigationPending) return false;
    // A closed receipt can never stand in for the next camera/native owner.
    _closing = null;
    ++_navigation;
    return true;
  }
}

/// Observes resolved navigation without making ordinary startup asynchronous.
/// The pinned GoRouter's onEnter handler introduces an asynchronous first frame.
class VaultScanRouteParser extends RouteInformationParser<RouteMatchList> {
  VaultScanRouteParser({required this.router, required this.owner});

  final GoRouter router;
  final VaultScanRouteOwner owner;

  Future<RouteMatchList> _parse(Future<RouteMatchList> Function() parse) {
    final navigation = owner.beginNavigation();
    final result = parse();
    if (navigation == null) return result;
    return result.then((matches) {
      owner.parsedNavigation(router, navigation);
      return matches;
    });
  }

  @override
  Future<RouteMatchList> parseRouteInformationWithDependencies(
    RouteInformation routeInformation,
    BuildContext context,
  ) => _parse(
    () => router.routeInformationParser.parseRouteInformationWithDependencies(
      routeInformation,
      context,
    ),
  );

  @override
  RouteInformation? restoreRouteInformation(RouteMatchList configuration) =>
      router.routeInformationParser.restoreRouteInformation(configuration);
}

/// Where a navigation goes while the scanner still holds the camera.
/// Locking outranks the scanner; every other destination returns to it.
String? vaultScanBlockedRedirect({
  required String location,
  required String? appRedirect,
}) {
  final destination = appRedirect ?? location;
  return isUnlockFlowLocation(destination) ||
          destination == '/storage-unavailable'
      ? appRedirect
      : '/onboarding/vault/scan';
}

final vaultScanRouteOwnerProvider = Provider<VaultScanRouteOwner>(
  (_) => VaultScanRouteOwner(),
);

const kVaultAccountScanCaption = VaultCopy.scanTheVizorVaultAccountQR;

class VaultAccountScanScreen extends ConsumerStatefulWidget {
  const VaultAccountScanScreen({super.key});

  @override
  ConsumerState<VaultAccountScanScreen> createState() =>
      _VaultAccountScanScreenState();
}

class _VaultAccountScanScreenState extends ConsumerState<VaultAccountScanScreen>
    with WidgetsBindingObserver {
  late final VaultAccountScanController _scan;
  late final VaultAccountScanRetirements _retirements;
  late final VaultScanRouteOwner _routeOwner;
  VaultScanCamera? _camera;
  StreamSubscription<Uint8List>? _frames;
  int _epoch = 0;
  bool _foreground = true;
  bool _acceptingFrames = false;
  bool _busy = false;
  bool _checkingAccount = false;
  bool _leaving = false;
  bool _allowPop = false;
  bool _resumeOnStay = false;
  String? _noticedNetwork;
  String? _error;
  String? _errorDetail;

  /// The camera never ran after initialization, which the scanner reports
  /// for denied (and otherwise unavailable) camera access.
  VaultCameraFailure? _cameraFailure;
  String? _existingAccount;
  Future<void> _transitions = Future.value();

  bool _current(int epoch) => mounted && epoch == _epoch && !_leaving;
  bool get _visible => mounted && (ModalRoute.of(context)?.isCurrent ?? true);
  String get _network => ref.read(rpcEndpointProvider).networkName;

  // Bind a Home, Receive or Storage rescan to the account that opened it. Read
  // the scanner's own route, including when pushed over another mobile page.
  bool _fromReceive = false;
  bool _fromHome = false;
  String? _upgradeAccount;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final entry = GoRouterState.of(context).uri.queryParameters['entry'];
    _fromReceive = entry == 'receive';
    _fromHome = entry == 'home';
    if (_fromReceive || _fromHome) {
      _upgradeAccount ??= ref.read(accountProvider).value?.activeAccountUuid;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _foreground = isVaultSigningForeground(
      WidgetsBinding.instance.lifecycleState,
    );
    _scan = VaultAccountScanController(
      api: ref.read(vaultAccountScanApiProvider),
      retirements: ref.read(vaultAccountScanRetirementsProvider),
    )..addListener(_scanChanged);
    _retirements = ref.read(vaultCameraRetirementsProvider);
    _routeOwner = ref.read(vaultScanRouteOwnerProvider)
      ..register(this, _retireForRouteExit, _restoreAfterStayed);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_foreground) return;
      if (_hasNetworkNotice) {
        _noticedNetwork = _network;
        _showError(context.l10n.vaultTheNetworkChangedScanTheAccountQR);
      } else {
        unawaited(_start());
      }
    });
  }

  bool get _hasNetworkNotice {
    final state = GoRouter.of(context).state;
    if (_noticedNetwork == _network) return false;
    return mobileOnboardingPayload(state.extra) ==
            VaultScanNotice.networkChanged ||
        state.uri.queryParameters['notice'] == 'network-changed';
  }

  Future<void> _serialize(Future<void> Function() action) {
    final next = _transitions.then((_) => action());
    _transitions = next;
    return next;
  }

  Future<void> _start() {
    if (!mounted || _leaving || !_foreground || !_visible) {
      return Future.value();
    }
    if (!_routeOwner.prepareFreshScan(this)) return Future.value();
    final epoch = ++_epoch;
    final l10n = context.l10n;
    _allowPop = false;
    _acceptingFrames = false;
    setState(() {
      _busy = true;
      _checkingAccount = false;
      _error = null;
      _errorDetail = null;
      _cameraFailure = null;
      _existingAccount = null;
    });
    return _serialize(() async {
      if (!await _stopCurrent() || !await _retirements.drain()) {
        if (_current(epoch)) {
          _showError(l10n.vaultCameraCleanupFailedCloseAndReopenVizor);
        }
        return;
      }
      if (!_current(epoch) || !_foreground) return;
      if (!supportsVaultWalletNetwork(_network)) {
        _showError(l10n.vaultThisWalletNetworkDoesNotSupportVizor);
        return;
      }
      final camera = ref.read(vaultScanCameraFactoryProvider)();
      _camera = camera;
      _frames = camera.frames.listen(
        (frame) {
          if (_current(epoch) && _acceptingFrames && _foreground) {
            unawaited(
              _scan
                  .receive(frame)
                  .whenComplete(() => frame.fillRange(0, frame.length, 0)),
            );
          } else {
            frame.fillRange(0, frame.length, 0);
          }
        },
        onError: (Object error) {
          if (_current(epoch)) {
            final failure = error is VaultCameraException
                ? error.failure
                : VaultCameraFailure.unavailable;
            unawaited(_interrupt(failure.title(l10n), cameraFailure: failure));
          }
        },
      );
      setState(() {});
      await camera.initialized;
      if (!_current(epoch) ||
          !_foreground ||
          !supportsVaultWalletNetwork(_network)) {
        await _stopCurrent();
        return;
      }
      if (!camera.isRunning) {
        final failure = camera.failure;
        await _stopCurrent();
        if (_current(epoch)) {
          _showError(failure.title(l10n), cameraFailure: failure);
        }
        return;
      }
      await _scan.start(_network);
      if (!_current(epoch) ||
          !_foreground ||
          !supportsVaultWalletNetwork(_network)) {
        await _stopCurrent();
        return;
      }
      _acceptingFrames = _scan.state.phase == VaultAccountScanPhase.scanning;
      if (_scan.state.phase == VaultAccountScanPhase.error) {
        final message = _scan.state.error;
        await _stopCurrent();
        if (_current(epoch)) {
          _showError(
            vaultCopyText(
              l10n,
              message ?? l10n.vaultCouldNotStartScanningTryAgain,
            ),
          );
        }
      }
      if (_current(epoch)) setState(() => _busy = false);
    });
  }

  void _scanChanged() {
    if (!mounted || _leaving) return;
    final state = _scan.state;
    final draft = state.draft;
    if (_acceptingFrames &&
        state.phase == VaultAccountScanPhase.complete &&
        draft != null) {
      unawaited(_continue(draft));
    } else if (_acceptingFrames && state.phase == VaultAccountScanPhase.error) {
      unawaited(
        _interrupt(
          vaultCopyText(
            context.l10n,
            state.error ?? context.l10n.vaultCouldNotScanThisAccountTryAgain,
          ),
        ),
      );
    }
    setState(() {});
  }

  void _showError(
    String message, {
    VaultCameraFailure? cameraFailure,
    String? existingAccount,
    String? detail,
  }) {
    if (!mounted) return;
    _scan.state.draft?.clear();
    setState(() {
      _busy = false;
      _error = message;
      _errorDetail = detail;
      _cameraFailure = cameraFailure;
      _existingAccount = existingAccount;
    });
  }

  Future<bool> _stopCurrent({bool keepDraft = false}) async {
    final camera = _camera;
    final frames = _frames;
    _camera = null;
    _frames = null;
    _acceptingFrames = false;
    final cancel = keepDraft ? null : _scan.cancel();
    if (mounted) setState(() {});
    await frames?.cancel();
    if (camera != null) {
      final retirement = camera.retire();
      _retirements.retain(() => retirement);
    }
    // A prior failed camera remains owned even after this screen drops it.
    final stopped = await _retirements.drain();
    await cancel;
    return stopped && _scan.state.phase != VaultAccountScanPhase.error;
  }

  Future<void> _interrupt(
    String? message, {
    VaultCameraFailure? cameraFailure,
  }) {
    ++_epoch;
    _acceptingFrames = false;
    final camera = _camera;
    // Signal pending SDK start before waiting for this screen's transition.
    if (camera != null) {
      final retirement = camera.retire();
      _retirements.retain(() => retirement);
    }
    unawaited(_scan.cancel());
    if (mounted) {
      setState(() {
        _busy = true;
        _error = message;
        _errorDetail = null;
        _cameraFailure = cameraFailure;
        _existingAccount = null;
      });
    }
    return _serialize(() async {
      final stopped = await _stopCurrent();
      if (mounted && !_leaving) {
        _showError(
          stopped
              ? (message ?? context.l10n.vaultScanningPausedStartANewScan)
              : context.l10n.vaultCameraCleanupFailedCloseAndReopenVizor,
          cameraFailure: stopped ? cameraFailure : null,
        );
      }
    });
  }

  Future<void> _continue(VaultAccountDraft draft) async {
    final epoch = ++_epoch;
    final l10n = context.l10n;
    _acceptingFrames = false;
    setState(() {
      _busy = true;
      _checkingAccount = true;
    });
    await _serialize(() async {
      // Native completion already closed the owner. Keep the draft during
      // preflight so cancellation or disposal can still erase it.
      final stopped = await _stopCurrent(keepDraft: true);
      if (!_current(epoch) || !_foreground) return;
      if (!mounted) return;
      if (!stopped) {
        _showError(l10n.vaultCameraCleanupFailedCloseAndReopenVizor);
        return;
      }
      if (!draft.matchesNetwork(_network)) {
        _showError(l10n.vaultTheNetworkChangedScanTheAccountQR);
        return;
      }
      final VaultAccountMatch? existing;
      try {
        existing = await ref.read(vaultExistingAccountLookupProvider)(draft);
      } catch (_) {
        if (_current(epoch)) {
          _showError(l10n.vaultCouldNotCheckThisAccountStartA);
        }
        return;
      }
      if (!_current(epoch) || !_foreground) return;
      if (!draft.matchesNetwork(_network)) {
        _showError(l10n.vaultTheNetworkChangedScanTheAccountQR);
        return;
      }
      if ((_fromReceive || _fromHome) &&
          (existing == null || existing.accountUuid != _upgradeAccount)) {
        _showError(l10n.vaultQuantumSafeAccountMismatch);
        return;
      }
      final testnet = draft.walletNetwork == ZcashNetwork.testnet.name;
      if (_fromHome && (!testnet || !draft.hasShieldedKeys)) {
        _showError(l10n.vaultCouldNotConnectThisAccountTryAgain);
        return;
      }
      String? addQuantumSafeTo;
      var shieldedOnly = false;
      if (existing != null) {
        // Matching viewing keys do not imply that Vault signs for this account.
        final signer = HardwareSignerKind.fromJson(existing.hardwareSignerKind);
        if (signer != HardwareSignerKind.vault) {
          _showError(
            l10n.vaultThisAccountIsAlreadyInVizor,
            existingAccount: existing.accountUuid,
            detail: switch (signer) {
              null => l10n.vaultExistingSoftwareAccount,
              HardwareSignerKind.keystone => l10n.vaultExistingHardwareAccount(
                'Keystone', // l10n-ignore: product name
              ),
              HardwareSignerKind.ledger => l10n.vaultExistingHardwareAccount(
                'Ledger', // l10n-ignore: product name
              ),
              _ => null,
            },
          );
          return;
        }
        // Field 25 is independent of the number of public receivers.
        final String status;
        try {
          status = await ref.read(vaultQuantumSafeKeysLookupProvider)(draft);
        } catch (_) {
          if (_current(epoch)) {
            _showError(l10n.vaultCouldNotCheckThisAccountStartA);
          }
          return;
        }
        if (!_current(epoch) || !_foreground) return;
        shieldedOnly = testnet && status == 'add_shielded';
        if (status != 'add' && !shieldedOnly) {
          _showError(
            status == 'different'
                ? l10n.vaultQuantumSafeKeysDiffer
                : l10n.vaultThisAccountIsAlreadyInVizor,
            existingAccount: existing.accountUuid,
          );
          return;
        }
        addQuantumSafeTo = existing.accountUuid;
      }
      if (!mounted) return;
      _leaving = true;
      final args = VaultBirthdayArgs(
        draft: _scan.takeDraft(),
        addQuantumSafeTo: addQuantumSafeTo,
        shieldedOnly: shieldedOnly,
        fromHome: _fromHome,
      );
      if (kAppFormFactor == AppFormFactor.mobile) {
        await context.pushOnboarding('/onboarding/vault/account', extra: args);
        if (mounted) {
          _resumeOnStay = true;
          // Pop can precede restore parsing. The exact settled callback clears
          // the old retirement receipt before permitting a fresh scan.
          _routeOwner.settleUnparsedPop(GoRouter.of(context));
        }
      } else {
        context.go(
          _fromHome
              ? '/onboarding/vault/account?entry=home'
              : addQuantumSafeTo != null
              ? '/onboarding/vault/account?entry=receive'
              : desktopImportLocation(context, '/onboarding/vault/account'),
          extra: args,
        );
      }
    });
  }

  Future<void> _back() async {
    if (_leaving) return;
    ++_epoch;
    setState(() => _leaving = true);
    _acceptingFrames = false;
    final camera = _camera;
    if (camera != null) {
      final retirement = camera.retire();
      _retirements.retain(() => retirement);
    }
    unawaited(_scan.cancel());
    var stopped = false;
    await _serialize(() async {
      stopped = await _stopCurrent();
    });
    if (!mounted) return;
    if (!stopped) {
      _leaving = false;
      _showError(context.l10n.vaultCameraCleanupFailedCloseAndReopenVizor);
      return;
    }
    setState(() => _allowPop = true);
    await WidgetsBinding.instance.endOfFrame;
    // A newer route or another system pop can win during that rendered frame.
    if (!mounted || !_visible || _routeOwner.navigationPending) return;
    if (kAppFormFactor == AppFormFactor.mobile && context.canPop()) {
      context.pop();
    } else if (_fromHome) {
      context.go('/home');
    } else if (_fromReceive) {
      context.go(kQuantumSafeReceiveLocation);
    } else {
      context.go(desktopImportLocation(context, '/onboarding/vault/intro'));
    }
  }

  Future<bool> _retireForRouteExit() async {
    _allowPop = false;
    ++_epoch;
    _acceptingFrames = false;
    _leaving = true;
    final cancel = _scan.cancel();
    final camera = _camera;
    final frames = _frames;
    _camera = null;
    _frames = null;
    if (mounted) setState(() => _busy = true);
    if (camera != null) {
      final retirement = camera.retire();
      _retirements.retain(() => retirement);
    }
    await frames?.cancel();
    await cancel;
    final stopped = await _retirements.drain();
    final nativeClosed = _scan.state.phase != VaultAccountScanPhase.error;
    if (mounted && (!stopped || !nativeClosed)) {
      _leaving = false;
      _showError(context.l10n.vaultCameraCleanupFailedCloseAndReopenVizor);
    }
    return stopped && nativeClosed;
  }

  void _restoreAfterStayed() {
    if (!mounted || !_visible || (!_leaving && !_resumeOnStay)) return;
    final resume = _resumeOnStay;
    _resumeOnStay = false;
    _leaving = false;
    _allowPop = false;
    if (_hasNetworkNotice) {
      _noticedNetwork = _network;
      _showError(context.l10n.vaultTheNetworkChangedScanTheAccountQR);
      return;
    }
    _showError(context.l10n.vaultScanningStoppedStartANewScan);
    if (resume && _foreground) unawaited(_start());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = isVaultSigningForeground(state);
    if (foreground == _foreground) return;
    _foreground = foreground;
    if (_foreground) {
      if (!_leaving) unawaited(_start());
    } else {
      unawaited(_interrupt(null));
    }
  }

  @override
  void dispose() {
    ++_epoch;
    _acceptingFrames = false;
    WidgetsBinding.instance.removeObserver(this);
    final camera = _camera;
    if (camera != null) {
      final retirement = camera.retire();
      _retirements.retain(() => retirement);
    }
    unawaited(_frames?.cancel());
    _routeOwner.remove(this);
    _scan.removeListener(_scanChanged);
    _scan.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(rpcEndpointProvider.select((value) => value.networkName), (
      previous,
      next,
    ) {
      if (previous != next) {
        unawaited(
          _interrupt(context.l10n.vaultTheNetworkChangedScanTheAccountQR),
        );
      }
    });
    final body = kAppFormFactor == AppFormFactor.mobile
        ? _buildMobile(context)
        : _buildDesktop(context);
    return PopScope(
      canPop: _allowPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_back());
      },
      child: body,
    );
  }

  /// Each new shard advances recovery by one. Reserve 100% for account admission.
  int? get _scanProgressPercent {
    final state = _scan.state;
    if (state.sourceParts <= 0) return null;
    return (state.uniqueParts * 100 ~/ state.sourceParts).clamp(0, 99);
  }

  void _retryFromCard() {
    if (!_busy) unawaited(_start());
  }

  String get _errorActionLabel => _existingAccount != null
      ? context.l10n.vaultOpenAccount
      : _cameraFailure == VaultCameraFailure.permissionDenied
      ? context.l10n.commonOpenSettings
      : _cameraFailure != null
      ? context.l10n.commonTryAgain
      : context.l10n.vaultStartNewScan;

  void _errorAction() {
    if (_busy) return;
    if (_existingAccount != null) {
      unawaited(_openExistingAccount(_existingAccount!));
    } else if (_cameraFailure == VaultCameraFailure.permissionDenied) {
      unawaited(CameraPermissionSettings.open());
    } else {
      _retryFromCard();
    }
  }

  Future<void> _openExistingAccount(String uuid) async {
    final network = _network;
    final epoch = _epoch;
    setState(() => _busy = true);
    try {
      await ref.read(vaultExistingAccountOpenProvider)(uuid);
      if (!mounted || !_current(epoch)) return;
      if (network != _network) {
        _showError(context.l10n.vaultTheNetworkChangedScanTheAccountQR);
        return;
      }
      context.go('/home');
    } catch (_) {
      if (_current(epoch)) {
        _showError(
          context.l10n.vaultCouldNotOpenTheAccountTryAgain,
          existingAccount: uuid,
        );
      }
    }
  }

  /// Keystone scan step chrome. The camera, its permission state and retries
  /// stay owned by this screen; the shared card is presentation only.
  Widget _buildMobile(BuildContext context) {
    final colors = context.colors;
    final cameraHeight = MobileAddressScanCardContent.modalCameraHeight(
      context,
    );
    final error = _error;
    final Widget card;
    if (error != null) {
      card = Semantics(
        liveRegion: true,
        child: MobileScanErrorCard(
          key: const ValueKey('vault_scan_error_card'),
          title: error,
          body: _errorDetail ?? _cameraFailure?.message(context.l10n),
          height: cameraHeight,
          retryKey: const ValueKey('vault_scan_retry'),
          retryVariant: AppButtonVariant.primary,
          retryLabel: _errorActionLabel,
          onRetry: _busy ? null : _errorAction,
          onClose: () => unawaited(_back()),
        ),
      );
    } else {
      card = MobileAddressScanCardContent(
        key: const ValueKey('vault_scan_card'),
        status: _busy
            ? AddressQrCameraStatus.loading
            : AddressQrCameraStatus.active,
        // Only an error-free scan mounts the camera preview.
        cameraView: _camera?.view,
        caption: kVaultAccountScanCaption.text(context.l10n),
        captionBelowViewfinder: true,
        progressPercent: _scanProgressPercent,
        progressKey: ValueKey(_scan.state.sourceParts),
        cameraHeight: cameraHeight,
        // The vault camera exposes no torch control.
        onTorch: null,
        onClose: () => unawaited(_back()),
        onRetry: _retryFromCard,
        permissionBuilder: (context, status, _, onRetry, _) =>
            MobileKeystoneScanPermissionCard(
              status: status,
              onRetry: onRetry,
              cameraHeight: cameraHeight,
            ),
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        MobileOnboardingStepScaffold(
          progress: MobileOnboardingProgressScope.of(
            context,
          ).at(OnboardingFlow.vault, OnboardingStage.deviceScan).value,
          title: context.l10n.commonScanQrCode,
          subtitle: context.l10n.vaultPrepareYourVizorVault,
          onBack: () => unawaited(_back()),
          scrollable: false,
          child: const SizedBox.shrink(),
        ),
        IgnorePointer(
          child: ModalBarrier(color: colors.background.neutralScrim),
        ),
        SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Spacer(),
              MobileModalCard(child: card),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDesktop(BuildContext context) {
    final l = context.l10n;
    final percent = _busy ? null : _scanProgressPercent;
    Widget content(double height) => ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 400),
      child: _error != null
          ? Semantics(
              liveRegion: true,
              child: MobileScanErrorCard(
                height: null,
                title: _error!,
                body: _errorDetail ?? _cameraFailure?.message(context.l10n),
                retryKey: const ValueKey('vault_scan_retry'),
                retryVariant: AppButtonVariant.primary,
                retryLabel: _errorActionLabel,
                onRetry: _busy ? null : _errorAction,
              ),
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                VaultDesktopHeading(
                  title: l.vaultScanTheAccountQR,
                  description: _checkingAccount
                      ? l.onboardingCheckingAccounts
                      : _busy
                      ? l.vaultPreparingCamera
                      : l.vaultOnVizorVaultOpenConnectAWallet,
                ),
                const SizedBox(height: AppSpacing.md),
                // Keep the progress track and device selector in the pane.
                SizedBox(
                  width: (height - 210).clamp(284.0, 400.0),
                  child: VaultDesktopScanner(
                    camera: _camera,
                    percent: percent,
                    ready: _acceptingFrames,
                  ),
                ),
              ],
            ),
    );
    return OnboardingPaneChrome(
      backTarget: OnboardingBackTarget.callback(
        label: _fromReceive || _fromHome
            ? l.commonBack
            : l.keystoneStepHowToConnect,
        onTap: () => unawaited(_back()),
      ),
      overlay: const VaultDesktopBrandOverlay(),
      child: LayoutBuilder(
        builder: (_, space) => Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.s,
              vertical: AppSpacing.sm,
            ),
            child: content(space.maxHeight),
          ),
        ),
      ),
    );
  }
}

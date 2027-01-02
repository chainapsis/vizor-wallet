import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_account_scan_controller.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_account_scan_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_scan_camera.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_onboarding_progress.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_onboarding_progress_scope.dart';
import 'package:zcash_wallet/src/features/onboarding/shared/onboarding_flow_args.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';
import 'package:zcash_wallet/src/rust/api/vault.dart' as native;
import 'vault_test_async.dart' show drive, settle;

class ScanApi implements VaultAccountScanApi {
  final opened = <String>[];
  final closed = <String>[];
  final received = <Uint8List>[];
  Completer<native.VaultAccountScanResult>? response;
  bool openFails = false;

  @override
  Future<String> open(String network) async {
    opened.add(network);
    if (openFails) throw StateError('private native diagnostics');
    return 'owner-${opened.length}';
  }

  @override
  Future<void> close(String owner) async {
    closed.add(owner);
  }

  @override
  Future<native.VaultAccountScanResult> receive(
    String owner,
    Uint8List frame,
  ) async {
    received.add(frame);
    return await response?.future ??
        native.VaultAccountScanResult(
          status: 'pending',
          uniqueParts: 1,
          sourceParts: 2,
        );
  }
}

native.VaultAccountScanResult complete({
  String? displayName,
  int quantumSafeKeys = 0,
  bool hasShieldedKeys = false,
}) => native.VaultAccountScanResult(
  status: 'complete',
  uniqueParts: 2,
  sourceParts: 2,
  account: native.VaultAccountExport(
    seedFingerprint: Uint8List.fromList(List.filled(32, 7)),
    canonicalBytes: Uint8List.fromList([1, 2, 3]),
    ufvk: 'public-bridge-fixture',
    displayName: displayName,
    accountIndex: 0,
    quantumSafeKeys: quantumSafeKeys,
    hasShieldedKeys: hasShieldedKeys,

    accountCommitment: Uint8List(32),
  ),
);

class Camera implements VaultScanCamera {
  @override
  VaultCameraFailure failure = VaultCameraFailure.unavailable;

  final initialization = Completer<void>();
  final stopped = Completer<bool>();
  final stream = StreamController<Uint8List>(sync: true, onCancel: () async {});
  bool running = true;
  int retireCalls = 0;
  Future<bool>? retirement;
  @override
  Widget get view =>
      const ColoredBox(key: ValueKey('fake-camera'), color: Colors.black);
  @override
  Stream<Uint8List> get frames => stream.stream;
  @override
  Future<void> get initialized => initialization.future;
  @override
  bool get isRunning => running;
  @override
  Future<bool> retire() {
    return retirement ??= () async {
      retireCalls++;
      await initialized;
      return stopped.future;
    }();
  }

  void release() {
    if (!initialization.isCompleted) initialization.complete();
    if (!stopped.isCompleted) stopped.complete(true);
  }
}

class Network extends RpcEndpointNotifier {
  @override
  RpcEndpointConfig build() => defaultRpcEndpointConfig('test');
  void change(String network) => state = defaultRpcEndpointConfig(network);
}

class _ScanAccounts extends AccountNotifier {
  @override
  AccountState build() => const AccountState(
    accounts: [
      AccountInfo(
        uuid: 'existing',
        name: 'Vault',
        order: 0,
        isHardware: true,
        hardwareSignerKind: HardwareSignerKind.vault,
      ),
    ],
    activeAccountUuid: 'existing',
  );
}

class Harness {
  Harness(this.container, this.router, this.api, this.cameras);
  final ProviderContainer container;
  final GoRouter router;
  final ScanApi api;
  final List<Camera> cameras;
  VaultBirthdayArgs? confirmation;
}

Future<Harness> mount(
  WidgetTester tester, {
  Camera? camera,
  Future<native.VaultAccountMatch?> Function(VaultAccountDraft)?
  existingAccountLookup,
  Future<void> Function(String)? openExistingAccount,
  Future<String> Function(VaultAccountDraft)? quantumSafeKeysLookup,
  ScanApi? api,
  String network = 'test',
  Locale? locale,
  Size size = const Size(1100, 1000),
  double textScale = 1,
  double pixelRatio = 1,
  EdgeInsets safeArea = EdgeInsets.zero,
  bool themedScaffold = false,
  AppThemeData? theme,
  Completer<String?>? redirectGate,
  Completer<String?>? restoreGate,
  bool pushScan = false,
  String scanLocation = '/onboarding/vault/scan',
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  tester.view.physicalSize = size * pixelRatio;
  tester.view.devicePixelRatio = pixelRatio;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final cameras = <Camera>[camera ?? (Camera()..initialization.complete())];
  api ??= ScanApi();
  final retirements = VaultAccountScanRetirements();
  final nativeRetirements = VaultAccountScanRetirements();
  var factoryCalls = 0;
  final container = ProviderContainer(
    overrides: [
      accountProvider.overrideWith(_ScanAccounts.new),
      rpcEndpointProvider.overrideWith(Network.new),
      vaultExistingAccountLookupProvider.overrideWithValue(
        existingAccountLookup ?? (_) async => null,
      ),
      vaultExistingAccountOpenProvider.overrideWithValue(
        openExistingAccount ?? (_) async {},
      ),
      vaultQuantumSafeKeysLookupProvider.overrideWithValue(
        quantumSafeKeysLookup ??
            (_) async => fail('Looked up keys the QR does not carry'),
      ),
      vaultAccountScanApiProvider.overrideWithValue(api),
      vaultAccountScanRetirementsProvider.overrideWithValue(nativeRetirements),
      vaultCameraRetirementsProvider.overrideWithValue(retirements),
      vaultScanCameraFactoryProvider.overrideWithValue(() {
        if (factoryCalls == cameras.length) {
          cameras.add(Camera()..initialization.complete());
        }
        return cameras[factoryCalls++];
      }),
    ],
  );
  (container.read(rpcEndpointProvider.notifier) as Network).change(network);
  late Harness harness;
  var scanVisits = 0;
  final router = GoRouter(
    initialLocation: pushScan ? '/import/hardware' : scanLocation,
    redirect: (_, state) {
      final restoringScan =
          state.matchedLocation == '/onboarding/vault/scan' && ++scanVisits > 1;
      final retired = container
          .read(vaultScanRouteOwnerProvider)
          .retireBeforeNavigation(state.matchedLocation);
      FutureOr<String?> afterRetirement(bool stopped) {
        if (!stopped) return '/onboarding/vault/scan';
        return restoringScan && restoreGate != null ? restoreGate.future : null;
      }

      return retired is bool
          ? afterRetirement(retired)
          : retired.then(afterRetirement);
    },
    routes: [
      GoRoute(
        path: '/onboarding/vault/scan',
        builder: (_, _) => const VaultAccountScanScreen(),
      ),
      GoRoute(
        path: '/onboarding/vault/account',
        redirect: (_, state) =>
            mobileOnboardingPayload(state.extra) is VaultBirthdayArgs
            ? null
            : '/onboarding/vault/scan',
        builder: (_, state) {
          harness.confirmation =
              mobileOnboardingPayload(state.extra) as VaultBirthdayArgs;
          return const Text('Account route');
        },
      ),
      GoRoute(
        path: '/onboarding/vault/birthday',
        redirect: (_, state) =>
            mobileOnboardingPayload(state.extra) is VaultBirthdayArgs
            ? null
            : '/onboarding/vault/scan',
        builder: (_, _) => const Text('Birthday route'),
      ),
      GoRoute(path: '/delayed', redirect: (_, _) => redirectGate!.future),
      GoRoute(path: '/home', builder: (_, _) => const Text('Home route')),
      GoRoute(
        path: '/receive',
        builder: (_, state) =>
            Text('Receive route ${state.uri.queryParameters['pool']}'),
      ),
      GoRoute(path: '/elsewhere', builder: (_, _) => const Text('Other route')),
      GoRoute(
        path: '/import/hardware',
        builder: (_, _) => const Text('Hardware wallets route'),
      ),
      GoRoute(
        path: '/import/method',
        builder: (_, _) => const Text('Import methods route'),
      ),
      GoRoute(
        path: '/onboarding/vault/intro',
        builder: (_, _) => const Text('Intro route'),
      ),
    ],
  );
  harness = Harness(container, router, api, cameras);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: RepaintBoundary(
        key: const ValueKey('vault_scan_capture'),
        child: MaterialApp.router(
          locale: locale,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: appSupportedLocales(),

          debugShowCheckedModeBanner: false,
          routeInformationProvider: router.routeInformationProvider,
          routeInformationParser: VaultScanRouteParser(
            router: router,
            owner: container.read(vaultScanRouteOwnerProvider),
          ),
          routerDelegate: router.routerDelegate,
          builder: (context, child) => AppTheme(
            data: theme ?? AppThemeData.dark,
            child: MobileOnboardingProgressScope(
              setupMode: OnboardingSetupMode.createPasscode,
              // Lifecycle tests settle while a camera retirement is pending;
              // the mobile loading veil's pulse must not keep frames alive.
              child: MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(textScale),
                  padding: safeArea,
                  viewPadding: safeArea,
                  disableAnimations: true,
                ),
                child: themedScaffold
                    ? Material(
                        color: (theme ?? AppThemeData.dark)
                            .colors
                            .background
                            .window,
                        child: child!,
                      )
                    : child!,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await settle(tester);
  if (pushScan) {
    unawaited(router.push(scanLocation));
    await settle(tester);
  }
  addTearDown(() async {
    for (final c in cameras) {
      c.release();
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await drive(tester, retirements.drain());
    await drive(tester, nativeRetirements.drain());
    for (final c in cameras) {
      await drive(tester, c.stream.close());
    }
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    router.dispose();
    container.dispose();
  });
  return harness;
}

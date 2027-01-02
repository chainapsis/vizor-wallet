import '../../support/test_l10n.dart';
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/keystone_qr_scanner_card.dart'
    show QrScanOverlay;
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';
import 'package:zcash_wallet/src/rust/api/vault.dart' as native;
import 'package:zcash_wallet/src/features/onboarding/vault/vault_scan_camera.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_onboarding_flow.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_account_scan_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_account_scan_controller.dart';
import 'package:zcash_wallet/src/features/onboarding/shared/onboarding_flow_args.dart';
import '../../support/vault_onboarding_test_support.dart';
import '../../support/vault_test_async.dart';

void main() {
  test('locking outranks a scanner that could not release the camera', () {
    expect(
      vaultScanBlockedRedirect(location: '/unlock', appRedirect: null),
      isNull,
    );
    expect(
      vaultScanBlockedRedirect(
        location: '/onboarding/vault/intro',
        appRedirect: '/unlock',
      ),
      '/unlock',
    );
    expect(
      vaultScanBlockedRedirect(location: '/lost-password', appRedirect: null),
      isNull,
    );
    expect(
      vaultScanBlockedRedirect(location: '/unlock', appRedirect: '/home'),
      '/onboarding/vault/scan',
    );
    expect(
      vaultScanBlockedRedirect(
        location: '/onboarding/vault/intro',
        appRedirect: null,
      ),
      '/onboarding/vault/scan',
    );
  });

  testWidgets('Vault shows decoded progress immediately with Reduce Motion', (
    tester,
  ) async {
    final h = await mount(tester);
    h.cameras.first.stream.add(Uint8List.fromList([8, 1, 16, 1]));
    await tester.pump();
    await tester.pump();
    expect(find.text('Scanning... 50%'), findsNothing);
    expect(find.bySemanticsLabel('Scanning... 50%'), findsOneWidget);
    expect(
      tester
          .widget<VaultDesktopScanner>(find.byType(VaultDesktopScanner))
          .percent,
      50,
    );
  });

  testWidgets(
    'strict route rejection retains entry context and adds only a safe network notice',
    (tester) async {
      await mount(tester);
      final context = tester.element(find.byType(VaultAccountScanScreen));
      final wrongNetwork = VaultBirthdayArgs(
        draft: VaultAccountDraft.fromNative(
          walletNetwork: 'main',
          account: complete().account!,
        ),
      );
      expect(hasCurrentVaultAccountDraft(context, wrongNetwork), isFalse);
      expect(
        vaultPairingRecoveryLocation(
          context,
          wrongNetwork,
          '/onboarding/vault/scan?entry=import-method&from=add-account',
        ),
        '/onboarding/vault/scan?entry=import-method&from=add-account&notice=network-changed',
      );
      expect(
        vaultPairingRecoveryLocation(
          context,
          wrongNetwork,
          '/welcome',
          scanLocation: '/onboarding/vault/scan',
        ),
        '/onboarding/vault/scan?notice=network-changed',
      );
      expect(
        vaultPairingRecoveryLocation(context, null, '/welcome'),
        '/welcome',
      );
    },
  );

  for (final (status, message) in [
    ('update_required', 'Update Vizor to read this QR.'),
    (
      'wrong_network',
      'Use the same network in Vizor and Vizor Vault, then scan again.',
    ),
    ('wrong_qr', 'On Vizor Vault, open Connect wallet, then scan that QR.'),
  ]) {
    testWidgets('$status shows its own recovery after camera retirement', (
      tester,
    ) async {
      final api = ScanApi()..response = Completer();
      final h = await mount(tester, api: api);
      h.cameras.first.stream.add(Uint8List.fromList([8, 1, 16, 1]));
      api.response!.complete(
        native.VaultAccountScanResult(
          status: status,
          uniqueParts: 0,
          sourceParts: 0,
        ),
      );
      h.cameras.first.stopped.complete(true);
      await settle(tester);
      expect(find.text(message), findsOneWidget);
      expect(h.confirmation, isNull);
      expect(find.text('Start new scan'), findsOneWidget);
    });
  }

  testWidgets(
    'existing native account is offered before birthday without importing',
    (tester) async {
      final api = ScanApi()..response = Completer();
      final opened = <String>[];
      final camera = Camera();
      final h = await mount(
        tester,
        api: api,
        camera: camera,
        existingAccountLookup: (draft) async {
          expect(draft.canonicalBytes, [1, 2, 3]);
          return _vaultMatch;
        },
        quantumSafeKeysLookup: (draft) async {
          expect(draft.canonicalBytes, [1, 2, 3]);
          return 'none';
        },
        openExistingAccount: (uuid) async => opened.add(uuid),
      );
      if (kAppFormFactor == AppFormFactor.desktop) {
        expect(find.text(testL10n.vaultPreparingCamera), findsOneWidget);
        expect(find.byType(QrScanOverlay), findsNothing);
      }
      camera.initialization.complete();
      await settle(tester);
      if (kAppFormFactor == AppFormFactor.desktop) {
        expect(find.byType(QrScanOverlay), findsOneWidget);
      }
      h.cameras.first.stream.add(Uint8List.fromList([8, 1, 16, 1]));
      api.response!.complete(complete());
      await settle(tester);
      expect(find.text('Open account'), findsNothing);
      if (kAppFormFactor == AppFormFactor.desktop) {
        expect(find.text(testL10n.onboardingCheckingAccounts), findsOneWidget);
        expect(find.byType(QrScanOverlay), findsNothing);
      }
      h.cameras.first.stopped.complete(true);
      await settle(tester);
      expect(find.text('This account is already in Vizor.'), findsOneWidget);
      expect(h.confirmation, isNull);
      await tester.tap(find.text('Open account'));
      await settle(tester);
      expect(opened, ['existing']);
      expect(find.text('Home route'), findsOneWidget);
    },
  );

  registerAccountRescanTests();

  if (kAppFormFactor == AppFormFactor.desktop) {
    testWidgets('a scan opened from Receive goes back to Receive', (
      tester,
    ) async {
      final h = await mount(
        tester,
        scanLocation: kVaultQuantumSafeScanLocation,
      );
      await tester.tap(find.text('Back'));
      await tester.pump();
      h.cameras.first.stopped.complete(true);
      await settle(tester);
      expect(find.text('Receive route transparent'), findsOneWidget);
    });
  }

  testWidgets(
    'camera stream failure retires before showing the existing retry',
    (tester) async {
      final h = await mount(tester);
      final camera = h.cameras.single;
      camera.stream.addError(
        const VaultCameraException(VaultCameraFailure.unavailable),
      );
      await settle(tester);
      expect(find.text('Try again'), findsOneWidget);
      expect(h.api.closed, ['owner-1']);
      camera.release();
      await settle(tester);
      expect(find.text('Camera unavailable'), findsOneWidget);
      expect(
        find.text(VaultCameraFailure.unavailable.message(testL10n)),
        findsOneWidget,
      );
      await tester.tap(find.text('Try again'));
      await settle(tester);
      expect(h.cameras, hasLength(2));
      expect(h.api.opened, ['test', 'test']);
    },
  );

  testWidgets(
    'permission-denied action opens Settings without reopening the camera',
    (tester) async {
      const settings = MethodChannel('com.zcash.wallet/camera_permission');
      var opens = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(settings, (
        call,
      ) async {
        expect(call.method, 'openSettings');
        opens++;
        return true;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          settings,
          null,
        ),
      );
      final camera = Camera()
        ..running = false
        ..failure = VaultCameraFailure.permissionDenied;
      camera.release();
      final h = await mount(tester, camera: camera);
      expect(find.text('Camera access is off'), findsOneWidget);
      await tester.tap(find.text('Open settings'));
      await settle(tester);
      expect(opens, 1);
      expect(h.cameras, hasLength(1));
      expect(h.api.opened, isEmpty);
    },
  );
  testWidgets(
    'direct import entry returns to the intro after stopping camera',
    (tester) async {
      final h = await mount(
        tester,
        scanLocation:
            '/onboarding/vault/scan?entry=import-method&from=add-account',
      );
      expect(
        find.text('On Vizor Vault, open Connect wallet, then scan that QR.'),
        findsOneWidget,
      );
      expect(find.textContaining('viewing access'), findsNothing);
      await tester.tap(find.text('How to Connect'));
      await tester.pump();
      expect(find.text('Intro route'), findsNothing);
      h.cameras.first.stopped.complete(true);
      await settle(tester);
      expect(find.text('Intro route'), findsOneWidget);
      expect(
        h.router.routeInformationProvider.value.uri.toString(),
        '/onboarding/vault/intro?entry=import-method&from=add-account',
      );
    },
  );

  testWidgets('late superseded parse cannot settle a fresh scan owner', (
    tester,
  ) async {
    final gate = Completer<String?>();
    final h = await mount(tester, redirectGate: gate);
    h.cameras.first.stopped.complete(true);
    h.router.go('/delayed');
    await settle(tester);
    h.router.go('/onboarding/vault/scan');
    await settle(tester);
    await tester.tap(find.text('Start new scan'));
    await settle(tester);
    expect(h.cameras, hasLength(2));
    gate.complete('/elsewhere');
    await settle(tester);
    expect(find.text('Other route'), findsNothing);
    expect(find.byType(VaultDesktopScanner), findsOneWidget);
    expect(h.cameras[1].retireCalls, 0);
    expect(h.api.opened, ['test', 'test']);
  });

  testWidgets(
    'downstream redirect keeps scan stopped until navigation commits',
    (tester) async {
      final gate = Completer<String?>();
      final h = await mount(tester, redirectGate: gate);
      h.cameras.first.stopped.complete(true);
      h.router.go('/delayed');
      await settle(tester);
      expect(h.api.closed, ['owner-1']);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester);
      expect(h.api.opened, ['test']);
      expect(h.cameras, hasLength(1));
      expect(find.text('Start new scan'), findsNothing);
      gate.complete('/elsewhere');
      await settle(tester);
      expect(find.text('Other route'), findsOneWidget);
      expect(h.api.opened, ['test']);
    },
  );

  testWidgets(
    'complete waits for camera retirement before forwarding exact draft',
    (tester) async {
      final api = ScanApi()..response = Completer();
      final h = await mount(tester, api: api);
      h.cameras.first.stream.add(Uint8List.fromList([8, 1, 16, 1]));
      api.response!.complete(complete());
      for (var i = 0; i < 20 && h.cameras.first.retireCalls == 0; i++) {
        await tester.pump();
      }
      expect(h.confirmation, isNull);
      expect(h.cameras.first.retireCalls, 1);
      h.cameras.first.stopped.complete(true);
      await settle(tester);
      expect(find.text('Account route'), findsOneWidget);
      expect(h.confirmation!.draft.walletNetwork, 'test');
      expect(h.confirmation!.draft.canonicalBytes, [1, 2, 3]);
      expect(api.closed, isEmpty);
    },
  );

  testWidgets(
    'background during camera start never opens native and resume waits stop',
    (tester) async {
      final camera = Camera();
      final h = await mount(tester, camera: camera);
      expect(h.api.opened, isEmpty);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      camera.initialization.complete();
      await settle(tester);
      expect(h.api.opened, isEmpty);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester);
      expect(h.cameras, hasLength(1));
      camera.stopped.complete(true);
      await settle(tester);
      expect(h.cameras, hasLength(2));
      expect(h.api.opened, ['test']);
    },
  );

  testWidgets(
    'external route change drains pending camera before replacement',
    (tester) async {
      final camera = Camera();
      final h = await mount(tester, camera: camera);
      h.router.go('/elsewhere');
      await settle(tester);
      expect(find.text('Other route'), findsNothing);
      camera.initialization.complete();
      await settle(tester);
      expect(find.text('Other route'), findsNothing);
      camera.stopped.complete(true);
      await settle(tester);
      expect(find.text('Other route'), findsOneWidget);
      expect(h.api.opened, isEmpty);
    },
  );

  testWidgets(
    'invalid birthday redirect leaves existing scan able to retry freshly',
    (tester) async {
      final h = await mount(tester);
      h.cameras.first.stopped.complete(true);
      h.router.go('/onboarding/vault/birthday');
      await settle(tester);
      expect(find.text('Start new scan'), findsOneWidget);
      await tester.tap(find.text('Start new scan'));
      await settle(tester);
      expect(h.cameras, hasLength(2));
      expect(h.api.opened, ['test', 'test']);
      expect(h.api.closed, ['owner-1']);
    },
  );

  testWidgets(
    'late complete after background cannot navigate and new scan is fresh',
    (tester) async {
      final api = ScanApi()..response = Completer();
      final h = await mount(tester, api: api);
      h.cameras.first.stream.add(Uint8List.fromList([8, 1, 16, 1]));
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      h.cameras.first.stopped.complete(true);
      api.response!.complete(complete());
      await settle(tester);
      expect(h.confirmation, isNull);
      expect(api.closed, ['owner-1']);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester);
      expect(api.opened, ['test', 'test']);
    },
  );

  testWidgets(
    'network change clears current scan before opening a mainnet scan',
    (tester) async {
      final h = await mount(tester);
      (h.container.read(rpcEndpointProvider.notifier) as Network).change(
        'main',
      );
      h.cameras.first.stopped.complete(true);
      await settle(tester);
      expect(h.api.closed, ['owner-1']);
      await tester.tap(find.text('Start new scan'));
      await settle(tester);
      expect(h.api.opened, ['test', 'main']);
      expect(h.cameras, hasLength(2));
    },
  );

  testWidgets('camera retirement failure remains blocked across retries', (
    tester,
  ) async {
    final h = await mount(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    h.cameras.first.stopped.complete(false);
    await settle(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    expect(
      find.text('Camera cleanup failed. Close and reopen Vizor.'),
      findsOneWidget,
    );
    expect(h.cameras, hasLength(1));
    expect(h.api.opened, ['test']);
  });

  testWidgets('native open failure renders redacted recoverable error', (
    tester,
  ) async {
    final api = ScanApi()..openFails = true;
    final h = await mount(tester, api: api);
    h.cameras.first.stopped.complete(true);
    await settle(tester);
    expect(
      find.text('Could not start the scanner. Try again.'),
      findsOneWidget,
    );
    expect(find.textContaining('private native diagnostics'), findsNothing);
    expect(find.text('Start new scan'), findsOneWidget);
  });
}

const _vaultMatch = native.VaultAccountMatch(
  accountUuid: 'existing',
  hardwareSignerKind: 'vault',
);

void registerAccountRescanTests() {
  testWidgets(
    'network recovery notice is shown before opening a fresh scanner',
    (tester) async {
      final h = await mount(
        tester,
        scanLocation: '/onboarding/vault/scan?notice=network-changed',
      );
      expect(
        find.text(
          'The network changed. Scan the account QR on Vizor Vault again.',
        ),
        findsOneWidget,
      );
      expect(h.api.opened, isEmpty);
      expect(h.cameras.single.retireCalls, 0);
      await tester.tap(find.text('Start new scan'));
      await settle(tester);
      expect(h.api.opened, ['test']);
      h.api.response = Completer()..complete(complete());
      h.cameras.single.release();
      h.cameras.single.stream.add(Uint8List.fromList([8, 1, 16, 1]));
      await settle(tester);
      expect(find.text('Account route'), findsOneWidget);
      if (kAppFormFactor != AppFormFactor.mobile) return;
      h.router.pop();
      await settle(tester);
      expect(h.api.opened, ['test', 'test']);
      expect(
        find.text(
          'The network changed. Scan the account QR on Vizor Vault again.',
        ),
        findsNothing,
      );
    },
  );

  for (final (signer, detail) in [
    (null, testL10n.vaultExistingSoftwareAccount),
    ('keystone', testL10n.vaultExistingHardwareAccount('Keystone')),
    ('ledger', testL10n.vaultExistingHardwareAccount('Ledger')),
    ('unavailable', null),
  ]) {
    for (final keys in [0, 1]) {
      testWidgets(
        'existing ${signer ?? "software"} account opens without a Vault key check (keys=$keys)',
        (tester) async {
          final api = ScanApi()..response = Completer();
          final opened = <String>[];
          var keyChecks = 0;
          final h = await mount(
            tester,
            api: api,
            existingAccountLookup: (_) async => native.VaultAccountMatch(
              accountUuid: 'matched',
              hardwareSignerKind: signer,
            ),
            quantumSafeKeysLookup: (_) async {
              keyChecks++;
              throw StateError('Not a Vault account');
            },
            openExistingAccount: (uuid) async => opened.add(uuid),
          );
          h.cameras.first.stream.add(Uint8List.fromList([8, 1, 16, 1]));
          api.response!.complete(complete(quantumSafeKeys: keys));
          h.cameras.first.stopped.complete(true);
          await settle(tester);
          expect(keyChecks, 0);
          expect(
            find.text(testL10n.vaultThisAccountIsAlreadyInVizor),
            findsOneWidget,
          );
          if (detail != null) {
            expect(find.text(detail), findsOneWidget);
          } else {
            expect(
              find.text(testL10n.vaultExistingSoftwareAccount),
              findsNothing,
            );
          }
          expect(find.text(testL10n.vaultStartNewScan), findsNothing);
          expect(h.confirmation, isNull);
          expect(opened, isEmpty);
          await tester.tap(find.text(testL10n.vaultOpenAccount));
          await settle(tester);
          expect(opened, ['matched']);
          expect(find.text('Home route'), findsOneWidget);
        },
      );
    }
  }

  testWidgets(
    'a new account with Quantum-Safe keys goes to normal confirmation',
    (tester) async {
      final api = ScanApi()..response = Completer();
      final h = await mount(tester, api: api);
      h.cameras.first.stream.add(Uint8List.fromList([8, 1, 16, 1]));
      api.response!.complete(complete(quantumSafeKeys: 1));
      h.cameras.first.stopped.complete(true);
      await settle(tester);
      expect(h.confirmation!.addQuantumSafeTo, isNull);
      expect(h.confirmation!.draft.quantumSafeKeys, 1);
      expect(find.text(testL10n.vaultOpenAccount), findsNothing);
    },
  );

  for (final lookup in ['account', 'keys']) {
    testWidgets('a failed $lookup lookup offers a fresh scan', (tester) async {
      final api = ScanApi()..response = Completer();
      final h = await mount(
        tester,
        api: api,
        existingAccountLookup: (_) async {
          if (lookup == 'account') throw StateError('read failed');
          return _vaultMatch;
        },
        quantumSafeKeysLookup: (_) async => throw StateError('read failed'),
      );
      h.cameras.first.stream.add(Uint8List.fromList([8, 1, 16, 1]));
      api.response!.complete(complete(quantumSafeKeys: 1));
      h.cameras.first.stopped.complete(true);
      await settle(tester);
      expect(h.confirmation, isNull);
      expect(
        find.text(testL10n.vaultCouldNotCheckThisAccountStartA),
        findsOneWidget,
      );
      expect(find.text(testL10n.vaultStartNewScan), findsOneWidget);
      expect(find.text(testL10n.vaultOpenAccount), findsNothing);
    });
  }

  for (final entry in ['', '?entry=receive', '?entry=home']) {
    testWidgets('Mainnet ignores shielded updates on rescan $entry', (
      tester,
    ) async {
      final api = ScanApi()..response = Completer();
      final h = await mount(
        tester,
        api: api,
        network: 'main',
        scanLocation: '/onboarding/vault/scan$entry',
        existingAccountLookup: (_) async => _vaultMatch,
        quantumSafeKeysLookup: (_) async => 'add_shielded',
      );
      h.cameras.first.stream.add(Uint8List.fromList([8, 1, 16, 1]));
      api.response!.complete(complete(hasShieldedKeys: true));
      h.cameras.first.stopped.complete(true);
      await settle(tester);
      expect(h.confirmation, isNull);
      expect(
        find.text(
          entry == '?entry=home'
              ? testL10n.vaultCouldNotConnectThisAccountTryAgain
              : testL10n.vaultThisAccountIsAlreadyInVizor,
        ),
        findsOneWidget,
      );
    });
  }

  testWidgets(
    'a Vault rescan checks for new shielded keys without public keys',
    (tester) async {
      final api = ScanApi()..response = Completer();
      final h = await mount(
        tester,
        api: api,
        existingAccountLookup: (_) async => _vaultMatch,
        quantumSafeKeysLookup: (_) async => 'add_shielded',
      );
      h.cameras.first.stream.add(Uint8List.fromList([8, 1, 16, 1]));
      api.response!.complete(complete());
      h.cameras.first.stopped.complete(true);
      await settle(tester);
      expect(h.confirmation!.addQuantumSafeTo, 'existing');
      expect(h.confirmation!.shieldedOnly, isTrue);
    },
  );

  testWidgets('a rescan of an account without Quantum-Safe offers to add it', (
    tester,
  ) async {
    final api = ScanApi()..response = Completer();
    final looked = <List<int>>[];
    final h = await mount(
      tester,
      api: api,
      existingAccountLookup: (_) async => _vaultMatch,
      quantumSafeKeysLookup: (draft) async {
        looked.add(draft.canonicalBytes);
        return 'add';
      },
    );
    h.cameras.first.stream.add(Uint8List.fromList([8, 1, 16, 1]));
    api.response!.complete(complete(quantumSafeKeys: 2));
    await settle(tester);
    h.cameras.first.stopped.complete(true);
    await settle(tester);
    expect(looked, [
      [1, 2, 3],
    ]);
    expect(find.text('This account is already in Vizor.'), findsNothing);
    expect(h.confirmation!.addQuantumSafeTo, 'existing');
    expect(h.confirmation!.draft.quantumSafeKeys, 2);
    if (kAppFormFactor == AppFormFactor.desktop) {
      // Keeps the desktop sidebar to the two steps of adding.
      expect(
        h.router.routeInformationProvider.value.uri.toString(),
        '/onboarding/vault/account?entry=receive',
      );
    }
  });

  for (final (status, message) in [
    ('same', 'This account is already in Vizor.'),
    ('none', 'This account is already in Vizor.'),
    (
      'different',
      "This QR's Quantum-Safe keys don't match this account in Vizor.",
    ),
  ]) {
    testWidgets('a rescan whose keys are $status offers only the account', (
      tester,
    ) async {
      final api = ScanApi()..response = Completer();
      final opened = <String>[];
      final h = await mount(
        tester,
        api: api,
        existingAccountLookup: (_) async => _vaultMatch,
        quantumSafeKeysLookup: (_) async => status,
        openExistingAccount: (uuid) async => opened.add(uuid),
      );
      h.cameras.first.stream.add(Uint8List.fromList([8, 1, 16, 1]));
      api.response!.complete(complete(quantumSafeKeys: 2));
      await settle(tester);
      h.cameras.first.stopped.complete(true);
      await settle(tester);
      expect(find.text(message), findsOneWidget);
      expect(h.confirmation, isNull);
      await tester.tap(find.text('Open account'));
      await settle(tester);
      expect(opened, ['existing']);
    });
  }

  testWidgets('Home rescan refuses an export without shielded keys', (
    tester,
  ) async {
    final api = ScanApi()..response = Completer();
    final h = await mount(
      tester,
      api: api,
      pushScan: kAppFormFactor == AppFormFactor.mobile,
      scanLocation: kVaultHomeScanLocation,
      existingAccountLookup: (_) async => _vaultMatch,
      quantumSafeKeysLookup: (_) async => 'add',
    );
    h.cameras.first.stream.add(Uint8List.fromList([8, 1, 16, 1]));
    api.response!.complete(complete(quantumSafeKeys: 2));
    await settle(tester);
    h.cameras.first.stopped.complete(true);
    await settle(tester);
    expect(h.confirmation, isNull);
    expect(
      find.text(testL10n.vaultCouldNotConnectThisAccountTryAgain),
      findsOneWidget,
    );
  });

  for (final home in [true, false]) {
    for (final existing in ['existing', 'other', null]) {
      testWidgets(
        '${home ? 'Home' : 'Receive'} rescan checks the selected account against $existing',
        (tester) async {
          final api = ScanApi()..response = Completer();
          final h = await mount(
            tester,
            api: api,
            pushScan: kAppFormFactor == AppFormFactor.mobile,
            scanLocation: home
                ? kVaultHomeScanLocation
                : kVaultQuantumSafeScanLocation,
            existingAccountLookup: (_) async => existing == null
                ? null
                : native.VaultAccountMatch(
                    accountUuid: existing,
                    hardwareSignerKind: 'vault',
                  ),
            quantumSafeKeysLookup: (_) async => home ? 'add_shielded' : 'add',
          );
          h.cameras.first.stream.add(Uint8List.fromList([8, 1, 16, 1]));
          api.response!.complete(
            complete(quantumSafeKeys: 2, hasShieldedKeys: home),
          );
          await settle(tester);
          h.cameras.first.stopped.complete(true);
          await settle(tester);
          if (existing == 'existing') {
            expect(h.confirmation?.addQuantumSafeTo, existing);
            expect(h.confirmation?.fromHome, home);
          } else {
            expect(h.confirmation, isNull);
            expect(
              find.text(testL10n.vaultQuantumSafeAccountMismatch),
              findsOneWidget,
            );
            expect(find.text('Open account'), findsNothing);
          }
        },
      );
    }
  }
}

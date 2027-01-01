import 'package:zcash_wallet/src/features/ledger/services/ledger_operation_lifecycle.dart';
import 'package:zcash_wallet/src/providers/voting/voting_home_cache_provider.dart';
import 'package:zcash_wallet/src/services/voting/voting_file_cache.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/storage/wallet_paths.dart';
import 'package:zcash_wallet/src/core/storage/enhance_pir_preference_store.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import 'package:zcash_wallet/src/core/storage/linux_keyring_coordinator.dart';
import 'package:zcash_wallet/src/features/address_book/models/address_book_contact.dart';
import 'package:zcash_wallet/src/features/address_book/providers/address_book_provider.dart';
import 'package:zcash_wallet/src/features/payment_links/models/vizor_payment_link.dart';
import 'package:zcash_wallet/src/features/payment_links/providers/payment_link_claim_lifecycle_registry_provider.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_received_store.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_recovery_store.dart';
import 'package:zcash_wallet/src/features/send/services/recent_send_recipients.dart';
import 'package:zcash_wallet/src/features/voting/voting_flow_models.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/enhance_pir_provider.dart';
import 'package:zcash_wallet/src/providers/network_privacy_provider.dart';
import 'package:zcash_wallet/src/providers/voting/voting_share_tracking_registry_provider.dart';
import 'package:zcash_wallet/src/providers/voting/voting_submission_guard_provider.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';

// Regtest has no private lookups in any build. Testnet has them on the NU9 devnet.
const _unsupportedNetwork = kZcashNu9Devnet ? 'regtest' : 'test';

final _rustApi = _AccountMutationRustApiFake();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() => RustLib.initMock(api: _rustApi));
  tearDownAll(RustLib.dispose);
  setUp(() {
    _rustApi.reset();
    SharedPreferences.setMockInitialValues({});
  });

  for (final reset in [false, true]) {
    test(
      '${reset ? "reset" : "delete"} drains Ledger before touching wallet data and resumes after failure',
      () async {
        FlutterSecureStorage.setMockInitialValues({});
        final ledger = LedgerOperationLifecycle();
        final gate = Completer<void>();
        final operation = ledger.run(() => gate.future);
        var destructiveWorkStarted = false;
        final claims = PaymentLinkClaimLifecycleRegistry();
        claims.register(
          owner: Object(),
          quiesceAndDrain: () async {
            destructiveWorkStarted = true;
            throw StateError('stop before wallet deletion');
          },
          resume: () {},
        );
        final container = ProviderContainer(
          overrides: [
            appBootstrapProvider.overrideWithValue(_bootstrapWithAccounts()),
            ledgerOperationLifecycleProvider.overrideWithValue(ledger),
            paymentLinkClaimLifecycleRegistryProvider.overrideWithValue(claims),
          ],
        );
        addTearDown(container.dispose);
        await container.read(accountProvider.future);
        final account = container.read(accountProvider.notifier);
        final mutation = reset
            ? account.resetWallet()
            : account.removeAccount('account-2');
        final expectation = expectLater(mutation, throwsStateError);
        await Future<void>.delayed(Duration.zero);
        expect(ledger.isPaused, isTrue);
        expect(destructiveWorkStarted, isFalse);
        expect(_rustApi.deletedAccountUuids, isEmpty);
        await expectLater(ledger.run(() async {}), throwsStateError);
        gate.complete();
        await operation;
        await expectation;
        expect(destructiveWorkStarted, isTrue);
        expect(ledger.isPaused, isFalse);
      },
    );
  }

  test('Linux rejects account changes while another mutation waits', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final coordinator = LinuxKeyringCoordinator.testing();
    addTearDown(coordinator.dispose);
    final container = ProviderContainer(
      overrides: [
        appBootstrapProvider.overrideWithValue(_bootstrapWithAccounts()),
        linuxKeyringCoordinatorProvider.overrideWithValue(coordinator),
      ],
    );
    addTearDown(container.dispose);
    await container.read(accountProvider.future);
    final account = container.read(accountProvider.notifier);
    final release = Completer<void>();
    final first = coordinator.runMutation(() => release.future);
    try {
      final changes = <Future<Object?> Function()>[
        () => account.createAccount(),
        () => account.createAccountFromMnemonic(mnemonic: 'unused fixture'),
        () => account.importAccount(mnemonic: 'unused fixture'),
        () => account.switchAccount('account-2'),
        () => account.renameAccount('account-1', 'Changed'),
        () => account.updateProfilePicture('account-1', 'unused'),
        () => account.removeAccount('account-2'),
        () => account.resetWallet(),
        () => account.importKeystoneAccount(
          name: 'Unused',
          ufvk: '',
          seedFingerprint: [],
          zip32Index: 0,
          birthdayHeight: 0,
        ),
        () => account.importLedgerAccount(
          name: 'Unused',
          ufvk: '',
          seedFingerprint: [],
          zip32Index: 0,
          birthdayHeight: 0,
        ),
        () => account.importLinkedWalletAccounts(
          network: 'main',
          accountsToImport: [],
        ),
      ];
      for (final change in changes) {
        await expectLater(
          change(),
          throwsA(isA<WalletMutationBusyException>()),
        );
      }
      expect(
        container.read(accountProvider).value!.activeAccountUuid,
        'account-1',
      );
      expect(await AppSecureStore.instance.readPlain(kWalletDbNameKey), isNull);
      expect(coordinator.hasPendingMutation, isTrue);
    } finally {
      release.complete();
      await first;
    }
    expect(coordinator.hasPendingMutation, isFalse);
  });

  group('account switch locking', () {
    late ProviderContainer container;
    late AccountNotifier accounts;
    late Directory supportDirectory;
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');

    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      supportDirectory = await Directory.systemTemp.createTemp(
        'vizor-switch-lock-',
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            pathProvider,
            (_) async => supportDirectory.path,
          );
      container = ProviderContainer(
        overrides: [
          appBootstrapProvider.overrideWithValue(_bootstrapWithAccounts()),
          appSecurityProvider.overrideWith(_SwitchTestSecurityNotifier.new),
        ],
      );
      await container.read(accountProvider.future);
      accounts = container.read(accountProvider.notifier);
    });

    tearDown(() async {
      container.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProvider, null);
      await supportDirectory.delete(recursive: true);
    });

    for (final unlockFirst in [false, true]) {
      test(
        'lock defers voting cache reset until the last guard (unlock first: $unlockFirst)',
        () async {
          final guards = container.read(votingSubmissionGuardProvider.notifier);
          final first = guards.acquire(
            accountUuid: 'account-1',
            roundId: 'first',
          );
          final second = guards.acquire(
            accountUuid: 'account-1',
            roundId: 'second',
          );
          final other = guards.acquire(
            accountUuid: 'account-2',
            roundId: 'third',
          );
          final security =
              container.read(appSecurityProvider.notifier)
                  as _SwitchTestSecurityNotifier;
          security.lock();
          accounts.clearSensitiveStateForLock();
          expect(container.read(accountProvider).value!.activeAddress, isNull);
          guards.release(first);
          await pumpEventQueue();
          expect(_rustApi.votingResets, isEmpty);
          if (unlockFirst) security.unlockForTest();
          guards.release(second);
          await pumpEventQueue();
          expect(
            _rustApi.votingResets,
            unlockFirst ? isEmpty : equals(['account-1']),
          );
          guards.release(other);
        },
      );
    }

    test('an already locked wallet does not start an account switch', () async {
      container.read(appSecurityProvider.notifier).lock();
      await accounts.switchAccount('account-2');
      expect(_rustApi.requestedAccounts, isEmpty);
      expect(
        container.read(accountProvider).value!.activeAccountUuid,
        'account-1',
      );
      expect(
        await const FlutterSecureStorage().read(key: 'zcash_active_account'),
        isNull,
      );
    });

    test('an unlocked switch resolves the selected account address', () async {
      await accounts.switchAccount('account-2');
      expect(
        container.read(accountProvider).value!.activeAccountUuid,
        'account-2',
      );
      expect(
        container.read(accountProvider).value!.activeAddress,
        'u1account-2-address',
      );
    });

    test('a failed lookup never carries an address across accounts', () async {
      await accounts.switchAccount('account-2');
      expect(
        container.read(accountProvider).requireValue.activeAddress,
        'u1account-2-address',
      );
      _rustApi.lookupStarted = Completer<void>();
      _rustApi.lookupGate = Completer<String>();
      final switching = accounts.switchAccount('account-1');
      await _rustApi.lookupStarted.future;
      _rustApi.lookupGate!.completeError(StateError('address unavailable'));
      await switching;
      final selected = container.read(accountProvider).requireValue;
      expect(selected.activeAccountUuid, 'account-1');
      expect(selected.activeAddress, isNull);
    });

    for (final lookupFails in [false, true]) {
      test(
        'locking during lookup keeps the selected account without an address (failure: $lookupFails)',
        () async {
          _rustApi.lookupGate = Completer<String>();
          final switching = accounts.switchAccount('account-2');
          await _rustApi.lookupStarted.future;
          container.read(appSecurityProvider.notifier).lock();
          accounts.clearSensitiveStateForLock();
          if (lookupFails) {
            _rustApi.lookupGate!.completeError(
              StateError('address lookup failed'),
            );
          } else {
            _rustApi.lookupGate!.complete('u1account-2-address');
          }
          await switching;
          final state = container.read(accountProvider).value!;
          expect(container.read(appSecurityProvider).requiresUnlock, isTrue);
          expect(state.activeAddress, isNull);
          expect(state.activeAccountUuid, 'account-2');
          expect(state.accounts, hasLength(2));
          expect(
            await const FlutterSecureStorage().read(
              key: 'zcash_active_account',
            ),
            'account-2',
          );
          _rustApi.lookupGate = null;
          (container.read(appSecurityProvider.notifier)
                  as _SwitchTestSecurityNotifier)
              .unlockForTest();
          await accounts.restoreAfterUnlock();
          expect(_rustApi.requestedAccounts, ['account-2', 'account-2']);
          expect(
            container.read(accountProvider).value!.activeAddress,
            'u1account-2-address',
          );
        },
      );
    }
  });

  test('wallet db cleanup paths include main db and voting sidecar files', () {
    const dbPath = '/tmp/zcash_wallet.db';

    final cleanupPaths = walletDbCleanupPaths(dbPath);

    expect(cleanupPaths, [
      '/tmp/zcash_wallet.db',
      '/tmp/zcash_wallet.db-journal',
      '/tmp/zcash_wallet.db-wal',
      '/tmp/zcash_wallet.db-shm',
      '/tmp/zcash_wallet.db.voting',
      '/tmp/zcash_wallet.db.voting-journal',
      '/tmp/zcash_wallet.db.voting-wal',
      '/tmp/zcash_wallet.db.voting-shm',
      '/tmp/zcash_wallet.db.receive.redb',
    ]);
  });

  test('wallet db cleanup paths are stable for empty db path', () {
    final cleanupPaths = walletDbCleanupPaths('');

    expect(cleanupPaths, [
      '',
      '-journal',
      '-wal',
      '-shm',
      '.voting',
      '.voting-journal',
      '.voting-wal',
      '.voting-shm',
      '.receive.redb',
    ]);
  });

  test('wallet db cleanup directories hold the recovery companions', () {
    expect(walletDbCleanupDirectories('/tmp/zcash_wallet.db'), [
      '/tmp/zcash_wallet.db.tpir',
    ]);
  });

  test(
    'the orphan sweep deletes only non-current companion directories',
    () async {
      final supportDirectory = Directory.systemTemp.createTempSync(
        'vizor-companion-sweep',
      );
      addTearDown(() => supportDirectory.deleteSync(recursive: true));
      String at(String name) =>
          '${supportDirectory.path}${Platform.pathSeparator}$name';
      final current = Directory(at('zcash_wallet_a.db.tpir'))..createSync();
      final orphan = Directory(at('zcash_wallet_b.db.tpir'))..createSync();
      File(
        '${orphan.path}${Platform.pathSeparator}account.sqlite',
      ).writeAsStringSync('companion');
      final notADirectory = File(at('zcash_wallet_c.db.tpir'))
        ..writeAsStringSync('');
      final unrelated = Directory(at('tor'))..createSync();

      await deleteOrphanCompanionDirectories(
        at('zcash_wallet_a.db'),
        resolveSupportDirectory: () async => supportDirectory,
      );
      expect(current.existsSync(), isTrue);
      expect(orphan.existsSync(), isFalse);
      expect(notADirectory.existsSync(), isTrue);
      expect(unrelated.existsSync(), isTrue);

      // With no current wallet, every companion directory is an orphan.
      await deleteOrphanCompanionDirectories(
        null,
        resolveSupportDirectory: () async => supportDirectory,
      );
      expect(current.existsSync(), isFalse);
      expect(unrelated.existsSync(), isTrue);
    },
  );

  test(
    'a reset with undeletable companions keeps the wallet and its name',
    () async {
      const dbName = 'zcash_wallet_companions.db';
      FlutterSecureStorage.setMockInitialValues({kWalletDbNameKey: dbName});
      final supportDirectory = Directory.systemTemp.createTempSync(
        'vizor-companion-reset',
      );
      String at(String name) =>
          '${supportDirectory.path}${Platform.pathSeparator}$name';
      final database = File(at(dbName))..writeAsStringSync('wallet');
      final companions = Directory(at('$dbName.tpir'))..createSync();
      File(
        '${companions.path}${Platform.pathSeparator}account.sqlite',
      ).writeAsStringSync('companion');
      final orphan = Directory(at('zcash_wallet_old.db.tpir'))..createSync();
      // Without write permission its entries cannot be deleted.
      expect(Process.runSync('chmod', ['500', companions.path]).exitCode, 0);
      addTearDown(() {
        Process.runSync('chmod', ['700', companions.path]);
        supportDirectory.deleteSync(recursive: true);
      });
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProvider, (call) async {
            if (call.method == 'getApplicationSupportDirectory') {
              return supportDirectory.path;
            }
            throw MissingPluginException('Unexpected path provider call.');
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathProvider, null);
      });
      final container = ProviderContainer(
        overrides: [
          appBootstrapProvider.overrideWithValue(_bootstrapWithAccounts()),
        ],
      );
      addTearDown(container.dispose);
      await container.read(accountProvider.future);

      await expectLater(
        container.read(accountProvider.notifier).resetWallet(),
        throwsA(
          isA<WalletResetException>().having(
            (error) => error.dbDeleted,
            'dbDeleted',
            isFalse,
          ),
        ),
      );
      // Companions go before the database, so the wallet is intact and its
      // stored name still finds it.
      expect(database.existsSync(), isTrue);
      expect(_rustApi.evictionFilePresent, [true]);
      expect(await AppSecureStore.instance.readPlain(kWalletDbNameKey), dbName);

      // Once they can be deleted, a retry removes the wallet, its companions
      // and any left by an earlier wallet.
      Process.runSync('chmod', ['700', companions.path]);
      await container.read(accountProvider.notifier).resetWallet();
      expect(database.existsSync(), isFalse);
      expect(_rustApi.evictionFilePresent, [true, true, false]);
      expect(companions.existsSync(), isFalse);
      expect(orphan.existsSync(), isFalse);
    },
  );

  test(
    'wallet reset cleanup removes only payment-link claim directories',
    () async {
      final supportDirectory = Directory.systemTemp.createTempSync(
        'vizor-payment-link-reset',
      );
      addTearDown(() {
        if (supportDirectory.existsSync()) {
          supportDirectory.deleteSync(recursive: true);
        }
      });
      final mainName = paymentLinkClaimWalletDirectoryNameFor(
        network: 'main',
        identityHash: List.filled(64, 'a').join(),
      );
      final regtestName = paymentLinkClaimWalletDirectoryNameFor(
        network: 'regtest',
        identityHash: List.filled(64, 'b').join(),
      );
      final mainClaimDirectory = Directory(
        '${supportDirectory.path}${Platform.pathSeparator}$mainName',
      )..createSync();
      final regtestClaimDirectory = Directory(
        '${supportDirectory.path}${Platform.pathSeparator}$regtestName',
      )..createSync();
      final unrelatedDirectory = Directory(
        '${supportDirectory.path}${Platform.pathSeparator}'
        '${kPaymentLinkClaimWalletDirectoryPrefix}draft',
      )..createSync();

      await deletePaymentLinkClaimWalletDirectories(
        resolveSupportDirectory: () async => supportDirectory,
      );

      expect(mainClaimDirectory.existsSync(), isFalse);
      expect(regtestClaimDirectory.existsSync(), isFalse);
      expect(unrelatedDirectory.existsSync(), isTrue);
    },
  );

  test('claim cleanup filtered by network spares other networks', () async {
    final supportDirectory = Directory.systemTemp.createTempSync(
      'vizor-payment-link-reset-network',
    );
    addTearDown(() {
      if (supportDirectory.existsSync()) {
        supportDirectory.deleteSync(recursive: true);
      }
    });
    final mainName = paymentLinkClaimWalletDirectoryNameFor(
      network: 'main',
      identityHash: List.filled(64, 'a').join(),
    );
    final regtestName = paymentLinkClaimWalletDirectoryNameFor(
      network: 'regtest',
      identityHash: List.filled(64, 'b').join(),
    );
    final mainClaimDirectory = Directory(
      '${supportDirectory.path}${Platform.pathSeparator}$mainName',
    )..createSync();
    final regtestClaimDirectory = Directory(
      '${supportDirectory.path}${Platform.pathSeparator}$regtestName',
    )..createSync();

    await deletePaymentLinkClaimWalletDirectories(
      network: ZcashNetwork.regtest.name,
      resolveSupportDirectory: () async => supportDirectory,
    );

    expect(regtestClaimDirectory.existsSync(), isFalse);
    expect(mainClaimDirectory.existsSync(), isTrue);
  });

  test('wallet reset surfaces payment-link claim cleanup failure', () async {
    await expectLater(
      clearPaymentLinkClaimWalletsForReset(
        deleteDirectories: () async {
          throw StateError('claim cleanup failed');
        },
      ),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'claim cleanup failed',
        ),
      ),
    );
  });

  test('wallet reset attempts every matching claim directory', () async {
    final supportDirectory = Directory.systemTemp.createTempSync(
      'vizor-payment-link-reset-failures',
    );
    addTearDown(() {
      if (supportDirectory.existsSync()) {
        supportDirectory.deleteSync(recursive: true);
      }
    });
    final firstName = paymentLinkClaimWalletDirectoryNameFor(
      network: 'main',
      identityHash: List.filled(64, 'a').join(),
    );
    final secondName = paymentLinkClaimWalletDirectoryNameFor(
      network: 'main',
      identityHash: List.filled(64, 'b').join(),
    );
    Directory(
      '${supportDirectory.path}${Platform.pathSeparator}$firstName',
    ).createSync();
    Directory(
      '${supportDirectory.path}${Platform.pathSeparator}$secondName',
    ).createSync();
    final attempted = <String>[];

    await expectLater(
      deletePaymentLinkClaimWalletDirectories(
        resolveSupportDirectory: () async => supportDirectory,
        deleteDirectory: (directory) async {
          final name = directory.path.split(Platform.pathSeparator).last;
          attempted.add(name);
          if (name == firstName) throw StateError('first delete failed');
          await directory.delete(recursive: true);
        },
      ),
      throwsStateError,
    );

    expect(attempted, containsAll([firstName, secondName]));
    expect(
      Directory(
        '${supportDirectory.path}${Platform.pathSeparator}$secondName',
      ).existsSync(),
      isFalse,
    );
  });

  test(
    'wallet reset clears the tor data directory and route preference',
    () async {
      SharedPreferences.setMockInitialValues({kTorEnabledPreferenceKey: true});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final torDirectory = Directory.systemTemp.createTempSync(
        'vizor-tor-reset',
      );
      addTearDown(() {
        if (torDirectory.existsSync()) torDirectory.deleteSync(recursive: true);
      });
      File(
        '${torDirectory.path}${Platform.pathSeparator}state.json',
      ).writeAsStringSync('{}');
      var directoryExistedWhenRouteSwitched = false;

      await clearTorPrivacyStateForReset(
        switchRouteToDirect: () async {
          directoryExistedWhenRouteSwitched = torDirectory.existsSync();
        },
        resolveTorDirectory: () async => torDirectory.path,
      );

      expect(directoryExistedWhenRouteSwitched, isTrue);
      expect(torDirectory.existsSync(), isFalse);
      final preferences = await SharedPreferences.getInstance();
      expect(preferences.getBool(kTorEnabledPreferenceKey), isNull);
    },
  );

  test(
    'wallet reset keeps the tor directory when the route stays on tor',
    () async {
      SharedPreferences.setMockInitialValues({kTorEnabledPreferenceKey: true});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final torDirectory = Directory.systemTemp.createTempSync(
        'vizor-tor-reset',
      );
      addTearDown(() {
        if (torDirectory.existsSync()) torDirectory.deleteSync(recursive: true);
      });

      await clearTorPrivacyStateForReset(
        switchRouteToDirect: () async => throw StateError('tor still running'),
        resolveTorDirectory: () async => torDirectory.path,
      );

      expect(torDirectory.existsSync(), isTrue);
      final preferences = await SharedPreferences.getInstance();
      expect(preferences.getBool(kTorEnabledPreferenceKey), isNull);
    },
  );

  test('wallet reset survives tor cleanup failures', () async {
    final torDirectory = Directory.systemTemp.createTempSync('vizor-tor-reset');
    addTearDown(() {
      if (torDirectory.existsSync()) torDirectory.deleteSync(recursive: true);
    });

    await clearTorPrivacyStateForReset(
      switchRouteToDirect: () async {},
      resolveTorDirectory: () async => torDirectory.path,
      openPreferences: () async => throw StateError('preferences unavailable'),
    );

    expect(torDirectory.existsSync(), isFalse);
  });

  test('wallet link duplicate import errors are recognized', () {
    expect(
      isWalletLinkDuplicateImportError(
        const _FakeAnyhowException(
          'This Ledger account is already in your wallet.',
        ),
      ),
      isTrue,
    );
    expect(
      isWalletLinkDuplicateImportError(
        Exception('This account is already in your wallet.'),
      ),
      isTrue,
    );
    expect(
      isWalletLinkDuplicateImportError(
        const _FakeAnyhowException(
          'This Keystone account is already in your wallet.',
        ),
      ),
      isTrue,
    );
    expect(
      isWalletLinkDuplicateImportError(
        const _FakeAnyhowException(
          'Failed to import account: An account corresponding to the data '
          'provided already exists in the wallet with UUID '
          '00000000-0000-0000-0000-000000000000.',
        ),
      ),
      isTrue,
    );
    expect(
      isWalletLinkDuplicateImportError(Exception('Failed to parse UFVK.')),
      isFalse,
    );
  });

  for (final (saved, failClear) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    test(
      'wallet reset reapplies saved private queries ($saved), retrying marker failure ($failClear)',
      () async {
        SharedPreferences.setMockInitialValues({
          kEnhancePirEnabledPreferenceKey: saved,
          kTransparentOptOutPendingKey: true,
        });
        final native = <bool>[];
        final optOut = _ResetOptOutStore()..failClear = failClear;
        FlutterSecureStorage.setMockInitialValues({});
        final supportDirectory = Directory.systemTemp.createTempSync(
          'vizor-enhance-pir-reset',
        );
        addTearDown(() {
          if (supportDirectory.existsSync()) {
            supportDirectory.deleteSync(recursive: true);
          }
        });
        const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathProvider, (call) async {
              if (call.method == 'getApplicationSupportDirectory') {
                return supportDirectory.path;
              }
              throw MissingPluginException('Unexpected path provider call.');
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(pathProvider, null);
        });

        final container = ProviderContainer(
          overrides: [
            transparentOptOutStoreProvider.overrideWithValue(optOut),
            enhancePirBackgroundSinkProvider.overrideWithValue((enabled) async {
              native.add(enabled);
            }),
            transparentPolicyStartupProvider.overrideWithValue(
              const TransparentPolicyStartup(optOutPending: true),
            ),
            appBootstrapProvider.overrideWithValue(
              _bootstrapWithAccounts(enhancePirEnabled: true),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(accountProvider.future);

        expect(container.read(enhancePirProvider), isTrue);
        if (failClear) {
          await expectLater(
            container.read(accountProvider.notifier).resetWallet(),
            throwsA(
              isA<WalletResetException>().having(
                (error) => error.dbDeleted,
                'deleted database',
                isTrue,
              ),
            ),
          );
          expect(container.read(accountProvider).value!.accounts, isNotEmpty);
          expect(_rustApi.enhancePirEnabledValues, isEmpty);
          expect(native, isEmpty);
          expect(container.read(enhancePirProvider), isTrue);
          optOut.failClear = false;
        }
        await container.read(accountProvider.notifier).resetWallet();

        // The saved choice survives; the pending transition belonged to the
        // deleted wallet and must not change a replacement wallet's policy.
        expect(container.read(enhancePirProvider), saved);
        expect(_rustApi.enhancePirEnabledValues, [saved]);
        expect(native, [saved]);
        expect(container.read(transparentOptOutPendingProvider), isFalse);
        final preferences = await SharedPreferences.getInstance();
        expect(preferences.getBool(kEnhancePirEnabledPreferenceKey), saved);
        expect(preferences.getBool(kTransparentOptOutPendingKey), isNull);
      },
    );
  }

  test('private recovery ignores stale enabled state off mainnet', () {
    final container = ProviderContainer(
      overrides: [
        appBootstrapProvider.overrideWithValue(
          _bootstrapWithAccounts(
            network: _unsupportedNetwork,
            enhancePirEnabled: true,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    expect(container.read(enhancePirAvailableProvider), isFalse);
    expect(container.read(enhancePirProvider), isFalse);
  });

  test(
    'wallet link import rejects cross-network links before fresh wallet import',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final container = ProviderContainer(
        overrides: [
          appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
        ],
      );
      addTearDown(container.dispose);

      await container.read(accountProvider.future);

      await expectLater(
        container
            .read(accountProvider.notifier)
            .importLinkedWalletAccounts(
              network: 'test',
              accountsToImport: const [
                LinkedWalletAccountImport(
                  name: 'Testnet account',
                  birthdayHeight: 280000,
                  zip32AccountIndex: 0,
                  isHardware: false,
                  isSeedAnchor: true,
                  mnemonic: 'abandon abandon abandon abandon abandon abandon',
                ),
              ],
            ),
        throwsA(
          isA<WalletLinkNetworkMismatchException>().having(
            (error) => error.detail,
            'detail',
            'Linked wallet network does not match the current app network.',
          ),
        ),
      );

      expect(container.read(accountProvider).value?.accounts, isEmpty);
    },
  );

  test(
    'next active account stays unchanged when removing a non-active account',
    () {
      const accounts = [
        AccountInfo(uuid: 'account-1', name: 'Primary', order: 0),
        AccountInfo(uuid: 'account-2', name: 'Savings', order: 1),
        AccountInfo(uuid: 'account-3', name: 'Travel', order: 2),
      ];
      const previous = AccountState(
        accounts: accounts,
        activeAccountUuid: 'account-1',
      );

      final next = resolveNextActiveAccountUuidAfterRemoval(
        previousState: previous,
        removedAccount: accounts[1],
        remainingAccounts: [accounts[0], accounts[2].copyWith(order: 1)],
      );

      expect(next, 'account-1');
    },
  );

  test(
    'next active account clamps removed active index into remaining list',
    () {
      const removed = AccountInfo(uuid: 'account-3', name: 'Travel', order: 99);
      const remaining = [
        AccountInfo(uuid: 'account-1', name: 'Primary', order: 0),
        AccountInfo(uuid: 'account-2', name: 'Savings', order: 1),
      ];
      const previous = AccountState(
        accounts: [...remaining, removed],
        activeAccountUuid: 'account-3',
      );

      final next = resolveNextActiveAccountUuidAfterRemoval(
        previousState: previous,
        removedAccount: removed,
        remainingAccounts: remaining,
      );

      expect(next, 'account-2');
    },
  );

  test(
    'destructive account mutations are rejected while voting submission is guarded',
    () async {
      final container = ProviderContainer(
        overrides: [
          appBootstrapProvider.overrideWithValue(_bootstrapWithAccounts()),
        ],
      );
      addTearDown(container.dispose);

      await container.read(accountProvider.future);
      final guard = container
          .read(votingSubmissionGuardProvider.notifier)
          .acquire(accountUuid: 'account-1', roundId: 'round-1');

      var held = false;
      container
          .read(votingSubmissionGuardProvider.notifier)
          .retainDatabase(
            accountUuid: guard.accountUuid,
            roundId: guard.roundId,
            retain: () {
              held = true;
              return () {
                held = false;
              };
            },
          );
      expect(held, isTrue);

      await expectLater(
        container.read(accountProvider.notifier).removeAccount('account-2'),
        throwsA(isA<VotingSubmissionInProgressException>()),
      );
      await expectLater(
        container.read(accountProvider.notifier).resetWallet(),
        throwsA(isA<VotingSubmissionInProgressException>()),
      );

      final state = container.read(accountProvider).value!;
      expect(state.activeAccountUuid, 'account-1');
      expect(state.accounts, hasLength(2));

      expect(held, isTrue);
      container.read(votingSubmissionGuardProvider.notifier).release(guard);
      expect(held, isFalse);
    },
  );

  test(
    'failed destructive account mutations request share restoration',
    () async {
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProvider, (call) async {
            throw PlatformException(code: 'db-path-unavailable');
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathProvider, null);
      });

      final shareTracking = VotingShareTrackingRegistry();
      var restoreRequests = 0;
      shareTracking.addRestoreRequestListener(() => restoreRequests++);
      final container = ProviderContainer(
        overrides: [
          appBootstrapProvider.overrideWithValue(
            _bootstrapWithAccounts(enhancePirEnabled: true),
          ),
          votingShareTrackingRegistryProvider.overrideWithValue(shareTracking),
        ],
      );
      addTearDown(container.dispose);
      await container.read(accountProvider.future);

      await expectLater(
        container.read(accountProvider.notifier).removeAccount('account-2'),
        throwsA(isA<PlatformException>()),
      );
      expect(shareTracking.isQuiesced('account-2'), isFalse);
      expect(restoreRequests, 1);

      await expectLater(
        container.read(accountProvider.notifier).resetWallet(),
        throwsA(isA<PlatformException>()),
      );
      expect(shareTracking.isQuiesced('account-1'), isFalse);
      expect(restoreRequests, 2);
      expect(container.read(enhancePirProvider), isTrue);
      expect(_rustApi.enhancePirEnabledValues, isEmpty);
    },
  );

  test(
    'only full wallet reset clears shared contacts and their search query',
    () async {
      _mockAccountRemovalPlatform();
      final container = ProviderContainer(
        overrides: [
          appBootstrapProvider.overrideWithValue(_bootstrapWithAccounts()),
        ],
      );
      addTearDown(container.dispose);
      await container.read(accountProvider.future);
      final accounts = container.read(accountProvider.notifier);
      final repository = container.read(addressBookRepositoryProvider);
      Future<AddressBookContact> add(String label) => container
          .read(addressBookProvider.notifier)
          .addContact(
            label: label,
            network: AddressBookNetwork.zcash,
            address: 'u1$label',
            profilePictureId: 'pfp-01',
          );

      final old = await add('Alice');
      container.read(addressBookProvider.notifier).setQuery('Ali');
      await accounts.switchAccount('account-2');
      expect(
        container.read(addressBookProvider).requireValue.contacts.single.id,
        old.id,
      );
      await accounts.removeAccount('account-1');
      expect(
        container.read(addressBookProvider).requireValue.contacts.single.id,
        old.id,
      );
      expect((await repository.loadContacts()).single.id, old.id);

      await accounts.resetWallet();
      expect(await repository.loadContacts(), isEmpty);
      final cleared = await container.read(addressBookProvider.future);
      expect(cleared.contacts, isEmpty);
      expect(cleared.query, isEmpty);

      final fresh = await add('Bob');
      expect((await repository.loadContacts()).single.id, fresh.id);
    },
  );

  test('successful account removal requests share restoration', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final supportDirectory = Directory.systemTemp.createTempSync(
      'vizor-account-removal',
    );
    addTearDown(() {
      if (supportDirectory.existsSync()) {
        supportDirectory.deleteSync(recursive: true);
      }
    });
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (call) async {
          if (call.method == 'getApplicationSupportDirectory') {
            return supportDirectory.path;
          }
          throw MissingPluginException('Unexpected path provider call.');
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProvider, null);
    });

    final shareTracking = VotingShareTrackingRegistry();
    var restoreRequests = 0;
    shareTracking.addRestoreRequestListener(() => restoreRequests++);
    final container = ProviderContainer(
      overrides: [
        appBootstrapProvider.overrideWithValue(_bootstrapWithAccounts()),
        votingShareTrackingRegistryProvider.overrideWithValue(shareTracking),
      ],
    );
    addTearDown(container.dispose);
    await container.read(accountProvider.future);

    await container.read(accountProvider.notifier).removeAccount('account-2');

    expect(shareTracking.isQuiesced('account-2'), isFalse);
    expect(restoreRequests, 1);
    expect(_rustApi.deletedAccountUuids, ['account-2']);
    expect(
      container
          .read(accountProvider)
          .value!
          .accounts
          .map((account) => account.uuid),
      ['account-1'],
    );
  });

  test('account removal deletes only that account\'s send recents', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final supportDirectory = Directory.systemTemp.createTempSync(
      'vizor-account-removal',
    );
    addTearDown(() {
      if (supportDirectory.existsSync()) {
        supportDirectory.deleteSync(recursive: true);
      }
    });
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (call) async {
          if (call.method == 'getApplicationSupportDirectory') {
            return supportDirectory.path;
          }
          throw MissingPluginException('Unexpected path provider call.');
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProvider, null);
    });

    final container = ProviderContainer(
      overrides: [
        appBootstrapProvider.overrideWithValue(_bootstrapWithAccounts()),
      ],
    );
    addTearDown(container.dispose);
    await container.read(accountProvider.future);
    final recents = container.read(sendRecentRecipientStoreProvider);
    const recipient = SendRecentRecipient(
      address: 'u1recipient',
      isShielded: true,
    );
    await recents.record(accountUuid: 'account-1', recipient: recipient);
    await recents.record(accountUuid: 'account-2', recipient: recipient);

    await container.read(accountProvider.notifier).removeAccount('account-2');

    expect(await recents.load(accountUuid: 'account-2'), isEmpty);
    expect(await recents.load(accountUuid: 'account-1'), hasLength(1));
  });

  test('note cleanup still runs when Home cache persistence fails', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final supportDirectory = Directory.systemTemp.createTempSync(
      'vizor-account-removal',
    );
    addTearDown(() {
      if (supportDirectory.existsSync()) {
        supportDirectory.deleteSync(recursive: true);
      }
    });
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (call) async {
          if (call.method == 'getApplicationSupportDirectory') {
            return supportDirectory.path;
          }
          throw MissingPluginException('Unexpected path provider call.');
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProvider, null);
    });

    final shareTracking = VotingShareTrackingRegistry();
    var restoreRequests = 0;
    shareTracking.addRestoreRequestListener(() => restoreRequests++);
    final container = ProviderContainer(
      overrides: [
        appBootstrapProvider.overrideWithValue(_bootstrapWithAccounts()),
        votingHomeCacheStoreProvider.overrideWithValue(
          _FailingHomeCacheStore(),
        ),
        votingShareTrackingRegistryProvider.overrideWithValue(shareTracking),
      ],
    );
    addTearDown(container.dispose);
    await container.read(accountProvider.future);

    final root = '${await getWalletDbPath()}.voting-cache';
    final removedNotes = File(
      '$root/${VotingFileCache.digest('account-2')}/notes.json',
    );
    final keptNotes = File(
      '$root/${VotingFileCache.digest('account-1')}/notes.json',
    );
    for (final file in [removedNotes, keptNotes]) {
      await file.parent.create(recursive: true);
      await file.writeAsString('{}');
    }
    await container.read(accountProvider.notifier).removeAccount('account-2');
    expect(await removedNotes.parent.exists(), false);
    expect(await keptNotes.exists(), true);

    expect(shareTracking.isQuiesced('account-2'), isFalse);
    expect(restoreRequests, 1);
    expect(_rustApi.deletedAccountUuids, ['account-2']);
    expect(
      container
          .read(accountProvider)
          .value!
          .accounts
          .map((account) => account.uuid),
      ['account-1'],
    );
  });

  test(
    'a redeemed Gift Card allows account deletion with recovery still retained',
    () => _expectAccountDeletionDrainsLiveShareTracking(redeemedCard: true),
  );

  test(
    'account deletion drains live share tracking before the wallet mutation',
    () => _expectAccountDeletionDrainsLiveShareTracking(),
  );

  test(
    'mobile account deletion drains live share tracking before the wallet mutation',
    () => _expectAccountDeletionDrainsLiveShareTracking(),
    tags: ['mobile'],
  );

  test('drain failures resume tracking after destructive mutations', () async {
    final shareTracking = VotingShareTrackingRegistry();
    var restoreRequests = 0;
    shareTracking.addRestoreRequestListener(() => restoreRequests++);
    final container = ProviderContainer(
      overrides: [
        appBootstrapProvider.overrideWithValue(_bootstrapWithAccounts()),
        votingShareTrackingRegistryProvider.overrideWithValue(shareTracking),
      ],
    );
    addTearDown(container.dispose);
    await container.read(accountProvider.future);

    final deleteOwner = Object();
    expect(
      shareTracking.register(
        key: const VotingSessionKey(
          accountUuid: 'account-2',
          roundId: 'round-delete',
        ),
        owner: deleteOwner,
        stopAndDrain: () async => throw StateError('delete drain failed'),
      ),
      isTrue,
    );

    await expectLater(
      container.read(accountProvider.notifier).removeAccount('account-2'),
      throwsA(isA<StateError>()),
    );
    expect(shareTracking.isQuiesced('account-2'), isFalse);
    expect(restoreRequests, 1);

    final resetOwner = Object();
    expect(
      shareTracking.register(
        key: const VotingSessionKey(
          accountUuid: 'account-1',
          roundId: 'round-reset',
        ),
        owner: resetOwner,
        stopAndDrain: () async => throw StateError('reset drain failed'),
      ),
      isTrue,
    );

    await expectLater(
      container.read(accountProvider.notifier).resetWallet(),
      throwsA(isA<StateError>()),
    );
    expect(shareTracking.isQuiesced('account-1'), isFalse);
    expect(restoreRequests, 2);
  });

  test(
    'wallet reset drains Gift Card claims before resolving the DB',
    () async {
      final lifecycle = PaymentLinkClaimLifecycleRegistry();
      final drainStarted = Completer<void>();
      final drainGate = Completer<void>();
      var resumeCalls = 0;
      lifecycle.register(
        owner: Object(),
        quiesceAndDrain: () async {
          drainStarted.complete();
          await drainGate.future;
        },
        resume: () => resumeCalls++,
      );
      final pathRequested = Completer<void>();
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProvider, (call) async {
            if (!pathRequested.isCompleted) pathRequested.complete();
            throw PlatformException(code: 'db-path-unavailable');
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathProvider, null);
      });
      final container = ProviderContainer(
        overrides: [
          appBootstrapProvider.overrideWithValue(_bootstrapWithAccounts()),
          paymentLinkClaimLifecycleRegistryProvider.overrideWithValue(
            lifecycle,
          ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(accountProvider.future);

      final reset = container.read(accountProvider.notifier).resetWallet();
      await drainStarted.future;

      expect(pathRequested.isCompleted, isFalse);
      drainGate.complete();
      await expectLater(reset, throwsA(isA<PlatformException>()));
      expect(pathRequested.isCompleted, isTrue);
      expect(resumeCalls, 1);
    },
  );

  test('account removal drains Gift Card claims before counting the in-flight '
      'ones', () async {
    final receivedStorage = _AccountTestPaymentLinkReceivedStorage();
    final receivedStore = PaymentLinkReceivedStore(receivedStorage);
    final link = VizorPaymentLink(
      network: 'main',
      address: 'u1accountremovaldrainpaymentlink',
      amountZatoshi: BigInt.from(100000),
      mnemonic: List.filled(24, 'abandon').join(' '),
      birthdayHeight: 3_456_789,
      label: 'Payment link',
      createdAt: DateTime.utc(2026, 9, 3),
    );
    await receivedStore.saveReady(link);

    // A claim into account-2 that was already submitting when the deletion
    // started: it finishes while the drain waits, so the record turns
    // `receiving` only after the count would have read zero.
    final lifecycle = PaymentLinkClaimLifecycleRegistry();
    var resumeCalls = 0;
    lifecycle.register(
      owner: Object(),
      quiesceAndDrain: () async {
        await receivedStore.markReceiving(
          claimSubmittedAt: DateTime.utc(2026, 8, 28),
          address: link.address,
          destinationAccountUuid: 'account-2',
          claimTxids: 'claim-txid',
        );
      },
      resume: () => resumeCalls++,
    );
    final container = ProviderContainer(
      overrides: [
        appBootstrapProvider.overrideWithValue(_bootstrapWithAccounts()),
        paymentLinkReceivedStoreProvider.overrideWithValue(receivedStore),
        paymentLinkClaimLifecycleRegistryProvider.overrideWithValue(lifecycle),
      ],
    );
    addTearDown(container.dispose);
    await container.read(accountProvider.future);

    await expectLater(
      container.read(accountProvider.notifier).removeAccount('account-2'),
      throwsA(
        isA<PaymentLinkInFlightClaimsException>().having(
          (error) => error.count,
          'count',
          1,
        ),
      ),
    );
    expect(container.read(accountProvider).value!.accounts, hasLength(2));
    expect(
      _rustApi.deletedAccountUuids,
      isEmpty,
      reason: 'the account a finished claim paid into must not be deleted',
    );
    expect(resumeCalls, 1);
  });

  test(
    'account removal proceeds while it owns an unshared funded Gift Card',
    () async {
      _mockAccountRemovalPlatform();
      final recoveryStorage = _AccountTestPaymentLinkRecoveryStorage();
      final recoveryStore = PaymentLinkRecoveryStore(recoveryStorage);
      final link = VizorPaymentLink(
        network: 'main',
        address: 'u1accountremovalpaymentlink',
        amountZatoshi: BigInt.from(100000),
        mnemonic: List.filled(24, 'abandon').join(' '),
        birthdayHeight: 3_456_789,
        label: 'Payment link',
        createdAt: DateTime.utc(2026, 8, 7),
      );
      await recoveryStore.saveDraft(
        claimFeeReserveZatoshi: BigInt.from(10000),
        link: link,
        sourceAccountUuid: 'account-2',
      );
      await recoveryStore.markFunded(
        address: link.address,
        fundingTxids: 'funding-txid',
      );
      final container = ProviderContainer(
        overrides: [
          appBootstrapProvider.overrideWithValue(_bootstrapWithAccounts()),
          paymentLinkRecoveryStoreProvider.overrideWithValue(recoveryStore),
        ],
      );
      addTearDown(container.dispose);

      await container.read(accountProvider.future);

      await container.read(accountProvider.notifier).removeAccount('account-2');

      expect(container.read(accountProvider).value!.accounts, hasLength(1));
      expect(_rustApi.deletedAccountUuids, ['account-2']);
    },
  );

  group('unshared Gift Card recheck after draining', () {
    Future<ProviderContainer> containerWithFundedCard() async {
      final recoveryStore = PaymentLinkRecoveryStore(
        _AccountTestPaymentLinkRecoveryStorage(),
      );
      final link = VizorPaymentLink(
        network: 'main',
        address: 'u1accountremovalrecheck',
        amountZatoshi: BigInt.from(100000),
        mnemonic: List.filled(24, 'abandon').join(' '),
        birthdayHeight: 3_456_789,
        label: 'Payment link',
        createdAt: DateTime.utc(2026, 9, 1),
      );
      await recoveryStore.saveDraft(
        claimFeeReserveZatoshi: BigInt.from(10000),
        link: link,
        sourceAccountUuid: 'account-2',
      );
      await recoveryStore.markFunded(
        address: link.address,
        fundingTxids: 'funding-txid',
      );
      final container = ProviderContainer(
        overrides: [
          appBootstrapProvider.overrideWithValue(_bootstrapWithAccounts()),
          paymentLinkRecoveryStoreProvider.overrideWithValue(recoveryStore),
        ],
      );
      addTearDown(container.dispose);
      await container.read(accountProvider.future);
      return container;
    }

    test('aborts removal when the count rose after confirmation', () async {
      final container = await containerWithFundedCard();

      await expectLater(
        container
            .read(accountProvider.notifier)
            .removeAccount('account-2', confirmedUnsharedGiftCardCount: 0),
        throwsA(
          isA<UnsharedGiftCardsChangedException>()
              .having((error) => error.confirmedCount, 'confirmedCount', 0)
              .having((error) => error.count, 'count', 1),
        ),
      );
      expect(container.read(accountProvider).value!.accounts, hasLength(2));
      expect(_rustApi.deletedAccountUuids, isEmpty);
    });

    test('proceeds when the count is unchanged', () async {
      _mockAccountRemovalPlatform();
      final container = await containerWithFundedCard();

      await container
          .read(accountProvider.notifier)
          .removeAccount('account-2', confirmedUnsharedGiftCardCount: 1);

      expect(_rustApi.deletedAccountUuids, ['account-2']);
    });

    test('asks again without a count when the recheck fails', () async {
      final storage = _AccountTestPaymentLinkRecoveryStorage()
        ..readError = StateError('recovery store unreadable');
      final container = ProviderContainer(
        overrides: [
          appBootstrapProvider.overrideWithValue(_bootstrapWithAccounts()),
          paymentLinkRecoveryStoreProvider.overrideWithValue(
            PaymentLinkRecoveryStore(storage),
          ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(accountProvider.future);

      await expectLater(
        container
            .read(accountProvider.notifier)
            .removeAccount('account-2', confirmedUnsharedGiftCardCount: 0),
        throwsA(
          isA<UnsharedGiftCardsChangedException>().having(
            (error) => error.count,
            'count',
            isNull,
          ),
        ),
      );
      expect(_rustApi.deletedAccountUuids, isEmpty);

      _mockAccountRemovalPlatform();
      await container
          .read(accountProvider.notifier)
          .removeAccount('account-2', confirmedUnsharedGiftCardCount: null);

      expect(_rustApi.deletedAccountUuids, ['account-2']);
    });

    test('aborts a wallet reset when the count rose', () async {
      final container = await containerWithFundedCard();

      await expectLater(
        container
            .read(accountProvider.notifier)
            .resetWallet(confirmedUnsharedGiftCardCount: 0),
        throwsA(isA<UnsharedGiftCardsChangedException>()),
      );
      expect(container.read(accountProvider).value!.accounts, hasLength(2));
      expect(_rustApi.deletedAccountUuids, isEmpty);
    });
  });

  group('Gift Card drafts that never reached the network', () {
    VizorPaymentLink link(String address) => VizorPaymentLink(
      network: 'main',
      address: address,
      amountZatoshi: BigInt.from(100000),
      mnemonic: List.filled(24, 'abandon').join(' '),
      birthdayHeight: 3_456_789,
      label: 'Payment link',
      createdAt: DateTime.utc(2026, 8, 7),
    );

    Future<void> prepare(
      PaymentLinkRecoveryStore store,
      String address,
      String accountUuid,
    ) async {
      await store.saveDraft(
        claimFeeReserveZatoshi: BigInt.from(10000),
        link: link(address),
        sourceAccountUuid: accountUuid,
      );
      await store.markPrepared(
        address: address,
        fundingTxid: 'prepared-$address',
        expiryHeight: 3_456_829,
      );
    }

    test('do not block removal and are dropped with the account', () async {
      _mockAccountRemovalPlatform();
      final recoveryStore = PaymentLinkRecoveryStore(
        _AccountTestPaymentLinkRecoveryStorage(),
      );
      await prepare(recoveryStore, 'u1removedaccountdraft', 'account-2');
      await prepare(recoveryStore, 'u1keptaccountdraft', 'account-1');
      final container = ProviderContainer(
        overrides: [
          appBootstrapProvider.overrideWithValue(_bootstrapWithAccounts()),
          paymentLinkRecoveryStoreProvider.overrideWithValue(recoveryStore),
        ],
      );
      addTearDown(container.dispose);
      await container.read(accountProvider.future);

      await container.read(accountProvider.notifier).removeAccount('account-2');

      expect(_rustApi.deletedAccountUuids, ['account-2']);
      expect(
        [for (final record in await recoveryStore.load()) record.link.address],
        ['u1keptaccountdraft'],
      );
    });

    test('keep a draft past the broadcast boundary on removal', () async {
      _mockAccountRemovalPlatform();
      final recoveryStore = PaymentLinkRecoveryStore(
        _AccountTestPaymentLinkRecoveryStorage(),
      );
      await prepare(recoveryStore, 'u1submitteddraft', 'account-2');
      await recoveryStore.markSubmissionStarted(
        address: 'u1submitteddraft',
        chainHeight: 3_456_800,
      );
      final container = ProviderContainer(
        overrides: [
          appBootstrapProvider.overrideWithValue(_bootstrapWithAccounts()),
          paymentLinkRecoveryStoreProvider.overrideWithValue(recoveryStore),
        ],
      );
      addTearDown(container.dispose);
      await container.read(accountProvider.future);

      await container.read(accountProvider.notifier).removeAccount('account-2');

      expect(_rustApi.deletedAccountUuids, ['account-2']);
      expect(await recoveryStore.load(), hasLength(1));
    });
  });

  test('account removal is rejected while it receives a Gift Card', () async {
    final receivedStorage = _AccountTestPaymentLinkReceivedStorage();
    final receivedStore = PaymentLinkReceivedStore(receivedStorage);
    final link = VizorPaymentLink(
      network: 'main',
      address: 'u1accountremovalreceivedpaymentlink',
      amountZatoshi: BigInt.from(100000),
      mnemonic: List.filled(24, 'abandon').join(' '),
      birthdayHeight: 3_456_789,
      label: 'Payment link',
      createdAt: DateTime.utc(2026, 9, 1),
    );
    await receivedStore.saveReady(link);
    await receivedStore.markReceiving(
      claimSubmittedAt: DateTime.utc(2026, 8, 28),
      address: link.address,
      destinationAccountUuid: 'account-2',
      claimTxids: 'claim-txid',
    );
    final container = ProviderContainer(
      overrides: [
        appBootstrapProvider.overrideWithValue(_bootstrapWithAccounts()),
        paymentLinkReceivedStoreProvider.overrideWithValue(receivedStore),
      ],
    );
    addTearDown(container.dispose);

    await container.read(accountProvider.future);

    await expectLater(
      container.read(accountProvider.notifier).removeAccount('account-2'),
      throwsA(
        isA<PaymentLinkInFlightClaimsException>()
            .having((error) => error.count, 'count', 1)
            .having(
              (error) => error.destinationAccountUuid,
              'destinationAccountUuid',
              'account-2',
            ),
      ),
    );
    expect(container.read(accountProvider).value!.accounts, hasLength(2));
  });

  test(
    'wallet reset is rejected while a Gift Card is being received',
    () async {
      final receivedStorage = _AccountTestPaymentLinkReceivedStorage();
      final receivedStore = PaymentLinkReceivedStore(receivedStorage);
      final link = VizorPaymentLink(
        network: 'main',
        address: 'u1walletresetreceivedpaymentlink',
        amountZatoshi: BigInt.from(100000),
        mnemonic: List.filled(24, 'abandon').join(' '),
        birthdayHeight: 3_456_789,
        label: 'Payment link',
        createdAt: DateTime.utc(2026, 9, 3),
      );
      await receivedStore.saveReady(link);
      await receivedStore.markReceiving(
        claimSubmittedAt: DateTime.utc(2026, 8, 28),
        address: link.address,
        destinationAccountUuid: 'account-2',
        claimTxids: 'claim-txid',
      );

      final lifecycle = PaymentLinkClaimLifecycleRegistry();
      var resumeCalls = 0;
      lifecycle.register(
        owner: Object(),
        quiesceAndDrain: () async {},
        resume: () => resumeCalls++,
      );
      final container = ProviderContainer(
        overrides: [
          appBootstrapProvider.overrideWithValue(_bootstrapWithAccounts()),
          paymentLinkReceivedStoreProvider.overrideWithValue(receivedStore),
          paymentLinkClaimLifecycleRegistryProvider.overrideWithValue(
            lifecycle,
          ),
        ],
      );
      addTearDown(container.dispose);

      await container.read(accountProvider.future);

      await expectLater(
        container.read(accountProvider.notifier).resetWallet(),
        throwsA(
          isA<WalletResetInFlightGiftCardClaimsException>().having(
            (error) => error.count,
            'count',
            1,
          ),
        ),
      );
      // The refusal lands before anything is resolved or deleted, and the claim
      // lifecycle is handed back so the claim can finish.
      expect(container.read(accountProvider).value!.accounts, hasLength(2));
      expect(_rustApi.deletedAccountUuids, isEmpty);
      expect(resumeCalls, 1);
    },
  );

  test('a locked wallet resets despite an in-flight Gift Card claim', () async {
    // A claim cannot advance while locked, so refusing here would never lift
    // and would trap a user whose only way back in is this reset. The DB path
    // is the very next step after the skipped check, so its failure is the
    // proof that the claim check did not stop the reset.
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (call) async {
          throw PlatformException(code: 'db-path-unavailable');
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProvider, null);
    });

    final receivedStorage = _AccountTestPaymentLinkReceivedStorage();
    final receivedStore = PaymentLinkReceivedStore(receivedStorage);
    final link = VizorPaymentLink(
      network: 'main',
      address: 'u1lockedwalletresetpaymentlink',
      amountZatoshi: BigInt.from(100000),
      mnemonic: List.filled(24, 'abandon').join(' '),
      birthdayHeight: 3_456_789,
      label: 'Payment link',
      createdAt: DateTime.utc(2026, 9, 3),
    );
    await receivedStore.saveReady(link);
    await receivedStore.markReceiving(
      claimSubmittedAt: DateTime.utc(2026, 8, 28),
      address: link.address,
      destinationAccountUuid: 'account-2',
      claimTxids: 'claim-txid',
    );

    final container = ProviderContainer(
      overrides: [
        appBootstrapProvider.overrideWithValue(
          _bootstrapWithAccounts(isUnlocked: false),
        ),
        paymentLinkReceivedStoreProvider.overrideWithValue(receivedStore),
      ],
    );
    addTearDown(container.dispose);

    await container.read(accountProvider.future);

    await expectLater(
      container.read(accountProvider.notifier).resetWallet(),
      throwsA(isA<PlatformException>()),
    );
  });

  test(
    'account switching is allowed while voting submission is guarded',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final container = ProviderContainer(
        overrides: [
          appBootstrapProvider.overrideWithValue(_bootstrapWithAccounts()),
        ],
      );
      addTearDown(container.dispose);

      await container.read(accountProvider.future);
      final guard = container
          .read(votingSubmissionGuardProvider.notifier)
          .acquire(accountUuid: 'account-1', roundId: 'round-1');

      await container.read(accountProvider.notifier).switchAccount('account-2');

      final state = container.read(accountProvider).value!;
      expect(state.activeAccountUuid, 'account-2');
      expect(state.accounts, hasLength(2));

      container.read(votingSubmissionGuardProvider.notifier).release(guard);
    },
  );

  test('voting submission guard tracks multiple active jobs', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final notifier = container.read(votingSubmissionGuardProvider.notifier);
    final first = notifier.acquire(
      accountUuid: 'account-1',
      roundId: 'round-1',
    );
    final second = notifier.acquire(
      accountUuid: 'account-2',
      roundId: 'round-2',
    );

    expect(container.read(votingSubmissionGuardProvider), [first, second]);
    expect(notifier.guardForAccount('account-2'), same(second));
  });

  test('voting submission guard keeps nested acquisitions active', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final notifier = container.read(votingSubmissionGuardProvider.notifier);
    final first = notifier.acquire(
      accountUuid: 'account-1',
      roundId: 'round-1',
    );
    final second = notifier.acquire(
      accountUuid: 'account-1',
      roundId: 'round-1',
    );

    expect(first.token, isNot(second.token));
    expect(container.read(votingSubmissionGuardProvider), [first, second]);

    notifier.release(first);

    expect(
      notifier.isGuarded(accountUuid: 'account-1', roundId: 'round-1'),
      isTrue,
    );
    expect(container.read(votingSubmissionGuardProvider), [second]);

    notifier.release(second);

    expect(
      notifier.isGuarded(accountUuid: 'account-1', roundId: 'round-1'),
      isFalse,
    );
    expect(container.read(votingSubmissionGuardProvider), isEmpty);
  });
}

class _FakeAnyhowException implements Exception {
  const _FakeAnyhowException(this.message);

  final String message;

  @override
  String toString() => 'AnyhowException($message)';
}

class _SwitchTestSecurityNotifier extends AppSecurityNotifier {
  @override
  AppSecurityState build() =>
      const AppSecurityState(isPasswordConfigured: true, isUnlocked: true);

  void unlockForTest() => state = state.copyWith(isUnlocked: true);
}

class _AccountMutationRustApiFake implements RustLibApi {
  final evictionFilePresent = <bool>[];
  final deletedAccountUuids = <String>[];
  final requestedAccounts = <String>[];
  final votingResets = <String>[];
  final enhancePirEnabledValues = <bool>[];
  var lookupStarted = Completer<void>();
  Completer<String>? lookupGate;

  void reset() {
    evictionFilePresent.clear();
    deletedAccountUuids.clear();
    requestedAccounts.clear();
    votingResets.clear();
    enhancePirEnabledValues.clear();
    lookupStarted = Completer<void>();
    lookupGate = null;
  }

  @override
  Future<void> crateApiWalletEvictWalletSummaryCache({
    required String dbPath,
  }) async {
    evictionFilePresent.add(File(dbPath).existsSync());
  }

  @override
  Future<String> crateApiWalletGetUnifiedAddress({
    required String dbPath,
    required String network,
    String? accountUuid,
  }) async {
    requestedAccounts.add(accountUuid!);
    if (!lookupStarted.isCompleted) lookupStarted.complete();
    return lookupGate?.future ?? Future.value('u1$accountUuid-address');
  }

  @override
  void crateApiSyncSetEnhancePirEnabled({required bool enabled}) {
    enhancePirEnabledValues.add(enabled);
  }

  @override
  void crateApiSyncSetEnhancePirPreferenceConfirmed({
    required bool confirmed,
  }) {}

  @override
  Future<void> crateApiWalletDeleteAccount({
    required String dbPath,
    required String network,
    required String accountUuid,
  }) async {
    deletedAccountUuids.add(accountUuid);
  }

  @override
  Future<void> crateApiSyncDiscardAllKeystoneMigrationRequests() async {}

  @override
  Future<void> crateApiVotingResetVotingSessionState({
    required String dbPath,
    required String accountUuid,
    String? roundId,
  }) async {
    votingResets.add(accountUuid);
  }

  @override
  Future<int> crateApiVotingDeleteVotingAccountState({
    required String dbPath,
    required String accountUuid,
  }) async => 1;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _expectAccountDeletionDrainsLiveShareTracking({
  bool redeemedCard = false,
}) async {
  FlutterSecureStorage.setMockInitialValues({});
  final supportDirectory = Directory.systemTemp.createTempSync(
    'vizor-account-share-drain',
  );
  addTearDown(() {
    if (supportDirectory.existsSync()) {
      supportDirectory.deleteSync(recursive: true);
    }
  });
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(pathProvider, (call) async {
        if (call.method == 'getApplicationSupportDirectory') {
          return supportDirectory.path;
        }
        throw MissingPluginException('Unexpected path provider call.');
      });
  addTearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, null);
  });

  final shareTracking = VotingShareTrackingRegistry();
  final drainStarted = Completer<void>();
  final drainGate = Completer<void>();
  expect(
    shareTracking.register(
      key: const VotingSessionKey(
        accountUuid: 'account-2',
        roundId: 'round-delete',
      ),
      owner: Object(),
      stopAndDrain: () async {
        if (!drainStarted.isCompleted) drainStarted.complete();
        await drainGate.future;
      },
    ),
    isTrue,
  );

  final receivedStore = PaymentLinkReceivedStore(
    _AccountTestPaymentLinkReceivedStorage(),
  );
  if (redeemedCard) {
    final link = VizorPaymentLink(
      network: 'main',
      address: 'u1redeemed-account',
      amountZatoshi: BigInt.from(100000),
      mnemonic: List.filled(24, 'abandon').join(' '),
      birthdayHeight: 3456789,
      label: 'Payment link',
      createdAt: DateTime.utc(2026, 9, 7),
    );
    await receivedStore.saveReady(link);
    await receivedStore.markClaimStarted(
      address: link.address,
      destinationAccountUuid: 'account-2',
    );
    await receivedStore.markReceiving(
      address: link.address,
      destinationAccountUuid: 'account-2',
      claimTxids: 'claim-tx',
    );
    await receivedStore.markReceived(address: link.address);
    expect((await receivedStore.load()).single.needsClaimRecovery, isTrue);
  }
  final container = ProviderContainer(
    overrides: [
      appBootstrapProvider.overrideWithValue(_bootstrapWithAccounts()),
      votingShareTrackingRegistryProvider.overrideWithValue(shareTracking),
      paymentLinkReceivedStoreProvider.overrideWithValue(receivedStore),
    ],
  );
  addTearDown(container.dispose);
  await container.read(accountProvider.future);

  final ledger = container.read(ledgerOperationLifecycleProvider);
  final ledgerGate = Completer<void>();
  final ledgerWork = ledger.run(() => ledgerGate.future);
  final removal = container
      .read(accountProvider.notifier)
      .removeAccount('account-2');
  await Future<void>.delayed(Duration.zero);
  expect(drainStarted.isCompleted, isFalse);
  expect(_rustApi.deletedAccountUuids, isEmpty);
  expect(ledger.isPaused, isTrue);
  ledgerGate.complete();
  await ledgerWork;
  await drainStarted.future;
  expect(_rustApi.deletedAccountUuids, isEmpty);
  expect(shareTracking.isQuiesced('account-2'), isTrue);

  drainGate.complete();
  await removal;

  expect(_rustApi.deletedAccountUuids, ['account-2']);
  expect(shareTracking.isQuiesced('account-2'), isFalse);
  expect(ledger.isPaused, isFalse);
}

class _AccountTestPaymentLinkRecoveryStorage
    implements PaymentLinkRecoveryStorage {
  String? value;
  Object? readError;

  @override
  Future<void> delete() async => value = null;

  @override
  Future<String?> read() async {
    if (readError case final error?) throw error;
    return value;
  }

  @override
  Future<void> write(
    String nextValue, {
    void Function()? validateBeforeWrite,
  }) async {
    validateBeforeWrite?.call();
    value = nextValue;
  }
}

class _AccountTestPaymentLinkReceivedStorage
    implements PaymentLinkReceivedStorage {
  String? value;

  @override
  Future<void> delete() async => value = null;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String nextValue) async => value = nextValue;
}

AppBootstrapState _bootstrapWithAccounts({
  String? network,
  bool isUnlocked = true,
  bool enhancePirEnabled = false,
}) {
  final effectiveNetwork = network ?? kZcashDefaultNetworkName;
  const accountState = AccountState(
    accounts: [
      AccountInfo(uuid: 'account-1', name: 'Primary', order: 0),
      AccountInfo(uuid: 'account-2', name: 'Keystone', order: 1),
    ],
    activeAccountUuid: 'account-1',
  );
  return AppBootstrapState(
    initialLocation: '/home',
    initialAccountState: accountState,
    initialSyncSnapshot: AppSyncSnapshot.emptyForAccount('account-1'),
    network: effectiveNetwork,
    rpcEndpointConfig: defaultRpcEndpointConfig(effectiveNetwork),
    themeMode: ThemeMode.system,
    privacyModeEnabled: false,
    isPasswordConfigured: true,
    isUnlocked: isUnlocked,
    passwordRotationRecoveryFailed: false,
    enhancePirEnabled: enhancePirEnabled,
  );
}

class _FailingHomeCacheStore implements VotingHomeCacheStore {
  @override
  Future<String?> read() async => null;
  @override
  Future<void> write(String value) async =>
      throw StateError('disk write failed');
}

void _mockAccountRemovalPlatform() {
  FlutterSecureStorage.setMockInitialValues({});
  final supportDirectory = Directory.systemTemp.createTempSync(
    'vizor-account-removal',
  );
  addTearDown(() {
    if (supportDirectory.existsSync()) {
      supportDirectory.deleteSync(recursive: true);
    }
  });
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(pathProvider, (call) async {
        if (call.method == 'getApplicationSupportDirectory') {
          return supportDirectory.path;
        }
        throw MissingPluginException('Unexpected path provider call.');
      });
  addTearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, null);
  });
}

class _ResetOptOutStore implements TransparentOptOutStore {
  bool failClear = false;
  final _store = const SharedPreferencesTransparentOptOutStore();
  @override
  Future<bool> readPending() => _store.readPending();
  @override
  Future<void> writePending(bool pending) async {
    if (!pending && failClear) throw StateError('marker clear failed');
    await _store.writePending(pending);
  }
}

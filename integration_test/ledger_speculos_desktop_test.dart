import 'package:zcash_wallet/src/features/ledger/services/ledger_device_selection.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:fixnum/fixnum.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:grpc/grpc.dart' as grpc;
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/features/activity/screens/swap_activity_detail_screen.dart';
import 'package:zcash_wallet/src/features/address_book/models/address_book_contact.dart';
import 'package:zcash_wallet/src/features/address_book/providers/address_book_provider.dart';
import 'package:zcash_wallet/src/features/home/widgets/ledger_shield_signing_overlay.dart';
import 'package:zcash_wallet/src/features/ledger/ledger_capability.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_account_service.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_signing_service.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_signed_operation_service.dart';
import 'package:zcash_wallet/src/features/ledger/widgets/ledger_access_recovery_modal.dart';
import 'package:zcash_wallet/src/features/ledger/widgets/ledger_signing_modal.dart';
import 'package:zcash_wallet/src/features/ledger/widgets/ledger_procedure.dart';
import 'package:zcash_wallet/src/features/migration/models/pool_crossing.dart';
import 'package:zcash_wallet/src/features/migration/services/pool_migration_service.dart';
import 'package:zcash_wallet/src/features/onboarding/import/import_birthday_estimator.dart';
import 'package:zcash_wallet/src/features/pay/screens/pay_screen.dart';
import 'package:zcash_wallet/src/features/send/screens/send_review_screen.dart';
import 'package:zcash_wallet/src/features/send/screens/send_status_screen.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_activity_navigation.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_deposit_broadcast_result.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';
import 'package:zcash_wallet/src/features/swap/providers/pay_deposit_transaction_provider.dart';
import 'package:zcash_wallet/src/features/swap/providers/pay_selected_asset_store.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_activity_store.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_composer_preferences_store.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_deposit_sender.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_hardware_signing_service.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_max_amount_estimator.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_state_provider.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_zec_staging_address_service.dart';
import 'package:zcash_wallet/src/features/swap/screens/swap_review_screen.dart';
import 'package:zcash_wallet/src/features/swap/screens/swap_screen.dart';
import 'package:zcash_wallet/src/generated/service.pb.dart' as service;
import 'package:zcash_wallet/src/generated/service.pbgrpc.dart' as service_grpc;
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/network_privacy_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/providers/zec_price_change_provider.dart';
import 'package:zcash_wallet/src/rust/api/ledger.dart' as rust_ledger;
import 'package:zcash_wallet/src/rust/api/pool_migration.dart' as rust_pool;
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/rust/api/wallet.dart' as rust_wallet;

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/features/payment_links/models/vizor_payment_link.dart';
import 'package:zcash_wallet/src/features/payment_links/screens/payment_links_screen.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_recovery_store.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_service.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_hardware_signing_service.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import '../test/support/wallet_path_read_blocker.dart';

import 'support/speculos_review.dart';

const _expectedAppVersion = String.fromEnvironment(
  'VIZOR_LEDGER_E2E_APP_VERSION',
  defaultValue: '3.12.0',
);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(initializeZcashWalletRuntime);

  test('account export reports failures through the native stream', () async {
    // Fail before connecting, including in builds without hardware PQ support.
    final events = rust_ledger.ledgerExportAccountWithReceiveKey(
      accountIndex: 0,
      network: 'invalid',
      appVersion: '3.13.0',
    );
    await expectLater(
      events,
      emitsInOrder([
        emitsError(
          predicate<Object>(
            (error) =>
                error.toString().contains(
                  'Ledger is currently supported only',
                ) ||
                error.toString().contains(
                  'Ledger PQ transparent support is disabled',
                ),
          ),
        ),
        emitsDone,
      ]),
    );
  });

  testWidgets('imports and sends with Ledger through Speculos', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final fixture = _Fixture.load();
    final sandboxDirectory = await Directory.systemTemp.createTemp(
      'vizor-ledger-speculos-e2e.',
    );
    final dbPath = '${sandboxDirectory.path}/wallet.db';
    await File(
      dbPath,
    ).writeAsBytes(gzip.decode(fixture.dbGzipBytes), flush: true);
    final security = _LedgerFirstAccountSecurityNotifier();
    final firstAccountDbPath =
        '${sandboxDirectory.path}/first-account-wallet.db';
    final firstAccountImport = _RecordingLedgerFirstAccountImport(
      firstAccountDbPath,
    );

    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('ledger_speculos_import_scope'),
        overrides: [
          appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
          appSecurityProvider.overrideWith(() => security),
          syncProvider.overrideWith(
            () => _FakeSyncNotifier(fixture.accountUuid),
          ),
          ledgerTargetPlatformProvider.overrideWithValue(defaultTargetPlatform),
          ledgerOperationCancellerProvider.overrideWithValue(() async {}),
          ledgerAccountImporterProvider.overrideWithValue(
            firstAccountImport.call,
          ),
          rpcEndpointFailoverProvider.overrideWith(
            _LedgerOnboardingRpcFailoverNotifier.new,
          ),
        ],
        child: const _LedgerFirstAccountOnboardingHarness(),
      ),
    );
    await tester.pumpAndSettle();

    for (final key in [
      'welcome_import_wallet_button',
      'desktop_import_hardware_card',
      'desktop_hardware_ledger_card',
    ]) {
      final action = find.byKey(ValueKey(key));
      expect(action, findsOneWidget);
      await tester.tap(action);
      await tester.pumpAndSettle();
    }
    expect(find.text('Connect Ledger'), findsWidgets);
    expect(find.byKey(const ValueKey('ledger_connect_button')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('ledger_connect_button')));
    await tester.pump();
    final procedureFinder = find.byType(LedgerProcedure);
    expect(procedureFinder, findsOneWidget);
    final procedure = tester.widget<LedgerProcedure>(procedureFinder);
    expect(procedure.currentStep, inInclusiveRange(1, 2));
    expect(procedure.steps[procedure.currentStep].busy, isTrue);
    final connectSpinner = find.descendant(
      of: procedureFinder,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is AppIcon &&
            widget.name == AppIcons.loader &&
            widget.animated,
      ),
    );
    expect(connectSpinner, findsOneWidget);
    final activeLabel = find.descendant(
      of: procedureFinder,
      matching: find.text(procedure.steps[procedure.currentStep].label),
    );
    expect(
      tester.getRect(connectSpinner).left,
      greaterThan(tester.getRect(activeLabel).right),
    );
    expect(
      (tester.getCenter(connectSpinner).dy - tester.getCenter(activeLabel).dy)
          .abs(),
      lessThanOrEqualTo(1),
    );
    final importApproval = approveNextSpeculosReview(fixture.ufvkApiUrl);
    await _pumpUntil(
      tester,
      () {
        if (tester.any(find.text('Could not connect Ledger'))) {
          throw StateError(
            'Ledger account connection failed: ${_visibleTestText(tester)}',
          );
        }
        return tester.any(
          find.byKey(const ValueKey('import_birthday_submit_button')),
        );
      },
      description: 'Ledger birthday route',
      timeout: const Duration(minutes: 2),
    );
    expect(await importApproval, isTrue);
    // The harness advances onboarding faster than a person. Let the shared
    // Speculos instance finish its UFVK status screen before the send flow.
    await Future<void>.delayed(const Duration(seconds: 4));

    await tester.tap(find.text('Enter the block height'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), '2500000');
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('import_birthday_submit_button')),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('customise_account_name_field')),
      'Speculos Ledger',
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('customise_account_finish_button')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('set_password_password_field')),
      findsOneWidget,
    );
    await tester.enterText(
      find.byKey(const ValueKey('set_password_password_field')),
      'LedgerE2e1!',
    );
    await tester.enterText(
      find.byKey(const ValueKey('set_password_confirm_field')),
      'LedgerE2e1!',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('set_password_submit_button')));
    await tester.pumpAndSettle();

    await _pumpUntil(
      tester,
      () => tester.any(find.byKey(const ValueKey('ledger_first_account_home'))),
      description: 'Home after first Ledger account creation',
      timeout: const Duration(minutes: 2),
    );

    final exported = firstAccountImport.account;
    expect(exported, isNotNull);
    expect(exported!.ufvk, fixture.ufvk);
    expect(exported.seedFingerprint, fixture.seedFingerprint);
    expect(exported.accountIndex, fixture.accountIndex);
    expect(ledgerAppVersionAllowsNewAccounts(exported.appVersion), isTrue);
    expect(exported.appVersion, _expectedAppVersion);
    expect(firstAccountImport.name, 'Speculos Ledger');
    expect(firstAccountImport.birthdayHeight, 2500000);
    expect(security.preparedPassword, 'LedgerE2e1!');
    expect(security.commitCount, 1);
    expect(security.rollbackCount, 0);
    final storedFirstAccounts = await rust_wallet.listAccounts(
      dbPath: firstAccountDbPath,
      network: 'main',
    );
    expect(storedFirstAccounts, hasLength(1));
    expect(storedFirstAccounts.single.name, 'Speculos Ledger');
    expect(storedFirstAccounts.single.isHardware, isTrue);
    expect(storedFirstAccounts.single.hardwareSignerKind, 'ledger');
    expect(storedFirstAccounts.single.zip32AccountIndex, fixture.accountIndex);
    // Mainnet imports start scanning after the preceding compiled checkpoint.
    expect(storedFirstAccounts.single.birthdayHeight, 2490001);

    // Match the NU6.2 transaction built by transparent_smoke_pczt.
    final lightwalletd = _AcceptingLightwalletd(chainHeight: 3364600);
    await lightwalletd.start();
    addTearDown(lightwalletd.stop);
    final reviewArgs = SendReviewArgs(
      proposalId: BigInt.one,
      sendFlowId: 'ledger-speculos-send',
      proposalAccountUuid: fixture.accountUuid,
      address: fixture.transparentAddress,
      addressType: 'transparent',
      amountZatoshi: BigInt.from(990000),
      feeZatoshi: BigInt.from(10000),
      needsSaplingParams: false,
    );
    final operationService = _TrackingLedgerSignedOperationService(
      RustLedgerSignedOperationService(
        network: 'main',
        lightwalletdUrl: lightwalletd.url,
        loadWalletDbPath: () async => dbPath,
      ),
    );
    var pcztCreations = 0;
    final sendRouter = GoRouter(
      initialLocation: '/send/review?flow=${reviewArgs.sendFlowId}',
      initialExtra: reviewArgs,
      routes: [
        GoRoute(path: '/send', builder: (_, _) => const SizedBox()),
        GoRoute(path: '/home', builder: (_, _) => const SizedBox()),
        GoRoute(
          path: '/send/review',
          builder: (_, state) =>
              SendReviewScreen(args: state.extra! as SendReviewArgs),
        ),
        GoRoute(
          path: '/send/status',
          builder: (_, state) {
            final payload = state.extra! as LedgerBroadcastArgs;
            return SendStatusScreen(args: payload.reviewArgs, ledger: payload);
          },
        ),
      ],
    );
    addTearDown(sendRouter.dispose);

    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('ledger_speculos_send_scope'),
        overrides: [
          appBootstrapProvider.overrideWithValue(
            _ledgerBootstrap(
              fixture,
              lightwalletd.url,
              initialLocation: '/send/review',
            ),
          ),
          syncProvider.overrideWith(
            () => _FakeSyncNotifier(fixture.accountUuid),
          ),
          addressBookRepositoryProvider.overrideWithValue(
            _EmptyAddressBookRepository(),
          ),
          zecMarketDataSourceProvider.overrideWithValue(
            const _EmptyMarketDataSource(),
          ),
          zecMarketDataCacheProvider.overrideWithValue(
            _MemoryMarketDataCache(),
          ),
          ledgerTargetPlatformProvider.overrideWithValue(defaultTargetPlatform),
          ledgerWalletDbPathProvider.overrideWithValue(() async => dbPath),
          ledgerSendBasePcztCreatorProvider.overrideWithValue(({
            required dbPath,
            required lightwalletdUrl,
            required network,
            required proposalId,
            required sendFlowId,
          }) async {
            pcztCreations++;
            expect(dbPath, endsWith('/wallet.db'));
            expect(lightwalletdUrl, lightwalletd.url);
            expect(network, 'main');
            expect(proposalId, reviewArgs.proposalId);
            expect(sendFlowId, reviewArgs.sendFlowId);
            return Uint8List.fromList(fixture.pcztBytes);
          }),
          ledgerSignedOperationServiceProvider.overrideWithValue(
            operationService,
          ),
        ],
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: sendRouter,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Review send'), findsOneWidget);
    expect(find.byKey(const ValueKey('send_confirm_button')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('send_confirm_button')));
    await tester.pump();
    await _pumpUntil(
      tester,
      () => tester.any(_ledgerReviewPrompt()),
      description: 'Ledger device approval prompt',
      timeout: const Duration(minutes: 2),
    );
    final rejection = approveNextSpeculosReview(
      fixture.signingApiUrl,
      reject: true,
    );
    await _pumpUntil(
      tester,
      () => tester.any(
        _ledgerSigningText(
          ledgerDefersOutputRefusal(_expectedAppVersion)
              ? 'The transaction was declined or your Ledger could not verify it. Check the message on your Ledger before trying again.'
              : 'Signing was declined on Ledger. Try again when you’re ready.',
        ),
      ),
      description: 'Ledger device rejection',
      timeout: const Duration(seconds: 30),
    );
    expect(await rejection, isTrue);
    if (ledgerDefersOutputRefusal(_expectedAppVersion)) {
      // Newer Deny is ambiguous, so the neutral failure surface replaces the
      // user-declined procedure. Retry must still reuse completed preparation.
      expect(find.byType(LedgerProcedure), findsNothing);
      expect(
        tester
            .widget<LedgerSigningModal>(find.byType(LedgerSigningModal))
            .phase,
        LedgerSigningModalPhase.failed,
      );
    } else {
      expect(
        tester
            .widget<LedgerProcedure>(find.byType(LedgerProcedure))
            .currentStep,
        1,
      );
    }
    expect(pcztCreations, 1);
    expect(operationService.checkpointCount, 0);
    expect(lightwalletd.sendTransactionCount, 0);
    await tester.tap(find.text('Try again'));
    await tester.pump();
    // USB readiness can temporarily replace the procedure during retry.
    // Keep checking the prepared transaction while waiting for device review.
    await _pumpUntil(
      tester,
      () {
        final modal = tester.widget<LedgerSigningModal>(
          find.byType(LedgerSigningModal),
        );
        expect(modal.resumingApproval, isTrue);
        expect(
          modal.phase,
          anyOf(
            LedgerSigningModalPhase.preparing,
            LedgerSigningModalPhase.awaitingDevice,
          ),
        );
        expect(pcztCreations, 1);
        expect(operationService.checkpointCount, 0);
        expect(operationService.broadcastCount, 0);
        expect(lightwalletd.sendTransactionCount, 0);
        final procedures = find.byType(LedgerProcedure);
        if (tester.any(procedures)) {
          expect(
            tester.widget<LedgerProcedure>(procedures).currentStep,
            1,
            reason: 'Retry must retain the completed preparation step.',
          );
        } else {
          final recovery = tester.widget<LedgerAccessRecoveryModal>(
            find.byType(LedgerAccessRecoveryModal),
          );
          expect(recovery.selectionRequest, isNotNull);
          expect(
            recovery.selectionRequest!.initialTransport,
            LedgerConnectionTransport.usb,
          );
        }
        return tester.any(_ledgerReviewPrompt());
      },
      description: 'Ledger retry approval prompt',
      timeout: const Duration(minutes: 2),
    );
    expect(
      tester.widget<LedgerProcedure>(find.byType(LedgerProcedure)).currentStep,
      1,
      reason: 'Retry must retain the completed preparation step.',
    );
    final signingApproval = approveNextSpeculosReview(fixture.signingApiUrl);
    await _pumpUntil(
      tester,
      () => tester.any(find.byKey(const ValueKey('send_status_completed'))),
      description: 'Ledger Send status completion',
      timeout: const Duration(minutes: 2),
    );
    expect(await signingApproval, isTrue);
    expect(find.text('Sent successfully'), findsOneWidget);
    expect(pcztCreations, 1, reason: 'Rejection must reuse the original PCZT.');
    expect(operationService.checkpointCount, 1);
    expect(operationService.broadcastCount, 1);
    expect(
      operationService.lastOperationId,
      'send:${fixture.accountUuid}:ledger-speculos-send',
    );
    expect(lightwalletd.sendTransactionCount, 1);
    expect(lightwalletd.lastRawTransaction, isNotEmpty);
    expect(await operationService.list(), isEmpty);
  }, timeout: const Timeout(Duration(minutes: 4)));

  testWidgets(
    'sends to TEX with two Ledger approvals through Speculos',
    _runLedgerTexSendScenario,
    timeout: const Timeout(Duration(minutes: 4)),
  );

  testWidgets(
    'shields transparent balance with Ledger through Speculos',
    _runLedgerShieldScenario,
    timeout: const Timeout(Duration(minutes: 4)),
  );

  testWidgets(
    'pays with Ledger through Speculos',
    (tester) => _runLedgerSwapScenario(tester, _LedgerSwapScenario.pay),
    timeout: const Timeout(Duration(minutes: 4)),
  );

  testWidgets(
    'swaps with Ledger through Speculos',
    (tester) => _runLedgerSwapScenario(tester, _LedgerSwapScenario.swap),
    timeout: const Timeout(Duration(minutes: 4)),
  );

  testWidgets(
    'creates four gift cards with Ledger through Speculos',
    _runLedgerGiftCardScenario,
    timeout: const Timeout(Duration(minutes: 6)),
  );

  testWidgets(
    'signs sequential voting bundles with Ledger through Speculos',
    _runLedgerVotingSigningScenario,
    timeout: const Timeout(Duration(minutes: 4)),
  );

  testWidgets(
    'signs Orchard to Ironwood crossing through Speculos',
    _runPostIronwoodOrchardSigningScenario,
    timeout: const Timeout(Duration(minutes: 4)),
  );

  testWidgets('signs sequential Ledger operations in one app lifecycle', (
    tester,
  ) async {
    final fixture = _Fixture.load();
    final sandboxDirectory = await Directory.systemTemp.createTemp(
      'vizor-ledger-sequential-speculos-e2e.',
    );
    final dbPath = '${sandboxDirectory.path}/wallet.db';
    await File(
      dbPath,
    ).writeAsBytes(gzip.decode(fixture.dbGzipBytes), flush: true);
    final container = ProviderContainer(
      overrides: [
        appBootstrapProvider.overrideWithValue(
          _ledgerBootstrap(
            fixture,
            'http://127.0.0.1:1',
            initialLocation: '/home',
          ),
        ),
        ledgerTargetPlatformProvider.overrideWithValue(defaultTargetPlatform),
        ledgerWalletDbPathProvider.overrideWithValue(() async => dbPath),
      ],
    );
    addTearDown(container.dispose);
    await container.read(accountProvider.future);

    Future<void> signRound() async {
      final approval = approveNextSpeculosReview(fixture.signingApiUrl);
      final signed = container.read(ledgerPcztSignerProvider)(
        fixture.accountUuid,
        fixture.pcztBytes,
      );
      await _chooseUsbForHeadlessSigning(container);
      expect(await approval, isTrue);
      expect(await signed, isNotEmpty);
    }

    await signRound();
    await signRound();
  }, timeout: const Timeout(Duration(minutes: 4)));
}

Future<void> _runLedgerGiftCardScenario(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(1280, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final fixture = _Fixture.load();
  const dbBase64 = String.fromEnvironment(
    'VIZOR_LEDGER_E2E_GIFT_DB_GZIP_BASE64',
  );
  const accountUuid = String.fromEnvironment(
    'VIZOR_LEDGER_E2E_GIFT_ACCOUNT_UUID',
  );
  expect(dbBase64, isNotEmpty);
  expect(accountUuid, isNotEmpty);
  final sandbox = await Directory.systemTemp.createTemp(
    'vizor-ledger-gift-e2e.',
  );
  final dbPath = '${sandbox.path}/wallet.db';
  await File(
    dbPath,
  ).writeAsBytes(gzip.decode(base64Decode(dbBase64)), flush: true);
  WalletPathReadBlocker().complete(sandbox.path);
  FlutterSecureStorage.setMockInitialValues({kWalletDbNameKey: 'wallet.db'});
  AppSecureStore.instance.setSessionPassword('LedgerE2e1!');
  addTearDown(() {
    AppSecureStore.instance.clearSessionPassword();
    FlutterSecureStorage.setMockInitialValues({});
  });
  final status = await rust_sync.getSyncStatus(dbPath: dbPath, network: 'main');
  final balance = await rust_sync.getBalance(
    dbPath: dbPath,
    network: 'main',
    accountUuid: accountUuid,
  );
  expect(balance.spendable, BigInt.from(5000000));
  final lightwalletd = _AcceptingLightwalletd(
    chainHeight: status.chainTipHeight.toInt(),
  );
  await lightwalletd.start();
  addTearDown(lightwalletd.stop);
  final operations = _TrackingLedgerSignedOperationService(
    RustLedgerSignedOperationService(
      network: 'main',
      lightwalletdUrl: lightwalletd.url,
      loadWalletDbPath: () async => dbPath,
    ),
  );
  final router = GoRouter(
    initialLocation: '/gift-cards',
    routes: [
      GoRoute(
        path: '/gift-cards',
        builder: (_, _) => const PaymentLinksScreen(),
      ),
    ],
  );
  late _TrackingGiftCardHardwareSigningService hardware;
  addTearDown(router.dispose);
  // Stop screen timers and dispose its providers before restoring wallet paths.
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appBootstrapProvider.overrideWithValue(
          _ledgerBootstrap(
            fixture,
            lightwalletd.url,
            initialLocation: '/gift-cards',
            accountUuid: accountUuid,
          ),
        ),
        syncProvider.overrideWith(
          () => _GiftCardSyncNotifier(
            accountUuid,
            balance,
            status.chainTipHeight,
          ),
        ),
        networkPrivacyProvider.overrideWith(_DirectNetworkPrivacyNotifier.new),
        zecMarketDataSourceProvider.overrideWithValue(
          const _EmptyMarketDataSource(),
        ),
        zecMarketDataCacheProvider.overrideWithValue(_MemoryMarketDataCache()),
        ledgerTargetPlatformProvider.overrideWithValue(defaultTargetPlatform),
        ledgerWalletDbPathProvider.overrideWithValue(() async => dbPath),
        ledgerSignedOperationServiceProvider.overrideWithValue(operations),
        paymentLinkHardwareSigningServiceProvider.overrideWith((ref) {
          hardware = _TrackingGiftCardHardwareSigningService(
            ref,
            ref.read(paymentLinkServiceProvider),
            ref.read(paymentLinkRecoveryStoreProvider),
          );
          return hardware;
        }),
      ],
      child: MaterialApp.router(
        localizationsDelegates: appLocalizationsDelegates,
        routerConfig: router,
        builder: (_, child) =>
            AppTheme(data: AppThemeData.light, child: child!),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final container = ProviderScope.containerOf(
    tester.element(find.byType(PaymentLinksScreen)),
  );
  final service = container.read(paymentLinkServiceProvider);
  final recovery = container.read(paymentLinkRecoveryStoreProvider);
  final amount = BigInt.from(100000);

  // Both the Dart service and the real Rust proposal reject the fifth card
  // before opening device review or saving any recovery secrets.
  await expectLater(
    service.prepareBatch(
      count: 5,
      amountZatoshi: amount,
      sourceAccountUuid: accountUuid,
      presentation: const PaymentLinkPresentation(artworkId: 'vizor'),
    ),
    throwsArgumentError,
  );
  final overLimitAddresses = <String>[];
  for (var index = 0; index < 5; index++) {
    final card = await rust_wallet.generateSoftwareAccount(network: 'main');
    overLimitAddresses.add(card.unifiedAddress);
  }
  await expectLater(
    rust_sync.proposePaymentLinkBatch(
      dbPath: dbPath,
      network: 'main',
      accountUuid: accountUuid,
      sendFlowId: 'ledger-speculos-gift-over-limit',
      addresses: overLimitAddresses,
      amountZatoshi: paymentLinkFundingAmountZatoshi(amount),
    ),
    throwsA(
      predicate((Object error) => error.toString().contains('maximum 4')),
    ),
  );
  expect(await recovery.load(), isEmpty);
  expect(await operations.list(), isEmpty);
  expect(lightwalletd.sendTransactionCount, 0);

  expect(find.text('Up to 4 with Ledger'), findsOneWidget);
  await tester.tap(
    find.byKey(const ValueKey('payment_link_create_batch_button')),
  );
  await tester.pumpAndSettle();
  final countField = find.byKey(const ValueKey('payment_link_bulk_count'));
  await tester.enterText(countField, '5');
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await tester.pumpAndSettle();
  expect(tester.widget<TextField>(countField).controller!.text, '4');
  await tester.tap(find.byKey(const ValueKey('payment_link_bulk_increase')));
  await tester.pumpAndSettle();
  expect(tester.widget<TextField>(countField).controller!.text, '4');
  await tester.enterText(
    find.byKey(const ValueKey('payment_link_bulk_amount')),
    '0.001',
  );
  await _pumpUntil(
    tester,
    () {
      final review = find.widgetWithText(AppButton, 'Review 4 cards');
      return tester.any(review) &&
          tester.widget<AppButton>(review).onPressed != null;
    },
    description: 'four-card Gift Card quote',
    timeout: const Duration(minutes: 2),
  );
  final drafts = await recovery.load();
  expect(drafts, hasLength(4));
  expect(drafts.map((record) => record.link.address).toSet(), hasLength(4));
  expect(
    drafts.every((record) => record.state == PaymentLinkRecoveryState.draft),
    isTrue,
  );
  await tester.tap(find.text('Review 4 cards'));
  await tester.pumpAndSettle();
  await tester.pump(const Duration(milliseconds: 500));
  final rejection = approveNextSpeculosReview(
    fixture.signingApiUrl,
    reject: true,
  );
  await tester.tap(find.text('Create 4 cards'));
  await tester.pump();
  await _pumpUntil(
    tester,
    () => tester.any(find.text('Try again')),
    description: 'real shielded Gift Card request refused on Ledger',
    timeout: const Duration(minutes: 3),
  );
  expect(await rejection, isTrue);
  expect(hardware.draftCount, 1);
  expect(hardware.proofCount, 1);
  expect(hardware.proofCompletedCount, 1);
  expect(operations.checkpointCount, 0);
  expect(lightwalletd.sendTransactionCount, 0);
  final approval = approveNextSpeculosReview(
    fixture.signingApiUrl,
    expectedUnifiedAddresses: ledgerSupportsUserAddress(_expectedAppVersion)
        ? drafts.map((record) => record.link.address).toList()
        : const [],
    allowAddressWarning: !ledgerSupportsUserAddress(_expectedAppVersion),
  );
  await tester.tap(find.text('Try again'));
  await tester.pump();
  await _pumpUntil(
    tester,
    () => tester.any(find.text('Save all links as CSV')),
    description: 'four funded Gift Cards saved after Ledger approval',
    timeout: const Duration(minutes: 3),
  );
  expect(await approval, isTrue);
  expect(
    hardware.draftCount,
    1,
    reason: 'Retry must reuse the SDK-created PCZT.',
  );
  expect(
    hardware.proofCount,
    1,
    reason: 'Retry must reuse the completed real proof.',
  );
  expect(hardware.proofCompletedCount, 1);
  final funded = await recovery.load();
  expect(funded, hasLength(4));
  expect(
    funded.map((record) => record.link.address).toSet(),
    drafts.map((record) => record.link.address).toSet(),
  );
  expect(
    funded.every((record) => record.state == PaymentLinkRecoveryState.funded),
    isTrue,
  );
  expect(
    funded.every(
      (record) => record.batchCount == 4 && record.link.amountZatoshi == amount,
    ),
    isTrue,
  );
  expect(funded.map((record) => record.batchIndex).toSet(), {1, 2, 3, 4});
  expect(funded.map((record) => record.batchId).toSet(), hasLength(1));
  expect(funded.map((record) => record.fundingTxids).toSet(), hasLength(1));
  expect(funded.first.fundingTxids, isNotEmpty);
  expect(operations.checkpointCount, 1);
  expect(operations.broadcastCount, 1);
  expect(operations.acknowledgeCount, 1);
  expect(lightwalletd.sendTransactionCount, 1);
  expect(lightwalletd.lastRawTransaction, isNotEmpty);
  expect(await operations.list(), isEmpty);
}

Future<void> _runPostIronwoodOrchardSigningScenario(WidgetTester tester) async {
  final fixture = _Fixture.load();
  final sandboxDirectory = await Directory.systemTemp.createTemp(
    'vizor-ledger-orchard-v6-speculos-e2e.',
  );
  addTearDown(() => sandboxDirectory.delete(recursive: true));
  final dbPath = '${sandboxDirectory.path}/wallet.db';
  await File(
    dbPath,
  ).writeAsBytes(gzip.decode(fixture.dbGzipBytes), flush: true);
  final container = ProviderContainer(
    overrides: [
      appBootstrapProvider.overrideWithValue(
        _ledgerBootstrap(
          fixture,
          'http://127.0.0.1:1',
          initialLocation: '/home',
        ),
      ),
      ledgerTargetPlatformProvider.overrideWithValue(defaultTargetPlatform),
      ledgerWalletDbPathProvider.overrideWithValue(() async => dbPath),
    ],
  );
  addTearDown(container.dispose);
  await container.read(accountProvider.future);

  final unsigned = fixture.orchardToIronwoodV6Pczt;
  final approval = approveNextSpeculosReview(fixture.signingApiUrl);
  final signed = container.read(ledgerPcztSignerProvider)(
    fixture.accountUuid,
    unsigned,
  );
  await _chooseUsbForHeadlessSigning(container);
  expect(await approval, isTrue);
  final signedBytes = await signed;
  expect(signedBytes, isNotEmpty);
  expect(signedBytes, isNot(equals(unsigned)));

  await _migrateOrchardImmediately(fixture);
}

/// Immediate migration of a scanned Orchard note: the app builds the PCZT,
/// Speculos signs it with the compact signer, and the transaction is sent.
Future<void> _migrateOrchardImmediately(_Fixture fixture) async {
  const dbBase64 = String.fromEnvironment(
    'VIZOR_LEDGER_E2E_MIGRATION_DB_GZIP_BASE64',
  );
  const accountUuid = String.fromEnvironment(
    'VIZOR_LEDGER_E2E_MIGRATION_ACCOUNT_UUID',
  );
  expect(dbBase64, isNotEmpty);
  expect(accountUuid, isNotEmpty);
  final sandbox = await Directory.systemTemp.createTemp(
    'vizor-ledger-immediate-e2e.',
  );
  addTearDown(() => sandbox.delete(recursive: true));
  final dbPath = '${sandbox.path}/wallet.db';
  await File(
    dbPath,
  ).writeAsBytes(gzip.decode(base64Decode(dbBase64)), flush: true);
  WalletPathReadBlocker().complete(sandbox.path);
  FlutterSecureStorage.setMockInitialValues({kWalletDbNameKey: 'wallet.db'});
  addTearDown(() => FlutterSecureStorage.setMockInitialValues({}));
  final status = await rust_sync.getSyncStatus(dbPath: dbPath, network: 'main');
  final lightwalletd = _AcceptingLightwalletd(
    chainHeight: status.chainTipHeight.toInt(),
  );
  await lightwalletd.start();
  addTearDown(lightwalletd.stop);
  final container = ProviderContainer(
    overrides: [
      appBootstrapProvider.overrideWithValue(
        _ledgerBootstrap(
          fixture,
          lightwalletd.url,
          initialLocation: '/home',
          accountUuid: accountUuid,
        ),
      ),
      networkPrivacyProvider.overrideWith(_DirectNetworkPrivacyNotifier.new),
      ledgerTargetPlatformProvider.overrideWithValue(defaultTargetPlatform),
      ledgerWalletDbPathProvider.overrideWithValue(() async => dbPath),
    ],
  );
  addTearDown(container.dispose);
  await container.read(accountProvider.future);

  final plan = await container
      .read(poolMigrationServiceProvider)
      .readPlan(accountUuid, PoolCrossing.orchardToIronwood);
  final batch = plan.batches.single;
  const sendFlowId = 'ledger-speculos-migration';
  final proposal = await rust_pool.proposePoolMigrationBatch(
    dbPath: dbPath,
    network: 'main',
    accountUuid: accountUuid,
    crossing: plan.crossing.id,
    sendFlowId: sendFlowId,
    approvedInputZatoshi: batch.inputZatoshi,
    approvedFeeZatoshi: batch.feeZatoshi,
  );
  expect(proposal.needsSaplingParams, isFalse);
  final pczt = await rust_sync.createPcztFromProposal(
    dbPath: dbPath,
    lightwalletdUrl: lightwalletd.url,
    network: 'main',
    proposalId: proposal.proposalId,
    sendFlowId: sendFlowId,
  );
  final approval = approveNextSpeculosReview(fixture.signingApiUrl);
  final signing = container.read(ledgerPcztSignerProvider)(
    accountUuid,
    await rust_sync.redactPcztForSigner(pcztBytes: pczt),
  );
  await _chooseUsbForHeadlessSigning(container);
  expect(await approval, isTrue);
  final operations = container.read(ledgerSignedOperationServiceProvider);
  const operationId = 'send:$accountUuid:$sendFlowId';
  await operations.checkpoint(
    operationId: operationId,
    accountUuid: accountUuid,
    kind: LedgerSignedOperationKind.send,
    pcztWithProofsBytes: await rust_sync.addProofsToPczt(pcztBytes: pczt),
    pcztWithSignaturesBytes: await signing,
  );
  final result = await operations.broadcast(operationId: operationId);
  expect(result.status, 'broadcasted', reason: result.message);
  expect(lightwalletd.sendTransactionCount, 1);
}

Future<void> _runLedgerVotingSigningScenario(WidgetTester tester) async {
  final fixture = _Fixture.load();
  final sandboxDirectory = await Directory.systemTemp.createTemp(
    'vizor-ledger-voting-speculos-e2e.',
  );
  addTearDown(() => sandboxDirectory.delete(recursive: true));
  final dbPath = '${sandboxDirectory.path}/wallet.db';
  await File(
    dbPath,
  ).writeAsBytes(gzip.decode(fixture.dbGzipBytes), flush: true);
  final container = ProviderContainer(
    overrides: [
      appBootstrapProvider.overrideWithValue(
        _ledgerBootstrap(
          fixture,
          'http://127.0.0.1:1',
          initialLocation: '/home',
        ),
      ),
      ledgerTargetPlatformProvider.overrideWithValue(defaultTargetPlatform),
      ledgerWalletDbPathProvider.overrideWithValue(() async => dbPath),
    ],
  );
  addTearDown(container.dispose);
  await container.read(accountProvider.future);

  final signaturesByBundle = <int, LedgerVotingSignature>{};
  for (var bundleIndex = 0; bundleIndex < 2; bundleIndex++) {
    // Already redacted by the SDK hardware signing-request path.
    final pczt = fixture.votingBundlePczts[bundleIndex];
    expect(pczt, isNotEmpty);
    expect(fixture.votingActionIndexes[bundleIndex], isNonNegative);
    final approval = approveNextSpeculosReview(fixture.signingApiUrl);
    final signatures = container.read(ledgerVotingPcztSignerProvider)(
      fixture.accountUuid,
      pczt,
    );
    await _chooseUsbForHeadlessSigning(container);
    expect(await approval, isTrue);
    signaturesByBundle[bundleIndex] = requireMatchingLedgerVotingSignature(
      signatures: await signatures,
      actionIndex: fixture.votingActionIndexes[bundleIndex],
    );
  }

  expect(signaturesByBundle.keys, [0, 1]);
  expect(signaturesByBundle[0]!.pool, 1);
  expect(signaturesByBundle[1]!.pool, 1);
  expect(
    signaturesByBundle[0]!.signature,
    isNot(equals(signaturesByBundle[1]!.signature)),
  );
}

final _desktopOnboardingRoutesProvider = Provider(appDesktopOnboardingRoutes);

class _LedgerFirstAccountOnboardingHarness extends ConsumerStatefulWidget {
  const _LedgerFirstAccountOnboardingHarness();

  @override
  ConsumerState<_LedgerFirstAccountOnboardingHarness> createState() =>
      _LedgerFirstAccountOnboardingHarnessState();
}

class _LedgerFirstAccountOnboardingHarnessState
    extends ConsumerState<_LedgerFirstAccountOnboardingHarness> {
  late final GoRouter _router;

  @override
  void initState() {
    super.initState();
    _router = GoRouter(
      initialLocation: '/welcome',
      routes: [
        ...ref.read(_desktopOnboardingRoutesProvider),
        GoRoute(
          path: '/home',
          builder: (_, _) =>
              const SizedBox(key: ValueKey('ledger_first_account_home')),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: _router,
      builder: (_, child) => AppTheme(data: AppThemeData.light, child: child!),
    );
  }
}

class _LedgerFirstAccountSecurityNotifier extends AppSecurityNotifier {
  String? preparedPassword;
  var commitCount = 0;
  var rollbackCount = 0;

  @override
  AppSecurityState build() =>
      const AppSecurityState(isPasswordConfigured: false, isUnlocked: false);

  @override
  Future<void> preparePasswordSetup(String password) async {
    preparedPassword = password;
  }

  @override
  void commitPasswordSetup() {
    commitCount++;
    state = const AppSecurityState(
      isPasswordConfigured: true,
      isUnlocked: true,
    );
  }

  @override
  Future<void> rollbackPasswordSetup() async {
    rollbackCount++;
  }
}

class _RecordingLedgerFirstAccountImport {
  _RecordingLedgerFirstAccountImport(this.dbPath);

  final String dbPath;
  LedgerDeviceAccount? account;
  String? name;
  int? birthdayHeight;

  Future<void> call({
    required String name,
    required LedgerDeviceAccount account,
    required int birthdayHeight,
    required String profilePictureId,
  }) async {
    await rust_wallet.importHardwareAccount(
      dbPath: dbPath,
      network: 'main',
      name: name,
      ufvkString: account.ufvk,
      seedFingerprint: account.seedFingerprint,
      zip32Index: account.accountIndex,
      birthdayHeight: BigInt.from(birthdayHeight),
      hardwareSignerKind: HardwareSignerKind.ledger.name,
    );
    this.account = account;
    this.name = name;
    this.birthdayHeight = birthdayHeight;
  }
}

class _LedgerOnboardingRpcFailoverNotifier extends RpcEndpointFailoverNotifier {
  @override
  RpcEndpointFailoverState build() {
    final endpoint = defaultRpcEndpointConfig('main');
    return RpcEndpointFailoverState(
      primary: endpoint,
      current: endpoint,
      fallbackCandidates: const [],
    );
  }

  @override
  Future<T> runWithEndpointFallback<T>({
    required String operation,
    required Future<T> Function(RpcEndpointConfig endpoint) action,
    bool allowFallback = true,
    bool Function(Object error) shouldFallback =
        shouldFallbackFromLightwalletdError,
  }) async {
    if (operation == 'import birthday metadata') {
      return ImportBirthdayMetadata(
            saplingActivationHeight: 419200,
            saplingActivationDate: DateTime(2016, 10, 28),
            tipHeight: 3336000,
            tipDate: DateTime(2026, 5, 11),
          )
          as T;
    }
    return action(state.current);
  }
}

enum _LedgerSwapScenario { pay, swap }

extension on _LedgerSwapScenario {
  bool get isPay => this == _LedgerSwapScenario.pay;

  String get label => isPay ? 'pay' : 'swap';

  String get intentId => 'ledger-$label-intent';

  LedgerSignedOperationKind get operationKind => isPay
      ? LedgerSignedOperationKind.payDeposit
      : LedgerSignedOperationKind.swapDeposit;
}

Future<void> _runLedgerShieldScenario(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(1280, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));

  final fixture = _Fixture.load();
  final sandboxDirectory = await Directory.systemTemp.createTemp(
    'vizor-ledger-shield-speculos-e2e.',
  );
  addTearDown(() => sandboxDirectory.delete(recursive: true));
  final dbPath = '${sandboxDirectory.path}/wallet.db';
  await File(
    dbPath,
  ).writeAsBytes(gzip.decode(fixture.dbGzipBytes), flush: true);
  final lightwalletd = _AcceptingLightwalletd();
  await lightwalletd.start();
  addTearDown(lightwalletd.stop);
  final operationService = _TrackingLedgerSignedOperationService(
    RustLedgerSignedOperationService(
      network: 'main',
      lightwalletdUrl: lightwalletd.url,
      loadWalletDbPath: () async => dbPath,
    ),
  );
  final router = GoRouter(
    initialLocation: '/shield',
    routes: [
      GoRoute(
        path: '/shield',
        builder: (context, _) => LedgerShieldSigningOverlay(
          onCancel: () => context.go('/home'),
          onComplete: () => context.go('/complete'),
        ),
      ),
      GoRoute(
        path: '/complete',
        builder: (_, _) =>
            const SizedBox(key: ValueKey('ledger_shield_complete')),
      ),
      GoRoute(path: '/home', builder: (_, _) => const SizedBox()),
    ],
  );
  addTearDown(router.dispose);
  final approval = approveNextSpeculosReview(fixture.signingApiUrl);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appBootstrapProvider.overrideWithValue(
          _ledgerBootstrap(
            fixture,
            lightwalletd.url,
            initialLocation: '/shield',
          ),
        ),
        networkPrivacyProvider.overrideWith(_DirectNetworkPrivacyNotifier.new),
        syncProvider.overrideWith(() => _FakeSyncNotifier(fixture.accountUuid)),
        ledgerTargetPlatformProvider.overrideWithValue(defaultTargetPlatform),
        ledgerWalletDbPathProvider.overrideWithValue(() async => dbPath),
        ledgerOperationCancellerProvider.overrideWithValue(() async {}),
        ledgerSignedOperationServiceProvider.overrideWithValue(
          operationService,
        ),
      ],
      child: MaterialApp.router(
        localizationsDelegates: appLocalizationsDelegates,
        routerConfig: router,
        builder: (_, child) =>
            AppTheme(data: AppThemeData.light, child: child!),
      ),
    ),
  );
  await _pumpUntil(
    tester,
    () => tester.any(_ledgerReviewPrompt()),
    description: 'Ledger shield approval prompt',
    timeout: const Duration(minutes: 2),
  );
  expect(
    find.byKey(const ValueKey('ledger_shield_signing_overlay_surface')),
    findsOneWidget,
  );
  expect(await approval, isTrue);
  await _pumpUntil(
    tester,
    () => tester.any(find.byKey(const ValueKey('ledger_shield_complete'))),
    description: 'Ledger shield completion',
    timeout: const Duration(minutes: 2),
  );

  expect(operationService.callOrder, ['checkpoint', 'broadcast']);
  expect(operationService.checkpointCount, 1);
  expect(operationService.broadcastCount, 1);
  expect(
    operationService.lastOperationId,
    startsWith('shield:${fixture.accountUuid}:'),
  );
  expect(lightwalletd.sendTransactionCount, 1);
  expect(lightwalletd.lastRawTransaction, isNotEmpty);
  expect(await operationService.list(), isEmpty);
}

Future<void> _runLedgerTexSendScenario(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(1280, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));

  final fixture = _Fixture.load();
  final sandboxDirectory = await Directory.systemTemp.createTemp(
    'vizor-ledger-tex-speculos-e2e.',
  );
  final dbPath = '${sandboxDirectory.path}/wallet.db';
  await File(
    dbPath,
  ).writeAsBytes(gzip.decode(fixture.dbGzipBytes), flush: true);
  final lightwalletd = _AcceptingLightwalletd();
  await lightwalletd.start();
  addTearDown(lightwalletd.stop);

  final reviewArgs = SendReviewArgs(
    proposalId: BigInt.two,
    sendFlowId: 'ledger-speculos-tex-send',
    proposalAccountUuid: fixture.accountUuid,
    address: fixture.texAddress,
    addressType: 'tex',
    amountZatoshi: BigInt.from(980000),
    feeZatoshi: BigInt.from(20000),
    needsSaplingParams: false,
  );
  final operationService = _TrackingLedgerSignedOperationService(
    RustLedgerSignedOperationService(
      network: 'main',
      lightwalletdUrl: lightwalletd.url,
      loadWalletDbPath: () async => dbPath,
    ),
  );
  final router = GoRouter(
    initialLocation: '/send/review?flow=${reviewArgs.sendFlowId}',
    initialExtra: reviewArgs,
    routes: [
      GoRoute(path: '/send', builder: (_, _) => const SizedBox()),
      GoRoute(path: '/home', builder: (_, _) => const SizedBox()),
      GoRoute(
        path: '/send/review',
        builder: (_, state) =>
            SendReviewScreen(args: state.extra! as SendReviewArgs),
      ),
      GoRoute(
        path: '/send/status',
        builder: (_, state) {
          final payload = state.extra! as LedgerBroadcastArgs;
          return SendStatusScreen(args: payload.reviewArgs, ledger: payload);
        },
      ),
    ],
  );
  addTearDown(router.dispose);

  await tester.pumpWidget(
    ProviderScope(
      key: const ValueKey('ledger_speculos_tex_send_scope'),
      overrides: [
        appBootstrapProvider.overrideWithValue(
          _ledgerBootstrap(
            fixture,
            lightwalletd.url,
            initialLocation: '/send/review',
          ),
        ),
        syncProvider.overrideWith(() => _FakeSyncNotifier(fixture.accountUuid)),
        addressBookRepositoryProvider.overrideWithValue(
          _EmptyAddressBookRepository(),
        ),
        zecMarketDataSourceProvider.overrideWithValue(
          const _EmptyMarketDataSource(),
        ),
        zecMarketDataCacheProvider.overrideWithValue(_MemoryMarketDataCache()),
        ledgerTargetPlatformProvider.overrideWithValue(defaultTargetPlatform),
        ledgerWalletDbPathProvider.overrideWithValue(() async => dbPath),
        ledgerSendTexPcztsCreatorProvider.overrideWithValue(({
          required dbPath,
          required lightwalletdUrl,
          required network,
          required proposalId,
          required sendFlowId,
        }) async {
          expect(lightwalletdUrl, lightwalletd.url);
          expect(network, 'main');
          expect(proposalId, reviewArgs.proposalId);
          expect(sendFlowId, reviewArgs.sendFlowId);
          return rust_sync.TexPcztPairResult(
            pczts: [
              Uint8List.fromList(fixture.texStep1PcztBytes),
              Uint8List.fromList(fixture.texStep2PcztBytes),
            ],
            signerPczts: const [],
          );
        }),
        ledgerSignedOperationServiceProvider.overrideWithValue(
          operationService,
        ),
      ],
      child: MaterialApp.router(
        localizationsDelegates: appLocalizationsDelegates,
        routerConfig: router,
        builder: (_, child) =>
            AppTheme(data: AppThemeData.light, child: child!),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(find.text('Review send'), findsOneWidget);
  expect(find.text('TEX'), findsOneWidget);

  final firstApproval = approveNextSpeculosReview(fixture.signingApiUrl);
  await tester.tap(find.byKey(const ValueKey('send_confirm_button')));
  await _pumpUntil(
    tester,
    () => tester.any(_ledgerSigningText('Transaction 1 of 2')),
    description: 'Ledger TEX first approval prompt',
    timeout: const Duration(minutes: 2),
  );
  expect(await firstApproval, isTrue);

  final secondApproval = approveNextSpeculosReview(fixture.signingApiUrl);
  await _pumpUntil(
    tester,
    () => tester.any(_ledgerSigningText('Transaction 2 of 2')),
    description: 'Ledger TEX second approval prompt',
    timeout: const Duration(minutes: 2),
  );
  await _pumpUntil(
    tester,
    () => tester.any(find.byKey(const ValueKey('send_status_completed'))),
    description: 'Ledger TEX Send status completion',
    timeout: const Duration(minutes: 2),
  );
  expect(await secondApproval, isTrue);
  expect(find.text('Sent successfully'), findsOneWidget);
  expect(operationService.checkpointCount, 1);
  expect(operationService.batchCheckpointCount, 1);
  expect(operationService.broadcastCount, 1);
  expect(lightwalletd.sendTransactionCount, 2);
  expect(await operationService.list(), isEmpty);
}

Future<void> _runLedgerSwapScenario(
  WidgetTester tester,
  _LedgerSwapScenario scenario,
) async {
  await tester.binding.setSurfaceSize(const Size(1512, 982));
  addTearDown(() => tester.binding.setSurfaceSize(null));

  final fixture = _Fixture.load();
  final sandboxDirectory = await Directory.systemTemp.createTemp(
    'vizor-ledger-${scenario.label}-speculos-e2e.',
  );
  final dbPath = '${sandboxDirectory.path}/wallet.db';
  await File(
    dbPath,
  ).writeAsBytes(gzip.decode(fixture.dbGzipBytes), flush: true);

  final lightwalletd = _AcceptingLightwalletd();
  await lightwalletd.start();
  addTearDown(lightwalletd.stop);
  final swapProvider = _DeterministicSwapProvider(
    scenario: scenario,
    depositAddress: fixture.transparentAddress,
  );
  final operationService = _TrackingLedgerSignedOperationService(
    RustLedgerSignedOperationService(
      network: 'main',
      lightwalletdUrl: lightwalletd.url,
      loadWalletDbPath: () async => dbPath,
    ),
  );
  final hardwareSigningService = _SpeculosSwapHardwareSigningService(
    pcztBytes: fixture.pcztBytes,
  );
  final persistenceStore = _MemorySwapPersistenceStore();
  final router = _ledgerSwapRouter(scenario);
  addTearDown(router.dispose);

  await tester.pumpWidget(
    _ledgerSwapHarness(
      fixture: fixture,
      lightwalletdUrl: lightwalletd.url,
      dbPath: dbPath,
      router: router,
      swapProvider: swapProvider,
      operationService: operationService,
      hardwareSigningService: hardwareSigningService,
      persistenceStore: persistenceStore,
      initialLocation: scenario.isPay ? '/pay' : '/swap',
    ),
  );
  await tester.pumpAndSettle();

  late final Finder startButton;
  if (scenario.isPay) {
    final amountInput = find.byKey(const ValueKey('pay_amount_input'));
    await _pumpUntil(
      tester,
      () => tester.any(amountInput),
      description: 'Pay amount input',
      timeout: const Duration(seconds: 30),
    );
    await tester.enterText(amountInput, '0.693');
    await tester.pumpAndSettle();
    final continueButton = find.byKey(
      const ValueKey('pay_amount_continue_button'),
    );
    await _pumpUntil(
      tester,
      () => tester.widget<AppButton>(continueButton).onPressed != null,
      description: 'Pay amount Continue enabled',
      timeout: const Duration(seconds: 30),
    );
    expect(tester.widget<TextField>(amountInput).controller!.text, '0.693');
    await tester.tap(continueButton);
    final recipientInput = find.byKey(
      const ValueKey('pay_recipient_search_field'),
    );
    await _pumpUntil(
      tester,
      () => tester.any(recipientInput),
      description: 'Pay recipient input',
      timeout: const Duration(seconds: 30),
    );
    await tester.enterText(recipientInput, _externalRecipient);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pay_select_recipient_button')));
    await _pumpUntil(
      tester,
      () => tester.any(find.byKey(const ValueKey('pay_review_step'))),
      description: 'Pay review step',
      timeout: const Duration(seconds: 30),
    );
    startButton = find.byKey(const ValueKey('pay_confirm_button'));
  } else {
    final amountInput = find.byKey(const ValueKey('swap_amount_field'));
    await _pumpUntil(
      tester,
      () => tester.any(amountInput),
      description: 'Swap amount input',
      timeout: const Duration(seconds: 30),
    );
    await tester.enterText(amountInput, '0.0099');
    await _enterSwapDestination(tester, _externalRecipient);
    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await _pumpUntil(
      tester,
      () => tester.any(find.byKey(const ValueKey('swap_start_button'))),
      description: 'Swap review start button',
      timeout: const Duration(seconds: 30),
    );
    startButton = find.byKey(const ValueKey('swap_start_button'));
  }

  await tester.ensureVisible(startButton);
  await tester.pump();
  final signingApproval = approveNextSpeculosReview(fixture.signingApiUrl);
  await tester.tap(startButton);
  await tester.pump();
  await _pumpUntil(
    tester,
    () => tester.any(_ledgerReviewPrompt()),
    description: '${scenario.label} Ledger approval prompt',
    timeout: const Duration(minutes: 2),
  );
  expect(await signingApproval, isTrue);
  await _pumpUntil(
    tester,
    () => operationService.acknowledgeCount == 1,
    description: '${scenario.label} Ledger broadcast acknowledgement',
    timeout: const Duration(minutes: 2),
  );
  // The tracker counts the acknowledgement when it starts. The overlay closes
  // only after the Rust acknowledgement returns and the completion callback
  // rebuilds the panel, so wait for that rather than racing the next frame.
  await _pumpUntil(
    tester,
    () => !tester.any(
      find.byKey(const ValueKey('swap_ledger_signing_overlay_surface')),
    ),
    description: '${scenario.label} Ledger signing overlay dismissal',
    timeout: const Duration(seconds: 10),
  );

  final operationId =
      '${scenario.operationKind.wireName}:${fixture.accountUuid}:${scenario.intentId}';
  expect(operationService.checkpointCount, 1);
  expect(operationService.broadcastCount, 1);
  expect(operationService.acknowledgeCount, 1);
  expect(operationService.lastOperationId, operationId);
  expect(await operationService.list(), isEmpty);
  expect(hardwareSigningService.draftCount, 1);
  expect(hardwareSigningService.proofCount, 1);
  expect(hardwareSigningService.settleCount, 1);
  expect(hardwareSigningService.savedTxid, swapProvider.lastSubmittedTxHash);
  expect(swapProvider.startedIntentCount, 1);
  expect(swapProvider.submittedDepositCount, 1);
  expect(swapProvider.lastSubmittedTxHash, isNotEmpty);
  expect(lightwalletd.sendTransactionCount, 1);
  expect(lightwalletd.lastRawTransaction, isNotEmpty);

  final record = persistenceStore.recordFor(
    accountUuid: fixture.accountUuid,
    intentId: scenario.intentId,
  );
  expect(record, isNotNull);
  expect(record!.payMode, scenario.isPay);
  expect(record.depositTxHash, swapProvider.lastSubmittedTxHash);
  expect(record.status, SwapIntentStatus.depositObserved);
  expect(
    find.byKey(const ValueKey('swap_ledger_signing_overlay_surface')),
    findsNothing,
  );
  expect(
    find.byKey(const ValueKey('swap_activity_detail_page')),
    findsOneWidget,
  );
  expect(
    find.text(scenario.isPay ? 'Pay in progress...' : 'Swap in progress...'),
    findsWidgets,
  );
}

const _externalRecipient = '0x52908400098527886e0f7030069857d2e4169ee7';

Future<void> _enterSwapDestination(
  WidgetTester tester,
  String destination,
) async {
  var field = find.byKey(const ValueKey('swap_destination_field'));
  if (!tester.any(field)) {
    await tester.tap(find.byKey(const ValueKey('swap_address_summary')));
    await tester.pumpAndSettle();
    field = find.byKey(const ValueKey('swap_destination_field'));
  }
  await tester.enterText(field, destination);
  await tester.tap(find.byKey(const ValueKey('swap_address_update_button')));
  await tester.pumpAndSettle();
}

GoRouter _ledgerSwapRouter(_LedgerSwapScenario scenario) {
  return GoRouter(
    initialLocation: scenario.isPay ? '/pay' : '/swap',
    routes: [
      GoRoute(path: '/pay', builder: (_, _) => const PayScreen()),
      GoRoute(
        path: '/swap',
        builder: (_, _) => const SwapScreen(),
        routes: [
          GoRoute(path: 'review', builder: (_, _) => const SwapReviewScreen()),
        ],
      ),
      GoRoute(
        path: '/activity',
        builder: (_, _) => const SizedBox(),
        routes: [
          GoRoute(
            path: 'swap/:swapId',
            builder: (_, state) => SwapActivityDetailScreen(
              swapIntentId: state.pathParameters['swapId'] ?? '',
              returnTarget: SwapActivityReturnTarget.fromQueryValue(
                state.uri.queryParameters[swapActivityReturnQueryKey],
              ),
              autoSignZecDeposit:
                  state.uri.queryParameters[swapActivitySignQueryKey] ==
                  swapActivitySignZecDepositValue,
            ),
          ),
        ],
      ),
    ],
  );
}

Widget _ledgerSwapHarness({
  required _Fixture fixture,
  required String lightwalletdUrl,
  required String dbPath,
  required GoRouter router,
  required _DeterministicSwapProvider swapProvider,
  required _TrackingLedgerSignedOperationService operationService,
  required _SpeculosSwapHardwareSigningService hardwareSigningService,
  required _MemorySwapPersistenceStore persistenceStore,
  required String initialLocation,
}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(
        _ledgerBootstrap(
          fixture,
          lightwalletdUrl,
          initialLocation: initialLocation,
        ),
      ),
      networkPrivacyProvider.overrideWith(_DirectNetworkPrivacyNotifier.new),
      syncProvider.overrideWith(() => _FakeSyncNotifier(fixture.accountUuid)),
      addressBookRepositoryProvider.overrideWithValue(
        _EmptyAddressBookRepository(),
      ),
      zecMarketDataSourceProvider.overrideWithValue(
        const _EmptyMarketDataSource(),
      ),
      zecMarketDataCacheProvider.overrideWithValue(_MemoryMarketDataCache()),
      ledgerTargetPlatformProvider.overrideWithValue(defaultTargetPlatform),
      ledgerWalletDbPathProvider.overrideWithValue(() async => dbPath),
      ledgerOperationCancellerProvider.overrideWithValue(() async {}),
      ledgerSignedOperationServiceProvider.overrideWithValue(operationService),
      swapIntentProvider.overrideWithValue(swapProvider),
      swapDepositSenderProvider.overrideWithValue(_FixtureSwapDepositSender()),
      swapMaxAmountEstimatorProvider.overrideWithValue(
        const _FixtureSwapMaxAmountEstimator(),
      ),
      swapHardwareSigningServiceProvider.overrideWithValue(
        hardwareSigningService,
      ),
      swapActivityStoreProvider.overrideWithValue(persistenceStore),
      swapComposerPreferencesStoreProvider.overrideWithValue(persistenceStore),
      paySelectedAssetStoreProvider.overrideWithValue(persistenceStore),
      swapZecStagingAddressServiceProvider.overrideWithValue(
        SwapZecStagingAddressService(
          reserveFreshOrchardAddress: ({required accountUuid}) async =>
              'u1ledgerrefundaddress',
        ),
      ),
      payDepositTransactionLoaderProvider.overrideWithValue(
        ({required accountUuid, required walletTxid}) async => null,
      ),
      swapStatusPollIntervalProvider.overrideWithValue(
        const Duration(hours: 1),
      ),
      swapPriceRefreshIntervalProvider.overrideWithValue(
        const Duration(hours: 1),
      ),
      rpcEndpointFailoverChainNameGetterProvider.overrideWithValue(
        (_) async => 'inert-no-failover',
      ),
      rpcEndpointFailoverLatestBlockHeightGetterProvider.overrideWithValue(
        (_, _) async => BigInt.zero,
      ),
    ],
    child: MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: router,
      builder: (context, child) {
        final media = MediaQuery.maybeOf(context);
        final themed = AppTheme(data: AppThemeData.light, child: child!);
        if (media == null) return themed;
        return MediaQuery(
          data: media.copyWith(disableAnimations: true),
          child: themed,
        );
      },
    ),
  );
}

class _Fixture {
  const _Fixture({
    required this.ufvkApiUrl,
    required this.signingApiUrl,
    required this.ufvk,
    required this.seedFingerprint,
    required this.accountUuid,
    required this.accountIndex,
    required this.transparentAddress,
    required this.texAddress,
    required this.pcztBytes,
    required this.texStep1PcztBytes,
    required this.texStep2PcztBytes,
    required this.votingBundlePczts,
    required this.votingActionIndexes,
    required this.orchardToIronwoodV6Pczt,
    required this.dbGzipBytes,
  });

  final String ufvkApiUrl;
  final String signingApiUrl;
  final String ufvk;
  final List<int> seedFingerprint;
  final String accountUuid;
  final int accountIndex;
  final String transparentAddress;
  final String texAddress;
  final List<int> pcztBytes;
  final List<int> texStep1PcztBytes;
  final List<int> texStep2PcztBytes;
  final List<List<int>> votingBundlePczts;
  final List<int> votingActionIndexes;
  final List<int> orchardToIronwoodV6Pczt;
  final List<int> dbGzipBytes;

  static _Fixture load() {
    const ufvk = String.fromEnvironment('VIZOR_LEDGER_E2E_UFVK');
    const seedFingerprint = String.fromEnvironment(
      'VIZOR_LEDGER_E2E_SEED_FINGERPRINT',
    );
    const accountUuid = String.fromEnvironment('VIZOR_LEDGER_E2E_ACCOUNT_UUID');
    const transparentAddress = String.fromEnvironment(
      'VIZOR_LEDGER_E2E_TRANSPARENT_ADDRESS',
    );
    const texAddress = String.fromEnvironment('VIZOR_LEDGER_E2E_TEX_ADDRESS');
    const pcztBase64 = String.fromEnvironment('VIZOR_LEDGER_E2E_PCZT_BASE64');
    const texStep1PcztBase64 = String.fromEnvironment(
      'VIZOR_LEDGER_E2E_TEX_STEP_1_PCZT_BASE64',
    );
    const texStep2PcztBase64 = String.fromEnvironment(
      'VIZOR_LEDGER_E2E_TEX_STEP_2_PCZT_BASE64',
    );
    const votingBundle1PcztBase64 = String.fromEnvironment(
      'VIZOR_LEDGER_E2E_VOTING_BUNDLE_1_PCZT_BASE64',
    );
    const votingBundle2PcztBase64 = String.fromEnvironment(
      'VIZOR_LEDGER_E2E_VOTING_BUNDLE_2_PCZT_BASE64',
    );
    const orchardToIronwoodV6PcztBase64 = String.fromEnvironment(
      'VIZOR_LEDGER_E2E_ORCHARD_TO_IRONWOOD_V6_PCZT_BASE64',
    );
    const votingBundle1ActionIndex = int.fromEnvironment(
      'VIZOR_LEDGER_E2E_VOTING_BUNDLE_1_ACTION_INDEX',
      defaultValue: -1,
    );
    const votingBundle2ActionIndex = int.fromEnvironment(
      'VIZOR_LEDGER_E2E_VOTING_BUNDLE_2_ACTION_INDEX',
      defaultValue: -1,
    );
    const dbGzipBase64 = String.fromEnvironment(
      'VIZOR_LEDGER_E2E_DB_GZIP_BASE64',
    );
    if (ufvk.isEmpty ||
        seedFingerprint.isEmpty ||
        accountUuid.isEmpty ||
        transparentAddress.isEmpty ||
        texAddress.isEmpty ||
        pcztBase64.isEmpty ||
        texStep1PcztBase64.isEmpty ||
        texStep2PcztBase64.isEmpty ||
        orchardToIronwoodV6PcztBase64.isEmpty ||
        dbGzipBase64.isEmpty) {
      throw StateError(
        'Ledger fixture dart-defines are missing. Run the Speculos E2E script.',
      );
    }
    return _Fixture(
      ufvkApiUrl: _requiredEnvironment('VIZOR_LEDGER_SPECULOS_UFVK_API_URL'),
      signingApiUrl: _requiredEnvironment(
        'VIZOR_LEDGER_SPECULOS_SIGNING_API_URL',
      ),
      ufvk: ufvk,
      seedFingerprint: _decodeHex(seedFingerprint),
      accountUuid: accountUuid,
      accountIndex: 0,
      transparentAddress: transparentAddress,
      texAddress: texAddress,
      pcztBytes: base64Decode(pcztBase64),
      texStep1PcztBytes: base64Decode(texStep1PcztBase64),
      texStep2PcztBytes: base64Decode(texStep2PcztBase64),
      votingBundlePczts: [
        base64Decode(votingBundle1PcztBase64),
        base64Decode(votingBundle2PcztBase64),
      ],
      votingActionIndexes: [votingBundle1ActionIndex, votingBundle2ActionIndex],
      orchardToIronwoodV6Pczt: base64Decode(orchardToIronwoodV6PcztBase64),
      dbGzipBytes: base64Decode(dbGzipBase64),
    );
  }
}

class _DeterministicSwapProvider implements SwapProvider, SwapPricingProvider {
  _DeterministicSwapProvider({
    required this.scenario,
    required this.depositAddress,
  });

  final _LedgerSwapScenario scenario;
  final String depositAddress;
  SwapQuote? _lastQuote;
  int startedIntentCount = 0;
  int submittedDepositCount = 0;
  String lastSubmittedTxHash = '';

  @override
  String get providerLabel => 'Ledger E2E provider';

  @override
  Future<List<SwapAsset>> listSupportedExternalAssets() async {
    return const [SwapAsset.usdc];
  }

  @override
  Future<SwapPricingSnapshot> loadPricingSnapshot({
    bool forceRefresh = false,
  }) async {
    return SwapPricingSnapshot(
      usdPrices: {SwapAsset.zec: 70, SwapAsset.usdc: 1},
    );
  }

  @override
  Future<SwapQuote> quote(SwapQuoteRequest request) async {
    if (request.direction != SwapDirection.zecToExternal ||
        request.externalAsset != SwapAsset.usdc) {
      throw StateError('Ledger E2E only supports ZEC to USDC.');
    }
    final expiresAt = DateTime.now().toUtc().add(const Duration(minutes: 10));
    final estimate = SwapQuote.estimate(
      direction: request.direction,
      externalAsset: request.externalAsset,
      amount: request.amount,
      mode: request.mode,
      externalPerZec: 70,
      slippageBps: request.slippageBps ?? 50,
      quoteExpiresAt: expiresAt,
      depositDeadline: expiresAt,
    );
    final quote = SwapQuote(
      direction: estimate.direction,
      sellAsset: estimate.sellAsset,
      receiveAsset: estimate.receiveAsset,
      externalAsset: estimate.externalAsset,
      mode: estimate.mode,
      sellAmount: 0.0099,
      receiveAmount: 0.693,
      minimumReceiveAmount: 0.689535,
      providerLabel: providerLabel,
      feeLabel: estimate.feeLabel,
      expiryLabel: '10:00',
      quoteExpiresAt: expiresAt,
      providerQuoteId: 'ledger-${scenario.label}-quote',
      sellAmountBaseUnits: BigInt.from(990000),
      sellAmountTextOverride: '0.0099 ZEC',
      receiveEstimateTextOverride: '0.693 USDC',
      minimumReceiveTextOverride: '0.689535 USDC',
      rateTextOverride: '1 ZEC = 70.00 USDC',
      depositInstruction: SwapDepositInstruction(
        asset: SwapAsset.zec,
        address: depositAddress,
        expiresInLabel: '10:00',
        reuseWarning: 'Do not reuse this address',
        deadline: expiresAt,
      ),
    );
    _lastQuote = quote;
    return quote;
  }

  @override
  Future<SwapIntentSnapshot> startSwap(SwapQuote quote) async {
    startedIntentCount++;
    _lastQuote = quote;
    return _snapshot(SwapIntentStatus.awaitingDeposit);
  }

  @override
  Future<SwapIntentSnapshot> getStatus(
    String intentId, {
    String? depositMemo,
  }) async {
    return _snapshot(SwapIntentStatus.depositObserved);
  }

  @override
  Future<SwapIntentSnapshot> submitDepositTransaction({
    required String depositAddress,
    required String txHash,
    String? depositMemo,
    String? nearSenderAccount,
  }) async {
    if (depositAddress != this.depositAddress) {
      throw StateError('Ledger E2E deposit address changed.');
    }
    submittedDepositCount++;
    lastSubmittedTxHash = txHash;
    return _snapshot(
      SwapIntentStatus.depositObserved,
      originChainTxHash: txHash,
    );
  }

  SwapIntentSnapshot _snapshot(
    SwapIntentStatus status, {
    String? originChainTxHash,
  }) {
    final quote = _lastQuote;
    if (quote == null) throw StateError('Ledger E2E quote is missing.');
    return SwapIntentSnapshot(
      id: scenario.intentId,
      providerLabel: quote.providerLabel,
      pairText: quote.pairText,
      sellAmountText: quote.sellAmountText,
      receiveEstimateText: quote.receiveEstimateText,
      status: status,
      nextAction: status == SwapIntentStatus.depositObserved
          ? 'Deposit detected'
          : 'Send the ZEC deposit',
      depositInstruction: quote.depositInstruction,
      sellAmountBaseUnits: quote.sellAmountBaseUnits,
      swapFeeText: quote.feeLabel,
      minimumReceiveText: quote.minimumReceiveText,
      originChainTxHash: originChainTxHash,
    );
  }
}

class _FixtureSwapDepositSender implements SwapDepositSender {
  @override
  Future<BigInt> estimateZecDepositFee({
    required String accountUuid,
    required SwapQuote quote,
  }) async {
    return BigInt.from(10000);
  }

  @override
  Future<SwapDepositBroadcastResult> sendZecDeposit({
    required String accountUuid,
    required SwapQuote quote,
  }) {
    throw StateError('Ledger E2E must not use the mnemonic deposit sender.');
  }
}

class _FixtureSwapMaxAmountEstimator implements SwapMaxAmountEstimator {
  const _FixtureSwapMaxAmountEstimator();

  @override
  Future<BigInt> estimateMaxZecSellAmount({required String accountUuid}) async {
    return BigInt.from(990000);
  }
}

class _TrackingGiftCardHardwareSigningService
    extends RustPaymentLinkHardwareSigningService {
  _TrackingGiftCardHardwareSigningService(
    super.ref,
    super.service,
    super.recovery,
  );

  int draftCount = 0;
  int proofCount = 0;
  int proofCompletedCount = 0;

  @override
  Future<PaymentLinkHardwarePcztDraft> createBatchFundingPczt(
    PaymentLinkBatchDraft batch,
  ) {
    draftCount++;
    return super.createBatchFundingPczt(batch);
  }

  @override
  Future<List<int>> addProofsForSigning({
    required PaymentLinkHardwarePcztDraft draft,
    String? spendParamsPath,
    String? outputParamsPath,
  }) async {
    proofCount++;
    final proofs = await super.addProofsForSigning(
      draft: draft,
      spendParamsPath: spendParamsPath,
      outputParamsPath: outputParamsPath,
    );
    proofCompletedCount++;
    return proofs;
  }
}

class _SpeculosSwapHardwareSigningService
    implements SwapHardwareSigningService {
  _SpeculosSwapHardwareSigningService({required List<int> pcztBytes})
    : _pcztBytes = List<int>.unmodifiable(pcztBytes);

  final List<int> _pcztBytes;
  int draftCount = 0;
  int proofCount = 0;
  int settleCount = 0;

  @override
  Future<SwapHardwarePcztDraft> createZecDepositPczt({
    required String accountUuid,
    required SwapIntent intent,
  }) async {
    draftCount++;
    return SwapHardwarePcztDraft(
      accountUuid: accountUuid,
      pcztBytes: _pcztBytes,
      needsSaplingParams: false,
      feeZatoshi: BigInt.from(10000),
      proposalId: BigInt.one,
      sendFlowId: 'ledger-${intent.payMode ? 'pay' : 'swap'}-e2e',
    );
  }

  @override
  Future<List<int>> addProofsForSigning({
    required SwapHardwarePcztDraft draft,
    String? spendParamsPath,
    String? outputParamsPath,
  }) async {
    proofCount++;
    return rust_sync.addProofsToPczt(pcztBytes: draft.pcztBytes);
  }

  @override
  Future<void> settlePcztDraftAfterLedgerBroadcast({
    required SwapHardwarePcztDraft draft,
    required String? status,
  }) async {
    settleCount++;
  }

  /// The txid the order was saved with, before the deposit was sent.
  String? savedTxid;

  @override
  String depositTxid(List<int> pcztWithProofsBytes) =>
      savedTxid = rust_sync.getPcztTxid(pcztBytes: pcztWithProofsBytes);

  @override
  Future<void> discardPcztDraft({required SwapHardwarePcztDraft draft}) async {}

  @override
  Future<List<String>> encodeSigningUrParts({
    required SwapHardwarePcztDraft draft,
  }) {
    throw StateError('Ledger E2E must not use Keystone UR encoding.');
  }

  @override
  Future<List<int>> decodeSigningResponse({
    required SwapHardwarePcztDraft draft,
    required List<int> responseCbor,
  }) {
    throw StateError('Ledger E2E must not decode Keystone responses.');
  }

  @override
  Future<rust_sync.ExtractAndBroadcastPcztResult> broadcastSignedPczt({
    required SwapHardwarePcztDraft draft,
    required List<int> pcztWithProofsBytes,
    required List<int> pcztWithSignaturesBytes,
    String? spendParamsPath,
    String? outputParamsPath,
  }) {
    throw StateError('Ledger E2E must use the durable operation service.');
  }
}

class _MemorySwapPersistenceStore
    implements
        SwapActivityStore,
        SwapComposerPreferencesStore,
        PaySelectedAssetStore {
  final _records = <String, List<SwapIntentRecord>>{};
  final _preferences = <String, SwapComposerPreferences>{};
  final _payAssets = <String, SwapAsset>{};

  SwapIntentRecord? recordFor({
    required String accountUuid,
    required String intentId,
  }) {
    for (final record in _records[accountUuid] ?? const []) {
      if (record.id == intentId) return record;
    }
    return null;
  }

  @override
  Future<List<SwapIntentRecord>> loadRecords({
    required String accountUuid,
  }) async {
    return List<SwapIntentRecord>.from(_records[accountUuid] ?? const []);
  }

  @override
  Future<void> saveRecords({
    required String accountUuid,
    required List<SwapIntentRecord> records,
  }) async {
    _records[accountUuid] = List<SwapIntentRecord>.from(records);
  }

  @override
  Future<void> deleteForAccount({required String accountUuid}) async {
    _records.remove(accountUuid);
  }

  @override
  Future<SwapComposerPreferences?> loadPreferences({
    required String accountUuid,
  }) async {
    return _preferences[accountUuid];
  }

  @override
  Future<void> savePreferences({
    required String accountUuid,
    required SwapComposerPreferences preferences,
  }) async {
    _preferences[accountUuid] = preferences;
  }

  @override
  Future<SwapAsset?> loadSelectedAsset({required String accountUuid}) async {
    return _payAssets[accountUuid];
  }

  @override
  Future<void> saveSelectedAsset({
    required String accountUuid,
    required SwapAsset asset,
  }) async {
    _payAssets[accountUuid] = asset;
  }
}

class _DirectNetworkPrivacyNotifier extends NetworkPrivacyNotifier {
  @override
  NetworkPrivacyState build() => const NetworkPrivacyState.off();
}

AppBootstrapState _ledgerBootstrap(
  _Fixture fixture,
  String lightwalletdUrl, {
  required String initialLocation,
  String? accountUuid,
}) {
  return AppBootstrapState(
    initialLocation: initialLocation,
    initialAccountState: AccountState(
      accounts: [
        AccountInfo(
          uuid: accountUuid ?? fixture.accountUuid,
          name: 'Speculos Ledger',
          order: 0,
          isHardware: true,
          hardwareSignerKind: HardwareSignerKind.ledger,
          zip32AccountIndex: fixture.accountIndex,
          ledgerLastTransport: LedgerConnectionTransport.usb,
          ledgerDeviceName: 'Speculos Nano S Plus',
          ledgerDeviceModel: 'Nano S Plus',
        ),
      ],
      activeAccountUuid: accountUuid ?? fixture.accountUuid,
      activeAddress: fixture.transparentAddress,
    ),
    initialSyncSnapshot: AppSyncSnapshot.empty,
    network: 'main',
    rpcEndpointConfig: RpcEndpointConfig(
      networkName: 'main',
      lightwalletdUrl: lightwalletdUrl,
      presetId: kCustomRpcEndpointPresetId,
    ),
    themeMode: ThemeMode.system,
    privacyModeEnabled: false,
    isPasswordConfigured: true,
    isUnlocked: true,
    passwordRotationRecoveryFailed: false,
  );
}

class _TrackingLedgerSignedOperationService
    implements
        LedgerSignedOperationService,
        LedgerSignedOperationBatchCheckpointService {
  _TrackingLedgerSignedOperationService(this.delegate);

  final LedgerSignedOperationService delegate;
  int checkpointCount = 0;
  int batchCheckpointCount = 0;
  int broadcastCount = 0;
  int acknowledgeCount = 0;
  String? lastOperationId;
  final callOrder = <String>[];

  @override
  Future<String?> checkpoint({
    required String operationId,
    required String accountUuid,
    required LedgerSignedOperationKind kind,
    required List<int> pcztWithProofsBytes,
    required List<int> pcztWithSignaturesBytes,
    String? externalRef,
  }) async {
    callOrder.add('checkpoint');
    checkpointCount++;
    lastOperationId = operationId;
    return delegate.checkpoint(
      operationId: operationId,
      accountUuid: accountUuid,
      kind: kind,
      pcztWithProofsBytes: pcztWithProofsBytes,
      pcztWithSignaturesBytes: pcztWithSignaturesBytes,
      externalRef: externalRef,
    );
  }

  @override
  Future<String?> checkpointBatch({
    required String operationId,
    required String accountUuid,
    required LedgerSignedOperationKind kind,
    required List<List<int>> pcztsWithProofs,
    required List<List<int>> pcztsWithSignatures,
    String? externalRef,
  }) async {
    callOrder.add('checkpointBatch');
    checkpointCount++;
    batchCheckpointCount++;
    lastOperationId = operationId;
    return (delegate as LedgerSignedOperationBatchCheckpointService)
        .checkpointBatch(
          operationId: operationId,
          accountUuid: accountUuid,
          kind: kind,
          pcztsWithProofs: pcztsWithProofs,
          pcztsWithSignatures: pcztsWithSignatures,
          externalRef: externalRef,
        );
  }

  @override
  Future<LedgerSignedOperationBroadcastResult> broadcast({
    required String operationId,
    String? spendParamsPath,
    String? outputParamsPath,
  }) async {
    callOrder.add('broadcast');
    broadcastCount++;
    lastOperationId = operationId;
    return delegate.broadcast(
      operationId: operationId,
      spendParamsPath: spendParamsPath,
      outputParamsPath: outputParamsPath,
    );
  }

  @override
  Future<List<LedgerSignedOperationMetadata>> list() => delegate.list();

  @override
  Future<void> acknowledge(String operationId) async {
    acknowledgeCount++;
    lastOperationId = operationId;
    await delegate.acknowledge(operationId);
  }
}

const _nu6_3ActivationHeight = 3428143;

class _AcceptingLightwalletd extends service_grpc.CompactTxStreamerServiceBase {
  _AcceptingLightwalletd({this.chainHeight = 1});

  final int chainHeight;
  grpc.Server? _server;
  int sendTransactionCount = 0;
  List<int> lastRawTransaction = const [];

  String get url {
    final port = _server?.port;
    if (port == null) throw StateError('Test lightwalletd is not running.');
    return 'http://127.0.0.1:$port';
  }

  Future<void> start() async {
    _server = grpc.Server.create(services: [this]);
    await _server!.serve(address: InternetAddress.loopbackIPv4, port: 0);
  }

  Future<void> stop() async {
    await _server?.shutdown();
    _server = null;
  }

  @override
  Future<service.LightdInfo> getLightdInfo(
    grpc.ServiceCall call,
    service.Empty request,
  ) async => service.LightdInfo(
    chainName: 'main',
    blockHeight: Int64(chainHeight),
    // The send path refuses a server without the branch of its tip.
    consensusBranchId: chainHeight >= _nu6_3ActivationHeight
        ? '37a5165b'
        : '5437f330',
  );

  @override
  Future<service.BlockID> getLatestBlock(
    grpc.ServiceCall call,
    service.ChainSpec request,
  ) async {
    return service.BlockID(height: Int64(chainHeight));
  }

  @override
  Future<service.SendResponse> sendTransaction(
    grpc.ServiceCall call,
    service.RawTransaction request,
  ) async {
    sendTransactionCount++;
    lastRawTransaction = List<int>.unmodifiable(request.data);
    return service.SendResponse(errorCode: 0, errorMessage: '');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _EmptyAddressBookRepository implements AddressBookRepository {
  @override
  Future<List<AddressBookContact>> loadContacts() async => const [];

  @override
  Future<void> saveContacts(List<AddressBookContact> contacts) async {}
}

class _EmptyMarketDataSource implements ZecMarketDataSource {
  const _EmptyMarketDataSource();

  @override
  Future<ZecMarketData?> fetchMarketData() async => null;
}

class _MemoryMarketDataCache implements ZecMarketDataCache {
  CachedZecMarketData? value;

  @override
  Future<CachedZecMarketData?> read() async => value;

  @override
  Future<void> write(CachedZecMarketData value) async {
    this.value = value;
  }
}

String _requiredEnvironment(String name) {
  final value = Platform.environment[name];
  if (value == null || value.isEmpty) {
    throw StateError('$name must be set for the Ledger Speculos E2E.');
  }
  return value;
}

List<int> _decodeHex(String value) {
  if (value.length.isOdd) {
    throw StateError('Ledger fixture fingerprint has invalid hex.');
  }
  return [
    for (var index = 0; index < value.length; index += 2)
      int.parse(value.substring(index, index + 2), radix: 16),
  ];
}

Finder _ledgerSigningText(String text) => find.descendant(
  of: find.byType(LedgerSigningModal),
  matching: find.text(text),
);

Finder _ledgerReviewPrompt() => _ledgerSigningText(
  'When prompted, check the amount and recipient on Ledger.',
);

String _visibleTestText(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text))
    .map((widget) => widget.data ?? widget.textSpan?.toPlainText())
    .whereType<String>()
    .join(' | ');

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  required String description,
  required Duration timeout,
}) async {
  final deadline = DateTime.now().add(timeout);
  var lastVisibleText = '';
  while (DateTime.now().isBefore(deadline)) {
    if (condition()) return;
    final visibleText = _visibleTestText(tester);
    if (visibleText != lastVisibleText) {
      debugPrint('Ledger E2E [$description]: $visibleText');
      lastVisibleText = visibleText;
    }
    final usbChoice = find.byKey(const ValueKey('ledger_choose_usb'));
    if (usbChoice.evaluate().isNotEmpty) {
      await tester.tap(usbChoice);
    }
    await tester.pump(const Duration(milliseconds: 100));
  }
  throw TimeoutException(
    'Timed out waiting for $description. Visible UI: ${_visibleTestText(tester)}',
  );
}

class _FakeSyncNotifier extends SyncNotifier {
  _FakeSyncNotifier(this.accountUuid);

  final String accountUuid;

  @override
  Future<SyncState> build() async => SyncState(
    accountUuid: accountUuid,
    hasAccountScopedData: true,
    chainTipHeight: 4000000,
    spendableBalance: BigInt.from(100000000),
    displaySpendableBalance: BigInt.from(100000000),
    totalBalance: BigInt.from(100000000),
  );
}

class _GiftCardSyncNotifier extends SyncNotifier {
  _GiftCardSyncNotifier(this.accountUuid, this.balance, this.height);

  final String accountUuid;
  final rust_sync.WalletBalance balance;
  final BigInt height;

  @override
  Future<SyncState> build() async => SyncState(
    accountUuid: accountUuid,
    hasAccountScopedData: true,
    isSyncComplete: true,
    scannedHeight: height.toInt(),
    chainTipHeight: height.toInt(),
    spendableBalance: balance.spendable,
    displaySpendableBalance: balance.spendable,
    totalBalance: balance.total,
  );

  // The fixture chain never advances; funding itself uses the real Rust DB.
  @override
  Future<void> refreshAfterSend() async {}
}

// Headless canaries have no modal to answer the macOS transport request.
Future<void> _chooseUsbForHeadlessSigning(ProviderContainer container) async {
  if (defaultTargetPlatform != TargetPlatform.macOS) return;
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  while (DateTime.now().isBefore(deadline)) {
    final request = container.read(ledgerDeviceSelectionProvider);
    if (request != null) {
      await request.selectUsb();
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  throw TimeoutException('Timed out waiting for Ledger connection choice.');
}

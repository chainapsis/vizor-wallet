// path_provider supplies an isolated wallet path for the mocked Rust call.
// ignore_for_file: depend_on_referenced_packages

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:zcash_wallet/src/features/home/services/transparent_shielding_service.dart';
import 'package:zcash_wallet/src/features/send/widgets/vault_sign_dialog.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/pending_activity_evidence_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart';
import 'package:zcash_wallet/src/rust/api/vault_send.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/rust/wallet/vault/qr_transport.dart';

import '../../fakes/fake_sync_notifier.dart';

void main() {
  final api = _ShieldApi();
  late Directory support;
  late PathProviderPlatform originalPaths;
  setUpAll(() => RustLib.initMock(api: api));
  tearDownAll(RustLib.dispose);
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    support = await Directory.systemTemp.createTemp(
      'software-shield-evidence-',
    );
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(support.path);
  });
  tearDown(() async {
    PathProviderPlatform.instance = originalPaths;
    await support.delete(recursive: true);
  });

  for (final (status, catchingUp) in [
    ('broadcasted', false),
    // Rust waits for the coins, so the tap must reach it.
    ('broadcasted', true),
    ('partial_broadcast', false),
    ('pending_broadcast', false),
  ]) {
    testWidgets('software shielding records only successful broadcasts: $status'
        '${catchingUp ? ' while catching up' : ''}', (tester) async {
      api.status = status;
      final sync = FakeSyncNotifier(
        SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          canShieldTransparentBalance: !catchingUp,
          shieldTransparentCatchingUp: catchingUp,
        ),
      );
      late WidgetRef widgetRef;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appBootstrapProvider.overrideWithValue(_bootstrap()),
            accountProvider.overrideWith(_Accounts.new),
            appSecurityProvider.overrideWith(_Security.new),
            syncProvider.overrideWith(() => sync),
          ],
          child: Consumer(
            builder: (_, ref, _) {
              widgetRef = ref;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      final container = ProviderScope.containerOf(widgetRef.context);
      await container.read(accountProvider.future);
      await container.read(syncProvider.future);
      final result = await tester.runAsync(
        () => shieldTransparentSoftwareBalance(
          ref: widgetRef,
          accountUuid: 'account-1',
        ),
      );
      expect(result?.status, status);
      expect(sync.balanceRefreshes, 1);
      expect(
        container.read(pendingActivityEvidenceProvider).observedAt.keys,
        status == 'broadcasted'
            ? unorderedEquals([
                ('account-1', 'first-txid'),
                ('account-1', 'second-txid'),
              ])
            : isEmpty,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  }

  testWidgets(
    'a Vault shield refused for private recovery is sent again unsigned',
    (tester) async {
      final payment = _VaultPayment()
        ..failure = ApiWalletErrorCode.retryAfterRecovery;
      api.vaultPayment = payment;
      var signings = 0;
      Future<VaultPayment?> signer(
        WidgetRef ref, {
        required String accountUuid,
        required VaultPaymentOpener open,
        bool Function()? valid,
        String? guidance,
      }) {
        signings++;
        return open(VaultRequestQrProfile.desktop, ref);
      }

      final sync = FakeSyncNotifier(
        SyncState(accountUuid: 'account-1', hasAccountScopedData: true),
      );
      late WidgetRef widgetRef;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appBootstrapProvider.overrideWithValue(_bootstrap()),
            accountProvider.overrideWith(_Accounts.new),
            appSecurityProvider.overrideWith(_Security.new),
            syncProvider.overrideWith(() => sync),
            vaultSignerProvider.overrideWithValue(signer),
          ],
          child: MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            home: Consumer(
              builder: (_, ref, _) {
                widgetRef = ref;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      final container = ProviderScope.containerOf(widgetRef.context);
      await container.read(accountProvider.future);
      await container.read(syncProvider.future);
      final l10n = widgetRef.context.l10n;
      final first = await tester.runAsync(
        () => shieldTransparentVaultBalance(widgetRef, 'account-1'),
      );
      expect(first, l10n.sendStatusRetryAfterSync);
      expect(payment.cancels, 0);
      payment.failure = null;
      final second = await tester.runAsync(
        () => shieldTransparentVaultBalance(widgetRef, 'account-1'),
      );
      expect(second, isNull);
      // The second Shield sent the kept signatures; Vault signed once.
      expect(signings, 1);
      expect(api.vaultShields, 1);
      expect(payment.broadcasts, 2);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets('a Vault shield prepares and sends on the failover server', (
    tester,
  ) async {
    final payment = _VaultPayment();
    api
      ..vaultPayment = payment
      ..preparedUrls.clear();
    Future<VaultPayment?> signer(
      WidgetRef ref, {
      required String accountUuid,
      required VaultPaymentOpener open,
      bool Function()? valid,
      String? guidance,
    }) => open(VaultRequestQrProfile.desktop, ref);

    late WidgetRef widgetRef;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appBootstrapProvider.overrideWithValue(_bootstrap()),
          accountProvider.overrideWith(_Accounts.new),
          appSecurityProvider.overrideWith(_Security.new),
          syncProvider.overrideWith(
            () => FakeSyncNotifier(
              SyncState(accountUuid: 'account-1', hasAccountScopedData: true),
            ),
          ),
          vaultSignerProvider.overrideWithValue(signer),
          rpcEndpointFailoverProvider.overrideWith(_Failover.new),
        ],
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: Consumer(
            builder: (_, ref, _) {
              widgetRef = ref;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    final container = ProviderScope.containerOf(widgetRef.context);
    await container.read(accountProvider.future);
    final sent = await tester.runAsync(
      () => shieldTransparentVaultBalance(widgetRef, 'account-1'),
    );
    expect(sent, isNull);
    expect(api.preparedUrls, [_fallback.normalizedLightwalletdUrl]);
    expect(payment.urls, [_fallback.normalizedLightwalletdUrl]);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}

/// The failover provider has moved off the primary server.
const _fallback = RpcEndpointConfig(
  networkName: 'main',
  lightwalletdUrl: 'https://fallback.example:443',
);

class _Failover extends RpcEndpointFailoverNotifier {
  @override
  Future<RpcEndpointConfig> ensureReady() async => _fallback;

  @override
  Future<bool> switchToFallbackFor(
    Object error, {
    RpcEndpointConfig? endpoint,
    required String operation,
    bool Function(Object error) shouldFallback =
        shouldFallbackFromLightwalletdError,
  }) async => false;
}

class _VaultPayment implements VaultPayment {
  ApiWalletErrorCode? failure;
  int broadcasts = 0;
  int cancels = 0;
  final urls = <String>[];

  @override
  Future<StoreAndBroadcastPcztsResult> broadcast({
    required String lightwalletdUrl,
    String? spendParamsPath,
    String? outputParamsPath,
  }) async {
    broadcasts++;
    urls.add(lightwalletdUrl);
    if (failure case final code?) {
      throw ApiWalletError(code: code, message: 'retry after sync');
    }
    return const StoreAndBroadcastPcztsResult(
      notices: [],
      txids: 'shield-txid',
      status: 'broadcasted',
      broadcastedCount: 1,
      totalCount: 1,
    );
  }

  @override
  Future<void> cancel() async => cancels++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Accounts extends AccountNotifier {
  @override
  Future<Uint8List?> getMnemonicBytesForAccount(String uuid) async =>
      Uint8List.fromList([1, 2, 3]);
}

class _Security extends AppSecurityNotifier {
  @override
  String requireSessionPasswordForNativeSecretUse() => 'test-password';
}

class _ShieldApi extends RustLibApi {
  String status = 'broadcasted';
  ShieldTransparentResult get result => ShieldTransparentResult(
    txids: 'first-txid,second-txid',
    status: status,
    broadcastedCount: status == 'broadcasted'
        ? 2
        : status == 'partial_broadcast'
        ? 1
        : 0,
    totalCount: 2,
    feeZatoshi: BigInt.from(10000),
    shieldedZatoshi: BigInt.from(90000),
  );

  @override
  Future<ShieldTransparentResult>
  crateApiSyncShieldTransparentBalanceWithMacosStoredMnemonic({
    required String dbPath,
    required String lightwalletdUrl,
    required String network,
    required String accountUuid,
    required String password,
  }) async => result;

  @override
  Future<ShieldTransparentResult> crateApiSyncShieldTransparentBalance({
    required String dbPath,
    required String lightwalletdUrl,
    required String network,
    required String accountUuid,
    required List<int> mnemonicBytes,
  }) async => result;

  VaultPayment? vaultPayment;
  int vaultShields = 0;
  final preparedUrls = <String>[];

  @override
  Future<BigInt> crateApiSyncProposeVaultShield({
    required String dbPath,
    required String network,
    required String accountUuid,
    required String sendFlowId,
  }) async {
    vaultShields++;
    return BigInt.from(5);
  }

  @override
  Future<VaultPayment> crateApiVaultSendPrepareVaultPayment({
    required String dbPath,
    required String lightwalletdUrl,
    required String network,
    required String accountUuid,
    required BigInt proposalId,
    required String sendFlowId,
    required VaultRequestQrProfile qrProfile,
    String? depositIntentId,
  }) async {
    expect(depositIntentId, isNull);
    preparedUrls.add(lightwalletdUrl);
    return vaultPayment!;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Paths extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

AppBootstrapState _bootstrap() => AppBootstrapState(
  initialLocation: '/home',
  initialAccountState: const AccountState(
    accounts: [AccountInfo(uuid: 'account-1', name: 'Software', order: 0)],
    activeAccountUuid: 'account-1',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: defaultRpcEndpointConfig(
    'main',
  ).copyWith(presetId: kManualUsRpcEndpointPresetId),
  themeMode: ThemeMode.dark,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

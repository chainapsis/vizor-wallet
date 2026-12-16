import 'dart:io';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import 'package:zcash_wallet/src/features/migration/providers/ironwood_migration_announcement_provider.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_deposit_sender.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_hardware_signing_service.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_max_amount_estimator.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/receive_address_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';

import '../../fakes/fake_sync_notifier.dart';
import '../../support/wallet_path_read_blocker.dart';

void main() {
  late _RustApiFake rustApi;

  setUpAll(() {
    rustApi = _RustApiFake();
    RustLib.initMock(api: rustApi);
  });

  setUp(() {
    rustApi.reset();
  });

  tearDownAll(RustLib.dispose);

  test(
    'hardware draft release refreshes the owner balance after Rust unlock',
    () async {
      final events = <String>[];
      rustApi.releaseEvents = events;
      final sync = _ReleaseSyncNotifier(events);
      final container = ProviderContainer(
        overrides: [syncProvider.overrideWith(() => sync)],
      );
      addTearDown(container.dispose);
      final service = container.read(swapHardwareSigningServiceProvider);
      await service.discardPcztDraft(draft: _releaseDraft);
      expect(events, ['release', 'refresh-account-1']);
    },
  );

  test(
    'hardware draft release does not hide balance refresh failure',
    () async {
      final events = <String>[];
      rustApi.releaseEvents = events;
      final sync = _ReleaseSyncNotifier(events)..failRefresh = true;
      final container = ProviderContainer(
        overrides: [syncProvider.overrideWith(() => sync)],
      );
      addTearDown(container.dispose);
      final service = container.read(swapHardwareSigningServiceProvider);
      await expectLater(
        service.discardPcztDraft(draft: _releaseDraft),
        throwsStateError,
      );
      sync.failRefresh = false;
      await service.discardPcztDraft(draft: _releaseDraft);
      expect(events, [
        'release',
        'refresh-account-1',
        'release',
        'refresh-account-1',
      ]);
    },
  );

  test('software ZEC deposit uses quote base units, not display text', () {
    final quote = _quote(
      sellAmountTextOverride: '0.001 ZEC',
      sellAmountBaseUnits: BigInt.from(150000000),
    );

    expect(zecDepositAmountZatoshiForQuote(quote), BigInt.from(150000000));
  });

  test('software ZEC deposit rejects quotes without base units', () {
    final quote = _quote(sellAmountTextOverride: '1.5 ZEC');

    expect(
      () => zecDepositAmountZatoshiForQuote(quote),
      throwsA(isA<StateError>()),
    );
  });

  test('hardware ZEC deposit uses intent base units, not display text', () {
    final intent = _intent(
      sellAmount: '0.001 ZEC',
      sellAmountBaseUnits: BigInt.from(150000000),
    );

    expect(zecDepositAmountZatoshiForIntent(intent), BigInt.from(150000000));
  });

  test('hardware ZEC deposit rejects intents without base units', () {
    final intent = _intent(sellAmount: '1.5 ZEC');

    expect(
      () => zecDepositAmountZatoshiForIntent(intent),
      throwsA(isA<StateError>()),
    );
  });

  test(
    'Swap and Pay use shielded notes for Max, preflight and both signers',
    () async {
      final dir = await Directory.systemTemp.createTemp('swap-funding-');
      addTearDown(() => dir.delete(recursive: true));
      WalletPathReadBlocker().complete(dir.path);
      FlutterSecureStorage.setMockInitialValues({kWalletDbNameKey: 'test.db'});
      final container = ProviderContainer(
        overrides: [
          appBootstrapProvider.overrideWithValue(_bootstrap),
          syncProvider.overrideWith(() => FakeSyncNotifier()),
          rpcEndpointFailoverProvider.overrideWith(_Endpoint.new),
          receiveAddressServiceProvider.overrideWithValue(_Addresses()),
          ironwoodMigrationAwareDisplaySpendableProvider(
            'account-1',
          ).overrideWithValue(BigInt.from(100000)),
        ],
      );
      addTearDown(container.dispose);
      final amount = BigInt.from(100000);
      final sender = container.read(swapDepositSenderProvider);
      final quote = _quote(sellAmountBaseUnits: amount);
      await container
          .read(swapMaxAmountEstimatorProvider)
          .estimateMaxZecSellAmount(accountUuid: 'account-1');
      expect(rustApi.feePools, isNotEmpty);
      expect(rustApi.feePools, everyElement('shielded_only'));
      rustApi.feePools.clear();
      await sender.estimateZecDepositFee(
        accountUuid: 'account-1',
        quote: quote,
      );
      expect(rustApi.feePools, ['shielded_only']);

      // Stop before either signer is invoked.
      final stopped = StateError('stop at proposal');
      rustApi.proposalFailure = stopped;
      await expectLater(
        sender.sendZecDeposit(accountUuid: 'account-1', quote: quote),
        throwsA(same(stopped)),
      );
      await expectLater(
        container
            .read(swapHardwareSigningServiceProvider)
            .createZecDepositPczt(
              accountUuid: 'account-1',
              intent: _intent(
                sellAmount: '0.001 ZEC',
                sellAmountBaseUnits: amount,
              ),
            ),
        throwsA(same(stopped)),
      );
      expect(rustApi.proposalPools, ['shielded_only', 'shielded_only']);
    },
  );

  test('hardware ZEC deposit rejects TEX before proposal', () async {
    final container = ProviderContainer(
      // The TEX check validates against the wallet's own network, which it
      // reads off the persisted endpoint.
      overrides: [appBootstrapProvider.overrideWithValue(_bootstrap)],
    );
    addTearDown(container.dispose);

    final service = container.read(swapHardwareSigningServiceProvider);

    await expectLater(
      service.createZecDepositPczt(
        accountUuid: 'account-1',
        intent: _intent(
          sellAmount: '1.0 ZEC',
          sellAmountBaseUnits: BigInt.from(100000000),
          depositAddress: _texAddress,
        ),
      ),
      throwsA(
        isA<UnsupportedError>().having(
          (error) => error.message,
          'message',
          'Keystone does not support TEX sends yet.',
        ),
      ),
    );
    expect(rustApi.proposeSendCalls, 0);
    expect(
      rustApi.lastValidatedNetwork,
      _bootstrap.rpcEndpointConfig.networkName,
      reason:
          'the deposit address is checked against the network the wallet '
          'would broadcast on',
    );
  });
}

final _bootstrap = AppBootstrapState(
  initialLocation: '/home',
  initialAccountState: const AccountState(
    accounts: [AccountInfo(uuid: 'account-1', name: 'Account 1', order: 0)],
    activeAccountUuid: 'account-1',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: kZcashDefaultNetworkName,
  rpcEndpointConfig: defaultRpcEndpointConfig(kZcashDefaultNetworkName),
  themeMode: ThemeMode.system,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

SwapQuote _quote({
  String? sellAmountTextOverride,
  BigInt? sellAmountBaseUnits,
}) {
  return SwapQuote(
    direction: SwapDirection.zecToExternal,
    sellAsset: SwapAsset.zec,
    receiveAsset: SwapAsset.usdc,
    externalAsset: SwapAsset.usdc,
    sellAmount: 0.001,
    receiveAmount: 0.07,
    minimumReceiveAmount: 0.069,
    providerLabel: 'NEAR Intents',
    feeLabel: 'Included in shown rate',
    expiryLabel: '07:12',
    depositInstruction: const SwapDepositInstruction(
      asset: SwapAsset.zec,
      address: 't1deposit',
      expiresInLabel: '07:12',
      reuseWarning: 'Do not reuse this address',
    ),
    sellAmountTextOverride: sellAmountTextOverride,
    sellAmountBaseUnits: sellAmountBaseUnits,
  );
}

SwapIntent _intent({
  required String sellAmount,
  BigInt? sellAmountBaseUnits,
  String depositAddress = 't1deposit',
}) {
  return SwapIntent(
    id: 't1deposit',
    pair: 'ZEC -> USDC',
    sellAmount: sellAmount,
    sellAmountBaseUnits: sellAmountBaseUnits,
    receiveEstimate: '0.07 USDC',
    provider: 'NEAR Intents',
    status: SwapIntentStatus.awaitingDeposit,
    nextAction: 'Sign deposit',
    direction: SwapDirection.zecToExternal,
    externalAsset: SwapAsset.usdc,
    depositAddress: depositAddress,
  );
}

class _Endpoint extends RpcEndpointFailoverNotifier {
  @override
  RpcEndpointFailoverState build() => RpcEndpointFailoverState(
    primary: _bootstrap.rpcEndpointConfig,
    current: _bootstrap.rpcEndpointConfig,
    fallbackCandidates: const [],
  );

  @override
  Future<RpcEndpointConfig> ensureReady() async => state.current;
}

class _Addresses extends Fake implements ReceiveAddressService {
  @override
  Future<String> loadTransparentReceiveAddress({
    required String accountUuid,
  }) async => 't1estimate';
}

class _RustApiFake implements RustLibApi {
  final feePools = <String?>[];
  final proposalPools = <String?>[];
  StateError? proposalFailure;

  @override
  Future<BigInt> crateApiSyncEstimateFee({
    required String dbPath,
    required String network,
    required String accountUuid,
    required String toAddress,
    required BigInt amountZatoshi,
    String? memo,
    String? fundingPool,
  }) async {
    feePools.add(fundingPool);
    return BigInt.from(10000);
  }

  List<String>? releaseEvents;

  @override
  Future<void> crateApiSyncDiscardProposal({
    required BigInt proposalId,
    required String sendFlowId,
  }) async {
    releaseEvents?.add('release');
  }

  int proposeSendCalls = 0;

  /// The network the last address validation was asked about.
  String? lastValidatedNetwork;

  void reset() {
    feePools.clear();
    proposalPools.clear();
    proposalFailure = null;
    releaseEvents = null;
    proposeSendCalls = 0;
    lastValidatedNetwork = null;
  }

  @override
  Future<AddressValidationResult> crateApiSyncValidateAddress({
    required String address,
    required String network,
  }) async {
    lastValidatedNetwork = network;
    if (address == _texAddress) {
      return const AddressValidationResult(
        isValid: true,
        addressType: 'tex',
        wrongNetwork: false,
      );
    }
    return const AddressValidationResult(
      isValid: true,
      addressType: 'transparent',
      wrongNetwork: false,
    );
  }

  @override
  Future<ProposalResult> crateApiSyncProposeSend({
    required String dbPath,
    required String network,
    required String accountUuid,
    required String sendFlowId,
    required String toAddress,
    required BigInt amountZatoshi,
    String? memo,
    String? fundingPool,
    String? lightwalletdUrl,
  }) async {
    proposeSendCalls++;
    proposalPools.add(fundingPool);
    if (proposalFailure case final failure?) throw failure;
    return ProposalResult(
      proposalId: BigInt.one,
      needsSaplingParams: false,
      feeZatoshi: BigInt.from(10000),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _texAddress = 'tex1s2rt77ggv6q989lr49rkgzmh5slsksa9khdgte';

final _releaseDraft = SwapHardwarePcztDraft(
  accountUuid: 'account-1',
  pcztBytes: const [1],
  needsSaplingParams: false,
  feeZatoshi: BigInt.one,
  proposalId: BigInt.one,
  sendFlowId: 'release-test',
);

class _ReleaseSyncNotifier extends SyncNotifier {
  _ReleaseSyncNotifier(this.events);
  final List<String> events;
  bool failRefresh = false;

  @override
  Future<SyncState> build() async => SyncState();

  @override
  Future<void> refreshAfterProposalRelease(String accountUuid) async {
    events.add('refresh-$accountUuid');
    if (failRefresh) throw StateError('balance unavailable');
  }
}

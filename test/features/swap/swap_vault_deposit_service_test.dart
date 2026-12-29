import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_vault_deposit_service.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/rust/api/vault_send.dart';

import '../../fakes/fake_sync_notifier.dart';

void main() {
  test('a signed deposit whose endpoint cannot be readied releases its '
      'owner and refreshes the balance', () async {
    final sync = FakeSyncNotifier();
    final container = ProviderContainer(
      overrides: [
        rpcEndpointFailoverProvider.overrideWith(_UnreadyEndpoint.new),
        syncProvider.overrideWith(() => sync),
      ],
    );
    addTearDown(container.dispose);
    final payment = _Payment();

    await expectLater(
      container
          .read(swapVaultDepositServiceProvider)
          .broadcast(
            deposit: SwapVaultDeposit(
              accountUuid: 'vault-account',
              proposalId: BigInt.one,
              sendFlowId: 'vault-flow',
              needsSaplingParams: false,
            ),
            payment: payment,
            intentId: 't1deposit',
          ),
      throwsA(isA<StateError>()),
    );
    expect(payment.cancels, 1);
    expect(payment.broadcasts, 0);
    expect(sync.balanceRefreshes, greaterThan(0));
  });

  test('a deposit Rust refuses until sync catches up keeps its signed owner '
      'for a retry; any other failure releases it', () async {
    final container = ProviderContainer(
      overrides: [
        rpcEndpointFailoverProvider.overrideWith(_ReadyEndpoint.new),
        syncProvider.overrideWith(FakeSyncNotifier.new),
      ],
    );
    addTearDown(container.dispose);
    final service = container.read(swapVaultDepositServiceProvider);
    final deposit = SwapVaultDeposit(
      accountUuid: 'vault-account',
      proposalId: BigInt.one,
      sendFlowId: 'vault-flow',
      needsSaplingParams: false,
    );
    final payment = _Payment(
      failures: [
        const rust_sync.ApiWalletError(
          code: rust_sync.ApiWalletErrorCode.retryAfterRecovery,
          message: 'Private recovery is catching up',
        ),
      ],
    );

    await expectLater(
      service.broadcast(
        deposit: deposit,
        payment: payment,
        intentId: 't1deposit',
      ),
      throwsA(isA<VaultDepositKeptForRetry>()),
    );
    expect(payment.cancels, 0, reason: 'the same signatures go again');
    final result = await service.broadcast(
      deposit: deposit,
      payment: payment,
      intentId: 't1deposit',
      retrying: true,
    );
    expect(result.txHash, 'vault-txid');
    expect(payment.broadcasts, 2);
    expect(payment.cancels, 0);

    final refused = _Payment(failures: [StateError('route unavailable')]);
    await expectLater(
      service.broadcast(
        deposit: deposit,
        payment: refused,
        intentId: 't1deposit',
      ),
      throwsA(isA<StateError>()),
    );
    expect(refused.cancels, 1);
  });

  test('a resend that cannot reach Rust keeps the payment whose attempt '
      'Rust still holds', () async {
    final container = ProviderContainer(
      overrides: [
        rpcEndpointFailoverProvider.overrideWith(_UnreadyEndpoint.new),
        syncProvider.overrideWith(FakeSyncNotifier.new),
      ],
    );
    addTearDown(container.dispose);
    final payment = _Payment();

    await expectLater(
      container
          .read(swapVaultDepositServiceProvider)
          .broadcast(
            deposit: SwapVaultDeposit(
              accountUuid: 'vault-account',
              proposalId: BigInt.one,
              sendFlowId: 'vault-flow',
              needsSaplingParams: false,
            ),
            payment: payment,
            intentId: 't1deposit',
            retrying: true,
          ),
      throwsA(isA<VaultDepositKeptForRetry>()),
    );
    expect(payment.cancels, 0);
    expect(payment.broadcasts, 0);
  });
}

class _ReadyEndpoint extends RpcEndpointFailoverNotifier {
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
  Future<RpcEndpointConfig> ensureReady() async => state.current;
}

class _UnreadyEndpoint extends RpcEndpointFailoverNotifier {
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
  Future<RpcEndpointConfig> ensureReady() async =>
      throw StateError('Automatic endpoint needs revalidation');
}

class _Payment implements VaultPayment {
  _Payment({List<Object> failures = const []}) : _failures = [...failures];

  /// Thrown by the next broadcasts, in order; then one succeeds.
  final List<Object> _failures;
  var cancels = 0;
  var broadcasts = 0;

  @override
  Future<void> cancel() async => cancels++;

  @override
  Future<rust_sync.StoreAndBroadcastPcztsResult> broadcastDeposit({
    required String lightwalletdUrl,
    String? spendParamsPath,
    String? outputParamsPath,
    required String intentId,
  }) async {
    broadcasts++;
    if (_failures.isNotEmpty) throw _failures.removeAt(0);
    return const rust_sync.StoreAndBroadcastPcztsResult(
      txids: 'vault-txid',
      status: 'broadcasted',
      broadcastedCount: 1,
      totalCount: 1,
      notices: [],
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_hardware_broadcast_result.dart';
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

  const retryable = rust_sync.ApiWalletError(
    code: rust_sync.ApiWalletErrorCode.retryAfterRecovery,
    message: 'Private recovery is catching up',
  );
  for (final (outcome, failures, sends, error) in [
    ('the same signatures go again', [retryable, retryable], 3, null),
    (
      'Rust keeps refusing',
      [retryable, retryable, retryable],
      3,
      isA<rust_sync.ApiWalletError>(),
    ),
    (
      'any other failure is final',
      [StateError('route unavailable')],
      1,
      isA<StateError>(),
    ),
  ]) {
    test('a signed deposit Rust refuses: $outcome', () {
      fakeAsync((async) {
        final container = ProviderContainer(
          overrides: [
            rpcEndpointFailoverProvider.overrideWith(_ReadyEndpoint.new),
            syncProvider.overrideWith(FakeSyncNotifier.new),
          ],
        );
        final payment = _Payment(failures: failures);
        SwapHardwareBroadcastResult? result;
        Object? thrown;
        Future<void> broadcast() async {
          try {
            result = await container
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
                );
          } catch (caught) {
            thrown = caught;
          }
        }

        unawaited(broadcast());
        async.elapse(const Duration(seconds: 10));

        expect(payment.broadcasts, sends);
        expect(thrown, error);
        expect(result?.txHash, error == null ? 'vault-txid' : null);
        // Rust ignores the cancel of an attempt it still holds open.
        expect(payment.cancels, error == null ? 0 : 1);
        container.dispose();
      });
    });
  }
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

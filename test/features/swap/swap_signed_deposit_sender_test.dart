import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart'
    show PanicException;
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/navigation/external_action_guard_provider.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_deposit_broadcast_result.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_deposit_deadline.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_hardware_broadcast_result.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_signed_deposit_sender.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_state_provider.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

import 'support/hardware_deposit_order_support.dart';

const _sent = SwapHardwareBroadcastResult(
  txHash: 'deposit-txid',
  status: SwapDepositBroadcastStatus.broadcasted,
);
const _retryable = rust_sync.ApiWalletError(
  code: rust_sync.ApiWalletErrorCode.retryAfterRecovery,
  message: 'Private recovery is catching up',
);

final _order = SwapIntent(
  id: 'order-1',
  pair: 'ZEC -> USDC',
  sellAmount: '0.003 ZEC',
  receiveEstimate: '0.20 USDC',
  provider: 'NEAR Intents',
  status: SwapIntentStatus.awaitingDeposit,
  nextAction: 'Deposit ZEC',
  direction: SwapDirection.zecToExternal,
  externalAsset: SwapAsset.usdc,
  depositAddress: 't1deposit',
  accountUuid: 'account-1',
);

final _bootstrap = AppBootstrapState(
  initialLocation: '/',
  initialAccountState: const AccountState(
    accounts: [
      AccountInfo(
        uuid: 'account-1',
        name: 'Keystone',
        order: 0,
        isHardware: true,
      ),
    ],
    activeAccountUuid: 'account-1',
    activeAddress: 'u1active',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: defaultRpcEndpointConfig('main'),
  themeMode: ThemeMode.light,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

/// One order whose deposit is signed, with every step of its send recorded.
class _Send {
  _Send({SwapIntent? order}) : order = order ?? _order {
    container = ProviderContainer(
      overrides: [
        appBootstrapProvider.overrideWithValue(_bootstrap),
        ...hardwareDepositOrderOverrides(store, order: this.order),
      ],
    );
    addTearDown(container.dispose);
  }

  final SwapIntent order;
  final store = HardwareDepositActivityStore();
  late final ProviderContainer container;
  final steps = <String>[];
  final recorded = <SwapHardwareBroadcastResult>[];

  SwapState get state => container.read(swapStateProvider);

  bool get locked =>
      state.sendingHardwareDepositId == order.id &&
      container
          .read(externalActionGuardProvider)
          .blocks(ExternalAction.navigation);

  Future<SwapSignedDepositOutcome> run({
    Object? error,
    SwapHardwareBroadcastResult result = _sent,
    Object? recordError,
    Object? releaseError,
  }) async {
    final outcome = await container
        .read(swapSignedDepositSenderProvider)
        .send(
          intent: order,
          txid: () async => 'deposit-txid',
          broadcast: () async {
            steps.add('send');
            expect(store.savedTxid(order.id), 'deposit-txid');
            expect(
              store.records.single.broadcastStatus,
              SwapDepositBroadcastStatus.broadcastUnknown,
            );
            expect(locked, isTrue);
            if (error != null) throw error;
            return result;
          },
          record: (result) async {
            steps.add('record');
            recorded.add(result);
            if (recordError != null) throw recordError;
          },
          release: () async {
            steps.add('release');
            if (releaseError != null) throw releaseError;
            return true;
          },
        );
    // The lease is handed back after the current navigation.
    await Future<void>.delayed(Duration.zero);
    expect(state.sendingHardwareDepositId, isNull);
    expect(locked, isFalse);
    return outcome;
  }

  void expectSaved() {
    expect(store.savedTxid(order.id), 'deposit-txid');
    expect(state.intents.single.id, order.id);
    expect(state.pendingHardwareSigningIntent, isNull);
  }

  void expectUnsent() {
    expect(store.records, isEmpty);
    expect(state.intents, isEmpty);
    // It may be signed again.
    expect(state.pendingHardwareSigningIntent?.id, order.id);
  }
}

void main() {
  test('the order is saved before its deposit is sent', () async {
    final send = _Send();
    final outcome = await send.run();
    expect((outcome as SwapSignedDepositSent).result, same(_sent));
    expect(send.steps, ['send', 'record']);
    send.expectSaved();
  });

  test('a send that fails before the network leaves nothing saved', () async {
    final send = _Send();
    final outcome = await send.run(error: StateError('no route'));
    expect(outcome, isA<SwapSignedDepositNotSent>());
    expect((outcome as SwapSignedDepositNotSent).released, isTrue);
    expect(send.steps, ['send', 'release']);
    send.expectUnsent();
  });

  test('inputs that could not be freed are reported', () async {
    final send = _Send();
    final outcome = await send.run(
      error: StateError('no route'),
      releaseError: StateError('database is busy'),
    );
    expect((outcome as SwapSignedDepositNotSent).released, isFalse);
    send.expectUnsent();
  });

  for (final (name, error) in <(String, Object)>[
    ('the wallet stays behind', _retryable),
    ('Rust panics', PanicException('lost')),
  ]) {
    test('a send that may have left stays saved when $name', () async {
      final send = _Send();
      final outcome = await send.run(error: error);
      expect(outcome, isA<SwapSignedDepositSent>());
      expect(
        send.recorded.single.status,
        SwapDepositBroadcastStatus.broadcastUnknown,
      );
      expect(send.recorded.single.txHash, 'deposit-txid');
      // Freeing its inputs could pay the order twice.
      expect(send.steps, ['send', 'record']);
      send.expectSaved();
    });
  }

  test('a refusal before submission leaves nothing saved', () async {
    final send = _Send();
    const refused = SwapHardwareBroadcastResult(
      txHash: 'deposit-txid',
      status: 'expired',
      message: 'Too close to the network upgrade',
    );
    final outcome = await send.run(result: refused);
    expect((outcome as SwapSignedDepositNotSent).refusal, same(refused));
    expect(send.recorded, isEmpty);
    send.expectUnsent();
  });

  test('an answer this build cannot read counts as maybe sent', () async {
    final send = _Send();
    final outcome = await send.run(
      result: const SwapHardwareBroadcastResult(
        txHash: '',
        status: 'something_new',
      ),
    );
    expect(outcome, isA<SwapSignedDepositSent>());
    expect(
      send.recorded.single.status,
      SwapDepositBroadcastStatus.broadcastUnknown,
    );
    send.expectSaved();
  });

  test('a deposit whose order cannot be saved is not sent', () async {
    final send = _Send()..store.failSaves = true;
    final outcome = await send.run();
    expect((outcome as SwapSignedDepositNotSent).error, isA<StateError>());
    expect(send.steps, ['release']);
    send.expectUnsent();
  });

  test('a deposit past its deadline is not sent', () async {
    final send = _Send(
      order: _order.copyWith(
        depositDeadline: DateTime.now().subtract(const Duration(seconds: 1)),
      ),
    );
    final outcome = await send.run();
    expect(
      (outcome as SwapSignedDepositNotSent).error,
      isA<SwapDepositDeadlinePassed>(),
    );
    expect(send.steps, ['release']);
    send.expectUnsent();
  });

  test('a sent deposit whose result cannot be recorded stays saved', () async {
    final send = _Send();
    final outcome = await send.run(recordError: StateError('disk full'));
    expect(outcome, isA<SwapSignedDepositSent>());
    send.expectSaved();
  });

  test('dropping one order keeps the others saved', () async {
    final send = _Send();
    final other = SwapIntentRecord.fromIntent(
      _order.copyWith(id: 'order-0', depositTxHash: 'other-txid'),
    );
    send.store.records = [other];
    final notifier = send.container.read(swapStateProvider.notifier);
    await notifier.saveHardwareDepositBeforeSending(
      intent: send.order,
      txid: 'deposit-txid',
    );
    expect(send.store.records.map((record) => record.id), [
      'order-1',
      'order-0',
    ]);
    await notifier.dropUnsentHardwareDeposit(
      intent: send.order,
      txid: 'deposit-txid',
    );
    expect(send.store.records.single.id, 'order-0');
  });

  test('closing the page drops only its own unsent order', () async {
    final send = _Send();
    final notifier = send.container.read(swapStateProvider.notifier);
    notifier.clearPendingHardwareSigningIntent('another-order');
    expect(send.state.pendingHardwareSigningIntent, isNotNull);
    notifier.clearPendingHardwareSigningIntent(send.order.id);
    expect(send.state.pendingHardwareSigningIntent, isNull);
  });
}

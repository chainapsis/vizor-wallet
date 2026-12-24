import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import '../../integration_test/support/regtest_progress.dart';
import '../../integration_test/support/regtest_rpc_client.dart';

const _walletId =
    '00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff';
const _nodeId =
    'ffeeddccbbaa99887766554433221100ffeeddccbbaa99887766554433221100';

class _Node extends RegtestRpcClient {
  _Node(this.mempool);

  final Future<List<String>> Function() mempool;
  final calls = <String>[];

  @override
  Future<T> rpc<T>(String method, [List<Object?> params = const []]) async {
    calls.add(method);
    return (await mempool()) as T;
  }

  @override
  Future<void> mine(int blocks) async {
    calls.add('mine $blocks');
  }
}

void main() {
  test(
    'mines immediately when the wallet transaction is already accepted',
    () async {
      final node = _Node(() async => [_nodeId]);
      await node.mineAfterMempool(10, walletTxidHex: _walletId);
      expect(node.calls, ['getrawmempool', 'mine 10']);
    },
  );

  test('an unrelated transaction cannot trigger early mining', () async {
    final responses = [
      [_walletId],
      [_walletId, _nodeId.toUpperCase()],
    ];
    final node = _Node(() async => responses.removeAt(0));
    await node.mineAfterMempool(10, walletTxidHex: _walletId);
    expect(node.calls, ['getrawmempool', 'getrawmempool', 'mine 10']);
  });

  test('a missing transaction fails without advancing the chain', () async {
    final node = _Node(() async => []);
    await expectLater(
      node.mineAfterMempool(
        10,
        walletTxidHex: _walletId,
        timeout: const Duration(milliseconds: 30),
      ),
      throwsA(
        isA<TimeoutException>().having(
          (e) => e.message,
          'message',
          contains('missing'),
        ),
      ),
    );
    expect(node.calls, everyElement('getrawmempool'));
  });

  testWidgets('a late RPC result cannot start mining after timeout', (
    tester,
  ) async {
    final pending = Completer<List<String>>();
    final node = _Node(() => pending.future);
    final check = expectLater(
      node.mineAfterMempool(10, walletTxidHex: _walletId),
      throwsA(
        isA<TimeoutException>().having(
          (e) => e.message,
          'message',
          contains('getrawmempool'),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 31));
    await check;
    pending.complete([_nodeId]);
    await tester.pump();
    expect(node.calls, ['getrawmempool']);
  });

  testWidgets('a stuck history read reports the operation at its deadline', (
    tester,
  ) async {
    final pending = Completer<void>();
    final check = expectLater(
      observeRegtestStep(
        'getTransactionHistory',
        pending.future,
        timeout: const Duration(seconds: 45),
      ),
      throwsA(
        isA<TimeoutException>().having(
          (e) => e.message,
          'message',
          contains('getTransactionHistory'),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 45));
    await check;
    expect(pending.isCompleted, isFalse);
    pending.complete();
  });
}

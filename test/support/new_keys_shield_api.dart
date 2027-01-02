import 'dart:async';
import 'dart:typed_data';

import 'package:zcash_wallet/src/rust/api/sync.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';

/// The calls that shield with a Keystone after NU9, when it approves a request
/// of its own and there is no PCZT.
mixin NewKeysShieldApi on RustLibApi {
  /// The only reply that answers the request.
  static const reply = [9, 8, 7];

  /// Every reply that the app checked.
  final checkedReplies = <List<int>>[];

  /// The replies that the app sent a transaction with.
  final finishedReplies = <List<int>>[];

  /// What `createShieldTransparentPczt` returns then.
  final newKeysShield = ShieldTransparentPcztResult(
    proposalId: BigInt.from(78),
    feeZatoshi: BigInt.from(64400),
    shieldedZatoshi: BigInt.from(935600),
    needsSaplingParams: false,
  );

  @override
  Future<void> crateApiPoolMigrationSetIronwoodRecoveryPrompt({
    required BigInt proposalId,
    required String sendFlowId,
    required FutureOr<bool> Function() confirmPublic,
  }) async {}

  @override
  Future<Uint8List?> crateApiSyncBonsaiKeystoneSignRequest({
    required String dbPath,
    required String lightwalletdUrl,
    required BigInt proposalId,
    required String sendFlowId,
    Uint8List? signedPczt,
  }) async => Uint8List.fromList([5]);

  @override
  Future<void> crateApiSyncBonsaiKeystoneCheckReply({
    required BigInt proposalId,
    required String sendFlowId,
    required List<int> reply,
  }) async {
    checkedReplies.add(List.of(reply));
    if (reply.first != NewKeysShieldApi.reply.first) {
      throw StateError('Another reply');
    }
  }

  @override
  Future<ExecuteProposalResult> crateApiSyncBonsaiKeystoneFinish({
    required String dbPath,
    required String lightwalletdUrl,
    required BigInt proposalId,
    required String sendFlowId,
    required List<int> signedPczt,
    Uint8List? paymentPczt,
  }) async {
    finishedReplies.add(List.of(signedPczt));
    return const ExecuteProposalResult(
      txids: 'cd',
      status: 'broadcasted',
      broadcastedCount: 1,
      totalCount: 1,
      notices: [],
    );
  }
}

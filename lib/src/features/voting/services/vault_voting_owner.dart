import 'dart:typed_data';

import '../../../rust/api/sync.dart';
import '../../../rust/api/vault_batch.dart';
import '../../../rust/api/vault_send.dart';
import '../../../rust/api/vault_voting.dart';
import '../../../rust/wallet/vault/voting.dart';

/// The shared QR page owns this handle until it exits. Voting only accepts
/// signatures into the sidecar. Submission always uses the round session.
final class VaultVotingOwner implements VaultPayment {
  VaultVotingOwner(this.native, this.current, this.onClose);
  final VaultVoting native;
  final bool Function() current;
  final void Function() onClose;
  VotingFailure? failure;
  Future<void>? _closing;

  Future<T> _run<T>(Future<T> Function() operation) async {
    try {
      if (!current() || _closing != null) throw VotingFailure.closed;
      return await operation();
    } on VotingFailure catch (error) {
      failure = error;
      rethrow;
    }
  }

  @override
  Future<VaultRoundPlan> request() => _run(native.request);

  @override
  Future<bool> accept({
    required VaultRoundTransport transport,
    Uint8List? response,
  }) => _run(() {
    if (response == null) throw VotingFailure.response;
    return native.accept(response: response);
  });

  @override
  Future<void> cancel() => _closing ??= _retire();

  Future<void> _retire() async {
    try {
      await native.cancel();
    } finally {
      native.dispose();
      onClose();
    }
  }

  @override
  bool get isDisposed => native.isDisposed;
  @override
  void dispose() {
    if (!isDisposed) {
      native.dispose();
      onClose();
    }
  }

  @override
  Future<StoreAndBroadcastPcztsResult> broadcast({
    required String lightwalletdUrl,
    String? spendParamsPath,
    String? outputParamsPath,
  }) => throw UnsupportedError('Voting delegates through its round session.');

  @override
  Future<StoreAndBroadcastPcztsResult> broadcastDeposit({
    required String lightwalletdUrl,
    String? spendParamsPath,
    String? outputParamsPath,
    required String intentId,
  }) => throw UnsupportedError('Voting is not a deposit.');

  @override
  Future<IronwoodMigrationResult> completeMigration({
    required String lightwalletdUrl,
  }) => throw UnsupportedError('Voting does not perform migrations.');

  @override
  Future<List<VaultPreparedTransaction>> preparedTransactions() =>
      throw UnsupportedError('Voting does not prepare payments.');

  @override
  String migrationRequestId() =>
      throw UnsupportedError('Voting does not perform migrations.');
}

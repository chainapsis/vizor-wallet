import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/sync_provider.dart';
import '../../../rust/api/sync.dart' as rust;
import '../../../rust/api/vault_send.dart';
import '../../../rust/wallet/vault/qr_transport.dart';
import '../../ledger/services/ledger_operation_lifecycle.dart';
import '../../ledger/services/ledger_signed_operation_service.dart';
import '../../send/services/send_flow.dart'
    show discardSendProposal, prepareKeystoneSignRequest;

/// Owns only the process-scoped reservation. Signed checkpoints and submitted
/// transactions keep Rust's durable ownership even after this surface closes.
///
/// Keystone and Ledger prepare a shielding PCZT; Vault opens a stored shield
/// as one Vault payment ([openVault], [broadcastVault]). After NU9 a Keystone
/// approves [keystoneRequest] and there is no PCZT. Either way every
/// wallet mutation runs under the same [LedgerOperationLifecycle] lease, so
/// wallet deletion waits for it, and [close] releases what was prepared.
class HardwareShieldingSession {
  HardwareShieldingSession({
    required this.accountUuid,
    required this.sync,
    required this.lifecycle,
  });

  factory HardwareShieldingSession.forRef(WidgetRef ref, String accountUuid) =>
      HardwareShieldingSession(
        accountUuid: accountUuid,
        sync: ref.read(syncProvider.notifier),
        lifecycle: ref.read(ledgerOperationLifecycleProvider),
      );

  final String accountUuid;
  final SyncNotifier sync;
  final LedgerOperationLifecycle lifecycle;
  late final String flowId = newLedgerSignedOperationId(
    kind: LedgerSignedOperationKind.shield,
    accountUuid: accountUuid,
  );
  Future<rust.ShieldTransparentPcztResult>? _creation;
  rust.ShieldTransparentPcztResult? _prepared;
  Future<void>? _checkpoint;
  Future<Object>? _broadcast;
  Future<VaultPayment>? _vaultOpen;
  BigInt? _vaultProposal;
  VaultPayment? _vaultPayment;
  Future<bool>? _cleanup;
  bool _closed = false;
  bool _durable = false;
  String? _dbPath;
  String? _network;

  Future<rust.ShieldTransparentPcztResult> prepare({
    required String dbPath,
    required String lightwalletdUrl,
    required String network,
  }) {
    if (_closed) return Future.error(StateError('Shielding was cancelled.'));
    if (_creation != null && (dbPath != _dbPath || network != _network)) {
      return Future.error(StateError('The shielding wallet changed.'));
    }
    _dbPath = dbPath;
    _network = network;
    return _creation ??= lifecycle.run(() async {
      final prepared = await rust.createShieldTransparentPczt(
        dbPath: dbPath,
        lightwalletdUrl: lightwalletdUrl,
        network: network,
        accountUuid: accountUuid,
        sendFlowId: flowId,
      );
      _prepared = prepared;
      return prepared;
    });
  }

  /// What the Keystone signs for what [prepare] reserved.
  Future<Uint8List> keystoneRequest(
    WidgetRef ref, {
    required String lightwalletdUrl,
  }) async {
    final prepared = _prepared;
    final dbPath = _dbPath;
    if (_closed || prepared == null || dbPath == null) {
      throw StateError('Shielding reservation is unavailable.');
    }
    if (prepared.pcztBytes case final pczt?) {
      return rust.redactPcztForSigner(pcztBytes: pczt);
    }
    final request = await prepareKeystoneSignRequest(
      ref,
      proposalId: prepared.proposalId,
      sendFlowId: flowId,
      accountUuid: accountUuid,
      dbPath: dbPath,
      lightwalletdUrl: lightwalletdUrl,
    );
    return request ?? (throw StateError('Nothing for the Keystone to approve'));
  }

  /// Throws if the Keystone's scanned [reply] doesn't answer
  /// [keystoneRequest]. A signed PCZT is only checked by [broadcast].
  Future<void> checkKeystoneReply(Uint8List reply) async {
    final prepared = _prepared;
    if (prepared == null || prepared.pcztBytes != null) return;
    await rust.bonsaiKeystoneCheckReply(
      proposalId: prepared.proposalId,
      sendFlowId: flowId,
      reply: reply,
    );
  }

  /// Stores Vault's shield proposal and opens it as one Vault payment, for
  /// `signWithVault`'s opener.
  Future<VaultPayment> openVault({
    required String dbPath,
    required String lightwalletdUrl,
    required String network,
    required VaultRequestQrProfile qrProfile,
  }) {
    if (_closed) return Future.error(StateError('Shielding was cancelled.'));
    if (_vaultOpen != null) {
      return Future.error(StateError('The Vault shield is already open.'));
    }
    _dbPath = dbPath;
    _network = network;
    return _vaultOpen = lifecycle.run(() async {
      final proposal = _vaultProposal = await rust.proposeVaultShield(
        dbPath: dbPath,
        network: network,
        accountUuid: accountUuid,
        sendFlowId: flowId,
      );
      return _vaultPayment = await prepareVaultPayment(
        dbPath: dbPath,
        network: network,
        lightwalletdUrl: lightwalletdUrl,
        accountUuid: accountUuid,
        proposalId: proposal,
        sendFlowId: flowId,
        qrProfile: qrProfile,
      );
    });
  }

  /// Sends the signed Vault shield. A failed send keeps the payment, so a
  /// retry sends the same signatures again.
  Future<rust.StoreAndBroadcastPcztsResult> broadcastVault({
    required String lightwalletdUrl,
    required String network,
  }) {
    final payment = _vaultPayment;
    if (_closed || payment == null || network != _network) {
      return Future.error(StateError('Shielding reservation is unavailable.'));
    }
    final broadcast = lifecycle.run(
      () => payment.broadcast(lightwalletdUrl: lightwalletdUrl),
    );
    _broadcast = broadcast;
    return broadcast;
  }

  Future<void> checkpoint(Future<void> Function() save) {
    if (_closed) return Future.error(StateError('Shielding was cancelled.'));
    return _checkpoint = lifecycle.run(() async {
      await save();
      _durable = true;
    });
  }

  /// Sends what the device signed. Without a PCZT, [signatures] is the
  /// Keystone's reply and [proofs] is ignored.
  Future<rust.ExtractAndBroadcastPcztResult> broadcast({
    required String dbPath,
    required String lightwalletdUrl,
    required String network,
    required List<int> proofs,
    required List<int> signatures,
    String? spendParamsPath,
    String? outputParamsPath,
  }) {
    final prepared = _prepared;
    if (_closed ||
        prepared == null ||
        dbPath != _dbPath ||
        network != _network) {
      return Future.error(StateError('Shielding reservation is unavailable.'));
    }
    final broadcast = lifecycle.run(() async {
      if (prepared.pcztBytes == null) {
        final sent = await rust.bonsaiKeystoneFinish(
          dbPath: dbPath,
          lightwalletdUrl: lightwalletdUrl,
          proposalId: prepared.proposalId,
          sendFlowId: flowId,
          signedPczt: signatures,
        );
        return rust.ExtractAndBroadcastPcztResult(
          txid: sent.txids,
          status: sent.status,
          message: sent.message,
          notices: sent.notices,
        );
      }
      final result = await rust.storeAndBroadcastSignedPcztsForProposal(
        dbPath: dbPath,
        lightwalletdUrl: lightwalletdUrl,
        network: network,
        proposalId: prepared.proposalId,
        sendFlowId: flowId,
        pcztWithProofs: [Uint8List.fromList(proofs)],
        pcztWithSignatures: [Uint8List.fromList(signatures)],
        spendParamsPath: spendParamsPath,
        outputParamsPath: outputParamsPath,
      );
      return rust.ExtractAndBroadcastPcztResult(
        txid: result.txids,
        status: result.status,
        message: result.message,
        notices: result.notices,
      );
    });
    _broadcast = broadcast;
    return broadcast;
  }

  Future<bool> close() {
    _closed = true;
    return _cleanup ??= _release().then((released) {
      if (!released) _cleanup = null;
      return released;
    });
  }

  Future<bool> _release() async {
    // Disposal can precede a late creator/checkpoint completion. Wait for its
    // ownership decision rather than losing the returned reservation handle.
    try {
      await _creation;
    } catch (_) {}
    try {
      await _vaultOpen;
    } catch (_) {}
    try {
      await _checkpoint;
    } catch (_) {}
    try {
      await _broadcast;
    } catch (_) {}
    if (_durable) return true;
    final proposalId = _prepared?.proposalId ?? _vaultProposal;
    if (proposalId == null) return true;
    try {
      return await lifecycle.run(
        () => discardSendProposal(
          payment: _vaultPayment,
          proposalId: proposalId,
          sendFlowId: flowId,
          logContext: 'HardwareShielding',
          syncNotifier: sync,
          accountUuid: accountUuid,
        ),
      );
    } catch (_) {
      // A wallet mutation may already be draining accepted work. Do not open
      // its database after deletion; Rust's shutdown/startup recovery owns it.
      return false;
    }
  }
}

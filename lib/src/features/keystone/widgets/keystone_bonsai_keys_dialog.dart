import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/zcash/quantum_safe_tip_retry.dart';
import '../../../core/widgets/untranslated_details.dart';
import '../../../providers/quantum_safe_discovery_provider.dart';
import '../../../providers/receive_address_provider.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/keystone.dart' as rust_keystone;
import '../../../rust/api/sync.dart' as rust_sync;
import '../../send/screens/keystone_send_scan_screen.dart';
import '../services/keystone_qr_config.dart';
import 'keystone_pczt_qr_stage.dart';

/// Gets the Quantum-Safe receiver keys a Keystone account needs from the
/// device. Each round shows a key request QR, scans the device's reply and
/// stores its keys, until discovery and the next receive address have every
/// key they need. Returns false if the user closes the dialog first.
Future<bool> shareKeystoneBonsaiKeys(
  BuildContext context,
  String accountUuid,
) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final first = await _keyRequest(container, accountUuid);
  if (first != null) {
    if (!context.mounted) return false;
    final shared = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          _KeystoneBonsaiKeysDialog(accountUuid: accountUuid, first: first),
    );
    if (shared != true) return false;
    // The dialog closes once discovery has every key, so the stored
    // Quantum-Safe balance is complete. Show it without waiting for a block.
    unawaited(container.read(syncProvider.notifier).refreshAfterSend());
  }
  // A Receive screen still open below may hold the missing-keys error.
  container.invalidate(bonsaiReceiveAddressProvider(accountUuid));
  return true;
}

/// The UR parts of the account's next key request, or null when it has every
/// key it needs. The request runs discovery, so a block that lands meanwhile
/// syncs the wallet and asks again.
Future<List<String>?> _keyRequest(
  ProviderContainer container,
  String accountUuid,
) async {
  final endpoint = await container
      .read(rpcEndpointFailoverProvider.notifier)
      .ensureReady();
  final dbPath = await container.read(quantumSafeWalletDbPathProvider)();
  final request = await retryAfterQuantumSafeTipRace(
    () => rust_sync.bonsaiKeystoneKeyRequest(
      dbPath: dbPath,
      network: endpoint.networkName,
      lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
      accountUuid: accountUuid,
    ),
    catchUp: () => container
        .read(syncProvider.notifier)
        .catchUpToTip(accountUuid: accountUuid),
  );
  if (request == null) return null;
  return rust_keystone.encodePcztUrParts(
    pcztBytes: request,
    maxFragmentLen: BigInt.from(keystoneQrFragmentLength),
  );
}

class _KeystoneBonsaiKeysDialog extends ConsumerStatefulWidget {
  const _KeystoneBonsaiKeysDialog({
    required this.accountUuid,
    required this.first,
  });

  final String accountUuid;
  final List<String> first;

  @override
  ConsumerState<_KeystoneBonsaiKeysDialog> createState() =>
      _KeystoneBonsaiKeysDialogState();
}

class _KeystoneBonsaiKeysDialogState
    extends ConsumerState<_KeystoneBonsaiKeysDialog> {
  late List<String> _urParts = widget.first;
  var _working = false;
  String? _error;

  Future<void> _scan() async {
    final reply = await context.push<List<int>>(
      '/send/keystone/scan',
      extra: const KeystoneSendScanArgs(),
    );
    if (reply == null || !mounted) return;
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      final container = ProviderScope.containerOf(context, listen: false);
      final endpoint = await ref
          .read(rpcEndpointFailoverProvider.notifier)
          .ensureReady();
      await rust_sync.bonsaiKeystoneProvision(
        dbPath: await ref.read(quantumSafeWalletDbPathProvider)(),
        network: endpoint.networkName,
        accountUuid: widget.accountUuid,
        reply: reply,
      );
      final next = await _keyRequest(container, widget.accountUuid);
      if (!mounted) return;
      if (next == null) {
        Navigator.of(context).pop(true);
        return;
      }
      setState(() {
        _urParts = next;
        _working = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _working = false;
        _error = error.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    return AlertDialog(
      title: Text(context.l10n.keystoneBonsaiKeysTitle),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(context.l10n.keystoneBonsaiKeysBody),
            const SizedBox(height: 16),
            KeystonePcztQrStage(
              phase: _working
                  ? KeystonePcztQrStagePhase.working
                  : KeystonePcztQrStagePhase.ready,
              urParts: _urParts,
              error: null,
            ),
            if (error != null) ...[
              const SizedBox(height: 12),
              Text(context.l10n.keystoneBonsaiKeysFailed),
              UntranslatedDetailsButton(details: error),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(context.l10n.commonCancel),
        ),
        TextButton(
          key: const ValueKey('keystone_bonsai_keys_scan'),
          onPressed: _working ? null : _scan,
          child: Text(context.l10n.keystoneBonsaiKeysScan),
        ),
      ],
    );
  }
}

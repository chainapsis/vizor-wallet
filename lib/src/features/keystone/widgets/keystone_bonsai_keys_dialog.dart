import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/app_security_provider.dart';
import '../../send/services/quantum_safe_operation_lifecycle.dart';
import 'mobile_keystone_pczt_signing_flow.dart';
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
  if (!context.mounted || !_active(container, accountUuid)) return false;
  if (first != null) {
    final shared = kAppFormFactor == AppFormFactor.mobile
        ? await Navigator.of(context, rootNavigator: true).push<bool>(
            MaterialPageRoute(
              builder: (_) => _KeystoneBonsaiKeysDialog(
                accountUuid: accountUuid,
                first: first,
              ),
            ),
          )
        : await showDialog<bool>(
            context: context,
            barrierDismissible: false,
            builder: (_) => _KeystoneBonsaiKeysDialog(
              accountUuid: accountUuid,
              first: first,
            ),
          );
    if (shared != true ||
        !context.mounted ||
        !_active(container, accountUuid)) {
      return false;
    }
    // The dialog closes once discovery has every key, so the stored
    // Quantum-Safe balance is complete. Show it without waiting for a block.
    unawaited(container.read(syncProvider.notifier).refreshAfterSend());
  }
  // A Receive screen still open below may hold the missing-keys error.
  container.invalidate(bonsaiReceiveAddressProvider(accountUuid));
  return true;
}

bool _active(ProviderContainer container, String uuid) {
  final account = container.read(accountProvider).value?.activeAccount;
  return account?.uuid == uuid &&
      account?.isKeystone == true &&
      !container.read(appSecurityProvider).requiresUnlock;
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
  if (!_active(container, accountUuid)) {
    throw StateError('Keystone account changed');
  }
  final request = await container
      .read(quantumSafeOperationLifecycleProvider)
      .run(
        () => retryAfterQuantumSafeTipRace(
          () => rust_sync.bonsaiKeystoneKeyRequest(
            dbPath: dbPath,
            network: endpoint.networkName,
            lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
            accountUuid: accountUuid,
          ),
          catchUp: () => container
              .read(syncProvider.notifier)
              .catchUpToTip(accountUuid: accountUuid),
        ),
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
    await _accept(reply);
  }

  Future<void> _accept(List<int> reply) async {
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      final container = ProviderScope.containerOf(context, listen: false);
      final endpoint = await ref
          .read(rpcEndpointFailoverProvider.notifier)
          .ensureReady();
      final path = await container.read(quantumSafeWalletDbPathProvider)();
      if (!mounted) return;
      if (!_active(container, widget.accountUuid)) {
        Navigator.of(context).pop(false);
        return;
      }
      await ref
          .read(quantumSafeOperationLifecycleProvider)
          .run(
            () => rust_sync.bonsaiKeystoneProvision(
              dbPath: path,
              network: endpoint.networkName,
              accountUuid: widget.accountUuid,
              reply: reply,
            ),
          );
      if (!mounted) return;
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
    if (kAppFormFactor == AppFormFactor.mobile) {
      final l = context.l10n;
      return MobileKeystonePcztSigningFlow(
        key: ObjectKey(_urParts),
        title: l.keystoneBonsaiKeysTitle,
        description: l.keystoneBonsaiKeysBody,
        scanCaption: l.keystoneBonsaiKeysScan,
        readingSignatureLabel: l.commonLoadingDots,
        unexpectedUrMessage: l.keystoneBonsaiKeysBody,
        failedTitle: l.keystoneBonsaiKeysFailed,
        keyPrefix: 'keystone_bonsai_keys',
        onCancel: () => Navigator.of(context).pop(false),
        preparePczt: (_, _) async => MobileKeystonePcztSigningPayload(
          urParts: _urParts,
          pcztWithProofs: Future.value(const []),
        ),
        onSigned: (_, _, _, reply) async {
          await _accept(reply);
          if (mounted && _error != null) {
            throw StateError('Key provisioning failed');
          }
        },
        recoverSignedCallbackErrorInScanner: true,
        friendlyError: (_) => l.keystoneBonsaiKeysFailed,
      );
    }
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

class KeystoneKeyRequestButton extends StatefulWidget {
  const KeystoneKeyRequestButton({
    super.key,
    required this.accountUuid,
    this.onShared,
  });
  final VoidCallback? onShared;
  final String accountUuid;

  @override
  State<KeystoneKeyRequestButton> createState() =>
      _KeystoneKeyRequestButtonState();
}

class _KeystoneKeyRequestButtonState extends State<KeystoneKeyRequestButton> {
  bool _busy = false;
  Future<void> _request() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final shared = await shareKeystoneBonsaiKeys(context, widget.accountUuid);
      if (mounted && shared) widget.onShared?.call();
    } catch (_) {
      if (mounted) showAppToast(context, context.l10n.keystoneBonsaiKeysFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Center(
    child: AppButton(
      onPressed: _busy ? null : _request,
      constrainContent: true,
      growWithContent: true,
      child: Text(
        context.l10n.keystoneBonsaiKeysTitle,
        textAlign: TextAlign.center,
      ),
    ),
  );
}

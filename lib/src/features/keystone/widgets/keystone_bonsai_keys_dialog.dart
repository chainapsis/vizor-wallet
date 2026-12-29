import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../core/zcash/quantum_safe_tip_retry.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/app_security_provider.dart';
import '../../../providers/quantum_safe_discovery_provider.dart';
import '../../../providers/receive_address_provider.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/keystone.dart' as rust_keystone;
import '../../../rust/api/sync.dart' as rust_sync;
import '../../send/screens/keystone_send_scan_screen.dart';
import '../../send/services/quantum_safe_operation_lifecycle.dart';
import '../services/keystone_qr_config.dart';
import 'keystone_public_key_request.dart';
import 'mobile_keystone_pczt_signing_flow.dart';

final keystoneBonsaiKeyRequestProvider = Provider((_) => _keyRequest);

/// Gets the Quantum-Safe receiver keys a Keystone account needs from the
/// device. Each round shows a key request QR, scans the device's reply and
/// stores its keys, until discovery and the next receive address have every
/// key they need. Returns false if the user closes the dialog first.
Future<bool> shareKeystoneBonsaiKeys(
  BuildContext context,
  String accountUuid,
) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final route = ModalRoute.of(context);
  final router = GoRouter.maybeOf(context);
  final location = router?.state.uri;
  final first = await container.read(keystoneBonsaiKeyRequestProvider)(
    container,
    accountUuid,
  );
  if (!context.mounted || !_active(container, accountUuid)) return false;
  if (first != null) {
    // Discovery can outlive the page that requested it. Home in particular
    // stays mounted behind pushed routes and in inactive navigation tabs.
    if (route?.isCurrent == false || router?.state.uri != location) {
      return false;
    }
    final shared = await _askForKeys(context, (
      accountUuid: accountUuid,
      first: first,
      answer: (reply) => _provision(container, accountUuid, reply),
    ));
    if (!shared || !context.mounted || !_active(container, accountUuid)) {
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

/// The request for a Keystone account's new keys, or null once the wallet has
/// them.
final keystoneNewKeysRequestProvider =
    FutureProvider.family<List<int>?, String>(
      (ref, accountUuid) async => rust_sync.keystoneNewKeysRequest(
        dbPath: await ref.read(quantumSafeWalletDbPathProvider)(),
        network: ref.read(rpcEndpointFailoverProvider).current.networkName,
        accountUuid: accountUuid,
      ),
    );

/// Whether the active account is a Keystone that still has to share its new
/// keys. Until then the wallet can't see what the account holds at them.
final keystoneNewKeysMissingProvider = Provider.autoDispose<bool>((ref) {
  final account = ref.watch(
    accountProvider.select((state) => state.value?.activeAccount),
  );
  if (account == null || !account.isKeystone) return false;
  final upgraded = ref.watch(
    syncProvider.select(
      (state) =>
          (state.value ?? SyncState()).scopedToAccount(account.uuid).oldKeys !=
          null,
    ),
  );
  return upgraded &&
      ref.watch(keystoneNewKeysRequestProvider(account.uuid)).value != null;
});

/// Gets a Keystone account's new keys, which its key switches and later
/// payments need. The device shares them in one round, and the wallet asks
/// only once. Returns false if the user closes the dialog first.
Future<bool> shareKeystoneNewKeys(
  BuildContext context,
  String accountUuid,
) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final requestProvider = keystoneNewKeysRequestProvider(accountUuid);
  final request = await container.read(requestProvider.future);
  if (request == null) return true;
  final first = await _qrParts(request);
  if (!context.mounted || !_active(container, accountUuid)) return false;
  return _askForKeys(context, (
    accountUuid: accountUuid,
    first: first,
    answer: (reply) async {
      await container
          .read(quantumSafeOperationLifecycleProvider)
          .run(
            () async => rust_sync.storeKeystoneNewKeys(
              dbPath: await container.read(quantumSafeWalletDbPathProvider)(),
              network: container
                  .read(rpcEndpointFailoverProvider)
                  .current
                  .networkName,
              accountUuid: accountUuid,
              reply: reply,
            ),
          );
      container.invalidate(requestProvider);
      // Finds what the account already holds at its new keys.
      container.read(syncProvider.notifier).startSync();
      return null;
    },
  ));
}

/// Shows the requests until the device has answered the last one, or the user
/// closes them.
Future<bool> _askForKeys(
  BuildContext context,
  KeystoneKeyRequestArgs args,
) async {
  final shared = kAppFormFactor == AppFormFactor.mobile
      ? await context.push<bool>('/keystone/share-keys', extra: args)
      : await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (_) => KeystoneBonsaiKeysDialog(args: args),
        );
  return shared == true;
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
  return request == null ? null : _qrParts(request);
}

Future<List<String>> _qrParts(List<int> request) =>
    rust_keystone.encodePcztUrParts(
      pcztBytes: request,
      maxFragmentLen: BigInt.from(keystoneQrFragmentLength),
    );

/// Stores the vault keys in [reply] and returns the next request, or null when
/// the account has every key it needs.
Future<List<String>?> _provision(
  ProviderContainer container,
  String accountUuid,
  List<int> reply,
) async {
  final endpoint = await container
      .read(rpcEndpointFailoverProvider.notifier)
      .ensureReady();
  final dbPath = await container.read(quantumSafeWalletDbPathProvider)();
  await container
      .read(quantumSafeOperationLifecycleProvider)
      .run(
        () => rust_sync.bonsaiKeystoneProvision(
          dbPath: dbPath,
          network: endpoint.networkName,
          accountUuid: accountUuid,
          reply: reply,
        ),
      );
  return container.read(keystoneBonsaiKeyRequestProvider)(
    container,
    accountUuid,
  );
}

/// The first request for an account's keys, and what to do with a reply. It
/// returns the next request, or null after the last one.
typedef KeystoneKeyRequestArgs = ({
  String accountUuid,
  List<String> first,
  Future<List<String>?> Function(List<int> reply) answer,
});

class KeystoneBonsaiKeysDialog extends ConsumerStatefulWidget {
  const KeystoneBonsaiKeysDialog({super.key, required this.args});

  final KeystoneKeyRequestArgs args;

  @override
  ConsumerState<KeystoneBonsaiKeysDialog> createState() =>
      _KeystoneBonsaiKeysDialogState();
}

class _KeystoneBonsaiKeysDialogState
    extends ConsumerState<KeystoneBonsaiKeysDialog> {
  late List<String> _urParts = widget.args.first;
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
      if (!_active(container, widget.args.accountUuid)) {
        Navigator.of(context).pop(false);
        return;
      }
      final next = await widget.args.answer(reply);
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
    final account = ref.watch(accountProvider).value?.activeAccount;
    return KeystonePublicKeyRequest(
      account: account?.uuid == widget.args.accountUuid ? account : null,
      urParts: _urParts,
      working: _working,
      error: _error,
      onCancel: () => Navigator.of(context).pop(false),
      onScan: _scan,
    );
  }
}

class KeystoneKeyRequestButton extends StatefulWidget {
  const KeystoneKeyRequestButton({
    super.key,
    required this.accountUuid,
    this.onShared,
  }) : _receive = false;
  const KeystoneKeyRequestButton.receive({super.key, required this.accountUuid})
    : _receive = true,
      onShared = null;

  final bool _receive;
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
  Widget build(BuildContext context) {
    if (widget._receive) {
      const mobile = kAppFormFactor == AppFormFactor.mobile;
      return AppButton(
        size: mobile ? AppButtonSize.large : AppButtonSize.mediumLarge,
        height: mobile ? 44 : 36,
        iconGap: mobile ? null : 0,
        contentPadding: mobile
            ? const EdgeInsets.symmetric(horizontal: 8)
            // Stands in for the 1.5px border a disabled button drops.
            : _busy
            ? const EdgeInsets.symmetric(horizontal: 12 + 1.5)
            : null,
        constrainContent: true,
        growWithContent: true,
        leading: const AppIcon(AppIcons.keystoneScan, size: 16),
        onPressed: _busy ? null : _request,
        child: Text(
          context.l10n.keystoneBonsaiShare,
          textAlign: TextAlign.center,
        ),
      );
    }
    return Center(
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
}

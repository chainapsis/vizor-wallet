import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../providers/account_initialization_provider.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/quantum_safe_discovery_provider.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/keystone.dart' as rust_keystone;
import '../../../rust/api/sync.dart' as rust_sync;
import '../../../rust/wallet/keystone.dart' show KeystoneAccountInfo;
import '../../onboarding/mobile/mobile_keystone_scan_card.dart';
import '../../send/screens/keystone_send_scan_screen.dart';
import '../../send/services/quantum_safe_operation_lifecycle.dart';

/// Whether the wallet lacks the new keys of a Keystone account.
final keystoneNewKeysLookupProvider = FutureProvider.autoDispose
    .family<bool, String>(
      (ref, accountUuid) async => rust_sync.keystoneNewKeysMissing(
        dbPath: await ref.read(quantumSafeWalletDbPathProvider)(),
        network: ref.read(rpcEndpointFailoverProvider).current.networkName,
        accountUuid: accountUuid,
      ),
    );

/// Whether the active account is a Keystone whose new keys the wallet lacks
/// once NU9 is active. Until it has them it can't see what the account holds
/// at its new addresses.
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
      (ref.watch(keystoneNewKeysLookupProvider(account.uuid)).value ?? false);
});

/// Reads the active account's new keys from the connect code on its Keystone,
/// and looks for what the account holds at them.
Future<void> scanKeystoneNewKeys(BuildContext context) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final accountUuid = container.read(accountProvider).value?.activeAccountUuid;
  if (accountUuid == null) return;

  /// Returns false if the code isn't this account's, or has no new keys.
  Future<bool> store(List<KeystoneAccountInfo> accounts) => container
      .read(quantumSafeOperationLifecycleProvider)
      .run(
        () async => rust_sync.storeKeystoneNewKeys(
          dbPath: await container.read(quantumSafeWalletDbPathProvider)(),
          network: container
              .read(rpcEndpointFailoverProvider)
              .current
              .networkName,
          accountUuid: accountUuid,
          accounts: accounts,
        ),
      );

  final Object? stored;
  if (kAppFormFactor == AppFormFactor.mobile) {
    stored = await showAppMobileSheet<bool>(
      context: context,
      builder: (sheet) => MobileKeystoneAccountsScanCard(
        caption: sheet.l10n.keySwitchScanKeysHint,
        onClose: () => Navigator.of(sheet).pop(),
        onAccounts: (accounts) async {
          final found = await store(accounts);
          if (!sheet.mounted) return null;
          if (!found) return sheet.l10n.keySwitchScanKeysMismatch;
          Navigator.of(sheet).pop(true);
          return null;
        },
      ),
    );
  } else {
    stored = await context.push<List<int>>(
      '/send/keystone/scan',
      extra: KeystoneSendScanArgs.accounts(
        check: (cbor) async {
          final accounts = await rust_keystone.decodeAccountsFromCbor(
            cbor: cbor,
          );
          if (!await store(accounts)) {
            throw StateError('The code has no new keys for this account');
          }
        },
      ),
    );
  }
  if (stored == null) return;
  container.invalidate(keystoneNewKeysLookupProvider(accountUuid));
  // The balance leaves out what the new addresses hold until those are
  // scanned, so Home says that it looks for them, as after a restore.
  container.read(accountInitializationProvider.notifier)
    ..remove(accountUuid)
    ..register(accountUuid, AccountInitializationKind.newKeys);
  container.read(syncProvider.notifier).startSync();
}

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../main.dart' show log;
import '../../../providers/account_provider.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import '../../../rust/api/vault_send.dart';
import '../../send/widgets/vault_sign_dialog.dart';
import 'ironwood_migration_service.dart';

/// The Vault migration request could not be released; it and its inputs stay
/// locked until a retry or restart. Shown as the Keystone cancel failure is.
class VaultMigrationCancelFailed implements Exception {
  const VaultMigrationCancelFailed(this.cause);

  final Object cause;

  @override
  String toString() => 'VaultMigrationCancelFailed: $cause'; // l10n-ignore: log text
}

/// Signs the approved Immediate migration with the account's Vizor Vault and
/// sends it.
///
/// Returns null when the signing round ended without a signature; the
/// migration request and its inputs are released by then, inside the
/// account's operation queue. When that release fails it throws
/// [VaultMigrationCancelFailed]. A failed send releases them too, so the next
/// attempt prepares a fresh request. A preparation failure (upgrade hold,
/// changed plan, a migration already in progress) is rethrown so the review
/// shows it.
Future<rust_sync.IronwoodMigrationResult?> runVaultImmediateMigration(
  WidgetRef ref, {
  required String accountUuid,
  required rust_sync.OrchardMigrationImmediatePlan plan,
}) async {
  final service = ref.read(ironwoodMigrationServiceProvider);
  Object? preparation;
  StackTrace? preparationStack;
  VaultPayment? opened;
  final payment = await ref.read(vaultSignerProvider)(
    ref,
    accountUuid: accountUuid,
    valid: () =>
        ref.read(accountProvider).value?.activeAccountUuid == accountUuid,
    open: (profile) async {
      try {
        return opened = await service.prepareVaultImmediateMigration(
          accountUuid: accountUuid,
          approvedPlan: plan,
          qrProfile: profile,
        );
      } catch (error, stack) {
        preparation = error;
        preparationStack = stack;
        rethrow;
      }
    },
  );
  if (payment == null) {
    final error = preparation;
    if (error != null) Error.throwWithStackTrace(error, preparationStack!);
    final owner = opened;
    if (owner != null) {
      // The signing page's own cancel is best effort; this one is ordered with
      // the account's other migration work and reports its failure, as
      // Keystone's cancel does.
      try {
        await service.discardVaultImmediateMigration(
          accountUuid: accountUuid,
          payment: owner,
        );
      } catch (error) {
        throw VaultMigrationCancelFailed(error);
      }
    }
    return null;
  }
  try {
    return await service.completeVaultImmediateMigration(
      accountUuid: accountUuid,
      payment: payment,
    );
  } catch (_) {
    try {
      // Refused only while a send is in flight; that send keeps the inputs.
      await service.discardVaultImmediateMigration(
        accountUuid: accountUuid,
        payment: payment,
      );
    } catch (error) {
      log(
        'VaultImmediateMigration: release after a failed send failed: $error',
      );
    }
    rethrow;
  }
}

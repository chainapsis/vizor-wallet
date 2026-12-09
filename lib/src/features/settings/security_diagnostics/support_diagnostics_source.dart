import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/storage/wallet_paths.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/enhance_pir_provider.dart';
import '../../../providers/network_privacy_provider.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../providers/wallet_provider.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import 'install_integrity_client.dart';
import 'security_diagnostics_report.dart';

/// Where the support diagnostics page reads its values. Tests and previews
/// replace it; the default reads the running wallet.
class SupportDiagnosticsSource {
  const SupportDiagnosticsSource({
    this.installIntegrity = const InstallIntegrityClient(),
  });

  final InstallIntegrityClient installIntegrity;

  Future<InstallIntegrity?> install() => installIntegrity.read();

  /// A page of the active account's sends, newest first; [beforeTxidHex]
  /// continues after that send.
  Future<rust_sync.SecurityDiagnostics> sends(
    WidgetRef ref, {
    String? beforeTxidHex,
  }) async => rust_sync.getSecurityDiagnostics(
    dbPath: await getWalletDbPath(),
    network: ref.read(rpcEndpointProvider).networkName,
    accountUuid: _account(ref),
    beforeTxidHex: beforeTxidHex,
  );

  Future<rust_sync.SecurityDiagnosticUnminedSends> unminedSends(
    WidgetRef ref,
  ) async => rust_sync.getSecurityDiagnosticUnminedSends(
    dbPath: await getWalletDbPath(),
    network: ref.read(rpcEndpointProvider).networkName,
    accountUuid: _account(ref),
  );

  Future<rust_sync.WalletBalance> balance(WidgetRef ref) async =>
      rust_sync.getBalance(
        dbPath: await getWalletDbPath(),
        network: ref.read(rpcEndpointProvider).networkName,
        accountUuid: _account(ref),
      );

  Future<SupportDiagnosticsMigration> migration(WidgetRef ref) async {
    final status = await rust_sync.getOrchardMigrationStatus(
      dbPath: await getWalletDbPath(),
      network: ref.read(rpcEndpointProvider).networkName,
      accountUuid: _account(ref),
    );
    return SupportDiagnosticsMigration(
      phase: status.phase,
      pendingTxCount: status.pendingTxCount,
      confirmedTxCount: status.confirmedTxCount,
      totalCount: status.totalCount,
    );
  }

  SupportDiagnosticsSync sync(WidgetRef ref) {
    final state = ref.read(syncProvider).value;
    if (state == null) {
      return const SupportDiagnosticsSync(
        phase: 'unknown',
        isSyncing: false,
        isComplete: false,
        scannedHeight: 0,
        chainTipHeight: 0,
        percentage: 0,
      );
    }
    return SupportDiagnosticsSync(
      phase: state.phase,
      isSyncing: state.isSyncing,
      isComplete: state.isSyncComplete,
      scannedHeight: state.scannedHeight,
      chainTipHeight: state.chainTipHeight,
      percentage: state.percentage,
      lastStartedAt: state.lastSyncStartedAt,
      lastCompletedAt: state.lastSyncCompletedAt,
      lastFailedAt: state.lastSyncFailedAt,
      failure: state.failure?.kind.name,
    );
  }

  SupportDiagnosticsAccount account(WidgetRef ref) {
    final account = ref.read(accountProvider).value?.activeAccount;
    return SupportDiagnosticsAccount(
      kind:
          account?.hardwareSignerKind?.name ??
          (account?.isHardware == true ? 'hardware' : 'software'),
      birthdayHeight: account?.birthdayHeight,
      fromWalletLink: account?.walletLinkSourceAccountUuid != null,
    );
  }

  SupportDiagnosticsNetwork network(WidgetRef ref) {
    final endpoint = ref.read(rpcEndpointProvider);
    final privacy = ref.read(networkPrivacyProvider);
    bool? privateQueries;
    try {
      privateQueries = ref.read(enhancePirProvider);
    } catch (_) {
      privateQueries = null;
    }
    return SupportDiagnosticsNetwork(
      networkName: endpoint.networkName,
      serverPresetId: endpoint.presetId,
      torEnabled: privacy.torEnabled,
      torStatus: privacy.status.name,
      privateQueries: privateQueries,
    );
  }

  static String _account(WidgetRef ref) {
    final account = ref.read(walletProvider).value?.activeAccountUuid;
    if (account == null) throw StateError('No active account');
    return account;
  }
}

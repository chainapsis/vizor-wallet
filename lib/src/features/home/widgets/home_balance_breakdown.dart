import '../../../providers/rpc_endpoint_provider.dart';
import '../../quantum_safe/quantum_safe_hardware.dart';
import '../../../providers/post_quantum_activation_provider.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/formatting/zec_amount.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/sync_provider.dart';
import '../services/transparent_balance_display.dart';

/// Whether Home shows the Post-quantum row: NU8 with an active
/// supported account.
bool homeShowsQuantumSafe(WidgetRef ref) {
  final account = ref.watch(accountProvider).value?.activeAccount;
  return ref.watch(postQuantumActiveProvider) &&
      quantumSafeAccountSupported(
        account,
        ref.watch(bonsaiHardwareEnabledProvider),
        networkName: ref.watch(
          rpcEndpointProvider.select((endpoint) => endpoint.networkName),
        ),
      );
}

SyncState? _vaultAccount(WidgetRef ref) {
  if (!homeShowsQuantumSafe(ref)) return null;
  final account = ref.watch(accountProvider).value?.activeAccountUuid;
  final sync = ref.watch(syncProvider).value;
  return sync?.accountUuid == account ? sync : null;
}

/// Home and the Vault overview share one presentation snapshot.
BigInt? homeQuantumSafeTotal(WidgetRef ref) =>
    _vaultAccount(ref)?.homeBalances.vault;

/// Deposits still indexing or confirming. A reservation is not an incoming payment.
BigInt? vaultConfirming(WidgetRef ref) =>
    _vaultAccount(ref)?.homeHoldings?.quantumSafeConfirming;

/// Action availability and transfer forms use the unadjusted account read.
BigInt? vaultAccountTotal(WidgetRef ref) =>
    _vaultAccount(ref)?.displayQuantumSafeTotalBalance;

/// Whether Home's Send opens the vault's Send: the account's balance is known,
/// nothing is Shielded or transparent, and the vault holds funds. Ordinary Send
/// spends only Shielded, so a vault-only wallet would have nothing to send.
bool homeSendsFromVault(WidgetRef ref, SyncState sync) =>
    sync.hasDisplayBalance &&
    sync.displayShieldedBalance <= BigInt.zero &&
    (TransparentBalanceDisplay.of(sync).amount ?? BigInt.zero) <= BigInt.zero &&
    (homeQuantumSafeTotal(ref) ?? BigInt.zero) > BigInt.zero;

/// Last confirmed available funds for presentation. A snapshot never authorizes
/// spending; Max and proposals re-establish the live scan and PQ index.
BigInt? homeQuantumSafeAvailable(WidgetRef ref, BigInt? total) {
  if (total == null) return null;
  return ref.watch(syncProvider).value?.displayQuantumSafeBalance;
}

/// Confirmed Quantum-Safe holdings not currently spendable; null when unknown.
BigInt? homeQuantumSafeUnspendable(BigInt? total, BigInt? available) =>
    available == null
    ? null
    : (total! > available ? total - available : BigInt.zero);

/// A pool amount in a breakdown row: `—` when unknown, masked in privacy mode.
String homeBreakdownAmount(BigInt? value, {required bool privacyModeEnabled}) =>
    value == null
    ? '—'
    : hideAmountIfPrivacyMode(
        ZecAmount.fromZatoshi(
          value,
        ).compactBalancePretty(denomStyle: ZecDenomStyle.upper).toString(),
        privacyModeEnabled: privacyModeEnabled,
      );

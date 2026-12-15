import '../../../providers/post_quantum_activation_provider.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/formatting/zec_amount.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../quantum_safe/quantum_safe_hardware.dart';

/// Whether Home shows the Post-quantum row: NU8 with an active account that
/// can hold Quantum-Safe funds (see [quantumSafeAccountSupported]).
// TODO(bonsai-merge): owners to confirm which hardware vault actions to show.
bool homeShowsQuantumSafe(WidgetRef ref) =>
    ref.watch(postQuantumActiveProvider) &&
    quantumSafeAccountSupported(
      ref.watch(accountProvider).value?.activeAccount,
      ref.watch(bonsaiHardwareEnabledProvider),
    );

/// The active account's Quantum-Safe total when Home shows it and an
/// account-scoped read exists. Null when unknown, never zero.
BigInt? homeQuantumSafeTotal(WidgetRef ref) {
  if (!homeShowsQuantumSafe(ref)) return null;
  final account = ref.watch(accountProvider).value?.activeAccountUuid;
  final sync = ref.watch(syncProvider).value;
  return sync != null &&
          sync.accountUuid == account &&
          sync.displayQuantumSafeTotalBalance != null
      ? sync.displayQuantumSafeTotalBalance
      : null;
}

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

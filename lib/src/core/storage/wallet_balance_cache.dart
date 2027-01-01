import 'dart:convert';

import '../../rust/api/balance_cache.dart' as rust_cache;
import '../../features/quantum_safe/post_quantum_native.dart' as rust_sync;

/// A complete PQ read retained for presentation, never spending authority.
class QuantumSafeBalanceSnapshot {
  const QuantumSafeBalanceSnapshot({
    required this.total,
    required this.spendable,
    required this.tipHeight,
  });
  final BigInt total;
  final BigInt spendable;
  final int tipHeight;

  static QuantumSafeBalanceSnapshot? fromBalance(
    rust_sync.WalletBalance balance, {
    int minimumTipHeight = 0,
  }) {
    final total = balance.quantumSafeTotal;
    final spendable = balance.quantumSafeSpendable;
    if (total == null ||
        spendable == null ||
        balance.pendingSpendableTipHeight < minimumTipHeight) {
      return null;
    }
    return QuantumSafeBalanceSnapshot(
      total: total,
      spendable: spendable,
      tipHeight: balance.pendingSpendableTipHeight,
    );
  }

  Map<String, dynamic> encode() => {
    'total': total.toString(),
    'spendable': spendable.toString(),
    'tipHeight': tipHeight,
  };
  static QuantumSafeBalanceSnapshot? decode(Object? value) {
    if (value == null) return null;
    try {
      final map = value as Map<String, dynamic>;
      final total = BigInt.parse(map['total'] as String);
      final spendable = BigInt.parse(map['spendable'] as String);
      final tip = map['tipHeight'] as int;
      if (total.isNegative ||
          spendable.isNegative ||
          spendable > total ||
          total > BigInt.from(2100000000000000) ||
          tip < 0 ||
          tip > 0xffffffff) {
        return null;
      }
      return QuantumSafeBalanceSnapshot(
        total: total,
        spendable: spendable,
        tipHeight: tip,
      );
    } catch (_) {
      return null;
    }
  }
}

/// A previous accepted read, for display only. Restoring this never establishes
/// current spendability, sync completion, or transparent authority.
class CachedWalletBalance {
  const CachedWalletBalance(this.balance, this.savedAt, {this.quantumSafe});

  final rust_sync.WalletBalance balance;
  final DateTime savedAt;
  final QuantumSafeBalanceSnapshot? quantumSafe;

  String encode() => jsonEncode({
    'version': 1,
    if (quantumSafe != null) 'quantumSafe': quantumSafe!.encode(),
    if (balance.vaultHome?.quantumSafe != null) ...{
      'homeIronwood': balance.vaultHome!.ironwood.toString(),
      'homeTransparent': balance.vaultHome!.transparent?.toString(),
      'homeVault': balance.vaultHome!.quantumSafe.toString(),
      if (balance.vaultHome!.quantumSafeConfirming case final confirming?)
        'homeVaultConfirming': confirming.toString(),
    },
    'savedAt': savedAt.millisecondsSinceEpoch,
    'transparentAuthority': balance.transparentAuthority.name,
    'transparentLastKnown': balance.transparentLastKnown?.toString(),
    'transparentStop': balance.transparentStop?.name,
    'transparentPrivate': balance.transparentPrivate,
    'transparent': balance.transparent.toString(),
    'sapling': balance.sapling.toString(),
    'orchard': balance.orchard.toString(),
    'ironwood': balance.ironwood.toString(),
    'transparentLocked': balance.transparentLocked.toString(),
    'saplingLocked': balance.saplingLocked.toString(),
    'orchardLocked': balance.orchardLocked.toString(),
    'ironwoodLocked': balance.ironwoodLocked.toString(),
    'transparentPending': balance.transparentPending.toString(),
    'saplingPending': balance.saplingPending.toString(),
    'orchardPending': balance.orchardPending.toString(),
    'ironwoodPending': balance.ironwoodPending.toString(),
    'changePendingConfirmation': balance.changePendingConfirmation.toString(),
    'valuePendingSpendability': balance.valuePendingSpendability.toString(),
    'uneconomicValue': balance.uneconomicValue.toString(),
    'spendable': balance.spendable.toString(),
    'locked': balance.locked.toString(),
    'total': balance.total.toString(),
  });

  static CachedWalletBalance? decode(String payload) {
    try {
      final data = jsonDecode(payload) as Map<String, dynamic>;
      if (data['version'] != 1) return null;
      BigInt amount(String key) {
        final value = BigInt.parse(data[key] as String);
        if (value.isNegative || value > BigInt.from(2100000000000000)) {
          throw const FormatException('Invalid cached amount');
        }
        return value;
      }

      final quantum = QuantumSafeBalanceSnapshot.decode(data['quantumSafe']);
      final home = data.containsKey('homeVault') && quantum != null
          ? rust_sync.VaultHomeBalance(
              ironwood: amount('homeIronwood'),
              transparent: data['homeTransparent'] == null
                  ? null
                  : amount('homeTransparent'),
              quantumSafe: amount('homeVault'),
              quantumSafeConfirming: data['homeVaultConfirming'] == null
                  ? null
                  : amount('homeVaultConfirming'),
            )
          : null;
      final balance = rust_sync.WalletBalance(
        vaultHome: home,
        availability: rust_sync.WalletBalanceAvailability.available,
        transparentAuthority: rust_sync.TransparentBalanceAuthority.values
            .byName(data['transparentAuthority'] as String),
        transparentLastKnown: data['transparentLastKnown'] == null
            ? null
            : amount('transparentLastKnown'),
        transparentStop: data['transparentStop'] == null
            ? null
            : rust_sync.TransparentStopReason.values.byName(
                data['transparentStop'] as String,
              ),
        transparentPrivate: data['transparentPrivate'] as bool,
        transparent: amount('transparent'),
        sapling: amount('sapling'),
        orchard: amount('orchard'),
        ironwood: amount('ironwood'),
        transparentLocked: amount('transparentLocked'),
        saplingLocked: amount('saplingLocked'),
        orchardLocked: amount('orchardLocked'),
        ironwoodLocked: amount('ironwoodLocked'),
        transparentPending: amount('transparentPending'),
        saplingPending: amount('saplingPending'),
        orchardPending: amount('orchardPending'),
        ironwoodPending: amount('ironwoodPending'),
        changePendingConfirmation: amount('changePendingConfirmation'),
        pendingSpendable: const [],
        pendingSpendableTipHeight: 0,
        valuePendingSpendability: amount('valuePendingSpendability'),
        uneconomicValue: amount('uneconomicValue'),
        // Summed again: a payload saved by an older build counts Sapling here.
        spendable: amount('orchard') + amount('ironwood'),
        locked: amount('locked'),
        total: [
          for (final pool in const ['transparent', 'orchard', 'ironwood'])
            amount(pool) + amount('${pool}Locked') + amount('${pool}Pending'),
        ].reduce((sum, pool) => sum + pool),
      );
      return CachedWalletBalance(
        balance,
        DateTime.fromMillisecondsSinceEpoch(
          data['savedAt'] as int,
          isUtc: true,
        ),
        quantumSafe: quantum,
      );
    } catch (_) {
      // A cache from a future version or a damaged row must not block unlock.
      return null;
    }
  }
}

Future<CachedWalletBalance?> readCachedWalletBalance({
  required String dbPath,
  required String network,
  required String accountUuid,
}) async {
  final payload = await rust_cache.loadBalanceCache(
    dbPath: dbPath,
    network: network,
    accountUuid: accountUuid,
  );
  return payload == null ? null : CachedWalletBalance.decode(payload);
}

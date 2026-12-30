import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/storage/wallet_paths.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../rust/api/pool_migration.dart' as native;
import '../models/pool_crossing.dart';

/// The native check covers every account, including notes hidden from the
/// active account's spendable balance. It opens no channel for an empty pool.
final noteRecoveryProvider =
    NotifierProvider<NoteRecovery, Map<PoolCrossing, int>>(NoteRecovery.new);

class NoteRecoveryUnavailable implements Exception {
  const NoteRecoveryUnavailable();
}

bool shouldPrepareNotes({
  required bool completed,
  required bool startedFromCompletedSync,
  required bool hasNewTx,
}) => completed || (startedFromCompletedSync && hasNewTx);

/// One job per pool. A review joins its pool immediately, independently of
/// the other pool. Closing the review leaves the wallet's download running.
class NoteRecovery extends Notifier<Map<PoolCrossing, int>> {
  final _running = <PoolCrossing, Future<void>>{};
  final _downloads = <PoolCrossing>{};
  final _again = <PoolCrossing>{};
  int _epoch = 0;

  @override
  Map<PoolCrossing, int> build() {
    ref.onDispose(() {
      ++_epoch;
      if (_downloads.isNotEmpty) cancelDownloads();
    });
    return const {};
  }

  void cancelDownloads() => native.cancelNoteRecovery();

  Stream<int> download(PoolCrossing crossing, String path) {
    final endpoint = ref.read(rpcEndpointFailoverProvider).current;
    return native.prepareNoteRecovery(
      dbPath: path,
      network: endpoint.networkName,
      lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
      crossing: crossing.id,
      generation: native.noteRecoveryGeneration(),
    );
  }

  Future<String> walletPath() => getWalletDbPath();

  void afterScan() {
    for (final crossing in PoolCrossing.introduced) {
      if (_running.containsKey(crossing)) {
        // Another scan may have found an older note or rewound the tree.
        _again.add(crossing);
      } else {
        // A server without a recovery index must never fail ordinary sync.
        unawaited(
          prepare(crossing).onError<NoteRecoveryUnavailable>((_, _) {}),
        );
      }
    }
  }

  Future<void> prepare(PoolCrossing crossing) =>
      _running.putIfAbsent(crossing, () => _run(crossing, _epoch));

  Future<void> _run(PoolCrossing crossing, int epoch) async {
    try {
      final path = await walletPath();
      do {
        if (epoch != _epoch) throw const NoteRecoveryUnavailable();
        _again.remove(crossing);
        final blocks = download(crossing, path);
        _downloads.add(crossing);
        state = {...state, crossing: 0};
        await for (final count in blocks) {
          if (epoch == _epoch) state = {...state, crossing: count};
        }
        if (epoch != _epoch) throw const NoteRecoveryUnavailable();
      } while (_again.contains(crossing));
    } catch (_) {
      // Keep server details and wallet data out of UI and logs.
      throw const NoteRecoveryUnavailable();
    } finally {
      _downloads.remove(crossing);
      _running.remove(crossing);
      _again.remove(crossing);
      if (ref.mounted) state = {...state}..remove(crossing);
    }
  }

  /// Drain native readers before changing the route or replacing the wallet.
  Future<void> stop() async {
    if (_running.isEmpty) return;
    ++_epoch;
    if (_downloads.isNotEmpty) cancelDownloads();
    await Future.wait([
      for (final job in _running.values)
        job.onError<NoteRecoveryUnavailable>((_, _) {}),
    ]);
  }
}

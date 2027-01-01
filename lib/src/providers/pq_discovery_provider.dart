import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../main.dart' show log;
import '../app_bootstrap.dart';
import '../core/config/pq_discovery_mode.dart';
import '../core/storage/app_secure_store.dart';
import '../rust/api/sync.dart' as rust_sync;
import 'sync_provider.dart';

export '../core/config/pq_discovery_mode.dart';

/// Whether this build has PQ payments, and so the setting. Overridable in tests.
final pqDiscoveryAvailableProvider = Provider<bool>((ref) {
  final boot = ref.watch(appBootstrapProvider);
  return boot.canStartDiscovery && supportsPqDiscovery(boot.network);
});

/// Applies a mode to later syncs. Overridable in tests.
final pqDiscoverySinkProvider = Provider<void Function(PqDiscoveryMode)>(
  (_) => applyPqDiscoveryMode,
);

/// Gives Rust the mode. It scans until told otherwise.
void applyPqDiscoveryMode(PqDiscoveryMode mode) => rust_sync.setPqDiscoveryMode(
  mode: switch (mode) {
    PqDiscoveryMode.scanning => rust_sync.ApiPqDiscoveryMode.scanning,
    PqDiscoveryMode.pir => rust_sync.ApiPqDiscoveryMode.pir,
    PqDiscoveryMode.both => rust_sync.ApiPqDiscoveryMode.both,
  },
);

/// The user's choice for this wallet. It is stored with the wallet's other
/// data, apart for each network, so a reset returns to scanning: a restored
/// wallet then finds everything.
class PqDiscoveryNotifier extends Notifier<PqDiscoveryMode> {
  PqDiscoveryNotifier() : _store = AppSecureStore.instance;

  PqDiscoveryNotifier.testing({required AppSecureStore store}) : _store = store;

  final AppSecureStore _store;

  @override
  PqDiscoveryMode build() => ref.watch(pqDiscoveryAvailableProvider)
      ? ref.watch(appBootstrapProvider).pqDiscoveryMode!
      : PqDiscoveryMode.scanning;

  /// Saves the mode, then starts a sync in it. A failed save changes nothing.
  Future<void> set(PqDiscoveryMode mode) async {
    if (mode == state || !ref.read(pqDiscoveryAvailableProvider)) return;
    await _store.writePlain(kPqDiscoveryModeKey, mode.name);
    if (!ref.mounted) return;
    ref.read(pqDiscoverySinkProvider)(mode);
    state = mode;
    // The running sync would finish in the mode in which it began.
    unawaited(
      ref.read(syncProvider.notifier).restartSync().catchError((Object error) {
        log('PQ discovery: could not restart the sync: $error');
      }),
    );
  }

  /// Call after a wallet reset deleted the saved choice.
  void clearAfterWalletReset() {
    if (state == PqDiscoveryMode.scanning) return;
    ref.read(pqDiscoverySinkProvider)(PqDiscoveryMode.scanning);
    state = PqDiscoveryMode.scanning;
  }
}

final pqDiscoveryProvider =
    NotifierProvider<PqDiscoveryNotifier, PqDiscoveryMode>(
      PqDiscoveryNotifier.new,
    );

/// Overridable in tests; production reads what the last sync kept in memory.
final pqDiscoveryStatusReaderProvider =
    Provider<rust_sync.ApiPqDiscoveryStatus Function()>(
      (_) => rust_sync.pqDiscoveryStatus,
    );

/// What to tell the user about the last private search.
enum PqDiscoveryNotice {
  /// It failed in PIR mode, so newer PQ payments can be missing.
  incomplete,

  /// It worked in PIR mode, but the server lacks recent blocks that the wallet has, so PQ
  /// payments in them can be missing.
  behind,

  /// It failed in the mode that also scans, so nothing is missing.
  notCompared,

  /// The server and the scan disagree.
  differs,
}

/// How many blocks the server may trail the wallet without a notice. A healthy server is always a
/// few behind, since it publishes each block after it was mined.
const kPqDiscoveryAllowedLag = 5;

final pqDiscoveryNoticeProvider = Provider.autoDispose<PqDiscoveryNotice?>((
  ref,
) {
  final mode = ref.watch(pqDiscoveryProvider);
  if (!mode.pirEnabled) return null;
  // Read again as syncs progress and end. The comparison runs after a sync reports completion.
  ref.watch(syncEndsProvider);
  final (_, scannedHeight) = ref.watch(
    syncProvider.select((s) => (s.value?.isSyncing, s.value?.scannedHeight)),
  );
  final status = ref.watch(pqDiscoveryStatusReaderProvider)();
  if (status.differences > 0) return PqDiscoveryNotice.differs;
  if (status.failed) {
    return mode.scanningEnabled
        ? PqDiscoveryNotice.notCompared
        : PqDiscoveryNotice.incomplete;
  }
  final searchedTo = status.searchedTo;
  if (mode.scanningEnabled || searchedTo == null || scannedHeight == null) {
    return null;
  }
  return scannedHeight - searchedTo > kPqDiscoveryAllowedLag
      ? PqDiscoveryNotice.behind
      : null;
});

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zcash_wallet/src/providers/post_quantum_activation_provider.dart';
import 'package:zcash_wallet/src/providers/post_quantum_intro_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/features/home/services/home_displayed_balance.dart';
import 'package:zcash_wallet/src/features/quantum_safe/post_quantum_native.dart'
    as pq;
import '../fakes/fake_sync_notifier.dart';

void main() {
  test(
    'NU8 entries open at the actual tip, not the next send target',
    () async {
      final sync = FakeSyncNotifier(
        SyncState(chainTipHeight: 999, scannedHeight: 999),
      );
      final container = ProviderContainer(
        overrides: [
          postQuantumScheduleProvider.overrideWithValue(1000),
          syncProvider.overrideWith(() => sync),
        ],
      );
      addTearDown(container.dispose);
      await container.read(syncProvider.future);
      expect(container.read(postQuantumActiveProvider), isFalse);
      sync.emit(
        SyncState(chainTipHeight: 1000, scannedHeight: 999, isSyncing: true),
      );
      expect(container.read(postQuantumActiveProvider), isTrue);
      sync.emit(SyncState(chainTipHeight: 999, scannedHeight: 999));
      expect(container.read(postQuantumActiveProvider), isFalse);
    },
  );
  test('intro completion survives a new provider container', () async {
    SharedPreferences.setMockInitialValues({});
    final first = ProviderContainer();
    expect(await first.read(postQuantumIntroProvider.future), false);
    await first.read(postQuantumIntroProvider.notifier).complete();
    first.dispose();
    final second = ProviderContainer();
    addTearDown(second.dispose);
    expect(await second.read(postQuantumIntroProvider.future), true);
  });
  // TODO(bonsai-merge): owners to choose the Home balance headline (shielded
  // only vs total). Until then Home shows the total of every pool.
  test('the Home total adds Shielded, Transparent and Post-quantum', () {
    final sync = SyncState(
      displayShieldedBalance: BigInt.from(100),
      transparentBalance: BigInt.from(200),
      quantumSafeTotalBalance: BigInt.from(300),
    );
    expect(
      homeDisplayedTotalBalance(
        sync,
        ironwoodOnly: false,
        quantumSafeTotal: BigInt.from(300),
      ),
      BigInt.from(600),
    );
  });
  test('Post-quantum native capability is included in testnet builds', () {
    expect(pq.postQuantumBackendAvailable, isTrue);
  });
}

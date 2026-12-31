import 'package:zcash_wallet/src/providers/pq_discovery_provider.dart';

/// Keeps the choice in memory, without storage, Rust or a sync.
class FakePqDiscoveryNotifier extends PqDiscoveryNotifier {
  FakePqDiscoveryNotifier([this.initial = PqDiscoveryMode.scanning]);

  final PqDiscoveryMode initial;

  @override
  PqDiscoveryMode build() => initial;

  @override
  Future<void> set(PqDiscoveryMode mode) async => state = mode;
}

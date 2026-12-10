import 'package:zcash_wallet/src/providers/swap_storefront_allowlist_provider.dart';

class FakeSwapStorefrontAllowlist extends SwapStorefrontAllowlistNotifier {
  FakeSwapStorefrontAllowlist([this.initial = const {'USA', 'NZL'}]);

  final Set<String> initial;
  int builds = 0;

  @override
  Set<String> build() {
    builds++;
    return initial;
  }

  void replace(Set<String> countries) => state = Set.unmodifiable(countries);
}

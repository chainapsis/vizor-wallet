import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import '../src/providers/enhance_pir_provider.dart';
import '../src/providers/wallet_pir_latency_provider.dart';
import '../src/providers/wallet_pir_server_provider.dart';
import '../src/services/wallet_pir/wallet_pir_config.dart';
import '../src/services/wallet_pir/wallet_pir_latency.dart';

/// Local-only preview. No server, storage or wallet access.
const _a = 'https://pir.northstar.example';
const _b = 'https://pir.juniper.example';
const _c = 'https://pir.lakeview.example';
const _samples = {
  _a: WalletPirPingSample.available(Duration(milliseconds: 42)),
  _b: WalletPirPingSample.available(Duration(milliseconds: 87)),
  _c: WalletPirPingSample.incompatible(),
};

class _Resolver extends RustWalletPirConfigResolver {
  @override
  String normalizeCustomServer(String baseUrl) {
    if (!baseUrl.startsWith('https://')) throw const FormatException();
    return baseUrl;
  }
}

class PreviewPirServers extends WalletPirServerNotifier {
  WalletPirServerState _snapshot({String? preset, String? custom}) =>
      WalletPirServerState(
        source: 'https://config.example',
        preference: custom != null
            ? WalletPirPreference.custom(WalletPirCustomServer(custom))
            : preset != null
            ? WalletPirPreference.preset(preset)
            : const WalletPirPreference.automatic(),
        activeBaseUrl: custom ?? preset ?? _a,
        samples: _samples,
        checked: true,
        config: WalletPirConfigView(
          scope: 'example',
          snapshotJson: '{}',
          servers: const [
            WalletPirServerOption(label: 'Northstar', baseUrl: _a),
            WalletPirServerOption(label: 'Juniper', baseUrl: _b),
            WalletPirServerOption(label: 'Lakeview', baseUrl: _c),
          ],
          selectionState: WalletPirSelectionState.kept,
          selectedBaseUrl: preset,
        ),
      );

  @override
  Future<WalletPirServerState> build() async => _snapshot();

  @override
  Future<void> refreshAutomatically() async {}

  @override
  Future<void> selectServer(String baseUrl) async {
    state = AsyncData(_snapshot(preset: baseUrl));
  }

  @override
  Future<void> selectCustomServer(String input) async {
    state = AsyncData(_snapshot(custom: input));
  }

  @override
  Future<void> selectAutomatic() async {
    state = AsyncData(_snapshot());
  }

  List<Override> overrides({
    bool? enabled = true,
    bool swap = false,
    VoidCallback? onProbe,
  }) => [
    walletPirServerProvider.overrideWith(() => this),
    walletPirConfigResolverProvider.overrideWithValue(_Resolver()),
    walletPirServerProbeProvider.overrideWithValue((url, cancel) async {
      onProbe?.call();
      return _samples[url] ?? const WalletPirPingSample.unavailable();
    }),
    walletPirRouteProvider.overrideWith(
      (ref) => ref.watch(privateQueriesControlEnabledProvider) || swap
          ? false
          : null,
    ),
    swapRecoveryUsesServerProvider.overrideWith((_) async => swap),
    if (enabled != null)
      privateQueriesControlEnabledProvider.overrideWithValue(enabled),
    enhancePirAvailableProvider.overrideWithValue(true),
  ];
}

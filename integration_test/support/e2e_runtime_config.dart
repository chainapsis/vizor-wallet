import 'dart:convert';
import 'dart:io';

import 'package:zcash_wallet/src/core/config/network_config.dart';
import 'package:zcash_wallet/src/rust/api/simple.dart' as rust_simple;

const _controlUrl = String.fromEnvironment('ZCASH_E2E_CONTROL_URL');
const _defaultScenario = String.fromEnvironment('ZCASH_E2E_SCENARIO');
const _defaultLightwalletdUrl = String.fromEnvironment(
  'ZCASH_E2E_LIGHTWALLETD_URL',
  defaultValue: 'http://127.0.0.1:9067',
);
const _defaultZcashdRpcUrl = String.fromEnvironment(
  'ZCASH_E2E_ZCASHD_RPC_URL',
  defaultValue: 'http://127.0.0.1:18232',
);
const _defaultDriverUrl = String.fromEnvironment(
  'ZCASH_E2E_DRIVER_URL',
  defaultValue: 'http://127.0.0.1:39068',
);
const _defaultBirthdayHeight = int.fromEnvironment('ZCASH_E2E_BIRTHDAY_HEIGHT');
const _defaultNu8Height = int.fromEnvironment(
  'ZCASH_REGTEST_NU8_ACTIVATION_HEIGHT',
  defaultValue: 0xFFFFFFFF,
);
const _defaultPqHeight = int.fromEnvironment(
  'ZCASH_REGTEST_PQ_ACTIVATION_HEIGHT',
  defaultValue: 0xFFFFFFFF,
);

/// Per-run configuration delivered by the local E2E control server so a single
/// prebuilt app binary can execute different scenarios and regtest backends
/// (Zakura, Zebra) — including NU6.3, NU7, and NU8/Bonsai activation schedules
/// — without recompiling.
class E2eRuntimeConfig {
  const E2eRuntimeConfig({
    required this.scenario,
    required this.backend,
    required this.nu63Height,
    required this.nu7Height,
    required this.nu8Height,
    required this.pqHeight,
    required this.birthdayHeight,
    required this.lightwalletdUrl,
    required this.zcashdRpcUrl,
    required this.driverUrl,
    this.extra = const {},
  });

  final String scenario;
  final String backend;
  final int nu63Height;
  final int nu7Height;
  final int nu8Height;
  final int pqHeight;
  final int birthdayHeight;
  final String lightwalletdUrl;
  final String zcashdRpcUrl;
  final String driverUrl;
  final Map<String, Object?> extra;

  static Future<E2eRuntimeConfig> load() async {
    final controlUrl = _controlUrl.trim();
    if (controlUrl.isEmpty) {
      return const E2eRuntimeConfig(
        scenario: _defaultScenario,
        backend: 'compile-time',
        nu63Height: kZcashRegtestIronwoodActivationHeight,
        nu7Height: kZcashRegtestNu7ActivationHeight,
        nu8Height: _defaultNu8Height,
        pqHeight: _defaultPqHeight,
        birthdayHeight: _defaultBirthdayHeight,
        lightwalletdUrl: _defaultLightwalletdUrl,
        zcashdRpcUrl: _defaultZcashdRpcUrl,
        driverUrl: _defaultDriverUrl,
      );
    }

    final uri = Uri.parse(controlUrl).resolve('/config');
    final client = HttpClient();
    try {
      final request = await client.getUrl(uri);
      final response = await request.close();
      final body = await utf8.decoder.bind(response).join();
      if (response.statusCode != HttpStatus.ok) {
        throw StateError(
          'E2E control server $uri failed: HTTP ${response.statusCode} $body',
        );
      }
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, Object?>) {
        throw StateError('E2E control server returned non-object JSON: $body');
      }
      final nu8Height =
          (decoded['nu8_height'] as num?)?.toInt() ?? _defaultNu8Height;
      final pqHeight =
          (decoded['pq_height'] as num?)?.toInt() ??
          (nu8Height != 0xFFFFFFFF ? nu8Height : _defaultPqHeight);
      return E2eRuntimeConfig(
        scenario: (decoded['scenario'] as String? ?? _defaultScenario).trim(),
        backend: (decoded['backend'] as String? ?? 'unknown').trim(),
        nu63Height:
            (decoded['nu63_height'] as num?)?.toInt() ??
            kZcashRegtestIronwoodActivationHeight,
        nu7Height:
            (decoded['nu7_height'] as num?)?.toInt() ??
            kZcashRegtestNu7ActivationHeight,
        nu8Height: nu8Height,
        pqHeight: pqHeight,
        birthdayHeight:
            (decoded['birthday_height'] as num?)?.toInt() ??
            _defaultBirthdayHeight,
        lightwalletdUrl:
            (decoded['lightwalletd_url'] as String? ?? _defaultLightwalletdUrl)
                .trim(),
        zcashdRpcUrl:
            (decoded['zcashd_rpc_url'] as String? ?? _defaultZcashdRpcUrl)
                .trim(),
        driverUrl: (decoded['driver_url'] as String? ?? _defaultDriverUrl)
            .trim(),
        extra: decoded,
      );
    } finally {
      client.close(force: true);
    }
  }
}

/// Applies per-backend regtest consensus activation heights at runtime after
/// `initializeZcashWalletRuntime()` initializes RustLib.
Future<void> applyRegtestActivationHeights(E2eRuntimeConfig config) async {
  if (kZcashDefaultNetworkName != ZcashNetwork.regtest.name) {
    throw StateError(
      'Refusing to run regtest E2E suite without ZCASH_DEFAULT_NETWORK=regtest.',
    );
  }
  if (config.nu63Height > 1 && config.nu63Height != 0xFFFFFFFF) {
    await rust_simple.configureRegtestIronwoodActivationHeight(
      height: config.nu63Height,
    );
  }
  if (config.nu7Height > 1 && config.nu7Height != 0xFFFFFFFF) {
    await rust_simple.configureRegtestNu7ActivationHeight(
      height: config.nu7Height,
    );
  }
  if (config.nu8Height > 1 && config.nu8Height != 0xFFFFFFFF) {
    final pq = config.pqHeight != 0xFFFFFFFF
        ? config.pqHeight
        : config.nu8Height;
    await rust_simple.configureBonsaiRegtest(
      nu71Height: config.nu8Height,
      pqHeight: pq,
    );
  }
}

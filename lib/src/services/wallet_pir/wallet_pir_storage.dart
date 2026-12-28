import 'dart:convert';

import 'wallet_pir_config.dart';
import 'wallet_pir_selection.dart';

// Released v1 entries use this exact mainnet source and Zakura selection
// scope. Keep these constants independent of the daily production pin update
// so upgrades can skip the first release that migrates preferences.
const _legacyPin =
    'f0b0d989892cbccc72c17e7de7530f754d5e0b0292f682109a1f3d88025a77f9';
const _legacySource =
    'https://valargroup.github.io/wallet-pir-config/pins/prod/' // l10n-ignore: legacy configuration URL
    '$_legacyPin/static-wallet-pir-config.json?checksum=sha256:$_legacyPin';
const _legacyScope =
    '404fe26609635196529219bd4354f65b09793ef577a18e1883aa0b838295cf9a';

/// The user's intent survives publication changes. A preset is a preference
/// only: the selector must still find it in the currently verified list.
class WalletPirPreference {
  const WalletPirPreference.automatic() : preset = null, custom = null;
  const WalletPirPreference.preset(String url) : preset = url, custom = null;
  const WalletPirPreference.custom(WalletPirCustomServer server)
    : custom = server,
      preset = null;

  final String? preset;
  final WalletPirCustomServer? custom;
  bool get automatic => preset == null && custom == null;

  Map<String, Object?> toJson() => {
    'mode': custom != null
        ? 'custom'
        : preset != null
        ? 'preset'
        : 'automatic',
    'baseUrl': custom?.baseUrl ?? preset,
  };

  static WalletPirPreference _custom(
    String url,
    WalletPirConfigResolver resolver,
  ) {
    try {
      return WalletPirPreference.custom(
        WalletPirCustomServer(resolver.normalizeCustomServer(url)),
      );
    } on WalletPirConfigException {
      // Invalid saved input must never activate an advertised server.
      return WalletPirPreference.custom(
        WalletPirCustomServer(url, isValid: false),
      );
    }
  }

  static WalletPirPreference decode(
    Object? value,
    WalletPirConfigResolver resolver,
  ) {
    return switch (value) {
      {'mode': 'automatic', 'baseUrl': null} =>
        const WalletPirPreference.automatic(),
      {'mode': 'preset', 'baseUrl': String url} => WalletPirPreference.preset(
        resolver.normalizeCustomServer(url),
      ),
      {'mode': 'custom', 'baseUrl': String url} => _custom(url, resolver),
      _ => throw const FormatException('Invalid saved PIR preference'),
    };
  }

  static WalletPirPreference migrate(
    Map<String, dynamic> entry,
    WalletPirConfigResolver resolver,
  ) {
    // v1 retained the previous public selection even after choosing Custom.
    if (entry['customBaseUrl'] case final String custom) {
      return _custom(custom, resolver);
    }
    if (entry['customBaseUrl'] != null) {
      throw const FormatException('Invalid saved PIR custom server');
    }
    final saved = entry['selection'];
    if (entry['automatic'] == true || saved == null || saved == '') {
      return const WalletPirPreference.automatic();
    }
    // v0.0.72/73 stored both defaults and explicit choices as a serialized
    // ServerSelection. Import only the canonical URL, even for a removed
    // preset or a missing snapshot. Never replay an old selection on a new pin.
    final selection = (saved is String) ? jsonDecode(saved) : null;
    if (selection case {'scope': _legacyScope, 'base': String url}) {
      return WalletPirPreference.preset(resolver.normalizeCustomServer(url));
    }
    throw const FormatException('Invalid legacy PIR selection');
  }
}

class WalletPirCustomServer {
  const WalletPirCustomServer(this.baseUrl, {this.isValid = true});
  final String baseUrl;
  final bool isValid;
}

class WalletPirConfigStore {
  const WalletPirConfigStore({required this.read, required this.write});

  final Future<String?> Function(String key) read;
  final Future<void> Function(String key, String value) write;

  Future<Map<String, dynamic>> _legacy(String network) async {
    if (network != 'mainnet') return {};
    final raw = await read('zcash_wallet_pir_config_v1_$network');
    if (raw == null) return {};
    final entries = jsonDecode(raw);
    if (entries is Map<String, dynamic>) {
      if (!entries.containsKey(_legacySource)) return {};
      final entry = entries[_legacySource];
      if (entry is Map<String, dynamic>) return entry;
    }
    throw const FormatException('Invalid legacy PIR settings');
  }

  Future<WalletPirPreference> loadPreference(
    String network,
    WalletPirConfigResolver resolver,
  ) async {
    final raw = await read('zcash_wallet_pir_preference_v1_$network');
    if (raw != null) {
      return WalletPirPreference.decode(jsonDecode(raw), resolver);
    }

    // Read errors propagate before any public probe or default write. Leave
    // v1 untouched, including when an interrupted upgrade needs another try.
    final preference = WalletPirPreference.migrate(
      await _legacy(network),
      resolver,
    );
    try {
      await writePreference(network, preference);
    } catch (_) {
      // Keep the recovered intent for this session and retry on next startup.
    }
    return preference;
  }

  Future<void> writePreference(
    String network,
    WalletPirPreference preference,
  ) => write(
    'zcash_wallet_pir_preference_v1_$network',
    jsonEncode(preference.toJson()),
  );

  Future<WalletPirCachedConfig> readCached(
    String network,
    String source,
  ) async {
    final raw = await read('zcash_wallet_pir_config_v2_$network');
    if (raw == null && source == _legacySource) {
      return WalletPirCachedConfig.fromJson(await _legacy(network));
    }
    final entries = raw == null ? null : jsonDecode(raw);
    if (entries is Map) {
      return WalletPirCachedConfig.fromJson(entries[source]);
    }
    return const WalletPirCachedConfig();
  }

  Future<void> writeCached(
    String network,
    String source,
    WalletPirCachedConfig cached,
  ) => write(
    'zcash_wallet_pir_config_v2_$network',
    jsonEncode({source: cached.toJson()}),
  );
}

class WalletPirCachedConfig {
  const WalletPirCachedConfig({
    this.snapshotJson,
    this.lastGoodBaseUrl,
    this.comparedAtMs,
    this.comparedOnTor,
  });

  final String? snapshotJson;
  final String? lastGoodBaseUrl;
  final int? comparedAtMs;
  final bool? comparedOnTor;

  DateTime? recentComparison(DateTime now, bool tor) {
    final ms = comparedAtMs;
    if (ms == null || comparedOnTor != tor) return null;
    final elapsed = now.millisecondsSinceEpoch - ms;
    if (elapsed < 0 ||
        elapsed >= WalletPirSelection.maxHintAge.inMilliseconds) {
      return null;
    }
    return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  }

  WalletPirCachedConfig copyWith({
    String? snapshotJson,
    String? lastGoodBaseUrl,
    int? comparedAtMs,
    bool? comparedOnTor,
  }) => WalletPirCachedConfig(
    comparedAtMs: comparedAtMs ?? this.comparedAtMs,
    comparedOnTor: comparedOnTor ?? this.comparedOnTor,
    lastGoodBaseUrl: lastGoodBaseUrl ?? this.lastGoodBaseUrl,
    snapshotJson: snapshotJson ?? this.snapshotJson,
  );

  Map<String, Object?> toJson() => {
    'lastGoodBaseUrl': lastGoodBaseUrl,
    'comparedAtMs': comparedAtMs,
    'comparedOnTor': comparedOnTor,
    'snapshot': snapshotJson,
  };

  static WalletPirCachedConfig fromJson(Object? json) {
    if (json is! Map) return const WalletPirCachedConfig();
    return WalletPirCachedConfig(
      lastGoodBaseUrl: json['lastGoodBaseUrl'] as String?,
      comparedAtMs: json['comparedAtMs'] as int?,
      comparedOnTor: json['comparedOnTor'] as bool?,
      snapshotJson: json['snapshot'] as String?,
    );
  }
}

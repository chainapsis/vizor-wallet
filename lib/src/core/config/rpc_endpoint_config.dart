import 'package:flutter/foundation.dart' show kDebugMode;

import 'network_config.dart';
import 'app_version_config.dart';
import '../l10n/l10n.dart';
export 'network_config.dart';

const kDefaultRpcEndpointPresetId = 'default-mainnet';
const kCustomRpcEndpointPresetId = 'custom';
const kManualUsRpcEndpointPresetId = 'us-zec-stardust';
const kRegtestSlowRpcEndpointPresetId = 'slow-regtest';
const kRegtestUnavailableRpcEndpointPresetId = 'unavailable-regtest';

class RpcEndpointConfig {
  const RpcEndpointConfig({
    required this.networkName,
    required this.lightwalletdUrl,
    this.presetId,
  });

  final String networkName;
  final String lightwalletdUrl;
  final String? presetId;

  ZcashNetwork get network => zcashNetworkFromName(networkName);

  String get normalizedLightwalletdUrl =>
      normalizeRpcEndpointUrl(lightwalletdUrl, allowDefaultPort: true);

  String get hostPort => rpcEndpointHostPort(lightwalletdUrl);

  String get effectivePresetId =>
      explicitRpcEndpointPresetFor(this)?.id ?? kCustomRpcEndpointPresetId;

  RpcEndpointConfig copyWith({
    String? networkName,
    String? lightwalletdUrl,
    String? presetId,
  }) {
    return RpcEndpointConfig(
      networkName: networkName ?? this.networkName,
      lightwalletdUrl: lightwalletdUrl ?? this.lightwalletdUrl,
      presetId: presetId ?? this.presetId,
    );
  }
}

/// The group a preset is listed under.
enum RpcEndpointRegion {
  standard,
  europe,
  global,
  americas,
  asiaPacific,
  community,
  testnet,
  regtest;

  String label(AppLocalizations l10n) => l10n.endpointRegionName(name);
}

class RpcEndpointPreset {
  const RpcEndpointPreset({
    required this.id,
    required this.region,
    required this.label,
    required this.url,
    this.isDefault = false,
  });

  final String id;
  final RpcEndpointRegion region;
  final String label;
  final String url;
  final bool isDefault;

  String get hostPort => rpcEndpointHostPort(url);

  bool get isAutomatic => id == kDefaultRpcEndpointPresetId;

  String displayLabel(AppLocalizations l10n) =>
      isAutomatic ? l10n.endpointAutomatic : hostPort;
}

// The default ID stores automatic selection intent. Its URL remains a local
// compatibility seed; network operations resolve the actual server separately.
final kMainnetRpcEndpointPresets = List<RpcEndpointPreset>.unmodifiable([
  RpcEndpointPreset(
    id: kDefaultRpcEndpointPresetId,
    region: RpcEndpointRegion.standard,
    label: 'Automatic', // l10n-ignore: displayLabel shows endpointAutomatic
    url: ZcashNetwork.mainnet.lightwalletdUrl,
    isDefault: true,
  ),
  RpcEndpointPreset(
    id: kManualUsRpcEndpointPresetId,
    region: RpcEndpointRegion.americas,
    label: 'Stardust US', // l10n-ignore: provider name
    url: ZcashNetwork.mainnet.lightwalletdUrl,
  ),
  const RpcEndpointPreset(
    id: 'eu-zec-stardust',
    region: RpcEndpointRegion.europe,
    label: 'Stardust Europe', // l10n-ignore: provider name
    url: 'https://eu.zec.stardust.rest:443',
  ),
  const RpcEndpointPreset(
    id: 'zec-rocks',
    region: RpcEndpointRegion.global,
    label: 'Zec Rocks', // l10n-ignore: provider name
    url: 'https://zec.rocks:443',
  ),
  const RpcEndpointPreset(
    id: 'na-zec-rocks',
    region: RpcEndpointRegion.americas,
    label: 'Zec Rocks North America', // l10n-ignore: provider name
    url: 'https://na.zec.rocks:443',
  ),
  const RpcEndpointPreset(
    id: 'sa-zec-rocks',
    region: RpcEndpointRegion.americas,
    label: 'Zec Rocks South America', // l10n-ignore: provider name
    url: 'https://sa.zec.rocks:443',
  ),
  const RpcEndpointPreset(
    id: 'eu-zec-rocks',
    region: RpcEndpointRegion.europe,
    label: 'Zec Rocks Europe', // l10n-ignore: provider name
    url: 'https://eu.zec.rocks:443',
  ),
  // Failover follows list order. Keep this third Stardust host after the
  // Global, Americas, and Europe Zec Rocks hosts.
  const RpcEndpointPreset(
    id: 'kr-zec-stardust',
    region: RpcEndpointRegion.asiaPacific,
    label: 'Stardust Korea', // l10n-ignore: provider name
    url: 'https://kr.zec.stardust.rest:443',
  ),
  const RpcEndpointPreset(
    id: 'ap-zec-rocks',
    region: RpcEndpointRegion.asiaPacific,
    label: 'Zec Rocks Asia Pacific', // l10n-ignore: provider name
    url: 'https://ap.zec.rocks:443',
  ),
  const RpcEndpointPreset(
    id: 'fastz',
    region: RpcEndpointRegion.global,
    label: 'Zcash Labs', // l10n-ignore: provider name
    url: 'https://rpc.fastz.cash:443',
  ),
  const RpcEndpointPreset(
    id: 'na-fastz',
    region: RpcEndpointRegion.americas,
    label: 'Zcash Labs North America', // l10n-ignore: provider name
    url: 'https://na.fastz.cash:443',
  ),
  const RpcEndpointPreset(
    id: 'sa-fastz',
    region: RpcEndpointRegion.americas,
    label: 'Zcash Labs South America', // l10n-ignore: provider name
    url: 'https://sa.fastz.cash:443',
  ),
  const RpcEndpointPreset(
    id: 'eu-fastz',
    region: RpcEndpointRegion.europe,
    label: 'Zcash Labs Europe', // l10n-ignore: provider name
    url: 'https://eu.fastz.cash:443',
  ),
  const RpcEndpointPreset(
    id: 'ap-fastz',
    region: RpcEndpointRegion.asiaPacific,
    label: 'Zcash Labs Asia Pacific', // l10n-ignore: provider name
    url: 'https://ap.fastz.cash:443',
  ),
  const RpcEndpointPreset(
    id: 'z3-deepikaw',
    region: RpcEndpointRegion.community,
    label: 'Deepikaw Z3', // l10n-ignore: provider name
    url: 'https://z3.deepikaw.xyz:443',
  ),
  const RpcEndpointPreset(
    id: 'zprivacy',
    region: RpcEndpointRegion.community,
    label: 'ZPrivacy', // l10n-ignore: provider name
    url: 'https://zprivacy.online:443',
  ),
  const RpcEndpointPreset(
    id: 'zcash-explorer',
    region: RpcEndpointRegion.community,
    label: 'Zcash Explorer', // l10n-ignore: provider name
    url: 'https://lwd.zcashexplorer.app:9067',
  ),
]);

final kTestnetRpcEndpointPresets = List<RpcEndpointPreset>.unmodifiable([
  RpcEndpointPreset(
    id: 'default-testnet',
    region: RpcEndpointRegion.testnet,
    label: ZcashNetwork.testnet.isBonsaiReleaseNetwork
        ? 'Bonsai Testnet' // l10n-ignore: provider name
        : 'Zec Rocks Testnet', // l10n-ignore: provider name
    url: ZcashNetwork.testnet.isBonsaiReleaseNetwork
        ? ZcashNetwork.testnet.lightwalletdUrl
        : 'https://testnet.zec.rocks:443',
    isDefault: true,
  ),
  const RpcEndpointPreset(
    id: 'mysideoftheweb-testnet',
    region: RpcEndpointRegion.community,
    label: 'My Side of the Web Testnet', // l10n-ignore: provider name
    url: 'https://zcash.mysideoftheweb.com:19067',
  ),
]);

final kRegtestRpcEndpointPresets = List<RpcEndpointPreset>.unmodifiable([
  RpcEndpointPreset(
    id: 'default-regtest',
    region: RpcEndpointRegion.regtest,
    label: 'Local Regtest', // l10n-ignore: provider name
    url: ZcashNetwork.regtest.lightwalletdUrl,
    isDefault: true,
  ),
  // The public preview must not construct debug-only plaintext fallbacks.
  if (kVizorReleaseFlavor != 'bonsai') ...[
    const RpcEndpointPreset(
      id: kRegtestSlowRpcEndpointPresetId,
      region: RpcEndpointRegion.regtest,
      label: 'Slow Regtest', // l10n-ignore: provider name
      url: 'http://127.0.0.1:19068',
    ),
    const RpcEndpointPreset(
      id: kRegtestUnavailableRpcEndpointPresetId,
      region: RpcEndpointRegion.regtest,
      label: 'Unavailable Regtest', // l10n-ignore: provider name
      url: 'http://127.0.0.1:19067',
    ),
  ],
]);

List<RpcEndpointPreset> rpcEndpointPresetsForNetwork(String networkName) {
  final network = zcashNetworkFromName(networkName);
  return switch (network) {
    ZcashNetwork.mainnet => kMainnetRpcEndpointPresets,
    ZcashNetwork.testnet => kTestnetRpcEndpointPresets,
    ZcashNetwork.regtest => kRegtestRpcEndpointPresets,
  };
}

RpcEndpointConfig defaultRpcEndpointConfig(String networkName) {
  final network = zcashNetworkFromName(networkName);
  final presets = rpcEndpointPresetsForNetwork(network.name);
  final preset = presets.firstWhere(
    (preset) => preset.isDefault,
    orElse: () => presets.first,
  );
  return RpcEndpointConfig(
    networkName: network.name,
    lightwalletdUrl: preset.url,
    presetId: preset.id,
  );
}

bool isAutomaticRpcEndpointConfig(RpcEndpointConfig config) =>
    config.network == ZcashNetwork.mainnet &&
    config.presetId == kDefaultRpcEndpointPresetId;

/// Reviewed public servers eligible for automatic selection. Community
/// endpoints remain available for explicit selection and legacy failover.
List<RpcEndpointConfig> automaticRpcEndpointCandidatesFor(
  RpcEndpointConfig config,
) {
  if (!isAutomaticRpcEndpointConfig(config)) return const [];
  const ids = [
    kManualUsRpcEndpointPresetId,
    'eu-zec-rocks',
    'kr-zec-stardust',
    'zec-rocks',
    'eu-zec-stardust',
    'ap-zec-rocks',
    'na-zec-rocks',
    'sa-zec-rocks',
    'fastz',
    'eu-fastz',
    'ap-fastz',
    'na-fastz',
    'sa-fastz',
  ];
  return List.unmodifiable([
    for (final id in ids)
      if (findRpcEndpointPresetById(config.networkName, id) case final preset?)
        RpcEndpointConfig(
          networkName: config.networkName,
          lightwalletdUrl: preset.url,
          presetId: preset.id,
        ),
  ]);
}

bool isCustomRpcEndpointConfig(RpcEndpointConfig config) {
  return config.presetId == kCustomRpcEndpointPresetId;
}

/// Operator identity for the fixed Automatic pool, not arbitrary custom hosts.
/// Birthday confirmation prefers diverse operators but accepts regional peers.
String? automaticRpcEndpointOperatorForUrl(String url) =>
    switch (Uri.tryParse(url)?.host.toLowerCase()) {
      'us.zec.stardust.rest' ||
      'eu.zec.stardust.rest' ||
      'kr.zec.stardust.rest' => 'stardust',
      'zec.rocks' ||
      'eu.zec.rocks' ||
      'ap.zec.rocks' ||
      'na.zec.rocks' ||
      'sa.zec.rocks' => 'zec-rocks',
      'rpc.fastz.cash' ||
      'eu.fastz.cash' ||
      'ap.fastz.cash' ||
      'na.fastz.cash' ||
      'sa.fastz.cash' => 'zcash-labs',
      _ => null,
    };

/// Explicit deployment regions for Gift Card fallback. UI region groups merge
/// North/South America, and global aliases may route to a regional deployment,
/// so neither the UI group nor a different URL alone proves regional diversity.
enum RpcEndpointVerificationRegion {
  europe,
  northAmerica,
  southAmerica,
  asiaPacific,
}

RpcEndpointVerificationRegion? rpcEndpointVerificationRegionForUrl(
  String url,
) => switch (Uri.tryParse(url)?.host.toLowerCase()) {
  'eu.zec.stardust.rest' ||
  'eu.zec.rocks' ||
  'eu.fastz.cash' => RpcEndpointVerificationRegion.europe,
  'us.zec.stardust.rest' ||
  'na.zec.rocks' ||
  'na.fastz.cash' => RpcEndpointVerificationRegion.northAmerica,
  'sa.zec.rocks' ||
  'sa.fastz.cash' => RpcEndpointVerificationRegion.southAmerica,
  'kr.zec.stardust.rest' ||
  'ap.zec.rocks' ||
  'ap.fastz.cash' => RpcEndpointVerificationRegion.asiaPacific,
  _ => null,
};

RpcEndpointPreset? explicitRpcEndpointPresetFor(RpcEndpointConfig config) {
  final presetId = config.presetId?.trim();
  if (presetId == null ||
      presetId.isEmpty ||
      presetId == kCustomRpcEndpointPresetId) {
    return null;
  }

  return findRpcEndpointPresetById(config.networkName, presetId);
}

List<RpcEndpointConfig> fallbackRpcEndpointCandidatesFor(
  RpcEndpointConfig primary,
) {
  if (isAutomaticRpcEndpointConfig(primary)) {
    // Automatic's stored compatibility URL is not the resolved current server.
    // Consumers remove their actual current URL from this fixed public pool.
    return automaticRpcEndpointCandidatesFor(primary);
  }
  final primaryPreset = _selectedFallbackPrimaryPreset(primary);
  if (primaryPreset == null) return const [];

  final primaryNormalized = primary.normalizedLightwalletdUrl;
  final seenUrls = <String>{};
  final candidates = <RpcEndpointConfig>[];

  for (final preset in rpcEndpointPresetsForNetwork(primary.networkName)) {
    if (preset.isAutomatic) continue;
    final normalized = normalizeRpcEndpointUrl(
      preset.url,
      allowDefaultPort: true,
    );
    if (preset.id == primaryPreset.id || normalized == primaryNormalized) {
      continue;
    }
    if (!seenUrls.add(normalized)) continue;

    candidates.add(
      RpcEndpointConfig(
        networkName: primary.networkName,
        lightwalletdUrl: preset.url,
        presetId: preset.id,
      ),
    );
  }

  return List.unmodifiable(candidates);
}

RpcEndpointConfig? fallbackRpcEndpointConfigFor(RpcEndpointConfig primary) {
  final candidates = fallbackRpcEndpointCandidatesFor(primary);
  return candidates.isEmpty ? null : candidates.first;
}

RpcEndpointPreset? _selectedFallbackPrimaryPreset(RpcEndpointConfig primary) {
  return explicitRpcEndpointPresetFor(primary);
}

// Hosts dropped from the mainnet preset list because they no longer answer.
// A saved selection that still names one resolves to that network's default.
// Leaving the old preset id to fall through would pin the wallet to the dead
// host as a custom endpoint, and custom endpoints do not fail over.
const _kRetiredMainnetRpcEndpointPresetIds = <String>{
  'eu2-zec-stardust',
  'jp-zec-stardust',
};

const _kRetiredMainnetRpcEndpointUrls = <String>{
  'https://eu2.zec.stardust.rest:443',
  'https://jp.zec.stardust.rest:443',
};

RpcEndpointConfig resolveStoredRpcEndpointConfig({
  required String networkName,
  required String? storedUrl,
  required String? storedPresetId,
}) {
  final network = zcashNetworkFromName(networkName);
  final presetId = storedPresetId?.trim();
  if (presetId != null &&
      presetId.isNotEmpty &&
      presetId != kCustomRpcEndpointPresetId) {
    final preset = findRpcEndpointPresetById(network.name, presetId);
    if (preset != null) {
      return RpcEndpointConfig(
        networkName: network.name,
        lightwalletdUrl: preset.url,
        presetId: preset.id,
      );
    }
    if (_kRetiredMainnetRpcEndpointPresetIds.contains(presetId)) {
      return defaultRpcEndpointConfig(network.name);
    }
  }

  final url = storedUrl?.trim();
  // Only the retired preview URL migrates; other custom selections remain intact.
  if (network == ZcashNetwork.regtest &&
      network.isBonsaiReleaseNetwork &&
      url == 'http://68.183.126.12:9067') {
    return defaultRpcEndpointConfig(network.name);
  }
  if (url == null || url.isEmpty) {
    return defaultRpcEndpointConfig(network.name);
  }

  final normalized = normalizeRpcEndpointUrl(url, allowDefaultPort: true);
  if (_kRetiredMainnetRpcEndpointUrls.contains(normalized)) {
    return defaultRpcEndpointConfig(network.name);
  }

  return RpcEndpointConfig(
    networkName: network.name,
    lightwalletdUrl: normalized,
    presetId: kCustomRpcEndpointPresetId,
  );
}

RpcEndpointPreset? findRpcEndpointPresetById(
  String networkName,
  String presetId,
) {
  for (final preset in rpcEndpointPresetsForNetwork(networkName)) {
    if (preset.id == presetId) return preset;
  }
  return null;
}

RpcEndpointPreset? findRpcEndpointPresetByUrl(
  String url, {
  String? networkName,
}) {
  final normalized = normalizeRpcEndpointUrl(url, allowDefaultPort: true);
  final presets = networkName == null
      ? [
          ...rpcEndpointPresetsForNetwork(ZcashNetwork.mainnet.name),
          ...kTestnetRpcEndpointPresets,
        ]
      : rpcEndpointPresetsForNetwork(networkName);
  for (final preset in presets) {
    if (preset.isAutomatic) continue;
    if (normalizeRpcEndpointUrl(preset.url, allowDefaultPort: true) ==
        normalized) {
      return preset;
    }
  }
  return null;
}

/// Why an endpoint was refused. Screens show [message]; the exception keeps
/// the English [logText], which logs and failover matching read.
enum RpcEndpointIssue {
  empty('Enter an endpoint.'), // l10n-ignore: log text
  spaces('Endpoint cannot contain spaces.'), // l10n-ignore: log text
  host('Enter a valid hostname and port.'), // l10n-ignore: log text
  https('Use an https:// endpoint.'), // l10n-ignore: log text
  port(
    'Include a valid port, for example us.zec.stardust.rest:443.', // l10n-ignore: log text
  ),
  noSelection('Select an endpoint.'), // l10n-ignore: log text
  automaticUnavailable(
    'Automatic selection is unavailable.', // l10n-ignore: log text
  );

  const RpcEndpointIssue(this.logText);

  final String logText;

  String message(AppLocalizations l10n) => switch (this) {
    RpcEndpointIssue.empty => l10n.endpointErrorEmpty,
    RpcEndpointIssue.spaces => l10n.endpointErrorSpaces,
    RpcEndpointIssue.host => l10n.endpointErrorHost,
    RpcEndpointIssue.https => l10n.endpointErrorHttps,
    RpcEndpointIssue.port => l10n.endpointErrorPort,
    RpcEndpointIssue.noSelection => l10n.endpointErrorNoSelection,
    RpcEndpointIssue.automaticUnavailable =>
      l10n.endpointErrorAutomaticUnavailable,
  };
}

/// An endpoint the user cannot use. A [FormatException], so existing handlers
/// still catch it.
class RpcEndpointFormatException extends FormatException {
  RpcEndpointFormatException(this.issue) : super(issue.logText);

  final RpcEndpointIssue issue;
}

/// The endpoint serves another Zcash network. The English message is what
/// `shouldFallbackFromLightwalletdError` matches.
class RpcEndpointNetworkMismatch extends FormatException {
  RpcEndpointNetworkMismatch({
    required this.endpointNetwork,
    required this.walletNetwork,
  }) : super(
         'Endpoint is for $endpointNetwork, but this wallet uses $walletNetwork.', // l10n-ignore: matched by failover
       );

  final String endpointNetwork;
  final String walletNetwork;
}

/// The text a screen shows for an endpoint error.
String rpcEndpointErrorText(AppLocalizations l10n, FormatException error) {
  return switch (error) {
    RpcEndpointFormatException(:final issue) => issue.message(l10n),
    RpcEndpointNetworkMismatch(:final endpointNetwork, :final walletNetwork) =>
      l10n.endpointErrorWrongNetwork(endpointNetwork, walletNetwork),
    _ => RpcEndpointIssue.host.message(l10n),
  };
}

String normalizeRpcEndpointUrl(
  String input, {
  bool allowDefaultPort = false,
  bool allowLocalHttp = kDebugMode,
}) {
  final trimmed = input.trim();
  if (trimmed.isEmpty) {
    throw RpcEndpointFormatException(RpcEndpointIssue.empty);
  }
  if (trimmed.contains(RegExp(r'\s'))) {
    throw RpcEndpointFormatException(RpcEndpointIssue.spaces);
  }

  final candidate = trimmed.contains('://') ? trimmed : 'https://$trimmed';
  final uri = Uri.tryParse(candidate);
  if (uri == null || uri.host.isEmpty) {
    throw RpcEndpointFormatException(RpcEndpointIssue.host);
  }
  if (uri.scheme != 'https' && uri.scheme != 'http') {
    throw RpcEndpointFormatException(RpcEndpointIssue.https);
  }
  if (uri.scheme == 'http' && !(allowLocalHttp && _isLocalhost(uri.host))) {
    throw RpcEndpointFormatException(RpcEndpointIssue.https);
  }
  final hasExplicitPort = _hasExplicitPort(candidate);
  if (!hasExplicitPort && !allowDefaultPort) {
    throw RpcEndpointFormatException(RpcEndpointIssue.port);
  }
  final port = hasExplicitPort ? uri.port : _defaultPortForScheme(uri.scheme);
  if (port <= 0 || port > 65535) {
    throw RpcEndpointFormatException(RpcEndpointIssue.port);
  }

  return '${uri.scheme}://${_formatRpcHost(uri.host)}:$port';
}

bool _isLocalhost(String host) {
  final lower = host.toLowerCase();
  return lower == 'localhost' ||
      lower == '::1' ||
      lower == '10.0.2.2' ||
      lower.startsWith('127.');
}

bool _hasExplicitPort(String url) {
  final schemeIndex = url.indexOf('://');
  if (schemeIndex < 0) return false;

  final afterScheme = url.substring(schemeIndex + 3);
  final authorityEnd = afterScheme.indexOf(RegExp(r'[/#?]'));
  final authority = authorityEnd < 0
      ? afterScheme
      : afterScheme.substring(0, authorityEnd);
  final hostPort = authority.contains('@')
      ? authority.substring(authority.lastIndexOf('@') + 1)
      : authority;

  if (hostPort.startsWith('[')) {
    final closeBracket = hostPort.indexOf(']');
    return closeBracket >= 0 &&
        closeBracket + 1 < hostPort.length &&
        hostPort[closeBracket + 1] == ':';
  }

  return hostPort.lastIndexOf(':') > 0;
}

String rpcEndpointHostPort(String url) {
  final uri = Uri.parse(normalizeRpcEndpointUrl(url, allowDefaultPort: true));
  return '${_formatRpcHost(uri.host)}:${uri.port}';
}

String rpcEndpointInputText(String url) {
  final normalized = normalizeRpcEndpointUrl(url, allowDefaultPort: true);
  final uri = Uri.parse(normalized);
  if (uri.scheme == 'https') {
    return rpcEndpointHostPort(normalized);
  }
  return normalized;
}

int _defaultPortForScheme(String scheme) {
  return switch (scheme) {
    'https' => 443,
    'http' => 80,
    _ => 0,
  };
}

String _formatRpcHost(String host) {
  if (host.contains(':') && !host.startsWith('[')) {
    return '[$host]';
  }
  return host;
}

/// Use only the reviewed automatic pool and one endpoint per operator.
/// Explicit and private selections never authorize contacts with other servers.
List<String> upgradeVerificationPeers(
  RpcEndpointConfig primary,
  RpcEndpointConfig current,
) {
  if (!isAutomaticRpcEndpointConfig(primary) ||
      isCustomRpcEndpointConfig(current)) {
    return const [];
  }
  final selected = automaticRpcEndpointOperatorForUrl(
    current.normalizedLightwalletdUrl,
  );
  if (selected == null) return const [];
  final operators = {selected};
  final peers = <String>[];
  for (final candidate in automaticRpcEndpointCandidatesFor(primary)) {
    final url = candidate.normalizedLightwalletdUrl;
    final operator = automaticRpcEndpointOperatorForUrl(url);
    if (operator != null && operators.add(operator)) peers.add(url);
    if (peers.length == 2) break;
  }
  return peers;
}

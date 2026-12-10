import 'package:url_launcher/url_launcher.dart';

import 'network_config.dart';
import '../l10n/l10n.dart';

enum ZcashExplorerTxidOrder { protocol, display }

typedef ZcashExplorerLauncher = Future<bool> Function(Uri uri);

const kDefaultZcashExplorerLabel = 'ZecBlock';
const kZecBlockPrivateExplorerLabel =
    'ZecBlock Private'; // l10n-ignore: product name

/// ZecBlock's private explorer. The txid sits in the URL fragment, which a
/// browser never sends, so no request carries it.
const kZecBlockPrivateExplorerTemplate =
    'https://private.zecblock.com/#tx={txid}';

enum ZcashExplorerChoice { zecBlock, zecBlockPrivate, custom }

final _txidHexPattern = RegExp(r'^[0-9a-f]{64}$');
final _txidHexPathTailPattern = RegExp(r'/[0-9a-fA-F]{64}/?$');
final _txidPlaceholderPattern = RegExp(
  r'\{txid\}|\{txHash\}|\{tx_hash\}|\{hash\}',
  caseSensitive: false,
);

String defaultZcashExplorerHost(String networkName) {
  final network = zcashNetworkFromName(networkName);
  if (network == ZcashNetwork.testnet && network.isBonsaiReleaseNetwork) {
    return const String.fromEnvironment(
      'VIZOR_BONSAI_EXPLORER_HOST',
      defaultValue: 'pqtestnet.zecblock.com',
    );
  }
  return switch (network) {
    ZcashNetwork.mainnet => 'zecblock.com',
    ZcashNetwork.testnet => 'testnet.zecblock.com',
    ZcashNetwork.regtest => 'testnet.zecblock.com',
  };
}

/// The private explorer serves mainnet only.
bool zecBlockPrivateExplorerAvailable(String networkName) {
  return zcashNetworkFromName(networkName) == ZcashNetwork.mainnet;
}

/// Which explorer option a stored template selects on [networkName].
ZcashExplorerChoice zcashExplorerChoice(
  String? storedTemplate, {
  required String networkName,
}) {
  final template = _templateForNetwork(storedTemplate, networkName);
  if (template.isEmpty) return ZcashExplorerChoice.zecBlock;
  return template == kZecBlockPrivateExplorerTemplate
      ? ZcashExplorerChoice.zecBlockPrivate
      : ZcashExplorerChoice.custom;
}

/// The private preset falls back to the default explorer off mainnet.
String _templateForNetwork(String? storedTemplate, String networkName) {
  final template = storedTemplate?.trim() ?? '';
  if (template == kZecBlockPrivateExplorerTemplate &&
      !zecBlockPrivateExplorerAvailable(networkName)) {
    return '';
  }
  return template;
}

/// Settings-row label: a built-in explorer's name, otherwise the custom host.
String explorerSettingsLabel(
  AppLocalizations l10n,
  String? customTemplate, {
  required String networkName,
}) {
  final template = _templateForNetwork(customTemplate, networkName);
  if (template.isEmpty) return kDefaultZcashExplorerLabel;
  if (template == kZecBlockPrivateExplorerTemplate) {
    return kZecBlockPrivateExplorerLabel;
  }
  try {
    return Uri.parse(normalizeExplorerUrlTemplate(template)).host;
  } on FormatException {
    return l10n.settingsExplorerCustom;
  }
}

/// Why an explorer URL was refused. Screens show [message]; the exception
/// keeps the English [logText].
enum ExplorerUrlIssue {
  empty('Enter an explorer URL.'), // l10n-ignore: log text
  scheme('Enter an http or https URL.'), // l10n-ignore: log text
  host('Enter a host, like explorer.example.'); // l10n-ignore: log text

  const ExplorerUrlIssue(this.logText);

  final String logText;

  String message(AppLocalizations l10n) => switch (this) {
    ExplorerUrlIssue.empty => l10n.settingsExplorerErrorEmpty,
    ExplorerUrlIssue.scheme => l10n.settingsExplorerErrorScheme,
    ExplorerUrlIssue.host => l10n.settingsExplorerErrorHost,
  };
}

/// An explorer URL the user cannot use. A [FormatException], so existing
/// handlers still catch it.
class ExplorerUrlFormatException extends FormatException {
  ExplorerUrlFormatException(this.issue) : super(issue.logText);

  final ExplorerUrlIssue issue;
}

/// The text a screen shows for an explorer URL error.
String explorerUrlErrorText(AppLocalizations l10n, FormatException error) {
  return switch (error) {
    ExplorerUrlFormatException(:final issue) => issue.message(l10n),
    _ => ExplorerUrlIssue.host.message(l10n),
  };
}

/// Normalize user input into a stored explorer URL template.
///
/// Accepts an origin (`https://explorer.example`), a path that already
/// includes `{txid}` / `{txHash}`, or a concrete `/tx/<64-hex>` URL.
String normalizeExplorerUrlTemplate(String input) {
  var raw = input.trim();
  if (raw.isEmpty) {
    throw ExplorerUrlFormatException(ExplorerUrlIssue.empty);
  }

  final lower = raw.toLowerCase();
  if (lower.startsWith('javascript:') ||
      lower.startsWith('data:') ||
      lower.startsWith('file:') ||
      lower.startsWith('vbscript:')) {
    throw ExplorerUrlFormatException(ExplorerUrlIssue.scheme);
  }

  if (!raw.contains('://')) {
    raw = 'https://$raw';
  }

  final parsed = Uri.tryParse(raw);
  if (parsed == null || !parsed.hasScheme || parsed.host.isEmpty) {
    throw ExplorerUrlFormatException(ExplorerUrlIssue.host);
  }
  if (parsed.scheme != 'http' && parsed.scheme != 'https') {
    throw ExplorerUrlFormatException(ExplorerUrlIssue.scheme);
  }

  return _decodeTxidPlaceholders(_ensureTxidPlaceholder(parsed).toString());
}

Uri applyExplorerUrlTemplate(String template, String txidHex) {
  final normalized = normalizeExplorerUrlTemplate(template);
  final filled = _decodeTxidPlaceholders(
    normalized,
  ).replaceAllMapped(_txidPlaceholderPattern, (_) => txidHex);
  final uri = Uri.parse(filled);
  if (uri.scheme != 'http' && uri.scheme != 'https') {
    throw ExplorerUrlFormatException(ExplorerUrlIssue.scheme);
  }
  return uri;
}

Uri zcashExplorerTransactionUri({
  required String networkName,
  required String txidHex,
  required ZcashExplorerTxidOrder txidOrder,
  String? customTemplate,
}) {
  final displayTxid = zcashDisplayTxidHex(txidHex, txidOrder);
  final template = _templateForNetwork(customTemplate, networkName);
  if (template.isNotEmpty) {
    return applyExplorerUrlTemplate(template, displayTxid);
  }
  return Uri.https(defaultZcashExplorerHost(networkName), '/tx/$displayTxid');
}

/// Returns the canonical txid text used by explorers and node RPCs.
String zcashDisplayTxidHex(String txidHex, ZcashExplorerTxidOrder txidOrder) {
  final normalized = txidHex.trim().toLowerCase();
  return switch (txidOrder) {
    ZcashExplorerTxidOrder.display => normalized,
    ZcashExplorerTxidOrder.protocol => _protocolOrderToDisplayTxidHex(
      normalized,
    ),
  };
}

String _protocolOrderToDisplayTxidHex(String normalizedTxidHex) {
  if (!_txidHexPattern.hasMatch(normalizedTxidHex)) {
    return normalizedTxidHex;
  }

  // Wallet DB txids are protocol-order bytes; explorers use byte-reversed text.
  final bytes = <String>[];
  for (var i = 0; i < normalizedTxidHex.length; i += 2) {
    bytes.add(normalizedTxidHex.substring(i, i + 2));
  }
  return bytes.reversed.join();
}

String _decodeTxidPlaceholders(String value) {
  return value.replaceAllMapped(
    RegExp(r'%7B(txid|txHash|tx_hash|hash)%7D', caseSensitive: false),
    (match) => '{${match[1]}}',
  );
}

Uri _ensureTxidPlaceholder(Uri uri) {
  final haystack = _decodeTxidPlaceholders(
    '${uri.path}${uri.hasQuery ? '?${uri.query}' : ''}' // l10n-ignore: URL composition
    '${uri.hasFragment ? '#${uri.fragment}' : ''}',
  );
  if (_txidPlaceholderPattern.hasMatch(haystack)) {
    return uri;
  }

  final path = uri.path;
  if (_txidHexPathTailPattern.hasMatch(path)) {
    return uri.replace(
      path: path.replaceFirst(_txidHexPathTailPattern, '/{txid}'),
    );
  }
  if (path.isEmpty || path == '/') {
    return uri.replace(path: '/tx/{txid}');
  }
  if (path.endsWith('/')) {
    return uri.replace(path: '$path{txid}');
  }
  return uri.replace(path: '$path/{txid}');
}

Future<bool> launchZcashExplorerTransaction({
  required String networkName,
  required String txidHex,
  required ZcashExplorerTxidOrder txidOrder,
  String? customTemplate,
  ZcashExplorerLauncher? launcher,
}) async {
  try {
    final uri = zcashExplorerTransactionUri(
      networkName: networkName,
      txidHex: txidHex,
      txidOrder: txidOrder,
      customTemplate: customTemplate,
    );
    return await (launcher ?? _launchExternalUrl)(uri);
  } on Exception {
    return false;
  }
}

Future<bool> _launchExternalUrl(Uri uri) {
  return launchUrl(uri, mode: LaunchMode.externalApplication);
}

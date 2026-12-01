import '../../../core/zcash/zip321_payment_request.dart';

/// The Zcash recipient of a scanned payload.
///
/// A single-recipient `zcash:` URI gives up its address. A request with
/// multiple recipients yields no address. Other payloads come back trimmed, for
/// the caller's validation to accept or refuse. Other chains' payment URIs are
/// read by `resolveAddressScan`, which knows which chain the field is on.
String? normalizeAddressScanPayload(String? input) {
  final trimmed = input?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;

  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.scheme.toLowerCase() != 'zcash') return trimmed;
  try {
    final request = Zip321PaymentRequest.parse(trimmed);
    return request.payments.length == 1
        ? request.primaryPayment.address.trim()
        : null;
  } on Zip321ParseException {
    final keys = _zcashAddressKeys(trimmed).toList();
    if (_hasMultipleRecipientSlots(keys)) return null;
    // Repeated or invalid address keys make single-address recovery unsafe.
    if (keys.length > 1 || keys.any((key) => !_isRecipientSlot(key))) {
      return trimmed;
    }
    return _recoverZcashAddress(trimmed, uri) ?? trimmed;
  }
}

/// Whether a Zcash payment link names more than one recipient slot, even
/// when the parser cannot read other terms in the request.
bool hasMultipleZcashRecipients(String input) {
  final raw = input.trim();
  if (!raw.toLowerCase().startsWith('zcash:')) return false;
  return _hasMultipleRecipientSlots(_zcashAddressKeys(raw));
}

String? _recoverZcashAddress(String raw, Uri uri) {
  // `Uri.queryParameters` decodes every name and value, so a hostile escape
  // (`%FF`) throws out of the read. Recovery fails closed instead: refusing
  // hands the raw payload back, which downstream validation rejects.
  final query = _tryQueryParameters(uri);
  if (query == null) return null;
  final queryAddress = query['address']?.trim();
  if (queryAddress != null && queryAddress.isNotEmpty) return queryAddress;
  final path = _tryDecodeComponent(uri.path).trim();
  // `zcash://<address>/…` parses with a path of `/`, which is non-empty but
  // names no recipient. A path made only of separators has to read as empty
  // so the authority below still gets consulted.
  if (path.replaceAll('/', '').trim().isNotEmpty) return path;
  // `zcash://<address>` is not valid ZIP-321 (the parser rejects `//`), but
  // it is a shape scanners produce. Recover the authority from the raw
  // string: `uri.host` is lowercased, which corrupts the mixed case of a
  // transparent or TEX address.
  return _zcashAuthorityFromRaw(raw) ?? _indexedZcashAddress(query);
}

final _indexedAddressKeyPattern = RegExp(r'^address\.[1-9][0-9]{0,3}$');

/// Every name that reads as an address slot, well formed or not.
///
/// Classification is by prefix on purpose: `address.0`, `address.01`,
/// `address.10000` and `address.1x` all plainly *say* address, so they have to
/// be counted even though [_indexedAddressKeyPattern] — and the parser — refuse
/// them.
final _addressKeyPattern = RegExp(r'^address(\..*)?$');

bool _isRecipientSlot(String key) =>
    key == 'address' || _indexedAddressKeyPattern.hasMatch(key);

bool _hasMultipleRecipientSlots(Iterable<String> keys) {
  String? firstSlot;
  for (final key in keys.where(_isRecipientSlot)) {
    firstSlot ??= key;
    if (key != firstSlot) return true;
  }
  return false;
}

/// Read the raw query to preserve repeated keys. Decode their names the same
/// way recovery decodes them, so an encoded alias is counted too.
Iterable<String> _zcashAddressKeys(String raw) sync* {
  final queryStart = raw.indexOf('?');
  final positional = raw.substring(
    raw.indexOf(':') + 1,
    queryStart == -1 ? raw.length : queryStart,
  );
  if (positional.isNotEmpty && positional != '//') {
    yield 'address';
  }
  if (queryStart == -1) return;
  final query = raw.substring(queryStart + 1);

  for (final param in query.split('&')) {
    if (param.isEmpty) continue;
    final separator = param.indexOf('=');
    final rawName = separator == -1 ? param : param.substring(0, separator);
    final name = _decodedQueryName(rawName);
    if (_addressKeyPattern.hasMatch(name)) yield name;
  }
}

String _decodedQueryName(String rawName) {
  try {
    return Uri.decodeQueryComponent(rawName);
  } on ArgumentError {
    return rawName;
  } on FormatException {
    return rawName;
  }
}

/// [uri]'s decoded query, or null when a percent-escape in a name or a value
/// cannot be decoded. `Uri.queryParameters` throws in that case, and a scanned
/// payload must never turn into an exception escaping the scan callback.
Map<String, String>? _tryQueryParameters(Uri uri) {
  try {
    return uri.queryParameters;
  } on ArgumentError {
    return null;
  } on FormatException {
    return null;
  }
}

/// The authority of a `zcash://<authority>...` string, exactly as written.
String? _zcashAuthorityFromRaw(String raw) {
  const prefix = 'zcash://';
  if (raw.length <= prefix.length) return null;
  if (raw.substring(0, prefix.length).toLowerCase() != prefix) return null;

  final rest = raw.substring(prefix.length);
  var end = rest.length;
  for (final index in [
    rest.indexOf('?'),
    rest.indexOf('/'),
    rest.indexOf('#'),
  ]) {
    if (index != -1 && index < end) end = index;
  }
  final authority = rest.substring(0, end);
  if (authority.isEmpty) return null;
  final decoded = _tryDecodeComponent(authority).trim();
  return decoded.isEmpty ? null : decoded;
}

String _tryDecodeComponent(String value) {
  try {
    return Uri.decodeComponent(value);
  } on ArgumentError {
    return value;
  } on FormatException {
    return value;
  }
}

String? _indexedZcashAddress(Map<String, String> query) {
  for (final entry in query.entries) {
    if (!_indexedAddressKeyPattern.hasMatch(entry.key)) continue;
    final address = entry.value.trim();
    if (address.isNotEmpty) return address;
  }
  return null;
}

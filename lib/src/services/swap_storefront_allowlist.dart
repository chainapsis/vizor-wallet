import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../core/network/network_http_client.dart';

const kSwapStorefrontAllowlistUrl =
    'https://functions.vizor.cash/static/ios-swap-allowed-storefronts.json';
const kSwapStorefrontAllowlistCacheKey =
    'vizor_ios_swap_storefront_allowlist_v1';

/// Empty is a valid policy. A missing/malformed document is not a new policy.
Set<String>? decodeSwapStorefrontAllowlist(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) return null;
    final countries = decoded['allowedStorefronts'];
    if (countries is! List) return null;
    final alpha3 = RegExp(r'^[A-Z]{3}$');
    if (countries.any((code) => code is! String || !alpha3.hasMatch(code))) {
      return null;
    }
    return Set.unmodifiable(countries.cast<String>());
  } catch (_) {
    return null;
  }
}

abstract interface class SwapStorefrontAllowlistCache {
  Future<Set<String>?> read();
  Future<void> write(Set<String> countries);
}

class PreferencesSwapStorefrontAllowlistCache
    implements SwapStorefrontAllowlistCache {
  const PreferencesSwapStorefrontAllowlistCache();

  @override
  Future<Set<String>?> read() async {
    final prefs = await SharedPreferences.getInstance();
    final body = prefs.getString(kSwapStorefrontAllowlistCacheKey);
    return body == null ? null : decodeSwapStorefrontAllowlist(body);
  }

  @override
  Future<void> write(Set<String> countries) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = await prefs.setString(
      kSwapStorefrontAllowlistCacheKey,
      jsonEncode({'allowedStorefronts': countries.toList()..sort()}),
    );
    if (!saved) throw StateError('Could not save Swap storefront policy.');
  }
}

abstract interface class SwapStorefrontAllowlistSource {
  Future<Set<String>> fetch();
}

class HttpSwapStorefrontAllowlistSource
    implements SwapStorefrontAllowlistSource {
  HttpSwapStorefrontAllowlistSource({NetworkHttpClient? client})
    : _client = client ?? NetworkHttpClient();

  final NetworkHttpClient _client;

  @override
  Future<Set<String>> fetch() async {
    final response = await _client.request(
      'GET', // l10n-ignore: HTTP method, not user copy
      Uri.parse(kSwapStorefrontAllowlistUrl),
      headers: const {'accept': 'application/json'},
      timeout: const Duration(seconds: 20),
      maxBodyBytes: 16 * 1024,
      maxRedirects: 0,
    );
    if (response.statusCode != 200) {
      throw StateError(
        'Swap storefront policy returned ${response.statusCode}.',
      );
    }
    final countries = decodeSwapStorefrontAllowlist(
      utf8.decode(response.bodyBytes),
    );
    if (countries == null) {
      throw const FormatException('Invalid Swap storefront policy.');
    }
    return countries;
  }

  void close() => _client.close(force: true);
}

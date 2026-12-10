import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zcash_wallet/src/core/network/network_http_client.dart';
import 'package:zcash_wallet/src/services/swap_storefront_allowlist.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'accepts empty and expanded policies; validates the complete document',
    () {
      expect(
        decodeSwapStorefrontAllowlist('{"allowedStorefronts":[]}'),
        isEmpty,
      );
      expect(
        decodeSwapStorefrontAllowlist(
          '{"allowedStorefronts":["USA","CAN","USA"]}',
        ),
        {'USA', 'CAN'},
      );
      for (final body in [
        'not json',
        '[]',
        'null',
        '{}',
        '{"allowedStorefronts":null}',
        '{"allowedStorefronts":"USA"}',
        '{"allowedStorefronts":["USA",1]}',
        '{"allowedStorefronts":["US"]}',
        '{"allowedStorefronts":["usa"]}',
        '{"allowedStorefronts":[" USA"]}',
        '{"allowedStorefronts":["US1"]}',
        '{"allowedStorefronts":["USA\\n"]}',
      ]) {
        expect(decodeSwapStorefrontAllowlist(body), isNull, reason: body);
      }
    },
  );

  test(
    'persists and restores the whole list, including a replacement empty list',
    () async {
      SharedPreferences.setMockInitialValues({});
      const cache = PreferencesSwapStorefrontAllowlistCache();
      expect(await cache.read(), isNull);
      await cache.write({'USA', 'CAN'});
      expect(await const PreferencesSwapStorefrontAllowlistCache().read(), {
        'USA',
        'CAN',
      });
      await cache.write({});
      expect(
        await const PreferencesSwapStorefrontAllowlistCache().read(),
        isEmpty,
      );
    },
  );

  test('a malformed saved document is treated as no cache', () async {
    SharedPreferences.setMockInitialValues({
      kSwapStorefrontAllowlistCacheKey: '{"allowedStorefronts":true}',
    });
    expect(
      await const PreferencesSwapStorefrontAllowlistCache().read(),
      isNull,
    );
  });

  test(
    'fetches the policy through the shared client with bounded transport',
    () async {
      final client = _Client(200, '{"allowedStorefronts":["CAN"]}');
      final source = HttpSwapStorefrontAllowlistSource(client: client);
      addTearDown(source.close);
      expect(await source.fetch(), {'CAN'});
      expect(client.uri.toString(), kSwapStorefrontAllowlistUrl);
      expect(client.timeout, isNotNull);
      expect(client.limit, lessThanOrEqualTo(16 * 1024));
      expect(client.redirects, 0);
    },
  );

  for (final status in [204, 302, 404, 503]) {
    test('HTTP $status is a refresh failure, even with a valid body', () async {
      final source = HttpSwapStorefrontAllowlistSource(
        client: _Client(status, '{"allowedStorefronts":[]}'),
      );
      addTearDown(source.close);
      await expectLater(source.fetch(), throwsStateError);
    });
  }

  test('a malformed successful response is a refresh failure', () async {
    final source = HttpSwapStorefrontAllowlistSource(
      client: _Client(200, '{"allowedStorefronts":["USA",false]}'),
    );
    addTearDown(source.close);
    await expectLater(source.fetch(), throwsFormatException);
  });
}

class _Client extends NetworkHttpClient {
  _Client(this.status, this.body) : super(torDesired: () => false);
  final int status;
  final String body;
  Uri? uri;
  Duration? timeout;
  int? limit;
  int? redirects;

  @override
  Future<NetworkHttpResponse> request(
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    List<int> bodyBytes = const [],
    Duration? timeout,
    Future<void>? cancelSignal,
    int? maxBodyBytes,
    int maxRedirects = 5,
  }) async {
    expect(method, 'GET');
    this.uri = uri;
    this.timeout = timeout;
    limit = maxBodyBytes;
    redirects = maxRedirects;
    return NetworkHttpResponse(
      statusCode: status,
      bodyBytes: Uint8List.fromList(utf8.encode(body)),
    );
  }
}

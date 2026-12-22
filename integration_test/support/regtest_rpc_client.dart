import 'dart:convert';
import 'dart:io';

import 'package:zcash_wallet/src/rust/api/wallet.dart' as rust_wallet;

/// Direct node mining waits for lightwalletd. The host driver performs that
/// wait itself and can also control prepared funding and expiry.
class RegtestRpcClient {
  const RegtestRpcClient({
    this.lightwalletdUrl = defaultLightwalletdUrl,
    this.zcashdRpcUrl = defaultRpcUrl,
    this.driverUrl = const String.fromEnvironment(
      'ZCASH_E2E_DRIVER_URL',
      defaultValue: 'http://127.0.0.1:39068',
    ),
    this.requestId = 'regtest-e2e',
    this.log,
  });

  static const defaultLightwalletdUrl = String.fromEnvironment(
    'ZCASH_E2E_LIGHTWALLETD_URL',
    defaultValue: 'http://127.0.0.1:9067',
  );
  static const defaultRpcUrl = String.fromEnvironment(
    'ZCASH_E2E_ZCASHD_RPC_URL',
    defaultValue: 'http://127.0.0.1:18232',
  );

  final String lightwalletdUrl;
  final String zcashdRpcUrl;
  final String driverUrl;
  final String requestId;
  final void Function(String)? log;

  Future<void> mine(int blocks) async {
    log?.call('mining $blocks regtest blocks');

    final before = await rpc<int>('getblockcount');
    await rpc<List<Object?>>('generate', [blocks]);
    final targetHeight = before + blocks;
    final deadline = DateTime.now().add(const Duration(seconds: 30));

    while (DateTime.now().isBefore(deadline)) {
      final lightwalletdHeight = await rust_wallet.getLatestBlockHeight(
        lightwalletdUrl: lightwalletdUrl,
        network: 'regtest',
      );
      if (lightwalletdHeight.toInt() >= targetHeight) {
        log?.call('lightwalletd reached mined height $targetHeight');
        return;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }

    throw StateError(
      'Timed out waiting for lightwalletd height $targetHeight.',
    );
  }

  Future<void> mineViaDriver(int blocks) async {
    log?.call('requesting external mining of $blocks regtest blocks');
    await postDriver('/mine', {'blocks': blocks});
  }

  Future<Map<String, Object?>> postDriver(
    String path,
    Map<String, Object?> payload, {
    Duration timeout = const Duration(minutes: 2),
  }) async {
    final client = HttpClient();
    try {
      final request = await client
          .postUrl(Uri.parse('$driverUrl$path'))
          .timeout(timeout);
      final bodyBytes = utf8.encode(jsonEncode(payload));
      request.headers.contentType = ContentType.json;
      request.contentLength = bodyBytes.length;
      request.add(bodyBytes);

      final response = await request.close().timeout(timeout);
      final body = await utf8.decoder.bind(response).join().timeout(timeout);
      if (response.statusCode != HttpStatus.ok) {
        throw StateError(
          'E2E driver $path failed: HTTP ${response.statusCode}\n$body',
        );
      }
      return jsonDecode(body) as Map<String, Object?>;
    } finally {
      client.close(force: true);
    }
  }

  Future<T> rpc<T>(String method, [List<Object?> params = const []]) async {
    final client = HttpClient();
    try {
      final request = await client.postUrl(Uri.parse(zcashdRpcUrl));
      final credentials = base64Encode(utf8.encode('zcash:zcash'));
      request.headers
        ..set(HttpHeaders.authorizationHeader, 'Basic $credentials')
        ..contentType = ContentType.json;
      request.write(
        jsonEncode({
          'jsonrpc': '1.0',
          'id': requestId,
          'method': method,
          'params': params,
        }),
      );

      final response = await request.close();
      final body = await utf8.decoder.bind(response).join();
      if (response.statusCode != HttpStatus.ok) {
        throw StateError(
          'zcashd RPC $method failed: HTTP ${response.statusCode}',
        );
      }

      final decoded = jsonDecode(body) as Map<String, Object?>;
      final error = decoded['error'];
      if (error != null) {
        throw StateError('zcashd RPC $method failed: $error');
      }
      return decoded['result'] as T;
    } finally {
      client.close(force: true);
    }
  }
}

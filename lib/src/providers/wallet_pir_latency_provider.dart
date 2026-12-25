import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/network/network_http_client.dart';
import '../rust/api/pir_config.dart' as rust;
import '../services/wallet_pir/wallet_pir_latency.dart';
import 'network_privacy_provider.dart';

/// Fetch only public initialization documents. Never open a query session or
/// pass a wallet height, address or transaction to a candidate.
final walletPirServerProbeProvider = Provider<WalletPirServerProbe>((ref) {
  final client = NetworkHttpClient();
  return (baseUrl, cancelled) async {
    final tor = ref.read(networkPrivacyProvider).torEnabled;
    final stop = Completer<void>();
    void cancel() {
      if (!stop.isCompleted) stop.complete();
    }

    unawaited(cancelled.then((_) => cancel()));
    final timeout = Duration(seconds: tor ? 12 : 5);
    final timer = Timer(timeout, cancel);
    final watch = Stopwatch()..start();
    try {
      final urls = rust.walletPirProbeUrls(baseUrl: baseUrl);
      Future<Uint8List> get(int index, int limit) async {
        final response = await client.request(
          'GET', // l10n-ignore: HTTP method
          Uri.parse(urls[index]),
          headers: const {'Cache-Control': 'no-cache'},
          timeout: timeout,
          maxRedirects: 0,
          maxBodyBytes: limit,
          cancelSignal: stop.future,
        );
        if (response.statusCode != 200 || response.bodyBytes.length > limit) {
          throw const FormatException();
        }
        return response.bodyBytes;
      }

      final documents = await Future.wait([
        get(0, 256 * 1024),
        get(1, 1024 * 1024),
        get(2, 64 * 1024),
        get(3, 16 * 1024),
      ], eagerError: true);
      watch.stop();
      final report = await rust.inspectWalletPirServer(
        transparent: documents[0],
        enhance: documents[1],
        status: documents[2],
        receiver: documents[3],
      );
      if (stop.isCompleted) return const WalletPirPingSample.unavailable();
      return switch (report.compatibility) {
        rust.ApiPirCompatibility.compatible => WalletPirPingSample.available(
          watch.elapsed,
          heights: [
            report.enhanceHeight,
            report.statusHeight,
            report.receiverHeight,
            report.transparentHeight,
          ],
        ),
        rust.ApiPirCompatibility.incompatible =>
          const WalletPirPingSample.incompatible(),
        rust.ApiPirCompatibility.stale => const WalletPirPingSample.stale(),
        rust.ApiPirCompatibility.invalid =>
          const WalletPirPingSample.unavailable(),
      };
    } catch (_) {
      return const WalletPirPingSample.unavailable();
    } finally {
      timer.cancel();
      cancel();
    }
  };
});

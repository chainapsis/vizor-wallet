// Real desktop FRB transport, using public synthetic vectors only.
// Run with scripts/vault-e2e/run.sh --local-vault <path> --ffi.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/rust/api/vault.dart';
import 'package:zcash_wallet/src/rust/api/vault_batch.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/rust/wallet/vault/qr_transport.dart';

void main() {
  final sim = Platform.environment['VIZOR_VAULT_SIM'];
  final lib = Platform.environment['VIZOR_WALLET_FFI'];
  test(
    'real account scan and signing transport over loopback',
    () async {
      const timeout = Duration(seconds: 15);
      await RustLib.init(externalLibrary: ExternalLibrary.open(lib!));
      addTearDown(RustLib.dispose);
      final dir = await Directory.systemTemp.createTemp('wallet-sim-');
      addTearDown(() => dir.delete(recursive: true));
      final port = File('${dir.path}/port');
      final process = await Process.start(sim!, [
        'serve',
        '--listen',
        '127.0.0.1:0',
        '--port-file',
        port.path,
      ], includeParentEnvironment: false);
      addTearDown(() async {
        process.kill();
        await process.exitCode.timeout(timeout);
      });
      final deadline = Stopwatch()..start();
      int? number;
      while (number == null) {
        if (deadline.elapsed > timeout) throw TimeoutException('port');
        await Future<void>.delayed(const Duration(milliseconds: 20));
        if (port.existsSync()) {
          number = int.tryParse(port.readAsStringSync().trim());
        }
      }
      final url = Uri.http('127.0.0.1:$number', '/command');
      final client = HttpClient()..findProxy = (_) => 'DIRECT';
      addTearDown(() => client.close(force: true));
      var seq = 0;
      Future<Map<String, dynamic>> send(
        String op, [
        Map<String, Object> fields = const {},
      ]) async {
        final req = await client.postUrl(url).timeout(timeout);
        req.followRedirects = false;
        final data = utf8.encode(
          jsonEncode({'v': 2, 'seq': ++seq, 'op': op, ...fields}),
        );
        req.headers.contentType = ContentType.json;
        req.contentLength = data.length;
        req.add(data);
        final res = await req.close().timeout(timeout);
        expect(res.statusCode, 200);
        final reply =
            jsonDecode(
                  await res.transform(utf8.decoder).join().timeout(timeout),
                )
                as Map<String, dynamic>;
        expect(reply['seq'], seq);
        expect(reply['v'], 2);
        return reply;
      }

      expect(
        (await send('open', {'account': 'base', 'pq_keys': false}))['network'],
        'testnet',
      );
      final owner = await openVaultAccountScan(walletNetwork: 'test');
      addTearDown(() async {
        await closeVaultAccountScan(owner: owner);
      });
      final account = await send('account_qr', {'density': 0});
      VaultAccountScanResult? scanned;
      for (var i = 0; i < (account['frame_count'] as int); i++) {
        scanned = await receiveVaultAccountFrame(
          owner: owner,
          frame: Uint8List.fromList(
            ((await send('next', {'render': 'bytes'}))['frame'] as List)
                .cast<int>(),
          ),
        );
        if (scanned.account != null) break;
      }
      expect(scanned?.status, 'complete');
      expect(scanned?.account != null, isTrue);
      await send('done');
      final request = await File(
        'rust/src/wallet/vault/fixtures/independent/request.pb',
      ).readAsBytes();
      final transport = await vaultRoundTransport(
        request: request,
        qrProfile: VaultRequestQrProfile.mobile,
      );
      addTearDown(transport.cancel);
      final layout = await transport.requestPlayback();
      expect(layout.frameCount, greaterThan(2));
      expect(layout.lowDensityFrameCount, layout.frameCount * 2);
      // Send the second pair as two individual QRs in reverse order, then
      // switch back to grouped frames without restarting the Vault scanner.
      final frames = [
        (0, false),
        (3, true),
        (2, true),
        for (var i = 2; i < layout.frameCount; i++) (i, false),
      ];
      Map<String, dynamic>? review;
      for (final (index, lowDensity) in frames) {
        final result = await send('feed', {
          'frame': await transport.requestFrame(
            index: index,
            lowDensity: lowDensity,
          ),
        });
        if (result['event'] == 'reviewed') {
          review = result;
          break;
        }
        expect(result['event'], 'progress');
      }
      expect(review?['purpose'], 'payment');
      final content =
          jsonDecode(review!['review_json'] as String) as Map<String, dynamic>;
      expect(content['review_binding'] == review['binding'], isTrue);
      final display = await send('approve', {
        'binding': review['binding'] as String,
      });
      expect(display['event'], 'response_ready');
      VaultRoundResponseProgress? progress;
      for (var i = 0; i < (display['frame_count'] as int); i++) {
        final frame = await send('next', {'render': 'bytes'});
        progress = await transport.receiveResponseFrame(
          frame: Uint8List.fromList((frame['frame'] as List).cast<int>()),
        );
      }
      expect(progress?.nativeReceipt, isFalse);
      expect(progress?.response?.isNotEmpty, isTrue);
      expect((await send('done'))['event'], 'ready');
      expect((await send('close'))['event'], 'closed');
      expect(await process.exitCode.timeout(timeout), 0);
    },
    skip: sim == null || lib == null
        ? 'Requires the local simulator and Wallet dylib'
        : false,
  );
}

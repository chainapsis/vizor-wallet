import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'wallet/core/formatting/vault_qr_frame.dart';
import 'wallet/features/keystone/widgets/keystone_qr_painter.dart';
import 'vault_painter.dart';

const deadline = Duration(seconds: 15);

class Host {
  final Directory folder;
  final ServerSocket server;
  final Process wallet;
  final List<int> counts = List.filled(3, 0);
  final List<int> measured = List.filled(3, 0);
  final List<int> modules = List.filled(3, 0);
  late final StreamIterator<Socket> requests;
  late final Future<void> stdoutDone;
  late final Future<int> err;
  bool passed = false;
  int completed = 0;
  Host(this.folder, this.server, this.wallet) {
    requests = StreamIterator(server);
    err = wallet.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .fold<int>(0, (count, line) {
          for (final m in RegExp(
            r'optical decode failed family=\d+ modules=\d+|optical byte mismatch|optical helper ended|peer timeout or EOF|[a-z_]+\.rs:\d+:\d+|widget PNG header|widget PNG body|TimedOut|WouldBlock',
          ).allMatches(line)) {
            print('HOST_FAILURE ${m[0]}');
          }
          return count + 1;
        });
    stdoutDone = wallet.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .forEach((line) {
          final m = RegExp(
            r'PNG counts=\[([0-9, ]+)\] modules=\[([0-9, ]+)\]',
          ).firstMatch(line);
          if (m != null) {
            final values = m[1]!.split(', ').map(int.parse).toList();
            final sizes = m[2]!.split(', ').map(int.parse).toList();
            for (var i = 0; i < 3; i++) {
              measured[i] += values[i];
              if (sizes[i] > modules[i]) modules[i] = sizes[i];
            }
            completed++;
          }
          if (line.startsWith('test result: ok.')) passed = true;
          if (line.contains('optical decode failed') ||
              line.contains('optical helper ended'))
            print('HOST_DECODER_REJECT');
        });
  }
  static Future<Host> start() async {
    final folder = await Directory('/tmp').createTemp('vv-pixels-');
    final path = '${folder.path}/qr';
    final server = await ServerSocket.bind(
      InternetAddress(path, type: InternetAddressType.unix),
      0,
    );
    try {
      final env = Platform.environment;
      final child = await Process.start(
        env['WALLET_TEST_BIN']!,
        [
          // One or more space-separated filters; a test runs if any matches.
          ...env['WALLET_TEST_FILTER']!.split(' ').where((f) => f.isNotEmpty),
          '--ignored',
          '--test-threads=1',
          '--nocapture',
        ],
        workingDirectory: env['WALLET_RUST_DIR']!,
        includeParentEnvironment: false,
        environment: {
          'VIZOR_VAULT_SIM': env['VIZOR_VAULT_SIM']!,
          'VIZOR_VAULT_E2E_OPTICAL': env['VIZOR_VAULT_E2E_OPTICAL']!,
          'VAULT_FLUTTER_SOCKET': path,
          'TMPDIR': folder.path,
          if (env['HOME'] != null) 'HOME': env['HOME']!,
          if (env['SAPLING_PARAMS_DIR'] != null)
            'SAPLING_PARAMS_DIR': env['SAPLING_PARAMS_DIR']!,
          if (env['VIZOR_VAULT_HWKS_FIXTURES'] != null)
            'VIZOR_VAULT_HWKS_FIXTURES': env['VIZOR_VAULT_HWKS_FIXTURES']!,
        },
      );
      return Host(folder, server, child);
    } catch (_) {
      await server.close();
      await folder.delete(recursive: true);
      rethrow;
    }
  }

  Future<Socket?> next() async {
    final socket = await Future.any<Socket?>([
      requests.moveNext().then((ok) => ok ? requests.current : null),
      wallet.exitCode.then((_) => null),
    ]).timeout(Duration(seconds: 45));
    return socket;
  }

  Future<void> cleanup() async {
    await requests.cancel();
    await server.close();
    await wallet.exitCode.timeout(
      deadline,
      onTimeout: () {
        wallet.kill();
        return wallet.exitCode;
      },
    );
    await stdoutDone;
    await err;
    await folder.delete(recursive: true);
  }
}

Future<Uint8List> readFrame(Socket s) async {
  final builder = BytesBuilder();
  await for (final part in s.timeout(deadline)) {
    builder.add(part);
    if (builder.length > 4 + QrFrame.byteLength(117)) throw StateError('frame cap');
    if (builder.length >= 4) {
      final bytes = builder.toBytes();
      final size = ByteData.sublistView(bytes).getUint16(2);
      if (size + 4 == bytes.length) return bytes;
    }
  }
  throw StateError('early EOF');
}

void main() {
  testWidgets('synthetic Wallet and Vault widget pixels', (tester) async {
    final host = (await tester.runAsync(Host.start))!;
    final key = GlobalKey();
    try {
      for (var n = 0; n < 500; n++) {
        final socket = await tester.runAsync(host.next);
        if (socket == null) break;
        QrFrame? frame;
        try {
          final bytes = (await tester.runAsync(() => readFrame(socket)))!;
          final family = bytes[0];
          final side = bytes[1];
          final body = Uint8List.sublistView(bytes, 4);
          final outgoing = family == 1;
          if (family > 2 || outgoing != (side == 0))
            throw StateError('invalid family');
          const dimension = 360.0;
          const pixelRatio = 2.0;
          Widget qr;
          if (outgoing) {
            final image = encodeVaultRequest(body);
            expect(image.moduleCount, lessThanOrEqualTo(117));
            qr = ColoredBox(
              color: Colors.white,
              child: CustomPaint(painter: KeystoneQrPainter(image, pixelRatio)),
            );
          } else {
            frame = QrFrame.fromNativeBytes(side, body);
            qr = CustomPaint(painter: QrMatrixPainter(frame));
          }
          await tester.pumpWidget(
            Directionality(
              textDirection: TextDirection.ltr,
              child: Center(
                child: RepaintBoundary(
                  key: key,
                  child: SizedBox.square(dimension: dimension, child: qr),
                ),
              ),
            ),
          );
          await tester.pump();
          final boundary =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          await tester.runAsync(() async {
            final image = await boundary.toImage(pixelRatio: pixelRatio);
            try {
              if (image.width != dimension * 2 || image.height != dimension * 2)
                throw StateError('raster size');
              final data = (await image.toByteData(
                format: ui.ImageByteFormat.png,
              ))!;
              final png = Uint8List.sublistView(data);
              if (png.length > 1024 * 1024) throw StateError('PNG cap');
              socket.add(
                (ByteData(4)..setUint32(0, png.length)).buffer.asUint8List(),
              );
              socket.add(png);
              await socket.flush().timeout(deadline);
              await socket.close().timeout(deadline);
              host.counts[family]++;
            } finally {
              image.dispose();
            }
          });
        } finally {
          socket.destroy();
          frame?.close();
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      await tester.runAsync(host.cleanup);
    }
    final rc = await tester.runAsync(() => host.wallet.exitCode);
    final errors = await tester.runAsync(() => host.err);
    print(
      'HOST_COUNTS ${host.counts} VERIFIED ${host.measured} MODULES ${host.modules} PEERS ${host.completed} EXIT $rc ERR $errors',
    );
    expect(rc, 0);
    expect(errors, 0);
    expect(host.passed, isTrue);
    expect(host.completed, greaterThan(0));
    expect(host.counts, host.measured);
    // Every frame drawn fits Vault's side bound; a family the selected
    // scenarios never exchanged stays at zero.
    for (var i = 0; i < 3; i++) {
      expect(host.modules[i] > 0, host.counts[i] > 0);
      expect(host.modules[i], lessThanOrEqualTo(117));
    }
    expect(host.counts.any((n) => n > 0), isTrue);
    // The full smoke suite exchanges every family.
    if (Platform.environment['WALLET_TEST_FULL'] == '1') {
      expect(host.counts.every((n) => n > 0), isTrue);
    }
  }, timeout: const Timeout(Duration(minutes: 4)));
}

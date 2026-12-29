// Private, ephemeral pipes only. Do not log packets, child stderr or QR images.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/formatting/vault_qr_frame.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/keystone_qr_painter.dart';

typedef Packet = Map<String, dynamic>;

class VaultPipe {
  VaultPipe._(this._process, this._prefix)
    : _lines = StreamIterator(
        _process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      ) {
    _diagnostics = _process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .forEach((line) {
          // Keep only a Rust panic location, never the panic contents.
          final at = RegExp(
            r'panicked at (src/[a-zA-Z0-9_/]+\.rs:\d+:\d+):$',
          ).firstMatch(line);
          if (at != null) _location = at[1]!;
        });
  }

  final Process _process;
  final StreamIterator<String> _lines;
  final String _prefix;
  late final Future<void> _diagnostics;
  String _location = '';
  int _exchanges = 0;
  static const _timeout = Duration(seconds: 90);

  static Future<VaultPipe> start(
    String program,
    List<String> arguments, {
    String prefix = '',
    Map<String, String> environment = const {},
  }) async {
    final child = await Process.start(
      Platform.environment[program]!,
      arguments,
      includeParentEnvironment: false,
      environment: {'TMPDIR': Directory.systemTemp.path, ...environment},
    );
    final pipe = VaultPipe._(child, prefix);
    addTearDown(pipe._dispose);
    return pipe;
  }

  Future<Packet> read() async {
    while (await _lines.moveNext().timeout(_timeout)) {
      if (!_lines.current.startsWith(_prefix)) continue;
      try {
        return jsonDecode(_lines.current.substring(_prefix.length)) as Packet;
      } on FormatException {
        throw StateError('Invalid peer reply');
      }
    }
    final status = await _process.exitCode.timeout(_timeout);
    await _diagnostics;
    throw StateError(
      '${_prefix.isEmpty ? 'Vault CLI' : _prefix} closed its pipe '
      'after $_exchanges exchanges (exit $status) $_location',
    );
  }

  Future<Packet> exchange(Object value) async {
    _exchanges++;
    _process.stdin.writeln(jsonEncode(value));
    await _process.stdin.flush().timeout(_timeout);
    return read();
  }

  Future<void> finish({int expectedExit = 0}) async {
    await _process.stdin.close();
    expect(await _process.exitCode.timeout(_timeout), expectedExit);
  }

  Future<void> _dispose() async {
    try {
      await _process.stdin.close();
    } on IOException {
      // A terminal policy refusal can close the peer's end first.
    }
    await _lines.cancel();
    try {
      await _process.exitCode.timeout(const Duration(seconds: 3));
    } on TimeoutException {
      _process.kill();
      await _process.exitCode.timeout(const Duration(seconds: 5));
    }
  }
}

// Send actual Wallet painter pixels to the GUI's Vision camera. The original
// bytes are never given to the GUI, even as an expected value.
Future<String> _png(Uint8List bytes) async {
  const side = 720;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)
    ..drawColor(const ui.Color(0xffffffff), ui.BlendMode.src);
  KeystoneQrPainter(
    encodeVaultRequest(bytes),
    1,
  ).paint(canvas, const ui.Size.square(720));
  final picture = recorder.endRecording();
  final image = await picture.toImage(side, side);
  try {
    final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    return base64Encode(Uint8List.sublistView(png));
  } finally {
    image.dispose();
    picture.dispose();
  }
}

class VaultPeer {
  VaultPeer._(this._pipe, this._gui);
  final VaultPipe _pipe;
  final bool _gui;
  var _seq = 0;
  late String _commitment;
  String? _binding;

  static Future<VaultPeer> open({
    required bool pq,
    String network = 'testnet',
  }) async {
    final gui = switch (Platform.environment['VIZOR_VAULT_MODE']) {
      'gui' => true,
      'cli' => false,
      _ => throw StateError('Missing Vault mode'),
    };
    final peer = VaultPeer._(
      gui
          ? await VaultPipe.start('VIZOR_VAULT_GUI', [], prefix: 'VAULT_GUI ')
          : await VaultPipe.start('VIZOR_VAULT_SIM', ['stdio']),
      gui,
    );
    final ready = await peer._send('open', 'ready', {
      'network': network,
      'account': 'base',
      'pq_keys': pq,
    });
    expect(ready['network'], network);
    peer._commitment = ready['account_commitment'] as String;
    return peer;
  }

  Future<Packet> _send(
    String op,
    String event, [
    Packet fields = const {},
  ]) async {
    final reply = await _pipe.exchange({
      'v': 2,
      'seq': ++_seq,
      'op': op,
      ...fields,
    });
    expect(reply['v'], 2);
    expect(reply['seq'], _seq);
    if (_gui && reply['event'] == 'failed') {
      final stage = reply['stage'];
      if (stage is String && RegExp(r'^[a-zA-Z.-]{1,64}$').hasMatch(stage)) {
        throw StateError('Vault GUI failed during $stage');
      }
    }
    expect(reply['event'], event, reason: 'Vault command $op');
    return reply;
  }

  Future<List<Uint8List>> _display(Packet reply) async {
    final frames = <Uint8List>[];
    if (_gui) {
      for (final frame in reply['frames'] as List) {
        frames.add(base64Decode(frame as String));
      }
    } else {
      for (var i = 0; i < (reply['frame_count'] as int); i++) {
        final next = await _send('next', 'frame', {'render': 'bytes'});
        frames.add(Uint8List.fromList((next['frame'] as List).cast<int>()));
      }
      await _send('done', 'ready');
    }
    expect(frames.isNotEmpty, isTrue);
    return frames;
  }

  Future<List<Uint8List>> account() async =>
      _display(await _send('account_qr', 'account_ready', {'density': 0}));

  Future<String> verifyAddress(String address) async {
    expect(address.isNotEmpty, isTrue);
    if (_gui) {
      // The mobile UI generates a fresh diversifier on every disclosure.
      // The Wallet fixture validates ownership of both external receivers.
      final shown = await _send('address', 'address');
      return shown['address'] as String;
    }
    final result = await _send('verify_address', 'address_verified', {
      'payload': address,
    });
    expect(result['verdict'], 1);
    expect(result['active_network'], 2);
    expect(result['detected_network'], 2);
    expect(result['address'] == address, isTrue);
    return result['address'] as String;
  }

  // Only the CLI supports selecting another network. A mismatched request
  // must end that session before a review can be approved.
  static Future<void> _checkNetworkRefusal(List<Uint8List> frames) async {
    final other = await VaultPeer.open(pq: false, network: 'mainnet');
    for (final frame in frames.take(frames.length - 1)) {
      await other._send('feed', 'progress', {'frame': frame});
    }
    final refusal = await other._send('feed', 'refused', {
      'frame': frames.last,
    });
    expect(refusal['code'], 'policy');
    expect(refusal['status'], 'NetworkMismatch');
    await other._pipe.finish(expectedExit: 10);
  }

  Future<VaultPeer> cancelScan(List<Uint8List> frames) async {
    if (_gui) {
      await _send('cancel', 'cancelled', {
        'images': [await _png(frames.first)],
      });
      return this;
    }
    await _send('feed', 'progress', {'frame': frames.first});
    await _send('cancel', 'cancelled');
    // The CLI retires its entire session on cancellation. The app returns
    // to Home, so its next scan must use the same device.
    await _pipe.finish();
    await _checkNetworkRefusal(frames);
    final replacement = await VaultPeer.open(pq: false);
    expect(replacement._commitment == _commitment, isTrue);
    return replacement;
  }

  Future<void> review(
    List<Uint8List> frames, {
    required String digest,
    required String recipient,
    required int amount,
    required bool tex,
  }) async {
    final Packet review;
    if (_gui) {
      review = await _send('review', 'reviewed', {
        'images': [for (final frame in frames) await _png(frame)],
      });
    } else {
      for (var i = 0; i < frames.length; i++) {
        await _send('feed', i == frames.length - 1 ? 'reviewed' : 'progress', {
          'frame': frames[i],
        });
      }
      final result = await _send('review', 'reviewed');
      review = jsonDecode(result['review_json'] as String) as Packet;
      expect(review['review_binding'] == result['binding'], isTrue);
    }
    expect(review['network'], 'testnet');
    expect(review['purpose'], 'payment');
    expect(review['account_commitment'] == _commitment, isTrue);
    expect(review['request_digest'] == digest, isTrue);
    final content = review['content'] as Packet;
    final members = content['members'] as List;
    expect(members.length, tex ? 2 : 1);
    expect((content['verified_intermediates'] as List).length, tex ? 1 : 0);
    final outputs = members.last['review']['outputs'] as List;
    final payee = outputs.singleWhere((o) => o['role'] == 'external_payment');
    expect(
      payee['address'] == recipient,
      isTrue,
      reason: 'Vault must preserve the entered address',
    );
    expect(payee['amount_zat'], amount);
    _binding = review['review_binding'] as String;
    expect(_binding!.length, 64);
  }

  Future<void> reject() async {
    await _send('reject', 'rejected');
    _binding = null;
  }

  Future<List<Uint8List>> approve() async {
    final result = await _send('approve', 'response_ready', {
      'binding': _binding!,
    });
    _binding = null;
    return _display(result);
  }

  Future<void> close() async {
    await _send('close', 'closed');
    await _pipe.finish();
  }
}

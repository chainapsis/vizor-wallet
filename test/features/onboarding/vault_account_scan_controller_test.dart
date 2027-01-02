import 'package:zcash_wallet/src/core/l10n/vault_copy.dart';
import '../../support/test_l10n.dart';
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_account_scan_controller.dart';
import 'package:zcash_wallet/src/rust/api/vault.dart' as native;
import 'package:zcash_wallet/src/features/onboarding/shared/account_persona_draft.dart';

// Synthetic bridge fixtures exercise ownership. Rust tests admit real UFVKs.
native.VaultAccountExport account({
  int index = 0,
  Uint8List? bytes,
  String? name,
}) => native.VaultAccountExport(
  seedFingerprint: Uint8List.fromList(List.filled(32, 7)),
  canonicalBytes: bytes ?? Uint8List.fromList([1, 2, 3]),
  ufvk: 'public-bridge-fixture',
  accountIndex: index,

  accountCommitment: Uint8List(32),

  quantumSafeKeys: 0,
  hasShieldedKeys: false,
  displayName: name,
);

native.VaultAccountScanResult complete([native.VaultAccountExport? value]) =>
    native.VaultAccountScanResult(
      status: 'complete',
      uniqueParts: 0,
      sourceParts: 0,
      account: value ?? account(),
    );

class ScanApi implements VaultAccountScanApi {
  final opened = <String>[];
  final closed = <String>[];
  final frames = <(String, int)>[];
  Completer<String>? openGate;
  Completer<void>? closeGate;
  Completer<native.VaultAccountScanResult>? receiveGate;
  int closeFailures = 0;
  String? active;

  @override
  Future<String> open(String network) async {
    opened.add(network);
    final owner =
        await (openGate?.future ?? Future.value('scan-${opened.length}'));
    if (active != null) throw StateError('busy');
    return active = owner;
  }

  @override
  Future<void> close(String owner) async {
    closed.add(owner);
    if (closeFailures > 0) {
      closeFailures--;
      throw StateError('private close detail');
    }
    await closeGate?.future;
    if (active == owner) active = null;
  }

  @override
  Future<native.VaultAccountScanResult> receive(
    String owner,
    Uint8List frame,
  ) async {
    frames.add((owner, frame.first));
    try {
      final result =
          await (receiveGate?.future ??
              Future.value(
                native.VaultAccountScanResult(
                  status: 'pending',
                  uniqueParts: frames.length.clamp(0, 2),
                  sourceParts: 2,
                ),
              ));
      if (result.status == 'complete' && active == owner) active = null;
      return result;
    } catch (_) {
      if (active == owner) active = null;
      rethrow;
    }
  }
}

Future<void> tick() => Future<void>.delayed(Duration.zero);

void main() {
  test(
    'new account suggestion clamps graphemes and preserves an edited persona',
    () {
      final draft = VaultAccountDraft.fromNative(
        walletNetwork: 'test',
        account: account(name: 'a' * 64),
      );
      expect(draft.displayName, 'a' * 64);
      expect(draft.suggestedAccountName, 'a' * 20);
      final emoji = VaultAccountDraft.fromNative(
        walletNetwork: 'test',
        account: account(name: '👨‍👩‍👧‍👦👨‍👩‍👧‍👦'),
      );
      expect(emoji.suggestedAccountName, emoji.displayName);
      final kept = AccountPersonaDraft(
        initialPersona: const AccountPersona(
          name: 'My local name',
          profilePictureId: 'public-fixture',
        ),
        initialName: draft.suggestedAccountName,
      );
      expect(kept.nameController.text, 'My local name');
      kept.dispose();
      for (final name in [null, '', '   ', 'a' * 65]) {
        final absent = VaultAccountDraft.fromNative(
          walletNetwork: 'test',
          account: account(name: name),
        );
        expect(absent.displayName, isNull);
        expect(absent.suggestedAccountName, isNull);
      }
    },
  );

  test(
    'untrusted account name control and bidi characters never reach display',
    () {
      for (final name in [
        'Savings\nOverride',
        'safe\u202Eevil',
        'safe\u2066evil',
        'safe\u0085evil',
      ]) {
        final original = account(name: name);
        final draft = VaultAccountDraft.fromNative(
          walletNetwork: 'test',
          account: original,
        );
        expect(draft.displayName, isNull);
        expect(draft.canonicalBytes, original.canonicalBytes);
      }
      final draft = VaultAccountDraft.fromNative(
        walletNetwork: 'test',
        account: account(name: '  여행 😀  '),
      );
      expect(draft.displayName, '여행 😀');
    },
  );

  for (final (status, message) in [
    (
      'wrong_network',
      'Use the same network in Vizor and Vizor Vault, then scan again.',
    ),
    ('wrong_qr', 'On Vizor Vault, open Connect wallet, then scan that QR.'),
    ('update_required', 'Update Vizor to read this QR.'),
    ('invalid_qr', 'Could not read this account QR. Start a new scan.'),
    ('closed', 'Scanning stopped. Start a new scan.'),
  ]) {
    test(
      'safe native cause $status retires without producing a draft',
      () async {
        final api = ScanApi()..receiveGate = Completer();
        final controller = VaultAccountScanController(
          api: api,
          retirements: VaultAccountScanRetirements(),
        );
        addTearDown(controller.dispose);
        await controller.start('test');
        final receiving = controller.receive(Uint8List.fromList([3]));
        api.receiveGate!.complete(
          native.VaultAccountScanResult(
            status: status,
            uniqueParts: 0,
            sourceParts: 0,
          ),
        );
        await receiving;
        expect(controller.state.phase, VaultAccountScanPhase.error);
        expect(_shownVaultText(controller.state.error), message);
        expect(controller.state.draft, isNull);
        expect(api.closed, ['scan-1']);
      },
    );
  }
  test(
    'current pairing draft keeps exact bytes and rejects unsupported networks',
    () {
      final draft = VaultAccountDraft.fromNative(
        walletNetwork: 'main',
        account: account(),
      );
      expect(draft.canonicalBytes, orderedEquals([1, 2, 3]));
      expect(
        () => VaultAccountDraft.fromNative(
          walletNetwork: 'regtest',
          account: account(),
        ),
        throwsFormatException,
      );
    },
  );
  test(
    'throwing retirement remains retained without poisoning later drains',
    () async {
      final retirements = VaultAccountScanRetirements();
      var attempts = 0;
      retirements.retain(() async {
        attempts++;
        throw StateError('synthetic cleanup uncertainty');
      });
      expect(await retirements.drain(), isFalse);
      expect(await retirements.drain(), isFalse);
      expect(attempts, greaterThanOrEqualTo(2));
    },
  );
  test(
    'disposed close failure is retained and retried before another controller opens',
    () async {
      final api = ScanApi();
      final retirements = VaultAccountScanRetirements();
      final first = VaultAccountScanController(
        api: api,
        retirements: retirements,
      );
      await first.start('test');
      api.closeFailures = 1;
      first.dispose();
      await tick();
      expect(api.active, 'scan-1');
      final replacement = VaultAccountScanController(
        api: api,
        retirements: retirements,
      );
      addTearDown(replacement.dispose);
      await replacement.start('test');
      expect(api.closed, ['scan-1', 'scan-1']);
      expect(api.active, 'scan-2');
      expect(replacement.state.phase, VaultAccountScanPhase.scanning);
      await retirements.drain();
      expect(api.closed, [
        'scan-1',
        'scan-1',
      ], reason: 'retired job cannot close replacement');
    },
  );

  test(
    'replacement drains a disposed controller while its open is still pending',
    () async {
      final api = ScanApi()..openGate = Completer();
      final retirements = VaultAccountScanRetirements();
      final first = VaultAccountScanController(
        api: api,
        retirements: retirements,
      );
      final opening = first.start('test');
      await tick();
      first.dispose();
      final replacement = VaultAccountScanController(
        api: api,
        retirements: retirements,
      );
      addTearDown(replacement.dispose);
      final startReplacement = replacement.start('test');
      await tick();
      expect(api.opened, ['test']);
      final gate = api.openGate!;
      api.openGate = null;
      gate.complete('abandoned');
      await Future.wait([
        opening,
        startReplacement,
      ]).timeout(const Duration(seconds: 2));
      expect(api.closed, ['abandoned']);
      expect(api.active, 'scan-2');
    },
  );

  test(
    'synchronous start-dispose-start cannot wait for its own retirement',
    () async {
      final api = ScanApi();
      final retirements = VaultAccountScanRetirements();
      final first = VaultAccountScanController(
        api: api,
        retirements: retirements,
      );
      final opening = first.start('test');
      first.dispose();
      final replacement = VaultAccountScanController(
        api: api,
        retirements: retirements,
      );
      addTearDown(replacement.dispose);
      await Future.wait([
        opening,
        replacement.start('test'),
      ]).timeout(const Duration(seconds: 2));
      expect(api.opened, ['test']);
      expect(api.active, 'scan-1');
    },
  );

  test(
    'late open after cancellation closes only that returned owner',
    () async {
      final api = ScanApi()..openGate = Completer();
      final controller = VaultAccountScanController(
        api: api,
        retirements: VaultAccountScanRetirements(),
      );
      addTearDown(controller.dispose);
      final start = controller.start('test');
      await tick();
      final cancelled = controller.cancel();
      api.openGate!.complete('old');
      await Future.wait([start, cancelled]);
      expect(api.closed, ['old']);
      expect(api.active, isNull);
      expect(controller.state.phase, VaultAccountScanPhase.idle);
      expect(controller.state.draft, isNull);
    },
  );

  test(
    'replacement waits for exact close and a late native frame to drain',
    () async {
      final api = ScanApi();
      final controller = VaultAccountScanController(
        api: api,
        retirements: VaultAccountScanRetirements(),
      );
      addTearDown(controller.dispose);
      await controller.start('test');
      api.receiveGate = Completer();
      final receive = controller.receive(Uint8List.fromList([4]));
      api.closeGate = Completer();
      final cancel = controller.cancel();
      final restart = controller.start('test');
      await tick();
      expect(api.closed, ['scan-1']);
      expect(api.opened, ['test']);
      api.closeGate!.complete();
      await tick();
      expect(api.opened, ['test'], reason: 'native frame is still pending');
      api.receiveGate!.complete(complete());
      await Future.wait([receive, cancel, restart]);
      expect(api.active, 'scan-2');
      expect(api.closed, ['scan-1']);
      expect(controller.state.draft, isNull);
      expect(controller.state.phase, VaultAccountScanPhase.scanning);
    },
  );

  test(
    'camera input has one native receive in flight and no backlog',
    () async {
      final api = ScanApi();
      final controller = VaultAccountScanController(
        api: api,
        retirements: VaultAccountScanRetirements(),
      );
      addTearDown(controller.dispose);
      await controller.start('test');
      api.receiveGate = Completer();
      final first = controller.receive(Uint8List.fromList([1]));
      await controller.receive(Uint8List.fromList([2]));
      await tick();
      expect(api.frames, [('scan-1', 1)]);
      api.receiveGate!.complete(
        const native.VaultAccountScanResult(
          status: 'pending',
          uniqueParts: 1,
          sourceParts: 2,
        ),
      );
      await first;
      api.receiveGate = null;
      await controller.receive(Uint8List.fromList([1]));
      expect(
        api.frames,
        hasLength(2),
        reason: 'the SDK owns duplicate accounting across density changes',
      );
      await controller.receive(Uint8List.fromList([2]));
      expect(api.frames, [('scan-1', 1), ('scan-1', 1), ('scan-1', 2)]);
    },
  );

  test(
    'a completed export is copied and native completion needs no close',
    () async {
      final api = ScanApi()..receiveGate = Completer();
      final controller = VaultAccountScanController(
        api: api,
        retirements: VaultAccountScanRetirements(),
      );
      addTearDown(controller.dispose);
      await controller.start('test');
      final bytes = Uint8List.fromList([1, 2, 3]);
      final frame = controller.receive(Uint8List.fromList([5]));
      api.receiveGate!.complete(complete(account(bytes: bytes)));
      await frame;
      final draft = controller.state.draft!;
      expect(bytes, [0, 0, 0]);
      final view = draft.canonicalBytes;
      expect(() => view.fillRange(0, view.length, 9), throwsUnsupportedError);
      expect(draft.canonicalBytes, [1, 2, 3]);
      expect(draft.matchesNetwork('test'), isTrue);
      expect(draft.matchesNetwork('main'), isFalse);
      expect(api.closed, isEmpty);
      await controller.cancel();
      expect(view, [0, 0, 0]);
      expect(controller.state.draft, isNull);
      expect(api.closed, isEmpty);
    },
  );

  test(
    'native failure is redacted and drains without awaiting its own handler',
    () async {
      final api = ScanApi()..receiveGate = Completer();
      final controller = VaultAccountScanController(
        api: api,
        retirements: VaultAccountScanRetirements(),
      );
      addTearDown(controller.dispose);
      await controller.start('test');
      final read = controller.receive(Uint8List.fromList([6]));
      api.receiveGate!.completeError(StateError('private-viewing-key'));
      await read.timeout(const Duration(seconds: 2));
      expect(controller.state.phase, VaultAccountScanPhase.error);
      expect(
        _shownVaultText(controller.state.error),
        isNot(contains('private-viewing-key')),
      );
      expect(_shownVaultText(controller.state.error), contains('new scan'));
      expect(api.closed, ['scan-1']);
      await controller.receive(Uint8List.fromList([7]));
      expect(api.frames, hasLength(1));
    },
  );

  test(
    'failed retirement retains exact owner and prevents replacement open',
    () async {
      final api = ScanApi();
      final controller = VaultAccountScanController(
        api: api,
        retirements: VaultAccountScanRetirements(),
      );
      addTearDown(controller.dispose);
      await controller.start('test');
      api.closeFailures = 2;
      await controller.cancel();
      expect(
        _shownVaultText(controller.state.error),
        contains('previous scan'),
      );
      await controller.start('test');
      expect(api.opened, ['test']);
      expect(api.active, 'scan-1');
      await controller.start('test');
      expect(api.closed, ['scan-1', 'scan-1', 'scan-1']);
      expect(api.active, 'scan-2');
    },
  );

  test(
    'network change retires a pending open before opening mainnet',
    () async {
      final api = ScanApi()..openGate = Completer();
      final controller = VaultAccountScanController(
        api: api,
        retirements: VaultAccountScanRetirements(),
      );
      addTearDown(controller.dispose);
      final testnet = controller.start('test');
      await tick();
      final mainnet = controller.start('main');
      api.openGate!.complete('old-testnet');
      await Future.wait([testnet, mainnet]);
      expect(api.opened, ['test', 'main']);
      expect(api.closed, ['old-testnet']);
      expect(controller.state.phase, VaultAccountScanPhase.scanning);
      expect(controller.state.draft, isNull);
      api.openGate = null;
      await controller.start('test');
      expect(controller.state.phase, VaultAccountScanPhase.scanning);
      expect(api.active, 'scan-3');
    },
  );

  test(
    'network change rejects a late complete and clears completed draft',
    () async {
      final api = ScanApi()..receiveGate = Completer();
      final controller = VaultAccountScanController(
        api: api,
        retirements: VaultAccountScanRetirements(),
      );
      addTearDown(controller.dispose);
      await controller.start('test');
      final read = controller.receive(Uint8List.fromList([8]));
      final mainnet = controller.start('main');
      final lateBytes = Uint8List.fromList([1, 2, 3]);
      api.receiveGate!.complete(complete(account(bytes: lateBytes)));
      await Future.wait([read, mainnet]);
      expect(lateBytes, [0, 0, 0]);
      expect(controller.state.draft, isNull);
      expect(controller.state.phase, VaultAccountScanPhase.scanning);
    },
  );

  for (final frame in [Uint8List(0), Uint8List(1569)]) {
    test(
      'oversized or empty camera input closes before native ingress: ${frame.length}',
      () async {
        final api = ScanApi();
        final controller = VaultAccountScanController(
          api: api,
          retirements: VaultAccountScanRetirements(),
        );
        addTearDown(controller.dispose);
        await controller.start('test');
        await controller.receive(frame);
        expect(api.frames, isEmpty);
        expect(api.closed, ['scan-1']);
        expect(controller.state.phase, VaultAccountScanPhase.error);
      },
    );
  }

  test('native unique-budget refusal retires the same account owner', () async {
    final api = ScanApi();
    final controller = VaultAccountScanController(
      api: api,
      retirements: VaultAccountScanRetirements(),
    );
    addTearDown(controller.dispose);
    await controller.start('test');
    for (var index = 0; index < 256; index++) {
      await controller.receive(Uint8List.fromList([index]));
    }
    expect(api.frames, hasLength(256));
    expect(controller.state.phase, VaultAccountScanPhase.scanning);
    api.receiveGate = Completer()
      ..complete(
        const native.VaultAccountScanResult(
          status: 'invalid_qr',
          uniqueParts: 0,
          sourceParts: 0,
        ),
      );
    await controller.receive(Uint8List.fromList([9]));
    expect(api.frames, hasLength(257));
    expect(api.closed, ['scan-1']);
  });

  test('native byte-budget refusal retires the same account owner', () async {
    final api = ScanApi();
    final controller = VaultAccountScanController(
      api: api,
      retirements: VaultAccountScanRetirements(),
    );
    addTearDown(controller.dispose);
    await controller.start('test');
    for (var index = 0; index < 128; index++) {
      await controller.receive(Uint8List(1568)..first = index);
    }
    expect(api.frames, hasLength(128));
    api.receiveGate = Completer()
      ..complete(
        const native.VaultAccountScanResult(
          status: 'invalid_qr',
          uniqueParts: 0,
          sourceParts: 0,
        ),
      );
    await controller.receive(Uint8List.fromList([9]));
    expect(api.frames, hasLength(129));
    expect(api.closed, ['scan-1']);
  });

  for (final (index, invalid) in [
    const native.VaultAccountScanResult(
      status: 'complete',
      uniqueParts: 0,
      sourceParts: 0,
    ),
    const native.VaultAccountScanResult(
      status: 'unknown',
      uniqueParts: 1,
      sourceParts: 2,
    ),
    const native.VaultAccountScanResult(
      status: 'pending',
      uniqueParts: 1,
      sourceParts: 129,
    ),
  ].indexed) {
    test(
      'inconsistent native admission cannot publish a pairing draft: $index',
      () async {
        final api = ScanApi()..receiveGate = Completer();
        final controller = VaultAccountScanController(
          api: api,
          retirements: VaultAccountScanRetirements(),
        );
        addTearDown(controller.dispose);
        await controller.start('test');
        final read = controller.receive(Uint8List.fromList([10]));
        api.receiveGate!.complete(invalid);
        await read;
        expect(controller.state.phase, VaultAccountScanPhase.error);
        expect(controller.state.draft, isNull);
        expect(api.closed, ['scan-1']);
      },
    );
  }

  test(
    'shared Single native account envelope remains intact through scan admission',
    () async {
      final bytes = Uint8List.fromList([7, 6, 5, 4]);
      final api = ScanApi()..receiveGate = Completer();
      final controller = VaultAccountScanController(
        api: api,
        retirements: VaultAccountScanRetirements(),
      );
      addTearDown(controller.dispose);
      await controller.start('main');
      final read = controller.receive(Uint8List.fromList([11]));
      api.receiveGate!.complete(complete(account(bytes: bytes)));
      await read;
      expect(controller.state.phase, VaultAccountScanPhase.complete);
      final draft = controller.state.draft!;
      expect(draft.walletNetwork, 'main');
      expect(bytes, [0, 0, 0, 0]);
      expect(draft.canonicalBytes, [7, 6, 5, 4]);
      bytes[0] = 9;
      expect(draft.canonicalBytes.first, 7);
      await controller.start('test');
      expect(draft.canonicalBytes, [0, 0, 0, 0]);
    },
  );

  test(
    'dispose drains a late open without publishing or retaining a draft',
    () async {
      final api = ScanApi()..openGate = Completer();
      final controller = VaultAccountScanController(
        api: api,
        retirements: VaultAccountScanRetirements(),
      );
      var published = 0;
      controller.addListener(() {
        published++;
      });
      final open = controller.start('test');
      await tick();
      final count = published;
      controller.dispose();
      api.openGate!.complete('disposed-open');
      await open;
      await tick();
      expect(api.closed, ['disposed-open']);
      expect(published, count);
      expect(controller.state.draft, isNull);
      await controller.start('test');
      expect(api.opened, ['test']);
    },
  );

  test('dispose releases its completed viewing-key draft', () async {
    final api = ScanApi()..receiveGate = Completer();
    final controller = VaultAccountScanController(
      api: api,
      retirements: VaultAccountScanRetirements(),
    );
    await controller.start('test');
    final read = controller.receive(Uint8List.fromList([5]));
    api.receiveGate!.complete(complete());
    await read;
    final view = controller.state.draft!.canonicalBytes;
    expect(view, [1, 2, 3]);
    controller.dispose();
    expect(view, [0, 0, 0]);
    expect(controller.state.draft, isNull);
    expect(
      api.closed,
      isEmpty,
      reason: 'native Complete already retired its owner',
    );
  });

  testWidgets(
    'long waits keep the same scan until an explicit cancel retires it',
    (tester) async {
      final api = ScanApi();
      final controller = VaultAccountScanController(
        api: api,
        retirements: VaultAccountScanRetirements(),
      );
      addTearDown(controller.dispose);
      await controller.start('test');
      await tester.pump(const Duration(minutes: 10));
      expect(controller.state.phase, VaultAccountScanPhase.scanning);
      expect(api.active, 'scan-1');
      expect(api.closed, isEmpty);
      await controller.receive(Uint8List.fromList([12]));
      expect(controller.state.phase, VaultAccountScanPhase.scanning);
      await tester.pump(const Duration(minutes: 10));
      expect(controller.state.phase, VaultAccountScanPhase.scanning);
      expect(_shownVaultText(controller.state.error), isNull);
      expect(api.active, 'scan-1');
      expect(api.closed, isEmpty);
      await controller.cancel();
      expect(controller.state.phase, VaultAccountScanPhase.idle);
      expect(api.closed, ['scan-1']);
      expect(api.active, isNull);
    },
  );
}

// Assert visible copy as well as the retained cause; keep the original English expectations.
String? _shownVaultText(Object? value) =>
    value == null ? null : vaultCopyText(testL10n, value);

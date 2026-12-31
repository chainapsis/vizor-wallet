import 'package:zcash_wallet/src/core/l10n/vault_copy.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:characters/characters.dart';
import '../../../core/account_name_policy.dart';
import '../../../core/formatting/vault_qr_frame.dart';

import '../../../core/config/network_config.dart';
import '../../../rust/api/vault.dart' as native;

const kVaultAccountNetworkChanged =
    'The network changed. Scan the account QR on Vizor Vault again.'; // l10n-ignore: exact network-change exception identity; UI resolves a typed notice

enum VaultScanNotice { networkChanged }

Object? _scanFailureMessage(String status) => switch (status) {
  'wrong_network' => VaultCopy.useTheSameNetworkInVizorAnd,
  'wrong_qr' => VaultCopy.onVizorVaultOpenConnectAWallet,
  'update_required' => VaultCopy.updateVizorToReadThisQR,
  'invalid_qr' => VaultCopy.couldNotReadThisAccountQRStart,
  'closed' => VaultCopy.scanningStoppedStartANewScan,
  _ => null,
};

/// A transient standard hardware account admitted by the native decoder.
/// Import revalidates these bytes; this object grants no signing capability.
class VaultAccountDraft {
  VaultAccountDraft._(
    this.walletNetwork,
    this.displayName,
    this.quantumSafeKeys,
    this.hasShieldedKeys,
    Uint8List bytes,
  ) : _bytes = Uint8List.fromList(bytes);

  factory VaultAccountDraft.fromNative({
    required String walletNetwork,
    required native.VaultAccountExport account,
  }) {
    // Native decode admitted the account shape and import decodes it again.
    if (!supportsVaultWalletNetwork(walletNetwork)) {
      throw const FormatException('Vault account admission is invalid.');
    }
    return VaultAccountDraft._(
      walletNetwork,
      _safeAccountName(account.displayName),
      account.quantumSafeKeys,
      account.hasShieldedKeys,
      account.canonicalBytes,
    );
  }

  final String walletNetwork;

  /// Informational display only; never used to match or admit an account.
  final String? displayName;

  /// A suggestion for a new local account only; existing names are never changed.
  String? get suggestedAccountName {
    final name = displayName?.characters
        .take(kAccountNameMaxCharacters)
        .toString()
        .trim();
    return name == null || name.isEmpty ? null : name;
  }

  /// How many Quantum-Safe keys the QR carries that this build uses; 0 when the
  /// Vault shared the shielded account only.
  final int quantumSafeKeys;
  final bool hasShieldedKeys;

  final Uint8List _bytes;

  // Borrowed by the bridge. Every retained view is erased with the draft.
  Uint8List get canonicalBytes => _bytes.asUnmodifiableView();

  void clear() => _bytes.fillRange(0, _bytes.length, 0);

  bool matchesNetwork(String network) => walletNetwork == network;
}

// Wire names are untrusted labels. Keep canonical bytes unchanged for native
// identity/import validation; reject controls, line separators and bidi control
// marks from the display projection, while preserving normal RTL text and ZWJ.
String? _safeAccountName(String? input) {
  if (input == null ||
      input.length > 64 ||
      utf8.encode(input).length > 64 ||
      RegExp(
        r'[\u0000-\u001f\u007f-\u009f\u061c\u200e\u200f\u2028-\u202e\u2066-\u2069\ufeff]',
      ).hasMatch(input)) {
    return null;
  }
  final name = input.trim();
  return name.isEmpty ? null : name;
}

abstract interface class VaultAccountScanApi {
  Future<String> open(String walletNetwork);
  Future<native.VaultAccountScanResult> receive(String owner, Uint8List frame);
  Future<void> close(String owner);
}

class NativeVaultAccountScanApi implements VaultAccountScanApi {
  const NativeVaultAccountScanApi();

  @override
  Future<String> open(String walletNetwork) =>
      native.openVaultAccountScan(walletNetwork: walletNetwork);

  @override
  Future<native.VaultAccountScanResult> receive(
    String owner,
    Uint8List frame,
  ) => native.receiveVaultAccountFrame(owner: owner, frame: frame);

  @override
  Future<void> close(String owner) async {
    // False also acknowledges an owner that already completed or failed.
    await native.closeVaultAccountScan(owner: owner);
  }
}

enum VaultAccountScanPhase { idle, opening, scanning, closing, complete, error }

class VaultAccountScanState {
  const VaultAccountScanState({
    this.phase = VaultAccountScanPhase.idle,
    this.uniqueParts = 0,
    this.sourceParts = 0,
    this.draft,
    this.error,
  });

  final VaultAccountScanPhase phase;
  final int uniqueParts;
  final int sourceParts;
  final VaultAccountDraft? draft;
  final Object? error;
}

/// Retains failed retirement beyond a route/controller's lifetime.
/// Jobs hold only the disposed scanner, whose listeners and draft are cleared.
class VaultAccountScanRetirements {
  static final process = VaultAccountScanRetirements();
  static final cameras = VaultAccountScanRetirements();
  final Set<Future<bool> Function()> _pending = {};
  Future<bool> _tail = Future.value(true);

  void retain(Future<bool> Function() retirement) {
    _pending.add(retirement);
    unawaited(drain());
  }

  Future<bool> drain() {
    if (_pending.isEmpty) return Future.value(true);
    // Snapshot before a caller queues its own open. Later disposal must not
    // make that open await the retirement that itself awaits this caller.
    final batch = List.of(_pending);
    final next = _tail.then((_) async {
      for (final retirement in batch) {
        if (!_pending.contains(retirement)) continue;
        try {
          if (!await retirement()) return false;
        } catch (_) {
          // Unknown cleanup never poisons the serial tail or releases its owner.
          return false;
        }
        _pending.remove(retirement);
      }
      return true;
    });
    _tail = next;
    return next;
  }
}

/// Owns one native scan, never the process-global Keystone decoder.
/// Open/retirement transitions are serialized; camera frames have no backlog.
class VaultAccountScanController extends ChangeNotifier {
  VaultAccountScanController({
    VaultAccountScanApi api = const NativeVaultAccountScanApi(),
    VaultAccountScanRetirements? retirements,
  }) : _api = api,
       _retirements = retirements ?? VaultAccountScanRetirements.process;

  final VaultAccountScanApi _api;
  final VaultAccountScanRetirements _retirements;
  VaultAccountScanState _state = const VaultAccountScanState();
  VaultAccountScanState get state => _state;

  Future<void> _transitions = Future.value();
  Future<native.VaultAccountScanResult>? _receiving;
  int _epoch = 0;
  String? _owner;
  String? _network;
  bool _disposed = false;
  bool _opening = false;

  bool _current(int epoch) => !_disposed && epoch == _epoch;

  void _publish(VaultAccountScanState value) {
    if (_disposed) return;
    if (!identical(_state.draft, value.draft)) _state.draft?.clear();
    _state = value;
    notifyListeners();
  }

  /// Transfer the completed draft to the pairing routes before retiring the scan.
  VaultAccountDraft takeDraft() {
    final draft = _state.draft!;
    _state = const VaultAccountScanState();
    return draft;
  }

  Future<void> _serialize(Future<void> Function() operation) {
    final next = _transitions.then((_) => operation());
    _transitions = next;
    return next;
  }

  Future<void> start(String walletNetwork) {
    if (_disposed) return Future.value();
    final epoch = ++_epoch;
    final priorRetirements = _retirements.drain();
    _publish(const VaultAccountScanState(phase: VaultAccountScanPhase.opening));
    return _serialize(() async {
      if (!await priorRetirements || !await _retire()) {
        if (_current(epoch)) _cleanupError();
        return;
      }
      if (!_current(epoch)) return;
      if (!supportsVaultWalletNetwork(walletNetwork)) {
        _publish(
          VaultAccountScanState(
            phase: VaultAccountScanPhase.error,
            error: VaultCopy.thisWalletNetworkDoesNotSupportVizor,
          ),
        );
        return;
      }
      _network = walletNetwork;
      try {
        _opening = true;
        _owner = await _api.open(walletNetwork);
      } catch (_) {
        if (_current(epoch)) {
          _publish(
            VaultAccountScanState(
              phase: VaultAccountScanPhase.error,
              error: VaultCopy.couldNotStartTheScannerTryAgain,
            ),
          );
        }
        return;
      } finally {
        _opening = false;
      }
      if (!_current(epoch)) {
        await _retire();
        return;
      }
      _publish(
        const VaultAccountScanState(phase: VaultAccountScanPhase.scanning),
      );
    });
  }

  Future<void> receive(Uint8List frame) async {
    final owner = _owner;
    final epoch = _epoch;
    if (_disposed ||
        owner == null ||
        _receiving != null ||
        _state.phase != VaultAccountScanPhase.scanning) {
      return;
    }
    if (frame.isEmpty || frame.length > maxVaultFrameBytes) {
      await _stop(VaultCopy.thisQRExceedsTheAccountScanLimit);
      return;
    }
    // The SDK owns duplicate and lifetime budgets across density changes.
    // A previously seen frame must reach it again after another geometry.
    // Track only the native future. Retirement must not await its own handler.
    final operation = Future<native.VaultAccountScanResult>.sync(
      () => _api.receive(owner, frame),
    );
    _receiving = operation;
    Uint8List? received;
    try {
      final result = await operation;
      received = result.account?.canonicalBytes;
      if (!_current(epoch) || _owner != owner) return;
      final failure = _scanFailureMessage(result.status);
      if (failure != null && result.account == null) {
        await _stop(failure);
        return;
      }
      if (result.status == 'complete') {
        final account = result.account;
        if (account == null) throw const FormatException();
        final draft = VaultAccountDraft.fromNative(
          walletNetwork: _network!,
          account: account,
        );
        _owner = null;
        _publish(
          VaultAccountScanState(
            phase: VaultAccountScanPhase.complete,
            draft: draft,
          ),
        );
      } else if ((result.status == 'pending' || result.status == 'duplicate') &&
          result.account == null &&
          result.uniqueParts >= 0 &&
          result.uniqueParts <= 256 &&
          result.sourceParts >= 1 &&
          result.sourceParts <= 128) {
        _publish(
          VaultAccountScanState(
            phase: VaultAccountScanPhase.scanning,
            uniqueParts: result.uniqueParts,
            sourceParts: result.sourceParts,
          ),
        );
      } else {
        throw const FormatException();
      }
    } catch (_) {
      if (_current(epoch) && _owner == owner) {
        await _stop(VaultCopy.couldNotReadThisAccountQRStart);
      }
    } finally {
      received?.fillRange(0, received.length, 0);
      if (identical(_receiving, operation)) _receiving = null;
    }
  }

  Future<void> cancel() => _stop(null);

  Future<void> _stop(Object? error) {
    final epoch = ++_epoch;
    _publish(const VaultAccountScanState(phase: VaultAccountScanPhase.closing));
    return _serialize(() async {
      final retired = await _retire();
      if (!_current(epoch)) return;
      if (!retired) {
        _cleanupError();
      } else {
        _publish(
          VaultAccountScanState(
            phase: error == null
                ? VaultAccountScanPhase.idle
                : VaultAccountScanPhase.error,
            error: error,
          ),
        );
      }
    });
  }

  Future<bool> _retire() async {
    final owner = _owner;
    try {
      if (owner != null) {
        await _api.close(owner);
        if (_owner == owner) _owner = null;
      }
      await _receiving?.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {},
      );
      return true;
    } catch (_) {
      // Keep the exact owner for another retirement attempt before any open.
      return false;
    }
  }

  void _cleanupError() => _publish(
    VaultAccountScanState(
      phase: VaultAccountScanPhase.error,
      error: VaultCopy.couldNotFinishThePreviousScanTry,
    ),
  );

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    ++_epoch;
    _state.draft?.clear();
    _state = const VaultAccountScanState();
    _network = null;
    if (_owner != null || _opening) {
      final settling = _transitions;
      _retirements.retain(() async {
        await settling;
        return _retire();
      });
    }
    super.dispose();
  }
}

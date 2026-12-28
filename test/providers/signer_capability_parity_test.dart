import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/signer_capabilities.dart';

import '../support/test_l10n.dart';

/// Shared with `rust/src/wallet/signer_capability.rs`, whose test pins the
/// Rust table and refusal text to the same file.
Map<String, dynamic> _fixture() =>
    jsonDecode(
          File('test/fixtures/signer_capabilities.json').readAsStringSync(),
        )
        as Map<String, dynamic>;

List<String> _names(Object? list) => (list as List).cast<String>();

void main() {
  final fixture = _fixture();

  test('Dart lists the capabilities Rust lists, in the same order', () {
    expect(
      SignerCapability.values.map((c) => c.name).toList(),
      _names(fixture['capabilities']),
    );
  });

  test('each signer allows what the Rust table allows', () {
    final allowed = fixture['allowed'] as Map<String, dynamic>;
    final signers = <String, HardwareSignerKind?>{
      'software': null,
      'keystone': HardwareSignerKind.keystone,
      'ledger': HardwareSignerKind.ledger,
      'vault': HardwareSignerKind.vault,
      'unavailable': HardwareSignerKind.unavailable,
    };
    expect(allowed.keys.toSet(), signers.keys.toSet());
    for (final MapEntry(key: name, value: signer) in signers.entries) {
      final capabilities = SignerCapabilities.of(
        AccountInfo(
          uuid: name,
          name: name,
          order: 0,
          isHardware: signer != null,
          hardwareSignerKind: signer,
          zip32AccountIndex: 0,
        ),
        network: 'main',
      );
      expect(
        SignerCapability.values
            .where(capabilities.allows)
            .map((c) => c.name)
            .toList(),
        _names(allowed[name]),
        reason: name,
      );
    }
  });

  test("Rust's refusal text reaches the user as the same copy", () {
    final refusals = fixture['refusals'] as Map<String, dynamic>;
    for (final (comingToVault, rust) in [
      (true, refusals['comingToVault'] as String),
      (false, refusals['signerUnavailable'] as String),
    ]) {
      final refusal = SignerCapabilityException(comingToVault: comingToVault);
      expect(refusal.toString(), rust);
      expect(
        friendlyProposeSendError(
          testL10n,
          Exception('Propose failed: $rust'),
          privacyModeEnabled: false,
        ),
        refusal.text(testL10n),
      );
    }
  });
}

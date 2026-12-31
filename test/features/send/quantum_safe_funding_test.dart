import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/send/models/payment_request_check_issue.dart';
import 'package:zcash_wallet/src/features/send/models/send_funding.dart';
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';

void main() {
  for (final type in [
    'unified',
    'sapling',
    'transparent',
    'tex',
    'quantum_safe',
  ]) {
    test('entry selects the only permitted input pool for $type', () {
      expect(
        SendFunding.resolve(fromVault: false, addressType: type).pool,
        type == 'quantum_safe' ? 'ironwood' : 'shielded_only',
      );
      expect(
        SendFunding.resolve(fromVault: true, addressType: type).pool,
        'quantum_safe_only',
      );
    });
  }
  test('hybrid UAs use shielded notes even with a Vault hardware signer', () {
    final funding = SendFunding.resolve(
      fromVault: false,
      addressType: 'unified',
    );
    expect(funding.pool, 'shielded_only');
    requireSendSigner(
      account: const AccountInfo(
        uuid: 'vault',
        name: 'Test Vault',
        order: 0,
        isHardware: true,
        hardwareSignerKind: HardwareSignerKind.vault,
        zip32AccountIndex: 0,
      ),
      accountUuid: 'vault',
      network: 'test',
      flowKind: SendFlowKind.send,
      fundingPool: funding.pool,
      addressType: 'unified',
      requiresTransparentInputs: false,
    );
    expect(
      funding.recipientIssue(
        addressType: 'unified',
        vaultUnsupported: true,
        available: true,
        saplingClosed: true,
      ),
      isNull,
    );
  });
  test('rejects unsupported vault recipients without falling back', () {
    PaymentRequestCheckIssue? issue(
      String type, {
      bool unsupported = false,
      bool available = true,
    }) => SendFunding.vault.recipientIssue(
      addressType: type,
      vaultUnsupported: unsupported,
      available: available,
      saplingClosed: true,
    );
    expect(issue('tex'), isNull);
    expect(issue('sapling'), PaymentRequestCheckIssue.vaultUnsupported);
    expect(
      issue('unified', unsupported: true),
      PaymentRequestCheckIssue.vaultUnsupported,
    );
    expect(issue('transparent'), isNull);
    expect(
      issue('quantum_safe', available: false),
      PaymentRequestCheckIssue.postQuantumUnavailable,
    );
  });
  test('only a closed Sapling pool rules out an ordinary recipient', () {
    PaymentRequestCheckIssue? issue(String type, {required bool closed}) =>
        SendFunding.shielded.recipientIssue(
          addressType: type,
          vaultUnsupported: true,
          available: true,
          saplingClosed: closed,
        );
    expect(
      issue('sapling', closed: true),
      PaymentRequestCheckIssue.saplingClosed,
    );
    expect(issue('sapling', closed: false), isNull);
    expect(issue('unified', closed: true), isNull);
    expect(issue('transparent', closed: true), isNull);
  });
}

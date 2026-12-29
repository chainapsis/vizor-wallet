import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/send/models/payment_request_check_issue.dart';
import 'package:zcash_wallet/src/features/send/models/send_funding.dart';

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
  test('rejects unsupported vault recipients without falling back', () {
    PaymentRequestCheckIssue? issue(
      String type, {
      bool unsupported = false,
      bool available = true,
      bool privateQueries = false,
    }) => SendFunding.vault.recipientIssue(
      addressType: type,
      vaultUnsupported: unsupported,
      available: available,
      saplingClosed: true,
      privateQueries: privateQueries,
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
    // The setting is named only when turning it off would help.
    expect(
      issue('sapling', privateQueries: true),
      PaymentRequestCheckIssue.vaultUnsupported,
    );
    expect(
      issue('unified', privateQueries: true),
      PaymentRequestCheckIssue.postQuantumPrivateQueries,
    );
  });
  test('Private queries rules out only post-quantum payments', () {
    for (final (type, issue) in [
      ('unified', null),
      ('transparent', null),
      ('tex', null),
      ('quantum_safe', PaymentRequestCheckIssue.postQuantumPrivateQueries),
    ]) {
      expect(
        SendFunding.resolve(fromVault: false, addressType: type).recipientIssue(
          addressType: type,
          vaultUnsupported: false,
          available: true,
          saplingClosed: true,
          privateQueries: true,
        ),
        issue,
        reason: type,
      );
    }
  });
  test('only a closed Sapling pool rules out an ordinary recipient', () {
    PaymentRequestCheckIssue? issue(String type, {required bool closed}) =>
        SendFunding.shielded.recipientIssue(
          addressType: type,
          vaultUnsupported: true,
          available: true,
          saplingClosed: closed,
          privateQueries: false,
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

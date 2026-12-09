import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/send/models/send_recipient_target.dart';
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';

void main() {
  test(
    'opt-in changes the planner encoding while keeping the displayed payee',
    () {
      const normal = SendRecipientTarget(
        address: 't1payee',
        addressType: 'transparent',
        texAddress: 'tex1payee',
      );
      const selected = SendRecipientTarget(
        address: 't1payee',
        addressType: 'transparent',
        texAddress: 'tex1payee',
        requiresTransparentInputs: true,
      );
      expect(normal.canRequireTransparentInputs, isTrue);
      expect(normal.transactionAddress, 't1payee');
      expect(selected.transactionAddress, 'tex1payee');
      expect(selected.address, normal.address);
    },
  );

  test(
    'unsupported or unvalidated recipients cannot silently drop the requirement',
    () {
      for (final type in [
        'transparent',
        'invalid',
        'unified',
        'sapling',
        'tex',
      ]) {
        final target = SendRecipientTarget(
          address: 'recipient',
          addressType: type,
          requiresTransparentInputs: true,
        );
        expect(target.canRequireTransparentInputs, isFalse);
        expect(() => target.transactionAddress, throwsStateError);
      }
      const native = SendRecipientTarget(
        address: 'tex1payee',
        addressType: 'tex',
      );
      expect(native.canRequireTransparentInputs, isFalse);
      expect(native.usesTexFlow, isTrue);
      expect(native.transactionAddress, native.address);
    },
  );

  test('hardware flow selection recognizes opt-in t1 and native TEX', () {
    for (final optedIn in [false, true]) {
      final args = SendReviewArgs(
        proposalId: BigInt.one,
        sendFlowId: 'flow',
        proposalAccountUuid: 'account',
        address: 't1payee',
        addressType: 'transparent',
        amountZatoshi: BigInt.one,
        feeZatoshi: BigInt.one,
        needsSaplingParams: false,
        requiresTransparentInputs: optedIn,
        texAddress: 'tex1payee',
      );
      expect(args.usesTexFlow, optedIn);
      expect(args.address, 't1payee');
    }
  });
}

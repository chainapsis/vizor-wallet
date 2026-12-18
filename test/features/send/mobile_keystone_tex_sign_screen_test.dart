@Tags(['mobile'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/send/screens/mobile/mobile_keystone_sign_screen.dart';
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';
import '../../support/test_l10n.dart';

void main() {
  test('PQ hands off one signed PCZT without a phone-side proof', () {
    final args = SendReviewArgs(
      proposalId: BigInt.one,
      sendFlowId: 'pq',
      proposalAccountUuid: 'a',
      address: 'tutest1pq',
      addressType: 'quantum_safe',
      amountZatoshi: BigInt.one,
      feeZatoshi: BigInt.one,
      needsSaplingParams: false,
    );
    final rounds = MobileKeystoneSigningRounds(args: args)..quantumSafe = true;
    expect(rounds.add([], [1, 2, 3]), isTrue);
    final result = rounds.result();
    expect(result.quantumSafe, isTrue);
    expect(result.pcztWithProofs, isEmpty);
    expect(result.pcztWithSignatures.single, [1, 2, 3]);
  });

  test('mobile TEX advances 1 of 2 to 2 of 2 and returns both rounds', () {
    final args = SendReviewArgs(
      proposalId: BigInt.one,
      sendFlowId: 'tex-flow',
      proposalAccountUuid: 'account',
      address: 'tex1test',
      addressType: 'tex',
      amountZatoshi: BigInt.one,
      feeZatoshi: BigInt.one,
      needsSaplingParams: false,
    );
    final rounds = MobileKeystoneSigningRounds(args: args);

    expect(rounds.title(testL10n), 'Confirm transaction 1 of 2');
    expect(rounds.add([1], [3]), isFalse);
    expect(rounds.title(testL10n), 'Confirm transaction 2 of 2');
    expect(rounds.add([2], [4]), isTrue);

    final result = rounds.result();
    expect(result.pcztWithProofs, [
      [1],
      [2],
    ]);
    expect(result.pcztWithSignatures, [
      [3],
      [4],
    ]);
  });

  for (final vault in [false, true]) {
    test('opt-in t1 follows both TEX signing rounds (Vault=$vault)', () {
      final args = SendReviewArgs(
        proposalId: BigInt.one,
        sendFlowId: 'opt-in',
        proposalAccountUuid: 'account',
        address: 't1payee',
        addressType: 'transparent',
        amountZatoshi: BigInt.one,
        feeZatoshi: BigInt.one,
        needsSaplingParams: false,
        fundingPool: vault ? 'quantum_safe_only' : 'shielded_only',
        requiresTransparentInputs: true,
        texAddress: 'tex1payee',
      );
      expect(args.usesTexFlow, !vault);
      expect(args.vaultTex, vault);
      final rounds = MobileKeystoneSigningRounds(args: args)
        ..quantumSafe = vault;
      expect(rounds.title(testL10n), 'Confirm transaction 1 of 2');
      expect(rounds.add([1], [2]), isFalse);
      expect(rounds.add([3], [4]), isTrue);
      final result = rounds.result();
      expect(result.pcztWithProofs.length, vault ? 0 : 2);
      expect(result.pcztWithSignatures, [
        [2],
        [4],
      ]);
    });
  }

  test('mobile non-TEX retains the single-round signing contract', () {
    final rounds = MobileKeystoneSigningRounds(
      args: SendReviewArgs(
        proposalId: BigInt.one,
        sendFlowId: 'single-flow',
        proposalAccountUuid: 'account',
        address: 'u1test',
        addressType: 'unified',
        amountZatoshi: BigInt.one,
        feeZatoshi: BigInt.one,
        needsSaplingParams: false,
      ),
    );

    expect(rounds.title(testL10n), 'Confirm transaction');
    expect(rounds.add([1], [2]), isTrue);
    expect(rounds.result().pcztWithProofs, [
      [1],
    ]);
  });
}

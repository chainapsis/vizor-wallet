import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/voting/voting_resume_plan.dart';
import 'package:zcash_wallet/src/providers/voting/voting_state.dart';
import 'package:zcash_wallet/src/services/voting/voting_models.dart';

void main() {
  test('session state carries the privacy trim through copyWith', () {
    final state = VotingSessionState(roundId: 'round-1');
    expect(state.privacyTrimDroppedValueZatoshi, isNull);

    final withTrim = state.copyWith(
      privacyTrimDroppedValueZatoshi: BigInt.from(19000000),
    );
    expect(withTrim.privacyTrimDroppedValueZatoshi, BigInt.from(19000000));

    // A later report of zero must be able to clear a stale warning: the
    // authoritative bundle layout supersedes the pre-delegation preview.
    final cleared = withTrim.copyWith(
      privacyTrimDroppedValueZatoshi: BigInt.zero,
    );
    expect(cleared.privacyTrimDroppedValueZatoshi, BigInt.zero);

    // An unrelated update must leave it alone.
    expect(
      cleared
          .copyWith(eligibleWeightZatoshi: BigInt.one)
          .privacyTrimDroppedValueZatoshi,
      BigInt.zero,
    );
  });

  test('session state snapshots delegation progress maps', () {
    final progress = <int, VotingSessionProgress>{
      0: const VotingSessionProgress(
        phase: VotingProgressPhase.buildingProof,
        bundleIndex: 0,
      ),
      1: const VotingSessionProgress(
        phase: VotingProgressPhase.submitted,
        bundleIndex: 1,
      ),
    };
    final state = VotingSessionState(
      roundId: 'round-1',
      delegationProgress: progress,
    );

    progress[0] = const VotingSessionProgress(
      phase: VotingProgressPhase.confirmed,
      bundleIndex: 0,
    );
    progress[2] = const VotingSessionProgress(
      phase: VotingProgressPhase.buildingProof,
      bundleIndex: 2,
    );

    expect(
      state.delegationProgress[0]?.phase,
      VotingProgressPhase.buildingProof,
    );
    expect(state.delegationProgress[1]?.phase, VotingProgressPhase.submitted);
    expect(state.delegationProgress, isNot(contains(2)));
    expect(
      () => state.delegationProgress[3] = const VotingSessionProgress(
        phase: VotingProgressPhase.buildingProof,
        bundleIndex: 3,
      ),
      throwsUnsupportedError,
    );
  });

  test('session state carries in-flight and completed vote progress', () {
    const activeA = VotingVoteKey(bundleIndex: 0, proposalId: 7);
    const activeB = VotingVoteKey(bundleIndex: 1, proposalId: 7);
    const completed = VotingVoteKey(bundleIndex: 2, proposalId: 7);
    final state = VotingSessionState(
      roundId: 'round-1',
      voteProgress: {
        activeA: const VotingSessionProgress(
          phase: VotingProgressPhase.buildingProof,
          bundleIndex: 0,
          proposalId: 7,
        ),
        activeB: const VotingSessionProgress(
          phase: VotingProgressPhase.proofProgress,
          bundleIndex: 1,
          proposalId: 7,
        ),
        completed: const VotingSessionProgress(
          phase: VotingProgressPhase.completed,
          bundleIndex: 2,
          proposalId: 7,
        ),
      },
    );

    expect(
      state.voteProgress[activeA]?.phase,
      VotingProgressPhase.buildingProof,
    );
    expect(
      state.voteProgress[activeB]?.phase,
      VotingProgressPhase.proofProgress,
    );
    expect(state.voteProgress[completed]?.phase, VotingProgressPhase.completed);
  });

  test('round details reject fractional snapshot heights', () {
    final status = VotingRoundStatus(
      roundId: 'round-1',
      status: 'active',
      rawJson: _roundJson(snapshotHeight: 100.5),
    );

    expect(
      () => VotingRoundDetails.fromStatus(status),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          'snapshot_height must be an integer',
        ),
      ),
    );
  });

  test('round details require sized round parameter fields', () {
    for (final (key, length, expected) in const [
      ('ea_pk', 31, '32 or 67'),
      ('nc_root', 33, '32'),
      ('nullifier_imt_root', 1, '32'),
    ]) {
      final status = VotingRoundStatus(
        roundId: 'round-1',
        status: 'active',
        rawJson: _roundJsonWithField(key, _b64(length)),
      );

      expect(
        () => VotingRoundDetails.fromStatus(status),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            '$key must decode to $expected bytes',
          ),
        ),
      );
    }
  });

  test('round details accept a 67-byte suite 1 ea_pk', () {
    final status = VotingRoundStatus(
      roundId: 'round-1',
      status: 'active',
      rawJson: _roundJson(eaPk: _b64(67)),
    );

    expect(VotingRoundDetails.fromStatus(status).eaPk, hasLength(67));
  });
}

Map<String, dynamic> _roundJsonWithField(String key, String value) {
  return _roundJson()..[key] = value;
}

Map<String, dynamic> _roundJson({
  Object snapshotHeight = 100,
  String? eaPk,
  String? ncRoot,
  String? nullifierImtRoot,
}) {
  return {
    'snapshot_height': snapshotHeight,
    'ea_pk': eaPk ?? _b64(32),
    'nc_root': ncRoot ?? _b64(32),
    'nullifier_imt_root': nullifierImtRoot ?? _b64(32),
  };
}

String _b64(int byteLength) => base64Encode(List.filled(byteLength, 1));

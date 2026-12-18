import 'package:zcash_wallet/src/features/voting/voting_flow_models.dart';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/navigation/incoming_link_dispatch.dart';
import 'package:zcash_wallet/src/core/navigation/vizor_deep_link.dart';
import 'package:zcash_wallet/src/features/voting/voting_request_link.dart';
import 'package:zcash_wallet/src/providers/voting/voting_state.dart';

import 'round_plan_test_utils.dart';

void main() {
  final id = 'ab' * 32;
  final prefix = '${VizorDeepLink.baseUrl}/voting/open#v1=';
  String encode(String body) =>
      prefix + base64Url.encode(utf8.encode(body)).replaceAll('=', '');
  String link(String choices, {String extra = ''}) =>
      encode('{"network":"main","roundId":"$id","choices":$choices$extra}');
  final valid = link('[[1,0]]');
  final request = VotingRequestLink.parse(valid)!;
  VotingRoundDetails round({
    String label = 'No',
    int index = 1,
    String status = 'SESSION_STATUS_ACTIVE',
    int expires = 4102444800,
  }) => VotingRoundDetails(
    roundId: id,
    title: 'Grants',
    status: status,
    snapshotHeight: 25,
    eaPk: Uint8List(32),
    ncRoot: Uint8List(32),
    nullifierImtRoot: Uint8List(32),
    rawJson: {
      'vote_end_time': expires,
      'proposals': [
        for (final proposal in [1, 3])
          {
            'id': proposal,
            'title': 'Proposal $proposal',
            'options': [
              {'label': 'Yes'},
              {'index': index, 'label': label},
            ],
          },
      ],
    },
  );
  test(
    'dispatches a partial ballot separately and round trips without padding',
    () {
      expect(
        classifyIncomingLink(' $valid '),
        isA<IncomingVotingRequestLink>(),
      );
      expect(request.choices, {1: 0});
      expect(request.encode(), valid);
      expect(() => request.choices[1] = 1, throwsUnsupportedError);
      expect(request.matches(round()), isTrue);
      expect(
        VotingRequestLink.parse(link('[[3,1],[1,0]]'))!.matches(round()),
        isTrue,
      );
    },
  );
  String custom(String https) =>
      https.replaceFirst(prefix, 'vizor://voting/open#v1=');

  test('the custom scheme uses the same ballot and always shares HTTPS', () {
    final raw = custom(valid);
    final target = classifyIncomingLink(raw) as IncomingVotingRequestLink;
    expect(target.raw, raw);
    final parsed = VotingRequestLink.parse(target.raw)!;
    expect(parsed.network, request.network);
    expect(parsed.roundId, id);
    expect(parsed.choices, request.choices);
    expect(parsed.matches(round()), isTrue);
    expect(parsed.encode(), valid);
  });

  test('the custom scheme only accepts the exact voting route', () {
    for (final route in [
      'vizor://wallet-link/v1',
      'vizor://payment-links/open',
      'vizor://voting.example/open',
      'vizor://user@voting/open',
      'vizor://voting:42/open',
      'vizor://voting/open/',
      'vizor://voting/other/../open',
      'vizor://voting/%6fpen',
      'vizor://voting/open?account=1',
      'vizor:///voting/open',
      'vizor://voting',
    ]) {
      final raw = custom(valid).replaceFirst('vizor://voting/open', route);
      expect(
        classifyIncomingLink(raw),
        isA<IncomingLinkUnknown>(),
        reason: route,
      );
      expect(VotingRequestLink.parse(raw), isNull, reason: route);
    }
  });

  test('voting scheme cannot bypass version, size or payload checks', () {
    for (final raw in [
      custom(valid).replaceFirst('v1=', 'v2='),
      '${custom(valid)}=',
      '${custom(valid)}#extra',
      'vizor://voting/open#v1=',
      'vizor://voting/open#v1=${'x' * 2048}',
      custom(link('[[1,0]]', extra: ',"account":"alice"')),
      custom(link('[[1,0],[1,1]]')),
    ]) {
      expect(classifyIncomingLink(raw), isA<IncomingVotingRequestLink>());
      expect(VotingRequestLink.parse(raw), isNull);
    }
  });
  test(
    'rejects untrusted origins, query parameters, malformed and oversized fragments',
    () {
      for (final input in [
        valid.replaceFirst('https:', 'http:'),
        valid.replaceFirst('/voting', '.example/voting'),
        valid.replaceFirst('#', '?a=1#'),
        valid.replaceFirst('v1=', 'v2='),
        '$valid=',
        prefix,
        '${prefix}_w',
        '${prefix}AAA',
        '$prefix${'a' * 2048}',
        valid.replaceFirst('/open', '/open/'),
        encode('{"network":"bad","roundId":"$id","choices":[[1,1]]}'),
        encode(
          '{"network":"main","roundId":"${id.toUpperCase()}","choices":[[1,1]]}',
        ),
      ]) {
        expect(VotingRequestLink.parse(input), isNull);
      }
    },
  );
  test('no account, endpoint, duplicate fields or ambiguous choices', () {
    for (final extra in [
      ',"account":"alice"',
      ',"url":"https://example.org"',
      ',"network":"main"',
      ',"choices":[[1,1]]',
    ]) {
      expect(VotingRequestLink.parse(link('[[1,0]]', extra: extra)), isNull);
    }
    for (final choices in [
      '[]',
      '[[1,1],[1,0]]',
      '[[0,0]]',
      '[[51,0]]',
      '[[1,8]]',
      '[[1,-1]]',
      '[[1,1.0]]',
      '[[1,1e999]]',
      '[[1,"1"]]',
      '[[1,1,0]]',
      '{}',
    ]) {
      expect(VotingRequestLink.parse(link(choices)), isNull);
    }
  });
  test(
    'fails closed for unknown proposals, missing choices or ambiguous metadata',
    () {
      expect(
        VotingRequestLink.parse(link('[[2,1]]'))!.matches(round()),
        isFalse,
      );
      expect(
        VotingRequestLink.parse(link('[[1,2]]'))!.matches(round()),
        isFalse,
      );
      expect(request.matches(round(index: 0)), isFalse);
      expect(request.matches(round(label: '')), isFalse);
    },
  );
  test('binds review to live poll, source and full open roster', () {
    final ballot = VotingRequestBallot(
      link: request,
      key: VotingSessionKey(roundId: id, accountUuid: 'a'),
      round: round(),
      source: 'source',
      draft: VotingDraftState(choices: request.choices),
    );
    expect(ballot.accepts(round(), 'source'), isTrue);
    expect(ballot.accepts(round(), 'other'), isFalse);
    expect(ballot.accepts(round(label: 'Maybe'), 'source'), isFalse);
    expect(ballot.accepts(round(status: 'closed'), 'source'), isFalse);
    expect(VotingRequestBallot.active(round(expires: 1)), isFalse);
    bool open(List<int> ids, {bool pending = false}) => ballot.planOpen(
      apiRoundPlan(
        roundId: id,
        pendingRecovery: pending,
        nextSteps: [],
        openProposals: Uint32List.fromList(ids),
        allDecided: false,
      ),
    );
    expect(open([1, 3]), isTrue);
    expect(open([1]), isFalse);
    expect(open([1, 3], pending: true), isFalse);
    expect(ballot.planOpen(null), isFalse);
  });
}

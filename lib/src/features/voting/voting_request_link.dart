import 'dart:convert';

import '../../core/navigation/vizor_deep_link.dart';
import '../../providers/voting/voting_state.dart';
import '../../rust/third_party/zcash_voting/wire.dart';
import 'voting_flow_models.dart';

/// A suggestion only. It cannot select a wallet, endpoint or signing method.
final class VotingRequestLink {
  VotingRequestLink._(this.network, this.roundId, Map<int, int> choices)
    : choices = Map.unmodifiable(choices);

  final String network;
  final String roundId;
  final Map<int, int> choices;
  static const maxLength = 2048;
  static final _fragment = RegExp(r'^v1=([A-Za-z0-9_-]+)$');
  static final _round = RegExp(r'^[0-9a-f]{64}$');

  static VotingRequestLink? parse(String input) {
    if (input.length > maxLength) return null;
    final raw = input.trim();
    final prefix = raw.startsWith(VizorDeepLink.votingSchemePrefix)
        ? VizorDeepLink.votingSchemePrefix
        : VizorDeepLink.votingHttpsPrefix;
    if (!raw.startsWith(prefix)) return null;
    final encoded = _fragment
        .firstMatch(raw.substring(prefix.length))
        ?.group(1);
    if (encoded == null) return null;
    try {
      final bytes = base64Url.decode(base64Url.normalize(encoded));
      if (base64Url.encode(bytes).replaceAll('=', '') != encoded) return null;
      final json = utf8.decode(bytes);
      // The v1 grammar has one object and at most two array levels.
      if ('{'.allMatches(json).length != 1 ||
          '['.allMatches(json).length > kMaxProposalId + 1) {
        return null;
      }
      final value = jsonDecode(json);
      // Reject duplicate object members (jsonDecode otherwise takes the last).
      if (value is! Map<String, dynamic> ||
          value.length != 3 ||
          jsonEncode(value) != json.replaceAll(RegExp(r'\s'), '')) {
        return null;
      }
      final network = value['network'];
      final id = value['roundId'];
      final entries = value['choices'];
      if (network is! String ||
          !const {'main', 'test', 'regtest'}.contains(network) ||
          id is! String ||
          !_round.hasMatch(id) ||
          entries is! List ||
          entries.isEmpty) {
        return null;
      }
      final choices = <int, int>{};
      for (final entry in entries) {
        if (entry case [final int proposal, final int choice]) {
          if (proposal < kMinProposalId ||
              proposal > kMaxProposalId ||
              choice < 0 ||
              choice >= 8 ||
              choices.containsKey(proposal)) {
            return null;
          }
          choices[proposal] = choice;
        } else {
          return null;
        }
      }
      return VotingRequestLink._(network, id, choices);
    } on JsonUnsupportedObjectError {
      // Extremely large exponents decode to a non-finite double.
      return null;
    } on FormatException {
      return null;
    }
  }

  String encode() {
    final data = jsonEncode({
      'network': network,
      'roundId': roundId,
      'choices': [
        for (final e in choices.entries) [e.key, e.value],
      ],
    });
    return '${VizorDeepLink.votingHttpsPrefix}v1=${base64Url.encode(utf8.encode(data)).replaceAll('=', '')}';
  }

  bool matches(VotingRoundDetails round) {
    if (round.roundId != roundId) return false;
    final raw = round.rawJson['proposals'];
    if (raw is! List || raw.isEmpty || raw.length > kMaxProposalId) {
      return false;
    }
    final ids = <int>{};
    // Do not let display fallbacks invent a choice for an external request.
    for (final entry in raw) {
      if (entry is! Map) return false;
      final id = entry['id'];
      final options = entry['options'];
      if (id is! int ||
          id < kMinProposalId ||
          id > kMaxProposalId ||
          !ids.add(id) ||
          options is! List ||
          options.length < 2 ||
          options.length > 8) {
        return false;
      }
      final indices = <int>{};
      for (final option in options) {
        if (option is! Map) return false;
        // Protobuf JSON can omit a zero-valued index.
        final index = option.containsKey('index') ? option['index'] : 0;
        if (index is! int ||
            index < 0 ||
            index >= options.length ||
            !indices.add(index) ||
            (!option.containsKey('index') &&
                !identical(option, options.first)) ||
            option['label'] is! String ||
            (option['label'] as String).trim().isEmpty) {
          return false;
        }
      }
      if (choices.containsKey(id) && !indices.contains(choices[id])) {
        return false;
      }
    }
    return ids.containsAll(choices.keys);
  }
}

/// Freeze what Review displayed. A changed roster or source requires a fresh review.
final class VotingRequestBallot {
  VotingRequestBallot({
    required this.link,
    required this.key,
    required this.round,
    required this.source,
    required this.draft,
  }) : _identity = _roundIdentity(round);

  final VotingRequestLink link;
  final VotingSessionKey key;
  final VotingRoundDetails round;
  final String source;
  final VotingDraftState draft;
  final String _identity;

  static bool active(VotingRoundDetails round) =>
      const {
        '1',
        'active',
        'session_status_active',
      }.contains(round.status.trim().toLowerCase()) &&
      round.voteEndTime?.isAfter(DateTime.now()) == true;

  static String _roundIdentity(VotingRoundDetails r) => jsonEncode([
    r.roundId,
    r.title,
    r.voteEndTime?.millisecondsSinceEpoch,
    r.snapshotHeight,
    r.eaPk,
    r.ncRoot,
    r.nullifierImtRoot,
    r.rawJson['proposals'],
    r.rawJson['description'],
  ]);

  static bool sameRound(VotingRoundDetails a, VotingRoundDetails b) =>
      _roundIdentity(a) == _roundIdentity(b);

  bool accepts(VotingRoundDetails current, String fingerprint) =>
      source == fingerprint &&
      active(current) &&
      _identity == _roundIdentity(current);

  bool allOpen(VotingSessionState state) {
    return planOpen(state.roundPlan);
  }

  bool planOpen(RoundPlanView? plan) {
    if (plan == null ||
        plan.blockingRecovery ||
        plan.pendingRecovery ||
        plan.completedForDisplay ||
        plan.unrosteredIntents.isNotEmpty) {
      return false;
    }
    final open = plan.openProposals.toSet();
    return proposalsFromRound(round).every((p) => open.contains(p.id));
  }
}

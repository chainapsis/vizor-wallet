import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show ValueKey;
import 'package:zcash_wallet/src/features/voting/screens/voting_request_modal.dart';
import 'package:zcash_wallet/src/features/voting/voting_request_flow.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/navigation/vizor_deep_link.dart';
import 'package:zcash_wallet/src/services/incoming_uri_service.dart';

const useVotingRequest = bool.fromEnvironment('VIZOR_E2E_VOTING_REQUEST');

String regtestVotingLink(String roundId) {
  final payload = base64Url
      .encode(
        utf8.encode(
          jsonEncode({
            'network': 'regtest',
            'roundId': roundId,
            'choices': [
              for (var i = 1; i <= 4; i++) [i, 0],
            ],
          }),
        ),
      )
      .replaceAll('=', '');
  return '${VizorDeepLink.baseUrl}/voting/open#v1=$payload';
}

Future<void> injectVotingRequest(WidgetTester tester, String roundId) async {
  final link = regtestVotingLink(roundId);
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    kIncomingUriChannelName,
    const StandardMethodCodec().encodeMethodCall(
      MethodCall('onUris', <String>[link]),
    ),
    (_) {},
  );
}

Future<void> waitForVotingReview(WidgetTester tester) async {
  final watch = Stopwatch()..start();
  while (!tester.any(
    find.byKey(const ValueKey('voting_confirm_submit_button')),
  )) {
    final panel = find.byType(VotingRequestPanel);
    if (tester.any(panel)) {
      final step = tester.widget<VotingRequestPanel>(panel).step;
      if (!const {
        RequestStep.checking,
        RequestStep.sync,
        RequestStep.eligibility,
        RequestStep.ready,
      }.contains(step)) {
        fail('Voting request stopped at $step');
      }
    }
    if (watch.elapsed > const Duration(minutes: 4)) {
      fail('Voting request did not reach Review');
    }
    await tester.pump(const Duration(milliseconds: 200));
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

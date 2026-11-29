// Vizor for testing proxy delegation by hand on the local stack:
//
//   scripts/e2e/flutter-macos-regtest-proxy-delegation.sh up
//   scripts/e2e/flutter-macos-regtest-proxy-delegation.sh app
//
// `app` runs this entrypoint with the stack's defines; it pins the vote
// chain's anchor and routes the gateway as the integration test does.
// Never part of a shipped build.

import 'package:flutter/widgets.dart';

import 'mobile_voting_regtest_flow.dart';

/// Starts Vizor against the proxy delegation regtest stack.
Future<void> main() async {
  await initializeMobileVotingRegtestRuntime();
  runApp(await buildMobileVotingRegtestApp());
}

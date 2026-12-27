// Runs on the Flutter test engine with the production bridge and local gRPC.
// No platform channels or application plugins are needed for the demo screen.
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/hw_demo/hw_demo_screen.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';

import '../integration_test/regtest_software_recovery_test.dart' as scenario;

class _RegtestBinding extends LiveTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

void main() {
  _RegtestBinding();
  scenario.recoveryTest((tester) async {
    const library = String.fromEnvironment('VIZOR_RECOVERY_LIBRARY');
    await RustLib.init(externalLibrary: ExternalLibrary.open(library));
    await tester.pumpWidget(const HwDemoApp());
  });
}

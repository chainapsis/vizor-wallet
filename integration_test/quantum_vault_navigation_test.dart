@Tags(['mobile'])
library;

import 'dart:io';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart' show Tags;
import 'package:integration_test/integration_test.dart';
import '../test/core/navigation/mobile_routes_test.dart' as routes;

/// Native-engine execution of the production route/gesture regressions.
/// All account, sync and quote state is mocked; no wallet or Regtest is started.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  routes.runQuantumVaultNavigationTests(
    capture: (tester, name) async {
      final bytes = await binding.takeScreenshot('quantum-$name');
      final file = File('${Directory.systemTemp.path}/quantum-$name.png');
      await file.writeAsBytes(bytes);
      debugPrint('Quantum Vault native capture: ${file.path}');
    },
  );
}

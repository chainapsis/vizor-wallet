import 'dart:io';

import 'package:integration_test/integration_test_driver.dart';

Future<void> main() {
  if (Platform.environment['VIZOR_E2E_DRIVE_TIMING'] != '1') {
    return integrationDriver();
  }

  stdout.writeln(
    '[regtest-drive] driverMain us=${DateTime.now().microsecondsSinceEpoch}',
  );
  return integrationDriver(
    responseDataCallback: (data) async {
      // The SDK calls this after closing the driver on success.
      stdout.writeln(
        '[regtest-drive] driverResult us=${DateTime.now().microsecondsSinceEpoch}',
      );
      await writeResponseData(data);
    },
  );
}

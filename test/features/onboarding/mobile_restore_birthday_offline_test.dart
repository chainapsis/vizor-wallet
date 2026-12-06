@Tags(['mobile'])
library;

import 'package:flutter_test/flutter_test.dart' show Tags;
import '../../support/restore_birthday_offline_harness.dart';

void main() => restoreBirthdayOfflineTests(mobile: true);

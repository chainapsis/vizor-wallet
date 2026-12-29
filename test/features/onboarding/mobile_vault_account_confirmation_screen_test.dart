@Tags(['mobile'])
library;

import 'package:flutter_test/flutter_test.dart';

import 'vault_account_confirmation_screen_test.dart' as confirmation;

// Register the same draft, navigation and geometry assertions in the mobile
// token lane as well as the default desktop lane, without duplicating them.
void main() => confirmation.main();

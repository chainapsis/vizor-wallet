// flutter test treats targets under integration_test/ as installed app tests.
// This host needs private child pipes and a freshly built desktop Wallet FFI.
import '../../../integration_test/vault_simulator_test.dart' as suite;

void main() => suite.main();

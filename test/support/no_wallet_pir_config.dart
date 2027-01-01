import 'package:zcash_wallet/src/providers/wallet_pir_server_provider.dart';

/// Leaves out the list of private query servers. Loading it needs the Rust
/// library, and the app root starts that on its own.
final noWalletPirConfig = walletPirConfigSourceProvider.overrideWithValue(null);

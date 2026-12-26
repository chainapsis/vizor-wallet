import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/enhance_pir_provider.dart';

/// Whether [error] refuses a post-quantum payment because Private queries is
/// on: the wallet SDK broadcasts one only in public mode
/// (`PqTransparentWalletError::PrivateRetrievalRequired`), so retrying cannot
/// help. Receiving is not affected.
// TODO(pq-private-queries): remove this, its callers' explanations and the
// postQuantumPrivateQueries* strings once the SDK can also pay privately.
bool isPrivateRetrievalRequired(Object? error) =>
    error != null &&
    error.toString().toLowerCase().contains(
      'private retrieval is required', // l10n-ignore: matched SDK error text
    );

/// What the SDK would refuse at broadcast, raised before a payment is prepared.
class PostQuantumPaymentRefused implements Exception {
  const PostQuantumPaymentRefused();

  @override
  String toString() =>
      'Private retrieval is required, so Post-quantum payments are off.'; // l10n-ignore: internal error, matched by isPrivateRetrievalRequired
}

/// Refuses a post-quantum payment while Private queries is on. Discovery runs
/// privately and succeeds, so without this the user would review and sign a
/// payment that can only fail at broadcast.
final refusePostQuantumPaymentProvider = Provider<void Function()>(
  (ref) => () {
    if (ref.read(enhancePirProvider)) throw const PostQuantumPaymentRefused();
  },
);

/// How private discovery of a post-quantum address ended without an answer
/// (`Stop` in `transparent_ledger/pq.rs`).
enum PrivateDiscoveryFailure {
  /// More to retrieve, or the server is behind the wallet. Asking again
  /// continues from there.
  pending,

  /// The server is unreachable, incompatible or answered wrongly, after
  /// several tries. The user can try again or pick another server.
  server,
}

/// Null for any other error.
PrivateDiscoveryFailure? privateDiscoveryFailure(Object? error) {
  final text = error?.toString() ?? '';
  if (text.contains(
    'private post-quantum discovery is still catching up', // l10n-ignore: matched Rust error text
  )) {
    return PrivateDiscoveryFailure.pending;
  }
  return text.contains(
        'private post-quantum discovery failed', // l10n-ignore: matched Rust error text
      )
      ? PrivateDiscoveryFailure.server
      : null;
}

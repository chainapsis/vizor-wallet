/// The app can block discovery before the SDK is called.
class PrivateQueriesBlockDiscovery extends StateError {
  PrivateQueriesBlockDiscovery()
    : super('Private queries prevent Quantum-Safe discovery.'); // l10n-ignore: internal discovery error
}

/// Whether [error] is the app or wallet SDK refusing post-quantum discovery because
/// Private queries keep its addresses off the index
/// (`PqTransparentWalletError::PrivateRetrievalRequired`). The refusal comes
/// before any request, so retrying cannot help.
// TODO(pq-private-queries): remove this, its callers' explanations and the
// postQuantumPrivateQueries* / receivePostQuantumPrivateQueries* strings once
// the SDK discovers post-quantum addresses privately.
bool isPrivateRetrievalRequired(Object? error) =>
    error is PrivateQueriesBlockDiscovery ||
    (error != null &&
        error.toString().toLowerCase().contains(
          'private retrieval is required', // l10n-ignore: matched SDK error text
        ));

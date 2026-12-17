/// Whether [error] is the wallet SDK refusing post-quantum discovery because
/// Private queries keep its addresses off the index
/// (`PqTransparentWalletError::PrivateRetrievalRequired`). The refusal comes
/// before any request, so retrying cannot help.
bool isPrivateRetrievalRequired(Object? error) =>
    error != null &&
    error.toString().toLowerCase().contains(
      'private retrieval is required', // l10n-ignore: matched SDK error text
    );

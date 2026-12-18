/// The single classifier for everything the native runners hand to Dart on
/// `com.zcash.wallet/payment_uri`.
///
/// All runners deliver ZIP-321 payments and the voting-only Vizor scheme.
/// iOS and Android also deliver verified HTTPS links. A Gift Card fragment
/// can carry a mnemonic, so no unknown Vizor route may reach the payment
/// parser or its diagnostics.
/// [IncomingLinkUnknown] is silent by contract: the native side only forwards
/// links it already matched, so anything that lands here is a shape we do not
/// serve, and there is no user to apologise to.
library;

import 'vizor_deep_link.dart';

/// What an incoming link turned out to be.
sealed class IncomingLinkTarget {
  const IncomingLinkTarget();
}

/// A ZIP-321 `zcash:` payment request. [raw] is the trimmed link, still
/// unparsed — parsing stays with the payment-URI park/drain path so its two
/// rejection sentences keep living in one place.
final class IncomingPaymentRequestLink extends IncomingLinkTarget {
  const IncomingPaymentRequestLink(this.raw);

  final String raw;
}

/// Untrusted input. Never include the fragment in diagnostics.
final class IncomingVotingRequestLink extends IncomingLinkTarget {
  const IncomingVotingRequestLink(this.raw);
  final String raw;
}

/// A Vizor Gift Card link on the trusted deeplink origin.
final class IncomingGiftCardLink extends IncomingLinkTarget {
  const IncomingGiftCardLink(this.uri);

  final Uri uri;
}

/// The bare Vizor deeplink origin — "open the app", nothing more.
final class IncomingVizorHomeLink extends IncomingLinkTarget {
  const IncomingVizorHomeLink();
}

/// Not a shape this app serves. Dropped without a word.
final class IncomingLinkUnknown extends IncomingLinkTarget {
  const IncomingLinkUnknown();
}

const _zcashScheme = 'zcash';

/// Classifies [raw] into exactly one product's intake path.
///
/// Match the custom voting route before URI parsing can normalize its path.
/// Keep all links on the Vizor HTTPS origin out of the payment parser.
IncomingLinkTarget classifyIncomingLink(String raw) {
  final trimmed = raw.trim();
  if (trimmed.startsWith(VizorDeepLink.votingSchemePrefix)) {
    return IncomingVotingRequestLink(trimmed);
  }
  final uri = Uri.tryParse(trimmed);

  if (uri != null) {
    // Unknown routes on the Vizor origin stop here too.
    switch (VizorDeepLink.routeFor(uri)) {
      case VizorDeepLinkRoute.home:
        return const IncomingVizorHomeLink();
      case VizorDeepLinkRoute.votingRequest:
        return IncomingVotingRequestLink(trimmed);
      case VizorDeepLinkRoute.paymentLink:
        return IncomingGiftCardLink(uri);
      case null:
        if (VizorDeepLink.matchesOrigin(uri)) {
          return const IncomingLinkUnknown();
        }
    }

    if (uri.scheme.toLowerCase() == _zcashScheme) {
      return IncomingPaymentRequestLink(trimmed);
    }
    return const IncomingLinkUnknown();
  }

  // `Uri.tryParse` failing means the string is not a valid URI of any scheme,
  // so it cannot be a Gift Card link. A malformed `zcash:` link still has to
  // reach the payment-URI path, which is the only one that can tell the payer
  // their link is broken.
  return trimmed.toLowerCase().startsWith('$_zcashScheme:')
      ? IncomingPaymentRequestLink(trimmed)
      : const IncomingLinkUnknown();
}

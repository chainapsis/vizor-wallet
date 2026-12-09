/// The address shown to the user and the address encoding used by the planner.
/// TEX re-encodes the same P2PKH destination while requiring transparent inputs.
class SendRecipientTarget {
  const SendRecipientTarget({
    required this.address,
    required this.addressType,
    this.texAddress,
    this.requiresTransparentInputs = false,
  });

  final String address;
  final String addressType;
  final String? texAddress;
  final bool requiresTransparentInputs;

  bool get canRequireTransparentInputs =>
      addressType == 'transparent' && (texAddress?.isNotEmpty ?? false);

  bool get usesTexFlow => addressType == 'tex' || requiresTransparentInputs;

  String get transactionAddress {
    if (!requiresTransparentInputs) return address;
    if (!canRequireTransparentInputs) {
      throw StateError(
        'Transparent inputs require a validated P2PKH recipient',
      );
    }
    return texAddress!;
  }
}

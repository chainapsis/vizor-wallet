import 'swap_intent.dart';

/// Whether [intent]'s quote stopped taking deposits. Its deposit must not be
/// signed or sent then.
bool swapDepositDeadlinePassed(SwapIntent intent, {DateTime? now}) {
  final deadline = intent.depositDeadline;
  return deadline != null && !deadline.isAfter(now ?? DateTime.now());
}

/// Thrown instead of sending a deposit whose quote deadline has passed.
class SwapDepositDeadlinePassed implements Exception {
  const SwapDepositDeadlinePassed();

  @override
  String toString() => 'The swap deposit deadline has passed'; // l10n-ignore: diagnostic
}

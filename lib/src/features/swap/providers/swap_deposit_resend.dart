import '../../home/services/transparent_shielding_service.dart'
    show isHardwareBroadcastRetryable;

/// Sends a signed hardware deposit, and the same signatures again while Rust
/// says only that the wallet could not be read yet. The page stays locked
/// meanwhile, so the waits are short. The last such error is rethrown.
Future<T> resendHardwareDepositWhileRetryable<T>(
  Future<T> Function() send, {
  List<Duration> waits = const [Duration(seconds: 1), Duration(seconds: 3)],
}) async {
  for (final wait in waits) {
    try {
      return await send();
    } catch (error) {
      if (!isHardwareBroadcastRetryable(error)) rethrow;
      await Future<void>.delayed(wait);
    }
  }
  return send();
}

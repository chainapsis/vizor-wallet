import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../../core/l10n/l10n.dart';

/// The time left to deposit, as text that keeps itself current: hours, then
/// minutes, then a countdown under 15 minutes.
class SwapDepositCountdown extends StatefulWidget {
  const SwapDepositCountdown({
    required this.expiresInLabel,
    required this.expiresAt,
    required this.builder,
    this.now,
    this.onExpired,
    super.key,
  });

  /// Shown when the quote names no deadline.
  final String expiresInLabel;
  final DateTime? expiresAt;
  final DateTime Function()? now;

  /// Called once as the deadline passes while this is shown.
  final VoidCallback? onExpired;

  /// [remaining] is null when the quote names no deadline.
  final Widget Function(BuildContext context, String label, Duration? remaining)
  builder;

  @override
  State<SwapDepositCountdown> createState() => _SwapDepositCountdownState();
}

class _SwapDepositCountdownState extends State<SwapDepositCountdown> {
  static const _countdownThreshold = Duration(minutes: 15);

  Timer? _timer;
  Duration _remaining = Duration.zero;

  @override
  void initState() {
    super.initState();
    _remaining = _remainingToDeadline();
    _scheduleTimer();
  }

  @override
  void didUpdateWidget(covariant SwapDepositCountdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expiresAt != widget.expiresAt ||
        oldWidget.expiresInLabel != widget.expiresInLabel ||
        oldWidget.now != widget.now) {
      _remaining = _remainingToDeadline();
      _scheduleTimer();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _scheduleTimer() {
    _timer?.cancel();
    _timer = null;
    final expiresAt = widget.expiresAt;
    if (expiresAt == null) return;

    final remaining = _remainingToDeadline();
    if (remaining <= Duration.zero) return;
    if (remaining < _countdownThreshold) {
      _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
      return;
    }

    final secondsToNextMinuteLabel = remaining.inSeconds.remainder(60) + 1;
    final secondsUntilCountdown =
        remaining.inSeconds - _countdownThreshold.inSeconds + 1;
    final delaySeconds = secondsToNextMinuteLabel < secondsUntilCountdown
        ? secondsToNextMinuteLabel
        : secondsUntilCountdown;
    _timer = Timer(Duration(seconds: delaySeconds), _tick);
  }

  void _tick([Timer? _]) {
    if (!mounted) return;
    final wasOpen = _remaining > Duration.zero;
    setState(() {
      _remaining = _remainingToDeadline();
    });
    _scheduleTimer();
    if (wasOpen && _remaining <= Duration.zero) widget.onExpired?.call();
  }

  Duration _remainingToDeadline() {
    final expiresAt = widget.expiresAt;
    if (expiresAt == null) return Duration.zero;
    final now = widget.now?.call() ?? DateTime.now();
    return expiresAt.difference(now);
  }

  String get _label {
    if (widget.expiresAt == null) return widget.expiresInLabel;
    if (_remaining <= Duration.zero) return '00:00';
    if (_remaining < _countdownThreshold) return _formatCountdown(_remaining);
    final l10n = context.l10n;
    if (_remaining.inHours >= 1) {
      final hours = (_remaining.inSeconds / Duration.secondsPerHour).ceil();
      return hours == 1
          ? l10n.commonDurationOneHour
          : l10n.swapDepositHoursMany(hours);
    }
    final minutes = _remaining.inMinutes;
    return minutes == 1
        ? l10n.commonDurationOneMinute
        : l10n.swapDepositMinutesMany(minutes);
  }

  @override
  Widget build(BuildContext context) => widget.builder(
    context,
    _label,
    widget.expiresAt == null ? null : _remaining,
  );
}

String _formatCountdown(Duration remaining) {
  final minutes = remaining.inMinutes.remainder(60).toString().padLeft(2, '0');
  final seconds = remaining.inSeconds.remainder(60).toString().padLeft(2, '0');
  return '$minutes:$seconds';
}

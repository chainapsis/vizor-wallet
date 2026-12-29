import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';

/// Localizes and animates the percentage while the scanner owns its presentation.
class ScanProgressCaption extends StatefulWidget {
  const ScanProgressCaption({
    required this.percent,
    required this.builder,
    super.key,
  });

  final int percent;
  final Widget Function(String text) builder;

  @override
  State<ScanProgressCaption> createState() => _ScanProgressCaptionState();
}

class _ScanProgressCaptionState extends State<ScanProgressCaption> {
  bool _reduced = false;
  double _begin = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = MediaQuery.disableAnimationsOf(context);
    // Restoring motion creates a new tween. Start at the visible percentage.
    if (_reduced && !reduced) _begin = widget.percent.toDouble();
    _reduced = reduced;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    Widget caption(int percent) =>
        widget.builder(l10n.keystoneScanProgress(percent.clamp(0, 100)));

    if (_reduced) return caption(widget.percent);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: _begin, end: widget.percent.toDouble()),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      builder: (_, value, _) => caption(value.round()),
    );
  }
}

part of 'screen.dart';

/// The disclosure is mounted on receipts and notices only. Do not iterate
/// arbitrary worker fields here. A recipient can only inspect its own receipt.
class _TechnicalDetails extends StatefulWidget {
  const _TechnicalDetails(this.data);
  final Evidence data;

  @override
  State<_TechnicalDetails> createState() => _TechnicalDetailsState();
}

class _TechnicalDetailsState extends State<_TechnicalDetails> {
  bool _open = false;

  void _toggle() {
    setState(() => _open = !_open);
    if (!_open) return;
    // On a long receipt the last fields and Done can fall below Activity.
    // Wait until layout includes the new rows before measuring the end.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_open) return;
      final position = Scrollable.of(context).position;
      if (position.extentAfter == 0) return;
      if (MediaQuery.disableAnimationsOf(context)) {
        position.jumpTo(position.maxScrollExtent);
      } else {
        position.animateTo(
          position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.data;
    final numbers = NumberFormat.decimalPattern(
      Localizations.localeOf(context).toLanguageTag(),
    );
    // The tip can advance between inclusion and discovery. Never attribute
    // the latest block to an earlier payment on its receipt.
    final height = d['height'] ?? (d['txid'] == null ? d['tip'] : null);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          expanded: _open,
          child: AppButton(
            variant: AppButtonVariant.ghost,
            size: AppButtonSize.medium,
            onPressed: _toggle,
            trailing: AppIcon(
              _open ? AppIcons.arrowUpward : AppIcons.arrowDown,
              size: 16,
            ),
            child: Text(context.demo(DemoLabel.details)),
          ),
        ),
        if (_open)
          ReviewWrapCard(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (d['txid'] case final String txid)
                ReviewListRow(
                  label: context.demo(DemoLabel.tx),
                  value: truncatedTxid(txid),
                  copyText: txid,
                ),
              if (height != null)
                ReviewListRow(
                  label: context.demo(DemoLabel.block),
                  value: numbers.format(height),
                ),
              if (d['digest'] case final String digest)
                ReviewListRow(
                  label: context.demo(DemoLabel.fingerprint),
                  value: truncatedTxid(digest),
                  copyText: digest,
                ),
              if (d['addressLookups'] ?? d['registryRequests']
                  case final int count)
                ReviewListRow(
                  label: context.demo(DemoLabel.addressChecks),
                  value: numbers.format(count),
                ),
              if (d['discoveryRequests'] case final int count)
                ReviewListRow(
                  label: context.demo(DemoLabel.paymentChecks),
                  value: numbers.format(count),
                ),
            ],
          ),
      ],
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice(this.screen);
  final Nu9Screen screen;

  @override
  Widget build(BuildContext context) {
    final (title, body) = switch (screen.stage) {
      Stage.stale => (DemoLabel.staleTitle, DemoLabel.staleBody),
      Stage.wrongKey => (DemoLabel.wrongKeyTitle, DemoLabel.wrongKeyBody),
      Stage.badHint => (DemoLabel.badHintTitle, DemoLabel.badHintBody),
      Stage.downgrade => (DemoLabel.downgradeTitle, DemoLabel.downgradeBody),
      _ => throw StateError('Expected a payment check.'),
    };
    return SendReviewContentColumn(
      title: context.demo(title),
      titleStyle: AppTypography.headlineLarge,
      children: [
        const _Symbol(AppIcons.shieldKeyhole),
        _Hint(context.demo(body)),
        _TechnicalDetails(screen.data),
        _Action(screen, context.l10n.commonDone),
      ],
    );
  }
}

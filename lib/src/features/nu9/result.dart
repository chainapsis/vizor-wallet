part of 'screen.dart';

class _Result extends ConsumerWidget {
  const _Result(this.screen);
  final Nu9Screen screen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stage = screen.stage;
    final d = screen.data;
    final l = context.l10n;
    final hidden = ref.watch(privacyModeProvider);
    if (stage == Stage.history ||
        stage == Stage.synced ||
        screen.scenario == Scenario.reorg) {
      return _Home(screen, hidden);
    }
    if (stage == Stage.register ||
        stage == Stage.backup ||
        stage == Stage.restore) {
      final (title, hint, action) = switch (stage) {
        Stage.register => (
          context.demo(DemoLabel.registered),
          context.demo(DemoLabel.registrationReady),
          context.demo(DemoLabel.showAddress),
        ),
        Stage.backup => (
          context.demo(DemoLabel.backupSaved),
          context.demo(DemoLabel.backupNote),
          null,
        ),
        _ => (
          context.demo(DemoLabel.found, d['notes']),
          null,
          context.demo(DemoLabel.home),
        ),
      };
      return SendReviewContentColumn(
        title: title,
        titleStyle: AppTypography.headlineLarge,
        children: [
          _Symbol(stage == Stage.backup ? AppIcons.lock : AppIcons.checkCircle),
          if (hint != null) _Hint(hint),
          _TechnicalDetails(screen),
          if (action != null) _Action(screen, action),
        ],
      );
    }
    final amount = d['amount'] as int;
    if (stage == Stage.gift) {
      return SendReviewContentColumn(
        title: context.demo(DemoLabel.giftReady),
        titleStyle: AppTypography.headlineLarge,
        children: [
          const _Symbol(AppIcons.giftCard),
          _Amount(_amount(amount, hidden)),
          _Hint(context.demo(DemoLabel.giftWarning)),
          _TechnicalDetails(screen),
          _CopyButton(screen),
        ],
      );
    }
    if (stage == Stage.claimed) {
      return SendReviewContentColumn(
        title: l.activityGiftStatusRedeemed,
        titleStyle: AppTypography.headlineLarge,
        children: [
          const _Symbol(AppIcons.checkCircle),
          _Amount(_amount(amount, hidden, incoming: true)),
          _Hint(
            context.demo(
              DemoLabel.giftSummary,
              _amount(d['card'] as int, hidden),
              _amount(d['fee'] as int, hidden),
            ),
          ),
          _TechnicalDetails(screen),
          _Action(screen, context.demo(DemoLabel.getShort)),
        ],
      );
    }
    final sent =
        stage == Stage.pay ||
        stage == Stage.payFresh ||
        stage.isRecurringResult ||
        stage == Stage.sendMixed;
    return SendReviewContentColumn(
      title: sent ? l.activityTitleSent : l.commonReceived,
      titleStyle: AppTypography.headlineLarge,
      children: [
        _Symbol(sent ? AppIcons.arrowTopRight : AppIcons.arrowBottomLeft),
        _Amount(_amount(amount, hidden, incoming: !sent)),
        if (sent)
          ReviewWrapCard(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (stage == Stage.sendMixed)
                _Recipients(d, hidden: hidden)
              else
                ReviewListRow(
                  label: l.commonTo,
                  value: stage.isRecurringResult
                      ? context.demo(DemoLabel.bob)
                      : _addressPreview(d['recipient'] as String),
                ),
              ReviewListRow(
                label: l.commonNetworkFee,
                value: _amount(d['fee'] as int, hidden),
              ),
              ReviewListRow(
                label: l.activityReceiptStatus,
                value: l.commonCompleted,
                leadingIconName: AppIcons.checkCircle,
                valueColor: context.colors.text.positiveStrong,
              ),
            ],
          ),
        if (stage.isRecurringResult)
          _Activity(
            entries: [
              for (final item in (d['history'] as List).reversed)
                (l.activityTitleSent, _amount(item['amount'] as int, hidden)),
            ],
            outgoing: true,
          ),
        if (!sent && stage != Stage.receivedMixed)
          _Hint(context.demo(DemoLabel.privateFound)),
        if (stage != Stage.receivedMixed) _TechnicalDetails(screen),
        _Action(
          screen,
          stage == Stage.first || stage == Stage.second
              ? context.demo(DemoLabel.again)
              : l.commonDone,
        ),
      ],
    );
  }
}

class _Home extends StatelessWidget {
  const _Home(this.screen, this.hidden);
  final Nu9Screen screen;
  final bool hidden;

  List<(String, String)> _entries(BuildContext context) {
    final d = screen.data;
    final l = context.l10n;
    String received(int amount) => _amount(amount, hidden, incoming: true);
    switch (screen.stage) {
      case Stage.fork:
        return [];
      case Stage.separate:
      case Stage.rejoin:
        return [
          (l.activityTitleReceivingVerb, _amount(d['pending'] as int, hidden)),
        ];
      case Stage.retry:
      case Stage.synced:
        return [
          for (final item in (d['history'] as List).reversed)
            (l.commonReceived, received(item['value'] as int)),
        ];
      case Stage.history:
        // An Activity entry groups all the notes in a transaction.
        final groups = <String, List<int>>{};
        for (final item in (d['history'] as List).reversed) {
          (groups[item['txid'] as String] ??= []).add(item['value'] as int);
        }
        return [
          for (final values in groups.values)
            (
              values.length == 1
                  ? l.commonReceived
                  : context.demo(DemoLabel.group, values.length),
              received(values.reduce((a, b) => a + b)),
            ),
        ];
      default:
        throw StateError('Expected an account overview.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = screen.data;
    final stage = screen.stage;
    final pending = stage == Stage.separate || stage == Stage.rejoin;
    return SendReviewContentColumn(
      title: context.demo(DemoLabel.balance),
      children: [
        _Amount(_amount(d['balance'] as int, hidden)),
        if (stage == Stage.rejoin)
          ReviewWrapCard(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const _Spinner(),
                  const SizedBox(width: AppSpacing.s),
                  Expanded(child: _Hint(context.demo(DemoLabel.catchingUp))),
                ],
              ),
            ],
          ),
        _Activity(entries: _entries(context), pending: pending),
        if (stage == Stage.retry)
          _Hint(
            context.demo(
              DemoLabel.replaced,
              _amount(d['pending'] as int, hidden),
            ),
          ),
        if (stage == Stage.history) _Hint(context.demo(DemoLabel.back)),
        if (!pending && stage != Stage.fork) _TechnicalDetails(screen),
      ],
    );
  }
}

class _Activity extends StatelessWidget {
  const _Activity({
    required this.entries,
    this.outgoing = false,
    this.pending = false,
  });
  final List<(String, String)> entries;
  final bool outgoing;
  final bool pending;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          context.l10n.navActivity,
          style: AppTypography.headlineSmall.copyWith(color: c.text.accent),
        ),
        const SizedBox(height: AppSpacing.s),
        ReviewWrapCard(
          mainAxisSize: MainAxisSize.min,
          padding: const EdgeInsets.all(AppSpacing.sm),
          children: [
            if (entries.isEmpty) _Hint(context.demo(DemoLabel.noPayments)),
            for (final (label, amount) in entries)
              Row(
                children: [
                  AppIcon(
                    outgoing
                        ? AppIcons.arrowTopRight
                        : AppIcons.arrowBottomLeft,
                    size: 20,
                    color: c.icon.regular,
                  ),
                  const SizedBox(width: AppSpacing.s),
                  Expanded(
                    child: Text(
                      label,
                      style: AppTypography.bodyLarge.copyWith(
                        color: c.text.accent,
                      ),
                    ),
                  ),
                  Text(
                    amount,
                    style: AppTypography.bodyLarge.copyWith(
                      color: outgoing || pending
                          ? c.text.accent
                          : c.text.positiveStrong,
                    ),
                  ),
                  if (pending) ...[
                    const SizedBox(width: AppSpacing.s),
                    Text(
                      context.l10n.commonPending,
                      style: AppTypography.bodyMedium.copyWith(
                        color: c.text.primary,
                      ),
                    ),
                  ],
                ],
              ),
          ],
        ),
      ],
    );
  }
}

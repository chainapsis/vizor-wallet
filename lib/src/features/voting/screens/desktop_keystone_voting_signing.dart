part of 'voting_status_screen.dart';

class _DesktopKeystoneVotingSigning extends StatefulWidget {
  const _DesktopKeystoneVotingSigning({
    required this.bundleIndex,
    required this.urParts,
    required this.batchMemos,
    required this.batchMessageCount,
    required this.batchTotalCount,
    required this.canSkipRemainingBundles,
    this.qrError,
    this.scanError,
    this.terminalNotice,
    this.onScan,
    this.onSkipRemainingBundles,
  });

  final int bundleIndex;
  final List<String> urParts;
  final List<VotingKeystoneBatchMemo> batchMemos;
  final int batchMessageCount;
  final int batchTotalCount;
  final bool canSkipRemainingBundles;
  final String? qrError;
  final String? scanError;
  final String? terminalNotice;
  final VoidCallback? onScan;
  final VoidCallback? onSkipRemainingBundles;

  @override
  State<_DesktopKeystoneVotingSigning> createState() =>
      _DesktopKeystoneVotingSigningState();
}

class _DesktopKeystoneVotingSigningState
    extends State<_DesktopKeystoneVotingSigning> {
  late final KeystoneQrPlaybackController _playback;
  late KeystoneQrSizing _qrSizing;
  final _expandFocus = FocusNode();
  final _closeFocus = FocusNode();
  final _signingFocus = FocusNode();
  final _modalFocus = FocusScopeNode(
    traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
  );
  bool _expanded = false;
  bool _restoreExpandFocus = false;
  bool _helpVisible = false;
  int _memoIndex = 0;

  bool get _ready => widget.qrError == null && widget.urParts.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _playback = KeystoneQrPlaybackController(widget.urParts);
    _qrSizing = KeystoneQrSizing.fromParts(widget.urParts);
  }

  @override
  void didUpdateWidget(covariant _DesktopKeystoneVotingSigning oldWidget) {
    super.didUpdateWidget(oldWidget);
    _playback.updateParts(widget.urParts);
    if (!listEquals(oldWidget.urParts, widget.urParts)) {
      _qrSizing = KeystoneQrSizing.fromParts(widget.urParts);
    }
    if (oldWidget.bundleIndex != widget.bundleIndex) _memoIndex = 0;
    if (!_ready) {
      _expanded = false;
      _helpVisible = false;
    }
    if (widget.terminalNotice != null &&
        oldWidget.terminalNotice != widget.terminalNotice) {
      _expanded = false;
    }
  }

  @override
  void dispose() {
    _playback.dispose();
    _expandFocus.dispose();
    _closeFocus.dispose();
    _signingFocus.dispose();
    _modalFocus.dispose();
    super.dispose();
  }

  void _closeExpanded() {
    setState(() => _expanded = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        (_restoreExpandFocus ? _expandFocus : _signingFocus).requestFocus();
      }
    });
  }

  void _openExpanded() {
    // This overlay lives in the same route, so preserve the keyboard opener
    // explicitly. A pointer opener returns to the non-action signing focus.
    _restoreExpandFocus = _expandFocus.hasPrimaryFocus;
    setState(() => _expanded = true);
    if (_restoreExpandFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _expanded) _closeFocus.requestFocus();
      });
    }
  }

  void _scan() {
    if (!_ready || widget.onScan == null) return;
    if (!_expanded) {
      widget.onScan!();
      return;
    }
    // Remove the overlay's Back handler before pushing the scanner route.
    setState(() => _expanded = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _ready) widget.onScan?.call();
    });
  }

  Widget _qr(double size, {required bool enlarged}) => KeystonePcztQrStage(
    key: ValueKey(enlarged ? 'voting_qr_enlarged' : 'voting_qr_normal'),
    phase: widget.qrError != null
        ? KeystonePcztQrStagePhase.failed
        : _ready
        ? KeystonePcztQrStagePhase.ready
        : KeystonePcztQrStagePhase.preparing,
    urParts: widget.urParts,
    error: widget.qrError,
    size: size,
    wholePixelModules: true,
    playback: _playback,
  );

  Widget _scanButton() => AppButton(
    key: const ValueKey('voting_scan_signature'),
    expand: true,
    constrainContent: true,
    growWithContent: true,
    onPressed: _ready && widget.onScan != null ? _scan : null,
    child: Text(
      _ready
          ? context.l10n.votingKeystoneScanSignature
          : context.l10n.commonPreparing,
    ),
  );

  Widget _bundleSummary() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        context.l10n.votingKeystoneSignLabel(
          math.max(0, widget.batchMessageCount),
        ),
        style: AppTypography.bodyMediumStrong.copyWith(
          color: context.colors.text.accent,
        ),
      ),
      if (_ready && widget.batchMessageCount > 0) ...[
        const SizedBox(height: AppSpacing.xxs),
        Text(
          widget.batchTotalCount > widget.batchMessageCount
              ? context.l10n.votingKeystoneQrPartial(
                  widget.batchMessageCount,
                  widget.batchTotalCount,
                )
              : context.l10n.votingKeystoneOneApproval,
          style: AppTypography.bodySmall.copyWith(
            color: context.colors.text.secondary,
          ),
        ),
      ],
    ],
  );

  Widget? _memo() {
    final memos = widget.batchMemos
        .where((memo) => memo.displayMemo.trim().isNotEmpty)
        .toList();
    if (memos.isEmpty) return null;
    final index = _memoIndex.clamp(0, memos.length - 1);
    final memo = memos[index];
    return _KeystoneSigningMemo(
      key: ValueKey('voting_memo_${memo.bundleIndex}'),
      label: context.l10n.votingKeystoneMemoLabel(
        memo.bundleIndex + 1,
        memo.bundleCount,
      ),
      displayMemo: memo.displayMemo,
      showNavigation: memos.length > 1,
      onPrevious: index > 0
          ? () => setState(() => _memoIndex = index - 1)
          : null,
      onNext: index + 1 < memos.length
          ? () => setState(() => _memoIndex = index + 1)
          : null,
    );
  }

  Widget _details() {
    final memo = _memo();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _bundleSummary(),
        if (memo != null) ...[const SizedBox(height: AppSpacing.sm), memo],
        if (widget.terminalNotice case final notice?) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(
            key: const ValueKey('voting_status_terminal_delegation'),
            notice,
            style: AppTypography.bodyMedium.copyWith(
              color: context.colors.text.destructive,
            ),
          ),
        ],
        if (_ready) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(
            context.l10n.votingKeystoneAfterApproval,
            style: AppTypography.bodyMedium.copyWith(
              color: context.colors.text.secondary,
            ),
          ),
        ],
        if (widget.scanError != null) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            widget.scanError!,
            style: AppTypography.bodyMedium.copyWith(
              color: context.colors.text.destructive,
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.sm),
        if (widget.qrError == null) _scanButton(),
        if (widget.canSkipRemainingBundles) ...[
          const SizedBox(height: AppSpacing.xs),
          AppButton(
            key: const ValueKey('voting_use_signed_bundles'),
            variant: AppButtonVariant.ghost,
            size: AppButtonSize.medium,
            onPressed: widget.onSkipRemainingBundles,
            constrainContent: true,
            growWithContent: true,
            child: Text(context.l10n.votingUseSignedBundles),
          ),
        ],
        if (_ready) ...[
          const SizedBox(height: AppSpacing.xs),
          AppButton(
            key: const ValueKey('voting_scan_help'),
            variant: AppButtonVariant.ghost,
            size: AppButtonSize.medium,
            onPressed: () => setState(() => _helpVisible = !_helpVisible),
            constrainContent: true,
            growWithContent: true,
            child: Text(context.l10n.keystoneScanIssuesTitle),
          ),
          if (_helpVisible) ...[
            const SizedBox(height: AppSpacing.xs),
            const KeystoneScanHelpDetails(),
          ],
        ],
      ],
    );
  }

  Widget _normal(double height, double width) {
    final paddedWidth = math.max(0.0, width - AppSpacing.md * 2);
    final horizontal =
        paddedWidth >= 696 && MediaQuery.textScalerOf(context).scale(14) <= 21;
    final qrSize = math.min(
      // Preserve at least the former 400px surface's ~360px data pattern.
      // Extra room pays for the four-module border and rounding pitch up.
      _ready
          ? _qrSizing.sizeForPattern(
              360,
              MediaQuery.devicePixelRatioOf(context),
            )
          : 400.0,
      math.min(
        horizontal ? paddedWidth - 296 : paddedWidth,
        math.max(200.0, height - 248),
      ),
    );
    final qr = SizedBox(
      width: qrSize,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _qr(qrSize, enlarged: false),
          const SizedBox(height: AppSpacing.xs),
          Visibility(
            visible: _ready,
            maintainState: true,
            maintainSize: true,
            maintainAnimation: true,
            child: AppButton(
              key: const ValueKey('voting_enlarge_qr'),
              focusNode: _expandFocus,
              constrainContent: true,
              growWithContent: true,
              variant: AppButtonVariant.ghost,
              size: AppButtonSize.medium,
              onPressed: _ready ? _openExpanded : null,
              child: Text(context.l10n.votingEnlargeQr),
            ),
          ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            AppSpacing.md,
            AppSpacing.md,
            0,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.l10n.votingKeystoneApproveTitle,
                style: AppTypography.displaySmall.copyWith(
                  color: context.colors.text.accent,
                ),
              ),
              if (_ready) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  context.l10n.commonScanWithKeystone,
                  style: AppTypography.bodyMedium.copyWith(
                    color: context.colors.text.secondary,
                  ),
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: VotingPaneScrollbar(
            builder: (_, controller) => Center(
              child: SingleChildScrollView(
                controller: controller,
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  child: horizontal
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            qr,
                            const SizedBox(width: AppSpacing.md),
                            Expanded(child: _details()),
                          ],
                        )
                      : Column(
                          children: [
                            qr,
                            const SizedBox(height: AppSpacing.sm),
                            _details(),
                          ],
                        ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _enlarged(double width) {
    final memos = widget.batchMemos
        .where((memo) => memo.displayMemo.trim().isNotEmpty)
        .toList();
    final memo = memos.isEmpty
        ? null
        : memos[_memoIndex.clamp(0, memos.length - 1)];
    // Firmware display_memo ends with the per-bundle amount.
    final memoSummary = memo == null
        ? null
        : [
            context.l10n.votingBundleOf(memo.bundleIndex + 1, memo.bundleCount),
            memo.displayMemo.trim().split('\n').last,
          ].join(' · ');
    final preferredSize = _ready
        ? _qrSizing.sizeForPattern(432, MediaQuery.devicePixelRatioOf(context))
        : 480.0;
    final qrSize = math.min(preferredSize, math.max(0.0, width - 112));
    return AppPaneModalOverlay(
      key: const ValueKey('voting_qr_overlay'),
      onDismiss: _closeExpanded,
      child: BlockSemantics(
        child: FocusScope(
          node: _modalFocus,
          child: AirgappedSigningFocus(
            autofocus: true,
            child: Semantics(
              scopesRoute: true,
              namesRoute: true,
              explicitChildNodes: true,
              label: context.l10n.votingEnlargeQr,
              child: AppModalCard(
                width: math.min(640.0, width - 32),
                padding: const EdgeInsets.all(AppSpacing.sm),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            context.l10n.commonScanWithKeystone,
                            style: AppTypography.headlineSmall.copyWith(
                              color: context.colors.text.accent,
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 100,
                          child: AppButton(
                            key: const ValueKey('voting_close_enlarged_qr'),
                            focusNode: _closeFocus,
                            constrainContent: true,
                            growWithContent: true,
                            size: AppButtonSize.small,
                            variant: AppButtonVariant.ghost,
                            onPressed: _closeExpanded,
                            child: Text(context.l10n.commonClose),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    _bundleSummary(),
                    const SizedBox(height: AppSpacing.xs),
                    Flexible(
                      child: LayoutBuilder(
                        builder: (_, constraints) => _qr(
                          _qrSizing.fitWithin(
                            math.min(qrSize, constraints.maxHeight),
                            MediaQuery.devicePixelRatioOf(context),
                          ),
                          enlarged: true,
                        ),
                      ),
                    ),
                    if (memoSummary != null) ...[
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        memoSummary,
                        textAlign: TextAlign.center,
                        style: AppTypography.bodySmall.copyWith(
                          color: context.colors.text.secondary,
                        ),
                      ),
                    ],
                    const SizedBox(height: AppSpacing.s),
                    SizedBox(
                      width: math.min(320.0, width - 80),
                      child: _scanButton(),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, constraints) {
      final height = constraints.hasBoundedHeight
          ? constraints.maxHeight
          : 720.0;
      final width = constraints.maxWidth;
      return SizedBox(
        height: height,
        child: Stack(
          children: [
            Positioned.fill(
              child: ExcludeFocus(
                excluding: _expanded,
                child: ExcludeSemantics(
                  excluding: _expanded,
                  child: AirgappedSigningFocus(
                    focusNode: _signingFocus,
                    child: _normal(height, width),
                  ),
                ),
              ),
            ),
            if (_expanded) _enlarged(width),
          ],
        ),
      );
    },
  );
}

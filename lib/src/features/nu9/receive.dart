part of 'screen.dart';

class _Receive extends StatefulWidget {
  const _Receive(this.screen);
  final Nu9Screen screen;

  @override
  State<_Receive> createState() => _ReceiveState();
}

class _ReceiveState extends State<_Receive> {
  Nu9Screen get screen => widget.screen;
  late List<String> _parts;
  late KeystoneQrSizing _sizing;

  @override
  void initState() {
    super.initState();
    _loadCode();
  }

  @override
  void didUpdateWidget(_Receive oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (screen.stage != oldWidget.screen.stage ||
        !identical(screen.data, oldWidget.screen.data)) {
      _loadCode();
    }
  }

  void _loadCode() {
    if (!screen.stage.isQr) return;
    // Keystone caches the rendered symbols by list identity. A fresh cast
    // view or sizing pass when Copy changes the presenter state can stall
    // playback long enough for a camera to miss a fragment.
    _parts = screen.stage == Stage.request
        ? List<String>.unmodifiable(screen.data['frames'] as List)
        : [receiveText(screen.stage, screen.data)];
    _sizing = KeystoneQrSizing.fromParts(_parts);
  }

  @override
  Widget build(BuildContext context) {
    final stage = screen.stage;
    if (stage == Stage.newKey || stage == Stage.diversify) {
      final sponsored = stage == Stage.newKey;
      return SendReviewContentColumn(
        title: context.demo(
          sponsored ? DemoLabel.getShort : DemoLabel.newAddress,
        ),
        titleStyle: AppTypography.headlineLarge,
        children: [
          _Symbol(sponsored ? AppIcons.qr : AppIcons.wallet),
          _Hint(
            context.demo(sponsored ? DemoLabel.getReason : DemoLabel.newReason),
          ),
          if (sponsored)
            ReviewWrapCard(
              mainAxisSize: MainAxisSize.min,
              children: [
                ReviewListRow(
                  label: context.demo(DemoLabel.regFee),
                  value: context.demo(DemoLabel.free),
                ),
              ],
            ),
          _Action(
            screen,
            context.demo(sponsored ? DemoLabel.getShort : DemoLabel.reviewReg),
          ),
        ],
      );
    }
    final l = context.l10n;
    final request = stage == Stage.request;
    final text = receiveText(stage, screen.data);
    final title = request
        ? context.demo(DemoLabel.receive, _ticker)
        : context.demo(DemoLabel.shortReady);
    // Let the column grow when rounding the pitch up and adding the four
    // quiet modules would otherwise push the pattern below 360 logical px.
    final size = _sizing.sizeForPattern(
      request ? 360 : 270,
      MediaQuery.devicePixelRatioOf(context),
    );
    return SizedBox(
      width: math.max(AppWindowSizing.contentAreaMaxWidth, size),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            textAlign: TextAlign.center,
            style: AppTypography.headlineLarge.copyWith(
              color: context.colors.text.accent,
            ),
          ),
          if (request) ...[
            const SizedBox(height: AppSpacing.xs),
            _Hint(context.demo(DemoLabel.longNote)),
            const SizedBox(height: AppSpacing.sm),
            KeystoneSigningQr(
              phase: KeystonePcztQrStagePhase.ready,
              urParts: _parts,
              error: null,
              focusTitle: title,
              caption: _Hint(context.demo(DemoLabel.animated)),
            ),
          ] else ...[
            const SizedBox(height: AppSpacing.md),
            KeystonePcztQrStage(
              phase: KeystonePcztQrStagePhase.ready,
              urParts: _parts,
              error: null,
              wholePixelModules: true,
              size: size,
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              _addressPreview(text),
              style: AppTypography.bodyLarge.copyWith(
                color: context.colors.text.accent,
              ),
            ),
            const SizedBox(height: AppSpacing.s),
            _Hint(context.demo(DemoLabel.shortCaption)),
          ],
          SizedBox(height: request ? AppSpacing.xs : AppSpacing.md),
          Row(
            children: [
              Expanded(flex: 4, child: _CopyButton(screen)),
              const SizedBox(width: AppSpacing.s),
              Expanded(
                flex: 3,
                child: AppButton(
                  key: screen.shareKey,
                  expand: true,
                  variant: AppButtonVariant.secondary,
                  onPressed: () => _share(context, text),
                  leading: const AppIcon(AppIcons.share, size: 18),
                  child: Text(
                    request
                        ? l.receiveRequestShare
                        : context.demo(DemoLabel.share),
                  ),
                ),
              ),
            ],
          ),
          if (request) ...[
            const SizedBox(height: AppSpacing.md),
            _Hint(context.demo(DemoLabel.shortHint)),
            const SizedBox(height: AppSpacing.xs),
            AppButton(
              variant: AppButtonVariant.ghost,
              size: AppButtonSize.medium,
              onPressed: screen.onRegister,
              child: Text(context.demo(DemoLabel.getShort)),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _share(BuildContext context, String text) async {
    try {
      final result = await screen.share(ShareParams(text: text));
      if (context.mounted && result.status != ShareResultStatus.dismissed) {
        showAppToast(
          context,
          context.demo(DemoLabel.shareReady),
          iconName: AppIcons.share,
        );
      }
    } catch (_) {
      if (context.mounted) {
        showAppToast(context, context.demo(DemoLabel.shareFailed));
      }
    }
  }
}

class _CopyButton extends StatelessWidget {
  const _CopyButton(this.screen);
  final Nu9Screen screen;

  Future<void> _copy(BuildContext context, String confirmation) async {
    try {
      if (screen.stage == Stage.gift) {
        await screen.copyGift();
      } else {
        await Clipboard.setData(
          ClipboardData(text: receiveText(screen.stage, screen.data)),
        );
      }
    } catch (_) {
      if (context.mounted) {
        showAppToast(context, context.demo(DemoLabel.copyFailed));
      }
      return;
    }
    if (!context.mounted) return;
    showAppToast(context, confirmation);
    screen.onCopied();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final (label, confirmation) = switch (screen.stage) {
      Stage.request => (
        l.receiveRequestCopyRequestLink,
        l.receiveRequestLinkCopied,
      ),
      Stage.gift => (
        l.paymentLinkCopyLinkSemanticLabel,
        l.paymentLinkLinkCopied,
      ),
      _ => (l.commonCopyAddress, l.commonAddressCopied),
    };
    return AppButton(
      key: screen.copyKey,
      expand: true,
      leading: const AppIcon(AppIcons.copy, size: 18),
      onPressed: () => _copy(context, confirmation),
      child: Text(label),
    );
  }
}

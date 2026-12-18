import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

import '../../../core/feedback/app_haptics.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/platform/screenshot_observer.dart';
import '../../../core/privacy/route_coverage_aware.dart';
import '../../../core/privacy/sensitive_privacy_overlay.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../shared/bip39_passphrase_footer.dart';
import '../shared/onboarding_flow_args.dart';
import '../../settings/screens/mobile/mobile_seed_phrase_screen.dart'
    show MobileSeedScreenshotWarningSheet;
import 'mobile_bip39_passphrase_sheet.dart';
import 'mobile_onboarding_progress.dart';
import 'mobile_onboarding_progress_scope.dart';
import 'mobile_onboarding_scaffold.dart';
import '../../../core/privacy/sensitive_semantics.dart';

const _kImportReviewSeedColumns = 3;
const _kImportReviewSeedChipHeight = 24.0;
const _kImportReviewSeedHeaderHeight = 32.0;

/// The BIP39 passphrase band is a box tucked behind the seed card, as on the
/// desktop import screen; only its bottom [_kImportReviewPassphraseVisible]
/// pixels show below the card.
const _kImportReviewPassphraseBandHeight = 96.0;
const _kImportReviewPassphraseVisible = 52.0;

enum MobileImportReviewResult { clear }

/// Review step for software wallet import. Figma `Review Import`: after
/// clipboard paste or manual word entry, the user gets one final seed phrase
/// confirmation before birthday selection starts.
///
/// Like the desktop import screen, the seed card carries a Clear button in
/// its header and an optional BIP39 passphrase band under it, so a wallet
/// made with a passphrase (the "25th word") can be imported on mobile too.
class MobileImportReviewScreen extends StatefulWidget {
  const MobileImportReviewScreen({
    required this.args,
    this.screenshotStream,
    this.privacyOverlayController,
    super.key,
  });

  final ImportSecretPassphraseArgs args;

  /// Test seam — production listens to the platform screenshot events.
  @visibleForTesting
  final Stream<void>? screenshotStream;

  @visibleForTesting
  final SensitivePrivacyOverlayController? privacyOverlayController;

  @override
  State<MobileImportReviewScreen> createState() =>
      _MobileImportReviewScreenState();
}

class _MobileImportReviewScreenState extends State<MobileImportReviewScreen>
    with RouteCoverageAware<MobileImportReviewScreen> {
  StreamSubscription<void>? _screenshotSub;
  late final bool _ownsPrivacyController;
  late final SensitivePrivacyOverlayController _privacyController;
  bool _screenshotSheetShowing = false;
  bool _passphraseSheetShowing = false;
  late String _bip39Passphrase = widget.args.bip39Passphrase;

  List<String> get _words => widget.args.mnemonic
      .trim()
      .split(RegExp(r'\s+'))
      .where((word) => word.isNotEmpty)
      .toList();

  @override
  void initState() {
    super.initState();
    _ownsPrivacyController = widget.privacyOverlayController == null;
    _privacyController =
        widget.privacyOverlayController ??
        SensitivePrivacyEnvironmentController();
    _screenshotSub = (widget.screenshotStream ?? screenshotEvents()).listen(
      (_) => _onScreenshot(),
    );
  }

  @override
  void dispose() {
    _screenshotSub?.cancel();
    if (_ownsPrivacyController) _privacyController.dispose();
    super.dispose();
  }

  bool get _isCurrentRoute => ModalRoute.of(context)?.isCurrent ?? true;

  Future<void> _onScreenshot() async {
    if (_screenshotSheetShowing || !_isCurrentRoute || !mounted) return;
    _screenshotSheetShowing = true;
    unawaited(AppHaptics.privacyToggle());
    try {
      await showAppMobileSheet<void>(
        context: context,
        builder: (_) => const MobileSeedScreenshotWarningSheet(),
      );
    } finally {
      _screenshotSheetShowing = false;
    }
  }

  Future<void> _openBip39Passphrase() async {
    if (_passphraseSheetShowing) return;
    _passphraseSheetShowing = true;
    try {
      final passphrase = await showMobileBip39PassphraseSheet(
        context,
        initial: _bip39Passphrase,
      );
      if (!mounted || passphrase == null) return;
      setState(() => _bip39Passphrase = passphrase);
    } finally {
      _passphraseSheetShowing = false;
    }
  }

  void _continue(BuildContext context) {
    context.pushOnboarding(
      '/import/birthday',
      extra: ImportBirthdayArgs(
        mnemonic: widget.args.mnemonic,
        bip39Passphrase: _bip39Passphrase,
      ),
    );
  }

  void _clear(BuildContext context) {
    if (context.canPop()) {
      context.pop(MobileImportReviewResult.clear);
      return;
    }
    context.goOnboarding('/import');
  }

  @override
  Widget build(BuildContext context) {
    final words = _words;
    return SensitivePrivacyOverlay(
      sensitiveContentVisible: words.isNotEmpty && !isCoveredByNextRoute,
      controller: _privacyController,
      child: MobileOnboardingStepScaffold(
        progress: MobileOnboardingProgressScope.of(
          context,
        ).at(OnboardingFlow.importWallet, OnboardingStage.phraseReview).value,
        onBack: () => Navigator.of(context).maybePop(),
        title: context.l10n.onboardingReviewImportTitle,
        subtitle: context.l10n.onboardingReviewImportSubtitle,
        bottomArea: AppButton(
          key: const ValueKey('mobile_import_review_continue'),
          expand: true,
          constrainContent: true,
          onPressed: () => _continue(context),
          trailing: const AppIcon(AppIcons.chevronForward),
          child: Text(
            context.l10n.onboardingReviewConfirmContinue,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        child: MobileImportReviewSecretCard(
          words: words,
          bip39Passphrase: _bip39Passphrase,
          onClear: () => _clear(context),
          onOpenBip39Passphrase: () => unawaited(_openBip39Passphrase()),
        ),
      ),
    );
  }
}

/// The seed card with the optional BIP39 passphrase band tucked under it.
class MobileImportReviewSecretCard extends StatelessWidget {
  const MobileImportReviewSecretCard({
    required this.words,
    required this.bip39Passphrase,
    required this.onClear,
    required this.onOpenBip39Passphrase,
    super.key,
  });

  final List<String> words;
  final String bip39Passphrase;
  final VoidCallback onClear;
  final VoidCallback onOpenBip39Passphrase;

  @override
  Widget build(BuildContext context) {
    return Stack(
      key: const ValueKey('mobile_import_review_secret_card'),
      children: [
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: _kImportReviewPassphraseBandHeight,
          child: Bip39PassphraseFooter(
            passphrase: bip39Passphrase,
            visibleHeight: _kImportReviewPassphraseVisible,
            onPressed: onOpenBip39Passphrase,
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(
            bottom: _kImportReviewPassphraseVisible,
          ),
          child: MobileImportReviewSeedCard(words: words, onClear: onClear),
        ),
      ],
    );
  }
}

class MobileImportReviewSeedCard extends StatelessWidget {
  const MobileImportReviewSeedCard({
    required this.words,
    this.onClear,
    super.key,
  });

  final List<String> words;

  /// Shows the header's Clear button when set.
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final onClear = this.onClear;
    return Container(
      key: const ValueKey('mobile_import_review_seed_card'),
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: colors.background.homeCard,
        borderRadius: BorderRadius.circular(AppRadii.large),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            // A minimum, so large accessibility text grows the header.
            constraints: const BoxConstraints(
              minHeight: _kImportReviewSeedHeaderHeight,
            ),
            child: Row(
              children: [
                AppIcon(
                  AppIcons.key,
                  size: AppIconSize.medium,
                  color: colors.text.homeCard,
                ),
                const SizedBox(width: AppSpacing.xxs),
                Expanded(
                  child: Text(
                    context.l10n.secretPassphraseTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.headlineSmall.copyWith(
                      color: colors.text.homeCard,
                    ),
                  ),
                ),
                if (onClear != null)
                  AppButton(
                    key: const ValueKey('mobile_import_review_clear'),
                    onPressed: onClear,
                    variant: AppButtonVariant.secondary,
                    size: AppButtonSize.mediumLarge,
                    height: 24,
                    // A minimum width, not a fixed one: Korean "지우기" is
                    // wider than "Clear".
                    minWidth: 52,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xxs,
                    ),
                    child: Text(context.l10n.commonClear),
                  ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.s),
          SensitiveSemantics(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final chipWidth = _chipWidthFor(constraints.maxWidth);
                return Wrap(
                  spacing: AppSpacing.xs,
                  runSpacing: AppSpacing.xxs,
                  children: [
                    for (var index = 0; index < words.length; index++)
                      _wordChip(context, index, chipWidth),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  double _chipWidthFor(double availableWidth) {
    final gapWidth = AppSpacing.xs * (_kImportReviewSeedColumns - 1);
    if (!availableWidth.isFinite) return 0;
    // Floor to a hundredth so rounding never pushes the third chip onto the
    // next run.
    final width = (availableWidth - gapWidth) / _kImportReviewSeedColumns;
    return math.max(0.0, (width * 100).floorToDouble() / 100);
  }

  Widget _wordChip(BuildContext context, int index, double width) {
    final colors = context.colors;
    return ConstrainedBox(
      key: ValueKey('mobile_import_review_word_chip_${index + 1}'),
      // A fixed width keeps three to a row; the height is only a minimum so
      // the row grows with large accessibility text instead of clipping.
      constraints: BoxConstraints.tightFor(
        width: width,
      ).copyWith(minHeight: _kImportReviewSeedChipHeight),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xxs),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              (index + 1).toString().padLeft(2, '0'),
              key: ValueKey('mobile_import_review_word_index_${index + 1}'),
              style: AppTypography.codeSmall.copyWith(color: colors.text.muted),
            ),
            const SizedBox(width: AppSpacing.xxs),
            Flexible(
              child: Align(
                alignment: Alignment.centerLeft,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    words[index],
                    key: ValueKey('mobile_import_review_word_${index + 1}'),
                    maxLines: 1,
                    style: AppTypography.labelLarge.copyWith(
                      color: colors.text.homeCard,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

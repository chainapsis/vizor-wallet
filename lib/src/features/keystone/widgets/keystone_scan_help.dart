import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/l10n/inline_spans.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';

final _keystoneFirmwareUri = Uri.parse('https://keyst.one/firmware');

Future<void> _openKeystoneFirmware() async {
  try {
    await launchUrl(_keystoneFirmwareUri, mode: LaunchMode.externalApplication);
  } on Exception {
    // Keep the help usable when the operating system cannot open a URL.
  }
}

/// Desktop help that expands in the request body without covering its QR or
/// actions. Each ready session starts collapsed.
class KeystoneScanHelp extends StatefulWidget {
  const KeystoneScanHelp({
    required this.visible,
    required this.urParts,
    super.key,
  });

  final bool visible;
  final List<String> urParts;

  @override
  State<KeystoneScanHelp> createState() => _KeystoneScanHelpState();
}

class _KeystoneScanHelpState extends State<KeystoneScanHelp> {
  bool _expanded = false;

  @override
  void didUpdateWidget(covariant KeystoneScanHelp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.visible || !listEquals(oldWidget.urParts, widget.urParts)) {
      _expanded = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.visible) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          button: true,
          enabled: true,
          expanded: _expanded,
          child: IntrinsicWidth(
            child: AppButton(
              key: const ValueKey('keystone_scan_help_toggle'),
              variant: AppButtonVariant.ghost,
              size: AppButtonSize.medium,
              constrainContent: true,
              growWithContent: true,
              leading: const ExcludeSemantics(child: AppIcon(AppIcons.help)),
              onPressed: () => setState(() => _expanded = !_expanded),
              child: Text(context.l10n.keystoneScanIssuesTitle),
            ),
          ),
        ),
        if (_expanded) ...[
          const SizedBox(height: AppSpacing.xs),
          const KeystoneScanHelpDetails(),
        ],
      ],
    );
  }
}

class KeystoneScanHelpDetails extends StatelessWidget {
  const KeystoneScanHelpDetails({super.key});

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final style = AppTypography.bodySmall.copyWith(
        color: context.colors.text.secondary,
      );
      return Text.rich(
        TextSpan(
          children: inlineSlotSpans(
            context.l10n.keystoneFirmwareUpdate(kInlineSlot),
            {
              kInlineSlot: WidgetSpan(
                alignment: PlaceholderAlignment.baseline,
                baseline: TextBaseline.alphabetic,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: constraints.maxWidth),
                  child: _KeystoneFirmwareLink(
                    child: Text(
                      'keyst.one/firmware', // l10n-ignore: URL
                      style: style.copyWith(
                        decoration: TextDecoration.underline,
                      ),
                    ),
                  ),
                ),
              ),
            },
          ),
        ),
        key: const ValueKey('keystone_scan_help_details'),
        style: style,
      );
    },
  );
}

class _KeystoneFirmwareLink extends StatefulWidget {
  const _KeystoneFirmwareLink({required this.child});

  final Widget child;

  @override
  State<_KeystoneFirmwareLink> createState() => _KeystoneFirmwareLinkState();
}

class _KeystoneFirmwareLinkState extends State<_KeystoneFirmwareLink> {
  bool _focused = false;

  void _activate() => unawaited(_openKeystoneFirmware());

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.enter &&
        key != LogicalKeyboardKey.numpadEnter &&
        key != LogicalKeyboardKey.space) {
      return KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) _activate();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Semantics(
    key: const ValueKey('keystone_firmware_link'),
    link: true,
    label: context.l10n.keystoneFirmwareOpenPage,
    excludeSemantics: true,
    onTap: _activate,
    child: Focus(
      onFocusChange: (focused) => setState(() => _focused = focused),
      onKeyEvent: _handleKeyEvent,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _activate,
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: _focused
                  ? Border.all(color: context.colors.text.accent)
                  : null,
              borderRadius: BorderRadius.circular(AppRadii.small),
            ),
            child: widget.child,
          ),
        ),
      ),
    ),
  );
}

/// Opens the mobile scan help sheet, which suggests a Keystone firmware update
/// when the device cannot read a request.
Future<void> showMobileKeystoneScanHelp(BuildContext context) =>
    showAppMobileSheet<void>(
      context: context,
      builder: (sheetContext) => MobileModalScaffold(
        title: '',
        showTitle: false,
        showClose: false,
        onClose: () => Navigator.of(sheetContext).pop(),
        child: MobileKeystoneScanHelpBody(
          onConfirm: () => Navigator.of(sheetContext).pop(),
        ),
      ),
    );

/// The body of [showMobileKeystoneScanHelp]'s sheet.
class MobileKeystoneScanHelpBody extends StatelessWidget {
  const MobileKeystoneScanHelpBody({required this.onConfirm, super.key});

  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.center,
          child: Image.asset(
            'assets/illustrations/keystone_qr_scan_error.webp',
            width: 48,
            height: 48,
            filterQuality: FilterQuality.high,
          ),
        ),
        const SizedBox(height: AppSpacing.base),
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 255),
            child: Text(
              context.l10n.migrationKeystoneScanIssuesTitle,
              textAlign: TextAlign.center,
              style: AppTypography.bodyLarge.copyWith(
                color: colors.text.accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          context.l10n.migrationKeystoneScanIssuesBody,
          textAlign: TextAlign.center,
          style: AppTypography.bodyMediumStrong.copyWith(
            color: colors.text.accent,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        AppButton(
          expand: true,
          height: 50,
          onPressed: onConfirm,
          child: Text(context.l10n.migrationKeystoneScanIssuesConfirm),
        ),
      ],
    );
  }
}

/// The help icon that trails a mobile Keystone scan prompt.
class MobileKeystoneScanHelpButton extends StatelessWidget {
  const MobileKeystoneScanHelpButton({
    required this.color,
    required this.onShowHelp,
    super.key,
  });

  static const _visualSize = 28.0;
  static const _tapSize = 44.0;

  final Color color;
  final VoidCallback onShowHelp;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: context.l10n.migrationMobileKeystoneHelpSemantics,
      excludeSemantics: true,
      child: SizedBox.square(
        key: const ValueKey('mobile_keystone_scan_help'),
        dimension: _visualSize,
        // The icon only occupies 28px of layout so it stays on the sentence
        // line, while the tap target overflows to the 44pt minimum.
        child: OverflowBox(
          maxWidth: _tapSize,
          maxHeight: _tapSize,
          child: GestureDetector(
            key: const ValueKey('mobile_keystone_scan_help_tap_target'),
            behavior: HitTestBehavior.opaque,
            onTap: onShowHelp,
            child: SizedBox.square(
              dimension: _tapSize,
              child: Center(
                child: AppIcon(AppIcons.help, size: 20, color: color),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

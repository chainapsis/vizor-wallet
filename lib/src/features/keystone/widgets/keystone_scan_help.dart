import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/l10n/inline_spans.dart';
import '../../../core/l10n/l10n.dart';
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

/// Shown with a signing QR once requests carry a branch that older Keystone
/// firmware refuses (`keystoneNetworkUpgradeNoticeProvider`). The device
/// shows "Invalid QR Code" and sends nothing back, so Vizor cannot detect the
/// refusal itself.
class KeystoneNetworkUpgradeNotice extends StatelessWidget {
  const KeystoneNetworkUpgradeNotice({this.style, super.key});

  /// Defaults to the desktop help style; mobile passes its body style.
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final style = (this.style ?? AppTypography.bodySmall).copyWith(
        color: context.colors.text.secondary,
      );
      return Text.rich(
        TextSpan(
          children: inlineSlotSpans(
            context.l10n.keystoneUpgradeFirmwareNotice(kInlineSlot),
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
        key: const ValueKey('keystone_network_upgrade_notice'),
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

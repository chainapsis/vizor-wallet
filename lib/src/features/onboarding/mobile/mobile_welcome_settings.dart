import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../providers/app_language_provider.dart';
import '../../settings/widgets/language_picker.dart';
import '../providers/welcome_network_settings_provider.dart';
import '../shared/welcome_language_button.dart';
import 'mobile_network_settings_sheet.dart';

/// Language and network controls shared by the mobile first-run entry screens.
class MobileWelcomeSettings extends ConsumerStatefulWidget {
  const MobileWelcomeSettings({this.enabled = true, super.key});

  final bool enabled;

  @override
  ConsumerState<MobileWelcomeSettings> createState() =>
      _MobileWelcomeSettingsState();
}

class _MobileWelcomeSettingsState extends ConsumerState<MobileWelcomeSettings> {
  Future<void> _openLanguageSheet() async {
    if (!widget.enabled || ref.read(welcomeNetworkSettingsPresentedProvider)) {
      return;
    }
    final presentation = ref.read(
      welcomeNetworkSettingsPresentedProvider.notifier,
    );
    final current = ref.read(appLanguageProvider);
    presentation.setPresented(true);
    try {
      final choice = await showMobileLanguageSheet(
        context,
        current: current,
        available: ref.read(availableAppLanguagesProvider),
      );
      if (!mounted || choice == null || choice == current) return;
      await ref.read(appLanguageProvider.notifier).set(choice);
    } catch (_) {
      if (mounted) {
        showAppToast(context, context.l10n.settingsLanguageUpdateFailed);
      }
    } finally {
      presentation.setPresented(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    const background = Color(0x66000000);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (ref.watch(availableAppLanguagesProvider).length > 1) ...[
          Flexible(
            child: WelcomeLanguageButton(
              key: const ValueKey('mobile_welcome_language'),
              height: 44,
              background: background,
              hoverBackground: background,
              onTap: widget.enabled
                  ? () => unawaited(_openLanguageSheet())
                  : null,
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
        ],
        Semantics(
          label: context.l10n.networkSettingsTitle,
          button: true,
          enabled: widget.enabled,
          child: GestureDetector(
            key: const ValueKey('mobile_welcome_network_settings'),
            behavior: HitTestBehavior.opaque,
            onTap: widget.enabled
                ? () =>
                      unawaited(showMobileWelcomeNetworkSettings(context, ref))
                : null,
            child: Container(
              width: 44,
              height: 44,
              decoration: const BoxDecoration(
                color: background,
                shape: BoxShape.circle,
              ),
              child: const Center(
                child: AppIcon(
                  AppIcons.cog,
                  size: 24,
                  color: Color(0xffffffff),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

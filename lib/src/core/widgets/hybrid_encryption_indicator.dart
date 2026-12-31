import 'package:flutter/widgets.dart';

import '../../rust/api/sync.dart' as rust_sync;
import '../config/network_config.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import 'app_icon.dart';
import 'app_tooltip.dart';

bool usesHybridEncryption(String address) =>
    kZcashNu9Devnet && rust_sync.isHybridRecipient(address: address.trim());

class HybridEncryptionIndicator extends StatelessWidget {
  const HybridEncryptionIndicator({super.key});

  @override
  Widget build(BuildContext context) {
    final accent = context.colors.text.brandCrimson;
    return Center(
      child: AppTooltip(
        message: context.l10n.hybridEncryptionTooltip,
        tapToShow: true,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppIcon(AppIcons.shieldKeyhole, color: accent),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    context.l10n.hybridEncryption,
                    style: AppTypography.bodyMediumStrong.copyWith(
                      color: context.colors.text.accent,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                AppIcon(
                  AppIcons.help,
                  size: 16,
                  color: context.colors.text.secondary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

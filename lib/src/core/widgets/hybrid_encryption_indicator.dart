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
  const HybridEncryptionIndicator({super.key, this.discoveredByPir = false})
    : _requestsPir = false;

  /// Only used after Rust validates the hybrid recipient. The devnet address
  /// prefix distinguishes a request for discovery tags from a scan-only address.
  HybridEncryptionIndicator.forRecipient(String? address, {super.key})
    : discoveredByPir = false,
      _requestsPir =
          address?.trim().toLowerCase().startsWith('zpirtest1') ?? false;

  final bool discoveredByPir;
  final bool _requestsPir;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Wrap(
        alignment: WrapAlignment.center,
        spacing: AppSpacing.xs,
        runSpacing: AppSpacing.xs,
        children: [
          _indicator(context, pir: false),
          if (discoveredByPir || _requestsPir) _indicator(context, pir: true),
        ],
      ),
    );
  }

  Widget _indicator(BuildContext context, {required bool pir}) {
    final accent = context.colors.text.brandCrimson;
    return AppTooltip(
      message: switch ((pir, _requestsPir)) {
        (false, _) => context.l10n.hybridEncryptionTooltip,
        (true, true) => context.l10n.pirDiscoveryRequestTooltip,
        (true, false) => context.l10n.pirDiscoveryTooltip,
      },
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
              AppIcon(
                pir ? AppIcons.search : AppIcons.shieldKeyhole,
                color: accent,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  pir
                      ? context.l10n.settingsPqDiscoveryPir
                      : context.l10n.hybridEncryption,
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
    );
  }
}

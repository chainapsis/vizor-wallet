import 'package:flutter/widgets.dart';

import '../../providers/account_models.dart';
import '../theme/app_theme.dart';
import 'app_icon.dart';
import 'vault_app_icon.dart';

class HardwareSignerBadge extends StatelessWidget {
  const HardwareSignerBadge({
    required this.kind,
    required this.ringColor,
    required this.iconColor,
    this.mobile = false,
    this.borderWidth = 2,
    super.key,
  });

  final HardwareSignerKind kind;
  final Color ringColor;
  final Color iconColor;
  final bool mobile;
  final double borderWidth;

  @override
  Widget build(BuildContext context) {
    final badgeKey = ValueKey('hardware_signer_badge_${kind.name}');
    final radius = mobile ? 6.0 : 4.0;
    final icon = switch (kind) {
      HardwareSignerKind.keystone => AppIcon(
        AppIcons.keystone,
        key: badgeKey,
        size: mobile ? 12 : 14,
        color: iconColor,
      ),
      HardwareSignerKind.ledger => AppIcon(
        AppIcons.ledger,
        key: badgeKey,
        size: 16,
        color: iconColor,
      ),
      // Back the transparent corners with the ring, including the clip edge.
      HardwareSignerKind.vault => ColoredBox(
        color: ringColor,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(
            mobile ? radius - borderWidth : radius,
          ),
          child: VaultAppIcon(key: badgeKey, size: 16),
        ),
      ),
      HardwareSignerKind.unavailable => null,
    };
    if (icon == null) return const SizedBox.shrink();

    return Container(
      width: mobile ? 20 : 16,
      height: mobile ? 20 : 16,
      decoration: BoxDecoration(
        color: kind == HardwareSignerKind.vault
            ? null
            : context.colors.background.inverse,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: ringColor,
          width: borderWidth,
          // Desktop keeps the full 16px inside the ring.
          strokeAlign: mobile
              ? BorderSide.strokeAlignInside
              : BorderSide.strokeAlignOutside,
        ),
      ),
      child: Center(child: icon),
    );
  }
}

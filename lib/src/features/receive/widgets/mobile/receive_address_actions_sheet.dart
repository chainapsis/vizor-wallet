import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../../core/config/network_config.dart'
    show kZcashDefaultCurrencyTicker;
import '../../../../core/l10n/l10n.dart';
import '../../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/app_icon.dart';
import '../../../../core/widgets/mobile/mobile_action_card.dart';
import '../receive_address_widgets.dart';

enum ReceiveAddressAction { share, request, about, copyPq, verifyPq }

Future<ReceiveAddressAction?> showReceiveAddressActions(
  BuildContext context, {
  required ReceiveAddressType type,
  required bool quantumSafe,
  bool canCopyPq = false,
  bool canVerifyPq = false,
}) async {
  final l = context.l10n;
  final shielded = type == ReceiveAddressType.shielded;
  final pool = shielded
      ? l.poolShielded
      : quantumSafe
      ? l.poolQuantumSafe
      : l.poolTransparent;
  // Finish dismissing the sheet before sharing or opening another route.
  ModalRoute<ReceiveAddressAction>? sheet;
  final action = await showAppMobileSheet<ReceiveAddressAction>(
    context: context,
    onRouteCreated: (route) => sheet = route,
    builder: (context) {
      void pick(ReceiveAddressAction action) =>
          Navigator.of(context).pop(action);
      Widget card(ReceiveAddressAction action, String icon, String label) =>
          FocusableActionDetector(
            shortcuts: const {
              SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
              SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
            },
            actions: {
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (_) {
                  pick(action);
                  return null;
                },
              ),
            },
            child: MobileActionCard(
              key: ValueKey('receive_${action.name}_button'),
              icon: icon,
              title: label,
              onTap: () => pick(action),
            ),
          );
      return MobileModalScaffold(
        title: l.receiveTitle(kZcashDefaultCurrencyTicker),
        onClose: () => Navigator.of(context).pop(),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: AppSpacing.s,
          children: [
            if (shielded && canCopyPq)
              card(
                ReceiveAddressAction.copyPq,
                AppIcons.copy,
                l.receiveCopyPqAddress,
              ),
            if (shielded && canVerifyPq)
              card(
                ReceiveAddressAction.verifyPq,
                AppIcons.vizorVault,
                l.receiveVerifyPqAddress,
              ),
            card(
              ReceiveAddressAction.share,
              AppIcons.share,
              shielded
                  ? l.receiveShareShieldedAddress
                  : quantumSafe
                  ? l.receiveSharePostQuantumAddress
                  : l.receiveShareTransparentAddress,
            ),
            card(
              ReceiveAddressAction.request,
              AppIcons.coins,
              l.receiveRequestPoolZec(pool, kZcashDefaultCurrencyTicker),
            ),
            card(
              ReceiveAddressAction.about,
              AppIcons.help,
              quantumSafe
                  ? l.receiveAboutPostQuantumVault
                  : l.receiveAboutPoolAddresses(pool),
            ),
          ],
        ),
      );
    },
  );
  await sheet?.completed;
  return action;
}

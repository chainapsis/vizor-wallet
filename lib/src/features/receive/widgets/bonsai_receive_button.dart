import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/bonsai_regtest.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/untranslated_details.dart';
import '../../../providers/account_provider.dart';
import '../../keystone/widgets/keystone_bonsai_keys_dialog.dart';
import '../../quantum_safe/quantum_safe_hardware.dart';

class BonsaiReceiveButton extends ConsumerWidget {
  const BonsaiReceiveButton({this.compact = false, super.key});

  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(bonsaiConfiguredProvider)) {
      return const SizedBox.shrink();
    }
    final wallet = ref.watch(accountProvider).value;
    if (!quantumSafeAccountSupported(
      wallet?.activeAccount,
      ref.watch(bonsaiHardwareEnabledProvider),
    )) {
      return const SizedBox.shrink();
    }
    final account = wallet?.activeAccountUuid;
    final VoidCallback? onPressed = account == null
        ? null
        : () => unawaited(openBonsaiReceive(context));
    return compact
        ? AppButton(
            key: const ValueKey('home_quantum_safe_receive_button'),
            variant: AppButtonVariant.ghost,
            size: AppButtonSize.medium,
            growWithContent: true,
            onPressed: onPressed,
            child: Text(context.l10n.homeReceive),
          )
        : TextButton(
            key: const ValueKey('receive_quantum_safe_button'),
            onPressed: onPressed,
            child: Text(context.l10n.receiveBonsaiTransparent),
          );
  }
}

/// Opens Quantum-Safe Receive, preserving the caller's route stack (including
/// mobile edge-swipe Back). A Keystone account first gets any receiver keys it
/// needs from the device, and stays put if the user closes that dialog.
Future<void> openBonsaiReceive(BuildContext context) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final account = container.read(accountProvider).value?.activeAccount;
  if (account != null && account.isKeystone) {
    try {
      if (!await shareKeystoneBonsaiKeys(context, account.uuid)) return;
    } catch (error) {
      if (!context.mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(context.l10n.receiveBonsaiTransparent),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(context.l10n.receiveAddressLoadFailed),
              UntranslatedDetailsButton(details: error.toString()),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(context.l10n.commonClose),
            ),
          ],
        ),
      );
      return;
    }
    if (!context.mounted) return;
  }
  unawaited(context.push('/receive?pool=transparent'));
}

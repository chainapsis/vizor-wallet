import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/bonsai_regtest.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/widgets/app_button.dart';
import '../../../providers/account_provider.dart';

class BonsaiReceiveButton extends ConsumerWidget {
  const BonsaiReceiveButton({this.compact = false, super.key});

  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(bonsaiRegtestConfiguredProvider)) {
      return const SizedBox.shrink();
    }
    final wallet = ref.watch(accountProvider).value;
    if (wallet?.activeAccount?.isHardware != false) {
      return const SizedBox.shrink();
    }
    final account = wallet?.activeAccountUuid;
    final VoidCallback? onPressed = account == null
        ? null
        : () => openBonsaiReceive(context);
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

/// Preserve the caller's route stack (including mobile edge-swipe Back).
void openBonsaiReceive(BuildContext context) {
  unawaited(context.push('/receive?pool=transparent'));
}

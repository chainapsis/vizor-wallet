import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../models/swap_hardware_broadcast_result.dart';
import '../../models/swap_models.dart';
import '../../widgets/swap_ledger_signing_overlay.dart';

class MobileSwapLedgerSignArgs {
  const MobileSwapLedgerSignArgs({required this.intent});

  final SwapIntent intent;
}

class MobileSwapLedgerSignSuccess {
  const MobileSwapLedgerSignSuccess(this.broadcast);

  final SwapHardwareBroadcastResult broadcast;
}

class MobileSwapLedgerSignScreen extends ConsumerWidget {
  const MobileSwapLedgerSignScreen({required this.args, super.key});

  final MobileSwapLedgerSignArgs args;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SwapLedgerSigningOverlay(
      mobile: true,
      intent: args.intent,
      onCancel: () => context.pop(),
      onDepositBroadcast: (broadcast) async {
        if (context.mounted) {
          context.pop(MobileSwapLedgerSignSuccess(broadcast));
        }
      },
    );
  }
}

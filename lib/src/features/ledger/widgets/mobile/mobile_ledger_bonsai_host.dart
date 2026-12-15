import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/navigation/external_action_guard_hold.dart';
import '../../../../providers/account_provider.dart';
import '../../services/ledger_device_selection.dart';
import '../mobile_ledger_signing_surface.dart';
import 'mobile_ledger_access_content.dart';

/// PQ payments and explicit receive-key requests run outside the usual PCZT
/// signing route. Present their picker without replacing the operation owner.
class MobileLedgerBonsaiHost extends ConsumerWidget {
  const MobileLedgerBonsaiHost({required this.child, super.key});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final request = ref.watch(
      ledgerDeviceSelectionProvider.select(
        (pending) => pending?.useBonsaiPicker == true ? pending : null,
      ),
    );
    final account = request == null
        ? null
        : ref.watch(
            accountProvider.select((state) => state.value?.activeAccount),
          );
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        if (request != null &&
            account != null &&
            account.uuid == request.accountUuid)
          ExternalActionGuardHold(
            key: ObjectKey(request),
            child: MobileLedgerSigningSurface(
              canLeave: true,
              onBack: request.cancel,
              child: MobileLedgerAccessContent(
                account: account,
                selectionRequest: request,
                onRetry: null,
                onClose: request.cancel,
              ),
            ),
          ),
      ],
    );
  }
}

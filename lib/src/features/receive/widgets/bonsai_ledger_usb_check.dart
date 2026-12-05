import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/l10n.dart';
import '../../../providers/account_models.dart';
import '../../ledger/services/ledger_app_readiness_service.dart';
import '../../ledger/services/ledger_failure_guidance.dart';

/// Reads the open app over USB. A successful read only establishes transport
/// and app identity. Bonsai provisioning requires a matching key derivation.
class BonsaiLedgerUsbCheck extends ConsumerStatefulWidget {
  const BonsaiLedgerUsbCheck({super.key});

  @override
  ConsumerState<BonsaiLedgerUsbCheck> createState() =>
      _BonsaiLedgerUsbCheckState();
}

class _BonsaiLedgerUsbCheckState extends ConsumerState<BonsaiLedgerUsbCheck> {
  late Future<LedgerDeviceAppSnapshot> _request;

  Future<LedgerDeviceAppSnapshot> _readApp() => ref
      .read(
        ledgerAppReadinessDeviceForTransportProvider(
          LedgerConnectionTransport.usb,
        ),
      )
      .queryZcashApp();

  @override
  void initState() {
    super.initState();
    _request = _readApp();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return FutureBuilder<LedgerDeviceAppSnapshot>(
      future: _request,
      builder: (context, result) {
        final pending = result.connectionState != ConnectionState.done;
        final device = result.data;
        final String status;
        if (pending) {
          status = l10n.ledgerCheckingUsb;
        } else if (result.hasError) {
          status =
              ledgerFailureGuidance(l10n, result.error!)?.message ??
              l10n.ledgerConnectionRequiredUsb;
        } else {
          status = switch (device?.status) {
            LedgerDeviceAppStatus.open =>
              device?.version?.isNotEmpty == true
                  ? l10n.bonsaiLedgerAppVersion(device!.version!)
                  : l10n.ledgerReadinessAppNotVerified,
            LedgerDeviceAppStatus.dashboard ||
            LedgerDeviceAppStatus.other => l10n.ledgerReadinessOpenZcashApp,
            LedgerDeviceAppStatus.locked => l10n.ledgerFailureMsgUnlock,
            LedgerDeviceAppStatus.disconnected ||
            null => l10n.ledgerConnectionRequiredUsb,
          };
        }
        return AlertDialog(
          title: Text(l10n.bonsaiLedgerUsbCheck),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(liveRegion: true, child: Text(status)),
              const SizedBox(height: 12),
              Text(l10n.bonsaiLedgerDerivationPending),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(l10n.commonClose),
            ),
            TextButton(
              onPressed: pending
                  ? null
                  : () => setState(() {
                      _request = _readApp();
                    }),
              child: Text(l10n.commonTryAgain),
            ),
          ],
        );
      },
    );
  }
}

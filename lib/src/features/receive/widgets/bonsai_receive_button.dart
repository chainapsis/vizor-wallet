import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/bonsai_regtest.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/widgets/untranslated_details.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/receive_address_provider.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../ledger/ledger_capability.dart';
import 'bonsai_ledger_usb_check.dart';
import 'receive_address_widgets.dart';

class BonsaiReceiveButton extends ConsumerWidget {
  const BonsaiReceiveButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!bonsaiRegtestConfigured) return const SizedBox.shrink();
    final wallet = ref.watch(accountProvider).value;
    final account = wallet?.activeAccountUuid;
    final hasUsbCheck =
        kDebugMode &&
        ledgerSupportsUsb(ref.watch(ledgerTargetPlatformProvider)) &&
        ref.watch(rpcEndpointProvider).networkName == 'regtest';
    final receiveButton = TextButton(
      onPressed: account == null || wallet?.activeAccount?.isLedger == true
          ? null
          : () {
              final address = ref
                  .read(receiveAddressServiceProvider)
                  .loadBonsaiReceiveAddress(account);
              showDialog<void>(
                context: context,
                builder: (context) => Consumer(
                  builder: (context, ref, _) {
                    final active =
                        ref.watch(accountProvider).value?.activeAccountUuid ==
                        account;
                    return AlertDialog(
                      title: Text(context.l10n.receiveBonsaiTransparent),
                      content: FutureBuilder<String>(
                        future: address,
                        builder: (context, snapshot) {
                          if (!active) {
                            return Text(context.l10n.receiveAddressLoadFailed);
                          }
                          if (snapshot.hasError) {
                            return Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(context.l10n.receiveAddressLoadFailed),
                                UntranslatedDetailsButton(
                                  details: snapshot.error.toString(),
                                ),
                              ],
                            );
                          }
                          final receiver = snapshot.data;
                          if (receiver == null) {
                            return const Center(
                              widthFactor: 1,
                              heightFactor: 1,
                              child: CircularProgressIndicator(),
                            );
                          }
                          return SingleChildScrollView(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                ReceiveQrSurface(
                                  address: receiver,
                                  size: 200,
                                  paddingX: 12,
                                  paddingY: 12,
                                  type: ReceiveAddressType.transparent,
                                  scanOptimized: true,
                                ),
                                SelectableText(receiver),
                                TextButton(
                                  onPressed: () => Clipboard.setData(
                                    ClipboardData(text: receiver),
                                  ),
                                  child: Text(context.l10n.commonCopyAddress),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: Text(context.l10n.commonClose),
                        ),
                      ],
                    );
                  },
                ),
              );
            },
      child: Text(context.l10n.receiveBonsaiTransparent),
    );
    if (!hasUsbCheck) return receiveButton;
    return Wrap(
      alignment: WrapAlignment.center,
      children: [
        if (wallet?.activeAccount?.isLedger != true) receiveButton,
        TextButton(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (_) => const BonsaiLedgerUsbCheck(),
          ),
          child: Text(context.l10n.bonsaiLedgerUsbCheck),
        ),
      ],
    );
  }
}

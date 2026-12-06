import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/bonsai_regtest.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/untranslated_details.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/receive_address_provider.dart';
import '../../keystone/widgets/keystone_bonsai_keys_dialog.dart';
import 'receive_address_widgets.dart';

class BonsaiReceiveButton extends ConsumerWidget {
  const BonsaiReceiveButton({this.compact = false, super.key});

  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(bonsaiRegtestConfiguredProvider)) {
      return const SizedBox.shrink();
    }
    final wallet = ref.watch(accountProvider).value;
    if (wallet?.activeAccount?.isLedger != false) {
      return const SizedBox.shrink();
    }
    final account = wallet?.activeAccountUuid;
    final keystone = wallet?.activeAccount?.isKeystone == true;
    final VoidCallback? onPressed = account == null
        ? null
        : () async {
            final service = ref.read(receiveAddressServiceProvider);
            Future<String> address;
            try {
              if (keystone &&
                  !await shareKeystoneBonsaiKeys(context, account)) {
                return;
              }
              address = service.loadBonsaiReceiveAddress(account);
            } catch (error) {
              address = Future.error(error);
            }
            if (!context.mounted) return;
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
                              SelectableText(
                                receiver,
                                key: const ValueKey(
                                  'bonsai_receive_address_text',
                                ),
                              ),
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
                        key: const ValueKey('bonsai_receive_close_button'),
                        onPressed: () => Navigator.pop(context),
                        child: Text(context.l10n.commonClose),
                      ),
                    ],
                  );
                },
              ),
            );
          };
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

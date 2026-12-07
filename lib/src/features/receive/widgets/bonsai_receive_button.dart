import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/bonsai_regtest.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/untranslated_details.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/receive_address_provider.dart';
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
    if (wallet?.activeAccount?.isHardware != false) {
      return const SizedBox.shrink();
    }
    final account = wallet?.activeAccountUuid;
    final VoidCallback? onPressed = account == null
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
                    content: FutureBuilder<BonsaiReceiveAddress>(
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
                              if (receiver.reused)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: Row(
                                    key: const ValueKey(
                                      'bonsai_receive_reused_warning',
                                    ),
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Icon(
                                        Icons.warning_amber_rounded,
                                        size: 18,
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.error,
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          context
                                              .l10n
                                              .receiveBonsaiAddressReusedWarning,
                                          style: AppTypography.bodyMedium,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ReceiveQrSurface(
                                address: receiver.address,
                                size: 200,
                                paddingX: 12,
                                paddingY: 12,
                                type: ReceiveAddressType.transparent,
                                scanOptimized: true,
                              ),
                              SelectableText(
                                receiver.address,
                                key: const ValueKey(
                                  'bonsai_receive_address_text',
                                ),
                              ),
                              TextButton(
                                onPressed: () => Clipboard.setData(
                                  ClipboardData(text: receiver.address),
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

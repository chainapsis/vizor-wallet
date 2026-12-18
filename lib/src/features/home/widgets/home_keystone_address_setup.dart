import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/feedback/app_haptics.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/app_security_provider.dart';
import '../../../providers/quantum_safe_discovery_provider.dart';
import '../../../providers/receive_address_provider.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../keystone/widgets/keystone_bonsai_keys_dialog.dart';

/// Mounted only alongside the first-receive action. Share Receive's address
/// lookup and its typed missing-keys result, including while Receive is open.
class HomeKeystoneAddressSetup extends ConsumerWidget {
  const HomeKeystoneAddressSetup({super.key, required this.height});

  final double height;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(accountProvider).value?.activeAccount;
    if (account == null ||
        !account.isKeystone ||
        !ref.watch(quantumSafeReceiveAvailableProvider) ||
        ref.watch(appSecurityProvider.select((s) => s.requiresUnlock))) {
      return const SizedBox.shrink();
    }
    final network = ref.watch(rpcEndpointProvider.select((s) => s.networkName));
    return _SetupButton(
      key: ValueKey((account.uuid, network)),
      accountUuid: account.uuid,
      height: height,
    );
  }
}

class _SetupButton extends ConsumerStatefulWidget {
  const _SetupButton({
    required super.key,
    required this.accountUuid,
    required this.height,
  });

  final String accountUuid;
  final double height;

  @override
  ConsumerState<_SetupButton> createState() => _SetupButtonState();
}

class _SetupButtonState extends ConsumerState<_SetupButton> {
  bool _sharing = false;
  bool _confirming = false;

  Future<void> _request() async {
    if (_sharing || _confirming) return;
    unawaited(AppHaptics.action());
    setState(() => _sharing = true);
    try {
      final shared = await shareKeystoneBonsaiKeys(context, widget.accountUuid);
      if (!mounted || !shared) return;
      // Sharing invalidates the address. Only confirm once the new lookup
      // succeeds, even if the device no longer needed a QR exchange.
      _confirming = true;
      _checkAddress(ref.read(bonsaiReceiveAddressProvider(widget.accountUuid)));
    } catch (_) {
      if (mounted) _failed(context.l10n.keystoneBonsaiKeysFailed);
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  void _failed(String message) {
    showAppToast(
      context,
      message,
      iconName: AppIcons.warningCircle,
      tone: AppToastTone.destructive,
    );
  }

  void _checkAddress(AsyncValue<String> address) {
    if (!_confirming || address.isLoading) return;
    _confirming = false;
    if (address.value?.isNotEmpty == true) {
      showAppToast(context, context.l10n.homeKeystoneAddressReady);
    } else {
      _failed(context.l10n.receiveAddressLoadFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = bonsaiReceiveAddressProvider(widget.accountUuid);
    ref.listen(provider, (_, next) => _checkAddress(next));
    final address = ref.watch(provider);
    final busy = _sharing || _confirming;
    if (!busy && address.error is! KeystoneBonsaiKeysNeeded) {
      return const SizedBox.shrink();
    }
    final tint = context.colors.text.homeCard;
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    return Padding(
      padding: const EdgeInsets.only(
        top: mobile ? AppSpacing.s : AppSpacing.xs,
      ),
      child: SizedBox(
        width: double.infinity,
        child: AppButton(
          key: const ValueKey('home_keystone_address_setup'),
          variant: AppButtonVariant.secondary,
          enabledBackgroundColor: tint.withValues(alpha: 0.08),
          hoverBackgroundColor: tint.withValues(alpha: 0.12),
          pressedBackgroundColor: tint.withValues(alpha: 0.16),
          expand: true,
          constrainContent: true,
          growWithContent: true,
          height: widget.height,
          contentPadding: const EdgeInsets.all(AppSpacing.xs),
          leading: AppIcon(
            busy ? AppIcons.loader : AppIcons.keystoneScan,
            size: 16,
          ),
          onPressed: busy ? null : _request,
          child: Text(
            context.l10n.homeKeystoneAddressSetup,
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }
}

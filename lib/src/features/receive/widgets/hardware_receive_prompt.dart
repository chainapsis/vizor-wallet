import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/untranslated_details.dart';
import '../../../core/widgets/vault_app_icon.dart';
import '../../../providers/account_models.dart';
import '../../../providers/quantum_safe_discovery_provider.dart';
import '../../../providers/receive_address_provider.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../keystone/widgets/keystone_bonsai_keys_dialog.dart';
import '../../ledger/ledger_error_codes.dart';
import '../../ledger/services/ledger_failure_guidance.dart';
import '../../ledger/widgets/ledger_device_app_prompt.dart';
import '../../quantum_safe/private_retrieval.dart';
import 'receive_key_help.dart';

/// The transparent page can already be visible while Shielded is selected.
/// Resolve its content independently of which page owns the actions.
class HardwareReceivePrompt {
  HardwareReceivePrompt._(
    this.signer,
    this.accountUuid,
    this.error,
    this.retry,
  );

  final HardwareSignerKind signer;
  final String accountUuid;
  final Object error;
  final VoidCallback? retry;

  static HardwareReceivePrompt? resolve(
    WidgetRef ref,
    AccountInfo? account,
    AsyncValue<String>? address,
  ) {
    if (account == null || !account.isHardware || address == null) return null;
    if (account.isLedger && address.isLoading && !address.hasValue) {
      final prompt = ref
          .read(bonsaiReceiveAddressProvider(account.uuid).notifier)
          .preparationPrompt;
      if (prompt != null) {
        return HardwareReceivePrompt._(
          HardwareSignerKind.ledger,
          account.uuid,
          prompt,
          null,
        );
      }
    }
    final error = address.error;
    // A private query server isn't a device problem; the screen explains it.
    if (error == null || privateDiscoveryFailure(error) != null) return null;
    return HardwareReceivePrompt._(
      account.hardwareSignerKind!,
      account.uuid,
      error,
      () => ref
          .read(bonsaiReceiveAddressProvider(account.uuid).notifier)
          .retryAddress(),
    );
  }

  bool get needsVaultKey =>
      signer == HardwareSignerKind.vault &&
      error is VaultQuantumSafeKeyRequired;
  bool get _ledger => signer == HardwareSignerKind.ledger;
  bool get syncing => error is HardwareAddressSyncPending;
  bool get _busy => _ledger && (retry == null || syncing);
  bool get _setup => _ledger
      ? syncing || error is HardwareAddressPreparationRequired
      : error is KeystoneBonsaiKeysNeeded;

  String title(AppLocalizations l) => syncing
      ? l.receiveSyncingAddress
      : needsVaultKey
      ? l.receiveVaultKeyTitle
      : _setup
      ? l.keystoneBonsaiAddressTitle
      : l.receiveHardwareErrorTitle;

  String message(AppLocalizations l, WidgetRef ref) {
    if (syncing) return '';
    if (needsVaultKey) return l.receiveVaultKeyBody;
    if (_setup) {
      return _ledger ? l.receivePrepareLedgerBody : l.keystoneBonsaiAddressBody;
    }
    if (!_ledger) return l.receiveHardwareRetryHint;
    // A newer build can still lack the standalone Bonsai request.
    if (ledgerStatusWord(error) case 0x6d00 || 0x6b00) {
      return l.ledgerBonsaiUpdateRequired;
    }
    if (classifyLedgerError(error) == LedgerFailureKind.userRejected) {
      return l.ledgerMobileRequestRejected;
    }
    final guidance = ledgerFailureGuidance(
      l,
      error,
      requestKind: LedgerRequestKind.viewingKey,
    );
    if (guidance != null) return guidance.message;
    final network = ref.watch(rpcEndpointProvider.select((s) => s.networkName));
    return ledgerUsbErrorMessage(
          l,
          error,
          appInstruction: ledgerZcashAppOpenErrorInstruction(l, network),
        ) ??
        l.receiveHardwareRetryHint;
  }

  Widget placeholder(BuildContext context) {
    final color = context.colors.text.accent;
    return CustomPaint(
      key: const ValueKey('receive_hardware_placeholder'),
      painter: _PlaceholderGrid(color, dots: _ledger),
      child: Center(
        child: needsVaultKey
            ? const VaultAppIcon(size: 52)
            : AppIcon(
                _setup ? signer.icon : AppIcons.warningCircle,
                size: _setup ? 52 : 44,
                color: color,
              ),
      ),
    );
  }

  static const _mobile = kAppFormFactor == AppFormFactor.mobile;
  static const _height = _mobile ? 44.0 : 36.0;

  Widget primary(BuildContext context) {
    if (_setup && !_ledger) {
      return KeystoneKeyRequestButton.receive(accountUuid: accountUuid);
    }
    return AppButton(
      key: ValueKey(
        _setup
            ? 'receive_prepare_ledger_address'
            : _ledger
            ? 'receive_quantum_safe_ledger_retry'
            : 'receive_quantum_safe_keystone_retry',
      ),
      size: _mobile ? AppButtonSize.large : AppButtonSize.mediumLarge,
      height: _height,
      iconGap: _mobile ? null : 0,
      contentPadding: _mobile
          ? const EdgeInsets.symmetric(horizontal: AppSpacing.xs)
          // Padding stands in for the 1.5px border a disabled button drops and
          // for the 16px loader, so the button keeps its width throughout.
          : _busy
          ? const EdgeInsets.symmetric(horizontal: AppSpacing.s + 1.5)
          : _setup
          ? const EdgeInsets.symmetric(horizontal: AppSpacing.s + 8)
          : null,
      constrainContent: true,
      growWithContent: true,
      leading: _busy
          ? const AppIcon(AppIcons.loader, size: 16)
          : _setup
          ? null
          : const AppIcon(AppIcons.renew, size: 16),
      onPressed: _busy ? null : retry,
      child: Text(
        _setup ? context.l10n.receivePrepareAddress : context.l10n.commonRetry,
        textAlign: TextAlign.center,
      ),
    );
  }

  Widget secondary(
    BuildContext context,
    ValueChanged<HardwareSignerKind> onHelp,
  ) {
    final l = context.l10n;
    return AppButton(
      key: ValueKey(
        _setup ? 'receive_key_help' : 'untranslated_details_button',
      ),
      variant: AppButtonVariant.secondary,
      height: _height,
      minWidth: _height,
      contentPadding: EdgeInsets.zero,
      onPressed: _setup
          ? () => onHelp(signer)
          : () => showUntranslatedDetails(context, _details()),
      child: _setup
          ? AppIcon(AppIcons.help, size: 20, semanticLabel: signer.title(l))
          : RotatedBox(
              quarterTurns: 1,
              child: AppIcon(
                AppIcons.options,
                size: 20,
                semanticLabel: l.commonShowDetails,
              ),
            ),
    );
  }

  String _details() {
    if (!_ledger) return error.toString();
    // Keep raw transport and device data out of the copyable diagnostics.
    final status = ledgerStatusWord(error);
    if (status != null) return '0x${status.toRadixString(16).padLeft(4, '0')}';
    final kind = classifyLedgerError(error);
    return kind == LedgerFailureKind.other
        ? error.runtimeType.toString()
        : kind.name;
  }
}

/// A faint, regular texture with a clear center, never an encoded address.
class _PlaceholderGrid extends CustomPainter {
  const _PlaceholderGrid(this.color, {required this.dots});
  final Color color;
  final bool dots;

  @override
  void paint(Canvas canvas, Size size) {
    const count = 25;
    final step = size.width / count;
    final center = size.center(Offset.zero);
    final random = math.Random(15);
    final paint = Paint();
    for (var i = 0; i < count; i++) {
      for (var j = 0; j < count; j++) {
        final point = Offset((i + .5) * step, (j + .5) * step);
        final radius = (point - center).distance / size.width;
        final fade = ((radius - .17) / .39).clamp(0.0, 1.0);
        paint.color = color.withValues(
          alpha: fade * (.06 + random.nextDouble() * .21),
        );
        if (dots) {
          canvas.drawCircle(point, step * .145, paint);
        } else {
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromCenter(
                center: point,
                width: step * .30,
                height: step * .30,
              ),
              const Radius.circular(.65),
            ),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_PlaceholderGrid old) =>
      old.color != color || old.dots != dots;
}

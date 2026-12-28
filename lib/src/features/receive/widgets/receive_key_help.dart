import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/inline_spans.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_modal_card.dart';
import '../../../providers/account_models.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../ledger/ledger_capability.dart';
import '../../ledger/widgets/ledger_device_app_prompt.dart';

extension ReceiveKeyHelp on HardwareSignerKind {
  String title(AppLocalizations l) => l.receiveHardwareHelpTitle(switch (this) {
    HardwareSignerKind.ledger => 'Ledger', // l10n-ignore: product name
    HardwareSignerKind.vault => 'Vizor Vault', // l10n-ignore: product name
    _ => 'Keystone', // l10n-ignore: product name
  });

  String get icon => switch (this) {
    HardwareSignerKind.ledger => AppIcons.ledger,
    HardwareSignerKind.vault => AppIcons.vizorVault,
    _ => AppIcons.keystone,
  };
}

/// Only the Vault guide's Open camera action returns true.
Future<bool?> showMobileReceiveKeyHelp(
  BuildContext context,
  HardwareSignerKind signer,
) => showAppMobileSheet<bool>(
  context: context,
  builder: (sheet) =>
      ReceiveKeyGuide(signer: signer, onClose: () => Navigator.of(sheet).pop()),
);

/// Instructions only. Device access is always started from Receive.
class ReceiveKeyGuide extends ConsumerWidget {
  const ReceiveKeyGuide({
    super.key,
    required this.signer,
    required this.onClose,
  });

  final HardwareSignerKind signer;
  final VoidCallback onClose;

  static const _mobile = kAppFormFactor == AppFormFactor.mobile;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    final colors = context.colors;
    final title = signer.title(l);
    final icon = AppIcon(signer.icon, size: 24, color: colors.text.accent);
    final vault = signer == HardwareSignerKind.vault;
    final steps = switch (signer) {
      HardwareSignerKind.vault => _vaultSteps(l),
      HardwareSignerKind.ledger => _ledgerSteps(
        l,
        ledgerSupportsBluetooth(ref.watch(ledgerTargetPlatformProvider)),
        ledgerZcashAppName(
          ref.watch(rpcEndpointProvider.select((s) => s.networkName)),
        ),
      ),
      _ => _keystoneSteps(l),
    };
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, step) in steps.indexed)
          _GuideStep(
            number: index + 1,
            step: step,
            last: index == steps.length - 1,
          ),
        const SizedBox(height: AppSpacing.md),
        AppButton(
          key: vault
              ? const ValueKey('vault_open_camera')
              : const ValueKey('receive_key_help_done'),
          expand: true,
          height: _mobile ? 48 : kAppModalButtonHeight,
          size: _mobile ? AppButtonSize.large : AppButtonSize.mediumLarge,
          onPressed: vault ? () => Navigator.of(context).pop(true) : onClose,
          child: Text(
            vault ? l.receiveVaultOpenCamera : l.receiveHardwareHelpDone,
          ),
        ),
      ],
    );
    if (_mobile) {
      return MobileModalScaffold(
        leading: icon,
        title: title,
        titleMaxLines: 3,
        bodyGap: AppSpacing.md,
        onClose: onClose,
        child: body,
      );
    }
    return AppModalCard(
      width: 408,
      padding: const EdgeInsets.fromLTRB(24, 20, 20, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              icon,
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: AppTypography.bodyLarge.copyWith(
                    color: colors.text.accent,
                    fontWeight: FontWeight.w600,
                    fontSize: 20,
                    letterSpacing: -.4,
                    height: 1.3,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              AppButton(
                variant: AppButtonVariant.secondary,
                height: 32,
                minWidth: 32,
                contentPadding: EdgeInsets.zero,
                onPressed: onClose,
                child: AppIcon(
                  AppIcons.cross,
                  size: 16,
                  semanticLabel: l.commonClose,
                ),
              ),
            ],
          ),
          const SizedBox(height: 22),
          Flexible(
            child: Padding(
              padding: const EdgeInsets.only(right: AppSpacing.xxs),
              child: SingleChildScrollView(child: body),
            ),
          ),
        ],
      ),
    );
  }

  List<_Step> _vaultSteps(AppLocalizations l) {
    final connect = l.zecReceiveVaultConnect;
    final keys = l.zecReceiveVaultKeys;
    final showQr = l.zecReceiveVaultShowQr;
    final scan = l.receiveVaultOpenCamera;
    return [
      _Step(
        l.receiveVaultShowQr,
        l.zecReceiveVaultShowQrMobile(connect, keys, showQr),
        [connect, keys, showQr],
      ),
      _Step(l.receiveVaultScanWithVizor, l.zecReceiveVaultScanMobile(scan), [
        scan,
      ]),
    ];
  }

  List<_Step> _keystoneSteps(AppLocalizations l) {
    final share = l.keystoneBonsaiShare;
    final scan = _mobile ? l.commonNextStep : l.keystoneBonsaiOpenCamera;
    return [
      _Step(
        l.receiveHardwareStart,
        _mobile
            ? l.receiveHardwareStartMobile(share)
            : l.receiveHardwareStartDesktop(share),
        [share],
      ),
      _Step(l.receiveHardwareScanRequest, l.receiveHardwareScanRequestBody),
      _Step(
        l.receiveHardwareScanReply,
        _mobile
            ? l.receiveHardwareScanReplyMobile(scan)
            : l.receiveHardwareScanReplyDesktop(scan),
        [scan],
      ),
    ];
  }

  List<_Step> _ledgerSteps(AppLocalizations l, bool bluetooth, String app) {
    final prepare = l.receivePrepareAddress;
    return [
      if (_mobile)
        _Step(l.receiveHardwareBluetooth, l.receiveHardwareBluetoothBody)
      else if (bluetooth)
        _Step(l.receiveHardwareConnect, l.receiveHardwareConnectBody)
      else
        _Step(l.receiveHardwareUsb, l.receiveHardwareUsbBody),
      _Step(
        l.receiveHardwarePrepare,
        _mobile
            ? l.receiveHardwarePrepareMobile(app, prepare)
            : bluetooth
            ? l.receiveHardwarePrepareMac(app, prepare)
            : l.receiveHardwarePrepareDesktop(app, prepare),
        [app, prepare],
      ),
      _Step(
        l.receiveHardwareApprove,
        _mobile || bluetooth
            ? l.receiveHardwareApproveBluetooth
            : l.receiveHardwareApproveDesktop,
      ),
    ];
  }
}

class _Step {
  const _Step(this.title, this.body, [this.highlight = const []]);
  final String title, body;
  final List<String> highlight;
}

class _GuideStep extends StatelessWidget {
  const _GuideStep({
    required this.number,
    required this.step,
    required this.last,
  });
  final int number;
  final _Step step;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    return Stack(
      children: [
        if (!last)
          Positioned(
            left: 12,
            top: 31,
            bottom: 6,
            child: ColoredBox(
              color: c.border.subtle,
              child: const SizedBox(width: 1),
            ),
          ),
        Padding(
          padding: EdgeInsets.only(
            bottom: last
                ? 0
                : mobile
                ? 20
                : 18,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 25,
                height: 25,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: c.text.accent.withValues(alpha: .10),
                  border: Border.all(color: c.border.subtle),
                ),
                child: FittedBox(
                  child: Text(
                    '$number',
                    style: AppTypography.labelMedium.copyWith(
                      color: c.text.accent,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.s),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      step.title,
                      style: AppTypography.bodyLarge.copyWith(
                        fontSize: 16,
                        height: 25 / 16,
                        color: c.text.accent,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xxs),
                    Text.rich(
                      TextSpan(
                        children: emphasisSpans(
                          step.body,
                          step.highlight,
                          TextStyle(
                            color: c.text.accent,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      style: AppTypography.bodyMedium.copyWith(
                        color: c.text.secondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

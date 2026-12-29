import 'package:flutter/material.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_modal_card.dart';
import '../../../core/widgets/app_profile_picture.dart';
import '../../../core/profile_pictures.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/widgets/vault_app_icon.dart';
import '../../../providers/account_models.dart';
import 'receive_key_help.dart';

class QuantumSafeVaultKey extends StatelessWidget {
  const QuantumSafeVaultKey({
    required this.accountName,
    required this.pictureId,
    required this.onScan,
    super.key,
  });

  final String accountName;
  final String? pictureId;
  final VoidCallback onScan;

  @override
  Widget build(BuildContext context) {
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    return Semantics(
      hint: context.l10n.receiveVaultKeyScan,
      child: AppButton(
        key: const ValueKey('receive_quantum_safe_vault_key_scan'),
        size: mobile ? AppButtonSize.large : AppButtonSize.mediumLarge,
        height: mobile ? 44 : 36,
        iconGap: mobile ? null : 0,
        contentPadding: mobile
            ? const EdgeInsets.symmetric(horizontal: 8)
            : null,
        constrainContent: true,
        growWithContent: true,
        leading: const AppIcon(AppIcons.qr, size: 16),
        onPressed: () async {
          final open = mobile
              ? await showMobileReceiveKeyHelp(
                  context,
                  HardwareSignerKind.vault,
                )
              : await showDialog<bool>(
                  context: context,
                  builder: (context) => _VaultKeyInstructions(
                    accountName: accountName,
                    pictureId: pictureId,
                  ),
                );
          if (!context.mounted || open != true) return;
          onScan();
        },
        child: Text(
          context.l10n.receiveVaultShareKeys,
          textAlign: TextAlign.center,
        ),
      ),
    );
  }
}

class _VaultKeyInstructions extends StatelessWidget {
  const _VaultKeyInstructions({
    required this.accountName,
    required this.pictureId,
  });
  final String accountName;
  final String? pictureId;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final colors = context.colors;
    final header = Row(
      children: [
        Expanded(
          child: Text(
            l.receiveVaultRequestTitle,
            style: AppTypography.headlineSmall.copyWith(
              fontSize: 24,
              fontWeight: FontWeight.w500,
              height: 1.15,
              color: colors.text.accent,
            ),
          ),
        ),
        const SizedBox(width: 16),
        Flexible(
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              AppProfilePicture(
                profilePictureId: pictureId ?? kDefaultProfilePictureId,
                size: AppProfilePictureSize.medium,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  accountName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.labelLarge.copyWith(
                    color: colors.text.accent,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
    // Vault exports an account QR directly. There is no outbound request QR.
    final signer = Container(
      width: 246,
      height: 246,
      decoration: BoxDecoration(
        color: colors.background.ground,
        borderRadius: BorderRadius.circular(16),
      ),
      child: const Center(child: VaultAppIcon(size: 96)),
    );
    final instructions = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Step(
          number: 1,
          title: l.receiveVaultShowQr,
          body: l.receiveVaultInstructions,
        ),
        const SizedBox(height: 22),
        _Step(
          number: 2,
          title: l.receiveVaultScanWithVizor,
          body: l.vaultScanTheAccountQROnVizorVault,
        ),
        const SizedBox(height: 24),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 12,
          runSpacing: 8,
          children: [
            IntrinsicWidth(
              child: AppButton(
                variant: AppButtonVariant.ghost,
                constrainContent: true,
                growWithContent: true,
                onPressed: () => Navigator.pop(context, false),
                child: Text(l.commonCancel),
              ),
            ),
            IntrinsicWidth(
              child: AppButton(
                key: const ValueKey('vault_open_camera'),
                leading: const AppIcon(AppIcons.camera, size: 17),
                onPressed: () => Navigator.pop(context, true),
                constrainContent: true,
                growWithContent: true,
                child: Text(l.receiveVaultOpenCamera),
              ),
            ),
          ],
        ),
      ],
    );
    return Material(
      type: MaterialType.transparency,
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: AppModalCard(
              width: 650,
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  header,
                  const SizedBox(height: 24),
                  LayoutBuilder(
                    builder: (_, box) {
                      if (box.maxWidth < 540) {
                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            signer,
                            const SizedBox(height: 24),
                            instructions,
                          ],
                        );
                      }
                      return Row(
                        children: [
                          signer,
                          const SizedBox(width: 30),
                          Expanded(child: instructions),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Step extends StatelessWidget {
  const _Step({required this.number, required this.title, required this.body});
  final int number;
  final String title, body;
  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (number == 1)
          Positioned(
            top: 30,
            bottom: -16,
            left: 11.5,
            child: Container(width: 1, color: c.border.subtle),
          ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 24,
              height: 24,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: c.text.accent.withValues(alpha: .10),
                border: Border.all(color: c.border.subtle),
              ),
              child: Text(
                '$number',
                style: AppTypography.labelMedium.copyWith(color: c.text.accent),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: AppTypography.bodyLarge.copyWith(
                      fontWeight: FontWeight.w600,
                      color: c.text.accent,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    body,
                    style: AppTypography.bodyMedium.copyWith(
                      color: c.text.secondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

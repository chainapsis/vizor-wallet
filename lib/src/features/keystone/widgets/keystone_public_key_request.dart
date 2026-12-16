import 'package:flutter/material.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_modal_card.dart';
import '../../../core/widgets/app_profile_picture.dart';
import '../../../core/widgets/untranslated_details.dart';
import '../../../providers/account_models.dart';
import 'keystone_pczt_qr_stage.dart';
import 'keystone_scan_help.dart';

/// Desktop request. Keystone reads the request before Vizor scans the reply.
class KeystonePublicKeyRequest extends StatelessWidget {
  const KeystonePublicKeyRequest({
    super.key,
    required this.account,
    required this.urParts,
    required this.working,
    required this.error,
    required this.onCancel,
    required this.onScan,
  });

  final AccountInfo? account;
  final List<String> urParts;
  final bool working;
  final String? error;
  final VoidCallback onCancel, onScan;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final colors = context.colors;
    final header = Row(
      children: [
        Expanded(
          child: Text(
            l.keystoneBonsaiRequestTitle,
            style: AppTypography.headlineSmall.copyWith(
              fontSize: 24,
              fontWeight: FontWeight.w500,
              height: 1.15,
              color: colors.text.accent,
            ),
          ),
        ),
        if (account case final owner?) ...[
          const SizedBox(width: 16),
          Flexible(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                AppProfilePicture(
                  profilePictureId: owner.profilePictureId,
                  size: AppProfilePictureSize.medium,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    owner.name,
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
      ],
    );
    final qr = Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: working ? null : Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: KeystonePcztQrStage(
        phase: working
            ? KeystonePcztQrStagePhase.working
            : KeystonePcztQrStagePhase.ready,
        urParts: urParts,
        size: 230,
        error: null,
      ),
    );
    final instructions = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Step(
          number: 1,
          title: l.commonScanWithKeystone,
          body: l.keystoneBonsaiScanRequest,
        ),
        const SizedBox(height: 22),
        _Step(
          number: 2,
          title: l.keystoneBonsaiScanWithVizor,
          body: l.keystoneBonsaiScanResponse,
        ),
        if (error case final details?) ...[
          const SizedBox(height: 12),
          Text(
            l.keystoneBonsaiKeysFailed,
            style: AppTypography.bodyMedium.copyWith(
              color: colors.text.destructive,
            ),
          ),
          UntranslatedDetailsButton(details: details),
        ],
        if (!working) ...[
          const SizedBox(height: AppSpacing.s),
          KeystoneScanHelp(visible: true, urParts: urParts),
        ],
        const SizedBox(height: 24),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 12,
          runSpacing: 8,
          children: [
            AppButton(
              variant: AppButtonVariant.ghost,
              onPressed: onCancel,
              child: Text(l.commonCancel),
            ),
            IntrinsicWidth(
              child: AppButton(
                key: const ValueKey('keystone_bonsai_keys_scan'),
                leading: const AppIcon(AppIcons.camera, size: 17),
                onPressed: working ? null : onScan,
                constrainContent: true,
                growWithContent: true,
                child: Text(l.keystoneBonsaiOpenCamera),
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
                            qr,
                            const SizedBox(height: 24),
                            instructions,
                          ],
                        );
                      }
                      return Row(
                        children: [
                          qr,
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

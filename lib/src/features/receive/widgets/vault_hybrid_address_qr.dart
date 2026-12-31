import 'package:flutter/widgets.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_modal_card.dart';
import '../../airgapped_signing/services/airgapped_qr_encoder.dart';
import '../../keystone/widgets/keystone_pczt_qr_stage.dart';

/// Vault's verify-address scanner expects the exact lowercase UA. A single
/// byte-mode symbol at level L fits the 2,625 testnet bytes without a URI or framing.
class VaultHybridAddressQr extends StatelessWidget {
  const VaultHybridAddressQr({
    required this.address,
    required this.onClose,
    super.key,
  });

  final String address;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final title = context.l10n.vaultScanWithVizorVault;
    final qr = AspectRatio(
      aspectRatio: 1,
      child: KeystonePcztQrStage(
        phase: KeystonePcztQrStagePhase.ready,
        liveImage: encodeAirgappedQrImage(
          address,
          errorCorrectLevel: QrErrorCorrectLevel.L,
        ),
        error: null,
      ),
    );
    if (kAppFormFactor == AppFormFactor.mobile) {
      return MobileModalScaffold(title: title, onClose: onClose, child: qr);
    }
    return AppModalCard(
      width: 408,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: AppSpacing.sm,
        children: [
          Text(
            title,
            style: AppTypography.bodyLarge.copyWith(
              color: context.colors.text.accent,
              fontWeight: FontWeight.w600,
            ),
          ),
          Flexible(child: qr),
          AppButton(
            variant: AppButtonVariant.secondary,
            expand: true,
            onPressed: onClose,
            child: Text(context.l10n.commonClose),
          ),
        ],
      ),
    );
  }
}

// Deterministic screen captures. Only transport/proof results are synthetic;
// the QR, modal, mobile request shell and shield painter are production widgets.
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../src/core/l10n/l10n.dart';
import '../src/core/layout/app_desktop_shell.dart';
import '../src/core/layout/app_main_sidebar.dart';
import '../src/core/layout/mobile/mobile_page_viewport.dart';
import '../src/core/widgets/app_pane_modal_overlay.dart';
import '../src/features/keystone/widgets/keystone_pczt_qr_stage.dart';
import '../src/features/keystone/widgets/keystone_public_key_request.dart';
import '../src/features/keystone/widgets/keystone_signing_modal.dart';
import '../src/features/keystone/widgets/mobile_keystone_pczt_signing_flow.dart';
import '../src/features/home/widgets/mobile/shield/mobile_shield_scene.dart';
import '../src/features/home/widgets/mobile/shield/keystone_shield_morph.dart';
import '../src/features/home/widgets/mobile/shield/keystone_shield_footer.dart';
import '../src/features/migration/widgets/mobile/mobile_ironwood_keystone_signing_view.dart';
import '../src/providers/account_models.dart';
import '../widgetbook/keystone_use_cases.dart';
import '../widgetbook/send_review_status_use_cases.dart';
import '../widgetbook/screen_use_cases.dart';
import '../widgetbook/swap_use_cases.dart';
import '../widgetbook/payment_link_use_cases.dart';

enum KeystoneCaptureFlow { send, texOne, texTwo, shield, swap, gift }

Widget buildCaptureDesktopKeystoneSend(BuildContext c) =>
    _desktop(c, KeystoneCaptureFlow.send);
Widget buildCaptureDesktopKeystoneTexOne(BuildContext c) =>
    _desktop(c, KeystoneCaptureFlow.texOne);
Widget buildCaptureDesktopKeystoneTexTwo(BuildContext c) =>
    _desktop(c, KeystoneCaptureFlow.texTwo);
Widget buildCaptureDesktopKeystoneShield(BuildContext c) =>
    _desktop(c, KeystoneCaptureFlow.shield);
Widget buildCaptureDesktopKeystoneSwap(BuildContext c) =>
    _desktop(c, KeystoneCaptureFlow.swap);
Widget buildCaptureDesktopKeystoneGift(BuildContext c) =>
    _desktop(c, KeystoneCaptureFlow.gift);
Widget buildCaptureMobileKeystoneSend(BuildContext c) =>
    _mobile(c, KeystoneCaptureFlow.send);
Widget buildCaptureMobileKeystoneTexOne(BuildContext c) =>
    _mobile(c, KeystoneCaptureFlow.texOne);
Widget buildCaptureMobileKeystoneTexTwo(BuildContext c) =>
    _mobile(c, KeystoneCaptureFlow.texTwo);
Widget buildCaptureMobileKeystoneSwap(BuildContext c) =>
    _mobile(c, KeystoneCaptureFlow.swap);
Widget buildCaptureMobileKeystoneGift(BuildContext c) =>
    _mobile(c, KeystoneCaptureFlow.gift);

List<String> _parts(KeystoneCaptureFlow flow) => [
  for (final p in keystonePreviewUrParts())
    flow == KeystoneCaptureFlow.texOne ||
            flow == KeystoneCaptureFlow.texTwo ||
            flow == KeystoneCaptureFlow.shield
        ? p
        : p.replaceFirst('ZCASH-PCZT', 'ZCASH-SIGN-BATCH'),
];

Widget _desktop(BuildContext context, KeystoneCaptureFlow flow) {
  final l = context.l10n;
  final texRound = flow == KeystoneCaptureFlow.texOne ? 1 : 2;
  final tex =
      flow == KeystoneCaptureFlow.texOne || flow == KeystoneCaptureFlow.texTwo;
  final modal = KeystoneSigningModal(
    phase: KeystoneSigningModalPhase.ready,
    urParts: _parts(flow),
    error: null,
    title: switch (flow) {
      KeystoneCaptureFlow.shield => l.homeShieldSignTitle,
      KeystoneCaptureFlow.swap => l.swapKeystoneSignTitle,
      KeystoneCaptureFlow.gift => l.paymentLinkKeystoneSignTitle,
      _ => l.commonConfirmWithKeystone,
    },
    subtitle: switch (flow) {
      KeystoneCaptureFlow.shield => l.homeShieldScanToSign,
      KeystoneCaptureFlow.swap ||
      KeystoneCaptureFlow.gift => l.commonScanToSign,
      _ =>
        tex
            ? l.sendKeystoneTransactionOfTwo(texRound)
            : l.commonScanWithYourKeystone,
    },
    instruction: flow == KeystoneCaptureFlow.shield
        ? l.homeShieldAfterScan
        : l.commonKeystoneAfterScan,
    primaryLabel: flow == KeystoneCaptureFlow.shield
        ? l.homeShieldGetSignature
        : l.commonGetSignature,
    onPrimary: _noop,
    secondaryLabel: l.commonCancel,
    onSecondary: _noop,
  );
  final background = switch (flow) {
    KeystoneCaptureFlow.shield => buildDesktopHomeFiveActivitiesUseCase(
      context,
    ),
    KeystoneCaptureFlow.swap => buildSwapDepositHardwareZecUseCase(context),
    KeystoneCaptureFlow.gift => buildPaymentLinkReviewUseCase(context),
    _ => buildKeystoneSigningCaptureScope(
      child: const _SendCaptureBackground(),
    ),
  };
  return Stack(
    fit: StackFit.expand,
    children: [
      background,
      Positioned(
        left: appDesktopPaneLeftInset(kAppDesktopSidebarWidth),
        right: kAppDesktopShellMargin,
        top: kAppDesktopShellMargin,
        bottom: kAppDesktopShellMargin,
        child: Stack(
          children: [AppPaneModalOverlay(onDismiss: _noop, child: modal)],
        ),
      ),
    ],
  );
}

class _SendCaptureBackground extends StatefulWidget {
  const _SendCaptureBackground();
  @override
  State<_SendCaptureBackground> createState() => _SendCaptureBackgroundState();
}

class _SendCaptureBackgroundState extends State<_SendCaptureBackground> {
  late final router = GoRouter(
    initialLocation: '/send',
    routes: [
      GoRoute(
        path: '/send',
        builder: (context, _) => AppDesktopShell(
          sidebar: const AppMainSidebar(),
          pane: AppDesktopPane(
            padding: EdgeInsets.zero,
            child: buildSendReviewAddressUseCase(context),
          ),
        ),
      ),
    ],
  );
  @override
  void dispose() {
    router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Router(
    routerDelegate: router.routerDelegate,
    routeInformationParser: router.routeInformationParser,
    routeInformationProvider: router.routeInformationProvider,
  );
}

Widget _mobile(BuildContext context, KeystoneCaptureFlow flow) {
  final l = context.l10n;
  final tex =
      flow == KeystoneCaptureFlow.texOne || flow == KeystoneCaptureFlow.texTwo;
  final round = flow == KeystoneCaptureFlow.texOne ? 1 : 2;
  return ProviderScope(
    child: MobilePageViewport(
      child: MobileKeystonePcztSigningFlow(
        title: switch (flow) {
          KeystoneCaptureFlow.swap => l.swapSignZecDeposit,
          KeystoneCaptureFlow.gift => l.paymentLinkConfirmGiftCardTitle,
          _ =>
            tex
                ? l.sendKeystoneTransactionOfTwo(round)
                : l.commonConfirmWithKeystone,
        },
        description: tex
            ? l.sendKeystoneTexTwoApprovals(round)
            : l.commonKeystoneScanTransaction,
        keyPrefix: 'capture_${flow.name}',
        expectedSignedUrType: tex ? 'zcash-pczt' : 'zcash-batch-sig-result',
        scanCaption: switch (flow) {
          KeystoneCaptureFlow.swap => l.swapKeystoneScanCaption,
          KeystoneCaptureFlow.gift => l.paymentLinkKeystoneScanCaption,
          _ => l.sendKeystoneScanToFinish,
        },
        preparePczt: (_, _) async => MobileKeystonePcztSigningPayload(
          urParts: _parts(flow),
          pcztWithProofs: Future.value(const [1]),
        ),
        onSigned: (_, _, _, _) async {},
        friendlyError: (_) => l.commonKeystoneSigningCouldNotBePrepared,
        onCancel: _noop,
      ),
    ),
  );
}

/// The desktop Quantum-Safe key request over Home, as
/// `shareKeystoneBonsaiKeys` shows it in a dialog.
Widget buildCaptureDesktopKeystoneKeyRequest(BuildContext context) => Stack(
  fit: StackFit.expand,
  children: [
    buildDesktopHomeFiveActivitiesUseCase(context),
    const ColoredBox(color: Color(0x8A000000)),
    KeystonePublicKeyRequest(
      account: const AccountInfo(
        uuid: 'capture',
        name: 'Keystone',
        order: 0,
        isHardware: true,
      ),
      urParts: keystonePreviewUrParts(),
      working: false,
      error: null,
      onCancel: _noop,
      onScan: _noop,
    ),
  ],
);

/// The mobile Quantum-Safe key request, built as `KeystoneBonsaiKeysDialog`
/// builds it.
Widget buildCaptureMobileKeystoneKeyRequest(BuildContext context) {
  final l = context.l10n;
  return ProviderScope(
    child: MobilePageViewport(
      child: MobileKeystonePcztSigningFlow(
        title: l.keystoneBonsaiKeysTitle,
        description: l.keystoneBonsaiKeysBody,
        scanCaption: l.keystoneBonsaiKeysScan,
        failedTitle: l.keystoneBonsaiKeysFailed,
        keyPrefix: 'capture_key_request',
        preparePczt: (_, _) async => MobileKeystonePcztSigningPayload(
          urParts: keystonePreviewUrParts(),
          pcztWithProofs: Future.value(const []),
        ),
        onSigned: (_, _, _, _) async {},
        friendlyError: (_) => l.keystoneBonsaiKeysFailed,
        onCancel: _noop,
      ),
    ),
  );
}

Widget buildCaptureMobileKeystoneShield(BuildContext context) =>
    MobilePageViewport(
      child: MobileShieldScene(
        phase: MobileShieldPhase.hardware,
        amount: '14.12',
        resultAmount: '14.1199',
        title: context.l10n.homeShieldApproveTitle,
        keystoneFocus: KeystoneShieldFocus(
          stage: KeystoneShieldFocusStage.qr,
          urParts: _parts(KeystoneCaptureFlow.shield),
          scannerBuilder: (_, _) => const SizedBox.shrink(),
        ),
        footer: KeystoneShieldFooter(
          showQr: true,
          onCancel: _noop,
          onNext: _noop,
          onShowQr: _noop,
        ),
        onClose: _noop,
      ),
    );

Widget buildCaptureMobileKeystoneMigrationPrep(BuildContext c) =>
    _migration(MobileIronwoodKeystoneSigningRound.denominationSplit);
Widget buildCaptureMobileKeystoneMigrationBatch(BuildContext c) =>
    _migration(MobileIronwoodKeystoneSigningRound.migrationBatch);
Widget _migration(MobileIronwoodKeystoneSigningRound round) =>
    MobilePageViewport(
      child: MobileIronwoodKeystoneSigningView(
        state: MobileIronwoodKeystoneSigningViewState.ready,
        round: round,
        signingRoundLabel: 'Round 1 of 2',
        signingMessageCountLabel: 'Signs 26 of 51 transactions',
        qrParts: _parts(KeystoneCaptureFlow.send),
        qrBuilder: (size) => KeystonePcztQrStage(
          phase: KeystonePcztQrStagePhase.ready,
          urParts: _parts(KeystoneCaptureFlow.send),
          error: null,
          size: size,
        ),
        onNext: _noop,
        onCancel: _noop,
        onShowScanHelp: _noop,
      ),
    );
void _noop() {}

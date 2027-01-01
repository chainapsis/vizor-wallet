import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../main.dart' show log;
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_desktop_shell.dart';
import '../../../core/layout/app_layout.dart';
import '../../../core/layout/app_main_sidebar.dart';
import '../../../core/navigation/external_action_guard_hold.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_back_link.dart';
import '../../../core/widgets/scan_progress_caption.dart';
import '../../../core/zcash/wallet_error_code.dart';
import '../../../rust/api/keystone.dart' as rust_keystone;
import '../../../rust/api/sync.dart' as rust_sync;
import '../../../services/qr_scanner.dart';
import '../../keystone/widgets/keystone_qr_scanner_card.dart';

/// The review row's estimate of how long the Keystone takes over as many
/// transactions as [approvals]: signing on the device, then scanning its reply.
String keystoneSigningTimeText(
  AppLocalizations l10n,
  rust_sync.ApiKeystoneSigningTime time, {
  int approvals = 1,
}) {
  final seconds = (time.signSeconds + time.scanSeconds) * approvals;
  return seconds < 90
      ? l10n.sendReviewSigningTimeSeconds('$seconds')
      : l10n.sendReviewSigningTimeMinutes((seconds / 60).round());
}

class KeystoneSendScanArgs {
  const KeystoneSendScanArgs({
    this.expectedUrType = 'zcash-pczt',
    this.decodePcztResponse = true,
    this.suppressSidebarSelection = false,
    this.quantumSafeTime,
    this.check,
  });

  const KeystoneSendScanArgs.batch({this.suppressSidebarSelection = false})
    : expectedUrType = 'zcash-batch-sig-result',
      decodePcztResponse = false,
      quantumSafeTime = null,
      check = null;

  /// The connect code a Keystone shows, instead of a signature.
  const KeystoneSendScanArgs.accounts({required this.check})
    : expectedUrType = 'zcash-accounts',
      decodePcztResponse = false,
      suppressSidebarSelection = true,
      quantumSafeTime = null;

  final String expectedUrType;

  /// The hint shown when the camera sees a QR of another UR type: it names the
  /// QR the device should display for [expectedUrType].
  String unexpectedUrMessage(AppLocalizations l10n) => switch (expectedUrType) {
    'zcash-accounts' => l10n.keystoneScanOpenAccountQr,
    'zcash-batch-sig-result' => l10n.commonKeystoneScanSignatureResult,
    _ => l10n.commonOpenTheSignedTransactionQROn,
  };

  final bool decodePcztResponse;
  final bool suppressSidebarSelection;

  /// How long the Keystone takes over the Quantum-Safe payment it signs, or
  /// null for any other request. A reply that takes a minute or more to scan
  /// says so on screen.
  final rust_sync.ApiKeystoneSigningTime? quantumSafeTime;

  /// Throws if the scanned code isn't an answer to what was asked. The user
  /// then stays here to scan again.
  final Future<void> Function(Uint8List reply)? check;

  bool get _scansAccounts => expectedUrType == 'zcash-accounts';
}

class KeystoneSendScanScreen extends ConsumerStatefulWidget {
  const KeystoneSendScanScreen({
    this.args = const KeystoneSendScanArgs(),
    super.key,
  });

  final KeystoneSendScanArgs args;

  @override
  ConsumerState<KeystoneSendScanScreen> createState() =>
      _KeystoneSendScanScreenState();
}

// The device is showing the signed-transaction QR this screen's camera is
// reading. A payment-request card over it would scrim a live scan, so the
// screen holds the busy-surface latch for as long as it is mounted.
class _KeystoneSendScanScreenState extends ConsumerState<KeystoneSendScanScreen>
    with ExternalActionGuardHoldMixin {
  bool _decoding = false;
  int _progress = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(appLayoutProvider.notifier).setMode(AppLayoutMode.large);
    });
  }

  /// The line under the title: how long a long Quantum-Safe reply takes to
  /// scan, or the usual reminder to hold the QR steady.
  String _scanHint(AppLocalizations l10n) {
    if (widget.args._scansAccounts) return l10n.keySwitchScanKeysHint;
    final time = widget.args.quantumSafeTime;
    // A key switch has no coins to count.
    if (time == null || time.scanSeconds < 60 || time.coins == 0) {
      return l10n.sendKeystoneScanHoldSteady;
    }
    return l10n.sendKeystoneScanLongReply(
      (time.scanSeconds / 60).round(),
      '${time.coins}',
    );
  }

  Future<void> _handleScanComplete(ScanResult result) async {
    if (_decoding) return;
    setState(() {
      _decoding = true;
      _error = null;
    });

    var failure = context.l10n.sendKeystoneScanDecodeFailed;
    try {
      final response = widget.args.decodePcztResponse
          ? await rust_keystone.decodePcztFromCbor(cbor: result.data)
          : result.data;
      if (!mounted) return;
      failure = widget.args._scansAccounts
          ? context.l10n.keySwitchScanKeysMismatch
          : context.l10n.sendKeystoneQrMismatch;
      await widget.args.check?.call(Uint8List.fromList(response));
      if (!mounted) return;
      context.pop(response);
    } catch (error, stackTrace) {
      log(
        'KeystoneSendScanScreen: signed response decode error: '
        '$error\n$stackTrace',
      );
      if (!mounted) return;
      setState(() {
        _decoding = false;
        _progress = 0;
        _error = failure;
      });
    }
  }

  void _handleDecodeError(Object error) {
    if (!mounted || _decoding) return;
    final message = isUnexpectedUrTypeError(error)
        ? widget.args.unexpectedUrMessage(context.l10n)
        : context.l10n.commonKeepQrSteady;
    if (_error == message) return;
    setState(() {
      _error = message;
    });
  }

  void _goBack() {
    if (context.canPop()) {
      context.pop();
      return;
    }
    context.go('/send');
  }

  @override
  Widget build(BuildContext context) {
    return AppDesktopShell(
      sidebar: AppMainSidebar(
        suppressActiveSelection: widget.args.suppressSidebarSelection,
      ),
      pane: AppDesktopPane(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.xxs,
          AppSpacing.md,
          AppSpacing.md,
          AppSpacing.md,
        ),
        child: SigningScanPane(
          onBack: _goBack,
          instruction: _scanHint(context.l10n),
          percent: _progress > 0 && _progress < 100 && !_decoding
              ? _progress
              : null,
          scanner: KeystoneQrScannerCard(
            expectedUrType: widget.args.expectedUrType,
            decoding: _decoding,
            error: _error,
            onProgress: (progress) {
              if (!mounted) return;
              setState(() {
                _progress = progress;
                if (progress > 0) _error = null;
              });
            },
            onDecodeError: _handleDecodeError,
            onComplete: (result) => unawaited(_handleScanComplete(result)),
            decodingLabel: widget.args._scansAccounts
                ? context.l10n.keystoneScanReadingAccounts
                : context.l10n.commonReadingSignature,
            unavailableMessage: context.l10n.sendKeystoneScanCameraOnly,
          ),
        ),
      ),
    );
  }
}

class SigningScanPane extends StatelessWidget {
  const SigningScanPane({
    required this.onBack,
    required this.instruction,
    required this.scanner,
    this.percent,
    super.key,
  });
  final VoidCallback onBack;
  final String instruction;
  final Widget scanner;

  /// How much of a reply of many QR codes is read, shown in place of
  /// [instruction] once a scan is under way.
  final int? percent;
  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    Widget caption(String text) => Text(
      text,
      style: AppTypography.bodyMediumStrong.copyWith(color: colors.text.accent),
      textAlign: TextAlign.center,
    );
    return Column(
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: AppBackLink(label: context.l10n.commonBack, onTap: onBack),
        ),
        const SizedBox(height: AppSpacing.xs),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
            child: Center(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      context.l10n.commonScanQrCode,
                      style: AppTypography.displaySmall.copyWith(
                        color: colors.text.accent,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    percent == null
                        ? caption(instruction)
                        : ScanProgressCaption(
                            percent: percent!,
                            builder: caption,
                          ),
                    const SizedBox(height: AppSpacing.base),
                    scanner,
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

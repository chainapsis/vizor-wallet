import '../../../../core/l10n/inline_spans.dart';
import '../../../../core/l10n/l10n.dart';
import '../../../../core/l10n/locale_typography.dart';
import '../../../../core/navigation/mobile_sidebar_exit.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart' show Scaffold;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../../../../../main.dart' show log;
import '../../../../core/navigation/external_action_guard_provider.dart';
import '../../../../core/navigation/external_action_guard_hold.dart';
import '../../../../core/clipboard/sensitive_clipboard.dart';
import '../../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../../core/layout/mobile/mobile_sticky_bottom_action.dart';
import '../../../../core/layout/mobile/mobile_top_nav.dart';
import '../../../../core/platform/screenshot_observer.dart';
import '../../../../core/privacy/sensitive_privacy_overlay.dart';
import '../../../../core/storage/wallet_paths.dart';
import '../../../../core/feedback/app_haptics.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_icon.dart';
import '../../../../core/widgets/biometric_icon.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/widgets/mobile/mobile_surface_card.dart';
import '../../../../core/widgets/mobile/mobile_account_header.dart';
import '../../../../providers/account_provider.dart';
import '../../../../providers/app_security_provider.dart';
import '../../../../providers/biometric_unlock_provider.dart';
import '../../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../../providers/rpc_endpoint_provider.dart';
import '../../../../rust/api/sync.dart' as rust_sync;
import '../../../../services/biometric_unlock.dart';
import '../../../onboarding/mobile/mobile_passcode_screen.dart'
    show kMobilePasscodeLength;
import '../../../onboarding/mobile/passcode_widgets.dart';
import '../../../onboarding/mobile/adaptive_passcode_layout.dart';
import '../../../onboarding/mobile/mobile_secret_passphrase_screen.dart'
    show SecretPassphraseRevealWarningCard;

enum _SeedStage { intro, confirmAccess, reveal }

/// Settings → Secret Passphrase — Figma `Confirm Access` / `Secret` /
/// `If they try to screenshot` (4494:87180 / 4494:88388 / 4494:91643).
/// Mirrors the desktop seed-phrase screen's logic: passcode
/// re-confirmation gates the reveal, the mnemonic stays only in screen
/// state, and the wallet birthday loads best-effort alongside it.
class MobileSeedPhraseScreen extends ConsumerStatefulWidget {
  const MobileSeedPhraseScreen({
    this.accountUuid,
    this.showBackupIntro = false,
    this.screenshotStream,
    this.privacyOverlayController,
    this.loadBirthday = true,
    this.birthdayHeightLoader,
    this.birthdayBlockTimeLoader,
    super.key,
  });

  final String? accountUuid;

  /// Home backup entry opens on the warning before confirming access.
  final bool showBackupIntro;

  /// Test seam — production listens to the platform screenshot events.
  @visibleForTesting
  final Stream<void>? screenshotStream;

  @visibleForTesting
  final SensitivePrivacyOverlayController? privacyOverlayController;

  @visibleForTesting
  final bool loadBirthday;

  @visibleForTesting
  final Future<int> Function(String accountUuid)? birthdayHeightLoader;

  @visibleForTesting
  final Future<int> Function(int height)? birthdayBlockTimeLoader;

  @override
  ConsumerState<MobileSeedPhraseScreen> createState() =>
      _MobileSeedPhraseScreenState();
}

class _MobileSeedPhraseScreenState
    extends ConsumerState<MobileSeedPhraseScreen> {
  var _stage = _SeedStage.confirmAccess;
  var _entry = '';
  var _checking = false;
  String? _gateError;
  int _accessCheckGeneration = 0;

  String? _mnemonic;
  String? _bip39Passphrase;
  String? _revealError;
  int? _birthdayHeight;
  int? _birthdayBlockTime;
  bool _birthdayLoading = false;
  int _birthdayLoadGeneration = 0;
  bool _markingBackedUp = false;
  bool _snoozingBackup = false;

  StreamSubscription<void>? _screenshotSub;
  bool _screenshotSheetShowing = false;

  // Owned in production (the test seam injects its own) so the biometric gate
  // can suppress the privacy shield for the duration of the prompt.
  late final bool _ownsPrivacyController;
  late final SensitivePrivacyOverlayController _privacyController;

  @override
  void initState() {
    super.initState();
    _stage = widget.showBackupIntro
        ? _SeedStage.intro
        : _SeedStage.confirmAccess;
    _ownsPrivacyController = widget.privacyOverlayController == null;
    _privacyController =
        widget.privacyOverlayController ??
        SensitivePrivacyEnvironmentController();
    _screenshotSub = (widget.screenshotStream ?? screenshotEvents()).listen(
      (_) => _onScreenshot(),
    );
    // Face ID on iOS waits for its button; other modalities keep auto-prompt.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_tryBiometricGate(automatic: true));
    });
  }

  @override
  void dispose() {
    _screenshotSub?.cancel();
    if (_ownsPrivacyController) _privacyController.dispose();
    _mnemonic = null;
    _bip39Passphrase = null;
    super.dispose();
  }

  // ── Confirm access gate ────────────────────────────────────────────

  Future<void> _tryBiometricGate({required bool automatic}) async {
    if (_checking || _stage != _SeedStage.confirmAccess) return;
    final expectedAccountUuid = _targetAccount(
      ref.read(accountProvider).value,
    )?.uuid;
    // An automatic iOS probe may decide not to authenticate at all. It must
    // not invalidate a manual passcode/biometric check while awaiting it.
    final deferGeneration =
        automatic && defaultTargetPlatform == TargetPlatform.iOS;
    var accessCheckGeneration = deferGeneration
        ? _accessCheckGeneration
        : ++_accessCheckGeneration;
    final entryAtStart = _entry;
    final biometric = await ref.read(biometricUnlockProvider.future);
    if (!mounted) return;
    if (automatic &&
        !shouldAutoPromptSensitiveBiometric(biometric.availability.kind)) {
      return;
    }
    if (deferGeneration &&
        (_checking ||
            _stage != _SeedStage.confirmAccess ||
            _entry != entryAtStart ||
            accessCheckGeneration != _accessCheckGeneration)) {
      return;
    }
    if (accessCheckGeneration != _accessCheckGeneration ||
        _targetAccountChanged(expectedAccountUuid)) {
      _showTargetAccountChangedError();
      return;
    }
    if (!biometric.usable) return;
    if (deferGeneration) accessCheckGeneration = ++_accessCheckGeneration;
    final wasEnabled = biometric.enabled;
    // The biometric sheet pushes the app to `inactive`; suppress the privacy
    // shield for its duration so the phrase revealed on success doesn't flash
    // the blur cover during the inactive→resumed transition. The environment
    // controller releases the suppression on resume.
    setState(() => _checking = true);
    _privacyController.beginAuthPrompt();
    String? readResult;
    try {
      readResult = await ref
          .read(biometricUnlockProvider.notifier)
          .readPasscode(reason: context.l10n.settingsSeedBiometricReason);
    } finally {
      _privacyController.endAuthPrompt();
    }
    if (!mounted) return;
    if (accessCheckGeneration != _accessCheckGeneration ||
        _targetAccountChanged(expectedAccountUuid)) {
      _showTargetAccountChangedError();
      return;
    }
    final passcode = readResult;
    if (passcode == null) {
      final now = ref.read(biometricUnlockProvider).value;
      setState(() {
        _entry = '';
        _checking = false;
        if (wasEnabled && now != null && !now.enabled) {
          _gateError = biometric.availability.kind.changedMessage(context.l10n);
        }
      });
      return;
    }
    setState(() {
      _entry = passcode;
      _gateError = null;
    });
    await _confirmPasscode();
  }

  void _onDigit(int digit) {
    if (_checking || _entry.length >= kMobilePasscodeLength) return;
    setState(() {
      _entry += '$digit';
      _gateError = null;
    });
    if (_entry.length == kMobilePasscodeLength) {
      unawaited(_confirmPasscode());
    }
  }

  void _onBackspace() {
    if (_checking || _entry.isEmpty) return;
    setState(() => _entry = _entry.substring(0, _entry.length - 1));
  }

  Future<void> _confirmPasscode() async {
    final expectedAccountUuid = _targetAccount(
      ref.read(accountProvider).value,
    )?.uuid;
    final accessCheckGeneration = ++_accessCheckGeneration;
    setState(() => _checking = true);
    try {
      final valid = await ref
          .read(appSecurityProvider.notifier)
          .confirmPassword(_entry);
      if (!mounted) return;
      if (!valid) {
        unawaited(AppHaptics.error());
        setState(() {
          _entry = '';
          _checking = false;
          _gateError = context.l10n.settingsIncorrectPasscode;
        });
        return;
      }
      if (accessCheckGeneration != _accessCheckGeneration ||
          _targetAccountChanged(expectedAccountUuid)) {
        _handleTargetAccountChanged();
        return;
      }
      await _reveal(expectedAccountUuid);
    } catch (e, st) {
      log('MobileSeedPhrase: passcode confirm failed: $e\n$st');
      if (!mounted) return;
      setState(() {
        _entry = '';
        _checking = false;
        _gateError = context.l10n.settingsPasscodeVerifyFailed;
      });
    }
  }

  // ── Reveal ─────────────────────────────────────────────────────────

  AccountInfo? _targetAccount(AccountState? accountState) {
    if (accountState == null) return null;
    final requestedUuid = widget.accountUuid;
    if (requestedUuid == null) return accountState.activeAccount;
    for (final account in accountState.accounts) {
      if (account.uuid == requestedUuid) return account;
    }
    return null;
  }

  bool _targetAccountChanged(String? expectedAccountUuid) {
    final accountState = ref.read(accountProvider).value;
    return _targetAccount(accountState)?.uuid != expectedAccountUuid;
  }

  void _handleTargetAccountChanged() {
    _accessCheckGeneration += 1;
    _birthdayLoadGeneration += 1;
    if (_stage == _SeedStage.confirmAccess && !_checking && _mnemonic == null) {
      return;
    }
    _showTargetAccountChangedError();
  }

  void _showTargetAccountChangedError() {
    setState(() {
      _stage = _SeedStage.confirmAccess;
      _entry = '';
      _checking = false;
      _gateError = context.l10n.settingsAccountChangedPasscode;
      _mnemonic = null;
      _bip39Passphrase = null;
      _revealError = null;
      _birthdayHeight = null;
      _birthdayBlockTime = null;
      _birthdayLoading = false;
    });
  }

  Future<void> _reveal(String? expectedAccountUuid) async {
    final l10n = context.l10n;
    final accountState = ref.read(accountProvider).value;
    final account = _targetAccount(accountState);
    if (account?.uuid != expectedAccountUuid) {
      _handleTargetAccountChanged();
      return;
    }
    String? revealError;
    String? mnemonic;
    String? bip39Passphrase;
    if (account == null) {
      revealError = widget.accountUuid == null
          ? l10n.settingsNoActiveAccount
          : l10n.settingsAccountUnavailable;
    } else if (account.isHardware) {
      revealError = l10n.settingsSeedUnavailableHardware;
    } else {
      final secret = await ref
          .read(accountProvider.notifier)
          .getSoftwareWalletSecretForAccount(account.uuid);
      mnemonic = secret?.mnemonic;
      bip39Passphrase = secret?.hasBip39Passphrase == true
          ? secret!.bip39Passphrase
          : null;
      if (mnemonic == null || mnemonic.isEmpty) {
        revealError = l10n.settingsSeedUnavailableAccount;
      }
    }
    if (!mounted) return;
    if (_targetAccountChanged(expectedAccountUuid)) {
      _handleTargetAccountChanged();
      return;
    }
    final birthdayLoadGeneration = ++_birthdayLoadGeneration;
    if (mnemonic != null && revealError == null) {
      unawaited(AppHaptics.accessGranted());
    }
    setState(() {
      _mnemonic = mnemonic;
      _bip39Passphrase = bip39Passphrase;
      _revealError = revealError;
      _stage = _SeedStage.reveal;
      _checking = false;
      _birthdayLoading = mnemonic != null && widget.loadBirthday;
    });
    if (mnemonic != null && account != null && widget.loadBirthday) {
      unawaited(_loadBirthday(account.uuid, birthdayLoadGeneration));
    }
  }

  bool _canApplyBirthdayLoad(String accountUuid, int generation) {
    return mounted &&
        generation == _birthdayLoadGeneration &&
        _stage == _SeedStage.reveal &&
        _mnemonic != null &&
        !_targetAccountChanged(accountUuid);
  }

  Future<int> _fetchBirthdayHeight(String accountUuid) async {
    final loader = widget.birthdayHeightLoader;
    if (loader != null) return loader(accountUuid);

    final dbPath = await getWalletDbPath();
    final endpoint = ref.read(rpcEndpointProvider);
    final height = await rust_sync.getExportBirthdayHeight(
      dbPath: dbPath,
      network: endpoint.networkName,
      accountUuid: accountUuid,
    );
    return height.toInt();
  }

  Future<int> _fetchBirthdayBlockTime(int height) async {
    final loader = widget.birthdayBlockTimeLoader;
    if (loader != null) return loader(height);

    // Local first: the scanned block or, on mainnet, the compiled-in table.
    // Only a network without a local answer asks lightwalletd for the height.
    final dbPath = await getWalletDbPath();
    final localTime = await rust_sync.getLocalBlockTime(
      dbPath: dbPath,
      network: ref.read(rpcEndpointProvider).networkName,
      height: BigInt.from(height),
    );
    if (localTime != null) return localTime.toInt();

    final blockTime = await ref
        .read(rpcEndpointFailoverProvider.notifier)
        .runWithEndpointFallback(
          operation:
              'birthday block time', // l10n-ignore: endpoint failover operation name
          action: (endpoint) => rust_sync.getBlockTime(
            lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
            height: BigInt.from(height),
          ),
        )
        .timeout(const Duration(seconds: 10));
    return blockTime.toInt();
  }

  Future<void> _loadBirthday(String accountUuid, int generation) async {
    try {
      final height = await _fetchBirthdayHeight(accountUuid);
      if (!_canApplyBirthdayLoad(accountUuid, generation)) return;
      setState(() => _birthdayHeight = height);

      final blockTime = await _fetchBirthdayBlockTime(height);
      if (!_canApplyBirthdayLoad(accountUuid, generation)) return;
      setState(() {
        _birthdayBlockTime = blockTime > 0 ? blockTime : null;
        _birthdayLoading = false;
      });
    } catch (e, st) {
      log('MobileSeedPhrase: birthday load failed: $e\n$st');
      if (!_canApplyBirthdayLoad(accountUuid, generation)) return;
      setState(() => _birthdayLoading = false);
    }
  }

  Future<void> _copy(String? text, String toast) async {
    if (text == null || text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    unawaited(AppHaptics.copy());
    if (mounted) showAppToast(context, toast);
  }

  Future<void> _copyMnemonic() async {
    final mnemonic = _mnemonic;
    if (mnemonic == null || mnemonic.isEmpty) return;
    await SensitiveClipboard.copyText(mnemonic);
    unawaited(AppHaptics.copy());
    if (mounted) showAppToast(context, context.l10n.settingsSeedCopiedToast);
  }

  Future<void> _copyBip39Passphrase() async {
    final passphrase = _bip39Passphrase;
    if (passphrase == null || passphrase.isEmpty) return;
    await SensitiveClipboard.copyText(passphrase);
    unawaited(AppHaptics.copy());
    if (mounted) {
      showAppToast(context, context.l10n.settingsBip39PassphraseCopied);
    }
  }

  // ── Screenshot warning ─────────────────────────────────────────────

  Future<void> _onScreenshot() async {
    if (_stage != _SeedStage.reveal ||
        _mnemonic == null ||
        _screenshotSheetShowing ||
        !_isCurrentRoute ||
        !mounted) {
      return;
    }
    _screenshotSheetShowing = true;
    unawaited(AppHaptics.privacyToggle());
    try {
      await showAppMobileSheet<void>(
        context: context,
        builder: (_) => const MobileSeedScreenshotWarningSheet(),
      );
    } finally {
      _screenshotSheetShowing = false;
    }
  }

  bool get _isCurrentRoute => ModalRoute.of(context)?.isCurrent ?? true;

  static String _formatBirthdayDate(int blockTimeSeconds, String localeName) {
    final date = DateTime.fromMillisecondsSinceEpoch(
      blockTimeSeconds * 1000,
    ).toLocal();
    return DateFormat.yMMMMd(localeName).format(date);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AccountInfo?>(
      accountProvider.select((state) => _targetAccount(state.value)),
      (previous, next) {
        if (previous?.uuid == next?.uuid) return;
        _handleTargetAccountChanged();
      },
    );
    final colors = context.colors;
    final scaffold = Scaffold(
      backgroundColor: colors.background.window,
      body: AppToastHost(
        child: SensitivePrivacyOverlay(
          // Protect only in the reveal stage. The passcode gate shows no words,
          // so blanking its screenshot and app-switcher snapshot is needless
          // friction. Matches the `_onScreenshot` guard.
          sensitiveContentVisible:
              _stage == _SeedStage.reveal && _mnemonic != null,
          controller: _privacyController,
          child: SafeArea(
            child: Column(
              children: [
                ExternalActionNavigationGuard(
                  child: MobileTopNav.back(
                    title: _stage == _SeedStage.confirmAccess
                        ? ''
                        : context.l10n.secretPassphraseTitle,
                    onBack: () {
                      if (ref
                          .read(externalActionGuardProvider)
                          .blocks(ExternalAction.navigation)) {
                        return;
                      }
                      if (context.canPop()) {
                        context.pop();
                      } else {
                        context.go('/home');
                      }
                    },
                  ),
                ),
                Expanded(
                  child: switch (_stage) {
                    _SeedStage.intro => _buildIntro(),
                    _SeedStage.confirmAccess => _buildGate(colors),
                    _SeedStage.reveal => _buildReveal(colors),
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return MobileSidebarExitScope(
      canNavigate: !_checking && !_markingBackedUp && !_snoozingBackup,
      child: PopScope(
        canPop: !ref
            .watch(externalActionGuardProvider)
            .blocks(ExternalAction.navigation),
        child: scaffold,
      ),
    );
  }

  Widget _buildIntro() {
    final account = _targetAccount(ref.watch(accountProvider).value);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(
              kMobilePageMargin,
              AppSpacing.s,
              kMobilePageMargin,
              AppSpacing.sm,
            ),
            children: const [SecretPassphraseRevealWarningCard()],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            kMobilePageMargin,
            AppSpacing.sm,
            kMobilePageMargin,
            kMobileFooterGap,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AppButton(
                key: const ValueKey('mobile_seed_backup_intro_continue'),
                onPressed:
                    _snoozingBackup ||
                        !ref.watch(externalActionGuardProvider).canProtect
                    ? null
                    : () {
                        setState(() => _stage = _SeedStage.confirmAccess);
                        unawaited(_tryBiometricGate(automatic: true));
                      },
                size: AppButtonSize.large,
                expand: true,
                growWithContent: true,
                constrainContent: true,
                child: Text(
                  context.l10n.commonContinue,
                  textAlign: TextAlign.center,
                ),
              ),
              if (account != null && account.setupPending) ...[
                const SizedBox(height: AppSpacing.xs),
                AppButton(
                  key: const ValueKey('mobile_seed_backup_remind_later'),
                  variant: AppButtonVariant.ghost,
                  onPressed:
                      _snoozingBackup ||
                          !ref.watch(externalActionGuardProvider).canProtect
                      ? null
                      : () => unawaited(_snoozeBackup(account.uuid)),
                  size: AppButtonSize.large,
                  expand: true,
                  growWithContent: true,
                  constrainContent: true,
                  child: Text(
                    context.l10n.settingsSeedRemindLater,
                    textAlign: TextAlign.center,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildGate(AppColors colors) {
    final biometric =
        ref.watch(biometricUnlockProvider).value ??
        BiometricUnlockState.initial;
    final showBiometric = !_checking && biometric.usable;
    final title = Text(
      context.l10n.settingsEnterPasscodeTitle,
      textAlign: TextAlign.center,
      style: AppTypography.displayLarge.copyWith(color: colors.text.accent),
    );
    final subtitle = Text(
      context.l10n.settingsConfirmAccessSubtitle,
      textAlign: TextAlign.center,
      style: AppTypography.bodyMediumStrong.copyWith(
        color: colors.text.primary,
      ),
    );
    final prompt = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        title,
        const SizedBox(height: AppSpacing.s),
        subtitle,
        const SizedBox(height: AppSpacing.md),
        SizedBox(
          height: kPasscodePromptDigitsHeight,
          child: PasscodePromptField(
            length: kMobilePasscodeLength,
            filled: _entry.length,
            error: _gateError,
            minGap: 0,
          ),
        ),
      ],
    );
    const biometricHeight = 36.0;
    final controls = [
      PasscodeNumpad(
        onDigit: _onDigit,
        onBackspace: _onBackspace,
        canDelete: _entry.isNotEmpty,
        enabled: !_checking,
      ),
      const SizedBox(height: AppSpacing.md),
      if (showBiometric)
        SizedBox(
          key: const ValueKey('mobile_seed_phrase_biometric_footer'),
          height: biometricHeight,
          child: Center(
            child: PasscodeBiometricButton(
              label: biometric.availability.kind.signInLabel(context.l10n),
              icon: Center(
                child: BiometricIcon(
                  kind: biometric.availability.kind,
                  size: 13.5,
                  fingerprintSize: 16,
                ),
              ),
              onPressed: () => unawaited(_tryBiometricGate(automatic: false)),
            ),
          ),
        ),
    ];
    return AdaptivePasscodeLayout(
      title: context.l10n.settingsEnterPasscodeTitle,
      subtitle: context.l10n.settingsConfirmAccessSubtitle,
      prompt: PasscodePromptField(
        length: kMobilePasscodeLength,
        filled: _entry.length,
        error: _gateError,
        minGap: 0,
      ),
      keypad: PasscodeNumpad(
        onDigit: _onDigit,
        onBackspace: _onBackspace,
        canDelete: _entry.isNotEmpty,
        enabled: !_checking,
      ),
      footer: showBiometric
          ? SizedBox(
              key: const ValueKey('mobile_seed_phrase_biometric_footer'),
              height: 36,
              child: Center(
                child: PasscodeBiometricButton(
                  label: biometric.availability.kind.signInLabel(context.l10n),
                  icon: Center(
                    child: BiometricIcon(
                      kind: biometric.availability.kind,
                      size: 13.5,
                      fingerprintSize: 16,
                    ),
                  ),
                  onPressed: () =>
                      unawaited(_tryBiometricGate(automatic: false)),
                ),
              ),
            )
          : null,
      footerHeight: showBiometric ? 36 : 0,
      legacy: LayoutBuilder(
        builder: (context, constraints) {
          double textHeight(Text text) {
            final painter = TextPainter(
              text: TextSpan(text: text.data, style: text.style),
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
            )..layout(maxWidth: constraints.maxWidth);
            final height = painter.height;
            painter.dispose();
            return height;
          }

          // Match the shared keypad's wrap geometry, including narrow viewports.
          final keypadWidth = math.min(
            kPasscodeKeypadWidth,
            constraints.maxWidth,
          );
          final columns =
              ((keypadWidth + AppSpacing.sm) /
                      (kPasscodeKeySize + AppSpacing.sm))
                  .floor()
                  .clamp(1, 3);
          final rows = (12 / columns).ceil();
          final keypadHeight =
              rows * kPasscodeKeySize + (rows - 1) * AppSpacing.sm;
          final requiredHeight =
              textHeight(title) +
              textHeight(subtitle) +
              AppSpacing.s +
              AppSpacing.md +
              kPasscodePromptDigitsHeight +
              keypadHeight +
              AppSpacing.md +
              (showBiometric ? biometricHeight : 0);
          if (requiredHeight > constraints.maxHeight) {
            return SingleChildScrollView(
              child: Column(
                children: [
                  prompt,
                  const SizedBox(height: AppSpacing.md),
                  ...controls,
                ],
              ),
            );
          }
          return Column(
            children: [
              Expanded(child: Center(child: prompt)),
              ...controls,
            ],
          );
        },
      ),
    );
  }

  Widget _buildReveal(AppColors colors) {
    final words = _mnemonic?.split(' ') ?? const <String>[];
    final account = _targetAccount(ref.watch(accountProvider).value);
    final showBackupAction =
        _revealError == null &&
        account != null &&
        (account.setupPending || _markingBackedUp);
    final content = SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(
        kMobilePageMargin,
        AppSpacing.s,
        kMobilePageMargin,
        AppSpacing.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_revealError != null)
            MobileSurfaceCard(
              child: Text(
                _revealError!,
                style: AppTypography.bodyMedium.copyWith(
                  color: colors.text.destructive,
                ),
              ),
            )
          else ...[
            // Whose phrase it is, as on the viewing key page. Optional: a
            // design proposal, not a requirement. Naming the account (and
            // its funds) above the words tells the user this is that
            // wallet's master key and to treat the screen with care. Drop
            // this block, and the SizedBox after it, to remove it.
            if (account != null) ...[
              MobileAccountHeader(
                account: account,
                balanceText: mobileAccountHeaderBalance(
                  ref,
                  account,
                  activeAccountUuid: ref
                      .watch(accountProvider)
                      .value
                      ?.activeAccountUuid,
                ),
              ),
              const SizedBox(height: AppSpacing.base),
            ],
            MobileSurfaceCard(
              cornerRadius: AppRadii.xLarge,
              padding: EdgeInsets.zero,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.sm,
                      AppSpacing.s,
                      AppSpacing.s,
                      0,
                    ),
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      spacing: AppSpacing.xs,
                      runSpacing: AppSpacing.xs,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(
                            top: AppSpacing.base - AppSpacing.s,
                          ),
                          child: Text(
                            context.l10n.secretPassphraseTitle,
                            style: AppTypography.bodyMediumStrong.copyWith(
                              fontWeight: FontWeight.w600,
                              color: colors.text.accent,
                            ),
                          ),
                        ),
                        _CopyChip(
                          key: const ValueKey('mobile_seed_copy'),
                          label: context.l10n.commonCopy,
                          onTap: _copyMnemonic,
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.sm,
                      AppSpacing.md,
                      AppSpacing.sm,
                      AppSpacing.base,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _LightWordGrid(words: words),
                        if (_bip39Passphrase case final passphrase?) ...[
                          const SizedBox(height: AppSpacing.sm),
                          Container(height: 1, color: colors.border.subtle),
                          const SizedBox(height: AppSpacing.s),
                          _MobileBip39PassphraseRow(
                            passphrase: passphrase,
                            onCopy: _copyBip39Passphrase,
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            MobileSurfaceCard(
              cornerRadius: AppRadii.large,
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.sm,
                AppSpacing.base,
                AppSpacing.sm,
                AppSpacing.base,
              ),
              child: Column(
                children: [
                  _BirthdayRow(
                    label: context.l10n.settingsBirthdayDate,
                    value: _birthdayBlockTime != null
                        ? _formatBirthdayDate(
                            _birthdayBlockTime!,
                            context.l10n.localeName,
                          )
                        : _birthdayLoading
                        ? '…'
                        : '—',
                    onCopy: _birthdayBlockTime == null
                        ? null
                        : () => _copy(
                            _formatBirthdayDate(
                              _birthdayBlockTime!,
                              context.l10n.localeName,
                            ),
                            context.l10n.settingsBirthdayDateCopied,
                          ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  _BirthdayRow(
                    label: context.l10n.settingsBirthdayBlockHeight,
                    value:
                        _birthdayHeight?.toString() ??
                        (_birthdayLoading ? '…' : '—'),
                    onCopy: _birthdayHeight == null
                        ? null
                        : () => _copy(
                            '$_birthdayHeight',
                            context.l10n.settingsBirthdayHeightCopied,
                          ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
    return Column(
      children: [
        Expanded(child: content),
        if (showBackupAction)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              kMobilePageMargin,
              AppSpacing.s,
              kMobilePageMargin,
              kMobileFooterGap,
            ),
            child: AppButton(
              key: const ValueKey('mobile_seed_backed_up'),
              onPressed:
                  _markingBackedUp ||
                      !ref.watch(externalActionGuardProvider).canProtect
                  ? null
                  : () => _markBackedUp(account.uuid),
              size: AppButtonSize.large,
              expand: true,
              growWithContent: true,
              constrainContent: true,
              child: Text(
                context.l10n.settingsSeedWrittenDown,
                textAlign: TextAlign.center,
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _markBackedUp(String accountUuid) =>
      _saveBackup(accountUuid, snooze: false);

  Future<void> _snoozeBackup(String accountUuid) =>
      _saveBackup(accountUuid, snooze: true);

  Future<void> _saveBackup(String accountUuid, {required bool snooze}) async {
    final lease = ref.read(externalActionGuardProvider.notifier).tryProtect();
    if (lease == null) return;
    setState(() {
      _snoozingBackup = snooze;
      _markingBackedUp = !snooze;
    });
    try {
      final accounts = ref.read(accountProvider.notifier);
      if (snooze) {
        await accounts.snoozeBackupReminder(accountUuid);
      } else {
        await accounts.markBackedUp(accountUuid);
      }
      if (!mounted) return;
      if (snooze || widget.showBackupIntro || !context.canPop()) {
        context.go('/home');
      } else {
        context.pop();
      }
    } catch (error) {
      log('MobileSeedPhrase: saving backup failed: $error');
      if (mounted) {
        showAppToast(context, context.l10n.settingsSeedBackupSaveFailed);
        setState(() {
          _snoozingBackup = false;
          _markingBackedUp = false;
        });
      }
    } finally {
      lease.release();
    }
  }
}

/// Dark "Copy ⧉" chip in the card header.
class _CopyChip extends StatelessWidget {
  const _CopyChip({required this.label, required this.onTap, super.key});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Semantics(
      button: true,
      label: context.l10n.secretPassphraseCopy,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 96, minHeight: 36),
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.s,
              vertical: AppSpacing.xs,
            ),
            decoration: ShapeDecoration(
              color: colors.background.inverse,
              shape: const StadiumBorder(),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  label,
                  style: AppTypography.labelLarge.copyWith(
                    color: colors.text.inverse,
                  ),
                ),
                const SizedBox(width: AppSpacing.xxs),
                AppIcon(
                  AppIcons.copy,
                  size: AppIconSize.medium,
                  color: colors.text.inverse,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Keep the original cells when every numbered word fits. Otherwise use
/// equal-width columns sized for the widest entry at the user's text scale.
class _LightWordGrid extends StatelessWidget {
  const _LightWordGrid({required this.words});

  final List<String> words;

  @override
  Widget build(BuildContext context) {
    const cellWidth = 90.0;
    const cellHeight = 32.0;
    const gap = AppSpacing.xxs;
    final colors = context.colors;
    final numberStyle = AppTypography.codeSmall.copyWith(
      color: colors.text.muted,
    );
    final wordStyle = AppTypography.labelMedium.copyWith(
      fontWeight: FontWeight.w500,
      color: colors.text.accent,
    );
    String number(int index) => (index + 1).toString().padLeft(2, '0');

    final defaults = DefaultTextStyle.of(context).style;
    final bold = MediaQuery.boldTextOf(context);
    TextStyle resolved(TextStyle style) {
      final merged = withLocaleFontFallback(context, defaults.merge(style));
      return bold ? merged.copyWith(fontWeight: FontWeight.bold) : merged;
    }

    final indexMetrics = resolved(numberStyle);
    final wordMetrics = resolved(wordStyle);
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.localeOf(context),
    );
    Size measure(String text, TextStyle style) {
      painter.text = TextSpan(text: text, style: style);
      painter.layout();
      return painter.size;
    }

    var widest = 0.0;
    var tallest = 0.0;
    for (var i = 0; i < words.length; i++) {
      final index = measure(number(i), indexMetrics);
      final word = measure(words[i], wordMetrics);
      widest = math.max(widest, index.width + word.width);
      tallest = math.max(tallest, math.max(index.height, word.height));
    }
    painter.dispose();

    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth;
        final fits =
            widest + gap <= cellWidth &&
            tallest <= cellHeight &&
            available >= cellWidth;
        final numberGap = fits ? gap : AppSpacing.xs;
        final columns = ((available + gap) / (widest.ceil() + numberGap + gap))
            .floor()
            .clamp(1, 3);
        final width = fits
            ? cellWidth
            : (available - (columns - 1) * gap) / columns;
        final minHeight = fits
            ? cellHeight
            : math.max(cellHeight, tallest + AppSpacing.xs);
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (var i = 0; i < words.length; i++)
              Container(
                width: width,
                constraints: BoxConstraints(minHeight: minHeight),
                alignment: AlignmentDirectional.centerStart,
                child: Wrap(
                  spacing: numberGap,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(number(i), style: numberStyle),
                    Text(words[i], style: wordStyle),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

class _MobileBip39PassphraseRow extends StatelessWidget {
  const _MobileBip39PassphraseRow({
    required this.passphrase,
    required this.onCopy,
  });

  final String passphrase;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final label = Text(
      context.l10n.bip39PassphraseTitle,
      style: AppTypography.labelLarge.copyWith(color: colors.text.accent),
    );
    final valueAndCopy = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            passphrase,
            key: const ValueKey('mobile_bip39_passphrase_value'),
            style: AppTypography.labelLarge.copyWith(color: colors.text.accent),
          ),
        ),
        Semantics(
          button: true,
          label: context.l10n.settingsBip39PassphraseCopy,
          excludeSemantics: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onCopy,
            child: SizedBox(
              width: 32,
              height: 40,
              child: Center(
                child: AppIcon(
                  AppIcons.copy,
                  size: AppIconSize.medium,
                  color: colors.icon.muted,
                ),
              ),
            ),
          ),
        ),
      ],
    );
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: AppSpacing.s,
      runSpacing: AppSpacing.xxs,
      children: [label, valueAndCopy],
    );
  }
}

class _BirthdayRow extends StatelessWidget {
  const _BirthdayRow({
    required this.label,
    required this.value,
    required this.onCopy,
  });

  final String label;
  final String value;
  final VoidCallback? onCopy;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final labelText = Text(
      label,
      style: AppTypography.labelLarge.copyWith(
        fontWeight: FontWeight.w500,
        color: colors.text.accent,
      ),
    );
    final valueText = Text(
      value,
      textAlign: TextAlign.end,
      style: AppTypography.labelLarge.copyWith(
        fontWeight: FontWeight.w400,
        color: colors.text.accent,
      ),
    );
    final copyButton = onCopy == null
        ? null
        : Semantics(
            button: true,
            label: context.l10n.settingsCopyLabel(label),
            excludeSemantics: true,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onCopy,
              child: SizedBox(
                width: 24,
                height: 36,
                child: Center(
                  child: AppIcon(
                    AppIcons.copy,
                    size: AppIconSize.medium,
                    color: colors.icon.muted,
                  ),
                ),
              ),
            ),
          );
    if (MediaQuery.textScalerOf(context).scale(1) > 1.5) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          labelText,
          const SizedBox(height: AppSpacing.xxs),
          Row(
            children: [
              Expanded(child: valueText),
              ?copyButton,
            ],
          ),
        ],
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 36),
      child: Row(
        children: [
          Expanded(child: labelText),
          valueText,
          ?copyButton,
        ],
      ),
    );
  }
}

/// Screenshot warning — Figma `If they try to screenshot` (4494:92098).
class MobileSeedScreenshotWarningSheet extends StatefulWidget {
  const MobileSeedScreenshotWarningSheet({super.key});

  @override
  State<MobileSeedScreenshotWarningSheet> createState() =>
      _MobileSeedScreenshotWarningSheetState();
}

class _MobileSeedScreenshotWarningSheetState
    extends State<MobileSeedScreenshotWarningSheet> {
  late final AppLifecycleListener _lifecycleListener;
  Timer? _inactiveGraceTimer;
  var _canDismissOnInactive = false;
  var _dismissed = false;

  static const _inactiveDismissGracePeriod = Duration(milliseconds: 500);
  static const _iconSize = 30.0;
  static const _titleMaxWidth = 253.0;
  static const _textHeightBehavior = TextHeightBehavior(
    applyHeightToFirstAscent: false,
    applyHeightToLastDescent: false,
  );

  static const _titleStyle = TextStyle(
    fontFamily: 'Young Serif',
    fontWeight: FontWeight.w500,
    fontSize: 24,
    height: 28 / 24,
    letterSpacing: -0.4,
    fontFeatures: [FontFeature.enable('case')],
  );

  static const _buttonLabelStyle = AppTypography.labelLarge;

  @override
  void initState() {
    super.initState();
    _lifecycleListener = AppLifecycleListener(
      onInactive: _dismissAfterGracePeriod,
      onHide: _dismiss,
      onPause: _dismiss,
    );
    _inactiveGraceTimer = Timer(_inactiveDismissGracePeriod, () {
      if (mounted) _canDismissOnInactive = true;
    });
  }

  void _dismissAfterGracePeriod() {
    if (!_canDismissOnInactive) return;
    _dismiss();
  }

  void _dismiss() {
    if (_dismissed || !mounted) return;
    // A Widgetbook snapshot renders this sheet inline, without a popup route.
    // Lifecycle events must never pop the surrounding preview navigator.
    final route = ModalRoute.of(context);
    if (route is! PopupRoute || !route.isCurrent) return;
    _dismissed = true;
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _inactiveGraceTimer?.cancel();
    _lifecycleListener.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MobileModalScaffold(
      key: const ValueKey('mobile_seed_screenshot_sheet'),
      title: '',
      onClose: _dismiss,
      showTitle: false,
      showClose: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Column(
            children: [
              AppIcon(
                key: const ValueKey('mobile_seed_screenshot_icon'),
                AppIcons.eyeClosed,
                size: _iconSize,
                color: colors.text.destructive,
              ),
              const SizedBox(height: AppSpacing.s),
              LayoutBuilder(
                builder: (context, constraints) {
                  final titleWidth = constraints.maxWidth.isFinite
                      ? math.min(_titleMaxWidth, constraints.maxWidth)
                      : _titleMaxWidth;
                  return SizedBox(
                    width: titleWidth,
                    child: Text(
                      key: const ValueKey('mobile_seed_screenshot_title'),
                      context.l10n.settingsSeedScreenshotTitle,
                      textAlign: TextAlign.center,
                      softWrap: true,
                      textHeightBehavior: _textHeightBehavior,
                      style: _titleStyle.copyWith(
                        color: colors.text.destructive,
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Text.rich(
            key: const ValueKey('mobile_seed_screenshot_body'),
            TextSpan(
              style: withLocaleFontFallback(
                context,
                AppTypography.bodyMedium.copyWith(color: colors.text.accent),
              ),
              children: emphasisSpans(
                context.l10n.settingsSeedScreenshotBody(
                  context.l10n.settingsSeedScreenshotBodyLead,
                ),
                [context.l10n.settingsSeedScreenshotBodyLead],
                withLocaleFontFallback(context, AppTypography.bodyMediumStrong),
              ),
            ),
            textAlign: TextAlign.center,
            softWrap: true,
            textHeightBehavior: _textHeightBehavior,
          ),
          const SizedBox(height: AppSpacing.md),
          AppButton(
            key: const ValueKey('mobile_seed_screenshot_ack'),
            expand: true,
            height: AppButtonSizing.largeHeight,
            onPressed: _dismiss,
            child: Text(
              context.l10n.settingsSeedScreenshotAck,
              style: _buttonLabelStyle,
            ),
          ),
        ],
      ),
    );
  }
}

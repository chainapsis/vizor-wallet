import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../../../../main.dart' show log;
import '../../../core/clipboard/sensitive_clipboard.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/privacy/sensitive_privacy_overlay.dart';
import '../../../core/security/password_policy.dart';
import '../../../core/layout/app_desktop_backdrop_shell.dart';
import '../../../core/layout/app_desktop_shell.dart';
import '../../../core/layout/app_main_sidebar.dart';
import '../../../core/navigation/external_action_guard_provider.dart';
import '../../../core/navigation/external_action_guard_hold.dart';
import '../../../core/storage/app_secure_store.dart';
import '../../../core/storage/linux_keyring_coordinator.dart';
import '../../../core/storage/linux_secret_operation_guard.dart';
import '../../../core/storage/wallet_paths.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/app_security_provider.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import '../widgets/confirm_access_card.dart';
import '../../onboarding/mobile/mobile_secret_passphrase_screen.dart'
    show SecretPassphraseRevealWarningCard;
import '../widgets/settings_pane_backdrop.dart';
import '../../../core/privacy/sensitive_semantics.dart';

class SettingsSeedPhraseScreen extends ConsumerStatefulWidget {
  const SettingsSeedPhraseScreen({
    this.accountUuid,
    this.showBackupIntro = false,
    this.privacyOverlayController,
    this.birthdayHeightLoader,
    this.birthdayBlockTimeLoader,
    super.key,
  });

  final String? accountUuid;
  final bool showBackupIntro;
  final SensitivePrivacyOverlayController? privacyOverlayController;

  /// Deterministic preview/test loaders; production reads the wallet DB.
  @visibleForTesting
  final Future<int> Function(String accountUuid)? birthdayHeightLoader;

  @visibleForTesting
  final Future<int> Function(int height)? birthdayBlockTimeLoader;

  @override
  ConsumerState<SettingsSeedPhraseScreen> createState() =>
      _SettingsSeedPhraseScreenState();
}

/// Deterministic reveal-state fixture used by Widgetbook and Figma comparison.
///
/// This is intentionally a separate widget rather than an initial state on
/// [SettingsSeedPhraseScreen], so production navigation cannot bypass the
/// password confirmation gate.
class SettingsSeedPhraseRevealPreview extends StatelessWidget {
  const SettingsSeedPhraseRevealPreview({
    required this.mnemonic,
    this.bip39Passphrase,
    this.birthdayHeight = 3428019,
    this.birthdayBlockTime = 1785196800,
    super.key,
  });

  final String mnemonic;
  final String? bip39Passphrase;
  final int birthdayHeight;
  final int birthdayBlockTime;

  @override
  Widget build(BuildContext context) {
    return AppDesktopBackdropShell(
      background: ColoredBox(color: context.colors.background.window),
      sidebar: const AppMainSidebar(),
      pane: _SettingsSeedPhrasePane(
        onBeforeNavigateBack: () {},
        child: _SeedPhraseRevealView(
          mnemonic: mnemonic,
          bip39Passphrase: bip39Passphrase,
          birthdayHeight: birthdayHeight,
          birthdayBlockTime: birthdayBlockTime,
          birthdayHeightLoading: false,
          birthdayDateLoading: false,
          errorText: null,
          phraseCopied: false,
          bip39PassphraseCopied: false,
          birthdayDateCopied: false,
          birthdayHeightCopied: false,
          onCopyPressed: _noopPreviewCopy,
          onCopyBip39PassphrasePressed: _noopPreviewCopy,
          onCopyBirthdayDatePressed: _noopPreviewCopy,
          onCopyBirthdayHeightPressed: _noopPreviewCopy,
        ),
      ),
    );
  }
}

Future<void> _noopPreviewCopy() async {}

enum _SettingsSeedPhraseStage { intro, password, reveal }

enum _SeedPhraseCopyTarget {
  phrase,
  bip39Passphrase,
  birthdayDate,
  birthdayHeight,
}

enum _SeedPhraseUnavailable { account, hardware, secret }

class _SeedPhraseUnavailableException implements Exception {
  const _SeedPhraseUnavailableException(this.reason);

  final _SeedPhraseUnavailable reason;
}

class _SettingsSeedPhraseScreenState
    extends ConsumerState<SettingsSeedPhraseScreen> {
  final _passwordController = TextEditingController();
  bool _isSubmitting = false;
  bool _savingBackup = false;
  String? _backupError;
  _SettingsSeedPhraseStage _stage = _SettingsSeedPhraseStage.password;
  String? _passwordError;
  String? _mnemonic;
  String? _bip39Passphrase;
  int? _birthdayHeight;
  int? _birthdayBlockTime;
  bool _isBirthdayHeightLoading = false;
  bool _isBirthdayDateLoading = false;
  int _birthdayLoadGeneration = 0;
  int _secretRequestGeneration = 0;
  String? _revealError;
  _SeedPhraseCopyTarget? _copiedTarget;
  Timer? _copyResetTimer;

  String? get _passwordPolicyMessage =>
      validateWalletPassword(context.l10n, _passwordController.text);

  bool get _canSubmit =>
      !_isSubmitting && isWalletPasswordValid(_passwordController.text);

  @override
  void initState() {
    super.initState();
    if (widget.showBackupIntro) _stage = _SettingsSeedPhraseStage.intro;
  }

  @override
  void dispose() {
    _clearSensitiveState();
    _passwordController.dispose();
    super.dispose();
  }

  void _clearSensitiveState({String? passwordError}) {
    _secretRequestGeneration++;
    _copyResetTimer?.cancel();
    _birthdayLoadGeneration++;
    _passwordController.clear();
    _isSubmitting = false;
    _stage = _SettingsSeedPhraseStage.password;
    _passwordError = passwordError;
    _mnemonic = null;
    _bip39Passphrase = null;
    _birthdayHeight = null;
    _birthdayBlockTime = null;
    _isBirthdayHeightLoading = false;
    _isBirthdayDateLoading = false;
    _revealError = null;
    _copiedTarget = null;
    _backupError = null;
  }

  void _handleTargetAccountChanged() {
    if (_stage == _SettingsSeedPhraseStage.password &&
        !_isSubmitting &&
        _mnemonic == null) {
      return;
    }

    setState(() {
      _clearSensitiveState(
        passwordError: context.l10n.settingsAccountChangedPassword,
      );
    });
  }

  AccountInfo? _targetAccount(AccountState? accountState) {
    if (accountState == null) return null;
    final requestedUuid = widget.accountUuid;
    if (requestedUuid == null) return accountState.activeAccount;
    for (final account in accountState.accounts) {
      if (account.uuid == requestedUuid) return account;
    }
    return null;
  }

  bool _targetAccountChanged(String expectedAccountUuid) {
    final accountState = ref.read(accountProvider).value;
    final targetAccount = _targetAccount(accountState);
    return targetAccount?.uuid != expectedAccountUuid;
  }

  void _handlePasswordChanged() {
    if (_passwordError == null) {
      setState(() {});
      return;
    }
    setState(() {
      _passwordError = null;
    });
  }

  Future<void> _submitPassword() async {
    final policyError = _passwordPolicyMessage;
    if (_isSubmitting) return;
    if (!isWalletPasswordValid(_passwordController.text)) {
      if (policyError == null) return;
      setState(() {
        _passwordError = policyError;
      });
      return;
    }

    setState(() {
      _isSubmitting = true;
      _passwordError = null;
      _revealError = null;
    });
    final requestGeneration = ++_secretRequestGeneration;

    try {
      final accountState = ref.read(accountProvider).value;
      final targetAccount = _targetAccount(accountState);
      if (targetAccount == null) {
        throw const _SeedPhraseUnavailableException(
          _SeedPhraseUnavailable.account,
        );
      }
      final targetAccountUuid = targetAccount.uuid;
      final secretGuard = LinuxSecretOperationGuard(
        store: ref.read(linuxSecretOperationStoreProvider),
        coordinator: ref.read(linuxKeyringCoordinatorProvider),
        isRequestCurrent: () =>
            mounted && requestGeneration == _secretRequestGeneration,
        readAccounts: () => ref.read(accountProvider).value,
        accountUuid: targetAccountUuid,
        trackActiveAccount: widget.accountUuid == null,
      );

      final isValid = await ref
          .read(appSecurityProvider.notifier)
          .confirmPassword(_passwordController.text);
      secretGuard.check();
      if (!isValid) {
        if (!mounted) return;
        setState(() {
          _passwordError = context.l10n.passwordIncorrect;
          _isSubmitting = false;
        });
        return;
      }

      if (_targetAccountChanged(targetAccountUuid)) {
        if (!mounted) return;
        setState(() {
          _clearSensitiveState(
            passwordError: context.l10n.settingsAccountChangedPassword,
          );
        });
        return;
      }

      if (targetAccount.isHardware) {
        throw const _SeedPhraseUnavailableException(
          _SeedPhraseUnavailable.hardware,
        );
      }

      final secret = await ref
          .read(accountProvider.notifier)
          .getSoftwareWalletSecretForAccount(targetAccountUuid);
      secretGuard.check();
      final mnemonic = secret?.mnemonic;
      if (mnemonic == null || mnemonic.isEmpty) {
        throw const _SeedPhraseUnavailableException(
          _SeedPhraseUnavailable.secret,
        );
      }

      if (!mounted) return;
      if (_targetAccountChanged(targetAccountUuid)) {
        setState(() {
          _clearSensitiveState(
            passwordError: context.l10n.settingsAccountChangedPassword,
          );
        });
        return;
      }

      final birthdayLoadGeneration = _birthdayLoadGeneration + 1;
      setState(() {
        _mnemonic = mnemonic;
        _bip39Passphrase = secret!.hasBip39Passphrase
            ? secret.bip39Passphrase
            : null;
        _birthdayHeight = null;
        _birthdayBlockTime = null;
        _isBirthdayHeightLoading = true;
        _isBirthdayDateLoading = true;
        _birthdayLoadGeneration = birthdayLoadGeneration;
        _stage = _SettingsSeedPhraseStage.reveal;
        _isSubmitting = false;
        _copiedTarget = null;
      });
      unawaited(
        _loadBirthdayHeightForReveal(targetAccountUuid, birthdayLoadGeneration),
      );
    } on SecureStorageSessionChangedException {
      if (!mounted || requestGeneration != _secretRequestGeneration) return;
      setState(() {
        _clearSensitiveState(
          passwordError: context.l10n.settingsWalletSessionChanged,
        );
      });
    } on _SeedPhraseUnavailableException catch (e) {
      if (!mounted) return;
      final l10n = context.l10n;
      setState(() {
        _revealError = switch (e.reason) {
          _SeedPhraseUnavailable.account => l10n.settingsAccountUnavailable,
          _SeedPhraseUnavailable.hardware =>
            l10n.settingsSeedUnavailableHardware,
          _SeedPhraseUnavailable.secret => l10n.settingsSeedUnavailableAccount,
        };
        _stage = _SettingsSeedPhraseStage.reveal;
        _isSubmitting = false;
      });
    } catch (e, st) {
      log('SettingsSeedPhraseScreen._submitPassword: ERROR: $e\n$st');
      if (!mounted) return;
      setState(() {
        _revealError = context.l10n.settingsSeedLoadFailed;
        _stage = _SettingsSeedPhraseStage.reveal;
        _isSubmitting = false;
      });
    }
  }

  bool _canApplyBirthdayLoad(String targetAccountUuid, int generation) {
    if (!mounted) return false;
    if (_birthdayLoadGeneration != generation) return false;
    if (_stage != _SettingsSeedPhraseStage.reveal || _mnemonic == null) {
      return false;
    }
    return !_targetAccountChanged(targetAccountUuid);
  }

  Future<void> _loadBirthdayHeightForReveal(
    String targetAccountUuid,
    int generation,
  ) async {
    try {
      final height = await _loadBirthdayHeight(targetAccountUuid);
      if (!_canApplyBirthdayLoad(targetAccountUuid, generation)) return;
      setState(() {
        _birthdayHeight = height;
        _isBirthdayHeightLoading = false;
        _isBirthdayDateLoading = true;
      });
      unawaited(
        _loadBirthdayDateForReveal(targetAccountUuid, generation, height),
      );
    } catch (e, st) {
      log('SettingsSeedPhraseScreen._loadBirthdayHeight: ERROR: $e\n$st');
      if (!_canApplyBirthdayLoad(targetAccountUuid, generation)) return;
      setState(() {
        _birthdayHeight = null;
        _birthdayBlockTime = null;
        _isBirthdayHeightLoading = false;
        _isBirthdayDateLoading = false;
      });
    }
  }

  Future<void> _loadBirthdayDateForReveal(
    String targetAccountUuid,
    int generation,
    int height,
  ) async {
    try {
      final blockTime = await _loadBirthdayBlockTime(
        height,
      ).timeout(const Duration(seconds: 10));
      if (!_canApplyBirthdayLoad(targetAccountUuid, generation)) return;
      setState(() {
        _birthdayBlockTime = blockTime > 0 ? blockTime : null;
        _isBirthdayDateLoading = false;
      });
    } catch (e, st) {
      log('SettingsSeedPhraseScreen._loadBirthdayDate: ERROR: $e\n$st');
      if (!_canApplyBirthdayLoad(targetAccountUuid, generation)) return;
      setState(() {
        _birthdayBlockTime = null;
        _isBirthdayDateLoading = false;
      });
    }
  }

  Future<int> _loadBirthdayHeight(String targetAccountUuid) async {
    final loader = widget.birthdayHeightLoader;
    if (loader != null) return loader(targetAccountUuid);
    final dbPath = await getWalletDbPath();
    final endpoint = ref.read(rpcEndpointProvider);
    final height = await rust_sync.getExportBirthdayHeight(
      dbPath: dbPath,
      network: endpoint.networkName,
      accountUuid: targetAccountUuid,
    );
    return height.toInt();
  }

  Future<int> _loadBirthdayBlockTime(int height) async {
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
        );
    return blockTime.toInt();
  }

  Future<void> _copyMnemonic() async {
    final mnemonic = _mnemonic;
    if (mnemonic == null || mnemonic.isEmpty) return;
    await SensitiveClipboard.copyText(mnemonic);
    _markCopied(_SeedPhraseCopyTarget.phrase);
  }

  Future<void> _copyBip39Passphrase() async {
    final passphrase = _bip39Passphrase;
    if (passphrase == null || passphrase.isEmpty) return;
    await SensitiveClipboard.copyText(passphrase);
    _markCopied(_SeedPhraseCopyTarget.bip39Passphrase);
  }

  Future<void> _copyBirthdayDate() async {
    final blockTime = _birthdayBlockTime;
    if (blockTime == null || blockTime <= 0) return;
    final localeName = context.l10n.localeName;
    await Clipboard.setData(
      ClipboardData(text: _formatBirthdayDate(blockTime, localeName)),
    );
    _markCopied(_SeedPhraseCopyTarget.birthdayDate);
  }

  Future<void> _copyBirthdayHeight() async {
    final height = _birthdayHeight;
    if (height == null || height <= 0) return;
    await Clipboard.setData(ClipboardData(text: height.toString()));
    _markCopied(_SeedPhraseCopyTarget.birthdayHeight);
  }

  void _markCopied(_SeedPhraseCopyTarget target) {
    if (!mounted) return;
    _copyResetTimer?.cancel();
    setState(() {
      _copiedTarget = target;
    });
    _copyResetTimer = Timer(const Duration(seconds: 2), () {
      if (!mounted) return;
      setState(() {
        _copiedTarget = null;
      });
    });
  }

  Future<void> _saveBackup(String uuid, {required bool snooze}) async {
    if (_savingBackup) return;
    final lease = ref.read(externalActionGuardProvider.notifier).tryProtect();
    if (lease == null) return;
    try {
      setState(() {
        _savingBackup = true;
        _backupError = null;
      });
      final accounts = ref.read(accountProvider.notifier);
      if (snooze) {
        await accounts.snoozeBackupReminder(uuid);
      } else {
        await accounts.markBackedUp(uuid);
      }
      if (!mounted) return;
      setState(() {
        _savingBackup = false;
        _clearSensitiveState();
      });
      if (widget.showBackupIntro || !context.canPop()) {
        context.go('/home');
      } else {
        context.pop();
      }
    } catch (error, stack) {
      log('SettingsSeedPhraseScreen._saveBackup: $error\n$stack');
      if (mounted) {
        setState(() {
          _savingBackup = false;
          _backupError = context.l10n.settingsSeedBackupSaveFailed;
        });
      }
    } finally {
      lease.release();
    }
  }

  Widget _buildBackupIntro() => const Align(
    alignment: Alignment.topCenter,
    child: SingleChildScrollView(
      child: SizedBox(
        width: _seedPhraseCardWidth,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _SeedPhraseHeading(),
            SizedBox(height: AppSpacing.sm),
            SecretPassphraseRevealWarningCard(
              minHeight: _SeedWordsCard.standardHeight,
              borderRadius: AppRadii.large,
            ),
          ],
        ),
      ),
    ),
  );

  Widget? _buildBackupActions(AccountInfo? account) {
    final isIntro = _stage == _SettingsSeedPhraseStage.intro;
    final isPending = account?.setupPending == true && !account!.isHardware;
    if (!isIntro &&
        (_stage != _SettingsSeedPhraseStage.reveal ||
            _mnemonic == null ||
            !isPending)) {
      return null;
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_backupError != null) ...[
          Text(
            _backupError!,
            textAlign: TextAlign.center,
            style: AppTypography.bodyMedium.copyWith(
              color: context.colors.text.destructive,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
        ],
        if (isIntro) ...[
          AppButton(
            key: const ValueKey('desktop_seed_backup_intro_continue'),
            minWidth: 196,
            onPressed:
                _savingBackup ||
                    !ref.watch(externalActionGuardProvider).canProtect
                ? null
                : () => setState(
                    () => _stage = _SettingsSeedPhraseStage.password,
                  ),
            child: Text(context.l10n.commonContinue),
          ),
          if (isPending) ...[
            const SizedBox(height: AppSpacing.xs),
            AppButton(
              key: const ValueKey('desktop_seed_backup_remind_later'),
              variant: AppButtonVariant.ghost,
              minWidth: 196,
              onPressed:
                  _savingBackup ||
                      !ref.watch(externalActionGuardProvider).canProtect
                  ? null
                  : () => _saveBackup(account.uuid, snooze: true),
              child: Text(context.l10n.settingsSeedRemindLater),
            ),
          ],
        ] else
          AppButton(
            key: const ValueKey('desktop_seed_backed_up'),
            minWidth: 196,
            onPressed:
                _savingBackup ||
                    !ref.watch(externalActionGuardProvider).canProtect
                ? null
                : () => _saveBackup(account!.uuid, snooze: false),
            child: Text(context.l10n.settingsSeedWrittenDown),
          ),
      ],
    );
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

    final account = _targetAccount(ref.watch(accountProvider).value);
    return PopScope(
      canPop: !ref
          .watch(externalActionGuardProvider)
          .blocks(ExternalAction.navigation),
      child: AppDesktopBackdropShell(
        background: _stage == _SettingsSeedPhraseStage.reveal
            ? ColoredBox(color: context.colors.background.window)
            : const SettingsPaneBackdrop(art: SettingsBackdropArt.castle),
        sidebar: const AppMainSidebar(),
        pane: SensitivePrivacyOverlay(
          sensitiveContentVisible:
              _stage == _SettingsSeedPhraseStage.reveal && _mnemonic != null,
          controller: widget.privacyOverlayController,
          child: _SettingsSeedPhrasePane(
            onBeforeNavigateBack: () => _clearSensitiveState(),
            bottomActions: _buildBackupActions(account),
            compactBottomSpacing:
                _backupError != null &&
                _stage == _SettingsSeedPhraseStage.reveal,
            child: switch (_stage) {
              _SettingsSeedPhraseStage.intro => _buildBackupIntro(),
              _SettingsSeedPhraseStage.password => Center(
                child: ConfirmAccessCard(
                  subtitle: context.l10n.settingsSeedPasswordSubtitle,
                  controller: _passwordController,
                  errorText: _passwordError ?? _passwordPolicyMessage,
                  isSubmitting: _isSubmitting,
                  canSubmit: _canSubmit,
                  onChanged: _handlePasswordChanged,
                  onSubmit: _submitPassword,
                ),
              ),
              _SettingsSeedPhraseStage.reveal => Align(
                alignment: account?.setupPending == true && !account!.isHardware
                    ? Alignment.topCenter
                    : Alignment.center,
                child: SingleChildScrollView(
                  child: _SeedPhraseRevealView(
                    mnemonic: _mnemonic,
                    bip39Passphrase: _bip39Passphrase,
                    birthdayHeight: _birthdayHeight,
                    birthdayBlockTime: _birthdayBlockTime,
                    birthdayHeightLoading: _isBirthdayHeightLoading,
                    birthdayDateLoading: _isBirthdayDateLoading,
                    errorText: _revealError,
                    phraseCopied: _copiedTarget == _SeedPhraseCopyTarget.phrase,
                    bip39PassphraseCopied:
                        _copiedTarget == _SeedPhraseCopyTarget.bip39Passphrase,
                    birthdayDateCopied:
                        _copiedTarget == _SeedPhraseCopyTarget.birthdayDate,
                    birthdayHeightCopied:
                        _copiedTarget == _SeedPhraseCopyTarget.birthdayHeight,
                    onCopyPressed: _copyMnemonic,
                    onCopyBip39PassphrasePressed: _copyBip39Passphrase,
                    onCopyBirthdayDatePressed: _copyBirthdayDate,
                    onCopyBirthdayHeightPressed: _copyBirthdayHeight,
                  ),
                ),
              ),
            },
          ),
        ),
      ),
    );
  }
}

class _SettingsSeedPhrasePane extends StatelessWidget {
  const _SettingsSeedPhrasePane({
    required this.onBeforeNavigateBack,
    required this.child,
    this.bottomActions,
    this.compactBottomSpacing = false,
  });

  final VoidCallback onBeforeNavigateBack;
  final Widget child;
  final Widget? bottomActions;
  final bool compactBottomSpacing;

  @override
  Widget build(BuildContext context) {
    return SizedBox.expand(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ExternalActionNavigationGuard(
            child: AppPaneToolbar(
              backLinkMinWidth: 60,
              onBeforeNavigate: onBeforeNavigateBack,
            ),
          ),
          Expanded(
            child: Padding(
              // Use the footer's outer spacing for retry feedback before
              // reducing the viewport available to the recovery cards.
              padding: EdgeInsets.fromLTRB(
                AppSpacing.md,
                0,
                AppSpacing.md,
                compactBottomSpacing ? AppSpacing.xs : AppSpacing.md,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: child),
                  if (bottomActions != null)
                    Padding(
                      padding: EdgeInsets.only(
                        top: compactBottomSpacing
                            ? AppSpacing.xs
                            : AppSpacing.sm,
                      ),
                      child: bottomActions,
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

const _seedPhraseCardWidth = 396.0;

List<BoxShadow> _seedCardShadows(Color color) => [
  BoxShadow(color: color, blurRadius: 0.5),
  BoxShadow(color: color, offset: const Offset(0, 2), blurRadius: 2),
  BoxShadow(color: color, offset: const Offset(0, 1), blurRadius: 1),
  BoxShadow(color: color, blurRadius: 0.5),
];

class _SeedPhraseRevealView extends StatelessWidget {
  const _SeedPhraseRevealView({
    required this.mnemonic,
    required this.bip39Passphrase,
    required this.birthdayHeight,
    required this.birthdayBlockTime,
    required this.birthdayHeightLoading,
    required this.birthdayDateLoading,
    required this.errorText,
    required this.phraseCopied,
    required this.bip39PassphraseCopied,
    required this.birthdayDateCopied,
    required this.birthdayHeightCopied,
    required this.onCopyPressed,
    required this.onCopyBip39PassphrasePressed,
    required this.onCopyBirthdayDatePressed,
    required this.onCopyBirthdayHeightPressed,
  });

  final String? mnemonic;
  final String? bip39Passphrase;
  final int? birthdayHeight;
  final int? birthdayBlockTime;
  final bool birthdayHeightLoading;
  final bool birthdayDateLoading;
  final String? errorText;
  final bool phraseCopied;
  final bool bip39PassphraseCopied;
  final bool birthdayDateCopied;
  final bool birthdayHeightCopied;
  final Future<void> Function() onCopyPressed;
  final Future<void> Function() onCopyBip39PassphrasePressed;
  final Future<void> Function() onCopyBirthdayDatePressed;
  final Future<void> Function() onCopyBirthdayHeightPressed;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const _SeedPhraseHeading(),
          const SizedBox(height: AppSpacing.sm),
          if (errorText == null && mnemonic != null) ...[
            _SeedWordsCard(
              words: mnemonic!.split(' '),
              bip39Passphrase: bip39Passphrase,
              phraseCopied: phraseCopied,
              bip39PassphraseCopied: bip39PassphraseCopied,
              onCopyPressed: onCopyPressed,
              onCopyBip39PassphrasePressed: onCopyBip39PassphrasePressed,
            ),
            const SizedBox(height: AppSpacing.s),
            _SeedBirthdayCard(
              birthdayHeight: birthdayHeight,
              birthdayBlockTime: birthdayBlockTime,
              birthdayHeightLoading: birthdayHeightLoading,
              birthdayDateLoading: birthdayDateLoading,
              birthdayDateCopied: birthdayDateCopied,
              birthdayHeightCopied: birthdayHeightCopied,
              onCopyBirthdayDatePressed: onCopyBirthdayDatePressed,
              onCopyBirthdayHeightPressed: onCopyBirthdayHeightPressed,
            ),
          ] else
            _SeedPhraseErrorCard(
              message: errorText ?? context.l10n.settingsSeedUnavailableAccount,
            ),
        ],
      ),
    );
  }
}

class _SeedPhraseHeading extends StatelessWidget {
  const _SeedPhraseHeading();

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          context.l10n.secretPassphraseTitle,
          textAlign: TextAlign.center,
          style: AppTypography.headlineLarge.copyWith(
            color: colors.text.accent,
          ),
        ),
        const SizedBox(height: AppSpacing.s),
        Text(
          context.l10n.settingsSeedHeadingSubtitle,
          textAlign: TextAlign.center,
          style: AppTypography.labelLarge.copyWith(
            color: colors.text.accent,
            height: 18 / 14,
            letterSpacing: -0.14,
          ),
        ),
      ],
    );
  }
}

class _SeedWordsCard extends StatelessWidget {
  const _SeedWordsCard({
    required this.words,
    required this.bip39Passphrase,
    required this.phraseCopied,
    required this.bip39PassphraseCopied,
    required this.onCopyPressed,
    required this.onCopyBip39PassphrasePressed,
  });

  final List<String> words;
  final String? bip39Passphrase;
  final bool phraseCopied;
  final bool bip39PassphraseCopied;
  final Future<void> Function() onCopyPressed;
  final Future<void> Function() onCopyBip39PassphrasePressed;

  static const _headerHeight = 32.0;
  static const _padding = EdgeInsets.fromLTRB(
    AppSpacing.sm,
    AppSpacing.sm,
    AppSpacing.sm,
    AppSpacing.md,
  );

  // Reserve the existing 24-word card before authentication, without loading
  // any wallet secret. The revealed grid keeps its original sizing.
  static const standardHeight =
      AppSpacing.sm +
      AppSpacing.md +
      _headerHeight +
      AppSpacing.s +
      8 * _SeedWordCell.height +
      7 * AppSpacing.xxs;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final cardTextColor = colors.text.homeCard;
    final passphrase = bip39Passphrase;
    final hasPassphrase = passphrase != null && passphrase.isNotEmpty;

    final seedCard = Container(
      width: _seedPhraseCardWidth,
      padding: _padding,
      decoration: BoxDecoration(
        color: colors.background.homeCard,
        borderRadius: BorderRadius.circular(AppRadii.large),
        boxShadow: hasPassphrase
            ? null
            : _seedCardShadows(colors.shadows.subtle),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: _headerHeight,
            child: Row(
              children: [
                AppIcon(
                  AppIcons.key,
                  size: AppIconSize.medium,
                  color: cardTextColor,
                ),
                const SizedBox(width: AppSpacing.xxs),
                Expanded(
                  child: Text(
                    context.l10n.secretPassphraseTitle,
                    style: AppTypography.bodyLarge.copyWith(
                      color: cardTextColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                AppButton(
                  key: const ValueKey('settings_seed_phrase_copy_button'),
                  onPressed: () {
                    onCopyPressed();
                  },
                  variant: AppButtonVariant.secondary,
                  size: AppButtonSize.mediumLarge,
                  height: 24,
                  minWidth: 52,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.xxs,
                  ),
                  child: Text(
                    phraseCopied
                        ? context.l10n.commonCopied
                        : context.l10n.commonCopy,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.s),
          SensitiveSemantics(
            child: _SeedWordTable(words: words, textColor: cardTextColor),
          ),
        ],
      ),
    );

    if (!hasPassphrase) return seedCard;

    return SizedBox(
      width: _seedPhraseCardWidth,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 96,
            child: _Bip39PassphraseFooter(
              passphrase: passphrase,
              copied: bip39PassphraseCopied,
              onCopyPressed: onCopyBip39PassphrasePressed,
            ),
          ),
          Padding(padding: const EdgeInsets.only(bottom: 56), child: seedCard),
        ],
      ),
    );
  }
}

class _SeedWordTable extends StatelessWidget {
  const _SeedWordTable({required this.words, required this.textColor});

  final List<String> words;
  final Color textColor;

  @override
  Widget build(BuildContext context) {
    final rowCount = (words.length + 2) ~/ 3;

    return Column(
      children: [
        for (var rowIndex = 0; rowIndex < rowCount; rowIndex++) ...[
          Row(
            children: [
              for (var columnIndex = 0; columnIndex < 3; columnIndex++) ...[
                Expanded(
                  child: Builder(
                    builder: (context) {
                      final wordIndex = rowIndex * 3 + columnIndex;
                      if (wordIndex >= words.length) {
                        return const SizedBox(height: _SeedWordCell.height);
                      }
                      return _SeedWordCell(
                        key: ValueKey(
                          'settings_seed_phrase_word_${wordIndex + 1}',
                        ),
                        index: wordIndex + 1,
                        word: words[wordIndex],
                        textColor: textColor,
                      );
                    },
                  ),
                ),
                if (columnIndex < 2) const SizedBox(width: AppSpacing.xs),
              ],
            ],
          ),
          if (rowIndex < rowCount - 1) const SizedBox(height: AppSpacing.xxs),
        ],
      ],
    );
  }
}

class _SeedWordCell extends StatelessWidget {
  const _SeedWordCell({
    required this.index,
    required this.word,
    required this.textColor,
    super.key,
  });

  static const height = 33.0;
  static const _underlineLeft = 22.5;
  static const _underlineBottom = 1.5;
  static const _underlineWidth = 87.0;
  static const _underlineHeight = 1.0;

  final int index;
  final String word;
  final Color textColor;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: Stack(
        children: [
          Positioned(
            key: ValueKey('settings_seed_phrase_underline_$index'),
            left: _underlineLeft,
            bottom: _underlineBottom,
            width: _underlineWidth,
            height: _underlineHeight,
            child: ColoredBox(color: textColor.withValues(alpha: 0.2)),
          ),
          Positioned.fill(
            child: Row(
              children: [
                SizedBox(
                  width: 18,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Text(
                      index.toString().padLeft(2, '0'),
                      maxLines: 1,
                      softWrap: false,
                      textAlign: TextAlign.right,
                      style: AppTypography.labelMedium.copyWith(
                        color: textColor.withValues(alpha: 0.6),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: Text(
                    word,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.labelLarge.copyWith(color: textColor),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Bip39PassphraseFooter extends StatelessWidget {
  const _Bip39PassphraseFooter({
    required this.passphrase,
    required this.copied,
    required this.onCopyPressed,
  });

  final String passphrase;
  final bool copied;
  final Future<void> Function() onCopyPressed;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      key: const ValueKey('settings_bip39_passphrase_footer'),
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: colors.background.ground,
        borderRadius: const BorderRadius.only(
          bottomLeft: Radius.circular(AppRadii.large),
          bottomRight: Radius.circular(AppRadii.large),
        ),
        boxShadow: _seedCardShadows(colors.shadows.subtle),
      ),
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Row(
          children: [
            Expanded(
              child: SensitiveSemantics(
                child: Text(
                  context.l10n.bip39PassphraseValue(passphrase),
                  key: const ValueKey('settings_bip39_passphrase_value'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.labelLarge.copyWith(
                    color: colors.text.accent,
                  ),
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            Semantics(
              button: true,
              label: copied
                  ? context.l10n.settingsBip39PassphraseCopied
                  : context.l10n.settingsBip39PassphraseCopy,
              excludeSemantics: true,
              child: AppButton(
                key: const ValueKey('settings_bip39_passphrase_copy_button'),
                onPressed: () {
                  onCopyPressed();
                },
                variant: AppButtonVariant.ghost,
                size: AppButtonSize.mediumLarge,
                height: 24,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.xxs,
                ),
                child: Text(
                  copied ? context.l10n.commonCopied : context.l10n.commonCopy,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SeedBirthdayCard extends StatelessWidget {
  const _SeedBirthdayCard({
    required this.birthdayHeight,
    required this.birthdayBlockTime,
    required this.birthdayHeightLoading,
    required this.birthdayDateLoading,
    required this.birthdayDateCopied,
    required this.birthdayHeightCopied,
    required this.onCopyBirthdayDatePressed,
    required this.onCopyBirthdayHeightPressed,
  });

  final int? birthdayHeight;
  final int? birthdayBlockTime;
  final bool birthdayHeightLoading;
  final bool birthdayDateLoading;
  final bool birthdayDateCopied;
  final bool birthdayHeightCopied;
  final Future<void> Function() onCopyBirthdayDatePressed;
  final Future<void> Function() onCopyBirthdayHeightPressed;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final blockTime = birthdayBlockTime;
    final birthdayDate = blockTime == null || blockTime <= 0
        ? '-'
        : _formatBirthdayDate(blockTime, context.l10n.localeName);
    final birthdayHeightText = birthdayHeight == null || birthdayHeight! <= 0
        ? '-'
        : birthdayHeight.toString();

    return Container(
      width: _seedPhraseCardWidth,
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: colors.background.ground,
        borderRadius: BorderRadius.circular(AppRadii.large),
        boxShadow: _seedCardShadows(colors.shadows.subtle),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _SeedBirthdayRow(
            icon: AppIcons.calendar,
            label: context.l10n.settingsBirthdayDate,
            value: birthdayDate,
            loading: birthdayDateLoading,
            copied: birthdayDateCopied,
            onCopyPressed:
                birthdayDateLoading || blockTime == null || blockTime <= 0
                ? null
                : () {
                    onCopyBirthdayDatePressed();
                  },
          ),
          const SizedBox(height: AppSpacing.s),
          _SeedBirthdayRow(
            icon: AppIcons.block,
            label: context.l10n.settingsBirthdayBlockHeight,
            value: birthdayHeightText,
            loading: birthdayHeightLoading,
            copied: birthdayHeightCopied,
            onCopyPressed:
                birthdayHeightLoading ||
                    birthdayHeight == null ||
                    birthdayHeight! <= 0
                ? null
                : () {
                    onCopyBirthdayHeightPressed();
                  },
          ),
        ],
      ),
    );
  }
}

class _SeedBirthdayRow extends StatelessWidget {
  const _SeedBirthdayRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.loading,
    required this.copied,
    required this.onCopyPressed,
  });

  final String icon;
  final String label;
  final String value;
  final bool loading;
  final bool copied;
  final VoidCallback? onCopyPressed;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SizedBox(
      height: 18,
      child: Row(
        children: [
          AppIcon(icon, size: AppIconSize.medium, color: colors.icon.muted),
          const SizedBox(width: AppSpacing.xxs),
          Expanded(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.labelMedium.copyWith(
                color: colors.text.primary,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (loading)
            AppIcon(
              AppIcons.loader,
              size: AppIconSize.medium,
              color: colors.icon.muted,
            )
          else ...[
            Text(
              value,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.labelMedium.copyWith(
                color: colors.text.primary,
              ),
            ),
            if (onCopyPressed != null) ...[
              const SizedBox(width: AppSpacing.xxs),
              Semantics(
                button: true,
                label: copied
                    ? context.l10n.settingsCopyLabelCopied(label)
                    : context.l10n.settingsCopyLabel(label),
                excludeSemantics: true,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onCopyPressed,
                  child: SizedBox.square(
                    dimension: 18,
                    child: Center(
                      child: AppIcon(
                        copied ? AppIcons.check : AppIcons.copy,
                        size: AppIconSize.medium,
                        color: colors.icon.muted,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

String _formatBirthdayDate(int blockTime, String localeName) {
  if (blockTime <= 0) return '-';
  final value = DateTime.fromMillisecondsSinceEpoch(
    blockTime * 1000,
    isUtc: true,
  ).toLocal();
  return DateFormat.yMMMMd(localeName).format(value);
}

class _SeedPhraseErrorCard extends StatelessWidget {
  const _SeedPhraseErrorCard({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return Container(
      width: _seedPhraseCardWidth,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.base,
      ),
      decoration: BoxDecoration(
        color: colors.background.ground,
        borderRadius: BorderRadius.circular(AppRadii.large),
        boxShadow: _seedCardShadows(colors.shadows.subtle),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppIcon(
            AppIcons.warning,
            size: AppIconSize.large,
            color: colors.icon.destructive,
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            message,
            textAlign: TextAlign.center,
            style: AppTypography.bodyMedium.copyWith(color: colors.text.accent),
          ),
        ],
      ),
    );
  }
}

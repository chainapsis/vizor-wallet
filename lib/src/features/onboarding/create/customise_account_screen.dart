import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app_bootstrap.dart';
import '../../../core/l10n/l10n.dart';
import '../import/desktop_import_navigation.dart';
import '../../../core/input/app_password_input_source.dart';
import '../../../../main.dart' show log;
import '../../../core/account_name_policy.dart';
import '../../../core/storage/linux_keyring_coordinator.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_pane_modal_overlay.dart';
import '../../../core/widgets/app_profile_picture.dart';
import '../../../core/widgets/app_profile_picture_picker_modal.dart';
import '../../../providers/app_security_provider.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/router_refresh_provider.dart';
import '../import/import_split_view.dart';
import '../keystone/keystone_onboarding_flow.dart';
import '../ledger/ledger_connect_screen.dart';
import '../shared/customise_account_mutation.dart';
import '../shared/onboarding_chrome.dart' show OnboardingPaneChrome;
import '../shared/onboarding_error_messages.dart';
import '../shared/onboarding_flow_args.dart';
import '../shared/account_persona_draft.dart';
import '../shared/account_persona_randomise_button.dart';
import 'onboarding_split_view.dart';
import '../../payment_links/services/gift_claim_setup_coordinator.dart';
import '../../payment_links/widgets/desktop_gift_setup_shell.dart';

typedef CustomiseAccountFinishCallback =
    Future<void> Function(String accountName, String profilePictureId);

class CustomiseAccountScreen extends ConsumerStatefulWidget {
  const CustomiseAccountScreen({
    required this.args,
    this.onFinish,
    this.random,
    this.initialPersona,
    this.continueToSecurity = false,
    super.key,
  }) : ledgerPresentation = false,
       ledgerBackTarget = null,
       giftPresentation = false,
       giftConfiguresPassword = false;

  const CustomiseAccountScreen.ledger({
    required this.onFinish,
    required this.ledgerBackTarget,
    this.random,
    this.initialPersona,
    this.continueToSecurity = false,
    super.key,
  }) : args = null,
       ledgerPresentation = true,
       giftPresentation = false,
       giftConfiguresPassword = false;

  const CustomiseAccountScreen.gift({
    required this.onFinish,
    required bool configuresPassword,
    OnboardingBackTarget? backTarget,
    this.random,
    this.initialPersona,
    this.continueToSecurity = false,
    super.key,
  }) : args = null,
       ledgerPresentation = false,
       ledgerBackTarget = backTarget,
       giftPresentation = true,
       giftConfiguresPassword = configuresPassword;

  final AccountPersona? initialPersona;
  final bool continueToSecurity;
  final bool giftPresentation;
  final bool giftConfiguresPassword;
  final CustomiseAccountArgs? args;

  /// Optional preview/test seam. Production routes leave this null and use the
  /// account + password transaction owned by this screen.
  final CustomiseAccountFinishCallback? onFinish;
  final bool ledgerPresentation;
  final OnboardingBackTarget? ledgerBackTarget;

  /// Optional entropy source for deterministic previews and tests.
  final Random? random;

  @override
  ConsumerState<CustomiseAccountScreen> createState() =>
      _CustomiseAccountScreenState();
}

enum _FinishPhase { idle, stoppingSync, creatingWallet, recoveringSetup }

class _CustomiseAccountScreenState
    extends ConsumerState<CustomiseAccountScreen> {
  late final AccountPersonaDraft _persona;
  var _finishPhase = _FinishPhase.idle;
  OnboardingSubmitError? _submitError;
  var _showProfilePicturePicker = false;
  var _requiresSetupRecovery = false;

  String get _normalizedName =>
      normalizeAccountName(_persona.nameController.text);
  int get _nameLength =>
      accountNameCharacterLength(_persona.nameController.text);
  bool get _nameValid => isAccountNameLengthValid(_persona.nameController.text);
  bool get _isSubmitting => _finishPhase != _FinishPhase.idle;
  bool get _canFinish =>
      !_isSubmitting && (_requiresSetupRecovery || _nameValid);

  String? get _nameMessage {
    if (_submitError != null) return _submitError!.resolve(context.l10n);
    return _nameLength > kAccountNameMaxCharacters
        ? context.l10n.accountNameTooLong
        : null;
  }

  @override
  void initState() {
    super.initState();
    _persona = AccountPersonaDraft(
      random: widget.random,
      initialPersona: widget.initialPersona ?? widget.args?.setupArgs.persona,
      initialName:
          widget.args?.setupArgs.vaultAccountDraft?.suggestedAccountName,
    );
  }

  @override
  void dispose() {
    _persona.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_canFinish) return;
    if (_requiresSetupRecovery) {
      await _retryInterruptedSetup();
      return;
    }
    final args = widget.args;
    if (args != null &&
        args.pendingPassword == null &&
        !ref.read(appSecurityProvider).isPasswordConfigured &&
        widget.onFinish == null) {
      final setup = args.setupArgs.withPersona(
        AccountPersona(
          name: _normalizedName,
          profilePictureId: _persona.profilePictureId,
        ),
      );
      GoRouter.of(context).go(
        desktopImportLocation(context, setup.desktopPasswordRoutePath),
        extra: setup,
      );
      return;
    }
    setState(() {
      _finishPhase = _FinishPhase.creatingWallet;
      _submitError = null;
    });

    try {
      await ref.read(routerRefreshProvider).pauseWhile(() async {
        try {
          final onFinish = widget.onFinish;
          if (onFinish != null) {
            await onFinish(_normalizedName, _persona.profilePictureId);
            if (mounted) setState(() => _finishPhase = _FinishPhase.idle);
            return;
          }
          await _finishSetup();
        } catch (error) {
          if (_isInterruptedSetup(error) &&
              ref.read(appSecurityProvider).requiresUnlock) {
            // A lock during persistence must rebuild the account snapshot
            // before the router can expose Unlock with an empty account list.
            _requiresSetupRecovery = true;
            if (mounted) {
              setState(() => _finishPhase = _FinishPhase.recoveringSetup);
            }
            await _reloadInterruptedSetup();
            return;
          }
          rethrow;
        }
      });
    } catch (e, st) {
      log('CustomiseAccountScreen._submit: ERROR: $e\n$st');
      if (!mounted) return;
      setState(() {
        _finishPhase = _FinishPhase.idle;
        _requiresSetupRecovery =
            _requiresSetupRecovery || _isInterruptedSetup(e);
        _submitError = OnboardingSubmitError.fromError(
          e,
          vaultAccount: widget.args?.flow == SetPasswordFlow.importVault,
          requiresRecovery: _requiresSetupRecovery,
        );
      });
    }
  }

  Future<void> _retryInterruptedSetup() async {
    setState(() {
      _finishPhase = _FinishPhase.recoveringSetup;
      _submitError = null;
    });
    try {
      await ref.read(routerRefreshProvider).pauseWhile(_reloadInterruptedSetup);
    } catch (error, stack) {
      log('CustomiseAccountScreen._retryInterruptedSetup: $error\n$stack');
      if (mounted) {
        setState(() {
          _finishPhase = _FinishPhase.idle;
          _submitError = OnboardingSubmitError.resumeFailed();
        });
      }
    }
  }

  bool _isInterruptedSetup(Object error) =>
      error is WalletAccountSetupInterruptedException ||
      error is WalletAccountStateUncertainException;

  Future<void> _reloadInterruptedSetup() async {
    // Reuse startup's durable DB inspection and credential preservation.
    // Lock first so recovery must finish on unlock before Home opens.
    final reloadBootstrap = ref.read(appBootstrapRetryProvider);
    ref.read(appSecurityProvider.notifier).lock();
    await reloadBootstrap();
  }

  Future<void> _finishSetup() async {
    await ref
        .read(linuxKeyringCoordinatorProvider)
        .runMutation(_finishSetupWithOwnership);
    if (!mounted) return;
    // Account/credential persistence has released its mutation owner before
    // the user chooses a recipient and switching acquires its own owner.
    await completeGiftClaimImportSetup(ref);
    if (!mounted) return;
    clearCustomisedAccountDraft(ref, widget.args!.flow);
    GoRouter.of(context).go('/home');
  }

  Future<void> _finishSetupWithOwnership() async {
    final args = widget.args!;
    final pendingPassword = args.pendingPassword;
    final inputSourceService = ref.read(appPasswordInputSourceProvider);

    Future<void> createAccount() => runCustomisedAccountMutation(
      ref,
      setupArgs: args.setupArgs,
      accountName: _normalizedName,
      profilePictureId: _persona.profilePictureId,
      onStoppingSync: () {
        if (!mounted) return;
        setState(() => _finishPhase = _FinishPhase.stoppingSync);
      },
      onSyncPaused: () {
        if (!mounted) return;
        setState(() => _finishPhase = _FinishPhase.creatingWallet);
      },
    );

    if (pendingPassword == null) {
      await createAccount();
      return;
    }

    final securityNotifier = ref.read(appSecurityProvider.notifier);
    final routerRefresh = ref.read(routerRefreshProvider);
    var passwordPrepared = false;
    var passwordCommitted = false;
    try {
      await routerRefresh.pauseWhile(() async {
        await securityNotifier.preparePasswordSetup(pendingPassword);
        passwordPrepared = true;
        await createAccount();
        await securityNotifier.completePasswordSetup();
        passwordCommitted = true;
        unawaited(inputSourceService.remember(args.passwordInputSource));
      });
    } catch (e) {
      if (passwordPrepared && !passwordCommitted) {
        try {
          await securityNotifier.finishPasswordSetupAfterFailure(
            accountMayExist:
                e is WalletAccountSetupInterruptedException ||
                (ref.read(accountProvider).value?.hasAccounts ?? false),
          );
        } catch (rollbackError, rollbackStack) {
          log(
            'CustomiseAccountScreen._finishSetup: '
            'password rollback failed: $rollbackError\n$rollbackStack',
          );
        }
      }
      rethrow;
    }
  }

  void _handleNameChanged(String _) {
    setState(() => _submitError = null);
  }

  void _randomisePersona() {
    if (_isSubmitting || _requiresSetupRecovery) return;
    setState(() {
      _persona.randomise(random: widget.random);
      _submitError = null;
    });
  }

  void _openProfilePicturePicker() {
    if (_isSubmitting || _requiresSetupRecovery) return;
    setState(() => _showProfilePicturePicker = true);
  }

  void _closeProfilePicturePicker() {
    setState(() => _showProfilePicturePicker = false);
  }

  Future<void> _selectProfilePicture(String profilePictureId) async {
    setState(() {
      _persona.profilePictureId = profilePictureId;
      _showProfilePicturePicker = false;
    });
  }

  OnboardingBackTarget? get _backTarget {
    final args = widget.args!;
    if (args.configuresPassword) {
      return OnboardingBackTarget.route(
        label: context.l10n.onboardingStepSetPassword,
        routePath: switch (args.flow) {
          SetPasswordFlow.importLedger => throw StateError(
            'Desktop Ledger uses its dedicated setup routes.',
          ),
          SetPasswordFlow.create => OnboardingStep.setPassword.routePath,
          SetPasswordFlow.importWallet => desktopImportLocation(
            context,
            '/import/set-password',
          ),
          SetPasswordFlow.importKeystone => desktopImportLocation(
            context,
            KeystoneOnboardingStep.setPassword.routePath,
          ),
          SetPasswordFlow.importVault => desktopImportLocation(
            context,
            args.setupArgs.desktopPasswordRoutePath,
          ),
          SetPasswordFlow.importWalletLink => throw StateError(
            'Wallet Link does not use account customisation.',
          ),
        },
        routeExtra: args.setupArgs,
      );
    }
    return OnboardingBackTarget.route(
      label: switch (args.flow) {
        SetPasswordFlow.importLedger => throw StateError(
          'Desktop Ledger uses its dedicated setup routes.',
        ),
        SetPasswordFlow.create => OnboardingStep.secretPassphrase.label(
          context.l10n,
        ),
        SetPasswordFlow.importWallet =>
          ImportOnboardingStep.walletBirthdayHeight.label(context.l10n),
        SetPasswordFlow.importKeystone =>
          KeystoneOnboardingStep.walletBirthdayHeight.label(context.l10n),
        SetPasswordFlow.importVault =>
          context.l10n.onboardingStepWalletBirthdayHeight,
        SetPasswordFlow.importWalletLink => throw StateError(
          'Wallet Link does not use account customisation.',
        ),
      },
      routePath: args.flow == SetPasswordFlow.create
          ? args.setupArgs.backRoutePath
          : desktopImportLocation(context, args.setupArgs.backRoutePath),
      routeExtra: args.setupArgs.backRouteExtra,
    );
  }

  @override
  Widget build(BuildContext context) {
    final profilePictureOverlay = _showProfilePicturePicker
        ? AppPaneModalOverlay(
            borderRadius: const BorderRadius.all(Radius.circular(20)),
            onDismiss: _closeProfilePicturePicker,
            child: AppProfilePicturePickerModal(
              title: context.l10n.profilePictureSelect,
              currentProfilePictureId: _persona.profilePictureId,
              optionKeyPrefix: 'customise_account_pfp_option_',
              cancelKey: const ValueKey('customise_account_pfp_cancel'),
              actionKey: const ValueKey('customise_account_pfp_update'),
              onCancel: _closeProfilePicturePicker,
              onUpdate: _selectProfilePicture,
            ),
          )
        : null;

    if (widget.giftPresentation) {
      return DesktopGiftSetupShell(
        step: DesktopGiftSetupStep.customise,
        showPasswordStep: widget.giftConfiguresPassword,
        backTarget: _isSubmitting || _requiresSetupRecovery
            ? null
            : widget.ledgerBackTarget,
        overlay: profilePictureOverlay,
        child: _buildContent(),
      );
    }
    if (widget.ledgerPresentation) {
      return LedgerOnboardingShell(
        activeStep: LedgerOnboardingStep.customiseAccount,
        backTarget: (_isSubmitting || _requiresSetupRecovery)
            ? null
            : widget.ledgerBackTarget,
        overlay: profilePictureOverlay,
        child: _buildContent(),
      );
    }

    final pane = switch (widget.args!.flow) {
      SetPasswordFlow.importLedger => throw StateError(
        'Desktop Ledger uses its dedicated setup routes.',
      ),
      SetPasswordFlow.create => OnboardingTrailingPane(
        backTarget: (_isSubmitting || _requiresSetupRecovery)
            ? null
            : _backTarget,
        overlay: profilePictureOverlay,
        child: _buildContent(),
      ),
      SetPasswordFlow.importWallet => ImportOnboardingTrailingPane(
        backTarget: (_isSubmitting || _requiresSetupRecovery)
            ? null
            : _backTarget,
        overlay: profilePictureOverlay,
        child: _buildContent(),
      ),
      SetPasswordFlow.importKeystone => KeystoneOnboardingTrailingPane(
        backTarget: (_isSubmitting || _requiresSetupRecovery)
            ? null
            : _backTarget,
        overlay: profilePictureOverlay,
        child: _buildContent(),
      ),
      SetPasswordFlow.importVault => OnboardingPaneChrome(
        backTarget: (_isSubmitting || _requiresSetupRecovery)
            ? null
            : _backTarget,
        overlay: profilePictureOverlay,
        child: _buildContent(),
      ),
      SetPasswordFlow.importWalletLink => throw StateError(
        'Wallet Link does not use account customisation.',
      ),
    };
    return pane;
  }

  Widget _buildContent() => _CustomiseAccountContent(
    vaultAccount: widget.args?.flow == SetPasswordFlow.importVault,
    nameController: _persona.nameController,
    profilePictureId: _persona.profilePictureId,
    nameMessage: _nameMessage,
    finishPhase: _finishPhase,
    canFinish: _canFinish,
    continueToSecurity:
        widget.continueToSecurity ||
        (widget.onFinish == null &&
            widget.args != null &&
            widget.args!.pendingPassword == null &&
            !ref.watch(appSecurityProvider).isPasswordConfigured),
    requiresSetupRecovery: _requiresSetupRecovery,
    onNameChanged: _handleNameChanged,
    onEditProfilePicture: _openProfilePicturePicker,
    onRandomisePersona: _randomisePersona,
    onFinish: _submit,
  );
}

class _CustomiseAccountContent extends StatelessWidget {
  const _CustomiseAccountContent({
    required this.vaultAccount,
    required this.nameController,
    required this.profilePictureId,
    required this.nameMessage,
    required this.finishPhase,
    required this.canFinish,
    required this.continueToSecurity,
    required this.requiresSetupRecovery,
    required this.onNameChanged,
    required this.onEditProfilePicture,
    required this.onRandomisePersona,
    required this.onFinish,
  });

  final TextEditingController nameController;
  final String profilePictureId;
  final String? nameMessage;
  final _FinishPhase finishPhase;
  final bool vaultAccount;
  final bool canFinish;
  final bool continueToSecurity;
  final bool requiresSetupRecovery;
  final ValueChanged<String> onNameChanged;
  final VoidCallback onEditProfilePicture;
  final VoidCallback onRandomisePersona;
  final Future<void> Function() onFinish;

  static const _contentWidth = 396.0;
  static const _sectionGap = 32.0;
  static const _buttonMinWidth = 196.0;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SizedBox(
        width: _contentWidth,
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _CustomiseAccountTitle(vaultAccount: vaultAccount),
                    const SizedBox(height: _sectionGap),
                    _AccountProfileCard(
                      nameLabel: vaultAccount
                          ? context.l10n.vaultNameInVizor
                          : context.l10n.accountNameLabel,
                      nameController: nameController,
                      profilePictureId: profilePictureId,
                      message: nameMessage,
                      enabled:
                          finishPhase == _FinishPhase.idle &&
                          !requiresSetupRecovery,
                      onNameChanged: onNameChanged,
                      onEditProfilePicture: onEditProfilePicture,
                      onRandomisePersona: onRandomisePersona,
                      onSubmitted: onFinish,
                    ),
                  ],
                ),
              ),
            ),
            AppButton(
              key: const ValueKey('customise_account_finish_button'),
              onPressed: canFinish ? onFinish : null,
              minWidth: _buttonMinWidth,
              trailing: const AppIcon(AppIcons.chevronForward),
              child: Text(switch (finishPhase) {
                _FinishPhase.idle =>
                  requiresSetupRecovery
                      ? context.l10n.onboardingRetrySetup
                      : continueToSecurity
                      ? context.l10n.commonContinue
                      : context.l10n.onboardingFinishSetup,
                _FinishPhase.stoppingSync => context.l10n.onboardingStopSyncing,
                _FinishPhase.creatingWallet =>
                  vaultAccount
                      ? context.l10n.vaultConnectingAccount
                      : context.l10n.onboardingCreatingWallet,
                _FinishPhase.recoveringSetup =>
                  context.l10n.onboardingRecoveringWallet,
              }),
            ),
          ],
        ),
      ),
    );
  }
}

class _CustomiseAccountTitle extends StatelessWidget {
  const _CustomiseAccountTitle({required this.vaultAccount});
  final bool vaultAccount;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            vaultAccount
                ? context.l10n.vaultNameThisAccountInVizor
                : context.l10n.commonCustomiseAccount,
            textAlign: TextAlign.center,
            style: AppTypography.displayLarge.copyWith(
              color: colors.text.accent,
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        SizedBox(
          width: 308,
          child: Text(
            vaultAccount
                ? context.l10n.vaultChooseANameAndPictureForThis
                : context.l10n.onboardingCustomiseAccountSubtitle,
            textAlign: TextAlign.center,
            style: AppTypography.bodyMediumStrong.copyWith(
              color: colors.text.accent,
            ),
          ),
        ),
      ],
    );
  }
}

class _AccountProfileCard extends StatelessWidget {
  const _AccountProfileCard({
    required this.nameLabel,
    required this.nameController,
    required this.profilePictureId,
    required this.message,
    required this.enabled,
    required this.onNameChanged,
    required this.onEditProfilePicture,
    required this.onRandomisePersona,
    required this.onSubmitted,
  });

  final TextEditingController nameController;
  final String nameLabel;
  final String profilePictureId;
  final String? message;
  final bool enabled;
  final ValueChanged<String> onNameChanged;
  final VoidCallback onEditProfilePicture;
  final VoidCallback onRandomisePersona;
  final Future<void> Function() onSubmitted;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final cardTextColor = colors.text.homeCard;
    return SizedBox(
      height: 140,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            key: const ValueKey('customise_account_card'),
            width: 396,
            height: 140,
            padding: const EdgeInsets.symmetric(horizontal: 27),
            decoration: BoxDecoration(
              color: colors.background.homeCard,
              borderRadius: BorderRadius.circular(AppRadii.large),
            ),
            child: Row(
              children: [
                _EditableProfilePicture(
                  profilePictureId: profilePictureId,
                  enabled: enabled,
                  onPressed: onEditProfilePicture,
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        nameLabel,
                        style: AppTypography.labelLarge.copyWith(
                          color: cardTextColor.withValues(alpha: 0.5),
                          fontWeight: FontWeight.w400,
                        ),
                      ),
                      const SizedBox(height: 2),
                      SizedBox(
                        height: 40,
                        child: TextField(
                          key: const ValueKey('customise_account_name_field'),
                          controller: nameController,
                          autofocus: true,
                          enabled: enabled,
                          maxLines: 1,
                          textInputAction: TextInputAction.done,
                          style: AppTypography.headlineMedium.copyWith(
                            color: cardTextColor,
                          ),
                          cursorColor: cardTextColor,
                          cursorWidth: 2,
                          cursorHeight: 28,
                          cursorRadius: const Radius.circular(AppRadii.full),
                          decoration: const InputDecoration(
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            disabledBorder: InputBorder.none,
                            contentPadding: EdgeInsets.zero,
                            isDense: true,
                          ),
                          onChanged: onNameChanged,
                          onSubmitted: (_) => onSubmitted(),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          PositionedDirectional(
            top: 0,
            end: 0,
            child: AccountPersonaRandomiseButton(
              actionKey: const ValueKey('customise_account_randomise'),
              visualKey: const ValueKey('customise_account_randomise_visual'),
              showTooltip: true,
              onPressed: enabled ? onRandomisePersona : null,
            ),
          ),
          if (message != null)
            Positioned(
              top: 164,
              left: 0,
              right: 0,
              child: Text(
                message!,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.bodyMediumStrong.copyWith(
                  color: colors.text.destructive,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _EditableProfilePicture extends StatelessWidget {
  const _EditableProfilePicture({
    required this.profilePictureId,
    required this.enabled,
    required this.onPressed,
  });

  final String profilePictureId;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Semantics(
      button: true,
      enabled: enabled,
      label: context.l10n.profilePictureChange,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          key: const ValueKey('customise_account_avatar_button'),
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? onPressed : null,
          child: SizedBox(
            width: 56,
            height: 56,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                AppProfilePicture(
                  profilePictureId: profilePictureId,
                  size: AppProfilePictureSize.xLarge,
                ),
                Positioned(
                  right: -4,
                  bottom: -4,
                  child: Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      color: colors.text.homeCard,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: colors.background.homeCard,
                        width: 3,
                        strokeAlign: BorderSide.strokeAlignOutside,
                      ),
                    ),
                    child: Center(
                      child: AppIcon(
                        AppIcons.edit,
                        size: 16,
                        color: colors.background.homeCard,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

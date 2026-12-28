import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../main.dart' show log;
import '../../../core/l10n/l10n.dart';
import '../../payment_links/services/gift_claim_setup_coordinator.dart';
import '../../../core/account_name_policy.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_profile_picture.dart';
import '../../../providers/app_security_provider.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/router_refresh_provider.dart';
import '../../accounts/widgets/mobile/account_edit_sheets.dart'
    show showProfilePictureSheet;
import '../shared/account_persona_draft.dart';
import '../shared/account_persona_randomise_button.dart';
import '../ledger/ledger_setup_args.dart';
import '../shared/customise_account_mutation.dart';
import '../shared/onboarding_error_messages.dart';
import '../shared/onboarding_flow_args.dart';
import 'mobile_onboarding_progress.dart';
import 'mobile_onboarding_progress_scope.dart';
import 'mobile_onboarding_scaffold.dart';
import '../../payment_links/providers/gift_claim_flow_provider.dart';

typedef MobileCustomiseAccountFinishCallback =
    Future<void> Function(String accountName, String profilePictureId);

/// Mobile account personalisation shared by create, import, Keystone, and Ledger.
/// The original create design is captured by Figma light/dark default frames
/// 6125:117635 / 6132:117807 and keyboard/error frames 6125:117233 /
/// 6132:117773.
class MobileCustomiseAccountScreen extends ConsumerStatefulWidget {
  const MobileCustomiseAccountScreen({
    this.args,
    this.onFinish,
    this.position,
    this.onBack,
    this.onPopped,
    this.random,
    this.initialPersona,
    this.actionsEnabled = true,
    this.setupCommitted = false,
    super.key,
  }) : assert(
         args != null || (onFinish != null && position != null),
         'Custom setup args or an alternate completion presentation is required.',
       );

  final CustomiseAccountArgs? args;

  /// Alternate completion seam used by previews, tests, and hardware flows.
  final MobileCustomiseAccountFinishCallback? onFinish;

  final OnboardingProgressPosition? position;
  final VoidCallback? onBack;
  final VoidCallback? onPopped;

  /// Optional entropy source for deterministic previews and tests.
  final Random? random;
  final AccountPersona? initialPersona;

  /// A terminal setup failure can require reopening instead of creating again.
  final bool actionsEnabled;

  /// The account exists; retry only its unfinished storage, keeping its persona.
  final bool setupCommitted;

  @override
  ConsumerState<MobileCustomiseAccountScreen> createState() =>
      _MobileCustomiseAccountScreenState();
}

enum _SubmitPhase { idle, stoppingSync, creatingWallet }

class _MobileCustomiseAccountScreenState
    extends ConsumerState<MobileCustomiseAccountScreen> {
  late final AccountPersonaDraft _persona;
  final _nameFocusNode = FocusNode();
  Animation<double>? _routeAnimation;
  var _initialFocusMonitoringScheduled = false;
  var _initialFocusRequested = false;
  var _submitPhase = _SubmitPhase.idle;
  var _openingSecurity = false;
  String? _submitError;

  String get _normalizedName =>
      normalizeAccountName(_persona.nameController.text);
  int get _nameLength =>
      accountNameCharacterLength(_persona.nameController.text);
  bool get _nameValid => isAccountNameLengthValid(_persona.nameController.text);
  bool get _isSubmitting =>
      _openingSecurity || _submitPhase != _SubmitPhase.idle;
  bool get _canContinue =>
      widget.actionsEnabled && !_isSubmitting && _nameValid;

  String? get _nameMessage {
    if (_submitError != null) return _submitError;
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
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialFocusMonitoringScheduled) return;
    _initialFocusMonitoringScheduled = true;
    // iOS can discard a software-keyboard request while the Cupertino route
    // is still entering, so defer the first focus until that transition ends.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _initialFocusRequested) return;
      final routeAnimation = ModalRoute.of(context)?.animation;
      if (routeAnimation == null ||
          routeAnimation.status == AnimationStatus.completed) {
        _requestInitialFocus();
        return;
      }
      _routeAnimation = routeAnimation
        ..addStatusListener(_handleRouteAnimationStatus);
    });
  }

  void _handleRouteAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _requestInitialFocus();
    }
  }

  void _requestInitialFocus() {
    if (_initialFocusRequested) return;
    _initialFocusRequested = true;
    _routeAnimation?.removeStatusListener(_handleRouteAnimationStatus);
    _routeAnimation = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _nameFocusNode.canRequestFocus) {
        _nameFocusNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _routeAnimation?.removeStatusListener(_handleRouteAnimationStatus);
    _persona.dispose();
    _nameFocusNode.dispose();
    super.dispose();
  }

  void _handleNameChanged(String _) {
    setState(() => _submitError = null);
  }

  void _randomisePersona() {
    if (_isSubmitting || widget.setupCommitted || !widget.actionsEnabled) {
      return;
    }
    setState(() {
      _persona.randomise(random: widget.random);
      _submitError = null;
    });
  }

  Future<void> _pickProfilePicture() async {
    if (_isSubmitting || widget.setupCommitted || !widget.actionsEnabled) {
      return;
    }
    _nameFocusNode.unfocus();
    final selected = await showProfilePictureSheet(
      context,
      selectedId: _persona.profilePictureId,
    );
    if (selected != null && mounted) {
      setState(() => _persona.profilePictureId = selected);
    }
  }

  Future<void> _submit() async {
    if (!_canContinue) return;
    _nameFocusNode.unfocus();
    final args = widget.args;
    if (args != null &&
        args.pendingPassword == null &&
        !ref.read(appSecurityProvider).isPasswordConfigured &&
        widget.onFinish == null) {
      setState(() => _openingSecurity = true);
      try {
        await context.pushOnboarding(
          '/onboarding/set-passcode',
          extra: args.setupArgs.withPersona(
            AccountPersona(
              name: _normalizedName,
              profilePictureId: _persona.profilePictureId,
            ),
          ),
        );
      } finally {
        if (mounted) setState(() => _openingSecurity = false);
      }
      return;
    }
    setState(() {
      _submitPhase = _SubmitPhase.creatingWallet;
      _submitError = null;
    });

    try {
      final onFinish = widget.onFinish;
      if (onFinish != null) {
        await onFinish(_normalizedName, _persona.profilePictureId);
        if (mounted) setState(() => _submitPhase = _SubmitPhase.idle);
        return;
      }
      await _finishSetup();
    } catch (e, st) {
      log('MobileCustomiseAccount._submit: ERROR: $e\n$st');
      if (!mounted) return;
      setState(() {
        _submitPhase = _SubmitPhase.idle;
        _submitError = onboardingSubmitErrorMessage(
          context.l10n,
          e,
          vaultAccount: widget.args?.flow == SetPasswordFlow.importVault,
        );
      });
    }
  }

  Future<void> _finishSetup() async {
    final args = widget.args!;
    final router = GoRouter.of(context);
    Future<void> createAccount() => runCustomisedAccountMutation(
      ref,
      setupArgs: args.setupArgs,
      accountName: _normalizedName,
      profilePictureId: _persona.profilePictureId,
      onStoppingSync: () {
        if (mounted) {
          setState(() => _submitPhase = _SubmitPhase.stoppingSync);
        }
      },
      onSyncPaused: () {
        if (mounted) {
          setState(() => _submitPhase = _SubmitPhase.creatingWallet);
        }
      },
    );

    final pendingPassword = args.pendingPassword;
    final routerRefresh = ref.read(routerRefreshProvider);
    if (pendingPassword == null) {
      // The new account refreshes the router, which would rebuild this route
      // without its typed arguments and dispose the screen before the Gift
      // handoff. Hold the refresh until setup has navigated away.
      await routerRefresh.pauseWhile(() async {
        await createAccount();
        if (!mounted) return;
        await completeGiftClaimImportSetup(ref);
        if (!mounted) return;
        clearCustomisedAccountDraft(ref, args.flow);
        router.go(giftClaimSetupCompletionLocation(ref, otherwise: '/home'));
      });
      return;
    }

    final securityNotifier = ref.read(appSecurityProvider.notifier);
    var passwordPrepared = false;
    var passwordCommitted = false;
    try {
      await routerRefresh.pauseWhile(() async {
        await securityNotifier.preparePasswordSetup(pendingPassword);
        passwordPrepared = true;
        await createAccount();
        await securityNotifier.completePasswordSetup();
        passwordCommitted = true;
        await completeGiftClaimImportSetup(ref);
        clearCustomisedAccountDraft(ref, args.flow);
        router.go('/onboarding/biometrics');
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
            'MobileCustomiseAccount._finishSetup: password rollback failed: '
            '$rollbackError\n$rollbackStack',
          );
        }
      }
      rethrow;
    }
  }

  VoidCallback? get _backAction {
    if (widget.setupCommitted) return null;
    if (widget.onBack != null) return widget.onBack;
    if (widget.onFinish != null) return null;
    final args = widget.args;
    if (args == null || args.pendingPassword != null) return null;
    return () {
      if (Navigator.of(context).canPop()) {
        Navigator.of(context).maybePop();
      } else {
        context.goOnboarding(
          args.setupArgs.backRoutePath,
          extra: args.setupArgs.backRouteExtra,
        );
      }
    };
  }

  @override
  Widget build(BuildContext context) {
    final vaultAccount = widget.args?.flow == SetPasswordFlow.importVault;
    final content = MobileOnboardingStepScaffold(
      progress:
          widget.position?.value ??
          MobileOnboardingProgressScope.of(context)
              .at(
                onboardingFlowForSetup(widget.args!.flow),
                OnboardingStage.customiseAccount,
              )
              .value,
      onBack: _isSubmitting ? null : _backAction,
      showBackButton: _backAction != null,
      title: context.l10n.commonCustomiseAccount,
      titleStyle:
          vaultAccount && MediaQuery.textScalerOf(context).scale(1) > 1.3
          ? AppTypography.headlineSmall
          : null,
      subtitle: vaultAccount
          ? null
          : context.l10n.onboardingCustomiseAccountSubtitle,
      bottomArea: AppButton(
        key: const ValueKey('mobile_customise_account_continue'),
        expand: true,
        constrainContent: true,
        onPressed: _canContinue ? _submit : null,
        trailing: const AppIcon(AppIcons.chevronForward),
        child: Text(switch (_submitPhase) {
          _SubmitPhase.idle =>
            widget.setupCommitted
                ? context.l10n.commonTryAgain
                : context.l10n.commonContinue,
          _SubmitPhase.stoppingSync => context.l10n.onboardingStopSyncing,
          _SubmitPhase.creatingWallet =>
            widget.setupCommitted
                ? context.l10n.onboardingSavingWallet
                : vaultAccount
                ? context.l10n.vaultConnectingAccount
                : context.l10n.onboardingCreatingWallet,
        }),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: AppSpacing.xs),
          _AccountProfileCard(
            nameLabel: vaultAccount
                ? context.l10n.vaultNameInVizor
                : context.l10n.accountNameLabel,
            nameController: _persona.nameController,
            nameFocusNode: _nameFocusNode,
            profilePictureId: _persona.profilePictureId,
            message: _nameMessage,
            enabled:
                !_isSubmitting &&
                !widget.setupCommitted &&
                widget.actionsEnabled,
            onNameChanged: _handleNameChanged,
            onEditProfilePicture: _pickProfilePicture,
            onRandomisePersona: _randomisePersona,
            onSubmitted: _submit,
          ),
        ],
      ),
    );
    return PopScope<void>(
      canPop: _backAction != null && !_isSubmitting,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) widget.onPopped?.call();
      },
      child: content,
    );
  }
}

class MobileLedgerCustomiseAccountScreen extends ConsumerWidget {
  const MobileLedgerCustomiseAccountScreen({required this.args, super.key});

  final LedgerCustomiseAccountArgs args;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return MobileCustomiseAccountScreen(
      args: CustomiseAccountArgs(
        setupArgs: SetPasswordScreenArgs.importLedger(
          account: args.account,
          birthdayHeight: args.birthdayHeight,
        ),
        pendingPassword: args.pendingPassword,
      ),
    );
  }
}

class _AccountProfileCard extends StatelessWidget {
  const _AccountProfileCard({
    required this.nameLabel,
    required this.nameController,
    required this.nameFocusNode,
    required this.profilePictureId,
    required this.message,
    required this.enabled,
    required this.onNameChanged,
    required this.onEditProfilePicture,
    required this.onRandomisePersona,
    required this.onSubmitted,
  });

  final String nameLabel;
  final TextEditingController nameController;
  final FocusNode nameFocusNode;
  final String profilePictureId;
  final String? message;
  final bool enabled;
  final ValueChanged<String> onNameChanged;
  final VoidCallback onEditProfilePicture;
  final VoidCallback onRandomisePersona;
  final Future<void> Function() onSubmitted;

  static const _randomiseTapSize = AccountPersonaRandomiseButton.tapSize;
  static const _randomiseVisualSize = AccountPersonaRandomiseButton.visualSize;
  static const _randomiseInset = (_randomiseTapSize - _randomiseVisualSize) / 2;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final cardTextColor = colors.text.homeCard;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          key: const ValueKey('mobile_customise_account_card'),
          height: 123,
          decoration: BoxDecoration(
            color: colors.background.homeCard,
            // Keep the card corner concentric with the inset randomise circle.
            borderRadius: BorderRadius.circular(
              _randomiseVisualSize / 2 + _randomiseInset,
            ),
          ),
          child: Stack(
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.only(
                  start: AppSpacing.md,
                  end: AppSpacing.xs,
                ),
                child: Row(
                  children: [
                    _EditableProfilePicture(
                      profilePictureId: profilePictureId,
                      enabled: enabled,
                      onPressed: onEditProfilePicture,
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsetsDirectional.only(
                              end: _randomiseTapSize,
                            ),
                            child: Text(
                              nameLabel,
                              style: AppTypography.labelLarge.copyWith(
                                color: cardTextColor.withValues(alpha: 0.5),
                                fontWeight: FontWeight.w400,
                              ),
                            ),
                          ),
                          const SizedBox(height: 2),
                          SizedBox(
                            height: 30,
                            child: TextField(
                              key: const ValueKey(
                                'mobile_customise_account_name_field',
                              ),
                              controller: nameController,
                              focusNode: nameFocusNode,
                              enabled: enabled,
                              maxLines: 1,
                              textInputAction: TextInputAction.done,
                              style: AppTypography.headlineSmall.copyWith(
                                color: cardTextColor,
                              ),
                              cursorColor: cardTextColor,
                              cursorWidth: 2,
                              cursorHeight: 22,
                              cursorRadius: const Radius.circular(
                                AppRadii.full,
                              ),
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
                  actionKey: const ValueKey(
                    'mobile_customise_account_randomise',
                  ),
                  visualKey: const ValueKey(
                    'mobile_customise_account_randomise_visual',
                  ),
                  onPressed: enabled ? onRandomisePersona : null,
                ),
              ),
            ],
          ),
        ),
        if (message != null) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(
            message!,
            textAlign: TextAlign.center,
            style: AppTypography.bodyMediumStrong.copyWith(
              color: colors.text.destructive,
            ),
          ),
        ],
      ],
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
      child: GestureDetector(
        key: const ValueKey('mobile_customise_account_avatar_button'),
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
                right: -6,
                bottom: -6,
                child: Container(
                  key: const ValueKey('mobile_customise_account_edit_badge'),
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: colors.text.homeCard,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: colors.background.homeCard,
                      width: 3,
                    ),
                  ),
                  child: Center(
                    child: _CustomiseAccountEditGlyph(
                      color: colors.background.homeCard,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CustomiseAccountEditGlyph extends StatelessWidget {
  const _CustomiseAccountEditGlyph({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    // Keep the dark-variant 20px edit frame, but leave more breathing room
    // around this icon asset because its filled bounds read larger on-device.
    return SizedBox(
      key: const ValueKey('mobile_customise_account_edit_glyph_frame'),
      width: 20,
      height: 20,
      child: Center(
        child: AppIcon(
          key: const ValueKey('mobile_customise_account_edit_glyph'),
          AppIcons.editFilled,
          size: 12,
          color: color,
        ),
      ),
    );
  }
}

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/l10n.dart';
import '../import/desktop_import_navigation.dart';
import '../../../core/input/app_password_input_source.dart';
import '../../../../main.dart' show log;
import '../../../core/security/password_policy.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_text_field.dart';
import '../../../core/widgets/password_text_field.dart';
import '../../../core/storage/linux_keyring_coordinator.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/app_security_provider.dart';
import '../../../providers/router_refresh_provider.dart';
import '../../../providers/wallet_mutation_guard.dart';
import '../../address_book/providers/address_book_provider.dart';
import '../../wallet_link/services/wallet_link_completion.dart';
import '../create/onboarding_split_view.dart';
import '../import/import_split_view.dart';
import '../keystone/keystone_onboarding_flow.dart';
import '../ledger/ledger_connect_screen.dart';
import '../ledger/ledger_setup_args.dart';
import 'onboarding_chrome.dart' as onboarding_chrome;
import 'onboarding_flow_args.dart';
import 'onboarding_error_messages.dart';
import 'account_setup_submission.dart';
import '../../payment_links/widgets/desktop_gift_setup_shell.dart';

class SetPasswordScreen extends ConsumerStatefulWidget {
  const SetPasswordScreen({super.key, required this.args})
    : ledgerOnContinue = null,
      ledgerBackTarget = null,
      giftPresentation = false;

  const SetPasswordScreen.ledger({
    super.key,
    required this.ledgerOnContinue,
    required this.ledgerBackTarget,
  }) : args = null,
       giftPresentation = false;

  const SetPasswordScreen.gift({
    required Future<void> Function(
      String password,
      PasswordInputSourceCandidate? inputSource,
    )
    onContinue,
    onboarding_chrome.OnboardingBackTarget? backTarget,
    super.key,
  }) : args = null,
       ledgerOnContinue = onContinue,
       ledgerBackTarget = backTarget,
       giftPresentation = true;

  final bool giftPresentation;
  final SetPasswordScreenArgs? args;
  final Future<void> Function(
    String password,
    PasswordInputSourceCandidate? inputSource,
  )?
  ledgerOnContinue;
  final onboarding_chrome.OnboardingBackTarget? ledgerBackTarget;

  @override
  ConsumerState<SetPasswordScreen> createState() => _SetPasswordScreenState();
}

enum _SetPasswordSubmitPhase { idle, stoppingSync, settingPassword }

class _SetPasswordScreenState extends ConsumerState<SetPasswordScreen> {
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();
  _SetPasswordSubmitPhase _submitPhase = _SetPasswordSubmitPhase.idle;
  OnboardingSubmitError? _submitError;
  final _submission = AccountSetupSubmission();

  @override
  void dispose() {
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  String? get _passwordPolicyError =>
      validateWalletPassword(context.l10n, _passwordController.text);
  bool get _matches =>
      _confirmController.text.isNotEmpty &&
      _confirmController.text == _passwordController.text;

  bool get _canSubmit =>
      _submitPhase == _SetPasswordSubmitPhase.idle &&
      (_submission.requiresRecovery ||
          (_passwordPolicyError == null && _matches));

  String? get _passwordMessage => _passwordPolicyError;

  String? get _confirmMessage {
    final value = _confirmController.text;
    if (value.isEmpty || _passwordPolicyError != null || _matches) return null;
    return context.l10n.passwordsDoNotMatch;
  }

  Future<void> _submit() async {
    try {
      await ref
          .read(linuxKeyringCoordinatorProvider)
          .runMutation(_submitWithOwnership);
    } on WalletMutationBusyException {
      if (!mounted) return;
      setState(
        () => _submitError = OnboardingSubmitError.localized(
          (l10n) => l10n.walletMutationBusy,
        ),
      );
    }
  }

  Future<void> _submitWithOwnership() async {
    if (_submission.requiresRecovery) {
      setState(() => _submitPhase = _SetPasswordSubmitPhase.settingPassword);
      try {
        await _submission.recover(ref);
      } catch (_) {
        if (mounted) {
          setState(() {
            _submitPhase = _SetPasswordSubmitPhase.idle;
            _submitError = OnboardingSubmitError.resumeFailed();
          });
        }
      }
      return;
    }
    final passwordPolicyError = _passwordPolicyError;
    final password = _passwordController.text;
    if (_submitPhase != _SetPasswordSubmitPhase.idle ||
        passwordPolicyError != null ||
        !_matches) {
      return;
    }

    setState(() {
      _submitPhase = _SetPasswordSubmitPhase.settingPassword;
      _submitError = null;
    });

    final inputSourceService = ref.read(appPasswordInputSourceProvider);
    final inputSource = await inputSourceService.capture();
    if (!mounted) return;
    final ledgerOnContinue = widget.ledgerOnContinue;
    if (ledgerOnContinue != null) {
      try {
        await _submission.run(
          ref,
          () => ledgerOnContinue(password, inputSource),
        );
      } catch (e, st) {
        log('SetPasswordScreen._submit: continuation failed: $e\n$st');
        if (!mounted) return;
        setState(() {
          _submitPhase = _SetPasswordSubmitPhase.idle;
          _submitError = OnboardingSubmitError.fromError(
            e,
            requiresRecovery: _submission.requiresRecovery,
            vaultAccount: widget.args?.flow == SetPasswordFlow.importVault,
          );
        });
      }
      return;
    }

    final args = widget.args!;
    final router = GoRouter.of(context);
    if (args.flow != SetPasswordFlow.importWalletLink) {
      try {
        await _submission.run(
          ref,
          () => finishPersonalisedAccountSetup(
            ref,
            args: args,
            password: password,
            passwordInputSource: inputSource,
            onStoppingSync: () {
              if (mounted) {
                setState(
                  () => _submitPhase = _SetPasswordSubmitPhase.stoppingSync,
                );
              }
            },
            onSyncPaused: () {
              if (mounted) {
                setState(
                  () => _submitPhase = _SetPasswordSubmitPhase.settingPassword,
                );
              }
            },
          ),
        );
      } catch (error, stack) {
        log('SetPasswordScreen: account setup failed: $error\n$stack');
        if (mounted) {
          setState(() {
            _submitPhase = _SetPasswordSubmitPhase.idle;
            _submitError = OnboardingSubmitError.fromError(
              error,
              requiresRecovery: _submission.requiresRecovery,
              vaultAccount: widget.args?.flow == SetPasswordFlow.importVault,
            );
          });
        }
      }
      return;
    }

    final securityNotifier = ref.read(appSecurityProvider.notifier);
    final accountNotifier = ref.read(accountProvider.notifier);
    final routerRefresh = ref.read(routerRefreshProvider);
    var passwordPrepared = false;
    var passwordCommitted = false;
    LinkedWalletAccountsImportResult? walletLinkAccountImportResult;
    var walletLinkImportedContactCount = 0;

    try {
      await routerRefresh.pauseWhile(() async {
        await securityNotifier.preparePasswordSetup(password);
        passwordPrepared = true;

        await runWithSyncPausedForAccountMutation(
          ref,
          () async {
            switch (args.flow) {
              case SetPasswordFlow.importLedger:
              case SetPasswordFlow.importVault:
                throw StateError(
                  'Desktop Ledger uses its dedicated setup routes.',
                );
              case SetPasswordFlow.create:
                await accountNotifier.createAccountFromMnemonic(
                  mnemonic: args.requiredMnemonic,
                );
              case SetPasswordFlow.importWallet:
                await accountNotifier.importAccount(
                  mnemonic: args.requiredMnemonic,
                  bip39Passphrase: args.bip39Passphrase,
                  birthdayHeight: args.importBirthdayHeight,
                  additionalAccountIndices:
                      args.selectedAdditionalAccountIndices,
                );
              case SetPasswordFlow.importKeystone:
                await accountNotifier.importKeystoneAccount(
                  name: args.requiredKeystoneAccountName,
                  ufvk: args.requiredKeystoneUfvk,
                  seedFingerprint: args.requiredKeystoneSeedFingerprint,
                  zip32Index: args.requiredKeystoneZip32Index,
                  birthdayHeight: args.importBirthdayHeight,
                  newKeys: args.keystoneNewKeys,
                );
              case SetPasswordFlow.importWalletLink:
                walletLinkAccountImportResult = await accountNotifier
                    .importLinkedWalletAccounts(
                      network: args.requiredWalletLinkNetwork,
                      accountsToImport: args.walletLinkAccounts,
                    );
                walletLinkImportedContactCount = await ref
                    .read(addressBookProvider.notifier)
                    .importContacts(args.walletLinkContacts);
            }
          },
          onStoppingSync: () {
            if (!mounted) return;
            setState(() {
              _submitPhase = _SetPasswordSubmitPhase.stoppingSync;
            });
          },
          onSyncPaused: () {
            if (!mounted) return;
            setState(() {
              _submitPhase = _SetPasswordSubmitPhase.settingPassword;
            });
          },
        );

        await securityNotifier.completePasswordSetup();
        passwordCommitted = true;
        unawaited(inputSourceService.remember(inputSource));
        if (args.flow == SetPasswordFlow.importKeystone) {
          ref.read(keystoneOnboardingProvider.notifier).resetScan();
        }
        if (args.flow == SetPasswordFlow.create) {
          clearCreateOnboardingSecretState(ref.read);
        }
        if (args.flow == SetPasswordFlow.importWalletLink) {
          final accountImportResult = walletLinkAccountImportResult;
          if (accountImportResult == null) {
            throw StateError('Wallet link import result is missing.');
          }
          await completeWalletLinkPackageBestEffort(
            packageId: args.requiredWalletLinkPackageId,
            completionToken: args.requiredWalletLinkCompletionToken,
            keyBytes: args.requiredWalletLinkKeyBytes,
            importedAccountCount: accountImportResult.importedCount,
            importedContactCount: walletLinkImportedContactCount,
          );
        }
        router.go('/home');
      });
    } catch (e, st) {
      if (passwordPrepared && !passwordCommitted) {
        try {
          await securityNotifier.finishPasswordSetupAfterFailure(
            accountMayExist:
                e is WalletAccountSetupInterruptedException ||
                (ref.read(accountProvider).value?.hasAccounts ?? false),
          );
        } catch (rollbackError, rollbackStack) {
          log(
            'SetPasswordScreen._submit: password rollback failed: '
            '$rollbackError\n$rollbackStack',
          );
        }
      }
      log('SetPasswordScreen._submit: ERROR: $e\n$st');
      if (!mounted) return;
      setState(() {
        _submitPhase = _SetPasswordSubmitPhase.idle;
        _submitError = OnboardingSubmitError.fromError(
          e,
          requiresRecovery: _submission.requiresRecovery,
          vaultAccount: widget.args?.flow == SetPasswordFlow.importVault,
        );
      });
      return;
    }
  }

  @override
  Widget build(BuildContext context) {
    final args = widget.args;
    final content = _SetPasswordContent(
      passwordController: _passwordController,
      confirmController: _confirmController,
      submitPhase: _submitPhase,
      canSubmit: _canSubmit,
      passwordMessage: _passwordMessage,
      confirmMessage: _confirmMessage,
      submitError: _submitError?.resolve(context.l10n),
      onChanged: () => setState(() {
        _submitError = null;
      }),
      onSubmit: _submit,
      idleSubmitLabel: _submission.requiresRecovery
          ? context.l10n.onboardingRetrySetup
          : context.l10n.onboardingSetPasswordAndFinish,
    );
    if (widget.giftPresentation) {
      return DesktopGiftSetupShell(
        step: DesktopGiftSetupStep.password,
        showPasswordStep: true,
        backTarget:
            _submitPhase != _SetPasswordSubmitPhase.idle ||
                _submission.requiresRecovery
            ? null
            : widget.ledgerBackTarget,
        child: content,
      );
    }
    if (widget.ledgerOnContinue != null) {
      return LedgerOnboardingShell(
        activeStep: LedgerOnboardingStep.setPassword,
        backTarget: widget.ledgerBackTarget,
        child: content,
      );
    }

    final standardArgs = args!;
    final backTarget =
        _submitPhase != _SetPasswordSubmitPhase.idle ||
            _submission.requiresRecovery
        ? null
        : standardArgs.persona != null &&
              standardArgs.flow != SetPasswordFlow.create
        ? onboarding_chrome.OnboardingBackTarget.route(
            label: context.l10n.commonCustomiseAccount,
            routePath: desktopImportLocation(
              context,
              standardArgs.desktopCustomiseRoutePath,
            ),
            routeExtra: standardArgs.flow == SetPasswordFlow.importLedger
                ? LedgerCustomiseAccountArgs(
                    account: standardArgs.ledgerAccount!,
                    birthdayHeight: standardArgs.importBirthdayHeight,
                    persona: standardArgs.persona,
                  )
                : CustomiseAccountArgs(setupArgs: standardArgs),
          )
        : onboarding_chrome.OnboardingBackTarget.route(
            label: standardArgs.defersSetup
                ? context.l10n.onboardingWelcome
                : _backLabel(context.l10n, standardArgs.flow),
            routePath: desktopImportLocation(
              context,
              standardArgs.backRoutePath,
            ),
            routeExtra: standardArgs.backRouteExtra,
          );

    return switch (standardArgs.flow) {
      SetPasswordFlow.importLedger => LedgerOnboardingShell(
        activeStep: LedgerOnboardingStep.setPassword,
        backTarget: backTarget,
        child: content,
      ),
      SetPasswordFlow.create => OnboardingTrailingPane(
        backTarget: backTarget,
        child: content,
      ),
      SetPasswordFlow.importWallet => ImportOnboardingTrailingPane(
        backTarget: backTarget,
        child: content,
      ),
      SetPasswordFlow.importKeystone => KeystoneOnboardingTrailingPane(
        backTarget: backTarget,
        child: content,
      ),
      SetPasswordFlow.importVault => onboarding_chrome.OnboardingPaneChrome(
        backTarget: backTarget,
        child: content,
      ),
      SetPasswordFlow.importWalletLink => ImportOnboardingTrailingPane(
        backTarget: backTarget,
        child: content,
      ),
    };
  }

  String _backLabel(AppLocalizations l10n, SetPasswordFlow flow) =>
      switch (flow) {
        SetPasswordFlow.importLedger => throw StateError(
          'Desktop Ledger uses its dedicated setup routes.',
        ),
        SetPasswordFlow.create => OnboardingStep.secretPassphrase.label(l10n),
        SetPasswordFlow.importWallet =>
          ImportOnboardingStep.walletBirthdayHeight.label(l10n),
        SetPasswordFlow.importVault => l10n.onboardingStepWalletBirthdayHeight,
        SetPasswordFlow.importKeystone =>
          KeystoneOnboardingStep.walletBirthdayHeight.label(l10n),
        SetPasswordFlow.importWalletLink => l10n.onboardingStepImportContacts,
      };
}

class _SetPasswordContent extends StatelessWidget {
  const _SetPasswordContent({
    required this.passwordController,
    required this.confirmController,
    required this.submitPhase,
    required this.canSubmit,
    required this.passwordMessage,
    required this.confirmMessage,
    required this.submitError,
    required this.onChanged,
    required this.onSubmit,
    required this.idleSubmitLabel,
  });

  final TextEditingController passwordController;
  final TextEditingController confirmController;
  final _SetPasswordSubmitPhase submitPhase;
  final bool canSubmit;
  final String? passwordMessage;
  final String? confirmMessage;
  final String? submitError;
  final VoidCallback onChanged;
  final Future<void> Function() onSubmit;
  final String idleSubmitLabel;

  static const _contentWidth = 396.0;
  static const _mainHeight = 248.0;
  static const _formWidth = 256.0;
  static const _buttonMinWidth = 196.0;
  static const _fieldGroupGap = 12.0;
  static const _fieldReservedMessageHeight = 20.0;
  static const _sectionGap = 32.0;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return Center(
          child: SizedBox(
            width: _contentWidth,
            height: constraints.maxHeight,
            child: Column(
              children: [
                Expanded(
                  child: _SetPasswordOnPageContent(
                    passwordController: passwordController,
                    confirmController: confirmController,
                    passwordMessage: passwordMessage,
                    confirmMessage: confirmMessage,
                    onChanged: onChanged,
                    onSubmit: onSubmit,
                  ),
                ),
                _SetPasswordBottomActions(
                  submitPhase: submitPhase,
                  canSubmit: canSubmit,
                  submitError: submitError,
                  onSubmit: onSubmit,
                  idleSubmitLabel: idleSubmitLabel,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _SetPasswordOnPageContent extends StatelessWidget {
  const _SetPasswordOnPageContent({
    required this.passwordController,
    required this.confirmController,
    required this.passwordMessage,
    required this.confirmMessage,
    required this.onChanged,
    required this.onSubmit,
  });

  final TextEditingController passwordController;
  final TextEditingController confirmController;
  final String? passwordMessage;
  final String? confirmMessage;
  final VoidCallback onChanged;
  final Future<void> Function() onSubmit;

  @override
  Widget build(BuildContext context) {
    final fieldLabelStyle = AppTypography.labelLarge.copyWith(
      color: context.colors.text.secondary,
      fontWeight: FontWeight.w400,
    );

    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const _SetPasswordTitle(),
          const SizedBox(height: _SetPasswordContent._sectionGap),
          // Minimum height: CJK labels and messages run slightly taller.
          ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: double.infinity,
              minHeight: _SetPasswordContent._mainHeight,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.base,
              ),
              child: Center(
                child: SizedBox(
                  width: _SetPasswordContent._formWidth,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _PasswordFieldBlock(
                        reserveMessageSpace:
                            _SetPasswordContent._fieldReservedMessageHeight,
                        child: AppPasswordInput(
                          child: PasswordTextField(
                            key: const ValueKey('set_password_password_field'),
                            label: context.l10n.passwordLabel,
                            labelStyle: fieldLabelStyle,
                            hintText:
                                context.l10n.onboardingSetPasswordPlaceholder,
                            controller: passwordController,
                            messageText: passwordMessage,
                            tone: passwordMessage == null
                                ? AppTextFieldTone.neutral
                                : AppTextFieldTone.destructive,
                            leadingSlotWidth: 32,
                            inputHorizontalPadding: AppSpacing.s,
                            autofocus: true,
                            showVisibilityToggle: false,
                            onChanged: (_) => onChanged(),
                            onSubmitted: (_) => onSubmit(),
                          ),
                        ),
                      ),
                      const SizedBox(
                        height: _SetPasswordContent._fieldGroupGap,
                      ),
                      _PasswordFieldBlock(
                        reserveMessageSpace:
                            _SetPasswordContent._fieldReservedMessageHeight,
                        child: AppPasswordInput(
                          child: PasswordTextField(
                            key: const ValueKey('set_password_confirm_field'),
                            label: context.l10n.passwordConfirmLabel,
                            labelStyle: fieldLabelStyle,
                            hintText: context.l10n.passwordConfirmLabel,
                            controller: confirmController,
                            messageText: confirmMessage,
                            tone: confirmMessage == null
                                ? AppTextFieldTone.neutral
                                : AppTextFieldTone.destructive,
                            leadingSlotWidth: 32,
                            inputHorizontalPadding: AppSpacing.s,
                            showVisibilityToggle: false,
                            onChanged: (_) => onChanged(),
                            onSubmitted: (_) => onSubmit(),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SetPasswordTitle extends StatelessWidget {
  const _SetPasswordTitle();

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.center,
          child: Text(
            context.l10n.onboardingStepSetPassword,
            style: AppTypography.displayLarge.copyWith(
              color: colors.text.accent,
            ),
            textAlign: TextAlign.center,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          context.l10n.onboardingSetPasswordSubtitle,
          style: AppTypography.bodyMediumStrong.copyWith(
            color: colors.text.accent,
          ),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}

class _SetPasswordBottomActions extends StatelessWidget {
  const _SetPasswordBottomActions({
    required this.submitPhase,
    required this.canSubmit,
    required this.submitError,
    required this.onSubmit,
    required this.idleSubmitLabel,
  });

  final _SetPasswordSubmitPhase submitPhase;
  final bool canSubmit;
  final String? submitError;
  final Future<void> Function() onSubmit;
  final String idleSubmitLabel;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (submitError != null) ...[
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.xs),
            child: Text(
              submitError!,
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.destructive,
              ),
              textAlign: TextAlign.center,
            ),
          ),
        ],
        AppButton(
          key: const ValueKey('set_password_submit_button'),
          onPressed: canSubmit ? onSubmit : null,
          variant: AppButtonVariant.primary,
          minWidth: _SetPasswordContent._buttonMinWidth,
          trailing: const AppIcon(AppIcons.chevronForward),
          child: Text(switch (submitPhase) {
            _SetPasswordSubmitPhase.stoppingSync =>
              context.l10n.onboardingStopSyncing,
            _SetPasswordSubmitPhase.settingPassword =>
              context.l10n.onboardingSettingPassword,
            _SetPasswordSubmitPhase.idle => idleSubmitLabel,
          }),
        ),
      ],
    );
  }
}

class _PasswordFieldBlock extends StatelessWidget {
  const _PasswordFieldBlock({
    required this.child,
    required this.reserveMessageSpace,
  });

  final Widget child;
  final double reserveMessageSpace;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: reserveMessageSpace),
      child: child,
    );
  }
}

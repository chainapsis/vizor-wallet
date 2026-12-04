import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart' show TextField;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../main.dart' show log;
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../rust/api/wallet.dart' as rust_wallet;
import '../../../rust/api/restore.dart' as restore;
import '../../../providers/network_privacy_provider.dart';
import '../../../services/native_date_picker.dart';
import '../import/import_birthday_calendar_overlay.dart'
    show ImportBirthdayCalendarPanel;
import '../import/import_birthday_estimator.dart';
import '../import/restore_discovery_attempt.dart';
import '../shared/onboarding_error_messages.dart';
import '../shared/onboarding_flow_args.dart';
import 'mobile_import_account_discovery_sheet.dart';
import 'mobile_import_birthday_unknown_height_sheet.dart';
import 'mobile_onboarding_progress.dart';
import 'mobile_onboarding_progress_scope.dart';
import 'mobile_onboarding_scaffold.dart';
import '../../../core/formatting/date_format.dart';

enum _BirthdayEntryMode { date, blockHeight }

enum _MobileImportSubmitPhase {
  idle,
  estimating,
  discoveringAccounts,
  stoppingSync,
  importing,
}

/// Mobile wallet-birthday step — Figma `Import — Calendar`
/// (4575:112136): a date / block-height entry toggle and a circular
/// chevron continue button. The date "field" is not typeable — tapping
/// it opens the calendar sheet, which is the only way to pick a date.
/// The block height is a real text field on the system numeric
/// keyboard.
class MobileImportBirthdayScreen extends ConsumerStatefulWidget {
  const MobileImportBirthdayScreen({
    required this.args,
    this.onHeightConfirmed,
    this.position,
    this.loadChainMetadata = true,
    super.key,
  });

  final ImportBirthdayArgs args;

  /// When set, confirming a height delegates to this callback instead
  /// of the software-mnemonic import path — the Keystone flow shares
  /// this screen but imports a hardware UFVK. Thrown errors surface
  /// through the screen's standard error line.
  final Future<void> Function(int height)? onHeightConfirmed;

  /// Semantic position when the birthday screen is reused by a device flow.
  final OnboardingProgressPosition? position;

  /// Test seam — widget tests disable the lightwalletd metadata fetch.
  @visibleForTesting
  final bool loadChainMetadata;

  @override
  ConsumerState<MobileImportBirthdayScreen> createState() =>
      _MobileImportBirthdayScreenState();
}

class _MobileImportBirthdayScreenState
    extends ConsumerState<MobileImportBirthdayScreen> {
  var _mode = _BirthdayEntryMode.date;

  DateTime? _selectedDate;
  final _heightController = TextEditingController();
  final _heightFocus = FocusNode();

  restore.RestoreBirthdayBounds? _restoreBounds;
  RestoreDiscoveryAttempt? _discoveryAttempt;
  int _attemptId = 0;
  int? _pendingBirthdayHeight;
  bool _discoveryFailed = false;
  bool _tableLimited = false;
  bool _discoveryAllowsSkip = true;
  bool _heightAfterTip = false;
  bool _unknownBirthday = false;
  int? _estimatedBirthday;
  int _dateEstimateSeq = 0;

  /// Set once a check has outlasted the connection budget, so it is a lookup
  /// in progress that the user may skip.
  bool _discoverySlow = false;
  Timer? _discoverySlowTimer;

  void _cancelDiscovery() {
    _attemptId++;
    _discoverySlowTimer?.cancel();
    _discoverySlow = false;
    _discoveryAttempt?.cancel();
    _discoveryAttempt = null;
  }

  void _skipSlowDiscovery() {
    if (!_discoverySlow) return;
    _cancelDiscovery();
    setState(() {
      _submitPhase = _MobileImportSubmitPhase.idle;
      _discoveryAllowsSkip = true;
    });
    unawaited(_retryDiscovery(skip: true));
  }

  ImportBirthdayMetadata? _metadata;
  _MobileImportSubmitPhase _submitPhase = _MobileImportSubmitPhase.idle;
  OnboardingSubmitError? _error;

  bool get _isSubmitting =>
      _submitPhase != _MobileImportSubmitPhase.idle &&
      _submitPhase != _MobileImportSubmitPhase.estimating;

  @override
  void initState() {
    super.initState();
    if (ref.read(rpcEndpointProvider).networkName == 'main') {
      _restoreBounds = ref.read(restoreBirthdayBoundsProvider);
    }

    // Repaint the height field's focus ring when it gains/loses the keyboard.
    _heightFocus.addListener(_onHeightFocusChanged);
    if (widget.loadChainMetadata) {
      unawaited(_loadMetadata());
    }
  }

  @override
  void dispose() {
    _cancelDiscovery();
    _heightFocus.removeListener(_onHeightFocusChanged);
    _heightController.dispose();
    _heightFocus.dispose();
    super.dispose();
  }

  void _onHeightFocusChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _loadMetadata() async {
    if (_restoreBounds != null) return;
    try {
      final metadata = await ref
          .read(rpcEndpointFailoverProvider.notifier)
          .runWithEndpointFallback(
            operation:
                'import birthday metadata', // l10n-ignore: operation label
            action: (endpoint) {
              if (!mounted) {
                throw StateError('Birthday metadata load cancelled.');
              }
              return ImportBirthdayEstimator.loadMetadata(endpoint: endpoint);
            },
          );
      if (mounted) setState(() => _metadata = metadata);
    } catch (e) {
      log('MobileImportBirthday: metadata load failed: $e');
    }
  }

  int get _minHeight =>
      _metadata?.saplingActivationHeight ??
      ref.read(rpcEndpointProvider).network.saplingActivationHeight;

  DateTime get _firstDate => _restoreBounds != null
      ? DateTime.fromMillisecondsSinceEpoch(_restoreBounds!.minimumTime * 1000)
      :
        // Mainnet Sapling activation predates every wallet; a fallback only
        // matters while the chain metadata is still loading.
        _metadata?.saplingActivationDate ?? DateTime(2018, 10, 28);

  DateTime get _lastDate => _metadata?.tipDate ?? DateTime.now();

  int? _typedHeight() {
    final text = _heightController.text.trim();
    return text.isEmpty ? null : int.tryParse(text);
  }

  RestoreHeightIssue? get _heightIssue =>
      RestoreBirthdayEstimator.validateHeight(
        _heightController.text,
        minimum: _minHeight,
        maximum: _restoreBounds?.maximumHeight.toInt() ?? 4294967295,
        tipHeight:
            _metadata?.tipHeight ??
            ref.read(rpcEndpointFailoverProvider).lastObservedHeight?.toInt(),
      );
  bool get _heightPlausible => !_heightAfterTip && _heightIssue == null;

  bool get _canContinue => switch (_mode) {
    _BirthdayEntryMode.date => _selectedDate != null,
    _BirthdayEntryMode.blockHeight => _heightPlausible,
  };

  bool get _busy => _submitPhase != _MobileImportSubmitPhase.idle;

  bool get _primaryActionEnabled =>
      !_busy &&
      !_heightAfterTip &&
      switch (_mode) {
        _BirthdayEntryMode.date => true,
        _BirthdayEntryMode.blockHeight => _heightPlausible,
      };

  void _setMode(_BirthdayEntryMode mode) {
    if (_busy || _mode == mode) return;
    setState(() {
      _mode = mode;
      _dateEstimateSeq++;
      _tableLimited = false;
      _heightAfterTip = false;
      _estimatedBirthday = null;
      _unknownBirthday = false;
      _error = null;
      _discoveryFailed = false;
    });
    // The height field owns the system keyboard; the date "field" only
    // opens the calendar sheet.
    if (mode == _BirthdayEntryMode.blockHeight) {
      _heightFocus.requestFocus();
    } else {
      _heightFocus.unfocus();
    }
  }

  Future<void> _pickDate() async {
    if (_busy) return;
    _heightFocus.unfocus();
    final initial = _selectedDate ?? _lastDate;

    DateTime? candidate;
    var picked = false;
    if (Platform.isIOS) {
      // iOS gets an OS-native month/year picker. The Flutter calendar sheet
      // below stays as the fallback for Android and channel failures.
      try {
        candidate = await NativeDatePicker.pickMonthYear(
          initialDate: _selectedDate,
          firstDate: _firstDate,
          lastDate: _lastDate,
          isDarkTheme: AppTheme.of(context) == AppThemeData.dark,
          accentColor: context.colors.text.accent,
        );
        picked = true;
      } catch (e) {
        log('MobileImportBirthday: native date picker failed: $e');
      }
      if (!mounted) return;
    }
    if (!picked) {
      candidate = await showAppMobileSheet<DateTime>(
        context: context,
        // The calendar panel is its own card; drop the sheet surface so
        // only the scrim and the calendar show.
        transparentBackground: true,
        builder: (sheetContext) => Padding(
          padding: const EdgeInsets.all(AppSpacing.sm),
          // mainAxisSize.min so the sheet hugs the calendar instead of
          // claiming the scroll-controlled full height.
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ImportBirthdayCalendarPanel(
                initialMonth: initial,
                selectedDate: _selectedDate,
                firstDate: _firstDate,
                lastDate: _lastDate,
                onDateSelected: (date) => Navigator.of(sheetContext).pop(date),
              ),
            ],
          ),
        ),
      );
    }
    if (candidate == null || !mounted) return;
    setState(() {
      _selectedDate = candidate;
      _tableLimited = false;
      _heightAfterTip = false;
      _estimatedBirthday = null;
      _unknownBirthday = false;
      _error = null;
      _discoveryFailed = false;
    });
    if (_restoreBounds != null) {
      final seq = ++_dateEstimateSeq;
      final birthday = await ref.read(restoreBirthdayDateEstimatorProvider)(
        ref.read(rpcEndpointProvider),
        candidate,
      );
      if (!mounted ||
          seq != _dateEstimateSeq ||
          _mode != _BirthdayEntryMode.date) {
        return;
      }
      setState(() {
        _tableLimited = birthday.tableLimited;
        _estimatedBirthday = birthday.height;
      });
    }
  }

  Future<void> _continue() async {
    if (!_canContinue || _busy) return;
    _heightFocus.unfocus();
    switch (_mode) {
      case _BirthdayEntryMode.blockHeight:
        await _submit(_typedHeight()!);
      case _BirthdayEntryMode.date:
        final estimateId = ++_attemptId;
        setState(() {
          _submitPhase = _MobileImportSubmitPhase.estimating;
          _error = null;
          _discoveryFailed = false;
        });
        try {
          final birthday = _estimatedBirthday != null
              ? RestoreBirthday(
                  height: _estimatedBirthday!,
                  tableLimited: _tableLimited,
                )
              : await (_restoreBounds != null
                    ? ref.read(restoreBirthdayDateEstimatorProvider)(
                        ref.read(rpcEndpointProvider),
                        _selectedDate!,
                      )
                    : RestoreBirthdayEstimator.estimate(
                        endpoint: ref.read(rpcEndpointProvider),
                        selectedDate: _selectedDate!,
                        metadata: _metadata,
                        runWithEndpoint: (action) => ref
                            .read(rpcEndpointFailoverProvider.notifier)
                            .runWithEndpointFallback(
                              operation:
                                  'import birthday estimate', // l10n-ignore: operation label
                              action: action,
                            ),
                      ));
          if (!mounted || estimateId != _attemptId) return;
          _tableLimited = birthday.tableLimited;
          await _submit(birthday.height);
        } catch (e) {
          log('MobileImportBirthday: estimate failed: $e');
          if (!mounted || estimateId != _attemptId) return;
          setState(() {
            _submitPhase = _MobileImportSubmitPhase.idle;
            _error = OnboardingSubmitError.localized(
              (l10n) => l10n.onboardingBirthdayMobileEstimateFailed,
            );
          });
        }
    }
  }

  Future<void> _handlePrimaryAction() async {
    if (!_primaryActionEnabled) return;
    if (_mode == _BirthdayEntryMode.date && _selectedDate == null) {
      await _pickDate();
      return;
    }
    await _continue();
  }

  /// "I can't remember" — like the desktop skip, import from the Sapling
  /// activation height so the wallet scans the whole chain rather than
  /// guessing a birthday.
  Future<void> _skipBirthday() async {
    if (_busy) return;
    _heightFocus.unfocus();
    final confirmed = await showMobileImportBirthdayUnknownHeightSheet(context);
    if (!mounted || !confirmed) return;
    await _submit(_minHeight, unknownBirthday: true);
  }

  Future<void> _retryDiscovery({bool skip = false}) async {
    if (skip && !_discoveryAllowsSkip) return;
    final height = _unknownBirthday || _mode == _BirthdayEntryMode.date
        ? _pendingBirthdayHeight
        : _typedHeight();
    if (height == null ||
        _heightAfterTip ||
        RestoreBirthdayEstimator.validateHeight(
              height.toString(),
              minimum: _minHeight,
              maximum: _restoreBounds?.maximumHeight.toInt() ?? 4294967295,
              tipHeight:
                  _metadata?.tipHeight ??
                  ref
                      .read(rpcEndpointFailoverProvider)
                      .lastObservedHeight
                      ?.toInt(),
            ) !=
            null) {
      return;
    }
    await _submit(
      height,
      skipDiscovery: skip,
      unknownBirthday: _unknownBirthday,
    );
  }

  Future<void> _submit(
    int height, {
    bool skipDiscovery = false,
    bool unknownBirthday = false,
  }) async {
    if (_isSubmitting) return;
    final attemptId = ++_attemptId;
    _pendingBirthdayHeight = height;
    _unknownBirthday = unknownBirthday;
    _discoveryFailed = false;
    final onHeightConfirmed = widget.onHeightConfirmed;
    if (onHeightConfirmed != null) {
      setState(() {
        _submitPhase = _MobileImportSubmitPhase.importing;
        _error = null;
        _discoveryFailed = false;
      });
      try {
        await onHeightConfirmed(height);
        if (!mounted) return;
        setState(() {
          _submitPhase = _MobileImportSubmitPhase.idle;
        });
      } catch (e, st) {
        log('MobileImportBirthday: height confirm failed: $e\n$st');
        if (!mounted) return;
        setState(() {
          _submitPhase = _MobileImportSubmitPhase.idle;
          _error = OnboardingSubmitError.text(
            onboardingSubmitErrorMessage(context.l10n, e),
          );
        });
      }
      return;
    }

    setState(() {
      _submitPhase = _MobileImportSubmitPhase.importing;
      _error = null;
      _discoveryFailed = false;
    });
    try {
      final selectedAdditionalAccountIndices = skipDiscovery
          ? <int>[]
          : await _resolveAdditionalAccountIndices(
              attemptId: attemptId,
              mnemonic: widget.args.mnemonic,
              birthdayHeight: height,
            );
      if (selectedAdditionalAccountIndices == null ||
          !mounted ||
          attemptId != _attemptId) {
        return;
      }
      final setupArgs = SetPasswordScreenArgs.importWallet(
        mnemonic: widget.args.mnemonic,
        bip39Passphrase: widget.args.bip39Passphrase,
        birthdayHeight: height,
        selectedAdditionalAccountIndices: selectedAdditionalAccountIndices,
      );
      // The next step is pushed on top, so Back returns to this screen: a
      // skipped check never passed through the phases that reset this.
      setState(() => _submitPhase = _MobileImportSubmitPhase.idle);
      context.pushOnboarding(
        '/onboarding/customise-account',
        extra: CustomiseAccountArgs(setupArgs: setupArgs),
      );
    } catch (e, st) {
      log('MobileImportBirthday: import failed: $e\n$st');
      if (!mounted || attemptId != _attemptId) return;
      setState(() {
        _submitPhase = _MobileImportSubmitPhase.idle;
        _heightAfterTip =
            e is RestoreDiscoveryException &&
            e.failure == restore.RestoreDiscoveryFailure.birthdayAfterTip;
        _discoveryFailed =
            e is RestoreDiscoveryException &&
            !_heightAfterTip &&
            e.failure != restore.RestoreDiscoveryFailure.cancelled;
        _discoveryAllowsSkip =
            e is! RestoreDiscoveryException || !e.primaryAccountAlreadyExists;
        _error = OnboardingSubmitError.text(
          onboardingSubmitErrorMessage(context.l10n, e),
        );
      });
      return;
    }
  }

  Future<List<int>?> _resolveAdditionalAccountIndices({
    required int attemptId,
    required String mnemonic,
    required int birthdayHeight,
  }) async {
    setState(() {
      _submitPhase = _MobileImportSubmitPhase.discoveringAccounts;
      _error = null;
      _discoveryFailed = false;
    });

    final privacy = ref.read(networkPrivacyProvider);
    final attempt = ref.read(restoreDiscoveryAttemptFactoryProvider)(
      privacy.targetTorEnabled ?? privacy.torEnabled,
    );
    _discoveryAttempt = attempt;
    final firstAccount =
        ref.read(accountProvider).value?.accounts.isEmpty ?? true;
    _discoverySlowTimer?.cancel();
    _discoverySlowTimer = Timer(attempt.budget, () {
      if (!mounted || !identical(_discoveryAttempt, attempt)) return;
      // Skipping imports the first account, so it is offered only when the
      // wallet is known not to hold it yet.
      if (firstAccount || attempt.primaryAccountAlreadyExists == false) {
        setState(() => _discoverySlow = true);
      }
    });
    late final rust_wallet.SoftwareWalletImportDiscoveryResult discovery;
    try {
      discovery = await ref
          .read(accountProvider.notifier)
          .discoverAdditionalSoftwareAccountsForRestore(
            attempt: attempt,
            mnemonic: mnemonic,
            bip39Passphrase: widget.args.bip39Passphrase,
            birthdayHeight: birthdayHeight,
          );
    } catch (e) {
      if (e is RestoreDiscoveryException) rethrow;
      throw const RestoreDiscoveryException(
        restore.RestoreDiscoveryFailure.local,
      );
    } finally {
      attempt.close();
      if (identical(_discoveryAttempt, attempt)) {
        _discoveryAttempt = null;
        _discoverySlowTimer?.cancel();
        _discoverySlow = false;
      }
    }
    if (!mounted || attemptId != _attemptId) return null;
    if (discovery.primaryAccountAlreadyExists && discovery.accounts.isEmpty) {
      throw const RestoreNoAdditionalAccountsException();
    }
    final candidates = discovery.accounts;
    if (candidates.isEmpty) {
      setState(() {
        _submitPhase = _MobileImportSubmitPhase.idle;
      });
      return const [];
    }

    setState(() {
      _submitPhase = _MobileImportSubmitPhase.idle;
    });
    return showMobileImportAccountDiscoverySheet(
      context: context,
      accounts: candidates,
      allowEmptySelection: !discovery.primaryAccountAlreadyExists,
      bip44CoinType: ref.read(rpcEndpointProvider).network.coinType,
      loadTransparentBalance: _loadAccountDiscoveryTransparentBalance,
    );
  }

  Future<BigInt> _loadAccountDiscoveryTransparentBalance(
    rust_wallet.SoftwareWalletDiscoveredAccount account,
  ) {
    return ref
        .read(accountProvider.notifier)
        .previewSoftwareAccountTransparentBalance(
          mnemonic: widget.args.mnemonic,
          bip39Passphrase: widget.args.bip39Passphrase,
          accountIndex: account.zip32AccountIndex,
        );
  }

  String? get _statusMessage => switch (_submitPhase) {
    _MobileImportSubmitPhase.idle => null,
    _MobileImportSubmitPhase.estimating =>
      context.l10n.onboardingBirthdayStatusEstimating,
    _MobileImportSubmitPhase.discoveringAccounts =>
      context.l10n.onboardingCheckingAccounts,
    _MobileImportSubmitPhase.stoppingSync =>
      context.l10n.onboardingBirthdayStatusPausingSync,
    _MobileImportSubmitPhase.importing =>
      context.l10n.onboardingBirthdayStatusImporting,
  };

  String _formattedDate(DateTime date) => Platform.isIOS
      ? formatNumericMonthYear(date, context.l10n.localeName)
      : formatNumericDate(date, context.l10n.localeName);

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDateMode = _mode == _BirthdayEntryMode.date;
    final needsDate = isDateMode && _selectedDate == null;
    final primaryLabel = needsDate
        ? Platform.isIOS
              ? context.l10n.onboardingBirthdaySelectMonth
              : context.l10n.onboardingBirthdaySelectDate
        : context.l10n.onboardingNext;
    final primaryTrailing = needsDate
        ? AppIcons.calendar
        : AppIcons.chevronForward;

    return MobileOnboardingStepScaffold(
      progress:
          widget.position?.value ??
          MobileOnboardingProgressScope.of(
            context,
          ).at(OnboardingFlow.importWallet, OnboardingStage.birthday).value,
      onBack:
          _isSubmitting &&
              _submitPhase != _MobileImportSubmitPhase.discoveringAccounts
          ? null
          : () {
              _cancelDiscovery();
              if (_submitPhase ==
                  _MobileImportSubmitPhase.discoveringAccounts) {
                setState(() => _submitPhase = _MobileImportSubmitPhase.idle);
              }
              Navigator.of(context).maybePop();
            },
      title: context.l10n.onboardingBirthdayTitle,
      // Two 25 px lines like the Figma subtitle block.
      subtitle: context.l10n.onboardingBirthdaySubtitleMobile,
      // Keep the primary flow action last in the bottom stack. The
      // earliest-height fallback remains secondary and still requires
      // confirmation before scanning from zero.
      bottomArea: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_discoveryFailed) ...[
            if (_discoveryAllowsSkip)
              Text(
                context.l10n.onboardingBirthdayDiscoverySkipHint,
                textAlign: TextAlign.center,
                style: AppTypography.bodyMedium.copyWith(
                  color: colors.text.muted,
                ),
              ),
            AppButton(
              key: const ValueKey('restore_discovery_retry'),
              expand: true,
              onPressed: () => _retryDiscovery(),
              child: Text(context.l10n.commonRetry),
            ),
            if (_discoveryAllowsSkip)
              AppButton(
                key: const ValueKey('restore_discovery_skip'),
                expand: true,
                variant: AppButtonVariant.ghost,
                onPressed: () => _retryDiscovery(skip: true),
                child: Text(context.l10n.commonSkip),
              ),
          ] else ...[
            // A long check keeps both buttons where they are: the hint grows
            // in above them and Skip takes the secondary slot, so nothing
            // lands under a finger resting on the disabled Next.
            AnimatedSize(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 200),
              curve: const Cubic(0.23, 1, 0.32, 1),
              alignment: Alignment.bottomCenter,
              child: _discoverySlow
                  ? Padding(
                      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                      child: Text(
                        context.l10n.onboardingBirthdayDiscoverySlowHint,
                        textAlign: TextAlign.center,
                        style: AppTypography.bodyMedium.copyWith(
                          color: colors.text.muted,
                        ),
                      ),
                    )
                  : const SizedBox(width: double.infinity),
            ),
            if (_discoverySlow)
              AppButton(
                key: const ValueKey('restore_discovery_skip_waiting'),
                expand: true,
                variant: AppButtonVariant.ghost,
                onPressed: _skipSlowDiscovery,
                child: Text(context.l10n.commonSkip),
              )
            else
              AppButton(
                key: const ValueKey('mobile_import_birthday_skip'),
                variant: AppButtonVariant.ghost,
                expand: true,
                constrainContent: true,
                onPressed: _busy ? null : () => unawaited(_skipBirthday()),
                child: Text(
                  context.l10n.onboardingBirthdayDontRemember,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            const SizedBox(height: AppSpacing.xs),
            AppButton(
              key: const ValueKey('mobile_import_birthday_continue'),
              expand: true,
              onPressed: _primaryActionEnabled
                  ? () => unawaited(_handlePrimaryAction())
                  : null,
              trailing: AppIcon(primaryTrailing),
              child: Text(primaryLabel),
            ),
          ],
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Tabs size to their content and only scale down on very narrow
          // screens — a 50/50 Flexible split clipped the longer label.
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _ModeTab(
                  key: const ValueKey('mobile_import_birthday_mode_date'),
                  iconName: AppIcons.calendar,
                  label: Platform.isIOS
                      ? context.l10n.onboardingBirthdayEnterMonth
                      : context.l10n.onboardingBirthdayEnterDate,
                  selected: isDateMode,
                  onTap: () => _setMode(_BirthdayEntryMode.date),
                ),
                const SizedBox(width: AppSpacing.sm),
                _ModeTab(
                  key: const ValueKey('mobile_import_birthday_mode_height'),
                  iconName: AppIcons.block,
                  label: context.l10n.onboardingBirthdayEnterBlockHeight,
                  selected: !isDateMode,
                  onTap: () => _setMode(_BirthdayEntryMode.blockHeight),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          // 61-high 2 px-bordered field per the Figma entry row.
          isDateMode
              ? _DateFieldButton(
                  date: _selectedDate,
                  formatted: _selectedDate == null
                      ? null
                      : _formattedDate(_selectedDate!),
                  enabled: !_busy,
                  onTap: () => unawaited(_pickDate()),
                )
              : _FieldShell(
                  focused: _heightFocus.hasFocus,
                  child: Row(
                    children: [
                      Expanded(
                        child: Stack(
                          alignment: Alignment.centerLeft,
                          children: [
                            if (_heightController.text.isEmpty)
                              IgnorePointer(
                                child: Text(
                                  context.l10n.onboardingBlockHeight,
                                  maxLines: 1,
                                  style: AppTypography.headlineSmall.copyWith(
                                    color: colors.text.muted,
                                  ),
                                ),
                              ),
                            // A real TextField (bare, no decoration) rather
                            // than raw EditableText so long-press selection
                            // and the paste menu work; the shell owns all
                            // visible chrome.
                            TextField(
                              key: const ValueKey(
                                'mobile_import_birthday_height',
                              ),
                              controller: _heightController,
                              focusNode: _heightFocus,
                              autofocus: true,
                              readOnly: _busy,
                              keyboardType: TextInputType.number,
                              inputFormatters: [
                                FilteringTextInputFormatter.digitsOnly,
                                LengthLimitingTextInputFormatter(10),
                              ],
                              onChanged: (_) => setState(() {
                                _error = null;
                                _discoveryFailed = false;
                                _heightAfterTip = false;
                                _tableLimited = false;
                                _unknownBirthday = false;
                              }),
                              maxLines: 1,
                              style: AppTypography.headlineSmall.copyWith(
                                color: colors.text.accent,
                              ),
                              cursorColor: colors.text.accent,
                              decoration: null,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
          const SizedBox(height: AppSpacing.s),
          if (_tableLimited)
            Text(
              context.l10n.onboardingBirthdayTableLimited,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.muted,
              ),
            ),
          if (!isDateMode &&
              _heightController.text.isNotEmpty &&
              _heightIssue != null)
            Text(
              _heightIssue == RestoreHeightIssue.aboveMaximum
                  ? context.l10n.onboardingBirthdayHeightFuture
                  : context.l10n.onboardingBirthdayHeightMinimum(
                      _minHeight.toString(),
                    ),
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.destructive,
              ),
            ),
          if (_error != null)
            Text(
              _error!.resolve(context.l10n),
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.destructive,
              ),
            )
          else if (_statusMessage != null)
            // Figma `Import — Estimating` (4752:27008): a spinner + Label M
            // SemiBold in text.accent, centered, sitting ~24px (spacing/md)
            // below the field rather than tight against it.
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.s),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AppIcon(AppIcons.loader, size: 20, color: colors.icon.accent),
                  const SizedBox(width: AppSpacing.sm),
                  Text(
                    _statusMessage!,
                    textAlign: TextAlign.center,
                    style: AppTypography.labelLarge.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colors.text.accent,
                    ),
                  ),
                ],
              ),
            )
          else if (!isDateMode)
            Text(
              _metadata == null
                  ? context.l10n.onboardingBirthdayHeightAtLeast(
                      _minHeight.toString(),
                    )
                  : context.l10n.onboardingBirthdayHeightBetween(
                      _minHeight.toString(),
                      _metadata!.tipHeight.toString(),
                    ),
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.muted,
              ),
            ),
        ],
      ),
    );
  }
}

/// One side of the date / block-height entry toggle.
class _ModeTab extends StatelessWidget {
  const _ModeTab({
    required this.iconName,
    required this.label,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final String iconName;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    // Figma `Simple Tabs`: both tabs use Body M on text.accent; the
    // inactive one is the same content at 50% opacity, and the active one
    // is the medium weight.
    final tab = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppIcon(iconName, size: AppIconSize.medium, color: colors.icon.accent),
        const SizedBox(width: AppSpacing.xxs),
        Text(
          label,
          maxLines: 1,
          style:
              (selected
                      ? AppTypography.bodyMediumStrong
                      : AppTypography.bodyMedium)
                  .copyWith(color: colors.text.accent),
        ),
      ],
    );
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          height: 44,
          child: Opacity(opacity: selected ? 1 : 0.5, child: tab),
        ),
      ),
    );
  }
}

/// The Figma entry-row field chrome shared by both modes.
class _FieldShell extends StatelessWidget {
  const _FieldShell({required this.child, this.focused = false});

  final Widget child;

  /// Shows the inverse focus ring while the field owns the keyboard. The
  /// resting state has no visible border — the previous always-on 2px
  /// border read as a permanent focus state.
  final bool focused;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    // Raised white card (surface.input.primary fill, radius 16, layered subtle
    // shadow) with a focus-only inverse outline — mirrors MobileTextField.
    return Container(
      height: AppInputSizing.height,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s),
      decoration: BoxDecoration(
        color: colors.surface.input.primary,
        borderRadius: BorderRadius.circular(AppInputSizing.radius),
        border: Border.all(
          color: focused ? colors.background.inverse : const Color(0x00000000),
          width: 1.5,
          strokeAlign: BorderSide.strokeAlignInside,
        ),
        boxShadow: [
          BoxShadow(color: colors.shadows.subtle, blurRadius: 1),
          BoxShadow(
            color: colors.shadows.subtle,
            offset: const Offset(0, 2),
            blurRadius: 4,
          ),
          BoxShadow(
            color: colors.shadows.subtle,
            offset: const Offset(0, 1),
            blurRadius: 2,
          ),
          BoxShadow(color: colors.shadows.subtle, blurRadius: 1),
        ],
      ),
      child: child,
    );
  }
}

/// The date "field" — looks like the entry field but is not typeable;
/// tapping anywhere on it opens the native picker or fallback calendar.
class _DateFieldButton extends StatelessWidget {
  const _DateFieldButton({
    required this.date,
    required this.formatted,
    required this.enabled,
    required this.onTap,
  });

  final DateTime? date;
  final String? formatted;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Semantics(
      button: true,
      label: Platform.isIOS
          ? context.l10n.onboardingBirthdayPickMonth
          : context.l10n.onboardingBirthdayPickDate,
      child: GestureDetector(
        key: const ValueKey('mobile_import_birthday_date'),
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? onTap : null,
        child: _FieldShell(
          child: Row(
            children: [
              Expanded(
                child: Text(
                  formatted ??
                      (Platform.isIOS
                          ? context.l10n.onboardingBirthdayMonthHint
                          : context.l10n.onboardingBirthdayDateHint),
                  key: const ValueKey('mobile_import_birthday_date_text'),
                  maxLines: 1,
                  style: AppTypography.headlineSmall.copyWith(
                    color: formatted == null
                        ? colors.text.muted
                        : colors.text.accent,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              AppIcon(AppIcons.calendar, size: 24, color: colors.icon.accent),
            ],
          ),
        ),
      ),
    );
  }
}

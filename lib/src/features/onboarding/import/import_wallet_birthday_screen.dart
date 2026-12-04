import 'dart:async';

import 'package:flutter/material.dart' as material;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/l10n.dart';
import 'desktop_import_navigation.dart';
import '../../../../main.dart' show log;
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../rust/api/wallet.dart' as rust_wallet;
import '../../../rust/api/restore.dart' as restore;
import '../../../providers/network_privacy_provider.dart';
import '../ledger/ledger_connect_screen.dart';
import '../shared/onboarding_error_messages.dart';
import '../shared/onboarding_flow_args.dart';
import 'import_account_discovery_modal.dart';
import 'import_birthday_estimator.dart';
import 'restore_discovery_attempt.dart';
import 'import_birthday_calendar_overlay.dart';
import 'import_birthday_unknown_height_modal.dart';
import 'import_split_view.dart';
import '../../../core/formatting/date_format.dart';

enum ImportBirthdayTab { date, blockHeight }

typedef ImportBirthdaySelectedCallback = Future<void> Function(int height);

enum ImportWalletBirthdayPresentation { importWallet, ledger }

enum _ImportWalletSubmitPhase {
  idle,
  discoveringAccounts,
  stoppingSync,
  importing,
}

class ImportWalletBirthdayScreen extends ConsumerStatefulWidget {
  const ImportWalletBirthdayScreen({required this.args, super.key})
    : presentation = ImportWalletBirthdayPresentation.importWallet,
      onBirthdaySelected = null;

  const ImportWalletBirthdayScreen.ledger({
    required this.onBirthdaySelected,
    super.key,
  }) : args = null,
       presentation = ImportWalletBirthdayPresentation.ledger;

  final ImportBirthdayArgs? args;
  final ImportWalletBirthdayPresentation presentation;
  final ImportBirthdaySelectedCallback? onBirthdaySelected;

  @override
  ConsumerState<ImportWalletBirthdayScreen> createState() =>
      _ImportWalletBirthdayScreenState();
}

class _ImportWalletBirthdayScreenState
    extends ConsumerState<ImportWalletBirthdayScreen> {
  static const _titleWidth = 396.0;
  static const _subtitleWidth = 226.0;
  static const _widgetWidth = 304.0;
  static const _fieldWidth = 256.0;
  static const _buttonWidth = 230.0;
  static const _messageHeight = 16.0;

  late final TextEditingController _manualHeightController;
  late final FocusNode _manualHeightFocusNode;

  restore.RestoreBirthdayBounds? _restoreBounds;
  RestoreDiscoveryAttempt? _discoveryAttempt;
  int _attemptId = 0;
  int? _pendingBirthdayHeight;
  bool _discoveryFailed = false;
  bool _tableLimited = false;
  bool _discoveryAllowsSkip = true;
  bool _heightAfterTip = false;
  bool _unknownBirthday = false;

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
      _submitPhase = _ImportWalletSubmitPhase.idle;
      _discoveryAllowsSkip = true;
    });
    unawaited(_retryDiscovery(skip: true));
  }

  ImportBirthdayMetadata? _metadata;
  ImportBirthdayTab _activeTab = ImportBirthdayTab.date;
  DateTime? _selectedDate;
  int? _birthdayHeight;
  bool _isEstimating = false;
  bool _isCalendarOpen = false;
  bool _isUnknownBirthdayConfirmOpen = false;
  _ImportWalletSubmitPhase _submitPhase = _ImportWalletSubmitPhase.idle;
  List<rust_wallet.SoftwareWalletDiscoveredAccount>?
  _accountDiscoveryCandidates;
  Completer<List<int>?>? _accountDiscoveryCompleter;
  bool _accountDiscoveryAllowsEmptySelection = true;
  bool _metadataFailed = false;
  OnboardingSubmitError? _submitError;
  DateTime? _calendarInitialDate;
  int _estimateSeq = 0;

  bool get _isSubmitting => _submitPhase != _ImportWalletSubmitPhase.idle;

  @override
  void initState() {
    super.initState();
    if (ref.read(rpcEndpointProvider).networkName == 'main') {
      _restoreBounds = ref.read(restoreBirthdayBoundsProvider);
    }

    final initialBirthdayHeight = widget.args?.initialBirthdayHeight;
    if (initialBirthdayHeight != null) {
      _activeTab = ImportBirthdayTab.blockHeight;
    }
    _manualHeightController = TextEditingController(
      text: initialBirthdayHeight?.toString() ?? '',
    );
    _manualHeightFocusNode = FocusNode()..addListener(_handleFocusChanged);
    _loadMetadata();
  }

  @override
  void dispose() {
    _cancelDiscovery();
    _completeAccountDiscovery(null);
    _manualHeightFocusNode
      ..removeListener(_handleFocusChanged)
      ..dispose();
    _manualHeightController.dispose();
    super.dispose();
  }

  void _handleFocusChanged() {
    if (mounted) setState(() {});
  }

  int get _minimumBirthdayHeight =>
      ref.read(rpcEndpointProvider).network.saplingActivationHeight;

  Future<void> _loadMetadata() async {
    if (_restoreBounds != null) return;
    setState(() {
      _metadataFailed = false;
    });

    try {
      final metadata = await ref
          .read(rpcEndpointFailoverProvider.notifier)
          .runWithEndpointFallback(
            operation:
                'import birthday metadata', // l10n-ignore: operation label
            action:
                (endpoint) =>
                    ImportBirthdayEstimator.loadMetadata(endpoint: endpoint),
          );
      if (!mounted) return;
      setState(() {
        _metadata = metadata;
      });

      if (_selectedDate != null && _birthdayHeight == null) {
        await _estimateSelectedDate(_selectedDate!);
      }
    } catch (e, st) {
      log('ImportWalletBirthdayScreen._loadMetadata: ERROR: $e\n$st');
      if (!mounted) return;
      setState(() {
        _metadataFailed = true;
      });
    }
  }

  Future<void> _estimateSelectedDate(DateTime date) async {
    final seq = ++_estimateSeq;
    setState(() {
      _selectedDate = date;
      _heightAfterTip = false;
      _tableLimited = false;
      _birthdayHeight = null;
      _isEstimating = true;
      _submitError = null;
      _discoveryFailed = false;
    });

    try {
      final estimatedHeight =
          await (_restoreBounds != null
              ? ref.read(restoreBirthdayDateEstimatorProvider)(
                ref.read(rpcEndpointProvider),
                date,
              )
              : RestoreBirthdayEstimator.estimate(
                endpoint: ref.read(rpcEndpointProvider),
                selectedDate: date,
                metadata: _metadata,
                runWithEndpoint:
                    (action) => ref
                        .read(rpcEndpointFailoverProvider.notifier)
                        .runWithEndpointFallback(
                          operation:
                              'import birthday estimate', // l10n-ignore: operation label
                          action: action,
                        ),
              ));
      if (!mounted || seq != _estimateSeq) return;
      setState(() {
        _selectedDate = date;
        _birthdayHeight = estimatedHeight.height;
        _tableLimited = estimatedHeight.tableLimited;
        _isEstimating = false;
      });
    } catch (e, st) {
      log('ImportWalletBirthdayScreen._estimateSelectedDate: ERROR: $e\n$st');
      if (!mounted || seq != _estimateSeq) return;
      setState(() {
        _isEstimating = false;
        _submitError = OnboardingSubmitError.localized(
          (l10n) => l10n.onboardingBirthdayEstimateFailed,
        );
      });
    }
  }

  void _handleTabSelected(ImportBirthdayTab tab) {
    if (_isSubmitting || tab == _activeTab) return;
    _tableLimited = false;
    _heightAfterTip = false;
    if (tab == ImportBirthdayTab.blockHeight) {
      _estimateSeq++;
      setState(() {
        _activeTab = tab;
        _isEstimating = false;
        _submitError = null;
        _discoveryFailed = false;
      });
      return;
    }

    setState(() {
      _activeTab = tab;
      _submitError = null;
      _discoveryFailed = false;
    });
    if (tab == ImportBirthdayTab.date &&
        _selectedDate != null &&
        _birthdayHeight == null &&
        !_isEstimating) {
      _estimateSelectedDate(_selectedDate!);
    }
  }

  Future<void> _pickDate() async {
    final firstDate = _calendarFirstDate;
    final lastDate = _calendarLastDate;
    final initialDate = _clampDate(
      _selectedDate ?? lastDate,
      firstDate,
      lastDate,
    );

    setState(() {
      _calendarInitialDate = initialDate;
      _isCalendarOpen = true;
      _submitError = null;
      _discoveryFailed = false;
    });
  }

  void _dismissCalendar() {
    if (!_isCalendarOpen) return;
    setState(() {
      _isCalendarOpen = false;
    });
  }

  void _showUnknownBirthdayConfirmation() {
    if (_isSubmitting) return;
    setState(() {
      _isCalendarOpen = false;
      _isUnknownBirthdayConfirmOpen = true;
      _submitError = null;
      _discoveryFailed = false;
    });
  }

  void _dismissUnknownBirthdayConfirmation() {
    if (!_isUnknownBirthdayConfirmOpen) return;
    setState(() {
      _isUnknownBirthdayConfirmOpen = false;
    });
  }

  void _confirmAccountDiscovery(List<int> accountIndices) {
    _completeAccountDiscovery(accountIndices, updateState: true);
  }

  void _dismissAccountDiscovery() {
    _completeAccountDiscovery(null, updateState: true);
    setState(() {
      _submitPhase = _ImportWalletSubmitPhase.idle;
    });
  }

  void _completeAccountDiscovery(
    List<int>? accountIndices, {
    bool updateState = false,
  }) {
    final completer = _accountDiscoveryCompleter;
    void clearDiscoveryState() {
      _accountDiscoveryCandidates = null;
      _accountDiscoveryCompleter = null;
      _accountDiscoveryAllowsEmptySelection = true;
    }

    if (updateState && mounted) {
      setState(clearDiscoveryState);
    } else {
      clearDiscoveryState();
    }

    if (completer != null && !completer.isCompleted) {
      completer.complete(accountIndices);
    }
  }

  Future<void> _confirmUnknownBirthday() async {
    if (_isSubmitting) return;
    setState(() {
      _isUnknownBirthdayConfirmOpen = false;
    });
    await _submit(
      birthdayHeightOverride: _minimumBirthdayHeight,
      unknownBirthday: true,
    );
  }

  Future<void> _handleCalendarDateSelected(DateTime selected) async {
    setState(() {
      _isCalendarOpen = false;
    });
    await _estimateSelectedDate(selected);
  }

  DateTime get _calendarFirstDate {
    final metadataDate =
        _restoreBounds == null
            ? _metadata?.saplingActivationDate
            : DateTime.fromMillisecondsSinceEpoch(
              _restoreBounds!.minimumTime * 1000,
            );
    if (metadataDate != null) return metadataDate;

    final networkName = ref.read(rpcEndpointProvider).networkName;
    if (networkName == 'regtest') {
      return _dateOnly(DateTime.now().subtract(const Duration(days: 6)));
    }

    // UI-only fallback so the picker can open while endpoint metadata loads.
    // The eventual height estimate still clamps pre-Sapling dates correctly.
    return DateTime(2016, 10, 28);
  }

  DateTime get _calendarLastDate {
    final firstDate = _calendarFirstDate;
    final lastDate = _dateOnly(_metadata?.tipDate ?? DateTime.now());
    if (lastDate.isBefore(firstDate)) return firstDate;
    return lastDate;
  }

  Future<void> _retryDiscovery({bool skip = false}) async {
    if (skip && !_discoveryAllowsSkip) return;
    final height =
        _unknownBirthday || _activeTab == ImportBirthdayTab.date
            ? _pendingBirthdayHeight
            : _validatedManualHeight;
    if (height == null ||
        _heightAfterTip ||
        RestoreBirthdayEstimator.validateHeight(
              height.toString(),
              minimum: _minimumBirthdayHeight,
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
      birthdayHeightOverride: height,
      skipDiscovery: skip,
      unknownBirthday: _unknownBirthday,
    );
  }

  Future<void> _submit({
    int? birthdayHeightOverride,
    bool skipDiscovery = false,
    bool unknownBirthday = false,
  }) async {
    final birthdayHeight = birthdayHeightOverride ?? _resolvedBirthdayHeight();
    if (_isSubmitting || birthdayHeight == null) {
      return;
    }

    final attemptId = ++_attemptId;
    _pendingBirthdayHeight = birthdayHeight;
    _unknownBirthday = unknownBirthday;
    _discoveryFailed = false;
    setState(() {
      _submitPhase = _ImportWalletSubmitPhase.importing;
      _submitError = null;
      _discoveryFailed = false;
    });

    try {
      final onBirthdaySelected = widget.onBirthdaySelected;
      if (onBirthdaySelected != null) {
        await onBirthdaySelected(birthdayHeight);
        if (!mounted) return;
        setState(() => _submitPhase = _ImportWalletSubmitPhase.idle);
        return;
      }

      final args = widget.args!;
      final mnemonic = args.mnemonic;

      final selectedAdditionalAccountIndices =
          skipDiscovery
              ? <int>[]
              : await _resolveAdditionalAccountIndices(
                attemptId: attemptId,
                mnemonic: mnemonic,
                birthdayHeight: birthdayHeight,
              );
      if (selectedAdditionalAccountIndices == null ||
          !mounted ||
          attemptId != _attemptId) {
        return;
      }
      final setupArgs = SetPasswordScreenArgs.importWallet(
        mnemonic: mnemonic,
        bip39Passphrase: args.bip39Passphrase,
        birthdayHeight: birthdayHeight,
        selectedAdditionalAccountIndices: selectedAdditionalAccountIndices,
      );
      context.go(
        desktopImportLocation(context, '/import/customise-account'),
        extra: CustomiseAccountArgs(setupArgs: setupArgs),
      );
    } catch (e, st) {
      log('ImportWalletBirthdayScreen._submit: ERROR: $e\n$st');
      if (!mounted || attemptId != _attemptId) return;
      setState(() {
        _submitPhase = _ImportWalletSubmitPhase.idle;
        _heightAfterTip =
            e is RestoreDiscoveryException &&
            e.failure == restore.RestoreDiscoveryFailure.birthdayAfterTip;
        _discoveryFailed =
            e is RestoreDiscoveryException &&
            !_heightAfterTip &&
            e.failure != restore.RestoreDiscoveryFailure.cancelled;
        _discoveryAllowsSkip =
            e is! RestoreDiscoveryException || !e.primaryAccountAlreadyExists;
        _submitError = OnboardingSubmitError.text(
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
      _submitPhase = _ImportWalletSubmitPhase.discoveringAccounts;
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
            bip39Passphrase: widget.args!.bip39Passphrase,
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
    if (candidates.isEmpty) return const [];

    final completer = Completer<List<int>?>();
    setState(() {
      _accountDiscoveryCandidates = candidates;
      _accountDiscoveryCompleter = completer;
      _accountDiscoveryAllowsEmptySelection =
          !discovery.primaryAccountAlreadyExists;
      _submitPhase = _ImportWalletSubmitPhase.idle;
    });
    return completer.future;
  }

  int? _resolvedBirthdayHeight() {
    return switch (_activeTab) {
      ImportBirthdayTab.date => _birthdayHeight,
      ImportBirthdayTab.blockHeight => _validatedManualHeight,
    };
  }

  RestoreHeightIssue? get _heightIssue =>
      RestoreBirthdayEstimator.validateHeight(
        _manualHeightController.text,
        minimum: _minimumBirthdayHeight,
        maximum: _restoreBounds?.maximumHeight.toInt() ?? 4294967295,
        tipHeight:
            _metadata?.tipHeight ??
            ref.read(rpcEndpointFailoverProvider).lastObservedHeight?.toInt(),
      );

  int? get _validatedManualHeight =>
      !_heightAfterTip && _heightIssue == null
          ? int.tryParse(_manualHeightController.text.trim())
          : null;

  String? get _manualHeightError {
    if (_heightAfterTip) return context.l10n.onboardingBirthdayHeightFuture;
    if (_manualHeightController.text.trim().isEmpty) return null;
    return switch (_heightIssue) {
      RestoreHeightIssue.belowMinimum => context.l10n
          .onboardingBirthdayHeightMinimum(_minimumBirthdayHeight.toString()),
      RestoreHeightIssue.aboveMaximum =>
        context.l10n.onboardingBirthdayHeightFuture,
      null => null,
    };
  }

  String? get _dateMessage {
    if (_heightAfterTip) return context.l10n.onboardingBirthdayHeightFuture;
    if (_tableLimited) return context.l10n.onboardingBirthdayTableLimited;
    if (_metadataFailed) return context.l10n.onboardingBirthdayMetadataFailed;
    return null;
  }

  bool get _isSubmitEnabled {
    return switch (_activeTab) {
      ImportBirthdayTab.date =>
        _birthdayHeight != null &&
            !_heightAfterTip &&
            !_isSubmitting &&
            !_isEstimating,
      ImportBirthdayTab.blockHeight =>
        _validatedManualHeight != null && !_isSubmitting,
    };
  }

  Widget _buildPresentation({required Widget child, Widget? overlay}) {
    if (widget.presentation == ImportWalletBirthdayPresentation.ledger) {
      return LedgerOnboardingShell(
        activeStep: LedgerOnboardingStep.birthday,
        backTarget: OnboardingBackTarget.route(
          label: context.l10n.commonConnectLedger,
          routePath: desktopImportLocation(context, '/onboarding/ledger'),
        ),
        overlay: overlay,
        child: child,
      );
    }

    final args = widget.args!;
    return ImportOnboardingTrailingPane(
      backTarget: OnboardingBackTarget.callback(
        label: ImportOnboardingStep.secretPassphrase.label(context.l10n),
        onTap: () {
          _cancelDiscovery();
          if (_submitPhase == _ImportWalletSubmitPhase.discoveringAccounts) {
            setState(() => _submitPhase = _ImportWalletSubmitPhase.idle);
          }
          context.go(
            desktopImportLocation(context, '/import'),
            extra: ImportSecretPassphraseArgs(
              mnemonic: args.mnemonic,
              bip39Passphrase: args.bip39Passphrase,
            ),
          );
        },
      ),
      overlay: overlay,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final activeTab = _activeTab;
    final calendarFirstDate = _calendarFirstDate;
    final calendarLastDate = _calendarLastDate;
    final l10n = context.l10n;
    final checkingAccounts =
        _submitPhase == _ImportWalletSubmitPhase.discoveringAccounts;
    final buttonLabel = switch (_submitPhase) {
      _ImportWalletSubmitPhase.discoveringAccounts =>
        l10n.onboardingCheckingAccounts,
      _ImportWalletSubmitPhase.stoppingSync => l10n.onboardingStopSyncing,
      _ImportWalletSubmitPhase.importing => l10n.commonImporting,
      _ImportWalletSubmitPhase.idle =>
        activeTab == ImportBirthdayTab.date && _isEstimating
            ? l10n.onboardingEstimating
            : l10n.commonContinue,
    };

    return _buildPresentation(
      overlay:
          _accountDiscoveryCandidates != null
              ? ImportAccountDiscoveryModal(
                accounts: _accountDiscoveryCandidates!,
                allowEmptySelection: _accountDiscoveryAllowsEmptySelection,
                bip44CoinType: ref.read(rpcEndpointProvider).network.coinType,
                loadTransparentBalance: _loadAccountDiscoveryTransparentBalance,
                onConfirm: _confirmAccountDiscovery,
                onCancel: _dismissAccountDiscovery,
              )
              : _isUnknownBirthdayConfirmOpen
              ? ImportBirthdayUnknownHeightModal(
                onConfirm: _confirmUnknownBirthday,
                onCancel: _dismissUnknownBirthdayConfirmation,
              )
              : _isCalendarOpen
              ? ImportBirthdayCalendarOverlay(
                initialMonth: _calendarInitialDate ?? calendarLastDate,
                selectedDate: _selectedDate,
                firstDate: calendarFirstDate,
                lastDate: calendarLastDate,
                onDismiss: _dismissCalendar,
                onDateSelected: _handleCalendarDateSelected,
              )
              : null,
      child: Column(
        children: [
          Expanded(
            child: Column(
              children: [
                Expanded(
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: AppSpacing.s,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            width: _titleWidth,
                            child: Text(
                              context.l10n.onboardingBirthdayTitle,
                              style: AppTypography.displayLarge.copyWith(
                                color: context.colors.text.accent,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ),
                          const SizedBox(height: AppSpacing.sm),
                          SizedBox(
                            width: _subtitleWidth,
                            child: Text(
                              context.l10n.onboardingIntroSubtitle,
                              style: AppTypography.bodyMedium.copyWith(
                                color: context.colors.text.primary,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ),
                          // Figma On Page Content gap (Spacing/base = 32).
                          const SizedBox(height: AppSpacing.base),
                          SizedBox(
                            width: _widgetWidth,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _BirthdayTabRow(
                                  activeTab: activeTab,
                                  onTabSelected: _handleTabSelected,
                                ),
                                const SizedBox(height: AppSpacing.md),
                                if (activeTab == ImportBirthdayTab.date)
                                  _DatePickerField(
                                    width: _fieldWidth,
                                    valueText:
                                        _selectedDate == null
                                            ? null
                                            : formatNumericDate(
                                              _selectedDate!,
                                              context.l10n.localeName,
                                            ),
                                    enabled: !_isSubmitting,
                                    onTap: _pickDate,
                                  )
                                else
                                  _BlockHeightField(
                                    controller: _manualHeightController,
                                    focusNode: _manualHeightFocusNode,
                                    width: _fieldWidth,
                                    errorText: _manualHeightError,
                                    readOnly: _isSubmitting,
                                    onChanged: (value) {
                                      setState(() {
                                        _submitError = null;
                                        _heightAfterTip = false;
                                        _unknownBirthday = false;
                                        _discoveryFailed = false;
                                      });
                                    },
                                  ),
                                const SizedBox(height: AppSpacing.xxs),
                                Container(
                                  width: _fieldWidth,
                                  constraints: const BoxConstraints(
                                    minHeight: _messageHeight,
                                  ),
                                  child:
                                      activeTab == ImportBirthdayTab.date
                                          ? _InlineMessage(text: _dateMessage)
                                          : _InlineMessage(
                                            text: _manualHeightError,
                                          ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                SizedBox(
                  width: _widgetWidth,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_submitError?.resolve(l10n).trim().isNotEmpty ??
                          false) ...[
                        _InlineMessage(
                          text: _submitError!.resolve(l10n),
                          centered: true,
                        ),
                        const SizedBox(height: AppSpacing.s),
                      ],
                      if (_discoveryFailed) ...[
                        if (_discoveryAllowsSkip)
                          Text(
                            l10n.onboardingBirthdayDiscoverySkipHint,
                            textAlign: TextAlign.center,
                            style: AppTypography.bodyMedium.copyWith(
                              color: context.colors.text.muted,
                            ),
                          ),
                        const SizedBox(height: AppSpacing.s),
                        AppButton(
                          key: const ValueKey('restore_discovery_retry'),
                          minWidth: _buttonWidth,
                          onPressed: () => _retryDiscovery(),
                          child: Text(l10n.commonRetry),
                        ),
                        if (_discoveryAllowsSkip)
                          AppButton(
                            key: const ValueKey('restore_discovery_skip'),
                            minWidth: _buttonWidth,
                            variant: AppButtonVariant.ghost,
                            onPressed: () => _retryDiscovery(skip: true),
                            child: Text(l10n.commonSkip),
                          ),
                      ] else ...[
                        // The hint grows in above, so the status and the
                        // buttons below it stay where they are.
                        AnimatedSize(
                          duration:
                              MediaQuery.disableAnimationsOf(context)
                                  ? Duration.zero
                                  : const Duration(milliseconds: 200),
                          curve: const Cubic(0.23, 1, 0.32, 1),
                          alignment: Alignment.bottomCenter,
                          child:
                              _discoverySlow
                                  ? Padding(
                                    padding: const EdgeInsets.only(
                                      bottom: AppSpacing.s,
                                    ),
                                    child: Text(
                                      l10n.onboardingBirthdayDiscoverySlowHint,
                                      textAlign: TextAlign.center,
                                      style: AppTypography.bodyMedium.copyWith(
                                        color: context.colors.text.muted,
                                      ),
                                    ),
                                  )
                                  : const SizedBox(width: double.infinity),
                        ),
                        // While accounts are checked the status stands where
                        // the button was, at the button's size, so a long
                        // check can add Skip below without moving anything.
                        Stack(
                          alignment: Alignment.center,
                          children: [
                            Visibility(
                              visible: !checkingAccounts,
                              maintainSize: true,
                              maintainAnimation: true,
                              maintainState: true,
                              child: AppButton(
                                key: const ValueKey(
                                  'import_birthday_submit_button',
                                ),
                                onPressed: _isSubmitEnabled ? _submit : null,
                                variant: AppButtonVariant.primary,
                                minWidth: _buttonWidth,
                                trailing: const AppIcon(
                                  AppIcons.chevronForward,
                                ),
                                child: Text(buttonLabel),
                              ),
                            ),
                            if (checkingAccounts)
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  AppIcon(
                                    AppIcons.loader,
                                    size: 20,
                                    color: context.colors.icon.accent,
                                  ),
                                  const SizedBox(width: AppSpacing.sm),
                                  Text(
                                    l10n.onboardingCheckingAccounts,
                                    style: AppTypography.labelLarge.copyWith(
                                      fontWeight: FontWeight.w600,
                                      color: context.colors.text.accent,
                                    ),
                                  ),
                                ],
                              ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.s),
                        if (_discoverySlow)
                          AppButton(
                            key: const ValueKey(
                              'restore_discovery_skip_waiting',
                            ),
                            minWidth: _buttonWidth,
                            variant: AppButtonVariant.ghost,
                            onPressed: _skipSlowDiscovery,
                            child: Text(l10n.commonSkip),
                          )
                        else
                          AppButton(
                            key: const ValueKey('import_birthday_skip_button'),
                            onPressed:
                                _isSubmitting
                                    ? null
                                    : _showUnknownBirthdayConfirmation,
                            variant: AppButtonVariant.ghost,
                            minWidth: _buttonWidth,
                            trailing: const AppIcon(AppIcons.skip),
                            child: Text(
                              context.l10n.onboardingBirthdayCantRemember,
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<BigInt> _loadAccountDiscoveryTransparentBalance(
    rust_wallet.SoftwareWalletDiscoveredAccount account,
  ) {
    return ref
        .read(accountProvider.notifier)
        .previewSoftwareAccountTransparentBalance(
          mnemonic: widget.args!.mnemonic,
          bip39Passphrase: widget.args!.bip39Passphrase,
          accountIndex: account.zip32AccountIndex,
        );
  }
}

class _BirthdayTabRow extends StatelessWidget {
  const _BirthdayTabRow({required this.activeTab, required this.onTabSelected});

  final ImportBirthdayTab activeTab;
  final ValueChanged<ImportBirthdayTab> onTabSelected;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _TabLabel(
            iconName: AppIcons.calendar,
            label: context.l10n.onboardingBirthdayEnterDate,
            active: activeTab == ImportBirthdayTab.date,
            onTap: () => onTabSelected(ImportBirthdayTab.date),
            color: colors.text.accent,
          ),
          const SizedBox(width: AppSpacing.xs),
          _TabLabel(
            iconName: AppIcons.block,
            label: context.l10n.onboardingBirthdayEnterBlockHeight,
            active: activeTab == ImportBirthdayTab.blockHeight,
            onTap: () => onTabSelected(ImportBirthdayTab.blockHeight),
            color: colors.text.accent,
          ),
        ],
      ),
    );
  }
}

class _TabLabel extends StatelessWidget {
  const _TabLabel({
    required this.iconName,
    required this.label,
    required this.active,
    required this.onTap,
    required this.color,
  });

  final String iconName;
  final String label;
  final bool active;
  final VoidCallback onTap;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final style =
        active
            ? AppTypography.bodyMediumStrong.copyWith(color: color)
            : AppTypography.bodyMedium.copyWith(color: color);
    return Semantics(
      button: true,
      selected: active,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Opacity(
            opacity: active ? 1 : 0.5,
            child: SizedBox(
              height: 25,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.xxs,
                  vertical: 2,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppIcon(iconName, size: 16, color: color),
                    const SizedBox(width: AppSpacing.xxs),
                    Text(label, style: style, textAlign: TextAlign.center),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DatePickerField extends StatelessWidget {
  const _DatePickerField({
    required this.width,
    required this.valueText,
    required this.enabled,
    required this.onTap,
  });

  final double width;
  final String? valueText;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final valueColor =
        valueText == null ? colors.text.muted : colors.text.accent;
    return Semantics(
      button: true,
      enabled: enabled,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? onTap : null,
          child: Container(
            width: width,
            height: 46,
            padding: const EdgeInsets.only(left: AppSpacing.s, right: 10),
            decoration: BoxDecoration(
              color: colors.surface.input.primary,
              borderRadius: BorderRadius.circular(AppRadii.small),
              border: Border.all(color: const Color(0x00000000), width: 1.5),
              boxShadow: _birthdayFieldSurfaceShadow(colors),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    valueText ?? context.l10n.onboardingBirthdayDateHint,
                    style: AppTypography.labelLarge.copyWith(
                      color: valueColor,
                      fontWeight: FontWeight.w400,
                    ),
                  ),
                ),
                AppIcon(
                  AppIcons.calendar,
                  size: 20,
                  color: enabled ? colors.icon.accent : colors.icon.disabled,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BlockHeightField extends StatelessWidget {
  const _BlockHeightField({
    required this.controller,
    required this.focusNode,
    required this.width,
    required this.errorText,
    required this.onChanged,
    required this.readOnly,
  });

  final bool readOnly;
  final TextEditingController controller;
  final FocusNode focusNode;
  final double width;
  final String? errorText;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final hasError = errorText != null;
    final borderColor =
        hasError
            ? colors.border.utilityDestructive
            : focusNode.hasFocus
            ? colors.background.inverse
            : const Color(0x00000000);

    return Container(
      width: width,
      height: 46,
      decoration: BoxDecoration(
        color:
            hasError
                ? Color.alphaBlend(
                  colors.background.utilityDestructiveAlphaSubtle,
                  colors.surface.input.primary,
                )
                : colors.surface.input.primary,
        borderRadius: BorderRadius.circular(AppRadii.small),
        border: Border.all(color: borderColor, width: 1.5),
        boxShadow:
            hasError
                ? const <BoxShadow>[]
                : _birthdayFieldSurfaceShadow(colors),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 32,
            child: Center(
              child: AppIcon(
                AppIcons.block,
                size: 20,
                color: hasError ? colors.icon.destructive : colors.icon.accent,
              ),
            ),
          ),
          Expanded(
            child: material.TextField(
              controller: controller,
              readOnly: readOnly,
              focusNode: focusNode,
              keyboardType: material.TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              onChanged: onChanged,
              style: AppTypography.labelLarge.copyWith(
                color: colors.text.accent,
                fontWeight: FontWeight.w500,
              ),
              cursorColor: colors.text.accent,
              decoration: material.InputDecoration.collapsed(
                hintText: context.l10n.onboardingBlockHeight,
                hintStyle: AppTypography.labelLarge.copyWith(
                  color: colors.text.muted,
                  fontWeight: FontWeight.w400,
                ),
              ),
            ),
          ),
          const SizedBox(width: 40),
        ],
      ),
    );
  }
}

class _InlineMessage extends StatelessWidget {
  const _InlineMessage({required this.text, this.centered = false});

  final String? text;
  final bool centered;

  @override
  Widget build(BuildContext context) {
    if (text == null || text!.trim().isEmpty) {
      return const SizedBox.shrink();
    }
    final colors = context.colors;
    final errorColor = colors.border.utilityDestructive;
    final messageText = Text(
      text!,
      textAlign: centered ? TextAlign.center : null,
      style: AppTypography.labelLarge.copyWith(
        color: errorColor,
        fontWeight: FontWeight.w400,
      ),
    );
    return Row(
      mainAxisAlignment:
          centered ? MainAxisAlignment.center : MainAxisAlignment.start,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppIcon(AppIcons.warning, size: 16, color: errorColor),
        const SizedBox(width: AppSpacing.xxs),
        if (centered)
          Flexible(child: messageText)
        else
          Expanded(child: messageText),
      ],
    );
  }
}

List<BoxShadow> _birthdayFieldSurfaceShadow(AppColors colors) {
  return [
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
  ];
}

DateTime _clampDate(DateTime value, DateTime min, DateTime max) {
  final date = DateTime(value.year, value.month, value.day);
  final minDate = DateTime(min.year, min.month, min.day);
  final maxDate = DateTime(max.year, max.month, max.day);
  if (date.isBefore(minDate)) return minDate;
  if (date.isAfter(maxDate)) return maxDate;
  return date;
}

DateTime _dateOnly(DateTime value) {
  return DateTime(value.year, value.month, value.day);
}

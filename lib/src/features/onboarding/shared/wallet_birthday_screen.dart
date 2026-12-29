import '../../../core/formatting/date_format.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../core/l10n/l10n.dart';
import 'package:flutter/material.dart' as material;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../main.dart' show log;
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_scroll_affordance.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../import/import_birthday_calendar_overlay.dart';
import '../import/import_birthday_estimator.dart';
import '../import/import_birthday_unknown_height_modal.dart';
import '../shared/onboarding_error_messages.dart';
import 'onboarding_chrome.dart';

enum WalletBirthdayTab { date, blockHeight }

enum _BirthdaySubmitPhase { idle, stoppingSync, importing }

class WalletBirthdayScreen extends ConsumerStatefulWidget {
  const WalletBirthdayScreen({
    required this.onHeightConfirmed,
    required this.backTarget,
    this.initialBirthdayHeight,
    this.keyPrefix = 'wallet_birthday',
    this.title,
    this.subtitle,
    this.accountSummary,
    this.vaultAccount = false,
    super.key,
  });

  final Future<void> Function(int height) onHeightConfirmed;
  final OnboardingBackTarget backTarget;
  final int? initialBirthdayHeight;
  final String keyPrefix;
  final String? title;
  final String? subtitle;
  final Widget? accountSummary;

  /// Vault imports report the Vault-specific connection errors.
  final bool vaultAccount;

  @override
  ConsumerState<WalletBirthdayScreen> createState() =>
      _WalletBirthdayScreenState();
}

class _WalletBirthdayScreenState extends ConsumerState<WalletBirthdayScreen> {
  String get _manualHeightErrorText =>
      context.l10n.keystoneBirthdayInvalidHeight;
  static const _titleWidth = 396.0;
  static const _subtitleWidth = 226.0;
  static const _widgetWidth = 304.0;
  static const _fieldWidth = 256.0;
  static const _buttonWidth = 230.0;
  static const _messageHeight = 16.0;

  late final TextEditingController _manualHeightController;
  late final FocusNode _manualHeightFocusNode;

  ImportBirthdayMetadata? _metadata;
  WalletBirthdayTab _activeTab = WalletBirthdayTab.date;
  DateTime? _selectedDate;
  int? _birthdayHeight;
  bool _isEstimating = false;
  bool _isCalendarOpen = false;
  bool _isUnknownBirthdayConfirmOpen = false;
  _BirthdaySubmitPhase _submitPhase = _BirthdaySubmitPhase.idle;
  String? _metadataError;
  String? _submitError;
  DateTime? _calendarInitialDate;
  int _estimateSeq = 0;

  bool get _isSubmitting => _submitPhase != _BirthdaySubmitPhase.idle;

  @override
  void initState() {
    super.initState();
    _manualHeightController = TextEditingController(
      text: widget.initialBirthdayHeight?.toString(),
    );
    if (widget.initialBirthdayHeight != null) {
      _activeTab = WalletBirthdayTab.blockHeight;
    }
    _manualHeightFocusNode = FocusNode()..addListener(_handleFocusChanged);
    _loadMetadata();
  }

  @override
  void dispose() {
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
    setState(() {
      _metadataError = null;
    });

    try {
      final loader = ref.read(importBirthdayMetadataLoaderProvider);
      final metadata = await ref
          .read(rpcEndpointFailoverProvider.notifier)
          .runWithEndpointFallback(
            operation:
                'import birthday metadata', // l10n-ignore: diagnostic operation name
            action: (candidate) {
              if (!mounted) {
                throw StateError('Birthday metadata load cancelled.');
              }
              return loader(endpoint: candidate);
            },
          );
      if (!mounted) return;
      setState(() {
        _metadata = metadata;
      });

      if (_selectedDate != null && _birthdayHeight == null) {
        await _estimateSelectedDate(_selectedDate!);
      }
    } catch (e, st) {
      log('WalletBirthdayScreen._loadMetadata: ERROR: $e\n$st');
      if (!mounted) return;
      setState(() {
        _metadataError = context.l10n.onboardingBirthdayMetadataFailed;
      });
    }
  }

  Future<void> _estimateSelectedDate(DateTime date) async {
    final seq = ++_estimateSeq;
    setState(() {
      _selectedDate = date;
      _birthdayHeight = null;
      _isEstimating = true;
      _submitError = null;
    });

    try {
      final estimatedHeight = await ImportBirthdayEstimator.estimateBirthdayHeight(
        endpoint: ref.read(rpcEndpointProvider),
        selectedDate: date,
        metadata: _metadata,
        runWithEndpoint: (action) => ref
            .read(rpcEndpointFailoverProvider.notifier)
            .runWithEndpointFallback(
              operation:
                  'import birthday estimate', // l10n-ignore: diagnostic operation name
              action: (candidate) {
                if (!mounted) throw StateError('Birthday estimate cancelled.');
                return action(candidate);
              },
            ),
      );
      if (!mounted || seq != _estimateSeq) return;
      setState(() {
        _selectedDate = date;
        _birthdayHeight = estimatedHeight;
        _isEstimating = false;
      });
    } catch (e, st) {
      log('WalletBirthdayScreen._estimateSelectedDate: ERROR: $e\n$st');
      if (!mounted || seq != _estimateSeq) return;
      setState(() {
        _isEstimating = false;
        _submitError = context.l10n.onboardingBirthdayEstimateFailed;
      });
    }
  }

  void _handleTabSelected(WalletBirthdayTab tab) {
    if (tab == WalletBirthdayTab.blockHeight) {
      _estimateSeq++;
      setState(() {
        _activeTab = tab;
        _isEstimating = false;
        _submitError = null;
      });
      return;
    }

    setState(() {
      _activeTab = tab;
      _submitError = null;
    });
    if (tab == WalletBirthdayTab.date &&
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
    });
  }

  void _dismissUnknownBirthdayConfirmation() {
    if (!_isUnknownBirthdayConfirmOpen) return;
    setState(() {
      _isUnknownBirthdayConfirmOpen = false;
    });
  }

  Future<void> _confirmUnknownBirthday() async {
    if (_isSubmitting) return;
    setState(() {
      _isUnknownBirthdayConfirmOpen = false;
    });
    await _submit(birthdayHeightOverride: _minimumBirthdayHeight);
  }

  Future<void> _handleCalendarDateSelected(DateTime selected) async {
    setState(() {
      _isCalendarOpen = false;
    });
    await _estimateSelectedDate(selected);
  }

  DateTime get _calendarFirstDate {
    final metadataDate = _metadata?.saplingActivationDate;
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

  Future<void> _submit({int? birthdayHeightOverride}) async {
    final birthdayHeight = birthdayHeightOverride ?? _resolvedBirthdayHeight();
    if (_isSubmitting || birthdayHeight == null) {
      return;
    }

    setState(() {
      _submitPhase = _BirthdaySubmitPhase.importing;
      _submitError = null;
    });

    try {
      // Success leaves the step; staying busy blocks a second submit while
      // the route changes.
      await widget.onHeightConfirmed(birthdayHeight);
    } catch (e, st) {
      log('WalletBirthdayScreen._submit: ERROR: $e\n$st');
      if (!mounted) return;
      setState(() {
        _submitPhase = _BirthdaySubmitPhase.idle;
        _submitError = onboardingSubmitErrorMessage(
          context.l10n,
          e,
          vaultAccount: widget.vaultAccount,
        );
      });
      return;
    }
  }

  int? _resolvedBirthdayHeight() {
    return switch (_activeTab) {
      WalletBirthdayTab.date => _birthdayHeight,
      WalletBirthdayTab.blockHeight => _validatedManualHeight,
    };
  }

  int? get _validatedManualHeight {
    final value = int.tryParse(_manualHeightController.text.trim());
    if (value == null) return null;
    final minimumHeight = _minimumBirthdayHeight;
    if (value < minimumHeight) {
      return null;
    }
    final maximumHeight = _metadata?.tipHeight;
    if (maximumHeight != null && value > maximumHeight) {
      return null;
    }
    return value;
  }

  String? get _manualHeightError {
    final text = _manualHeightController.text.trim();
    if (text.isEmpty) return null;
    final parsed = int.tryParse(text);
    if (parsed == null) return _manualHeightErrorText;
    if (parsed < _minimumBirthdayHeight) {
      return _manualHeightErrorText;
    }
    final maximumHeight = _metadata?.tipHeight;
    if (maximumHeight != null && parsed > maximumHeight) {
      return _manualHeightErrorText;
    }
    if (_metadataError != null) return _metadataError;
    return null;
  }

  String? get _dateMessage {
    if (_metadataError != null) return _metadataError;
    return null;
  }

  bool get _isSubmitEnabled {
    return switch (_activeTab) {
      WalletBirthdayTab.date =>
        _birthdayHeight != null && !_isSubmitting && !_isEstimating,
      WalletBirthdayTab.blockHeight =>
        _validatedManualHeight != null && !_isSubmitting,
    };
  }

  @override
  Widget build(BuildContext context) {
    final activeTab = _activeTab;
    final calendarFirstDate = _calendarFirstDate;
    final calendarLastDate = _calendarLastDate;
    final buttonLabel = switch (_submitPhase) {
      _BirthdaySubmitPhase.stoppingSync => context.l10n.onboardingStopSyncing,
      _BirthdaySubmitPhase.importing => context.l10n.commonImporting,
      _BirthdaySubmitPhase.idle =>
        activeTab == WalletBirthdayTab.date && _isEstimating
            ? context.l10n.onboardingEstimating
            : context.l10n.commonContinue,
    };
    final largeText = MediaQuery.textScalerOf(context).scale(1) > 1.3;

    return OnboardingPaneChrome(
      backTarget: widget.backTarget,
      overlay: _isUnknownBirthdayConfirmOpen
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
      child: AppScrollAffordance(
        builder: (scrollController) => CustomScrollView(
          controller: scrollController,
          slivers: [
            if (largeText)
              SliverToBoxAdapter(
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: AppSpacing.s,
                      ),
                      child: _BirthdayContent(
                        title:
                            widget.title ??
                            context.l10n.onboardingBirthdayTitle,
                        subtitle:
                            widget.subtitle ??
                            context.l10n.keystoneBirthdaySubtitle,
                        accountSummary: widget.accountSummary,
                        activeTab: activeTab,
                        selectedDate: _selectedDate,
                        isSubmitting: _isSubmitting,
                        manualHeightController: _manualHeightController,
                        manualHeightFocusNode: _manualHeightFocusNode,
                        manualHeightError: _manualHeightError,
                        dateMessage: _dateMessage,
                        onTabSelected: _handleTabSelected,
                        onPickDate: _pickDate,
                        onHeightChanged: () {
                          setState(() {
                            _submitError = null;
                          });
                        },
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    SizedBox(
                      width: _titleWidth,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_submitError != null &&
                              _submitError!.trim().isNotEmpty) ...[
                            _InlineMessage(text: _submitError, centered: true),
                            const SizedBox(height: AppSpacing.s),
                          ],
                          AppButton(
                            key: ValueKey('${widget.keyPrefix}_submit_button'),
                            onPressed: _isSubmitEnabled ? _submit : null,
                            variant: AppButtonVariant.primary,
                            minWidth: _buttonWidth,
                            growWithContent: true,
                            constrainContent: true,
                            trailing: const AppIcon(AppIcons.chevronForward),
                            child: Text(buttonLabel),
                          ),
                          const SizedBox(height: AppSpacing.s),
                          AppButton(
                            key: ValueKey('${widget.keyPrefix}_skip_button'),
                            onPressed: _isSubmitting
                                ? null
                                : _showUnknownBirthdayConfirmation,
                            variant: AppButtonVariant.ghost,
                            minWidth: _buttonWidth,
                            growWithContent: true,
                            constrainContent: true,
                            trailing: const AppIcon(AppIcons.skip),
                            child: Text(
                              context.l10n.onboardingBirthdayCantRemember,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),
                  ],
                ),
              )
            else
              SliverFillRemaining(
                hasScrollBody: false,
                child: Column(
                  children: [
                    Expanded(
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: AppSpacing.s,
                          ),
                          child: _BirthdayContent(
                            title:
                                widget.title ??
                                context.l10n.onboardingBirthdayTitle,
                            subtitle:
                                widget.subtitle ??
                                context.l10n.keystoneBirthdaySubtitle,
                            accountSummary: widget.accountSummary,
                            activeTab: activeTab,
                            selectedDate: _selectedDate,
                            isSubmitting: _isSubmitting,
                            manualHeightController: _manualHeightController,
                            manualHeightFocusNode: _manualHeightFocusNode,
                            manualHeightError: _manualHeightError,
                            dateMessage: _dateMessage,
                            onTabSelected: _handleTabSelected,
                            onPickDate: _pickDate,
                            onHeightChanged: () {
                              setState(() {
                                _submitError = null;
                              });
                            },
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
                          if (_submitError != null &&
                              _submitError!.trim().isNotEmpty) ...[
                            _InlineMessage(text: _submitError, centered: true),
                            const SizedBox(height: AppSpacing.s),
                          ],
                          AppButton(
                            key: ValueKey('${widget.keyPrefix}_submit_button'),
                            onPressed: _isSubmitEnabled ? _submit : null,
                            variant: AppButtonVariant.primary,
                            minWidth: _buttonWidth,
                            trailing: const AppIcon(AppIcons.chevronForward),
                            child: Text(buttonLabel),
                          ),
                          const SizedBox(height: AppSpacing.s),
                          AppButton(
                            key: ValueKey('${widget.keyPrefix}_skip_button'),
                            onPressed: _isSubmitting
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
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _BirthdayContent extends StatelessWidget {
  const _BirthdayContent({
    required this.title,
    required this.subtitle,
    required this.accountSummary,
    required this.activeTab,
    required this.selectedDate,
    required this.isSubmitting,
    required this.manualHeightController,
    required this.manualHeightFocusNode,
    required this.manualHeightError,
    required this.dateMessage,
    required this.onTabSelected,
    required this.onPickDate,
    required this.onHeightChanged,
  });

  final String? title;
  final String? subtitle;
  final Widget? accountSummary;
  final WalletBirthdayTab activeTab;
  final DateTime? selectedDate;
  final bool isSubmitting;
  final TextEditingController manualHeightController;
  final FocusNode manualHeightFocusNode;
  final String? manualHeightError;
  final String? dateMessage;
  final ValueChanged<WalletBirthdayTab> onTabSelected;
  final VoidCallback onPickDate;
  final VoidCallback onHeightChanged;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      SizedBox(
        width: _WalletBirthdayScreenState._titleWidth,
        child: Text(
          title ?? context.l10n.onboardingBirthdayTitle,
          style: AppTypography.displayLarge.copyWith(
            fontFamily: 'Young Serif',
            fontWeight: FontWeight.w400,
            color: context.colors.text.accent,
          ),
          textAlign: TextAlign.center,
        ),
      ),
      const SizedBox(height: AppSpacing.sm),
      SizedBox(
        width: accountSummary == null
            ? _WalletBirthdayScreenState._subtitleWidth
            : _WalletBirthdayScreenState._titleWidth,
        child: Text(
          subtitle ?? context.l10n.keystoneBirthdaySubtitle,
          style: AppTypography.bodyMedium.copyWith(
            color: context.colors.text.primary,
          ),
          textAlign: TextAlign.center,
        ),
      ),
      const SizedBox(height: AppSpacing.lg),
      if (accountSummary != null) ...[
        SizedBox(
          width: _WalletBirthdayScreenState._titleWidth,
          child: accountSummary!,
        ),
        const SizedBox(height: AppSpacing.md),
      ],
      SizedBox(
        width: _WalletBirthdayScreenState._widgetWidth,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _BirthdayTabRow(activeTab: activeTab, onTabSelected: onTabSelected),
            const SizedBox(height: AppSpacing.md),
            if (activeTab == WalletBirthdayTab.date)
              _DatePickerField(
                width: _WalletBirthdayScreenState._fieldWidth,
                valueText: selectedDate == null
                    ? null
                    : formatNumericDate(selectedDate!, context.l10n.localeName),
                enabled: !isSubmitting,
                onTap: onPickDate,
              )
            else
              _BlockHeightField(
                controller: manualHeightController,
                focusNode: manualHeightFocusNode,
                width: _WalletBirthdayScreenState._fieldWidth,
                errorText: manualHeightError,
                onChanged: (_) => onHeightChanged(),
              ),
            const SizedBox(height: AppSpacing.xxs),
            ConstrainedBox(
              constraints: const BoxConstraints(
                minWidth: _WalletBirthdayScreenState._fieldWidth,
                maxWidth: _WalletBirthdayScreenState._fieldWidth,
                minHeight: _WalletBirthdayScreenState._messageHeight,
              ),
              child: activeTab == WalletBirthdayTab.date
                  ? _InlineMessage(text: dateMessage)
                  : _InlineMessage(text: manualHeightError),
            ),
          ],
        ),
      ),
    ],
  );
}

class _BirthdayTabRow extends StatelessWidget {
  const _BirthdayTabRow({required this.activeTab, required this.onTabSelected});

  final WalletBirthdayTab activeTab;
  final ValueChanged<WalletBirthdayTab> onTabSelected;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final useVerticalLayout = MediaQuery.textScalerOf(context).scale(1) > 1.3;
    final row = Flex(
      direction: useVerticalLayout ? Axis.vertical : Axis.horizontal,
      mainAxisSize: MainAxisSize.min,
      children: [
        _TabLabel(
          iconName: AppIcons.calendar,
          label: context.l10n.onboardingBirthdayEnterDate,
          active: activeTab == WalletBirthdayTab.date,
          onTap: () => onTabSelected(WalletBirthdayTab.date),
          color: colors.text.accent,
        ),
        SizedBox(
          width: useVerticalLayout ? 0 : AppSpacing.xs,
          height: useVerticalLayout ? AppSpacing.xxs : 0,
        ),
        _TabLabel(
          iconName: AppIcons.block,
          label: context.l10n.onboardingBirthdayEnterBlockHeight,
          active: activeTab == WalletBirthdayTab.blockHeight,
          onTap: () => onTabSelected(WalletBirthdayTab.blockHeight),
          color: colors.text.accent,
        ),
      ],
    );
    // Upstream shrinks the horizontal row rather than overflowing the field.
    return useVerticalLayout
        ? row
        : FittedBox(fit: BoxFit.scaleDown, child: row);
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
    final style = active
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
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.xxs,
                vertical: 2,
              ),
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.center,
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
    final valueColor = valueText == null
        ? colors.text.muted
        : colors.text.accent;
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
            constraints: const BoxConstraints(minHeight: 46),
            padding: const EdgeInsets.fromLTRB(AppSpacing.s, 8, 10, 8),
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
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final double width;
  final String? errorText;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final hasError = errorText != null;
    final borderColor = hasError
        ? colors.border.utilityDestructive
        : focusNode.hasFocus
        ? colors.background.inverse
        : const Color(0x00000000);

    return Container(
      width: width,
      constraints: const BoxConstraints(minHeight: 46),
      padding: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: hasError
            ? Color.alphaBlend(
                colors.background.utilityDestructiveAlphaSubtle,
                colors.surface.input.primary,
              )
            : colors.surface.input.primary,
        borderRadius: BorderRadius.circular(AppRadii.small),
        border: Border.all(color: borderColor, width: 1.5),
        boxShadow: hasError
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
      mainAxisAlignment: centered
          ? MainAxisAlignment.center
          : MainAxisAlignment.start,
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

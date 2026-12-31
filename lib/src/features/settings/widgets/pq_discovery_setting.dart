import 'package:flutter/material.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_modal_card.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/widgets/mobile/mobile_radio_card.dart';
import '../../../providers/pq_discovery_provider.dart';
import '../../accounts/widgets/account_modal_card.dart';

String pqDiscoveryModeLabel(AppLocalizations l10n, PqDiscoveryMode mode) =>
    switch (mode) {
      PqDiscoveryMode.scanning => l10n.settingsPqDiscoveryScanning,
      PqDiscoveryMode.pir => l10n.settingsPqDiscoveryPir,
      PqDiscoveryMode.both => l10n.settingsPqDiscoveryBoth,
    };

String _description(AppLocalizations l10n, PqDiscoveryMode mode) =>
    switch (mode) {
      PqDiscoveryMode.scanning => l10n.settingsPqDiscoveryScanningCopy,
      PqDiscoveryMode.pir => l10n.settingsPqDiscoveryPirCopy,
      PqDiscoveryMode.both => l10n.settingsPqDiscoveryBothCopy,
    };

/// What the last private search left open, under the settings row.
class PqDiscoveryNoticeText extends StatelessWidget {
  const PqDiscoveryNoticeText({required this.notice, super.key});

  final PqDiscoveryNotice notice;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Text(
      switch (notice) {
        PqDiscoveryNotice.incomplete => l10n.settingsPqDiscoveryIncomplete,
        PqDiscoveryNotice.notCompared => l10n.settingsPqDiscoveryNotCompared,
        PqDiscoveryNotice.differs => l10n.settingsPqDiscoveryDiffers,
      },
      style: AppTypography.bodyMedium.copyWith(
        color: context.colors.text.secondary,
      ),
    );
  }
}

/// The three choices with what each means, for the dialog and the sheet.
class _Options extends StatelessWidget {
  const _Options({required this.selected, required this.onSelect});

  final PqDiscoveryMode? selected;
  final ValueChanged<PqDiscoveryMode>? onSelect;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final onSelect = this.onSelect;
    final style = AppTypography.bodyMedium.copyWith(
      color: context.colors.text.secondary,
    );
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l10n.settingsPqDiscoveryCopy, style: style),
        const SizedBox(height: AppSpacing.s),
        for (final mode in PqDiscoveryMode.values) ...[
          MobileRadioCard(
            key: ValueKey('pq_discovery_option_${mode.name}'),
            title: mode == PqDiscoveryMode.scanning
                ? l10n.settingsPqDiscoveryRecommended(
                    pqDiscoveryModeLabel(l10n, mode),
                  )
                : pqDiscoveryModeLabel(l10n, mode),
            description: _description(l10n, mode),
            selected: mode == selected,
            compact: !mobile,
            onTap: onSelect == null ? null : () => onSelect(mode),
          ),
          const SizedBox(height: mobile ? AppSpacing.s : AppSpacing.xs),
        ],
        Text(l10n.settingsPqDiscoveryWarning, style: style),
      ],
    );
  }
}

/// The desktop dialog. [onUpdate] saves the choice and closes it.
class PqDiscoveryModal extends StatefulWidget {
  const PqDiscoveryModal({
    required this.current,
    required this.onCancel,
    required this.onUpdate,
    super.key,
  });

  final PqDiscoveryMode current;
  final VoidCallback onCancel;
  final Future<void> Function(PqDiscoveryMode mode) onUpdate;

  @override
  State<PqDiscoveryModal> createState() => _PqDiscoveryModalState();
}

class _PqDiscoveryModalState extends State<PqDiscoveryModal> {
  late PqDiscoveryMode _selected = widget.current;
  bool _saving = false;
  bool _failed = false;

  Future<void> _submit() async {
    setState(() {
      _saving = true;
      _failed = false;
    });
    try {
      await widget.onUpdate(_selected);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AppModalCard(
      width: 400,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.settingsPqDiscoveryTitle,
            style: AppTypography.bodyLarge.copyWith(
              color: context.colors.text.accent,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Flexible(
            child: SingleChildScrollView(
              child: _Options(
                selected: _selected,
                onSelect: _saving
                    ? null
                    : (mode) => setState(() => _selected = mode),
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          if (_failed) ...[
            Text(
              l10n.settingsPqDiscoveryUpdateFailed,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                color: context.colors.text.destructive,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
          ],
          AccountModalActions(
            onCancel: _saving ? null : widget.onCancel,
            actionLabel: _saving ? l10n.commonUpdating : l10n.commonUpdate,
            onAction: _saving || _selected == widget.current ? null : _submit,
          ),
        ],
      ),
    );
  }
}

/// The mobile sheet. Returns the chosen mode, or null if it was closed.
Future<PqDiscoveryMode?> showPqDiscoverySheet(
  BuildContext context,
  PqDiscoveryMode current,
) => showAppMobileSheet<PqDiscoveryMode>(
  context: context,
  builder: (_) => _PqDiscoverySheet(current: current),
);

class _PqDiscoverySheet extends StatefulWidget {
  const _PqDiscoverySheet({required this.current});

  final PqDiscoveryMode current;

  @override
  State<_PqDiscoverySheet> createState() => _PqDiscoverySheetState();
}

class _PqDiscoverySheetState extends State<_PqDiscoverySheet> {
  late PqDiscoveryMode _selected = widget.current;

  @override
  Widget build(BuildContext context) => MobileModalScaffold(
    title: context.l10n.settingsPqDiscoveryTitle,
    onClose: () => Navigator.of(context).pop(),
    // Keeps the button in view while the text scrolls.
    constrainBody: true,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: SingleChildScrollView(
            child: _Options(
              selected: _selected,
              onSelect: (mode) => setState(() => _selected = mode),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        AppButton(
          key: const ValueKey('pq_discovery_update'),
          expand: true,
          onPressed: () => Navigator.of(context).pop(_selected),
          child: Text(context.l10n.commonUpdate),
        ),
      ],
    ),
  );
}

/// No mode is preselected when the saved choice could not be read.
class PqDiscoveryChoiceScreen extends StatefulWidget {
  const PqDiscoveryChoiceScreen({
    required this.onRetry,
    required this.onSave,
    super.key,
  });

  final Future<void> Function() onRetry;
  final Future<void> Function(PqDiscoveryMode) onSave;

  @override
  State<PqDiscoveryChoiceScreen> createState() =>
      _PqDiscoveryChoiceScreenState();
}

class _PqDiscoveryChoiceScreenState extends State<PqDiscoveryChoiceScreen> {
  PqDiscoveryMode? _selected;
  bool _busy = false;
  bool _failed = false;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await action();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final selected = _selected;
    return Scaffold(
      backgroundColor: context.colors.background.ground,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: SizedBox(
              width: 400,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    l10n.lockSyncPausedTitle,
                    style: AppTypography.headlineLarge.copyWith(
                      color: context.colors.text.accent,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  _Options(
                    selected: selected,
                    onSelect: _busy
                        ? null
                        : (mode) => setState(() => _selected = mode),
                  ),
                  if (_failed)
                    Text(
                      l10n.settingsPqDiscoveryUpdateFailed,
                      style: AppTypography.bodyMedium.copyWith(
                        color: context.colors.text.destructive,
                      ),
                    ),
                  const SizedBox(height: AppSpacing.md),
                  AppButton(
                    key: const ValueKey('pq_discovery_update'),
                    onPressed: _busy || selected == null
                        ? null
                        : () => _run(() => widget.onSave(selected)),
                    child: Text(l10n.commonUpdate),
                  ),
                  AppButton(
                    variant: AppButtonVariant.ghost,
                    onPressed: _busy ? null : () => _run(widget.onRetry),
                    child: Text(l10n.commonRetry),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

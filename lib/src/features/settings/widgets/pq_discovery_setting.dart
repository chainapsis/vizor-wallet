import 'package:flutter/material.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/layout/mobile/mobile_scroll_edge_fades.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_modal_card.dart';
import '../../../core/widgets/mobile/mobile_radio_card.dart';
import '../../../providers/pq_discovery_provider.dart';
import '../../accounts/widgets/account_modal_card.dart';

String pqDiscoveryModeLabel(AppLocalizations l10n, PqDiscoveryMode mode) =>
    switch (mode) {
      PqDiscoveryMode.scanning => l10n.settingsPqDiscoveryScanning,
      PqDiscoveryMode.pir => l10n.settingsPqDiscoveryPrivateLookup,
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
        PqDiscoveryNotice.behind => l10n.settingsPqDiscoveryBehind,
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
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    Widget option(PqDiscoveryMode mode) {
      final title = pqDiscoveryModeLabel(l10n, mode);
      final description = _description(l10n, mode);
      final recommended = mode == PqDiscoveryMode.scanning;
      return MobileRadioCard(
        key: ValueKey('pq_discovery_option_${mode.name}'),
        title: title,
        titleTrailing: recommended ? const _RecommendedBadge() : null,
        description: description,
        semanticsLabel: [
          title,
          if (recommended) l10n.settingsPqDiscoveryRecommended,
          description,
        ].join('\n'),
        selected: mode == selected,
        compact: !mobile,
        onTap: onSelect == null ? null : () => onSelect(mode),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Column(
          spacing: mobile ? AppSpacing.s : AppSpacing.xs,
          children: PqDiscoveryMode.values.map(option).toList(),
        ),
        const SizedBox(height: AppSpacing.sm),
        _DiscoveryTip(
          icon: AppIcons.warningCircle,
          text: l10n.settingsPqDiscoveryWarning,
        ),
        AnimatedSize(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          alignment: Alignment.topCenter,
          child: selected == PqDiscoveryMode.pir
              ? Column(
                  children: [
                    const SizedBox(height: AppSpacing.xs),
                    _DiscoveryTip(
                      icon: AppIcons.share,
                      text: l10n.settingsPqDiscoveryShare,
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    _DiscoveryTip(
                      icon: AppIcons.time,
                      text: l10n.settingsPqDiscoveryRestore,
                    ),
                  ],
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}

class _RecommendedBadge extends StatelessWidget {
  const _RecommendedBadge();

  @override
  Widget build(BuildContext context) {
    final color = context.colors.text.positiveStrong;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.xs,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadii.full),
      ),
      child: Text(
        context.l10n.settingsPqDiscoveryRecommended,
        style: AppTypography.labelMedium.copyWith(color: color),
      ),
    );
  }
}

class _DiscoveryTip extends StatelessWidget {
  const _DiscoveryTip({required this.icon, required this.text});

  final String icon;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 2),
        child: AppIcon(icon, size: 16, color: context.colors.icon.regular),
      ),
      const SizedBox(width: AppSpacing.xs),
      Expanded(
        child: Text(
          text,
          style: AppTypography.bodyMedium.copyWith(
            color: context.colors.text.secondary,
          ),
        ),
      ),
    ],
  );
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
          const SizedBox(height: AppSpacing.sm),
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
            actionLabel: _saving ? l10n.commonSaving : l10n.commonSave,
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
          onPressed: _selected == widget.current
              ? null
              : () => Navigator.of(context).pop(_selected),
          child: Text(context.l10n.commonSave),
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
    final background = context.colors.background.ground;
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    return Scaffold(
      backgroundColor: background,
      // This route sits outside the mobile page viewport, so it installs the
      // page fades itself.
      body: MobileScrollEdgeFades(
        // No color, no fades.
        color: mobile ? background : null,
        child: SafeArea(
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
                    Text(
                      l10n.settingsPqDiscoveryCopy,
                      style: AppTypography.bodyMedium.copyWith(
                        color: context.colors.text.secondary,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.s),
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
                      child: Text(l10n.commonSave),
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
      ),
    );
  }
}

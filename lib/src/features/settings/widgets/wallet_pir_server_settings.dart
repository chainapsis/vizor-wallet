import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_text_field.dart';
import '../../../core/widgets/mobile/mobile_radio_card.dart';
import '../../../providers/wallet_pir_server_provider.dart';
import '../../../providers/wallet_pir_latency_provider.dart';
import '../../../services/wallet_pir/wallet_pir_config.dart';
import '../../../services/wallet_pir/wallet_pir_latency.dart';

// Empty is distinct from both a validated HTTPS URL and no pending choice.
const automaticPirChoice = '';

final walletPirConfigRepositoryUri = Uri.parse(
  'https://github.com/valargroup/wallet-pir-config',
);
final walletPirConfigRepositoryLauncherProvider =
    Provider<Future<bool> Function(Uri)>(
      (ref) =>
          (uri) => launchUrl(uri, mode: LaunchMode.externalApplication),
    );

/// The shared server picker content for desktop dialogs and mobile sheets.
class WalletPirServerSettings extends ConsumerStatefulWidget {
  const WalletPirServerSettings({this.onSelected, super.key});

  final VoidCallback? onSelected;

  @override
  ConsumerState<WalletPirServerSettings> createState() =>
      _WalletPirServerSettingsState();
}

/// Both settings and the compact Welcome/Swap picker must honor the
/// same route restrictions, URL checks and native apply lifecycle.
abstract class WalletPirPickerState<T extends ConsumerStatefulWidget>
    extends ConsumerState<T> {
  void onApplied();

  bool selecting = false;
  String? selectionError;

  final customController = TextEditingController();
  late WalletPirLatencyMonitor _ping;
  AppLifecycleListener? _pingLifecycle;
  Set<String> _pingTargets = {};
  bool _openingRepository = false;
  bool repositoryOpenFailed = false;

  @override
  void initState() {
    super.initState();
    _ping = WalletPirLatencyMonitor(
      probe: (url, cancelled) =>
          ref.read(walletPirServerProbeProvider)(url, cancelled),
      onChanged: () {
        if (mounted) setState(() {});
      },
    );
    _pingLifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (state == AppLifecycleState.resumed) {
          _ping.resume();
        } else {
          _ping.pause();
        }
      },
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (lifecycle == null || lifecycle == AppLifecycleState.resumed) {
        _ping.resume();
      }
      unawaited(
        ref.read(walletPirServerProvider.notifier).refreshAutomatically(),
      );
    });
  }

  void _updatePingTargets(WalletPirServerState state) {
    final targets = ref.watch(walletPirRouteProvider) == null
        ? <String>{}
        : {
            if (state.customServer == null)
              for (final server in state.servers) server.baseUrl,
            if (state.customServer case final custom? when custom.isValid)
              custom.baseUrl,
          };
    if (setEquals(targets, _pingTargets)) return;
    _pingTargets = targets;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _ping.updateTargets(_pingTargets);
    });
  }

  VoidCallback? get repositoryAction => selecting || _openingRepository
      ? null
      : () => unawaited(_shareRepository());

  Future<void> _shareRepository() async {
    setState(() {
      _openingRepository = true;
      repositoryOpenFailed = false;
    });
    var opened = false;
    try {
      opened = await ref.read(walletPirConfigRepositoryLauncherProvider)(
        walletPirConfigRepositoryUri,
      );
    } catch (_) {
      // The launcher can throw or return false when the OS has no handler.
    }
    if (mounted) {
      setState(() {
        _openingRepository = false;
        repositoryOpenFailed = !opened;
      });
    }
  }

  @override
  void dispose() {
    customController.dispose();
    _pingLifecycle?.dispose();
    _ping.dispose();
    super.dispose();
  }

  Future<void> selectServer(String baseUrl) => _runSelection(
    () => baseUrl == automaticPirChoice
        ? ref.read(walletPirServerProvider.notifier).selectAutomatic()
        : ref.read(walletPirServerProvider.notifier).selectServer(baseUrl),
  );

  Future<void> selectCustom() => _runSelection(
    () => ref
        .read(walletPirServerProvider.notifier)
        .selectCustomServer(customController.text),
  );

  Future<void> _runSelection(Future<void> Function() select) async {
    setState(() {
      selecting = true;
      selectionError = null;
    });
    try {
      await select();
      if (mounted) onApplied();
    } on WalletPirPreflightException catch (error) {
      if (mounted) {
        setState(
          () => selectionError = switch (error.status) {
            WalletPirPingStatus.incompatible =>
              context.l10n.settingsPirIncompatible,
            WalletPirPingStatus.stale => context.l10n.settingsPirOutdated,
            _ => context.l10n.settingsPirServerChangeFailed,
          },
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => selectionError = context.l10n.settingsPirServerChangeFailed,
        );
      }
    } finally {
      if (mounted) setState(() => selecting = false);
    }
  }

  ({String? url, String? error}) validateCustom() {
    if (customController.text.trim().isEmpty) return (url: null, error: null);
    try {
      final url = ref
          .read(walletPirConfigResolverProvider)
          .normalizeCustomServer(customController.text);
      return (url: url, error: null);
    } catch (_) {
      return (url: null, error: context.l10n.settingsPirCustomUrlInvalid);
    }
  }

  Map<String, WalletPirPingSample> samplesFor(WalletPirServerState state) {
    _updatePingTargets(state);
    return {
      ...state.samples,
      ..._ping.samples,
      // A public preflight cannot clear a live protocol rejection.
      for (final entry in state.samples.entries)
        if (entry.value.status == WalletPirPingStatus.incompatible)
          entry.key: entry.value,
    };
  }
}

class _WalletPirServerSettingsState
    extends WalletPirPickerState<WalletPirServerSettings> {
  @override
  void onApplied() => widget.onSelected?.call();

  /// Mobile marks a server first and applies it with Update, like the theme
  /// picker. Null until a card is tapped.
  String? _pendingBaseUrl;
  bool _editingCustom = false;
  static const _mobile = kAppFormFactor == AppFormFactor.mobile;

  /// Applies the marked server, or just closes when nothing changed.
  Future<void> _update(WalletPirServerState state) async {
    final pending = _pendingBaseUrl;
    if (pending == null ||
        (state.automatic
            ? pending == automaticPirChoice
            : state.customServer == null && pending == state.selectedBaseUrl)) {
      widget.onSelected?.call();
      return;
    }
    await selectServer(pending);
  }

  VoidCallback? _openCustom(WalletPirServerState state) =>
      selecting || state.source == null
      ? null
      : () => setState(() {
          customController.text = state.customServer?.baseUrl ?? '';
          _editingCustom = true;
          selectionError = null;
        });

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(walletPirServerProvider);
    final state = async.value;
    if (state == null) {
      return async.hasError
          ? WalletPirServerSettingsView.message(
              context.l10n.settingsPirSettingsReadFailed,
            )
          : Text(context.l10n.settingsPirLoadingServers);
    }
    final samples = samplesFor(state);
    final customMessage = validateCustom().error;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (selectionError != null) ...[
          Text(
            selectionError!,
            style: AppTypography.bodyMedium.copyWith(
              color: context.colors.text.destructive,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
        ],
        if (_editingCustom) ...[
          SizedBox(
            height: 106,
            child: AppTextField(
              key: const ValueKey('wallet_pir_custom_server_input'),
              label: context.l10n.settingsPirCustomServer,
              hintText: 'https://pir.example', // l10n-ignore: URL example
              controller: customController,
              enabled: !selecting,
              autofocus: true,
              leading: const AppIcon(AppIcons.endpoint),
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.done,
              messageText: customMessage,
              tone: customMessage == null
                  ? AppTextFieldTone.neutral
                  : AppTextFieldTone.destructive,
              onChanged: (_) => setState(() => selectionError = null),
              onSubmitted: (_) {
                if (!selecting &&
                    customController.text.trim().isNotEmpty &&
                    customMessage == null) {
                  unawaited(selectCustom());
                }
              },
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              AppButton(
                onPressed: selecting
                    ? null
                    : () => setState(() => _editingCustom = false),
                variant: AppButtonVariant.secondary,
                child: Text(context.l10n.commonCancel),
              ),
              const SizedBox(width: AppSpacing.xs),
              AppButton(
                key: const ValueKey('wallet_pir_custom_server_save'),
                onPressed:
                    selecting ||
                        customController.text.trim().isEmpty ||
                        customMessage != null
                    ? null
                    : () => unawaited(selectCustom()),
                child: Text(
                  selecting
                      ? context.l10n.settingsPirUpdatingServer
                      : context.l10n.settingsPirUseCustomServer,
                ),
              ),
            ],
          ),
        ] else ...[
          WalletPirServerSettingsView(
            state: state,
            onSelect: selecting
                ? null
                : _mobile
                ? (baseUrl) => setState(() {
                    _pendingBaseUrl = baseUrl;
                    selectionError = null;
                  })
                : (baseUrl) => unawaited(selectServer(baseUrl)),
            pendingBaseUrl: _pendingBaseUrl,
            pingSamples: samples,
            onCustom: _openCustom(state),
            actionButtons: _mobile,
            updating: selecting,
            onUpdate:
                selecting ||
                    (_pendingBaseUrl == null && state.selectedBaseUrl == null)
                ? null
                : () => unawaited(_update(state)),
          ),
        ],
        const SizedBox(height: AppSpacing.xs),
        Align(
          alignment: Alignment.centerLeft,
          child: AppButton(
            key: const ValueKey('wallet_pir_share_server'),
            onPressed: repositoryAction,
            variant: AppButtonVariant.ghost,
            size: AppButtonSize.small,
            child: Text(context.l10n.settingsPirShareServer),
          ),
        ),
        if (repositoryOpenFailed)
          Text(
            context.l10n.settingsPirConfigOpenFailed,
            style: AppTypography.bodySmall.copyWith(
              color: context.colors.text.secondary,
            ),
          ),
      ],
    );
  }
}

/// Renders a [WalletPirServerState]. Free of providers, so Widgetbook and
/// tests drive it directly.
class WalletPirServerSettingsView extends StatelessWidget {
  const WalletPirServerSettingsView({
    required this.state,
    required this.onSelect,
    this.onCustom,
    this.pendingBaseUrl,
    this.actionButtons = false,
    this.onUpdate,
    this.updating = false,
    this.pingSamples = const {},
    super.key,
  }) : _message = null;

  const WalletPirServerSettingsView.message(String message, {super.key})
    : state = null,
      onSelect = null,
      onCustom = null,
      pendingBaseUrl = null,
      actionButtons = false,
      onUpdate = null,
      updating = false,
      pingSamples = const {},
      _message = message;

  final WalletPirServerState? state;
  final ValueChanged<String>? onSelect;
  final Map<String, WalletPirPingSample> pingSamples;
  final VoidCallback? onCustom;

  /// A server marked but not applied yet (mobile). It shows as the choice
  /// in place of the applied one.
  final String? pendingBaseUrl;

  /// Mobile's actions under the list, like the theme picker's: Update applies
  /// the marked server, and a Custom server button takes the place of the
  /// quiet "Custom server…" link desktop keeps.
  final bool actionButtons;

  /// Applies [pendingBaseUrl]; null disables Update.
  final VoidCallback? onUpdate;

  /// Shows Update as "Updating..." while a change is applied.
  final bool updating;
  final String? _message;

  // Mobile radio cards stack 12px apart (Figma `Radi Group`).
  static const _rowGap = kAppFormFactor == AppFormFactor.mobile
      ? AppSpacing.s
      : AppSpacing.xxs;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final state = this.state;
    final bodyStyle = AppTypography.bodyMedium.copyWith(
      color: colors.text.muted,
    );
    if (state == null) {
      return Text(_message ?? '', style: bodyStyle);
    }
    final status = walletPirServerStatusText(context.l10n, state);
    return Column(
      key: const ValueKey('wallet_pir_server_settings'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          context.l10n.settingsPirChooseServer,
          style: AppTypography.labelLarge.copyWith(color: colors.text.accent),
        ),
        const SizedBox(height: AppSpacing.xxs),
        if (status != null) ...[
          const SizedBox(height: AppSpacing.xxs),
          Text(
            status.text,
            key: const ValueKey('wallet_pir_server_status'),
            style: bodyStyle.copyWith(
              color: status.warning ? colors.text.destructive : null,
            ),
          ),
        ],
        if (state.source != null) ...[
          const SizedBox(height: AppSpacing.xs),
          _ServerRow(
            server: WalletPirServerOption(
              label: context.l10n.endpointAutomatic,
              baseUrl: automaticPirChoice,
            ),
            selected: pendingBaseUrl == null
                ? state.automatic
                : pendingBaseUrl == automaticPirChoice,
            onTap: onSelect == null
                ? null
                : () => onSelect!(automaticPirChoice),
            detail: context.l10n.settingsPirAutoDetail,
            subtitle: state.automatic && state.activeBaseUrl != null
                ? '${context.l10n.settingsPirActive} · ${state.activeBaseUrl}'
                : '',
          ),
          const SizedBox(height: _rowGap),
          for (final server in state.servers) ...[
            _ServerRow(
              server: server,
              selected: pendingBaseUrl != null
                  ? server.baseUrl == pendingBaseUrl
                  : !state.automatic &&
                        state.customServer == null &&
                        server.baseUrl == state.selectedBaseUrl,
              onTap:
                  onSelect == null ||
                      pingSamples[server.baseUrl]?.status ==
                          WalletPirPingStatus.incompatible
                  ? null
                  : () => onSelect!(server.baseUrl),
              subtitle: state.customServer == null ? null : '',
              ping: pingSamples[server.baseUrl],
            ),
            const SizedBox(height: _rowGap),
          ],
        ],
        if (state.customServer case final custom?) ...[
          _ServerRow(
            server: WalletPirServerOption(
              label: context.l10n.settingsPirCustomServer,
              baseUrl: custom.baseUrl,
            ),
            selected: pendingBaseUrl == null && custom.isValid,
            onTap: onCustom,
            ping: pingSamples[custom.baseUrl],
          ),
          const SizedBox(height: _rowGap),
        ],
        if (state.source != null && !actionButtons) ...[
          AppButton(
            key: const ValueKey('wallet_pir_custom_server_option'),
            onPressed: onCustom,
            variant: AppButtonVariant.ghost,
            trailing: const AppIcon(AppIcons.chevronForward),
            child: Text(
              state.customServer == null
                  ? context.l10n.settingsPirCustomServerEllipsis
                  : context.l10n.settingsPirEditCustomServer,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
        ],
        if (actionButtons) ...[
          const SizedBox(height: AppSpacing.xs),
          AppButton(
            key: const ValueKey('wallet_pir_server_update'),
            expand: true,
            onPressed: onUpdate,
            child: Text(
              updating
                  ? context.l10n.commonUpdating
                  : context.l10n.commonUpdate,
            ),
          ),
          if (state.source != null) ...[
            const SizedBox(height: AppSpacing.s),
            AppButton(
              key: const ValueKey('wallet_pir_custom_server_option'),
              expand: true,
              variant: AppButtonVariant.secondary,
              onPressed: onCustom,
              leading: const AppIcon(AppIcons.edit),
              child: Text(
                state.customServer == null
                    ? context.l10n.settingsPirCustomServer
                    : context.l10n.settingsPirEditCustomServer,
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.s),
        ],
      ],
    );
  }
}

/// The one status line under the source, in everyday words. `null` when
/// everything is in order.
({String text, bool warning})? walletPirServerStatusText(
  AppLocalizations l10n,
  WalletPirServerState state,
) {
  if (state.source == null) {
    // A network with one fixed server has no list to choose from.
    return state.activeBaseUrl == null
        ? (text: l10n.settingsPirUnavailable, warning: true)
        : (text: l10n.endpointCurrent(state.activeBaseUrl!), warning: false);
  }
  if (state.usingFallback) {
    return (
      text: '${l10n.settingsPirFallback} · ${state.activeBaseUrl}',
      warning: true,
    );
  }
  if (state.checked &&
      state.activeBaseUrl == null &&
      (state.customServer?.isValid ?? state.servers.isNotEmpty)) {
    return (text: l10n.settingsPirNoCompatible, warning: true);
  }
  if (state.customServer case final custom?) {
    if (!custom.isValid) {
      return (text: l10n.settingsPirCustomInvalid, warning: true);
    }
    return state.refreshError == null
        ? null
        : (text: l10n.settingsPirListUpdateFailedCustom, warning: true);
  }
  if (state.refreshing && state.config == null) {
    return (text: l10n.settingsPirLoadingServers, warning: false);
  }
  final error = state.refreshError;
  if (state.config == null) {
    return error == null
        ? (text: l10n.settingsPirLoadingServers, warning: false)
        : (text: l10n.settingsPirListLoadFailed, warning: true);
  }
  if (state.needsSelection) {
    return (text: l10n.settingsPirServerRemoved, warning: true);
  }
  if (state.hasNoServers) {
    return (text: l10n.settingsPirNoServers, warning: true);
  }
  if (error != null) {
    return (text: l10n.settingsPirListUpdateFailed, warning: true);
  }
  if (state.refreshing) {
    return (text: l10n.settingsPirCheckingUpdates, warning: false);
  }
  return null;
}

class _ServerRow extends StatelessWidget {
  const _ServerRow({
    required this.server,
    required this.selected,
    required this.onTap,
    this.ping,
    this.detail,
    this.subtitle,
  });
  final String? detail;
  final String? subtitle;

  final WalletPirServerOption server;
  final bool selected;
  final VoidCallback? onTap;
  final WalletPirPingSample? ping;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final address = detail ?? server.baseUrl.replaceFirst('https://', '');
    final pingText =
        subtitle ?? ping?.label(context.l10n) ?? context.l10n.commonChecking;
    if (kAppFormFactor == AppFormFactor.mobile) {
      return MobileRadioCard(
        key: ValueKey('wallet_pir_server_option_${server.baseUrl}'),
        title: server.label,
        details: [address, if (pingText.isNotEmpty) pingText],
        selected: selected,
        onTap: onTap,
        semanticsLabel: '${server.label}, $address, $pingText',
      );
    }
    return Semantics(
      button: true,
      selected: selected,
      label: server.label,
      child: MouseRegion(
        cursor: onTap == null
            ? SystemMouseCursors.basic
            : SystemMouseCursors.click,
        child: GestureDetector(
          key: ValueKey('wallet_pir_server_option_${server.baseUrl}'),
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: selected ? colors.background.raised : colors.surface.card,
              borderRadius: BorderRadius.circular(AppRadii.small),
              border: Border.all(
                color: selected ? colors.border.medium : colors.border.subtle,
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.xs),
              child: Row(
                children: [
                  _SelectionDot(selected: selected),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          server.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.labelLarge.copyWith(
                            color: colors.text.accent,
                          ),
                        ),
                        Text(
                          address,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.bodySmall.copyWith(
                            color: colors.text.muted,
                          ),
                        ),
                        if (pingText.isNotEmpty) const SizedBox(height: 2),
                        if (pingText.isNotEmpty)
                          Text(
                            pingText,
                            key: ValueKey(
                              'wallet_pir_server_ping_${server.baseUrl}',
                            ),
                            style: AppTypography.labelMedium.copyWith(
                              color: colors.text.secondary,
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
      ),
    );
  }
}

class _SelectionDot extends StatelessWidget {
  const _SelectionDot({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected ? colors.icon.brandCrimson : colors.background.ground,
        border: Border.all(
          color: selected ? colors.icon.brandCrimson : colors.border.medium,
        ),
      ),
      child: SizedBox.square(
        dimension: 20,
        child: Center(
          child: selected
              ? DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: colors.background.ground,
                  ),
                  child: const SizedBox.square(dimension: 8),
                )
              : null,
        ),
      ),
    );
  }
}

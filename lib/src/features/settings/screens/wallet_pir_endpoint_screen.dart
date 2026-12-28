import 'package:flutter/services.dart' show TextInputAction;
import 'package:flutter/material.dart' show Scaffold;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_desktop_shell.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/layout/app_main_sidebar.dart';
import '../../../core/layout/app_pane_floating_bar.dart';
import '../../../core/layout/app_pane_scroll_scaffold.dart';
import '../../../core/layout/mobile/mobile_sticky_bottom_action.dart';
import '../../../core/layout/mobile/mobile_top_nav.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_text_field.dart';
import '../../../core/widgets/mobile/mobile_radio_card.dart';
import '../../../core/widgets/mobile_text_field.dart';
import '../../../providers/enhance_pir_provider.dart';
import '../../../providers/wallet_pir_server_provider.dart';
import '../../../services/wallet_pir/wallet_pir_latency.dart';
import '../widgets/endpoint_controls.dart';
import '../widgets/private_queries_turn_off.dart';
import '../widgets/wallet_pir_operator_menu.dart';
import '../widgets/wallet_pir_server_settings.dart';

class WalletPirEndpointScreen extends ConsumerStatefulWidget {
  const WalletPirEndpointScreen({super.key});
  static const path = '/settings/pir-endpoint';

  @override
  ConsumerState<WalletPirEndpointScreen> createState() =>
      _WalletPirEndpointScreenState();
}

const _mobile = kAppFormFactor == AppFormFactor.mobile;

class _WalletPirEndpointScreenState
    extends WalletPirPickerState<WalletPirEndpointScreen> {
  bool? _customTab;
  String? _pending;
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  void onApplied() {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/settings');
    }
  }

  void _switchTab(bool custom) {
    if (selecting || _customTab == custom) return;
    _focus.unfocus();
    setState(() {
      _customTab = custom;
      selectionError = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final async = ref.watch(walletPirServerProvider);
    final state = async.value;
    if (state == null) {
      return _page([
        _note(
          async.hasError
              ? l.settingsPirSettingsReadFailed
              : l.settingsPirLoadingServers,
        ),
      ]);
    }
    final customOnly = ref.watch(walletPirCustomOnlyProvider);
    if (!customOnly && state.source == null) {
      return _page([_note(l.settingsPirUnavailable)]);
    }
    final ready =
        customOnly ||
        ref.watch(privateQueriesControlEnabledProvider) ||
        ref.watch(swapRecoveryUsesServerProvider).value == true;
    if (!ready && !ref.watch(enhancePirAvailableProvider)) {
      return _page([_note(l.settingsPirUnavailable)]);
    }
    final live = customOnly
        ? const <String, WalletPirPingSample>{}
        : samplesFor(state);
    final samples = ready ? live : const <String, WalletPirPingSample>{};
    final transition = ref.watch(enhancePirTransitionProvider);
    if (_customTab == null) {
      _customTab = customOnly || state.customServer != null;
      customController.text = state.customServer?.baseUrl ?? '';
    }
    final custom = _customTab!;
    final current = state.automatic
        ? automaticPirChoice
        : state.customServer == null
        ? state.selectedBaseUrl
        : null;
    // A refresh or a protocol rejection can revoke an unapplied choice.
    if (_pending != null &&
        _pending != automaticPirChoice &&
        (!state.offered.contains(_pending) ||
            samples[_pending]?.status == WalletPirPingStatus.incompatible)) {
      _pending = null;
    }
    final choice = _pending ?? current;
    final status = ready && !customOnly
        ? walletPirServerStatusText(l, state)
        : null;
    final saved = state.automatic && !customOnly
        ? l.endpointAutomatic
        : state.customServer?.baseUrl ?? state.selectedServer?.label;
    final ping = state.customServer == null ? null : samples[saved]?.label(l);
    final input = custom ? validateCustom() : null;
    // Persistence can succeed before native installation fails. Keep the
    // explicit choice retryable even when it now equals the saved value.
    final retry = selectionError != null;
    final remove =
        customOnly && saved != null && customController.text.trim().isEmpty;
    final changed =
        remove ||
        (custom
            ? input?.url != null &&
                  (retry || input?.url != state.customServer?.baseUrl)
            : _pending != null && (retry || _pending != current));
    final canSubmit =
        changed &&
        !selecting &&
        (customOnly || ref.watch(walletPirRouteProvider) != null);
    Future<void> submit() {
      if (remove) return selectServer(automaticPirChoice);
      return custom ? selectCustom() : selectServer(choice!);
    }

    final action = !ready
        ? AppButton(
            key: const ValueKey('wallet_pir_enable'),
            expand: _mobile,
            constrainContent: true,
            onPressed: transition == EnhancePirTransition.changing
                ? null
                : () {
                    if (!ref.read(privateQueriesControlEnabledProvider)) {
                      togglePrivateQueries(context, ref);
                    }
                  },
            child: Text(
              l.settingsPirEnable,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          )
        : changed || selecting
        ? AppButton(
            key: const ValueKey('wallet_pir_server_update'),
            expand: _mobile,
            constrainContent: _mobile,
            minWidth: _mobile ? null : 196,
            onPressed: canSubmit ? submit : null,
            child: Text(
              selecting
                  ? l.commonUpdating
                  : remove
                  ? l.commonRemove
                  : l.endpointUpdate,
            ),
          )
        : null;
    return _page([
      if (!customOnly) _tabs(custom),
      const SizedBox(height: AppSpacing.base),
      if (!ready) ...[
        _note(l.settingsPirEnableHint),
        if (transition != null) _note(transition.message(l)),
      ],
      if ((custom || !state.automatic) && saved != null)
        _note(l.endpointCurrent(ping == null ? saved : '$saved · $ping')),
      if (status != null) _note(status.text),
      if (selectionError != null) _note(selectionError!, error: true),
      if (custom) ...[
        _customCard(ready),
        const SizedBox(height: AppSpacing.sm),
        if (input?.error case final message?) _note(message, error: true),
        _note(l.settingsPirCustomOnly),
      ] else ...[
        _option(
          automaticPirChoice,
          l.endpointAutomatic,
          ready && state.automatic && state.activeBaseUrl != null
              ? _detail(state.activeBaseUrl!, samples)
              : l.settingsPirAutoDetail,
          current,
          choice,
          enabled: ready,
        ),
        if (state.servers.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.base),
          _note(l.settingsPirServers),
          for (final server in state.servers) ...[
            _option(
              server.baseUrl,
              server.label,
              _detail(server.baseUrl, samples),
              current,
              choice,
              enabled: ready,
              incompatible:
                  samples[server.baseUrl]?.status ==
                  WalletPirPingStatus.incompatible,
            ),
            const SizedBox(height: AppSpacing.s),
          ],
        ],
        WalletPirOperatorMenu(
          onOpen: repositoryAction,
          openFailed: repositoryOpenFailed,
        ),
      ],
    ], action: action);
  }

  String _detail(String url, Map<String, WalletPirPingSample> samples) {
    final address = url.replaceFirst('https://', '');
    final ping = samples[url]?.label(context.l10n);
    return ping == null ? address : '$address · $ping';
  }

  Widget _option(
    String url,
    String label,
    String detail,
    String? current,
    String? choice, {
    required bool enabled,
    bool incompatible = false,
  }) {
    final key = ValueKey('wallet_pir_server_option_$url');
    final onTap = !enabled || selecting || incompatible
        ? null
        : () => setState(() {
            _pending = url;
            selectionError = null;
          });
    if (_mobile) {
      return MobileRadioCard(
        key: key,
        title: label,
        iconName: AppIcons.endpoint,
        details: [incompatible ? context.l10n.settingsPirIncompatible : detail],
        selected: choice == url,
        onTap: onTap,
        enabled: enabled && !incompatible,
        semanticsLabel: '$label, $detail',
      );
    }
    return Semantics(
      button: true,
      selected: choice == url,
      enabled: onTap != null,
      child: Opacity(
        opacity: !enabled || incompatible ? 0.55 : 1,
        child: EndpointPresetCard(
          key: key,
          label: label,
          detailLabel: incompatible
              ? context.l10n.settingsPirIncompatible
              : detail,
          isCurrent: current == url,
          isSelected: choice == url,
          onTap: onTap,
        ),
      ),
    );
  }

  Widget _note(String text, {bool error = false}) => Padding(
    padding: const EdgeInsets.only(bottom: AppSpacing.s),
    child: Text(
      text,
      style: AppTypography.bodyMedium.copyWith(
        color: error
            ? context.colors.text.destructive
            : context.colors.text.secondary,
      ),
    ),
  );

  Widget _tabs(bool custom) {
    Widget tab(bool isCustom) {
      final label = isCustom
          ? context.l10n.endpointCustom
          : context.l10n.settingsEndpointSelectFromList;
      final icon = isCustom ? AppIcons.edit : AppIcons.endpoint;
      void select() => _switchTab(isCustom);
      return _mobile
          ? Expanded(
              child: MobileEndpointModeTab(
                iconName: icon,
                label: label,
                selected: isCustom == custom,
                alignment: isCustom
                    ? Alignment.centerLeft
                    : Alignment.centerRight,
                onTap: select,
              ),
            )
          : Flexible(
              child: EndpointTabButton(
                icon: icon,
                label: label,
                selected: isCustom == custom,
                onTap: select,
              ),
            );
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        tab(false),
        const SizedBox(width: AppSpacing.xs),
        tab(true),
      ],
    );
  }

  Widget _customCard(bool ready) {
    final colors = context.colors;
    const key = ValueKey('wallet_pir_custom_server_input');
    const hint = 'https://pir.example'; // l10n-ignore: URL example
    void changed(String value) => setState(() => selectionError = null);
    return Container(
      key: const ValueKey('wallet_pir_custom_card'),
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: colors.background.homeCard,
        borderRadius: BorderRadius.circular(AppRadii.large),
        image: const DecorationImage(
          image: AssetImage('assets/illustrations/endpoint_custom_bg.webp'),
          fit: BoxFit.cover,
          alignment: Alignment.bottomCenter,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            context.l10n.endpointCustom,
            style: AppTypography.headlineLarge.copyWith(
              color: colors.text.homeCard,
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          if (_mobile)
            MobileTextField(
              fieldKey: key,
              controller: customController,
              focusNode: _focus,
              hintText: hint,
              enabled: ready && !selecting,
              onChanged: changed,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.done,
            )
          else
            SizedBox(
              height: 66,
              child: AppTextField(
                key: key,
                label: context.l10n.endpointCustom,
                showLabel: false,
                controller: customController,
                enabled: ready && !selecting,
                hintText: hint,
                onChanged: changed,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.done,
              ),
            ),
        ],
      ),
    );
  }

  Widget _page(List<Widget> children, {Widget? action}) {
    final title = context.l10n.settingsPirEndpoint;
    if (_mobile) {
      final list = ListView(
        padding: EdgeInsets.fromLTRB(
          kMobilePageMargin,
          AppSpacing.sm,
          kMobilePageMargin,
          action == null
              ? MediaQuery.paddingOf(context).bottom + AppSpacing.lg
              : MobileStickyBottomAction.contentInset(context),
        ),
        children: children,
      );
      return Scaffold(
        backgroundColor: context.colors.background.window,
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              MobileTopNav.back(
                title: title,
                onBack: selecting ? null : onApplied,
              ),
              Expanded(
                // Keep the same scroll view and editor while URL validity
                // changes. Inserting a parent here disposes the text client.
                child: MobileStickyBottomAction(
                  actionHeight: action == null
                      ? 0
                      : AppButtonSizing.largeHeight,
                  action: action ?? const SizedBox.shrink(),
                  child: list,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return AppDesktopShell(
      sidebar: const AppMainSidebar(),
      pane: AppDesktopPane(
        padding: EdgeInsets.zero,
        child: AppPaneFloatingBar(
          visible: action != null,
          overlayWidth: 420,
          bar: Padding(
            padding: const EdgeInsets.all(AppSpacing.sm),
            child: Center(child: action),
          ),
          builder: (context, reserve) => AppPaneScrollScaffold(
            toolbar: const AppPaneToolbar(backLinkMinWidth: 60),
            padding: EdgeInsets.only(bottom: reserve),
            child: Align(
              alignment: Alignment.topCenter,
              child: SizedBox(
                width: 396,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      title,
                      style: AppTypography.headlineLarge.copyWith(
                        color: context.colors.text.accent,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.base),
                    ...children,
                    const SizedBox(height: AppSpacing.base),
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

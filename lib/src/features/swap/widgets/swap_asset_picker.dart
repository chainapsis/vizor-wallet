import 'dart:async';

import 'package:flutter/material.dart' show InputDecoration, TextField;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../core/feedback/app_haptics.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/layout/mobile/mobile_keyboard_aware_height.dart';
import '../../../core/layout/mobile/mobile_scroll_edge_fades.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_modal_card.dart';
import '../../../core/widgets/app_tappable.dart';
import '../../../core/widgets/mobile_text_field.dart';
import '../domain/swap_asset.dart';
import 'swap_asset_icon.dart';
import 'swap_modal_controls.dart';

/// One token with every network it can be swapped on.
class SwapAssetGroup {
  SwapAssetGroup(this.routes) : assert(routes.isNotEmpty);

  final List<SwapAsset> routes;

  String get symbol => routes.first.symbol;
  bool get hasChoice => routes.length > 1;
}

/// Groups [assets] by symbol. Groups and their networks keep the input order.
List<SwapAssetGroup> groupSwapAssets(Iterable<SwapAsset> assets) {
  final bySymbol = <String, List<SwapAsset>>{};
  for (final asset in assets) {
    (bySymbol[asset.symbol.toUpperCase()] ??= []).add(asset);
  }
  return [for (final routes in bySymbol.values) SwapAssetGroup(routes)];
}

/// The groups that match [query], best first. Every word has to match the
/// token or the network, so "usdc base" leaves one network and picks directly.
List<SwapAssetGroup> searchSwapAssetGroups(
  List<SwapAssetGroup> groups,
  String query,
) {
  final words = query.trim().toLowerCase().split(RegExp(r'\s+'));
  if (words.first.isEmpty) return groups;
  int rank(SwapAssetGroup group) {
    final symbol = group.symbol.toLowerCase();
    // "solana" means SOL before every token on Solana.
    final name = group.routes.first.displayName.toLowerCase();
    if (words.contains(symbol) || name == words.join(' ')) return 0;
    if (words.any(symbol.startsWith)) return 1;
    return 2;
  }

  final matches = <SwapAssetGroup>[];
  for (final group in groups) {
    final routes = [
      for (final asset in group.routes)
        if (words.every(
          (word) =>
              asset.symbol.toLowerCase().contains(word) ||
              asset.displayName.toLowerCase().contains(word) ||
              asset.chainSearchText.toLowerCase().contains(word) ||
              asset.chainTicker.toLowerCase() == word,
        ))
          asset,
    ];
    if (routes.isNotEmpty) matches.add(SwapAssetGroup(routes));
  }
  final indexed = matches.indexed.toList()
    ..sort((a, b) {
      final byRank = rank(a.$2).compareTo(rank(b.$2));
      return byRank != 0 ? byRank : a.$1.compareTo(b.$1);
    });
  return [for (final (_, group) in indexed) group];
}

/// Loads the logos that the picker opens with, those of [recents] included, so
/// that the picker opens with them instead of filling in a moment later.
void precacheSwapAssetPicker(
  BuildContext context, {
  required List<SwapAsset> assets,
  required List<SwapAsset> recents,
}) {
  _precacheLogos(context, [
    // Named here and not taken from [assets], which can still be loading.
    ...swapMajorLogoAssets,
    for (final asset in recents) asset.tokenIconAsset,
    // Few enough to take them all, for the networks of any token.
    for (final asset in assets) asset.chainIconAsset,
  ]);
}

void _precacheLogos(BuildContext context, Iterable<String> paths) {
  for (final path in paths.toSet()) {
    // A logo that is missing shows its fallback where it is used.
    unawaited(precacheImage(AssetImage(path), context, onError: (_, _) {}));
  }
}

/// Picks the token first and its network second. A token on one network, a
/// recent pair and an exact search need a single tap.
///
/// Both steps share one fixed height, so the card does not jump between them
/// or while a search filters the list.
class SwapAssetPicker extends StatefulWidget {
  const SwapAssetPicker({
    required this.assets,
    required this.selected,
    required this.onSelected,
    required this.onClose,
    required this.receiving,
    this.loading = false,
    this.recents = const [],
    this.initialQuery = '',
    this.initialSymbol,
    super.key,
  });

  final List<SwapAsset> assets;

  /// [assets] are not the real ones yet. Placeholders stand in for them.
  final bool loading;
  final SwapAsset selected;
  final ValueChanged<SwapAsset> onSelected;

  /// The close button of the mobile sheet. The desktop card has none: its
  /// overlay closes it.
  final VoidCallback onClose;

  /// Whether this asset is paid out to an address; otherwise the user sends it
  /// from another wallet.
  final bool receiving;

  /// Pairs used before, newest first. The first three besides [selected] get a
  /// tile.
  final List<SwapAsset> recents;
  final String initialQuery;

  /// Opens on this token's networks, for previews.
  final String? initialSymbol;

  @override
  State<SwapAssetPicker> createState() => _SwapAssetPickerState();
}

const _mobile = kAppFormFactor == AppFormFactor.mobile;
const double _rowHeight = _mobile ? 56 : 48;
const double _iconSize = _mobile ? 40 : 32;

class _SwapAssetPickerState extends State<SwapAssetPicker>
    with SingleTickerProviderStateMixin {
  /// The app's entrance curve (AGENTS.md, Motion).
  static const _curve = Cubic(0.23, 1, 0.32, 1);

  late final _tokenQuery = TextEditingController(text: widget.initialQuery);
  final _tokenFocus = FocusNode(debugLabel: 'SwapAssetPickerTokens');
  final _tokenScroll = ScrollController();

  /// What was selected when the picker opened. The order follows it, not the
  /// new choice, or the list would shuffle while the picker closes.
  late final _current = widget.selected;

  /// The recent pairs known when the list was first shown. Later ones would
  /// push it down under the pointer.
  List<SwapAsset> _recents = const [];

  /// 0 on the token step, 1 on the network step.
  late final _step = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
    value: widget.initialSymbol == null ? 0 : 1,
  );
  late final _position = CurvedAnimation(
    parent: _step,
    curve: _curve,
    reverseCurve: _curve.flipped,
  );

  late String? _openSymbol = widget.initialSymbol;

  /// The network step on screen, kept while it leaves.
  late String? _shownSymbol = widget.initialSymbol;

  @override
  void initState() {
    super.initState();
    if (!widget.loading) _recents = widget.recents;
    _step.addStatusListener((status) {
      if (status.isDismissed) setState(() => _shownSymbol = null);
    });
    if (_openSymbol == null) _focusTokens();
    // The rest of the list, before it is scrolled to.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _precacheLogos(context, [
        for (final asset in widget.assets) asset.tokenIconAsset,
      ]);
    });
  }

  @override
  void didUpdateWidget(SwapAssetPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.loading && !widget.loading) _recents = widget.recents;
    // The open token can drop out of a refreshed list.
    if (_openSymbol != null &&
        !groupSwapAssets(
          widget.assets,
        ).any((group) => group.symbol == _openSymbol)) {
      _openSymbol = _shownSymbol = null;
      _step.value = 0;
      _focusTokens();
    }
  }

  @override
  void dispose() {
    _position.dispose();
    _step.dispose();
    _tokenQuery.dispose();
    _tokenFocus.dispose();
    _tokenScroll.dispose();
    super.dispose();
  }

  /// Desktop types right away. A phone keyboard would cover the recent pairs
  /// and most of the list, so mobile waits for a tap on the field.
  void _focusTokens() {
    if (_mobile) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _openSymbol == null) _tokenFocus.requestFocus();
    });
  }

  void _pick(SwapAsset asset) {
    if (_mobile && asset != widget.selected) {
      unawaited(AppHaptics.selection());
    }
    widget.onSelected(asset);
  }

  void _openGroup(SwapAssetGroup group) {
    if (!group.hasChoice) return _pick(group.routes.single);
    setState(() => _openSymbol = _shownSymbol = group.symbol);
    _step.forward();
  }

  void _back() {
    setState(() => _openSymbol = null);
    _step.reverse();
    _focusTokens();
  }

  @override
  Widget build(BuildContext context) {
    // The list can refresh while the picker is open.
    final groups = groupSwapAssets(widget.assets);
    final shown = groups
        .where((group) => group.symbol == _shownSymbol)
        .firstOrNull;
    final networksOpen = _openSymbol != null;
    final body = Stack(
      fit: StackFit.expand,
      children: [
        _StepPage(
          position: _position,
          network: false,
          active: !networksOpen,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const _Header(),
              Expanded(child: _tokenStep(context, groups)),
            ],
          ),
        ),
        if (shown != null)
          _StepPage(
            key: ValueKey(shown.symbol),
            position: _position,
            network: true,
            active: networksOpen,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Header(group: shown, onBack: _back),
                Expanded(
                  child: _NetworkStep(
                    group: shown,
                    current: _current,
                    selected: widget.selected,
                    recent: _recents.where(shown.routes.contains).firstOrNull,
                    receiving: widget.receiving,
                    active: networksOpen,
                    onPick: _pick,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
    if (_mobile) {
      final sheet = MobileModalScaffold(
        key: const ValueKey('swap_external_asset_menu'),
        title: '',
        // The header is part of the body, so that the list can run the full
        // width of the card with its scrollbar in the margin.
        showTitle: false,
        onClose: widget.onClose,
        horizontalPadding: 0,
        bottomPadding: 0,
        child: MobileKeyboardAwareHeight(
          reserved: 84,
          min: 300,
          max: 570,
          builder: (_, height, child) => SizedBox(height: height, child: child),
          child: body,
        ),
      );
      // The system back button leaves the network step first. Tapping outside
      // or dragging the sheet down still closes it, which a PopScope here
      // would turn into a step back as well.
      if (Router.maybeOf(context)?.backButtonDispatcher == null) return sheet;
      return BackButtonListener(
        onBackButtonPressed: () async {
          if (!networksOpen) return false;
          _back();
          return true;
        },
        child: sheet,
      );
    }
    final colors = context.colors;
    return CallbackShortcuts(
      bindings: {
        // On the token step Escape is the overlay's, which closes the picker.
        if (networksOpen)
          const SingleActivator(
            LogicalKeyboardKey.escape,
            includeRepeats: false,
          ): _back,
      },
      child: Container(
        key: const ValueKey('swap_external_asset_menu'),
        width: 360,
        height: 540,
        clipBehavior: Clip.antiAlias,
        padding: const EdgeInsets.only(top: AppSpacing.md),
        decoration: BoxDecoration(
          color: colors.background.base,
          borderRadius: BorderRadius.circular(AppRadii.large),
          boxShadow: appModalShadow,
        ),
        // The mobile sheet brings these fades itself.
        child: MobileScrollEdgeFades(
          color: colors.background.base,
          child: body,
        ),
      ),
    );
  }

  Widget _tokenStep(BuildContext context, List<SwapAssetGroup> all) {
    final query = _tokenQuery.text;
    final searching = query.trim().isNotEmpty;
    final groups = searching
        ? searchSwapAssetGroups(all, query)
        // The current token leads, to change its network without a search.
        : [
            ...all.where((group) => group.routes.contains(_current)),
            ...all.where((group) => !group.routes.contains(_current)),
          ];
    final recents = searching
        ? const <SwapAsset>[]
        : _recents
              .where(
                (asset) => asset != _current && widget.assets.contains(asset),
              )
              .take(_RecentHeader.slots)
              .toList();
    Widget row(SwapAssetGroup group) => _TokenRow(
      group: group,
      selected: group.routes.contains(widget.selected) ? widget.selected : null,
      onTap: () => _openGroup(group),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SearchField(
          controller: _tokenQuery,
          focusNode: _tokenFocus,
          hint: context.l10n.swapAssetSelectorSearchHint,
          onChanged: () => setState(() {
            if (_tokenScroll.hasClients) _tokenScroll.jumpTo(0);
          }),
        ),
        const SizedBox(height: AppSpacing.xs),
        Expanded(
          child: widget.loading
              ? _ListSkeleton(
                  recents: searching
                      ? 0
                      : widget.recents
                            .where((asset) => asset != _current)
                            .take(_RecentHeader.slots)
                            .length,
                )
              : groups.isEmpty
              ? _Empty(context.l10n.swapAssetSelectorEmpty)
              : _PickerList(
                  controller: _tokenScroll,
                  header: recents.isEmpty
                      ? null
                      : _RecentHeader(
                          tiles: [
                            for (final asset in recents)
                              _RecentTile(
                                asset: asset,
                                onTap: () => _pick(asset),
                              ),
                          ],
                        ),
                  rowCount: groups.length,
                  rowBuilder: (index) => row(groups[index]),
                ),
        ),
      ],
    );
  }
}

/// One step of the picker. The two slide past each other by a short distance
/// as they cross-fade; with Reduce Motion they only fade.
class _StepPage extends StatelessWidget {
  const _StepPage({
    required this.position,
    required this.network,
    required this.active,
    required this.child,
    super.key,
  });

  static const double _travel = _mobile ? 40 : 28;

  final Animation<double> position;
  final bool network;

  /// Whether this step is the one to use. The other one is on its way out.
  final bool active;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final travel = MediaQuery.disableAnimationsOf(context) ? 0.0 : _travel;
    return AnimatedBuilder(
      animation: position,
      builder: (_, child) {
        final at = position.value;
        // One is nearly gone before the other shows, so texts never overlap.
        final opacity = network ? (at - 0.35) / 0.65 : 1 - at / 0.45;
        return Offstage(
          offstage: !active && opacity <= 0,
          child: Transform.translate(
            offset: Offset(travel * (network ? 1 - at : -at), 0),
            child: Opacity(opacity: opacity.clamp(0, 1), child: child),
          ),
        );
      },
      child: IgnorePointer(
        ignoring: !active,
        child: ExcludeSemantics(
          excluding: !active,
          child: ExcludeFocus(
            excluding: !active,
            child: RepaintBoundary(child: child),
          ),
        ),
      ),
    );
  }
}

class _NetworkStep extends StatefulWidget {
  const _NetworkStep({
    required this.group,
    required this.current,
    required this.selected,
    required this.recent,
    required this.receiving,
    required this.active,
    required this.onPick,
  });

  final SwapAssetGroup group;
  final SwapAsset current;
  final SwapAsset selected;
  final SwapAsset? recent;
  final bool receiving;
  final bool active;
  final ValueChanged<SwapAsset> onPick;

  @override
  State<_NetworkStep> createState() => _NetworkStepState();
}

class _NetworkStepState extends State<_NetworkStep> {
  /// A list longer than this gets its own search.
  static const _searchable = 8;

  final _query = TextEditingController();
  final _scroll = ScrollController();
  final _searchFocus = FocusNode(debugLabel: 'SwapAssetPickerNetworks');

  /// Holds focus when there is no search field, so that Escape still reaches
  /// the picker before the overlay around it.
  final _stepFocus = FocusNode(debugLabel: 'SwapAssetPickerStep');

  bool get _hasSearch => widget.group.routes.length > _searchable;

  @override
  void initState() {
    super.initState();
    _takeFocus();
  }

  @override
  void didUpdateWidget(_NetworkStep oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) _takeFocus();
  }

  @override
  void dispose() {
    _query.dispose();
    _scroll.dispose();
    _searchFocus.dispose();
    _stepFocus.dispose();
    super.dispose();
  }

  void _takeFocus() {
    if (_mobile) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.active) return;
      (_hasSearch ? _searchFocus : _stepFocus).requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    final group = widget.group;
    final query = _query.text.trim().toLowerCase();
    // The current network, then the one used last: most people keep one
    // network per token.
    final routes =
        {
              if (group.routes.contains(widget.current)) widget.current,
              ?widget.recent,
              ...group.routes,
            }
            .where(
              (asset) => asset.chainSearchText.toLowerCase().contains(query),
            )
            .toList();
    final chains = <String, int>{};
    for (final asset in group.routes) {
      chains.update(asset.chainLabel, (n) => n + 1, ifAbsent: () => 1);
    }
    Widget row(SwapAsset asset) => _NetworkRow(
      asset: asset,
      recent: asset == widget.recent,
      selected: asset == widget.selected,
      // Two routes on one network differ by contract only.
      contract: chains[asset.chainLabel]! > 1 ? _shortContract(asset) : null,
      onTap: () => widget.onPick(asset),
    );
    return Focus(
      focusNode: _stepFocus,
      skipTraversal: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
            child: Text(
              widget.receiving
                  ? context.l10n.swapAssetPickerNetworkReceiveHint
                  : context.l10n.swapAssetPickerNetworkSendHint,
              style: AppTypography.labelLarge.copyWith(
                fontWeight: FontWeight.w400,
                height: 1.4,
                color: context.colors.text.secondary,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.s),
          if (_hasSearch) ...[
            _SearchField(
              controller: _query,
              focusNode: _searchFocus,
              hint: context.l10n.addressBookSearchNetwork,
              // Dropped focus would send Escape past this step, to the overlay.
              onTapOutside: (_) => _stepFocus.requestFocus(),
              onChanged: () => setState(() {
                if (_scroll.hasClients) _scroll.jumpTo(0);
              }),
            ),
            const SizedBox(height: AppSpacing.xs),
          ],
          Expanded(
            child: routes.isEmpty
                ? _Empty(context.l10n.addressBookNoNetworks)
                : _PickerList(
                    controller: _scroll,
                    rowCount: routes.length,
                    rowBuilder: (index) => row(routes[index]),
                  ),
          ),
        ],
      ),
    );
  }
}

/// The title line. On the network step it starts with the way back and the
/// token's icon, one target that reaches down to the content below.
class _Header extends StatelessWidget {
  const _Header({this.group, this.onBack});

  static const double _line = 26;
  static const double _gap = AppSpacing.s;

  final SwapAssetGroup? group;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final group = this.group;
    return Padding(
      padding: const EdgeInsets.only(
        left: AppSpacing.sm,
        // Clears the sheet's close button.
        right: _mobile ? 56 : AppSpacing.sm,
      ),
      child: Row(
        children: [
          if (group != null) ...[
            AppTappable(
              key: const ValueKey('swap_asset_picker_back'),
              onTap: onBack,
              semanticsLabel: context.l10n.commonBack,
              child: Padding(
                padding: const EdgeInsets.only(bottom: _gap),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox.square(
                      dimension: _line,
                      child: AppIcon(
                        AppIcons.chevronBackward,
                        size: 20,
                        color: colors.icon.accent,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    SwapAssetIcon(
                      asset: group.routes.first,
                      size: _line,
                      showChainBadge: false,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
          ],
          Expanded(
            child: Container(
              constraints: const BoxConstraints(minHeight: _line),
              margin: const EdgeInsets.only(bottom: _gap),
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                group == null
                    ? context.l10n.swapAssetSelectorTitle
                    : context.l10n.swapAssetPickerNetworkTitle(group.symbol),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.bodyLarge.copyWith(
                  fontWeight: FontWeight.w600,
                  color: colors.text.accent,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A list across the full width of the card, its scrollbar in the margin.
///
/// The thumb shows while the list moves and, on desktop, while the pointer is
/// over it. The card's edge fades are what says that more follows. Rows share
/// one height, so the thumb's size and place are exact from the start.
class _PickerList extends StatefulWidget {
  const _PickerList({
    required this.controller,
    required this.rowCount,
    required this.rowBuilder,
    this.header,
  });

  final ScrollController controller;
  final Widget? header;
  final int rowCount;
  final Widget Function(int index) rowBuilder;

  @override
  State<_PickerList> createState() => _PickerListState();
}

class _PickerListState extends State<_PickerList> {
  static const double _thumb = 6;
  var _hovered = false;

  @override
  Widget build(BuildContext context) {
    const side = EdgeInsets.symmetric(horizontal: AppSpacing.sm);
    final header = widget.header;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: RawScrollbar(
        key: const ValueKey('swap_asset_selector_scrollbar'),
        controller: widget.controller,
        thumbVisibility: !_mobile && _hovered,
        interactive: true,
        radius: const Radius.circular(AppRadii.full),
        thickness: _thumb,
        minThumbLength: 40,
        crossAxisMargin: (AppSpacing.sm - _thumb) / 2,
        // Lines up with the first row and stays clear of the round corner.
        padding: const EdgeInsets.only(
          top: AppSpacing.xs,
          bottom: AppSpacing.md,
        ),
        fadeDuration: const Duration(milliseconds: 200),
        timeToFade: const Duration(milliseconds: 700),
        thumbColor: context.colors.background.overlay,
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: CustomScrollView(
            controller: widget.controller,
            physics: const ClampingScrollPhysics(),
            slivers: [
              const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.xs)),
              if (header != null)
                SliverPadding(
                  padding: side,
                  sliver: SliverToBoxAdapter(child: header),
                ),
              SliverPadding(
                padding: side.copyWith(bottom: AppSpacing.sm),
                sliver: SliverPrototypeExtentList.builder(
                  prototypeItem: _PickerRow(
                    icon: const SizedBox.square(dimension: _iconSize),
                    title: '',
                    subtitle: '',
                    highlighted: false,
                    onTap: () {},
                  ),
                  itemCount: widget.rowCount,
                  itemBuilder: (_, index) => widget.rowBuilder(index),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Stands in for the token list, row for row, while it loads. It is there from
/// the first frame: an empty card reads as broken, a short flash does not.
class _ListSkeleton extends StatelessWidget {
  const _ListSkeleton({required this.recents});

  /// How many recent tiles to leave room for.
  final int recents;

  @override
  Widget build(BuildContext context) {
    final color = context.colors.text.secondary.withValues(alpha: 0.18);
    Widget bone(double width, double height) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(AppRadii.full),
      ),
    );
    // An empty text gives the bone the height of the line it stands in for.
    Widget line(double width, TextStyle style) => Stack(
      alignment: Alignment.center,
      children: [
        Text(' ', style: style),
        bone(width, 10),
      ],
    );
    return Semantics(
      container: true,
      label: context.l10n.commonLoading,
      child: ExcludeSemantics(
        child: ListView(
          key: const ValueKey('swap_asset_picker_skeleton'),
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.sm,
            AppSpacing.xs,
            AppSpacing.sm,
            0,
          ),
          children: [
            if (recents > 0)
              _RecentHeader(
                tiles: [
                  for (var i = 0; i < recents; i++)
                    _RecentTileFrame(
                      color: context.colors.background.ground,
                      icon: bone(32, 32),
                      symbol: line(36, AppTypography.labelMedium),
                      network: line(48, AppTypography.labelMedium),
                    ),
                ],
              ),
            for (var i = 0; i < 9; i++)
              _PickerRowFrame(
                icon: bone(_iconSize, _iconSize),
                title: line(44 + (i * 17) % 28, AppTypography.labelLarge),
                subtitle: line(76 + (i * 23) % 40, AppTypography.labelLarge),
              ),
          ],
        ),
      ),
    );
  }
}

/// A tap target that tints under the pointer and while pressed.
class _Pressable extends StatefulWidget {
  const _Pressable({
    required this.onTap,
    required this.semanticsLabel,
    required this.builder,
    super.key,
  });

  final VoidCallback onTap;
  final String semanticsLabel;

  /// Gets the tint to lay over the target's own color, or null at rest.
  final Widget Function(BuildContext context, Color? tint) builder;

  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable> {
  var _hovered = false;
  var _pressed = false;

  @override
  Widget build(BuildContext context) {
    final tint = context.colors.background.neutralSubtleOpacity;
    return Semantics(
      button: true,
      label: widget.semanticsLabel,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => setState(() => _pressed = true),
          onTapUp: (_) => setState(() => _pressed = false),
          onTapCancel: () => setState(() => _pressed = false),
          onTap: widget.onTap,
          child: ExcludeSemantics(
            child: widget.builder(
              context,
              _pressed
                  ? tint
                  : _hovered
                  ? tint.withValues(alpha: tint.a / 2)
                  : null,
            ),
          ),
        ),
      ),
    );
  }
}

String? _shortContract(SwapAsset asset) {
  final contract = asset.assetId?.split(':').last;
  if (contract == null || contract.length < 12) return contract;
  return '${contract.substring(0, 6)}...${contract.substring(contract.length - 4)}';
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: AppSpacing.xxs, bottom: AppSpacing.xs),
    child: Text(
      text,
      style: AppTypography.labelMedium.copyWith(
        color: context.colors.text.secondary,
      ),
    ),
  );
}

/// The recent tiles, a third of the width each, and the label of the full list
/// that follows.
class _RecentHeader extends StatelessWidget {
  const _RecentHeader({required this.tiles});

  static const slots = 3;

  final List<Widget> tiles;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _SectionLabel(context.l10n.swapAssetPickerRecent),
      Row(
        children: [
          for (var i = 0; i < slots; i++) ...[
            if (i > 0) const SizedBox(width: AppSpacing.xs),
            Expanded(child: i < tiles.length ? tiles[i] : const SizedBox()),
          ],
        ],
      ),
      const SizedBox(height: AppSpacing.sm),
      _SectionLabel(context.l10n.swapAssetPickerAllAssets),
    ],
  );
}

class _RecentTile extends StatelessWidget {
  const _RecentTile({required this.asset, required this.onTap});

  final SwapAsset asset;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    Text line(String text, Color color, [FontWeight? weight]) => Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AppTypography.labelMedium.copyWith(
        color: color,
        fontWeight: weight,
      ),
    );
    return _Pressable(
      key: ValueKey('swap_asset_recent_${asset.identityKey}'),
      onTap: onTap,
      semanticsLabel: '${asset.symbol}, ${asset.chainLabel}',
      builder: (_, tint) => _RecentTileFrame(
        color: tint == null
            ? colors.background.ground
            : Color.alphaBlend(tint, colors.background.ground),
        icon: SwapAssetIcon(asset: asset, size: 32),
        symbol: line(asset.symbol, colors.text.accent),
        network: line(asset.chainLabel, colors.text.secondary, FontWeight.w400),
      ),
    );
  }
}

/// The layout of a recent tile, shared with its placeholder.
class _RecentTileFrame extends StatelessWidget {
  const _RecentTileFrame({
    required this.color,
    required this.icon,
    required this.symbol,
    required this.network,
  });

  final Color color;
  final Widget icon;
  final Widget symbol;
  final Widget network;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(
      horizontal: AppSpacing.xs,
      vertical: AppSpacing.s,
    ),
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(AppRadii.small),
    ),
    child: Column(
      children: [
        icon,
        const SizedBox(height: AppSpacing.xs),
        symbol,
        const SizedBox(height: 2),
        network,
      ],
    ),
  );
}

class _PickerRow extends StatelessWidget {
  const _PickerRow({
    required this.icon,
    required this.title,
    required this.onTap,
    required this.highlighted,
    this.subtitle,
    this.trailing,
    super.key,
  });

  final Widget icon;
  final String title;
  final String? subtitle;

  /// Gets the row's own color, for marks that cut into each other on it.
  final Widget Function(Color surface)? trailing;
  final VoidCallback onTap;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Semantics(
      selected: highlighted,
      child: _Pressable(
        onTap: onTap,
        semanticsLabel: subtitle == null ? title : '$title, $subtitle',
        builder: (_, tint) {
          final fill = highlighted
              ? colors.background.neutralSubtleOpacity
              : tint;
          return _PickerRowFrame(
            color: fill,
            icon: icon,
            title: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.labelLarge.copyWith(
                color: colors.text.accent,
              ),
            ),
            subtitle: subtitle == null
                ? null
                : Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.labelLarge.copyWith(
                      fontWeight: FontWeight.w400,
                      color: colors.text.secondary,
                    ),
                  ),
            trailing: trailing?.call(
              fill == null
                  ? colors.background.base
                  : Color.alphaBlend(fill, colors.background.base),
            ),
          );
        },
      ),
    );
  }
}

/// The layout of a row, shared with its placeholder.
class _PickerRowFrame extends StatelessWidget {
  const _PickerRowFrame({
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.color,
  });

  final Widget icon;
  final Widget title;
  final Widget? subtitle;
  final Widget? trailing;
  final Color? color;

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minHeight: _rowHeight),
    margin: const EdgeInsets.only(bottom: AppSpacing.xxs),
    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs, vertical: 6),
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(AppRadii.small),
    ),
    child: Row(
      children: [
        icon,
        const SizedBox(width: AppSpacing.s),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              title,
              if (subtitle case final subtitle?) ...[
                const SizedBox(height: 2),
                subtitle,
              ],
            ],
          ),
        ),
        if (trailing case final trailing?) ...[
          const SizedBox(width: AppSpacing.xs),
          trailing,
        ],
      ],
    ),
  );
}

class _TokenRow extends StatelessWidget {
  const _TokenRow({
    required this.group,
    required this.selected,
    required this.onTap,
  });

  final SwapAssetGroup group;
  final SwapAsset? selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final selected = this.selected;
    return _PickerRow(
      key: ValueKey(
        group.hasChoice
            ? 'swap_asset_group_${group.symbol}'
            : 'swap_asset_row_${group.routes.single.identityKey}',
      ),
      icon: SwapAssetIcon(
        asset: group.routes.first,
        size: _iconSize,
        badgeScale: _mobile ? 0.5 : 0.625,
        overhangScale: _mobile ? 0.1 : 0.125,
        showChainBadge: !group.hasChoice,
      ),
      title: group.symbol,
      subtitle: !group.hasChoice
          ? group.routes.single.chainLabel
          : selected == null
          ? context.l10n.swapAssetPickerNetworkCount(group.routes.length)
          : context.l10n.swapAssetPickerSelectedNetwork(selected.chainLabel),
      highlighted: selected != null,
      onTap: onTap,
      trailing: group.hasChoice
          ? (surface) => Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _NetworkStack(group: group, ring: surface),
                const SizedBox(width: AppSpacing.xxs),
                AppIcon(
                  AppIcons.chevronForward,
                  size: 16,
                  color: colors.icon.muted,
                ),
              ],
            )
          : selected != null
          ? (_) => AppIcon(AppIcons.check, size: 20, color: colors.icon.accent)
          : null,
    );
  }
}

/// The first networks of a token; the row's text says how many there are.
class _NetworkStack extends StatelessWidget {
  const _NetworkStack({required this.group, required this.ring});

  static const _shown = 3;
  static const double _size = 20;
  static const double _step = 15;

  final SwapAssetGroup group;
  final Color ring;

  @override
  Widget build(BuildContext context) {
    final seen = <String>{};
    final chains = [
      for (final asset in group.routes)
        if (seen.add(asset.chainTicker)) asset,
    ];
    final shown = chains.take(_shown).toList();
    return ExcludeSemantics(
      child: SizedBox(
        width: _size + _step * (shown.length - 1),
        height: _size,
        child: Stack(
          children: [
            for (final (index, asset) in shown.indexed)
              Positioned(
                left: _step * index,
                child: Container(
                  width: _size,
                  height: _size,
                  padding: const EdgeInsets.all(1.5),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: ring,
                  ),
                  child: Image.asset(asset.chainIconAsset),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _NetworkRow extends StatelessWidget {
  const _NetworkRow({
    required this.asset,
    required this.recent,
    required this.selected,
    required this.contract,
    required this.onTap,
  });

  final SwapAsset asset;
  final bool recent;
  final bool selected;
  final String? contract;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return _PickerRow(
      key: ValueKey('swap_asset_row_${asset.identityKey}'),
      icon: SizedBox.square(
        dimension: _iconSize,
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: Image.asset(asset.chainIconAsset),
        ),
      ),
      title: asset.chainLabel,
      subtitle: contract,
      highlighted: selected,
      onTap: onTap,
      trailing: selected
          ? (_) => AppIcon(AppIcons.check, size: 20, color: colors.icon.accent)
          : recent
          ? (_) => Text(
              context.l10n.swapAssetPickerRecent,
              style: AppTypography.labelMedium.copyWith(
                fontWeight: FontWeight.w400,
                color: colors.text.secondary,
              ),
            )
          : null,
    );
  }
}

class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.controller,
    required this.focusNode,
    required this.hint,
    required this.onChanged,
    this.onTapOutside,
  });

  static const _fieldKey = ValueKey('swap_asset_search_field');

  final TextEditingController controller;
  final FocusNode focusNode;
  final String hint;
  final VoidCallback onChanged;

  /// Replaces the desktop default, which only drops the focus.
  final TapRegionCallback? onTapOutside;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clear = controller.text.isEmpty
        ? null
        : SwapInlineIconButton(
            key: const ValueKey('swap_asset_search_clear_button'),
            iconName: AppIcons.cross,
            semanticsLabel: context.l10n.addressBookClearSearch,
            size: _mobile ? AppInputSizing.iconSize : 20,
            onTap: () {
              controller.clear();
              onChanged();
              focusNode.requestFocus();
            },
          );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      child: _mobile
          ? MobileTextField(
              fieldKey: _fieldKey,
              controller: controller,
              focusNode: focusNode,
              hintText: hint,
              textInputAction: TextInputAction.search,
              onChanged: (_) => onChanged(),
              leading: SizedBox(
                width: AppInputSizing.iconWrapWidth,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: AppIcon(
                    AppIcons.search,
                    size: AppInputSizing.iconSize,
                    color: colors.icon.accent,
                  ),
                ),
              ),
              trailing: clear == null
                  ? null
                  : Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: clear,
                    ),
            )
          : ListenableBuilder(
              listenable: focusNode,
              builder: (_, child) => Container(
                height: 46,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: colors.background.ground,
                  border: Border.all(
                    width: 1.5,
                    color: focusNode.hasFocus || clear != null
                        ? colors.border.medium
                        : colors.border.medium.withValues(alpha: 0),
                  ),
                  borderRadius: BorderRadius.circular(AppRadii.small),
                ),
                child: child,
              ),
              child: Row(
                children: [
                  AppIcon(AppIcons.search, size: 20, color: colors.icon.accent),
                  const SizedBox(width: AppSpacing.s),
                  Expanded(
                    child: TextField(
                      key: _fieldKey,
                      controller: controller,
                      focusNode: focusNode,
                      onChanged: (_) => onChanged(),
                      onTapOutside: onTapOutside,
                      textInputAction: TextInputAction.search,
                      style: AppTypography.labelLarge.copyWith(
                        color: colors.text.accent,
                      ),
                      cursorColor: colors.text.accent,
                      decoration: InputDecoration.collapsed(
                        hintText: hint,
                        hintStyle: AppTypography.labelLarge.copyWith(
                          fontWeight: FontWeight.w400,
                          color: colors.text.muted,
                        ),
                      ),
                    ),
                  ),
                  ?clear,
                ],
              ),
            ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: AppTypography.labelLarge.copyWith(
          fontWeight: FontWeight.w400,
          color: context.colors.text.secondary,
        ),
      ),
    ),
  );
}

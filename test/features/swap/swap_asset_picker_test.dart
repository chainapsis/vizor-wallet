import 'dart:io' show File;
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_pane_modal_overlay.dart';
import 'package:zcash_wallet/src/features/swap/domain/swap_asset.dart';
import 'package:zcash_wallet/src/features/swap/widgets/swap_asset_picker.dart';
import 'package:zcash_wallet/widgetbook/fixtures/swap_catalog_fixture.dart';

import '../../support/app_test_fonts.dart';

void main() {
  setUpAll(loadAppTestFonts);

  final assets = swapCatalogFixture();
  SwapAsset route(String symbol, String chain) => assets.firstWhere(
    (asset) => asset.symbol == symbol && asset.chainTicker == chain,
  );
  Finder group(String symbol) =>
      find.byKey(ValueKey('swap_asset_group_$symbol'));
  Finder row(SwapAsset asset) =>
      find.byKey(ValueKey('swap_asset_row_${asset.identityKey}'));
  Finder recent(SwapAsset asset) =>
      find.byKey(ValueKey('swap_asset_recent_${asset.identityKey}'));
  final field = find.byKey(const ValueKey('swap_asset_search_field'));
  final back = find.byKey(const ValueKey('swap_asset_picker_back'));

  late List<SwapAsset> picked;
  late int dismissed;
  setUp(() {
    picked = [];
    dismissed = 0;
  });

  Future<void> pump(
    WidgetTester tester, {
    List<SwapAsset>? listed,
    List<SwapAsset>? recents,
    bool receiving = true,
    bool loading = false,
    bool settle = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: AppTheme(
          data: AppThemeData.light,
          child: Material(
            child: Stack(
              children: [
                AppPaneModalOverlay(
                  onDismiss: () => dismissed++,
                  child: SwapAssetPicker(
                    assets: listed ?? assets,
                    selected: route('USDC', 'base'),
                    recents:
                        recents ??
                        [route('USDC', 'base'), route('USDT', 'tron')],
                    receiving: receiving,
                    loading: loading,
                    onSelected: picked.add,
                    onClose: () {},
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (settle) await tester.pumpAndSettle();
  }

  test('groups keep every route of the catalog', () {
    final groups = groupSwapAssets(assets);
    expect(groups.expand((group) => group.routes).toSet(), assets.toSet());
    expect(groups.length, lessThan(assets.length * 0.6));
    expect(groups.first.symbol, 'USDC');
  });

  test('search narrows to a network or ranks the token first', () {
    final groups = groupSwapAssets(assets);
    final exact = searchSwapAssetGroups(groups, 'usdc base').first;
    expect(exact.routes, [route('USDC', 'base')]);
    expect(searchSwapAssetGroups(groups, 'solana').first.symbol, 'SOL');
    expect(searchSwapAssetGroups(groups, 'eth').first.symbol, 'ETH');
    expect(searchSwapAssetGroups(groups, 'no such token'), isEmpty);
  });

  testWidgets('a token on several networks asks for one', (tester) async {
    await pump(tester);
    await tester.tap(group('ETH'));
    await tester.pumpAndSettle();
    expect(picked, isEmpty);
    await tester.tap(row(route('ETH', 'arb')));
    expect(picked, [route('ETH', 'arb')]);
  });

  testWidgets('a recent pair, a single network and an exact search take one '
      'tap', (tester) async {
    await pump(tester);
    // The current pair is not offered again.
    expect(recent(route('USDC', 'base')), findsNothing);
    await tester.tap(recent(route('USDT', 'tron')));
    await tester.enterText(field, 'dai');
    await tester.pumpAndSettle();
    expect(recent(route('USDT', 'tron')), findsNothing);
    await tester.tap(row(route('DAI', 'eth')));
    await tester.enterText(field, 'usdc arb');
    await tester.pumpAndSettle();
    await tester.tap(row(route('USDC', 'arb')));
    expect(picked, [
      route('USDT', 'tron'),
      route('DAI', 'eth'),
      route('USDC', 'arb'),
    ]);
  });

  testWidgets('shows three recent pairs, or no section without any', (
    tester,
  ) async {
    final used = [
      route('USDT', 'tron'),
      route('BTC', 'btc'),
      route('SOL', 'sol'),
      route('ETH', 'arb'),
    ];
    await pump(tester, recents: used);
    expect(find.text('Recently used'), findsOneWidget);
    for (final asset in used.take(3)) {
      expect(recent(asset), findsOneWidget);
    }
    expect(recent(used.last), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await pump(tester, recents: const []);
    expect(find.text('Recently used'), findsNothing);
    expect(find.text('All assets'), findsNothing);
  });

  testWidgets('back keeps the search and the scroll position', (tester) async {
    await pump(tester);
    await tester.enterText(field, 'usd');
    await tester.pumpAndSettle();
    await tester.tap(group('USDT'));
    await tester.pumpAndSettle();
    expect(group('USDT'), findsNothing);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, 'usd');

    await tester.enterText(field, '');
    await tester.pumpAndSettle();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
    await tester.pumpAndSettle();
    double offset() => tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!
        .offset;
    final before = offset();
    expect(before, greaterThan(200));
    final open = find
        .byWidgetPredicate(
          (widget) =>
              widget.key is ValueKey<String> &&
              (widget.key! as ValueKey<String>).value.startsWith(
                'swap_asset_group_',
              ),
        )
        .hitTestable()
        .first;
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(offset(), 0);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(offset(), before);
  });

  // USDC has a network search field to hold focus, SOL has none.
  for (final symbol in ['USDC', 'SOL']) {
    testWidgets('Escape leaves the $symbol networks, then the picker', (
      tester,
    ) async {
      await pump(tester);
      await tester.enterText(field, symbol);
      await tester.pumpAndSettle();
      await tester.tap(group(symbol));
      await tester.pumpAndSettle();
      expect(find.text('$symbol networks'), findsOneWidget);
      expect(field, symbol == 'USDC' ? findsOneWidget : findsNothing);
      // A click beside the rows leaves the keyboard with the picker.
      await tester.tap(
        find.textContaining('Pick the network'),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();

      // Held down, it still goes back one step only.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Select asset'), findsOneWidget);
      expect(dismissed, 0);
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      expect(dismissed, 1);
    });
  }

  testWidgets('the network step names the side the network has to match', (
    tester,
  ) async {
    for (final (receiving, text) in [
      (true, 'Pick the network the receiving address is on.'),
      (false, "Pick the network you're sending from."),
    ]) {
      await tester.pumpWidget(const SizedBox());
      await pump(tester, receiving: receiving);
      await tester.tap(group('ETH'));
      await tester.pumpAndSettle();
      expect(find.textContaining(text), findsOneWidget);
    }
  });

  testWidgets('two contracts on one network are told apart', (tester) async {
    final twins = [
      for (final contract in ['0x1111aaaa2222', '0x3333bbbb4444'])
        SwapAsset.live(
          assetId: '1cs_v1:monad:erc20:$contract',
          symbol: 'TWIN',
          blockchain: 'monad',
          decimals: 6,
        ),
    ];
    await pump(tester, listed: [...assets, ...twins]);
    await tester.enterText(field, 'twin');
    await tester.pumpAndSettle();
    await tester.tap(group('TWIN'));
    await tester.pumpAndSettle();
    final contracts = {
      for (final asset in twins)
        tester
            .widgetList<Text>(
              find.descendant(of: row(asset), matching: find.byType(Text)),
            )
            .last
            .data,
    };
    expect(contracts, hasLength(2));
  });

  testWidgets('follows a list that refreshes while it is open', (tester) async {
    await pump(tester);
    await tester.tap(group('ETH'));
    await tester.pumpAndSettle();
    expect(row(route('ETH', 'arb')), findsOneWidget);

    List<SwapAsset> without(bool Function(SwapAsset) removed) => [
      for (final asset in assets)
        if (!removed(asset)) asset,
    ];
    await pump(tester, listed: without((a) => a == route('ETH', 'arb')));
    expect(find.text('ETH networks'), findsOneWidget);
    expect(row(route('ETH', 'arb')), findsNothing);

    await pump(tester, listed: without((a) => a.symbol == 'ETH'));
    expect(find.text('Select asset'), findsOneWidget);
    expect(group('ETH'), findsNothing);
  });

  test('lists major tokens first, each from its own network', () {
    final groups = groupSwapAssets(assets);
    expect(groups.take(8).map((group) => group.symbol), [
      'USDC',
      'USDT',
      'BTC',
      'ETH',
      'SOL',
      'BNB',
      'XRP',
      'TRX',
    ]);
    List<String> networks(String symbol) => [
      for (final asset
          in groups.firstWhere((group) => group.symbol == symbol).routes)
        asset.chainLabel,
    ];
    expect(networks('XRP').first, 'XRP');
    expect(networks('STRK').first, 'Starknet');
    expect(networks('USDT').take(2), ['Ethereum', 'Tron']);
    // Without a rank, by name.
    final rest = groups.skipWhile((group) => group.symbol != 'SHIB').skip(1);
    final names = [
      for (final group in rest)
        group.symbol.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), ''),
    ];
    expect(names, [...names]..sort());
  });

  testWidgets('the current token leads and stays put once another is picked', (
    tester,
  ) async {
    Future<void> show(SwapAsset selected) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: AppTheme(
            data: AppThemeData.light,
            child: Material(
              child: SwapAssetPicker(
                assets: assets,
                selected: selected,
                recents: [route('USDT', 'tron')],
                receiving: true,
                onSelected: picked.add,
                onClose: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await show(route('LINK', 'eth'));
    final link = tester.getTopLeft(group('LINK'));
    expect(link.dy, lessThan(tester.getTopLeft(group('USDC')).dy));
    // The picker still shows for a moment while it closes.
    await show(route('USDT', 'tron'));
    expect(tester.getTopLeft(group('LINK')), link);
    expect(recent(route('USDT', 'tron')), findsOneWidget);
  });

  Offset titleAt(WidgetTester tester, String text) =>
      tester.getTopLeft(find.text(text));

  testWidgets('the networks slide in, and back from halfway without a jump', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(group('ETH'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    final early = titleAt(tester, 'ETH networks').dx;
    await tester.pump(const Duration(milliseconds: 40));
    final late = titleAt(tester, 'ETH networks').dx;
    expect(late, lessThan(early));

    // The networks are already the ones to use while they move.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(dismissed, 0);
    expect(titleAt(tester, 'ETH networks').dx, moreOrLessEquals(late));
    await tester.pumpAndSettle();
    expect(find.text('ETH networks', skipOffstage: false), findsNothing);
    expect(find.text('Select asset'), findsOneWidget);
  });

  testWidgets('Reduce Motion fades the steps in place', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await pump(tester);
    await tester.tap(group('ETH'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    final moving = titleAt(tester, 'ETH networks');
    await tester.pumpAndSettle();
    expect(titleAt(tester, 'ETH networks'), moving);
  });

  testWidgets('the list knows its length before it is scrolled', (
    tester,
  ) async {
    await pump(tester);
    double extent() => tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!
        .position
        .maxScrollExtent;
    final atTop = extent();
    for (var i = 0; i < 6; i++) {
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -900));
      await tester.pump();
      expect(extent(), moreOrLessEquals(atTop, epsilon: 0.01));
    }
  });

  testWidgets('the scrollbar shows under the pointer', (tester) async {
    await pump(tester);
    bool shown() => tester
        .widget<RawScrollbar>(
          find.byKey(const ValueKey('swap_asset_selector_scrollbar')),
        )
        .thumbVisibility!;
    expect(shown(), isFalse);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(group('ETH')));
    addTearDown(mouse.removePointer);
    await tester.pumpAndSettle();
    expect(shown(), isTrue);
  });

  testWidgets('recent pairs that load late do not move the open list', (
    tester,
  ) async {
    await pump(tester, recents: const []);
    final before = tester.getTopLeft(group('ETH'));
    await pump(tester, recents: [route('USDT', 'tron')]);
    expect(tester.getTopLeft(group('ETH')), before);
  });

  testWidgets('placeholders show at once, then the rows take their place', (
    tester,
  ) async {
    List<Rect> frames(String type) => [
      for (final element
          in find
              .byWidgetPredicate((widget) => '${widget.runtimeType}' == type)
              .evaluate())
        tester.getRect(find.byWidget(element.widget)),
    ];
    for (final recents in [
      <SwapAsset>[],
      [route('USDT', 'tron'), route('SOL', 'sol')],
    ]) {
      await tester.pumpWidget(const SizedBox());
      await pump(tester, loading: true, recents: recents, settle: false);
      expect(find.bySemanticsLabel('Loading'), findsOneWidget);
      expect(group('USDC'), findsNothing);
      final rows = frames('_PickerRowFrame');
      final tiles = frames('_RecentTileFrame');
      expect(tiles, hasLength(recents.length));

      await pump(tester, recents: recents);
      expect(find.bySemanticsLabel('Loading'), findsNothing);
      expect(frames('_RecentTileFrame'), tiles);
      expect(frames('_PickerRowFrame').take(5), rows.take(5));
    }
  });

  test('the logos loaded ahead are bundled', () {
    for (final path in swapMajorLogoAssets) {
      expect(File(path).existsSync(), isTrue, reason: path);
    }
  });

  testWidgets('USDC on Hyperliquid and on HyperEVM have their own names', (
    tester,
  ) async {
    final exchange = assets.firstWhere(
      (asset) => asset.assetId!.startsWith('1cs_v1:hypercore:hip1:0x6d1e'),
    );
    final evm = assets.firstWhere(
      (asset) => asset.assetId!.startsWith('1cs_v1:hypercore:erc20:0xb883'),
    );
    expect((exchange.symbol, exchange.chainLabel), ('USDC', 'Hyperliquid'));
    expect((evm.symbol, evm.chainLabel), ('USDC', 'HyperEVM'));
    for (final asset in [exchange, evm]) {
      // The provider's id for the network is what requests go out with.
      expect(asset.preferredBlockchain, 'hypercore');
      // A swap saved under the earlier name.
      final saved = SwapAsset.fromPersistedJson({
        ...asset.toPersistedJson(),
        'chainLabel': 'HyperCore',
      });
      expect(saved!.chainLabel, asset.chainLabel);
    }

    await pump(tester);
    await tester.tap(group('USDC'));
    await tester.pumpAndSettle();
    await tester.enterText(field, 'hyperliquid');
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(row(exchange)).dy,
      lessThan(tester.getTopLeft(row(evm)).dy),
    );
    for (final asset in [exchange, evm]) {
      // The name is enough; no contract is needed to tell them apart.
      expect(
        tester
            .widgetList<Text>(
              find.descendant(of: row(asset), matching: find.byType(Text)),
            )
            .map((text) => text.data),
        [asset.chainLabel],
      );
    }
    await tester.enterText(field, 'hypercore');
    await tester.pumpAndSettle();
    expect(row(exchange), findsOneWidget);
    expect(row(evm), findsNothing);
  });

  testWidgets('both steps find a network by its ticker', (tester) async {
    final groups = groupSwapAssets(assets);
    await pump(tester);
    await tester.tap(group('USDC'));
    await tester.pumpAndSettle();
    for (final (query, chain) in [
      ('bsc', 'bsc'),
      ('bs', 'bsc'),
      ('avax', 'avax'),
      ('xlayer', 'xlayer'),
    ]) {
      final found = searchSwapAssetGroups(
        groups,
        'usdc $query',
      ).firstWhere((group) => group.symbol == 'USDC');
      expect(found.routes, [route('USDC', chain)], reason: query);

      await tester.enterText(field, query);
      await tester.pumpAndSettle();
      expect(row(route('USDC', chain)), findsOneWidget, reason: query);
      expect(row(route('USDC', 'eth')), findsNothing, reason: query);
    }
  });
}

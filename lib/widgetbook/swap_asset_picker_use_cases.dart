import 'package:flutter/material.dart' show Material, MaterialType;
import 'package:flutter/widgets.dart';

import '../src/core/layout/app_form_factor.dart';
import '../src/core/layout/mobile/app_mobile_sheet.dart';
import '../src/core/theme/app_theme.dart';
import '../src/features/swap/domain/swap_asset.dart';
import '../src/features/swap/widgets/swap_asset_picker.dart';
import 'fixtures/swap_catalog_fixture.dart';
import 'swap_use_cases.dart';

Widget buildSwapAssetModalUseCase(BuildContext context) =>
    const SwapAssetPickerPreview();

Widget buildSwapAssetModalNetworksUseCase(BuildContext context) =>
    const SwapAssetPickerPreview(symbol: 'USDC');

Widget buildSwapAssetModalLoadingUseCase(BuildContext context) =>
    const SwapAssetPickerPreview(loading: true);

Widget buildSwapAssetModalEmptyUseCase(BuildContext context) =>
    const SwapAssetPickerPreview(query: 'Value');

/// The asset picker over the Swap page, on either form factor, with the real
/// catalog.
class SwapAssetPickerPreview extends StatelessWidget {
  const SwapAssetPickerPreview({
    this.query = '',
    this.symbol,
    this.recents = true,
    this.receiving = true,
    this.loading = false,
    super.key,
  });

  final String query;
  final String? symbol;
  final bool recents;
  final bool receiving;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final assets = swapCatalogFixture();
    SwapAsset route(String symbol, String chain) => assets.firstWhere(
      (asset) => asset.symbol == symbol && asset.chainTicker == chain,
    );
    final picker = Material(
      type: MaterialType.transparency,
      child: SwapAssetPicker(
        assets: assets,
        selected: route('USDC', 'base'),
        receiving: receiving,
        loading: loading,
        recents: recents
            ? [
                route('USDC', 'base'),
                route('USDT', 'tron'),
                route('BTC', 'btc'),
                route('SOL', 'sol'),
              ]
            : const [],
        initialQuery: query,
        initialSymbol: symbol,
        onSelected: (_) {},
        onClose: () {},
      ),
    );
    if (kAppFormFactor != AppFormFactor.mobile) {
      return buildSwapPageModalFrame(picker);
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        buildMobileSwapPriceUnavailableUseCase(context),
        ColoredBox(color: context.colors.background.neutralScrim),
        Align(
          alignment: Alignment.bottomCenter,
          child: MobileModalCard(child: picker),
        ),
      ],
    );
  }
}

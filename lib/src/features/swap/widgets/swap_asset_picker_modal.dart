import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/swap_asset.dart';
import '../domain/swap_direction.dart';
import '../models/swap_recent_assets.dart';
import '../providers/swap_state_provider.dart';
import 'swap_asset_picker.dart';

/// [SwapAssetPicker] on the current Swap or Pay composer, with the pairs the
/// active account used before.
class SwapAssetPickerModal extends ConsumerWidget {
  const SwapAssetPickerModal({
    required this.onSelected,
    required this.onClose,
    this.payMode = false,
    super.key,
  });

  final ValueChanged<SwapAsset> onSelected;
  final VoidCallback onClose;

  /// Pay always sends the asset to the recipient.
  final bool payMode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (assets, loading, selected, direction, intents) = ref.watch(
      swapStateProvider.select(
        (state) => (
          state.supportedExternalAssets,
          state.supportedAssetsPending,
          state.externalAsset,
          state.direction,
          state.intents,
        ),
      ),
    );
    return SwapAssetPicker(
      assets: assets,
      loading: loading,
      selected: selected,
      receiving: payMode || direction == SwapDirection.zecToExternal,
      recents: recentSwapAssets(
        intents: intents,
        // Until the list is here, the saved assets say how many to expect.
        assets: loading
            ? [for (final intent in intents) ?intent.externalAsset]
            : assets,
      ),
      onSelected: onSelected,
      onClose: onClose,
    );
  }
}

/// Loads the picker's logos while a composer is on screen. They come from files
/// and would otherwise fill in after the picker has opened. Draws nothing.
class SwapAssetPickerPreloader extends ConsumerWidget {
  const SwapAssetPickerPreloader({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (assets, intents) = ref.watch(
      swapStateProvider.select(
        (state) => (state.supportedExternalAssets, state.intents),
      ),
    );
    final recents = recentSwapAssets(intents: intents, assets: assets);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!context.mounted) return;
      precacheSwapAssetPicker(context, assets: assets, recents: recents);
    });
    return const SizedBox.shrink();
  }
}

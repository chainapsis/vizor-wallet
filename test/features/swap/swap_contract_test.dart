import 'package:flutter_test/flutter_test.dart';
import '../../support/test_l10n.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';
import 'support/test_swap_rates.dart';

void main() {
  const validEvmRecipient = '0x52908400098527886E0F7030069857D2E4169EE7';

  test(
    'recognizes deprecated markers without changing saved asset identity',
    () {
      for (final symbol in ['FUTURE(DEPRECATED)', 'OTHER_(deprecated)']) {
        final asset = SwapAsset.live(
          assetId: 'legacy-$symbol',
          symbol: symbol,
          blockchain: 'eth',
          decimals: 6,
        );
        final restored = SwapAsset.fromPersistedJson(asset.toPersistedJson())!;

        expect(asset.isDeprecated, isTrue);
        expect(restored.isDeprecated, isTrue);
        expect(restored.assetId, asset.assetId);
        expect(restored.symbol, asset.symbol);
      }
      expect(SwapAsset.usdc.isDeprecated, isFalse);
    },
  );

  test('defaults Swap and Pay composers to 2% slippage', () {
    const swapState = SwapState(
      direction: SwapDirection.zecToExternal,
      amountText: '',
      receiveAmountText: '',
      destinationText: '',
      externalAsset: SwapAsset.usdc,
      reviewVisible: false,
      intents: [],
    );
    const payState = SwapState(
      direction: SwapDirection.zecToExternal,
      amountText: '',
      receiveAmountText: '',
      destinationText: '',
      externalAsset: SwapAsset.usdc,
      reviewVisible: false,
      intents: [],
      payMode: true,
    );

    expect(defaultSwapSlippageBps, 200);
    expect(swapState.slippageBps, 200);
    expect(payState.slippageBps, 200);
  });

  test('keeps Swap and Pay quote settings independent', () {
    var sessions = const SwapQuoteSettingsSessions();

    sessions = sessions.update(payMode: false, slippageBps: 50);
    sessions = sessions.update(
      payMode: true,
      slippageBps: 125,
      confidential: true,
    );

    expect(sessions.slippageFor(payMode: false), 50);
    expect(sessions.slippageFor(payMode: true), 125);
    expect(sessions.confidentialFor(payMode: false), isFalse);
    expect(sessions.confidentialFor(payMode: true), isTrue);

    sessions = sessions.reset(payMode: true);

    expect(sessions.slippageFor(payMode: false), 50);
    expect(sessions.slippageFor(payMode: true), defaultSwapSlippageBps);
    expect(sessions.confidentialFor(payMode: true), isFalse);
  });

  test('blocks review when token amount exceeds asset decimals', () {
    const state = SwapState(
      direction: SwapDirection.zecToExternal,
      amountText: '',
      receiveAmountText: '105.1234567',
      destinationText: validEvmRecipient,
      externalAsset: SwapAsset.usdc,
      reviewVisible: false,
      intents: [],
      quoteMode: SwapQuoteMode.exactOutput,
    );

    expect(
      state.quoteAmountPrecisionError(testL10n),
      'USDC supports up to 6 decimal places.',
    );
    expect(state.canReviewQuote, isFalse);

    final valid = state.copyWith(receiveAmountText: '105.123456');

    expect(valid.quoteAmountPrecisionError(testL10n), isNull);
    expect(valid.canReviewQuote, isTrue);
  });

  test(
    'blocks review when destination address format is invalid for chain',
    () {
      const state = SwapState(
        direction: SwapDirection.zecToExternal,
        amountText: '',
        receiveAmountText: '105.123456',
        destinationText: '0xrecipient',
        externalAsset: SwapAsset.usdc,
        reviewVisible: false,
        intents: [],
        quoteMode: SwapQuoteMode.exactOutput,
      );

      expect(state.destinationAddressFormatIssue, isNotNull);
      expect(state.canReviewQuote, isFalse);

      final fixed = state.copyWith(destinationText: validEvmRecipient);

      expect(fixed.destinationAddressFormatIssue, isNull);
      expect(fixed.canReviewQuote, isTrue);
    },
  );

  test('blocks review until the selected dynamic asset is supported', () {
    final savedBaseUsdc = SwapAsset.live(
      assetId: 'saved-base-usdc',
      symbol: 'USDC',
      blockchain: 'base',
      decimals: 6,
    );
    final liveBaseUsdc = SwapAsset.live(
      assetId: 'live-base-usdc',
      symbol: 'USDC',
      blockchain: 'base',
      decimals: 6,
    );
    final state = SwapState(
      direction: SwapDirection.zecToExternal,
      amountText: '',
      receiveAmountText: '100',
      destinationText: validEvmRecipient,
      externalAsset: savedBaseUsdc,
      reviewVisible: false,
      intents: const [],
      quoteMode: SwapQuoteMode.exactOutput,
      supportedExternalAssets: const [SwapAsset.usdc],
    );

    expect(state.externalAssetIsSupported, isFalse);
    expect(
      state.externalAssetSupportError(testL10n),
      'USDC on Base is not currently supported.',
    );
    expect(state.canReviewQuote, isFalse);

    final supported = state.copyWith(supportedExternalAssets: [liveBaseUsdc]);

    expect(supported.externalAssetIsSupported, isTrue);
    expect(supported.externalAssetSupportError(testL10n), isNull);
    expect(supported.canReviewQuote, isTrue);
  });

  test('supported-asset loading error takes priority and blocks review', () {
    const error =
        'Swap is unavailable over Tor because the service blocked '
        'this connection.\nTurn off Tor in Settings to use swap.';
    const state = SwapState(
      direction: SwapDirection.zecToExternal,
      amountText: '',
      receiveAmountText: '100',
      destinationText: validEvmRecipient,
      externalAsset: SwapAsset.usdc,
      reviewVisible: false,
      intents: [],
      quoteMode: SwapQuoteMode.exactOutput,
      supportedAssetsError: SwapFailureMessage(
        SwapFailureOperation.tokenList,
        SwapFailureCategory.torBlocked,
      ),
    );

    expect(state.externalAssetIsSupported, isTrue);
    expect(state.externalAssetIsAvailable, isFalse);
    expect(state.externalAssetSupportError(testL10n), error);
    expect(state.canReviewQuote, isFalse);

    final cleared = state.copyWith(clearSupportedAssetsError: true);

    expect(cleared.externalAssetIsAvailable, isTrue);
    expect(cleared.canReviewQuote, isTrue);
  });

  test(
    'formats slippage amounts using token decimals before display floors',
    () {
      final sendZecQuote = SwapQuote.estimate(
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        externalPerZec: testSwapRate(SwapAsset.usdc),
        amount: 0.002,
        slippageBps: 50,
      );

      expect(sendZecQuote.slippageToleranceText, '0.00001 ZEC (0.5%)');

      final receiveZecQuote = SwapQuote.estimate(
        direction: SwapDirection.externalToZec,
        externalAsset: SwapAsset.usdc,
        amount: 0.1,
        externalPerZec: 50,
        slippageBps: 50,
      );

      expect(receiveZecQuote.slippageToleranceText, '0.0005 USDC (0.5%)');
    },
  );

  test('warns when flex-input live quote changes the sell amount', () {
    final state = SwapState(
      direction: SwapDirection.externalToZec,
      amountText: '1.5',
      receiveAmountText: '',
      destinationText: validEvmRecipient,
      externalAsset: SwapAsset.usdc,
      reviewVisible: true,
      intents: const [],
      quoteMode: SwapQuoteMode.flexInput,
      reviewQuote: SwapQuote.estimate(
        direction: SwapDirection.externalToZec,
        externalAsset: SwapAsset.usdc,
        externalPerZec: testSwapRate(SwapAsset.usdc),
        mode: SwapQuoteMode.flexInput,
        amount: 2,
      ),
    );

    expect(
      state.reviewAmountDifferenceWarning(testL10n),
      'Live quote uses 2.00 USDC instead of 1.50 USDC. Check the guaranteed minimum before you continue.',
    );
  });
}

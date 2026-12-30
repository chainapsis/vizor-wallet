// l10n-ignore-file: token and chain names and symbols are data
import '../../address_book/models/address_book_contact.dart';

class SwapAsset {
  const SwapAsset._({
    required this.name,
    required this.symbol,
    required this.displayName,
    required this.chainTicker,
    required this.chainLabel,
    required this.decimals,
    this.assetId,
    String? railLabel,
  }) : _railLabel = railLabel;

  factory SwapAsset.live({
    required String assetId,
    required String symbol,
    required String blockchain,
    required int decimals,
  }) {
    final chainTicker = _normalizeKey(blockchain);
    final displaySymbol = _displaySymbol(symbol, chainTicker);
    final staticAsset = _staticAssetFor(displaySymbol, chainTicker, decimals);
    if (staticAsset != null) {
      return staticAsset._withAssetId(assetId);
    }
    return SwapAsset._(
      name: _assetName(displaySymbol, chainTicker, decimals),
      symbol: displaySymbol,
      displayName: _tokenDisplayName(displaySymbol),
      chainTicker: chainTicker,
      chainLabel:
          _hyperliquidLabel(chainTicker, assetId) ??
          swapChainDisplayName(chainTicker),
      decimals: decimals,
      assetId: assetId,
    );
  }

  static const zec = SwapAsset._(
    name: 'zec',
    symbol: 'ZEC',
    displayName: 'Zcash',
    chainTicker: 'zec',
    chainLabel: 'Zcash',
    railLabel: 'Zcash wallet',
    decimals: 8,
  );
  static const usdc = SwapAsset._(
    name: 'usdc',
    symbol: 'USDC',
    displayName: 'USD Coin',
    chainTicker: 'eth',
    chainLabel: 'Ethereum',
    railLabel: 'Ethereum USDC',
    decimals: 6,
  );
  static const eth = SwapAsset._(
    name: 'eth',
    symbol: 'ETH',
    displayName: 'Ether',
    chainTicker: 'eth',
    chainLabel: 'Ethereum',
    railLabel: 'Ethereum ETH',
    decimals: 18,
  );
  static const btc = SwapAsset._(
    name: 'btc',
    symbol: 'BTC',
    displayName: 'Bitcoin',
    chainTicker: 'btc',
    chainLabel: 'Bitcoin',
    railLabel: 'Bitcoin BTC',
    decimals: 8,
  );
  static const sol = SwapAsset._(
    name: 'sol',
    symbol: 'SOL',
    displayName: 'Solana',
    chainTicker: 'sol',
    chainLabel: 'Solana',
    railLabel: 'Solana SOL',
    decimals: 9,
  );
  static const usdt = SwapAsset._(
    name: 'usdt',
    symbol: 'USDT',
    displayName: 'Tether USD',
    chainTicker: 'eth',
    chainLabel: 'Ethereum',
    railLabel: 'Ethereum USDT',
    decimals: 6,
  );
  static const dai = SwapAsset._(
    name: 'dai',
    symbol: 'DAI',
    displayName: 'Dai Stablecoin',
    chainTicker: 'eth',
    chainLabel: 'Ethereum',
    railLabel: 'Ethereum DAI',
    decimals: 18,
  );
  static const wbtc = SwapAsset._(
    name: 'wbtc',
    symbol: 'WBTC',
    displayName: 'Wrapped Bitcoin',
    chainTicker: 'eth',
    chainLabel: 'Ethereum',
    railLabel: 'Ethereum WBTC',
    decimals: 8,
  );
  static const near = SwapAsset._(
    name: 'near',
    symbol: 'NEAR',
    displayName: 'NEAR',
    chainTicker: 'near',
    chainLabel: 'NEAR',
    railLabel: 'NEAR account',
    decimals: 24,
  );
  static const doge = SwapAsset._(
    name: 'doge',
    symbol: 'DOGE',
    displayName: 'Dogecoin',
    chainTicker: 'doge',
    chainLabel: 'Dogecoin',
    railLabel: 'Dogecoin DOGE',
    decimals: 8,
  );

  static const values = <SwapAsset>[
    zec,
    usdc,
    eth,
    btc,
    sol,
    usdt,
    dai,
    wbtc,
    near,
    doge,
  ];

  final String name;
  final String symbol;
  final String displayName;
  final String chainTicker;
  final String chainLabel;
  final int decimals;
  final String? assetId;
  final String? _railLabel;

  /// Whether a search for [query], in lower case, means this asset's network:
  /// part of its name, or the start of its ticker, as `bsc` for BNB Smart
  /// Chain.
  bool chainMatches(String query) {
    // HyperEVM only borrows the exchange's ticker, but is part of Hyperliquid.
    final evm = chainLabel == _hyperEvm;
    final name = evm ? '$chainLabel Hyperliquid' : chainLabel;
    return name.toLowerCase().contains(query) ||
        (!evm && chainTicker.startsWith(query));
  }

  String get railLabel => _railLabel ?? '$chainLabel $symbol';

  String get preferredBlockchain => chainTicker;

  String get identityKey => assetId ?? name;

  String get tokenIconAsset => _tokenIconAssetPath(tokenIconKey);

  String get chainIconAsset => _chainIconAssetPath(chainIconKey);

  String get tokenIconKey => _normalizeIconKey(symbol);

  String get chainIconKey => _normalizeIconKey(chainTicker);

  bool get isNativeZec => this == zec;

  /// Deprecated provider assets remain readable in saved swaps, but cannot be
  /// selected for a new swap.
  bool get isDeprecated => symbol.toUpperCase().contains('(DEPRECATED)');

  bool hasSameMarketAs(SwapAsset other) {
    return _marketKey == other._marketKey;
  }

  bool hasSamePricingMarketAs(SwapAsset other) {
    return _pricingMarketKey == other._pricingMarketKey;
  }

  SwapAsset _withAssetId(String assetId) {
    return SwapAsset._(
      name: name,
      symbol: symbol,
      displayName: displayName,
      chainTicker: chainTicker,
      chainLabel: chainLabel,
      decimals: decimals,
      assetId: assetId,
      railLabel: _railLabel,
    );
  }

  String formatAmount(double amount) {
    return _formatAmountForDisplay(
      amount,
      rounding: _SwapAmountRounding.nearest,
    );
  }

  String formatAmountDown(double amount) {
    return _formatAmountForDisplay(amount, rounding: _SwapAmountRounding.down);
  }

  String formatAmountDownForInput(double amount) {
    return _formatAmountForDisplay(
      amount,
      rounding: _SwapAmountRounding.down,
      preserveSmallNonZero: true,
    );
  }

  String formatAmountUp(double amount) {
    return _formatAmountForDisplay(amount, rounding: _SwapAmountRounding.up);
  }

  String _formatAmountForDisplay(
    double amount, {
    required _SwapAmountRounding rounding,
    bool preserveSmallNonZero = false,
  }) {
    final digits = preserveSmallNonZero
        ? _inputFractionDigitsFor(amount)
        : _displayFractionDigits;
    final displayAmount = switch (rounding) {
      _SwapAmountRounding.nearest => amount,
      _SwapAmountRounding.down => _roundDisplayAmountDown(amount, digits),
      _SwapAmountRounding.up => _roundDisplayAmountUp(amount, digits),
    };
    return displayAmount.toStringAsFixed(digits);
  }

  int get _displayFractionDigits {
    final market = _marketSymbolKey(symbol);
    if (market == 'zec') {
      return 4;
    }
    if (market == 'btc' || decimals == 8) {
      return 8;
    }
    if (market == 'eth' || market == 'sol' || market == 'near') {
      return 4;
    }
    return 2;
  }

  int _inputFractionDigitsFor(double amount) {
    final displayDigits = _displayFractionDigits;
    final maxDigits = decimals < 8 ? decimals : 8;
    if (!amount.isFinite || amount <= 0 || displayDigits >= maxDigits) {
      return displayDigits;
    }
    var digits = displayDigits;
    while (digits < maxDigits) {
      final rounded = _roundDisplayAmountDown(amount, digits);
      final relativeLoss = rounded <= 0
          ? double.infinity
          : (amount - rounded).abs() / amount;
      if (relativeLoss <= 0.005) break;
      digits++;
    }
    return digits;
  }

  Map<String, Object?> toPersistedJson() {
    return {
      'name': name,
      'symbol': symbol,
      'displayName': displayName,
      'chainTicker': chainTicker,
      'chainLabel': chainLabel,
      'decimals': decimals,
      'assetId': assetId,
      'railLabel': _railLabel,
    };
  }

  static SwapAsset? fromPersistedJson(Object? value) {
    if (value is String) {
      return byName(value);
    }
    if (value is! Map<String, dynamic>) {
      return null;
    }
    final name = value['name'];
    final symbol = value['symbol'];
    final chainTicker = value['chainTicker'];
    final decimals = value['decimals'];
    if (name is String) {
      final staticAsset = byName(name);
      if (staticAsset != null &&
          (value['assetId'] == null || value['assetId'] is String)) {
        final assetId = value['assetId'] as String?;
        return assetId == null
            ? staticAsset
            : staticAsset._withAssetId(assetId);
      }
    }
    if (symbol is! String || chainTicker is! String || decimals is! int) {
      return null;
    }
    return SwapAsset._(
      name: name is String ? name : _assetName(symbol, chainTicker, decimals),
      symbol: symbol,
      displayName: value['displayName'] is String
          ? value['displayName'] as String
          : _tokenDisplayName(symbol),
      chainTicker: _normalizeKey(chainTicker),
      chainLabel:
          _hyperliquidLabel(chainTicker, value['assetId']) ??
          (value['chainLabel'] is String
              ? value['chainLabel'] as String
              : swapChainDisplayName(chainTicker)),
      decimals: decimals,
      assetId: value['assetId'] is String ? value['assetId'] as String : null,
      railLabel: value['railLabel'] is String
          ? value['railLabel'] as String
          : null,
    );
  }

  static SwapAsset? byName(String name) {
    for (final value in values) {
      if (value.name == name) return value;
    }
    return null;
  }

  @override
  bool operator ==(Object other) {
    return other is SwapAsset && identityKey == other.identityKey;
  }

  @override
  int get hashCode => identityKey.hashCode;

  @override
  String toString() => 'SwapAsset($symbol on $chainTicker)';

  String get _marketKey =>
      '${_swapAssetSortKey(symbol)}:${chainTicker.toLowerCase()}:$decimals';

  String get _pricingMarketKey => _marketSymbolKey(symbol);
}

enum _SwapAmountRounding { nearest, down, up }

double _roundDisplayAmountDown(double amount, int fractionDigits) {
  return _roundDisplayAmount(amount, fractionDigits, roundUp: false);
}

double _roundDisplayAmountUp(double amount, int fractionDigits) {
  return _roundDisplayAmount(amount, fractionDigits, roundUp: true);
}

double _roundDisplayAmount(
  double amount,
  int fractionDigits, {
  required bool roundUp,
}) {
  if (!amount.isFinite || amount <= 0) return 0;
  var factor = 1.0;
  for (var i = 0; i < fractionDigits; i++) {
    factor *= 10;
  }
  final scaled = amount * factor;
  final epsilon = scaled.abs() * 1e-12 + 1e-9;
  final rounded = roundUp
      ? (scaled - epsilon).ceilToDouble()
      : (scaled + epsilon).floorToDouble();
  return rounded / factor;
}

const swapExternalAssets = <SwapAsset>[
  SwapAsset.usdc,
  SwapAsset.eth,
  SwapAsset.btc,
  SwapAsset.sol,
  SwapAsset.usdt,
  SwapAsset.dai,
  SwapAsset.wbtc,
  SwapAsset.near,
  SwapAsset.doge,
];

/// [assets] without duplicates, in the order the asset picker lists them: the
/// most widely held tokens first and the rest by symbol, each token starting
/// with its own network and then the most used ones.
List<SwapAsset> sortSwapAssetsForSelection(Iterable<SwapAsset> assets) {
  final indexed = <_IndexedSwapAsset>[];
  final seen = <String>{};
  var order = 0;
  for (final asset in assets) {
    if (seen.add(asset.identityKey)) {
      indexed.add(_IndexedSwapAsset(asset, order));
    }
    order++;
  }
  indexed.sort(_compareIndexedSwapAssetForSelection);
  return [for (final item in indexed) item.asset];
}

class _IndexedSwapAsset {
  const _IndexedSwapAsset(this.asset, this.order);

  final SwapAsset asset;
  final int order;
}

int _compareIndexedSwapAssetForSelection(
  _IndexedSwapAsset left,
  _IndexedSwapAsset right,
) {
  final leftAsset = left.asset;
  final rightAsset = right.asset;
  final symbolRank = _compareInt(
    _swapAssetSymbolPriority(leftAsset.symbol),
    _swapAssetSymbolPriority(rightAsset.symbol),
  );
  if (symbolRank != 0) return symbolRank;

  final symbol = _swapAssetSortKey(
    leftAsset.symbol,
  ).compareTo(_swapAssetSortKey(rightAsset.symbol));
  if (symbol != 0) return symbol;

  final homeRank = _compareInt(
    _isHomeNetwork(leftAsset) ? 0 : 1,
    _isHomeNetwork(rightAsset) ? 0 : 1,
  );
  if (homeRank != 0) return homeRank;

  final chainRank = _compareInt(
    _swapAssetChainPriority(leftAsset.chainTicker),
    _swapAssetChainPriority(rightAsset.chainTicker),
  );
  if (chainRank != 0) return chainRank;

  // The exchange before the EVM chain that shares its ticker.
  final evmRank = _compareInt(
    leftAsset.chainLabel == _hyperEvm ? 1 : 0,
    rightAsset.chainLabel == _hyperEvm ? 1 : 0,
  );
  if (evmRank != 0) return evmRank;

  final chain = leftAsset.chainLabel.compareTo(rightAsset.chainLabel);
  if (chain != 0) return chain;

  final assetId = (leftAsset.assetId ?? leftAsset.name).compareTo(
    rightAsset.assetId ?? rightAsset.name,
  );
  if (assetId != 0) return assetId;

  return _compareInt(left.order, right.order);
}

/// The logos of the tokens and networks that lead the list, known before the
/// provider's list arrives.
List<String> get swapMajorLogoAssets => [
  for (final symbol in _majorSymbols) _tokenIconAssetPath(symbol),
  for (final chain in _majorChains)
    _chainIconAssetPath(_normalizeIconKey(chain)),
];

/// Whether [asset] is on the network it comes from, as BTC is on Bitcoin.
bool _isHomeNetwork(SwapAsset asset) {
  final symbol = _swapAssetSortKey(asset.symbol);
  return _swapAssetSortKey(asset.chainTicker) ==
      switch (symbol) {
        'bnb' => 'bsc',
        'strk' => 'starknet',
        'trx' => 'tron',
        _ => symbol,
      };
}

/// Tokens listed ahead of the rest, in this order.
const _majorSymbols = <String>[
  'usdc',
  'usdt',
  'btc',
  'eth',
  'sol',
  'bnb',
  'xrp',
  'trx',
  'doge',
  'near',
  'ada',
  'sui',
  'avax',
  'link',
  'ltc',
  'bch',
  'xlm',
  'gram',
  'dai',
  'usd1',
  'usde',
  'usdt0',
  'wbtc',
  'cbbtc',
  'weth',
  'wsteth',
  'aave',
  'uni',
  'pol',
  'arb',
  'op',
  'apt',
  'strk',
  'dash',
  'zec',
  'pepe',
  'shib',
];

int _swapAssetSymbolPriority(String symbol) {
  final key = _swapAssetSortKey(symbol);
  final index = _majorSymbols.indexOf(key);
  return index == -1 ? 1000 : index;
}

/// Networks listed ahead of the rest, in this order.
const _majorChains = <String>[
  'eth',
  'tron',
  'base',
  'arb',
  'sol',
  'bsc',
  'pol',
  'op',
  'avax',
  'near',
  'hypercore',
  'sui',
  'aptos',
  'ton',
  'gnosis',
  'stellar',
  'xlayer',
  'plasma',
  'monad',
  'bera',
  'scroll',
];

int _swapAssetChainPriority(String chainTicker) {
  final key = _swapAssetSortKey(chainTicker);
  final index = _majorChains.indexOf(key);
  return index == -1 ? 1000 : index;
}

String _swapAssetSortKey(String value) {
  return _normalizeIconKey(value).replaceAll(RegExp(r'[^a-z0-9]+'), '');
}

int _compareInt(int left, int right) => left.compareTo(right);

String _marketSymbolKey(String symbol) {
  final key = _swapAssetSortKey(symbol);
  return switch (key) {
    'gtusdcp' || 'mwusdc' || 'sparkusdc' || 'steakusdc' || 'susdc' => 'usdc',
    'nrusdt' || 'usdt0' => 'usdt',
    'btcomni' || 'wbtc' || 'xbtc' || 'cbbtc' || 'hemibtc' => 'btc',
    'weth' => 'eth',
    _ => key,
  };
}

SwapAsset? _staticAssetFor(String symbol, String chainTicker, int decimals) {
  for (final asset in SwapAsset.values) {
    if (asset.symbol.toLowerCase() == symbol.toLowerCase() &&
        asset.chainTicker.toLowerCase() == chainTicker.toLowerCase() &&
        asset.decimals == decimals) {
      return asset;
    }
  }
  return null;
}

String _assetName(String symbol, String chainTicker, int decimals) {
  return '${_normalizeIconKey(symbol)}_${_normalizeKey(chainTicker)}_$decimals';
}

String _displaySymbol(String symbol, String chainTicker) {
  final normalized = symbol.trim();
  if (chainTicker == 'near' && normalized.toLowerCase() == 'wnear') {
    return 'NEAR';
  }
  return normalized.toUpperCase();
}

String _normalizeKey(String value) => value.trim().toLowerCase();

String _normalizeIconKey(String value) {
  return value.trim().replaceFirst(RegExp(r'^\$'), '').toLowerCase();
}

String _tokenIconAssetPath(String iconKey) {
  // Saved swaps still show a deprecated asset, which the provider lists as
  // `USDC(DEPRECATED)` or `XPL_(DEPRECATED)`.
  final activeKey = iconKey.replaceFirst(RegExp(r'_?\(deprecated\)$'), '');
  final assetKey = switch (activeKey) {
    'btc(omni)' => 'btc',
    'gtusdcp' || 'lausdc' || 'mwusdc' || 'sparkusdc' || 'steakusdc' => 'usdc',
    'gram' => 'ton',
    'hemibtc' => 'btc',
    'kv-gtsolb' => 'sol',
    'near-ausdt0' || 'nrusdt' || 'usdt0' => 'usdt',
    'stnear' => 'near',
    'tauwethbase' => 'weth',
    _ => activeKey,
  };
  return 'assets/swap/tokens/$assetKey.webp';
}

/// Chains with an address book network take its icon, so the two lists
/// cannot drift. The rest are chains contacts do not cover yet.
String _chainIconAssetPath(String iconKey) {
  return AddressBookNetwork.tryFromChainTicker(iconKey)?.assetPath ??
      'assets/swap/chains/$iconKey.webp';
}

String _tokenDisplayName(String symbol) {
  return switch (symbol.toLowerCase()) {
    'btc' || 'wbtc' || 'xbtc' || 'cbbtc' => 'Bitcoin',
    'eth' || 'weth' => 'Ethereum',
    'usdc' || 'susdc' => 'USD Coin',
    'usdt' => 'Tether USD',
    'dai' => 'Dai Stablecoin',
    'near' || 'wnear' => 'NEAR',
    'sol' => 'Solana',
    'zec' => 'Zcash',
    'doge' => 'Dogecoin',
    _ => symbol,
  };
}

const _hyperEvm = 'HyperEVM';

/// Hyperliquid keeps two ledgers: the exchange's own (HyperCore, shown under
/// the name people know, Hyperliquid) and an EVM chain (HyperEVM). The provider
/// lists assets of both under `hypercore`, and only the id tells them apart: an
/// ERC-20 contract exists on HyperEVM alone. The ticker stays the provider's,
/// as do the 0x address rules it selects. Null for every other chain.
String? _hyperliquidLabel(String chainTicker, Object? assetId) {
  if (_normalizeKey(chainTicker) != 'hypercore') return null;
  return assetId is String && assetId.contains(':erc20:')
      ? _hyperEvm
      : swapChainDisplayName('hypercore');
}

/// Chains with an address book network take its label, as for
/// [_chainIconAssetPath].
String swapChainDisplayName(String ticker) {
  final network = AddressBookNetwork.tryFromChainTicker(ticker);
  if (network != null) return network.label;
  return ticker.isEmpty
      ? ticker
      : '${ticker[0].toUpperCase()}${ticker.substring(1)}';
}

String formatSwapProtectionPercent(double percent) {
  if (!percent.isFinite || percent <= 0) return '0.0%';
  // Round to 2 decimals first: a sub-1 value (e.g. 0.999) can round up to
  // 1.00, which must read like the >= 1 case ("1.0%") rather than collapse
  // to "1." once the trailing zeros are trimmed below.
  final rounded = (percent * 100).round() / 100;
  if (rounded >= 1) return '${rounded.toStringAsFixed(1)}%';
  var text = rounded.toStringAsFixed(2);
  while (text.endsWith('0') && text.contains('.')) {
    text = text.substring(0, text.length - 1);
  }
  if (text.endsWith('.')) text = text.substring(0, text.length - 1);
  return '$text%';
}

String formatSwapProtectionAmount(SwapAsset asset, double amount) {
  if (!amount.isFinite || amount <= 0) return asset.formatAmount(0);
  final displayFractionDigits = asset._displayFractionDigits;
  final maxFractionDigits = _swapProtectionMaxFractionDigits(asset);
  var fractionDigits = displayFractionDigits;
  while (fractionDigits < maxFractionDigits &&
      amount < _minimumVisibleDisplayAmount(fractionDigits)) {
    fractionDigits++;
  }
  final minimumVisibleAmount = _minimumVisibleDisplayAmount(fractionDigits);
  if (amount < minimumVisibleAmount) {
    return '<${minimumVisibleAmount.toStringAsFixed(fractionDigits)}';
  }
  return _trimSwapFixedAmount(amount, fractionDigits);
}

int _swapProtectionMaxFractionDigits(SwapAsset asset) {
  const maxReadableFractionDigits = 8;
  final tokenFractionDigits = asset.decimals < maxReadableFractionDigits
      ? asset.decimals
      : maxReadableFractionDigits;
  return tokenFractionDigits > asset._displayFractionDigits
      ? tokenFractionDigits
      : asset._displayFractionDigits;
}

String _trimSwapFixedAmount(double amount, int fractionDigits) {
  var text = amount.toStringAsFixed(fractionDigits);
  while (text.contains('.') && text.endsWith('0')) {
    text = text.substring(0, text.length - 1);
  }
  if (text.endsWith('.')) text = text.substring(0, text.length - 1);
  return text;
}

double _minimumVisibleDisplayAmount(int fractionDigits) {
  var value = 1.0;
  for (var i = 0; i < fractionDigits; i++) {
    value /= 10;
  }
  return value;
}

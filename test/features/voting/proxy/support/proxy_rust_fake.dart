import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PlatformInt64;
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/rust/api/proxy_delegator.dart'
    show ApiProxyAllocation;
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/rust/third_party/zcash_voting/wire.dart';

import 'proxy_registry_fakes.dart';

/// Rust as the proxy client tests see it, since Dart tests cannot load
/// zcash_voting: the registry calls and the delegator's status read in
/// miniature, recording what each was given. The registry reads the fake
/// answers of `proxy_registry_fakes.dart`: browse shows the featured rows
/// the cache holds, paste reads the cache, and the check finds every choice
/// ok.
/// The Dart plumbing around the bridge is what it tests; the rules are
/// tested in Rust. Every other Rust call fails the test.
///
/// `RustLib.initMock` runs once per isolate, so the fake stays and its
/// state changes: [useProxyRustFake] installs it for the file and resets it
/// before each test.
class ProxyRustFake implements RustLibApi {
  /// The delegates the fake registry describes, by index.
  final listings = <int, FakeListing>{};

  /// The requests of every check that ran, with their evidence.
  final checked = <({ProxyAllocationRequest request, String evidence})>[];

  /// The allocation every status read finds, or null before one.
  ApiProxyAllocation? allocation;

  /// Whether each status read was given a ballot list.
  final statusReads = <bool>[];

  /// The chain each network's documents name.
  static const chains = {'main': 'zvote-1', 'test': 'svote-1'};

  /// Forgets every call and answer.
  void reset() {
    listings.clear();
    checked.clear();
    allocation = null;
    statusReads.clear();
  }

  @override
  Future<String> crateApiProxyRegistryBuildProxyRegistryCache({
    required String network,
    required int status,
    required List<int> body,
  }) async {
    if (status != 200) throw _invalid('status $status');
    final indices = (_json(body)!['delegates'] as List).cast<int>();
    return jsonEncode({'chain': chains[network], 'entries': indices});
  }

  @override
  Future<List<ProxyDelegateListing>> crateApiProxyRegistryProxyBrowse({
    required String network,
    required String registryCache,
    required List<FeaturedDelegate> featured,
  }) async {
    final cached = _cached(network, registryCache);
    return [
      for (final row in featured)
        if (cached.contains(row.index))
          ?listings[row.index]?.toApi(featured: true),
    ];
  }

  /// Finds the first `sv1` word of [text] in the cache.
  @override
  Future<List<ProxyDelegateListing>?> crateApiProxyRegistryFindProxyDelegates({
    required String network,
    required String registryCache,
    required List<FeaturedDelegate> featured,
    required String text,
  }) async {
    final address = text
        .split(RegExp(r'\s+'))
        .where((word) => word.startsWith('sv1'))
        .firstOrNull;
    final cached = _cached(network, registryCache);
    for (final listing in listings.values) {
      if (cached.contains(listing.index) && listing.address == address) {
        return [
          listing.toApi(
            featured: featured.any((row) => row.index == listing.index),
          ),
        ];
      }
    }
    return null;
  }

  /// Each distinct chosen index's store key, in request order.
  @override
  Future<List<String>> crateApiProxyRegistryProxyRegistryProofKeys({
    required ProxyAllocationRequest request,
  }) async => [
    for (final index in {
      for (final choice in request.choices) choice.delegateIndex,
    })
      '1a01${index.toRadixString(16).padLeft(8, '0')}',
  ];

  /// An ok verdict per choice, with the listing at its index.
  @override
  Future<List<ConfirmedDelegate>> crateApiProxyRegistryCheckProxyDelegates({
    required String network,
    required List<FeaturedDelegate> featured,
    required ProxyAllocationRequest request,
    required String evidence,
    required PlatformInt64 nowSeconds,
  }) async {
    checked.add((request: request, evidence: evidence));
    return [
      for (final choice in request.choices)
        ConfirmedDelegate(
          check: DelegateCheck.ok,
          listing: listings[choice.delegateIndex]?.toApi(
            featured: featured.any((row) => row.index == choice.delegateIndex),
          ),
        ),
    ];
  }

  @override
  Future<ApiProxyAllocation?> crateApiProxyDelegatorProxyAllocationStatus({
    required String dbPath,
    required String accountUuid,
    required String roundId,
    Uint8List? ballots,
    required bool roundClosed,
    required BigInt nowSeconds,
    BigInt? voteEndTimeSeconds,
  }) async {
    statusReads.add(ballots != null);
    return allocation;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not faked');

  /// The indices [registryCache] holds, refusing another chain's cache.
  List<int> _cached(String network, String registryCache) {
    final json = jsonDecode(registryCache) as Map;
    if (json['chain'] != chains[network]) {
      throw _invalid('the stored registry cache is another chain\'s');
    }
    return (json['entries'] as List).cast<int>();
  }

  /// [bytes] as a JSON object, or null.
  static Map? _json(List<int>? bytes) {
    if (bytes == null) return null;
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      return decoded is Map ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// An invalid-input error, as zcash_voting reports one.
  static ProxyDelegationError _invalid(String message) => ProxyDelegationError(
    kind: ProxyDelegationErrorKind.other,
    detail: message,
  );
}

/// The fake every proxy test file shares.
final proxyRust = ProxyRustFake()..reset();

bool _installed = false;

/// Installs [proxyRust] as Rust for this test file and resets it before
/// each test. Call it once at the top of `main`.
void useProxyRustFake() {
  setUpAll(() {
    if (_installed) return;
    RustLib.initMock(api: proxyRust);
    _installed = true;
  });
  setUp(proxyRust.reset);
}

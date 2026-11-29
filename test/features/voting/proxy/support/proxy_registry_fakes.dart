import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:zcash_wallet/src/rust/third_party/zcash_voting/wire.dart'
    as rust_wire;
import 'package:zcash_wallet/src/services/voting/voting_participation_client.dart';

/// A fake registry answer listing [indices].
Uint8List fakeRegistryAnswer(List<int> indices) =>
    Uint8List.fromList(utf8.encode(jsonEncode({'delegates': indices})));

/// A fake wallet list of [version] naming [rows] by index, signed by the
/// pinned key unless [signed] is false.
Uint8List fakeWalletList(
  int version, {
  List<int> rows = const [],
  bool signed = true,
}) => Uint8List.fromList(
  utf8.encode(jsonEncode({'version': version, 'rows': rows, 'signed': signed})),
);

/// One registered delegate the fake registry describes.
class FakeListing {
  /// Creates the delegate.
  FakeListing(
    this.index,
    this.handle, {
    this.name,
    this.status = rust_wire.DelegateEntryStatus.active,
  });

  /// The registry index.
  final int index;

  /// The entry's handle.
  final String handle;

  /// The wallet list's name.
  final String? name;

  /// Whether the entry is active, suspended or retired.
  final rust_wire.DelegateEntryStatus status;

  /// The entry's address.
  String get address => 'sv1fake$index';

  /// Its fingerprint.
  String get fingerprint => 'fp$index-aaaa-bbbb-cccc';

  /// The listing as the bridge returns it, with the wallet list's content
  /// when [inList].
  rust_wire.ProxyDelegateListing toApi({bool inList = false}) {
    return rust_wire.ProxyDelegateListing(
      index: index,
      handle: handle,
      address: address,
      fingerprint: fingerprint,
      reviewed: inList && status == rust_wire.DelegateEntryStatus.active,
      displayName: inList ? name : null,
      status: status,
    );
  }
}

/// Stands in for zcash_voting's registry client, which Dart tests cannot
/// load. It reads the fake documents above and applies the registry's rules
/// in miniature: only a signed list of a higher version is adopted, and
/// paste reads the cache. Its check finds every choice ok. The Dart
/// plumbing around the bridge is what these fakes test; the rules
/// themselves are tested in Rust.
class FakeProxyRegistryRust {
  /// The delegates the fake registry describes, by index.
  final listings = <int, FakeListing>{};

  /// The requests of every check that ran, with their evidence.
  final checked =
      <({rust_wire.ProxyAllocationRequest request, String evidence})>[];

  /// Every regtest list key configured.
  final regtestKeys = <String>[];

  /// The chain each network's documents name.
  static const chains = {'main': 'zvote-1', 'test': 'svote-1'};

  Future<String> buildRegistryCache({
    required String network,
    required int status,
    required List<int> body,
  }) async {
    if (status != 200) throw _invalid('status $status');
    final indices = (_json(body)!['delegates'] as List).cast<int>();
    return jsonEncode({'chain': chains[network], 'entries': indices});
  }

  Future<void> configureRegtestWalletListKey({
    required String keyId,
    required String publicKey,
  }) async => regtestKeys.add('$keyId:$publicKey');

  Future<rust_wire.WalletListResolution> resolveWalletList({
    required String network,
    required List<int> document,
    Uint8List? stored,
  }) async {
    final storedVersion = _listVersion(stored);
    final json = _json(document);
    if (json == null || json['signed'] != true) {
      return rust_wire.WalletListResolution(
        update: rust_wire.WalletListUpdate.rejected,
        rejection: 'NoPinnedSignature',
        newestVersion: _big(storedVersion),
      );
    }
    final version = json['version'] as int;
    final adopted = storedVersion == null || version > storedVersion;
    return rust_wire.WalletListResolution(
      update: adopted
          ? rust_wire.WalletListUpdate.adopted
          : version == storedVersion
          ? rust_wire.WalletListUpdate.unchanged
          : rust_wire.WalletListUpdate.older,
      documentVersion: BigInt.from(version),
      newestVersion: BigInt.from(adopted ? version : storedVersion),
    );
  }

  Future<rust_wire.ProxyDelegateBrowse> browse(
    String network,
    String registryCache,
    Uint8List? list,
  ) async {
    final cached = _cached(network, registryCache);
    if (list == null) {
      return const rust_wire.ProxyDelegateBrowse(
        listed: [],
        listUnavailable: true,
      );
    }
    return rust_wire.ProxyDelegateBrowse(
      listed: [
        for (final index in _rows(list))
          if (cached.contains(index)) ?listings[index]?.toApi(inList: true),
      ],
      listVersion: _big(_listVersion(list)),
      listUnavailable: false,
    );
  }

  /// Finds the first `sv1` word of [text] in the cache.
  Future<rust_wire.DelegateLookup> lookup(
    String network,
    String registryCache,
    Uint8List? walletList,
    String text,
  ) async {
    final address = text
        .split(RegExp(r'\s+'))
        .where((word) => word.startsWith('sv1'))
        .firstOrNull;
    final cached = _cached(network, registryCache);
    for (final listing in listings.values) {
      if (cached.contains(listing.index) && listing.address == address) {
        return rust_wire.DelegateLookup(
          kind: rust_wire.DelegateLookupKind.found,
          listing: listing.toApi(
            inList: _rows(walletList).contains(listing.index),
          ),
        );
      }
    }
    return const rust_wire.DelegateLookup(
      kind: rust_wire.DelegateLookupKind.notFound,
    );
  }

  /// One state key per choice, named by its index.
  Future<List<String>> entryKeys(
    rust_wire.ProxyAllocationRequest request,
  ) async => [
    for (final choice in request.choices) 'key${choice.delegateIndex}',
  ];

  /// An ok verdict per choice, with the listing at its index.
  Future<List<rust_wire.ConfirmedDelegate>> checkDelegates({
    required String network,
    Uint8List? walletList,
    required rust_wire.ProxyAllocationRequest request,
    required String evidence,
  }) async {
    checked.add((request: request, evidence: evidence));
    final rows = _rows(walletList);
    return [
      for (final choice in request.choices)
        rust_wire.ConfirmedDelegate(
          check: rust_wire.DelegateCheck.ok,
          listing: listings[choice.delegateIndex]?.toApi(
            inList: rows.contains(choice.delegateIndex),
          ),
        ),
    ];
  }

  /// The indices [registryCache] holds, refusing another chain's cache.
  List<int> _cached(String network, String registryCache) {
    final json = jsonDecode(registryCache) as Map;
    if (json['chain'] != chains[network]) {
      throw _invalid('the stored registry cache is another chain\'s');
    }
    return (json['entries'] as List).cast<int>();
  }

  /// The rows of a stored fake list.
  static List<int> _rows(List<int>? list) =>
      ((_json(list)?['rows'] as List?) ?? const []).cast<int>();

  /// The version of a stored fake list.
  static int? _listVersion(List<int>? list) => _json(list)?['version'] as int?;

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

  /// [value] as a bridge integer.
  static BigInt? _big(int? value) => value == null ? null : BigInt.from(value);

  /// An invalid-input error, as zcash_voting reports one.
  static rust_wire.ProxyDelegationError _invalid(String message) =>
      rust_wire.ProxyDelegationError(
        kind: rust_wire.ProxyDelegationErrorKind.other,
        detail: message,
      );
}

/// The participation reader's registry evidence without a host: the keys
/// asked for, unless [rejects] fails every read.
class FakeRegistryEvidence implements VotingParticipationClient {
  /// Fails every read, as evidence that does not verify does.
  bool rejects = false;

  /// The keys of every read asked for, in order.
  final read = <List<String>>[];

  @override
  Future<String> registryEvidence(
    String network,
    List<String> keys, {
    DateTime Function() clock = DateTime.now,
  }) async {
    read.add(keys);
    if (rejects) throw StateError('the evidence does not verify');
    return jsonEncode({'queries': keys});
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

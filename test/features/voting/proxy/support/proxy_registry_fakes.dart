import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:zcash_wallet/src/rust/third_party/zcash_voting/wire.dart'
    as rust_wire;
import 'package:zcash_wallet/src/services/voting/voting_participation_client.dart';

/// A fake registry answer listing [indices].
Uint8List fakeRegistryAnswer(List<int> indices) =>
    Uint8List.fromList(utf8.encode(jsonEncode({'delegates': indices})));

/// One registered delegate the fake registry describes.
class FakeListing {
  /// Creates the delegate.
  FakeListing(
    this.index,
    this.handle, {
    this.status = rust_wire.DelegateEntryStatus.active,
  });

  /// The registry index.
  final int index;

  /// The entry's handle.
  final String handle;

  /// Whether the entry is active, suspended or retired.
  final rust_wire.DelegateEntryStatus status;

  /// The entry's address.
  String get address => 'sv1fake$index';

  /// Its fingerprint.
  String get fingerprint => 'fp$index-aaaa-bbbb-cccc';

  /// The listing as the bridge returns it.
  rust_wire.ProxyDelegateListing toApi() => rust_wire.ProxyDelegateListing(
    index: index,
    handle: handle,
    address: address,
    fingerprint: fingerprint,
    reviewed: false,
    status: status,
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

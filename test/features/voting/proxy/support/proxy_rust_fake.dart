import 'dart:typed_data';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PlatformInt64;
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/rust/third_party/zcash_voting/wire.dart';

import 'proxy_delegator_fakes.dart';
import 'proxy_registry_fakes.dart';

/// Rust as the proxy tests see it: the one [RustLibApi] a test file
/// installs, which hands each proxy call to the fake a test put in
/// [registry] or [delegator]. A call whose fake is missing, and
/// every other Rust call, fails the test.
///
/// `RustLib.initMock` runs once per isolate, so the shell stays and its
/// parts change: [useProxyRustFake] installs it for the file and empties it
/// before each test.
class ProxyRustFake implements RustLibApi {
  /// zcash_voting's registry client (`rust/src/api/proxy_registry.rs`).
  FakeProxyRegistryRust? registry;

  /// zcash_voting's delegator calls (`rust/src/api/proxy_delegator.rs`).
  FakeProxyDelegatorRust? delegator;

  /// Removes every part.
  void clear() {
    registry = null;
    delegator = null;
  }

  FakeProxyRegistryRust get _registry =>
      registry ?? (throw StateError('no fake registry is installed'));

  FakeProxyDelegatorRust get _delegator =>
      delegator ?? (throw StateError('no fake delegator is installed'));

  @override
  Future<String> crateApiProxyRegistryBuildProxyRegistryCache({
    required String network,
    required int status,
    required List<int> body,
  }) => _registry.buildRegistryCache(
    network: network,
    status: status,
    body: body,
  );

  @override
  Future<void> crateApiProxyRegistryConfigureRegtestWalletListKey({
    required String keyId,
    required String publicKey,
  }) => _registry.configureRegtestWalletListKey(
    keyId: keyId,
    publicKey: publicKey,
  );

  @override
  Future<WalletListResolution> crateApiProxyRegistryResolveProxyWalletList({
    required String network,
    required List<int> document,
    Uint8List? stored,
  }) => _registry.resolveWalletList(
    network: network,
    document: document,
    stored: stored,
  );

  @override
  Future<ProxyDelegateBrowse> crateApiProxyRegistryProxyBrowse({
    required String network,
    required String registryCache,
    Uint8List? walletList,
  }) => _registry.browse(network, registryCache, walletList);

  @override
  Future<DelegateLookup> crateApiProxyRegistryLookupProxyDelegate({
    required String network,
    required String registryCache,
    Uint8List? walletList,
    required String text,
  }) => _registry.lookup(network, registryCache, walletList, text);

  @override
  Future<List<String>> crateApiProxyRegistryProxyRegistryEntryKeys({
    required ProxyAllocationRequest request,
  }) => _registry.entryKeys(request);

  @override
  Future<List<ConfirmedDelegate>> crateApiProxyRegistryCheckProxyDelegates({
    required String network,
    Uint8List? walletList,
    required ProxyAllocationRequest request,
    required String evidence,
    required PlatformInt64 nowSeconds,
  }) => _registry.checkDelegates(
    network: network,
    walletList: walletList,
    request: request,
    evidence: evidence,
  );

  @override
  Future<ProxyAvailability>
  crateApiProxyDelegatorProxyDelegationAvailability({
    required String dbPath,
    required String accountUuid,
    required String roundId,
    required List<int> protocolCapabilities,
    required List<int> voteRound,
    List<int>? proxyDelegationParams,
    required GovNullifierProof govNullifiers,
    required BigInt nowSeconds,
    BigInt? ceremonyStartSeconds,
    BigInt? voteEndTimeSeconds,
  }) => _delegator.availability(govNullifiers);

  @override
  Future<void> crateApiProxyDelegatorCommitProxyAllocation({
    required String dbPath,
    required String accountUuid,
    required ProxyAllocationRequest request,
    required ProxyAllocationPreview confirmed,
    required List<DelegateCheck> checks,
    required BigInt nowSeconds,
    BigInt? ceremonyStartSeconds,
    BigInt? voteEndTimeSeconds,
    required List<int> roster,
    required List<int> hotkeySecret,
  }) => _delegator.commit(
    request: request,
    checks: checks,
    roster: roster,
    hotkeySecret: hotkeySecret,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} is not faked');
}

/// The shell every proxy test file shares.
final proxyRust = ProxyRustFake();

bool _installed = false;

/// Installs [proxyRust] as Rust for this test file and empties it before
/// each test. Call it once at the top of `main`; a test then sets the parts
/// it needs.
void useProxyRustFake() {
  setUpAll(() {
    if (_installed) return;
    RustLib.initMock(api: proxyRust);
    _installed = true;
  });
  setUp(proxyRust.clear);
}

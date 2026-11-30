import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PlatformInt64;
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/rust/api/proxy_delegator.dart'
    show ApiProxyAllocation;
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/rust/api/voting_session.dart'
    show ApiBallotIntent, ApiProposalRosterEntry;
import 'package:zcash_wallet/src/rust/third_party/zcash_voting/wire.dart';

import 'proxy_registry_fakes.dart';

/// Rust as the proxy client tests see it, since Dart tests cannot load
/// zcash_voting: the registry and delegator calls in miniature, recording
/// what each was given. The registry reads the fake documents of
/// `proxy_registry_fakes.dart`: only a signed list of a higher version is
/// adopted, paste reads the cache, and the check finds every choice ok.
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

  /// Availability's answer for what the gov nullifiers proof says, null
  /// when it proves nothing; throwing is allowed.
  late ProxyAvailability Function(bool? spent) availabilityFor;

  /// The proof each availability call was given.
  final availabilityCalls = <bool?>[];

  /// The committed request, with the verdicts, roster, kept answers and
  /// hotkey it came with.
  ({
    ProxyAllocationRequest request,
    List<DelegateCheck> checks,
    List<ApiProposalRosterEntry> roster,
    List<ApiBallotIntent> keptAnswers,
    List<int> hotkeySecret,
  })?
  committed;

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
    availabilityFor = (_) => const ProxyAvailability(
      kind: ProxyAvailabilityKind.available,
      usedElsewhere: false,
    );
    availabilityCalls.clear();
    committed = null;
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

  /// Whether [document] is signed and newer than [stored].
  @override
  Future<WalletListUpdate> crateApiProxyRegistryResolveProxyWalletList({
    required String network,
    required List<int> document,
    Uint8List? stored,
  }) async {
    final storedVersion = _listVersion(stored);
    final json = _json(document);
    if (json == null || json['signed'] != true) {
      return WalletListUpdate.rejected;
    }
    final version = json['version'] as int;
    if (storedVersion == null || version > storedVersion) {
      return WalletListUpdate.adopted;
    }
    return version == storedVersion
        ? WalletListUpdate.unchanged
        : WalletListUpdate.older;
  }

  @override
  Future<List<ProxyDelegateListing>?> crateApiProxyRegistryProxyBrowse({
    required String network,
    required String registryCache,
    Uint8List? walletList,
  }) async {
    final cached = _cached(network, registryCache);
    if (walletList == null) return null;
    return [
      for (final index in _rows(walletList))
        if (cached.contains(index)) ?listings[index]?.toApi(inList: true),
    ];
  }

  /// Finds the first `sv1` word of [text] in the cache.
  @override
  Future<List<ProxyDelegateListing>?> crateApiProxyRegistryFindProxyDelegates({
    required String network,
    required String registryCache,
    Uint8List? walletList,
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
          listing.toApi(inList: _rows(walletList).contains(listing.index)),
        ];
      }
    }
    return null;
  }

  /// An ok verdict per choice, with the listing at its index.
  @override
  Future<List<ConfirmedDelegate>> crateApiProxyRegistryCheckProxyDelegates({
    required String network,
    Uint8List? walletList,
    required ProxyAllocationRequest request,
    required String evidence,
    required PlatformInt64 nowSeconds,
  }) async {
    checked.add((request: request, evidence: evidence));
    final rows = _rows(walletList);
    return [
      for (final choice in request.choices)
        ConfirmedDelegate(
          check: DelegateCheck.ok,
          listing: listings[choice.delegateIndex]?.toApi(
            inList: rows.contains(choice.delegateIndex),
          ),
        ),
    ];
  }

  @override
  Future<ProxyAvailability> crateApiProxyDelegatorProxyDelegationAvailability({
    required String dbPath,
    required String accountUuid,
    required String roundId,
    required List<int> protocolCapabilities,
    required List<int> voteRound,
    List<int>? proxyDelegationParams,
    bool? govNullifierSpent,
    required BigInt nowSeconds,
    BigInt? ceremonyStartSeconds,
    BigInt? voteEndTimeSeconds,
  }) async {
    availabilityCalls.add(govNullifierSpent);
    return availabilityFor(govNullifierSpent);
  }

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
    required List<ApiProposalRosterEntry> roster,
    required List<ApiBallotIntent> keptAnswers,
    required List<int> hotkeySecret,
  }) async => committed = (
    request: request,
    checks: checks,
    roster: roster,
    keptAnswers: keptAnswers,
    hotkeySecret: hotkeySecret,
  );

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

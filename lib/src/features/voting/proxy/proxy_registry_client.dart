import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../../rust/api/proxy_delegation.dart' as rust_proofs;
import '../../../rust/api/proxy_registry.dart' as rust;
import '../../../services/voting/voting_api_client.dart';
import '../../../services/voting/voting_config_loader.dart';
import '../../../services/voting/voting_file_cache.dart';
import '../../../services/voting/voting_http.dart';
import '../../../services/voting/voting_participation_client.dart';
import 'proxy_delegation_models.dart';
import 'proxy_wallet_list_source.dart';

/// Folder of the voting cache directory that holds the proxy registry state.
const kProxyRegistryCacheFolder = 'proxy-registry';

/// Fetches a paged list from `start_after = 0`: [fetch] answers one page,
/// and [nextStartAfter] checks the pages so far, in order, and says where
/// the next one starts, null after the last. Throws once a list passes
/// [maxPages].
Future<List<T>> fetchProxyPages<T>({
  required int maxPages,
  required Future<T> Function(int startAfter) fetch,
  required Future<int?> Function(List<T> pages) nextStartAfter,
}) async {
  final pages = <T>[];
  for (int? startAfter = 0; startAfter != null;) {
    if (pages.length >= maxPages) {
      throw StateError('the list has too many pages');
    }
    pages.add(await fetch(startAfter));
    startAfter = await nextStartAfter(pages);
  }
  return pages;
}

/// The registry side of the delegator screens (contracts-v1 sections
/// 11.10, 11.11 and 12): the registry cache, Vizor's signed wallet list,
/// finding delegates and the pre-proving check.
///
/// zcash_voting makes every check behind the Rust bridge
/// (`rust/src/api/proxy_registry.rs`); this class fetches the documents and
/// proofs and keeps them per network in the voting cache directory beside
/// the wallet DB (contracts-v1 sections 11.10 and 12.3), each checked again
/// in Rust before use. Account deletion and wallet reset delete it all. The
/// registry cache and the list are refreshed when older than their max
/// ages, and a failed refresh keeps the stored copy. Calls run one at a
/// time, under the voting destructive-operation lease, so the stored state
/// moves forward in order and no write lands after deletion.
class ProxyRegistryClient {
  /// Creates the client for [network].
  ///
  /// [chainGet] answers a `GET` under the vote servers. [firstNewIndex]
  /// reads a round's `next_delegate_index_at_creation` from the vote server,
  /// which only labels listings "new this round". [beginWork] takes the
  /// voting destructive-operation lease, or returns null while deletion
  /// holds the data. [participation] proves registry entries on the vote
  /// chain RPC host its participation check reads.
  ProxyRegistryClient({
    required this.network,
    required VotingFileCache cache,
    required VotingHttpClient http,
    required VotingParticipationClient participation,
    required Future<VotingChainAnswer> Function(String path) chainGet,
    required Future<int?> Function(String roundId) firstNewIndex,
    required VoidCallback? Function() beginWork,
    List<String>? walletListUrls,
    ({String keyId, String publicKey})? regtestWalletListKey,
    DateTime Function()? clock,
    this.registryMaxAge = const Duration(minutes: 10),
    this.documentMaxAge = const Duration(hours: 1),
  }) : _cache = cache,
       _http = http,
       _participation = participation,
       _chainGet = chainGet,
       _firstNewIndex = firstNewIndex,
       _beginWork = beginWork,
       _walletListUrls = walletListUrls ?? proxyWalletListUrls(network),
       _regtestWalletListKey = network == 'regtest'
           ? (regtestWalletListKey ?? proxyRegtestWalletListKey())
           : null,
       _clock = clock ?? DateTime.now;

  /// The wallet network: `main`, `test` or `regtest`.
  final String network;

  /// How long a downloaded registry cache serves before the next read
  /// downloads it again.
  final Duration registryMaxAge;

  /// How long a fetched wallet list serves before the next read fetches it
  /// again.
  final Duration documentMaxAge;

  final VotingFileCache _cache;
  final VotingHttpClient _http;
  final VotingParticipationClient _participation;
  final Future<VotingChainAnswer> Function(String path) _chainGet;
  final Future<int?> Function(String roundId) _firstNewIndex;
  final VoidCallback? Function() _beginWork;
  final List<String> _walletListUrls;
  final ({String keyId, String publicKey})? _regtestWalletListKey;
  final DateTime Function() _clock;

  /// Most registry pages one download takes: 1,000 entries each.
  static const maxRegistryPages = 200;

  /// Largest wallet list accepted: its 1 MiB cap (contracts-v1 section
  /// 15.1). The transport stops reading past it.
  static const maxWalletListBytes = 1024 * 1024;

  /// The tail of the call queue.
  Future<void> _queue = Future.value();

  /// When each document was last refreshed this session.
  DateTime? _registryAt;
  DateTime? _walletListAt;

  /// Whether the regtest list key reached Rust.
  bool _regtestKeyConfigured = false;

  /// Each round's first new index from the vote server, kept for the
  /// session.
  final _firstNewIndexes = <String, int?>{};

  /// Browse: Vizor's list rows, in list order.
  ///
  /// Throws [ProxyDelegationError] with
  /// [ProxyDelegationErrorKind.other] while no registry cache was ever
  /// downloaded.
  Future<ProxyDelegateBrowse> browse(String roundId) =>
      _exclusive(() async => rust.proxyBrowse(view: await _view(roundId)));

  /// Exact handle search over the registry cache's live entries.
  Future<List<ProxyDelegateListing>> search(String roundId, String query) =>
      _exclusive(
        () async =>
            rust.searchProxyDelegates(view: await _view(roundId), query: query),
      );

  /// Paste or scan: the registry cache's entry [text] names.
  Future<ApiDelegateLookup> lookup(String roundId, String text) => _exclusive(
    () async =>
        rust.lookupProxyDelegate(view: await _view(roundId), text: text),
  );

  /// The pre-proving check at confirm: each chosen entry proven in one
  /// evidence answer, one result per choice in order.
  ///
  /// Throws [ProxyDelegationError] with
  /// [ProxyDelegationErrorKind.cannotVerify] when no proof host serves
  /// evidence the participation reader verifies.
  Future<List<ApiConfirmedDelegate>> check(
    String roundId,
    List<ProxyDelegateChoice> choices,
  ) => _exclusive(() async {
    final walletList = await _walletList();
    final proven = await _proveEntries(
      {for (final choice in choices) choice.delegateIndex}.toList(),
    );
    return rust.checkProxyDelegates(
      network: network,
      walletList: walletList,
      firstNewIndex: await _newFrom(roundId),
      request: ProxyAllocationRequest(roundId: roundId, choices: choices),
      proven: proven,
    );
  });

  /// Proves the registry entries of [delegateIndices] with the
  /// participation reader, in order.
  ///
  /// Throws [ProxyDelegationErrorKind.cannotVerify] when the vote chain RPC
  /// host serves no evidence the reader verifies. The requests name the
  /// chosen delegates, so the cause is never logged.
  Future<List<rust_proofs.ApiProvenRegistryEntry>> _proveEntries(
    List<int> delegateIndices,
  ) async {
    try {
      return await _participation.proveRegistryEntries(
        network,
        delegateIndices,
        clock: _clock,
      );
    } catch (_) {
      throw const ProxyDelegationError(
        kind: ProxyDelegationErrorKind.cannotVerify,
      );
    }
  }

  /// The view a delegator finds delegates with in [roundId], refreshing the
  /// registry cache and the wallet list when stale.
  Future<rust.ApiProxyRegistryView> _view(String roundId) async =>
      rust.ApiProxyRegistryView(
        network: network,
        registryCache: await _registryCache(),
        walletList: await _walletList(),
        firstNewIndex: await _newFrom(roundId),
      );

  /// The registry cache, downloaded again when older than [registryMaxAge].
  /// A failed download keeps the stored cache; without one it throws.
  Future<String> _registryCache() async {
    final stored = await _cache.read(_path('registry-cache.json'));
    if (stored != null && _fresh(_registryAt, registryMaxAge)) return stored;
    try {
      final downloaded = await _downloadRegistry();
      await _cache.write(_path('registry-cache.json'), downloaded);
      _registryAt = _clock();
      return downloaded;
    } catch (error) {
      _log('registry not downloaded', error);
      if (stored != null) return stored;
      throw const ProxyDelegationError(
        kind: ProxyDelegationErrorKind.other,
        detail: 'the delegate registry could not be downloaded',
      );
    }
  }

  /// Every registry page from the vote servers, in order, as one cache.
  Future<String> _downloadRegistry() async {
    final pages =
        await fetchProxyPages<({int startAfter, VotingChainAnswer answer})>(
          maxPages: maxRegistryPages,
          fetch: (startAfter) async => (
            startAfter: startAfter,
            answer: await _chainGet(
              rust.proxyRegistryPagePath(startAfter: startAfter),
            ),
          ),
          nextStartAfter: (pages) => rust.proxyRegistryNextStartAfter(
            startAfter: pages.last.startAfter,
            status: pages.last.answer.statusCode,
            body: pages.last.answer.body,
          ),
        );
    final cache = await rust.buildProxyRegistryCache(
      network: network,
      pages: [
        for (final page in pages)
          rust.ApiRegistryPage(
            startAfter: page.startAfter,
            body: page.answer.body,
          ),
      ],
    );
    return cache.json;
  }

  /// Vizor's newest verified wallet list, fetched again when older than
  /// [documentMaxAge] from the mirrors in order (contracts-v1 section
  /// 12.3). A list that does not verify, or the same or a lower version,
  /// leaves the stored one and the next mirror is tried; without one,
  /// browse is empty.
  Future<Uint8List?> _walletList() async {
    final stored = await _readBytes(_path('wallet-list.json'));
    if (_fresh(_walletListAt, documentMaxAge)) return stored;
    await _configureRegtestKey();
    var newest = stored;
    for (final url in _walletListUrls) {
      final uri = Uri.tryParse(url);
      if (uri == null || !_mirrorAllowed(uri)) continue;
      try {
        final body = await fetchVotingConfigBytes(
          _http,
          uri,
          timeout: const Duration(seconds: 10),
          maxBodyBytes: maxWalletListBytes,
        );
        final resolution = await rust.resolveProxyWalletList(
          network: network,
          document: body,
          stored: stored,
        );
        if (resolution.update == rust.ApiWalletListUpdate.adopted) {
          await _cache.write(_path('wallet-list.json'), base64Encode(body));
          newest = body;
          break;
        }
        if (resolution.update == rust.ApiWalletListUpdate.conflictingPayload ||
            resolution.update == rust.ApiWalletListUpdate.rejected) {
          debugPrint(
            '[zcash] Proxy registry: wallet list kept '
            '(${resolution.update.name}'
            '${resolution.detail == null ? '' : ': ${resolution.detail}'})',
          );
        }
      } catch (error) {
        _log('wallet list mirror ${uri.host} passed over', error);
      }
    }
    _walletListAt = _clock();
    return newest;
  }

  /// Whether [mirror] may serve the wallet list: HTTPS, or HTTP to a
  /// loopback host on regtest for the local harness.
  bool _mirrorAllowed(Uri mirror) {
    if (mirror.host.isEmpty || mirror.userInfo.isNotEmpty) return false;
    if (mirror.scheme == 'https') return true;
    return network == 'regtest' &&
        mirror.scheme == 'http' &&
        const {'127.0.0.1', 'localhost', '::1'}.contains(mirror.host);
  }

  /// [name]'s path in this network's registry folder.
  String _path(String name) => '$kProxyRegistryCacheFolder/$network/$name';

  /// Bytes stored as base64 at [path], or null when absent or unreadable.
  Future<Uint8List?> _readBytes(String path) async {
    final text = await _cache.read(path);
    if (text == null) return null;
    try {
      return base64Decode(text);
    } on FormatException {
      return null;
    }
  }

  /// Hands the regtest harness's list key to Rust once.
  Future<void> _configureRegtestKey() async {
    final key = _regtestWalletListKey;
    if (key == null || _regtestKeyConfigured) return;
    try {
      await rust.configureRegtestWalletListKey(
        keyId: key.keyId,
        publicKey: key.publicKey,
      );
      _regtestKeyConfigured = true;
    } catch (error) {
      _log('regtest wallet list key refused', error);
    }
  }

  /// The round's first new index from the vote server, read once per
  /// session.
  Future<int?> _newFrom(String roundId) async =>
      _firstNewIndexes.containsKey(roundId)
      ? _firstNewIndexes[roundId]
      : _firstNewIndexes[roundId] = await _firstNewIndex(roundId);

  /// Whether a refresh at [at] still serves for [maxAge].
  bool _fresh(DateTime? at, Duration maxAge) =>
      at != null && _clock().difference(at) < maxAge;

  /// Runs [call] after every call queued before it, holding the voting
  /// destructive-operation lease throughout, so no write lands after
  /// deletion. Refused while deletion holds the voting data.
  Future<T> _exclusive<T>(Future<T> Function() call) {
    final result = _queue.then((_) async {
      final release = _beginWork();
      if (release == null) {
        throw const ProxyDelegationError(
          kind: ProxyDelegationErrorKind.other,
          detail: 'voting data is being deleted',
        );
      }
      try {
        return await call();
      } finally {
        release();
      }
    });
    _queue = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  /// Logs a passed-over registry step.
  static void _log(String what, Object error) => debugPrint(
    '[zcash] Proxy registry: $what: ${describeProxyRegistryError(error)}',
  );
}

/// The round's `proxy_delegation.next_delegate_index_at_creation` from the
/// chain's round JSON, or null when the round carries none. It only marks
/// listings "new this round", so it is read unverified.
int? proxyNextDelegateIndexAtCreation(Map<String, dynamic> roundJson) {
  final state = _proxyState(roundJson);
  final index = state?['next_delegate_index_at_creation'];
  return switch (index) {
    final int value when value > 0 => value,
    final String text => int.tryParse(text),
    _ => null,
  };
}

/// The round JSON's `proxy_delegation` object, at the top level or under
/// `round`.
Map<dynamic, dynamic>? _proxyState(Map<String, dynamic> roundJson) {
  final direct = roundJson['proxy_delegation'];
  if (direct is Map) return direct;
  final round = roundJson['round'];
  if (round is Map && round['proxy_delegation'] is Map) {
    return round['proxy_delegation'] as Map;
  }
  return null;
}

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../../rust/api/proxy_registry.dart' as rust;
import '../../../rust/third_party/zcash_voting/wire.dart' show WalletListUpdate;
import '../../../services/voting/voting_api_client.dart';
import '../../../services/voting/voting_config_loader.dart';
import '../../../services/voting/voting_file_cache.dart';
import '../../../services/voting/voting_http.dart';
import '../../../services/voting/voting_participation_client.dart';
import 'proxy_delegation_models.dart';
import 'proxy_wallet_list_source.dart';

/// Folder of the voting cache directory that holds the proxy registry state.
const kProxyRegistryCacheFolder = 'proxy-registry';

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
  /// [chainGet] answers a `GET` of path segments under the vote servers'
  /// `/shielded-vote/v1`, with a query. [beginWork] takes
  /// the voting destructive-operation lease, or returns null while deletion
  /// holds the data. [participation] reads the evidence for registry
  /// entries from the vote chain RPC host its participation check reads.
  ProxyRegistryClient({
    required this.network,
    required VotingFileCache cache,
    required VotingHttpClient http,
    required VotingParticipationClient participation,
    required Future<VotingChainAnswer> Function(
      List<String> path,
      Map<String, String> query,
    )
    chainGet,
    required VoidCallback? Function() beginWork,
    List<String>? walletListUrls,
    DateTime Function()? clock,
    this.registryMaxAge = const Duration(minutes: 10),
    this.documentMaxAge = const Duration(hours: 1),
  }) : _cache = cache,
       _http = http,
       _participation = participation,
       _chainGet = chainGet,
       _beginWork = beginWork,
       _walletListUrls = walletListUrls ?? proxyWalletListUrls(network),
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
  final Future<VotingChainAnswer> Function(
    List<String> path,
    Map<String, String> query,
  )
  _chainGet;
  final VoidCallback? Function() _beginWork;
  final List<String> _walletListUrls;
  final DateTime Function() _clock;

  /// Largest wallet list accepted: its 1 MiB cap (contracts-v1 section
  /// 15.1). The transport stops reading past it.
  static const maxWalletListBytes = 1024 * 1024;

  /// The tail of the call queue.
  Future<void> _queue = Future.value();

  /// When each document was last refreshed this session.
  DateTime? _registryAt;
  DateTime? _walletListAt;

  /// Browse: Vizor's list rows, in list order, or null while no verified
  /// list is available.
  ///
  /// Throws [ProxyDelegationError] with
  /// [ProxyDelegationErrorKind.other] while no registry cache was ever
  /// downloaded.
  Future<List<ProxyDelegateListing>?> browse() => _exclusive(
    () async => rust.proxyBrowse(
      network: network,
      registryCache: await _registryCache(),
      walletList: await _walletList(),
    ),
  );

  /// The add dialog's find: the delegate of the first `sv1…` address in
  /// [text], or null when the registry has none with it; otherwise the live
  /// entries whose handle is exactly [text], with or without its `@`.
  Future<List<ProxyDelegateListing>?> find(String text) => _exclusive(
    () async => rust.findProxyDelegates(
      network: network,
      registryCache: await _registryCache(),
      walletList: await _walletList(),
      text: text,
    ),
  );

  /// The pre-proving check at confirm: each chosen entry proven in one
  /// evidence answer, one result per choice in order.
  ///
  /// Throws [ProxyDelegationError] with
  /// [ProxyDelegationErrorKind.cannotVerify] when the vote chain RPC host
  /// serves no evidence the participation reader verifies. The requests
  /// name the chosen delegates, so a failed read is never logged.
  Future<List<ConfirmedDelegate>> check(
    String roundId,
    List<ProxyDelegateChoice> choices,
  ) => _exclusive(() async {
    if (choices.isEmpty) return const [];
    final request = ProxyAllocationRequest(roundId: roundId, choices: choices);
    final walletList = await _walletList();
    final String evidence;
    try {
      evidence = await _participation.registryEvidence(
        network,
        _entryKeys(choices),
        clock: _clock,
      );
    } catch (_) {
      throw const ProxyDelegationError(
        kind: ProxyDelegationErrorKind.cannotVerify,
      );
    }
    return rust.checkProxyDelegates(
      network: network,
      walletList: walletList,
      request: request,
      evidence: evidence,
      nowSeconds: _clock().millisecondsSinceEpoch ~/ 1000,
    );
  });

  /// The `vote` store keys, lowercase hex, that prove the chosen entries,
  /// each distinct entry once in request order (contracts-v1 section 11.6):
  /// `0x1A 0x01` and the index as a big-endian u32. Rust derives them again
  /// to verify the evidence.
  static List<String> _entryKeys(List<ProxyDelegateChoice> choices) => [
    for (final index in {for (final choice in choices) choice.delegateIndex})
      '1a01${index.toRadixString(16).padLeft(8, '0')}',
  ];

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

  /// The whole registry from the vote servers, in one response, as a
  /// cache.
  Future<String> _downloadRegistry() async {
    final answer = await _chainGet(
      ['delegates'],
      {'limit': '$kProxyListLimit'},
    );
    return rust.buildProxyRegistryCache(
      network: network,
      status: answer.statusCode,
      body: answer.body,
    );
  }

  /// Vizor's newest verified wallet list, fetched again when older than
  /// [documentMaxAge] from the mirrors in order (contracts-v1 section
  /// 12.3). The first mirror whose list verifies as newer or the same ends
  /// the walk. One that fails, does not verify, or serves a lower version
  /// leaves the stored list and the next mirror is tried. Only a verified
  /// list counts as fresh, so a walk that found none runs again on the next
  /// read. Without a stored list, browse is empty.
  Future<Uint8List?> _walletList() async {
    final stored = await _readBytes(_path('wallet-list.json'));
    if (_fresh(_walletListAt, documentMaxAge)) return stored;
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
        final update = await rust.resolveProxyWalletList(
          network: network,
          document: body,
          stored: stored,
        );
        if (update == WalletListUpdate.adopted) {
          await _cache.write(_path('wallet-list.json'), base64Encode(body));
          _walletListAt = _clock();
          return body;
        }
        if (update == WalletListUpdate.unchanged) {
          _walletListAt = _clock();
          return stored;
        }
      } catch (error) {
        _log('wallet list mirror ${uri.host} passed over', error);
      }
    }
    return stored;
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

  /// Logs a passed-over registry step: a bridge error's zcash_voting
  /// description, which names no account data, or only the error's type.
  static void _log(String what, Object error) => debugPrint(
    '[zcash] Proxy registry: $what: '
    '${error is ProxyDelegationError ? describeProxyDelegationError(error) : error.runtimeType}',
  );
}

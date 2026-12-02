import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../rust/api/proxy_registry.dart' as rust;
import '../../../services/voting/voting_api_client.dart';
import '../../../services/voting/voting_file_cache.dart';
import '../../../services/voting/voting_participation_client.dart';
import 'proxy_delegation_models.dart';

/// Folder of the voting cache directory that holds the proxy registry state.
const kProxyRegistryCacheFolder = 'proxy-registry';

/// The pre-proving check's results, one per choice in order, with the
/// registry evidence they were read from.
typedef ProxyRegistryCheck = ({
  List<ConfirmedDelegate> delegates,
  String evidence,
});

/// The registry side of the delegator screens (contracts-v1 sections
/// 11.10 and 11.11): the registry cache, browsing and finding delegates,
/// and the pre-proving check.
///
/// zcash_voting makes every check behind the Rust bridge
/// (`rust/src/api/proxy_registry.rs`); this class fetches the registry and
/// the proofs, and keeps the registry cache per network in the voting cache
/// directory beside the wallet DB (contracts-v1 section 11.10), checked
/// again in Rust before use. Account deletion and wallet reset delete it.
/// The cache is downloaded again when older than its max age, and a failed
/// download keeps the stored copy. Calls run one at a time, under the voting
/// destructive-operation lease, so the stored state moves forward in order
/// and no write lands after deletion.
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
    required VotingParticipationClient participation,
    required Future<VotingChainAnswer> Function(
      List<String> path,
      Map<String, String> query,
    )
    chainGet,
    required VoidCallback? Function() beginWork,
    DateTime Function()? clock,
    this.registryMaxAge = const Duration(minutes: 10),
  }) : _cache = cache,
       _participation = participation,
       _chainGet = chainGet,
       _beginWork = beginWork,
       _clock = clock ?? DateTime.now;

  /// The wallet network: `main`, `test` or `regtest`.
  final String network;

  /// How long a downloaded registry cache serves before the next read
  /// downloads it again.
  final Duration registryMaxAge;

  final VotingFileCache _cache;
  final VotingParticipationClient _participation;
  final Future<VotingChainAnswer> Function(
    List<String> path,
    Map<String, String> query,
  )
  _chainGet;
  final VoidCallback? Function() _beginWork;
  final DateTime Function() _clock;

  /// The tail of the call queue.
  Future<void> _queue = Future.value();

  /// When the registry cache was last downloaded this session.
  DateTime? _registryAt;

  /// Browse: every active registry entry, in handle order.
  ///
  /// Throws [ProxyDelegationError] with
  /// [ProxyDelegationErrorKind.other] while no registry cache was ever
  /// downloaded.
  Future<List<ProxyDelegateListing>> browse() => _exclusive(
    () async => rust.proxyBrowse(
      network: network,
      registryCache: await _registryCache(),
    ),
  );

  /// The add dialog's find: the delegate of the first `sv1…` address in
  /// [text], or null when the registry has none with it; otherwise the live
  /// entries whose handle is exactly [text], with or without its `@`.
  Future<List<ProxyDelegateListing>?> find(String text) => _exclusive(
    () async => rust.findProxyDelegates(
      network: network,
      registryCache: await _registryCache(),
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
  ) async => choices.isEmpty
      ? const []
      : (await checkWithEvidence(roundId, choices)).delegates;

  /// [check], with the evidence its results were read from, which a commit
  /// verifies again (see `ProxyDelegatorClient.commit`). Throws as [check]
  /// does.
  Future<ProxyRegistryCheck> checkWithEvidence(
    String roundId,
    List<ProxyDelegateChoice> choices,
  ) => _exclusive(() async {
    final request = ProxyAllocationRequest(roundId: roundId, choices: choices);
    final keys = await rust.proxyRegistryProofKeys(request: request);
    final String evidence;
    try {
      evidence = await _participation.registryEvidence(
        network,
        keys,
        clock: _clock,
      );
    } catch (_) {
      throw const ProxyDelegationError(
        kind: ProxyDelegationErrorKind.cannotVerify,
      );
    }
    return (
      delegates: await rust.checkProxyDelegates(
        network: network,
        request: request,
        evidence: evidence,
        nowSeconds: _clock().millisecondsSinceEpoch ~/ 1000,
      ),
      evidence: evidence,
    );
  });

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

  /// [name]'s path in this network's registry folder.
  String _path(String name) => '$kProxyRegistryCacheFolder/$network/$name';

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

import 'dart:async';
import 'dart:io';

import 'package:fixnum/fixnum.dart';
import 'package:grpc/grpc.dart' as grpc;
import 'package:zcash_wallet/src/generated/compact_formats.pb.dart' as compact;
import 'package:zcash_wallet/src/generated/service.pb.dart' as service;
import 'package:zcash_wallet/src/generated/service.pbgrpc.dart' as service_grpc;

enum _ProxyMode { healthy, slowHeight, down }

class RegtestLightwalletdProxy
    extends service_grpc.CompactTxStreamerServiceBase {
  /// Default upstream lightwalletd port. The prebuilt E2E suite runner points
  /// this at the active lane proxy so proxy-based tests work against dynamic
  /// Zakura and Zebra containers.
  static int defaultTargetPort = 9067;

  RegtestLightwalletdProxy({
    this.listenPort = 19068,
    int? targetPort,
    this.normalizeRegtestChainName = false,
    void Function(String message)? log,
  }) : targetPort = targetPort ?? defaultTargetPort,
       _log = log ?? ((_) {}),
       _channel = grpc.ClientChannel(
         '127.0.0.1',
         port: targetPort ?? defaultTargetPort,
         options: const grpc.ChannelOptions(
           credentials: grpc.ChannelCredentials.insecure(),
         ),
       ) {
    _client = service_grpc.CompactTxStreamerClient(_channel);
  }

  final int listenPort;
  final int targetPort;
  final bool normalizeRegtestChainName;
  final void Function(String message) _log;
  final grpc.ClientChannel _channel;
  late final service_grpc.CompactTxStreamerClient _client;
  grpc.Server? _server;
  _ProxyMode _mode = _ProxyMode.healthy;
  int? _slowHeight;
  int _sendTransactionFailuresRemaining = 0;
  int _failedSendTransactionCount = 0;
  int sendTransactionCount = 0;
  int droppedAcceptedResponseCount = 0;
  bool _dropNextAcceptedSendResponse = false;
  bool _stallNextAddressUtxosAfterHeaders = false;
  Completer<void>? _addressUtxosStallRelease;
  int _addressUtxosStreamCallCount = 0;
  bool _serveEmptyGenesisTreeState = false;

  String get url => 'http://127.0.0.1:$listenPort';
  int get failedSendTransactionCount => _failedSendTransactionCount;
  int get addressUtxosStreamCallCount => _addressUtxosStreamCallCount;

  Future<void> start() async {
    _server = grpc.Server.create(services: [this]);
    await _server!.serve(
      address: InternetAddress.loopbackIPv4,
      port: listenPort,
    );
    _log('primary proxy listening on $url');
  }

  Future<void> stop() async {
    releaseStalledAddressUtxosStream();
    await _server?.shutdown();
    await _channel.shutdown();
  }

  void setHealthy() {
    _mode = _ProxyMode.healthy;
    _slowHeight = null;
    _log('primary proxy mode=healthy');
  }

  void setSlowHeight(int height) {
    _mode = _ProxyMode.slowHeight;
    _slowHeight = height;
    _log('primary proxy mode=slowHeight height=$height');
  }

  void setDown() {
    _mode = _ProxyMode.down;
    _log('primary proxy mode=down');
  }

  void failNextSendTransactions(int count) {
    if (count < 0) {
      throw ArgumentError.value(count, 'count', 'must not be negative');
    }
    _sendTransactionFailuresRemaining = count;
    _log('primary proxy will fail next $count SendTransaction call(s)');
  }

  /// Forward the transaction first; only its successful response is lost.
  void dropNextAcceptedSendResponse() {
    _dropNextAcceptedSendResponse = true;
  }

  void stallNextAddressUtxosStreamAfterHeaders() {
    _stallNextAddressUtxosAfterHeaders = true;
    _addressUtxosStallRelease = Completer<void>();
    _addressUtxosStreamCallCount = 0;
    _log(
      'primary proxy will stall the first GetAddressUtxosStream call '
      'after response headers, then forward retries',
    );
  }

  void releaseStalledAddressUtxosStream() {
    _stallNextAddressUtxosAfterHeaders = false;
    final release = _addressUtxosStallRelease;
    if (release != null && !release.isCompleted) {
      release.complete();
    }
  }

  void serveEmptyGenesisTreeState() {
    _serveEmptyGenesisTreeState = true;
    _log('primary proxy will serve an empty genesis tree state');
  }

  void _throwIfDown() {
    if (_mode == _ProxyMode.down) {
      throw grpc.GrpcError.unavailable('regtest primary proxy is down');
    }
  }

  Future<service.BlockID> _withModeHeight(service.BlockID block) async {
    final slowHeight = _slowHeight;
    if (_mode != _ProxyMode.slowHeight || slowHeight == null) return block;
    if (block.height.toInt() <= slowHeight) return block;
    final compactBlock = await _client.getBlock(
      service.BlockID(height: Int64(slowHeight)),
    );
    return service.BlockID(height: Int64(slowHeight), hash: compactBlock.hash);
  }

  service.LightdInfo _withModeInfoHeight(service.LightdInfo info) {
    final slowHeight = _slowHeight;
    final needsHeightClamp =
        _mode == _ProxyMode.slowHeight && slowHeight != null;
    final needsChainFix = normalizeRegtestChainName && info.chainName == 'test';
    if (!needsHeightClamp && !needsChainFix) return info;
    final copy = info.deepCopy();
    if (needsHeightClamp) {
      final height = Int64(slowHeight);
      if (copy.blockHeight > height) copy.blockHeight = height;
      if (copy.estimatedHeight > height) copy.estimatedHeight = height;
    }
    if (needsChainFix) {
      copy.chainName = 'regtest';
    }
    return copy;
  }

  @override
  Future<service.BlockID> getLatestBlock(
    grpc.ServiceCall call,
    service.ChainSpec request,
  ) async {
    _throwIfDown();
    return _withModeHeight(await _client.getLatestBlock(request));
  }

  @override
  Future<compact.CompactBlock> getBlock(
    grpc.ServiceCall call,
    service.BlockID request,
  ) {
    _throwIfDown();
    return _client.getBlock(request);
  }

  @override
  Future<compact.CompactBlock> getBlockNullifiers(
    grpc.ServiceCall call,
    service.BlockID request,
  ) {
    _throwIfDown();
    return _client.getBlockNullifiers(request);
  }

  @override
  Stream<compact.CompactBlock> getBlockRange(
    grpc.ServiceCall call,
    service.BlockRange request,
  ) {
    _throwIfDown();
    return _client.getBlockRange(request);
  }

  @override
  Stream<compact.CompactBlock> getBlockRangeNullifiers(
    grpc.ServiceCall call,
    service.BlockRange request,
  ) {
    _throwIfDown();
    return _client.getBlockRangeNullifiers(request);
  }

  @override
  Future<service.RawTransaction> getTransaction(
    grpc.ServiceCall call,
    service.TxFilter request,
  ) {
    _throwIfDown();
    return _client.getTransaction(request);
  }

  @override
  Future<service.SendResponse> sendTransaction(
    grpc.ServiceCall call,
    service.RawTransaction request,
  ) async {
    sendTransactionCount += 1;
    _throwIfDown();
    if (_sendTransactionFailuresRemaining > 0) {
      _sendTransactionFailuresRemaining -= 1;
      _failedSendTransactionCount += 1;
      _log(
        'primary proxy forced SendTransaction failure '
        '(failed=$_failedSendTransactionCount)',
      );
      throw grpc.GrpcError.unavailable('forced SendTransaction failure');
    }
    final response = await _client.sendTransaction(request);
    if (_dropNextAcceptedSendResponse && response.errorCode == 0) {
      _dropNextAcceptedSendResponse = false;
      droppedAcceptedResponseCount += 1;
      throw grpc.GrpcError.unavailable('accepted transaction response lost');
    }
    return response;
  }

  @override
  Stream<service.RawTransaction> getTaddressTxids(
    grpc.ServiceCall call,
    service.TransparentAddressBlockFilter request,
  ) {
    _throwIfDown();
    return _client.getTaddressTxids(request);
  }

  @override
  Stream<service.RawTransaction> getTaddressTransactions(
    grpc.ServiceCall call,
    service.TransparentAddressBlockFilter request,
  ) {
    _throwIfDown();
    return _client.getTaddressTransactions(request);
  }

  @override
  Future<service.Balance> getTaddressBalance(
    grpc.ServiceCall call,
    service.AddressList request,
  ) {
    _throwIfDown();
    return _client.getTaddressBalance(request);
  }

  @override
  Future<service.Balance> getTaddressBalanceStream(
    grpc.ServiceCall call,
    Stream<service.Address> request,
  ) {
    _throwIfDown();
    return _client.getTaddressBalanceStream(request);
  }

  @override
  Stream<compact.CompactTx> getMempoolTx(
    grpc.ServiceCall call,
    service.GetMempoolTxRequest request,
  ) {
    _throwIfDown();
    return _client.getMempoolTx(request);
  }

  @override
  Stream<service.RawTransaction> getMempoolStream(
    grpc.ServiceCall call,
    service.Empty request,
  ) {
    _throwIfDown();
    return _client.getMempoolStream(request);
  }

  @override
  Future<service.TreeState> getTreeState(
    grpc.ServiceCall call,
    service.BlockID request,
  ) async {
    _throwIfDown();
    if (_serveEmptyGenesisTreeState &&
        request.height == Int64.ZERO &&
        request.hash.isEmpty) {
      return service.TreeState(
        network: 'regtest',
        height: Int64.ZERO,
        hash: List.filled(64, '0').join(),
      );
    }
    return _client.getTreeState(request);
  }

  @override
  Future<service.TreeState> getLatestTreeState(
    grpc.ServiceCall call,
    service.Empty request,
  ) {
    _throwIfDown();
    return _client.getLatestTreeState(request);
  }

  @override
  Stream<service.SubtreeRoot> getSubtreeRoots(
    grpc.ServiceCall call,
    service.GetSubtreeRootsArg request,
  ) {
    _throwIfDown();
    return _client.getSubtreeRoots(request);
  }

  @override
  Future<service.GetAddressUtxosReplyList> getAddressUtxos(
    grpc.ServiceCall call,
    service.GetAddressUtxosArg request,
  ) {
    _throwIfDown();
    return _client.getAddressUtxos(request);
  }

  @override
  Stream<service.GetAddressUtxosReply> getAddressUtxosStream(
    grpc.ServiceCall call,
    service.GetAddressUtxosArg request,
  ) async* {
    _throwIfDown();
    _addressUtxosStreamCallCount += 1;
    if (_stallNextAddressUtxosAfterHeaders) {
      _stallNextAddressUtxosAfterHeaders = false;
      call.sendHeaders();
      _log(
        'primary proxy stalled GetAddressUtxosStream after response headers',
      );
      await _addressUtxosStallRelease!.future;
      throw grpc.GrpcError.unavailable(
        'released stalled GetAddressUtxosStream',
      );
    }
    yield* _client.getAddressUtxosStream(request);
  }

  @override
  Future<service.LightdInfo> getLightdInfo(
    grpc.ServiceCall call,
    service.Empty request,
  ) async {
    _throwIfDown();
    return _withModeInfoHeight(await _client.getLightdInfo(request));
  }

  @override
  Future<service.PingResponse> ping(
    grpc.ServiceCall call,
    service.Duration request,
  ) {
    _throwIfDown();
    return _client.ping(request);
  }
}

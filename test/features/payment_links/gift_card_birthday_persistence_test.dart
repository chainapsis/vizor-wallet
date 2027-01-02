import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/features/payment_links/models/vizor_payment_link.dart';
import 'package:zcash_wallet/src/features/payment_links/providers/gift_card_tracking_provider.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_received_store.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_recovery_store.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_recovery_reconciler.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_service.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/network_privacy_provider.dart';
import 'package:zcash_wallet/src/providers/automatic_rpc_endpoint_selection.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/wallet.dart' as rust;
import 'package:zcash_wallet/src/rust/frb_generated.dart';

import 'gift_card_birthday_creation_test.dart' as fixture;
import '../../fakes/fake_sync_notifier.dart';

// Real Dart creation/verification/storage paths; mocked native calls, public
// BIP-39 vectors and memory storage only. No real card or network is used.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final api = ReviewApi();
  setUpAll(() => RustLib.initMock(api: api));
  tearDownAll(RustLib.dispose);
  setUp(() {
    api.generated = 0;
    api.gate = null;
  });

  for (final path in ['hardware draft', 'software', 'batch']) {
    for (final custom in [false, true]) {
      for (final revoke in ['lock', 'route', 'preference', 'cancel']) {
        test('$path rejects $revoke while queued (custom=$custom)', () async {
          final h = Harness(blockReads: true, custom: custom);
          await h.ready();
          final queuedLoad = h.store.load();
          await h.memory.readEntered.future;
          final result = h.create(path);
          final rejected = expectLater(result, throwsStateError);
          await h.store.saveEntered.future;
          h.revoke(revoke);
          h.memory.release.complete();
          await queuedLoad;
          await rejected;
          expect(h.memory.writes, 0);
          expect(await h.store.load(), isEmpty);
          if (custom) expect(h.probes, 0);
        });
      }
    }
  }

  test(
    'revocation during asynchronous draft read prevents the secret write',
    () async {
      final h = Harness(blockReads: true);
      await h.ready();
      final result = h.create('hardware draft');
      final rejected = expectLater(result, throwsStateError);
      await h.memory.readEntered.future; // Already inside the queued operation.
      h.revoke('lock');
      h.memory.release.complete();
      await rejected;
      expect(h.memory.writes, 0);
    },
  );

  test(
    'scan advance during actual public verification rejects before generation',
    () async {
      final h = Harness(holdProof: true);
      await h.ready();
      final result = h.create('hardware draft');
      final rejected = expectLater(result, throwsStateError);
      await h.probeEntered.future;
      h.sync.emit(SyncState(scannedHeight: 3621000));
      h.probeRelease.complete();
      await rejected;
      expect(api.generated, 0);
      expect(h.memory.writes, 0);
    },
  );

  test('scan advance during native generation prevents persistence', () async {
    final h = Harness();
    await h.ready();
    api.gate = Completer<void>();
    final result = h.create('hardware draft');
    final rejected = expectLater(result, throwsStateError);
    while (api.generated == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    h.sync.emit(SyncState(scannedHeight: 3621000));
    api.gate!.complete();
    await rejected;
    expect(h.memory.writes, 0);
  });

  for (final path in ['hardware draft', 'software', 'batch']) {
    test(
      '$path rechecks the current scan floor from the storage queue',
      () async {
        final h = Harness(blockReads: true);
        await h.ready();
        final queuedLoad = h.store.load();
        await h.memory.readEntered.future;
        final result = h.create(path);
        final rejected = expectLater(result, throwsStateError);
        await h.store.saveEntered.future;
        h.sync.emit(SyncState(scannedHeight: 3621000));
        h.memory.release.complete();
        await queuedLoad;
        await rejected;
        expect(h.memory.writes, 0);
      },
    );
  }

  test('batch rechecks the scan floor after fee estimation', () async {
    final h = Harness();
    h.sync.feeGate = Completer<void>();
    await h.ready();
    final result = h.create('batch');
    final rejected = expectLater(result, throwsStateError);
    await h.sync.feeEntered.future;
    h.sync.emit(SyncState(scannedHeight: 3621000));
    h.sync.feeGate!.complete();
    await rejected;
    expect(api.generated, 2);
    expect(h.memory.writes, 0);
  });

  for (final advance in [10, 11]) {
    test(
      'activation-clamped birthday retains actual tip at scan boundary +$advance',
      () async {
        final h = Harness(blockReads: true, tip: 3428146);
        await h.ready();
        final queuedLoad = h.store.load();
        await h.memory.readEntered.future;
        final result = h.create('hardware draft');
        final rejected = advance == 11
            ? expectLater(result, throwsStateError)
            : null;
        await h.store.saveEntered.future;
        h.sync.emit(SyncState(scannedHeight: h.tip + advance));
        h.memory.release.complete();
        await queuedLoad;
        if (rejected != null) {
          await rejected;
          expect(h.memory.writes, 0);
        } else {
          final link = await result as VizorPaymentLink;
          expect(link.birthdayHeight, 3428143);
          expect(h.memory.writes, 1);
        }
      },
    );
  }

  test(
    'Custom ignores scan-floor advances even while its draft is queued',
    () async {
      final h = Harness(blockReads: true, custom: true);
      await h.ready();
      final queuedLoad = h.store.load();
      await h.memory.readEntered.future;
      final result = h.create('hardware draft');
      await h.store.saveEntered.future;
      h.sync.emit(SyncState(scannedHeight: 3621000));
      h.memory.release.complete();
      await queuedLoad;
      final link = await result as VizorPaymentLink;
      expect(link.birthdayHeight, 908431);
      expect(h.memory.writes, 1);
      expect(h.probes, 0);
    },
  );

  test('creation guard never blocks recovery after submission', () async {
    final store = PaymentLinkRecoveryStore(BlockingMemory(false));
    var revoked = false;
    final result = await PaymentLinkFundingRecovery(store).fund<String>(
      link: testLink(0),
      sourceAccountUuid: 'source',
      claimFeeReserveZatoshi: BigInt.from(10000),
      validateCreation: () {
        if (revoked) throw StateError('creation revoked');
      },
      currentChainHeight: () async => 3620254,
      createTransaction: (markSubmissionStarted) async {
        await markSubmissionStarted();
        revoked = true; // A submitted transaction still needs durable recovery.
        return 'synthetic-txid';
      },
      fundingTxids: (value) => value,
    );
    expect(result.fundingMetadataSaved, isTrue);
    expect((await store.load()).single.state, PaymentLinkRecoveryState.funded);
  });

  for (final batch in [false, true]) {
    test('guard runs after serialization yields (batch=$batch)', () async {
      final storage = BlockingMemory(false);
      final store = PaymentLinkRecoveryStore(storage);
      final links = [for (var i = 0; i < 2; i++) testLink(i)];
      var checks = 0;
      var revoked = false;
      void validate() {
        if (revoked) throw StateError('creation revoked during encoding');
        if (++checks == 2) scheduleMicrotask(() => revoked = true);
      }

      final result = batch
          ? store.saveBatchDrafts(
              batchId: 'batch',
              links: links,
              sourceAccountUuid: 'source',
              claimFeeReserveZatoshi: BigInt.from(10000),
              validateCreation: validate,
            )
          : store.saveDraft(
              link: links.first,
              sourceAccountUuid: 'source',
              claimFeeReserveZatoshi: BigInt.from(10000),
              validateCreation: validate,
            );
      await expectLater(result, throwsStateError);
      expect(storage.writes, 0);
      expect(await store.load(), isEmpty);
    });
  }
}

VizorPaymentLink testLink(int index) => VizorPaymentLink(
  network: 'main',
  address: 'synthetic-gift-$index',
  amountZatoshi: BigInt.from(1000000),
  mnemonic: fixture.mnemonic,
  birthdayHeight: 3620244,
  label: 'Test',
  createdAt: DateTime.utc(2026, 11, 30),
);

class Harness {
  Harness({
    bool blockReads = false,
    this.custom = false,
    bool holdProof = false,
    this.tip = 3620254,
  }) {
    memory = BlockingMemory(blockReads);
    store = RecordingStore(memory);
    endpoint = ReviewEndpoint(
      custom ? fixture.customEndpoint : defaultRpcEndpointConfig('main'),
    );
    sync = ReviewSync(SyncState(scannedHeight: tip));
    final received = PaymentLinkReceivedStore(fixture.Memory());
    final reconciler = PaymentLinkRecoveryReconciler(
      store,
      loadCurrentHeight: () async => throw StateError('unexpected recovery'),
      loadScannedHeight: () async => throw StateError('unexpected recovery'),
      loadTransactionsByAccount: (_) async =>
          throw StateError('unexpected recovery'),
      loadLinkFundingHistory: (_) async =>
          throw StateError('unexpected recovery'),
    );
    service = Provider<PaymentLinkService>(
      (ref) => fixture.Service(ref, store, received, reconciler),
    );
    if (!holdProof) probeRelease.complete();
    container = ProviderContainer(
      overrides: [
        rpcEndpointProvider.overrideWith(() => endpoint),
        networkPrivacyProvider.overrideWith(() => privacy),
        appSecurityProvider.overrideWith(() => security),
        accountProvider.overrideWith(fixture.Accounts.new),
        syncProvider.overrideWith(() => sync),
        rpcEndpointFailoverLatestBlockHeightGetterProvider.overrideWithValue((
          url,
          network,
        ) async {
          expect(url, fixture.customEndpoint.normalizedLightwalletdUrl);
          return BigInt.from(908431);
        }),
        rpcEndpointSelectionCancelProvider.overrideWithValue((_) {}),
        rpcEndpointFullCandidatesProbeProvider.overrideWithValue(({
          required urls,
          required network,
          required selectionId,
          required probeTimeout,
          required totalTimeout,
          required maxConcurrency,
        }) async {
          probes++;
          if (!probeEntered.isCompleted) probeEntered.complete();
          await probeRelease.future;
          return [
            for (final url in urls)
              RpcEndpointCandidateSample(
                url: url,
                height: BigInt.from(tip),
                latency: Duration.zero,
                observedAt: DateTime.now(),
              ),
          ];
        }),
        giftCardTrackingServiceProvider.overrideWith(
          (_) => throw StateError('observer disabled'),
        ),
      ],
    );
    addTearDown(container.dispose);
  }
  final bool custom;
  final int tip;
  final security = ReviewSecurity();
  final privacy = ReviewPrivacy();
  final probeEntered = Completer<void>();
  final probeRelease = Completer<void>();
  int probes = 0;
  late final ReviewEndpoint endpoint;
  late final ReviewSync sync;
  late final BlockingMemory memory;
  late final RecordingStore store;
  late final Provider<PaymentLinkService> service;
  late final ProviderContainer container;
  Future<void> ready() async {
    await container.read(accountProvider.future);
    await container.read(syncProvider.future);
  }

  Future<Object?> create(String path) {
    final operations = container.read(service);
    return switch (path) {
      'software' => operations.createFundedLink(
        amountZatoshi: BigInt.from(1000000),
        sourceAccountUuid: 'source',
      ),
      'batch' => operations.prepareBatch(
        count: 2,
        amountZatoshi: BigInt.from(1000000),
        sourceAccountUuid: 'source',
        presentation: const PaymentLinkPresentation(),
      ),
      _ => operations.createFundingDraft(
        amountZatoshi: BigInt.from(1000000),
        sourceAccountUuid: 'source',
      ),
    };
  }

  void revoke(String reason) {
    switch (reason) {
      case 'lock':
        security.emit(
          const AppSecurityState(isPasswordConfigured: true, isUnlocked: false),
        );
      case 'route':
        privacy.emit(
          const NetworkPrivacyState(
            torEnabled: true,
            status: NetworkPrivacyConnectionStatus.connected,
          ),
        );
      case 'preference':
        endpoint.emit(
          custom ? defaultRpcEndpointConfig('main') : fixture.customEndpoint,
        );
      default:
        container
            .read(rpcEndpointFailoverProvider.notifier)
            .cancelAutomaticSelection();
    }
  }
}

class ReviewSecurity extends fixture.Security {
  void emit(AppSecurityState value) => state = value;
}

class ReviewPrivacy extends fixture.Privacy {
  void emit(NetworkPrivacyState value) => state = value;
}

class ReviewEndpoint extends fixture.Endpoint {
  ReviewEndpoint(super.config);
  void emit(RpcEndpointConfig value) => state = value;
}

class ReviewSync extends FakeSyncNotifier {
  ReviewSync(super.initial);
  Completer<void>? feeGate;
  final feeEntered = Completer<void>();
  @override
  Future<T> runWithAuthoritativeSpendable<T>({
    required String accountUuid,
    required Future<T> Function() operation,
    bool quantumSafe = false,
    bool prepareHardwareKeys = false,
  }) async {
    if (!feeEntered.isCompleted) feeEntered.complete();
    await feeGate?.future;
    return BigInt.from(10000) as T;
  }
}

class BlockingMemory extends fixture.Memory {
  BlockingMemory(this.block);
  final bool block;
  final readEntered = Completer<void>();
  final release = Completer<void>();
  int writes = 0;
  @override
  Future<String?> read() async {
    if (block) {
      if (!readEntered.isCompleted) readEntered.complete();
      await release.future;
    }
    return super.read();
  }

  @override
  Future<void> write(String next, {void Function()? validateBeforeWrite}) {
    validateBeforeWrite?.call();
    writes++;
    return super.write(next, validateBeforeWrite: validateBeforeWrite);
  }
}

class RecordingStore extends PaymentLinkRecoveryStore {
  RecordingStore(super.storage);
  final saveEntered = Completer<void>();
  @override
  Future<PaymentLinkRecoveryRecord> saveDraft({
    required VizorPaymentLink link,
    required String sourceAccountUuid,
    required BigInt claimFeeReserveZatoshi,
    DateTime? updatedAt,
    void Function()? validateCreation,
  }) {
    if (!saveEntered.isCompleted) saveEntered.complete();
    return super.saveDraft(
      link: link,
      sourceAccountUuid: sourceAccountUuid,
      claimFeeReserveZatoshi: claimFeeReserveZatoshi,
      updatedAt: updatedAt,
      validateCreation: validateCreation,
    );
  }

  @override
  Future<List<PaymentLinkRecoveryRecord>> saveBatchDrafts({
    required String batchId,
    required List<VizorPaymentLink> links,
    required String sourceAccountUuid,
    required BigInt claimFeeReserveZatoshi,
    void Function()? validateCreation,
  }) {
    if (!saveEntered.isCompleted) saveEntered.complete();
    return super.saveBatchDrafts(
      batchId: batchId,
      links: links,
      sourceAccountUuid: sourceAccountUuid,
      claimFeeReserveZatoshi: claimFeeReserveZatoshi,
      validateCreation: validateCreation,
    );
  }
}

class ReviewApi extends fixture.MockApi {
  @override
  Future<rust.GeneratedSoftwareAccount> crateApiWalletGenerateSoftwareAccount({
    required String network,
    required bool newKeys,
  }) async {
    final index = generated;
    final account = await super.crateApiWalletGenerateSoftwareAccount(
      network: network,
      newKeys: newKeys,
    );
    return rust.GeneratedSoftwareAccount(
      mnemonic: account.mnemonic,
      unifiedAddress: 'synthetic-gift-$index',
    );
  }

  @override
  Future<rust.ChainUpgradeActivationStatus>
  crateApiWalletGetChainUpgradeStatusAtHeight({
    required String network,
    required BigInt tipHeight,
  }) async => rust.ChainUpgradeActivationStatus(
    network: network,
    tipHeight: tipHeight,
    nu63ActivationHeight: BigInt.from(3428143),
    ironwoodActiveAtTip: false,
  );
}

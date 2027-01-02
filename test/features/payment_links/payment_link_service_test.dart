import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:zcash_wallet/src/core/config/swap_feature_config.dart';
import 'package:zcash_wallet/src/providers/zec_price_change_provider.dart';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/storage/wallet_paths.dart';
import 'package:zcash_wallet/src/core/zcash/network_upgrade_hold.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import 'package:zcash_wallet/src/features/payment_links/services/gift_claim_import_store.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/features/payment_links/models/vizor_payment_link.dart';
import 'package:zcash_wallet/src/features/payment_links/providers/payment_link_claim_coordinator_provider.dart';
import 'package:zcash_wallet/src/features/payment_links/providers/payment_link_claim_lifecycle_registry_provider.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_received_store.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_recovery_store.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_service.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_transaction_matching.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';

import '../../fakes/fake_sync_notifier.dart';

import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/rust/api/wallet.dart' as rust_wallet;

void main() {
  for (final exactPool in ['orchard', 'sapling', 'ironwood']) {
    test(
      'claim details persist the exact $exactPool pool instead of the legacy label',
      () {
        expect(
          paymentLinkClaimDestinationPoolFromDetails(
            claimTxids: 'a',
            destinationAddress: 'destination',
            expectedAmountZatoshi: BigInt.one,
            details: [
              rust_sync.TransactionDetail(
                transparentOmissions: const [],
                detailsComplete: true,
                provisional: false,
                txidHex: 'a',
                txKind: 'sent',
                outputs: [
                  rust_sync.TransactionDetailOutput(
                    address: 'destination',
                    amountZatoshi: BigInt.one,
                    pool: 'shielded',
                    activityPool: exactPool,
                    usesOrchardReceiver: exactPool != 'sapling',
                  ),
                ],
                transparentRecipients: const [],
              ),
            ],
          ),
          exactPool,
        );
      },
    );
  }

  test('split destination outputs in one claim leg show Mixed', () {
    expect(
      paymentLinkClaimDestinationPoolFromDetails(
        claimTxids: 'a',
        destinationAddress: 'destination',
        expectedAmountZatoshi: BigInt.from(100),
        details: [
          rust_sync.TransactionDetail(
            transparentOmissions: const [],
            detailsComplete: true,
            provisional: false,
            txidHex: 'a',
            txKind: 'sent',
            outputs: [
              for (final pool in ['orchard', 'sapling'])
                rust_sync.TransactionDetailOutput(
                  address: 'destination',
                  amountZatoshi: BigInt.from(50),
                  pool: 'shielded',
                  activityPool: pool,
                  usesOrchardReceiver: pool == 'orchard',
                ),
            ],
            transparentRecipients: const [],
          ),
        ],
      ),
      'mixed',
    );
  });

  test('a generic shielded pool cannot prove a mix with Orchard', () {
    expect(
      paymentLinkClaimDestinationPoolFromDetails(
        claimTxids: 'a,b',
        destinationAddress: 'destination',
        expectedAmountZatoshi: BigInt.from(100),
        details: [
          for (final (txid, pool) in [('a', 'orchard'), ('b', null)])
            rust_sync.TransactionDetail(
              transparentOmissions: const [],
              detailsComplete: true,
              provisional: false,
              txidHex: txid,
              txKind: 'sent',
              outputs: [
                rust_sync.TransactionDetailOutput(
                  address: 'destination',
                  amountZatoshi: BigInt.from(50),
                  pool: 'shielded',
                  activityPool: pool,
                  usesOrchardReceiver: true,
                ),
              ],
              transparentRecipients: const [],
            ),
        ],
      ),
      isNull,
    );
  });

  TestWidgetsFlutterBinding.ensureInitialized();

  test('address-free gifts reuse a retained legacy address identity', () async {
    final retained = _link();
    final addressFree = VizorPaymentLink.parse(retained.toUri().toString());
    expect(addressFree.knownAddress, isNull);
    expect(
      (await paymentLinkWithRetainedAddress(addressFree, [
        PaymentLinkReceivedRecord.fromLink(retained),
      ])).address,
      retained.address,
    );
    final unrelated = VizorPaymentLink(
      network: retained.network,
      address: 'u1unrelated',
      amountZatoshi: retained.amountZatoshi + BigInt.one,
      mnemonic:
          'legal winner thank year wave sausage worth useful legal winner thank yellow',
      birthdayHeight: retained.birthdayHeight,
      label: retained.label,
      createdAt: retained.createdAt,
    );
    expect(
      (await paymentLinkWithRetainedAddress(addressFree, [
        PaymentLinkReceivedRecord.fromLink(unrelated),
      ])).knownAddress,
      isNull,
    );
  });

  test(
    'corrected gift metadata retains the in-flight claim identity',
    () async {
      final retained = _link();
      final store = PaymentLinkReceivedStore(
        _PaymentLinkServiceReceivedStorage(),
      );
      await store.saveReady(retained);
      await store.markClaimStarted(
        address: retained.address,
        destinationAccountUuid: 'receiver-account',
      );
      final corrected = VizorPaymentLink.parse(
        VizorPaymentLink(
          network: retained.network,
          address: retained.address,
          amountZatoshi: retained.amountZatoshi + BigInt.one,
          mnemonic: retained.mnemonic,
          birthdayHeight: retained.birthdayHeight,
          label: 'Corrected label',
          createdAt: retained.createdAt,
        ).toRecoveryUri().toString(),
      );
      expect(corrected.hasSameCanonicalPayload(retained), isFalse);
      expect(
        paymentLinkClaimWalletDirectoryName(corrected),
        paymentLinkClaimWalletDirectoryName(retained),
      );

      final resolved = await paymentLinkWithRetainedAddress(
        corrected,
        await store.load(),
      );
      expect(resolved.address, retained.address);
      expect(resolved.label, corrected.label);
      expect(resolved.amountZatoshi, corrected.amountZatoshi);
      expect(resolved.presentation, corrected.presentation);
      expect((await store.find(resolved.address))?.isClaimInFlight, isTrue);
      expect(await store.load(), hasLength(1));
    },
  );

  test('retained gift addresses stay scoped to network and birthday', () async {
    final retained = _link();
    final addressFree = VizorPaymentLink.parse(
      retained.toRecoveryUri().toString(),
    );
    for (final identity in [
      (network: 'regtest', birthday: retained.birthdayHeight),
      (network: retained.network, birthday: retained.birthdayHeight + 1),
    ]) {
      final other = VizorPaymentLink(
        network: identity.network,
        address: retained.address,
        amountZatoshi: retained.amountZatoshi,
        mnemonic: retained.mnemonic,
        birthdayHeight: identity.birthday,
        label: retained.label,
        createdAt: retained.createdAt,
        presentation: retained.presentation,
      );
      expect(
        (await paymentLinkWithRetainedAddress(addressFree, [
          PaymentLinkReceivedRecord.fromLink(other),
        ])).knownAddress,
        isNull,
      );
    }
    expect(
      await paymentLinkWithRetainedAddress(retained, [
        PaymentLinkReceivedRecord.fromLink(retained),
      ]),
      same(retained),
    );
  });

  test('provisional creation time refreshes after funding mines', () {
    final unresolved = VizorPaymentLink.parse(_link().toUri().toString());
    final firstTime = DateTime.utc(2026, 9, 1);
    final provisional = resolvePaymentLinkCreatedAt(
      link: unresolved,
      transactions: [],
      now: () => firstTime,
    );
    expect(provisional.isCreatedAtProvisional, isTrue);
    final waiting = resolvePaymentLinkCreatedAt(
      link: provisional,
      transactions: [],
      now: () => firstTime.add(const Duration(days: 1)),
    );
    expect(waiting.createdAt, firstTime);
    final transactions = [
      _transaction(
        txid: 'funding',
        txKind: 'received',
        accountBalanceDelta: paymentLinkFundingAmountZatoshi(
          _link().amountZatoshi,
        ).toInt(),
        minedHeight: 100,
        blockTime: 1800000000,
      ),
    ];
    final confirmed = resolvePaymentLinkCreatedAt(
      link: waiting,
      transactions: transactions,
    );
    expect(
      confirmed.createdAt,
      DateTime.fromMillisecondsSinceEpoch(1800000000000, isUtc: true),
    );
    expect(confirmed.isCreatedAtProvisional, isFalse);
    expect(
      resolvePaymentLinkCreatedAt(
        link: _link(),
        transactions: transactions,
      ).createdAt,
      _link().createdAt,
    );
    expect(confirmed.toUri(), unresolved.toUri());
  });

  test(
    'orphan cleanup preserves other accounts and networks and retries file failures',
    () async {
      final store = PaymentLinkReceivedStore(
        _PaymentLinkServiceReceivedStorage(),
      );
      final link = _link();
      for (final entry in [
        ('deleted', 'deleted', true),
        ('existing', 'existing', true),
        ('ready-deleted', 'deleted', false),
        ('ready-existing', 'existing', false),
        ('unbound', null, false),
      ]) {
        final scoped = VizorPaymentLink(
          network: 'main',
          address: entry.$1,
          amountZatoshi: link.amountZatoshi,
          mnemonic: link.mnemonic,
          birthdayHeight: link.birthdayHeight,
          label: link.label,
          createdAt: link.createdAt,
        );
        await store.saveReady(
          scoped,
          setupAccountUuid: entry.$3 ? null : entry.$2,
        );
        if (!entry.$3) continue;
        await store.markClaimStarted(
          address: scoped.address,
          destinationAccountUuid: entry.$2!,
        );
        await store.markReceiving(
          address: scoped.address,
          destinationAccountUuid: entry.$2!,
          claimTxids: 'claim-${scoped.address}',
        );
        await store.markReceived(address: scoped.address);
      }
      final attempted = <String>[];
      final onOtherNetwork = await discardPaymentLinkClaimsForDeletedAccounts(
        records: await store.load(),
        network: 'test',
        accountUuids: {},
        store: store,
        deleteRetainedWallet: (record) async {
          attempted.add(record.address);
          return true;
        },
      );
      expect(onOtherNetwork, hasLength(5));
      expect(attempted, isEmpty);
      final eligible = await discardPaymentLinkClaimsForDeletedAccounts(
        records: await store.load(),
        network: 'main',
        accountUuids: {'existing'},
        store: store,
        deleteRetainedWallet: (record) async {
          attempted.add(record.address);
          return false;
        },
      );
      expect(eligible.map((r) => r.address), [
        'existing',
        'ready-existing',
        'unbound',
      ]);
      expect(attempted, ['deleted', 'ready-deleted']);
      expect((await store.find('deleted'))!.needsClaimRecovery, isTrue);
      expect(await store.find('ready-deleted'), isNotNull);
      await discardPaymentLinkClaimsForDeletedAccounts(
        records: await store.load(),
        network: 'main',
        accountUuids: {'existing'},
        store: store,
        deleteRetainedWallet: (record) async {
          attempted.add(record.address);
          return true;
        },
      );
      expect(attempted, [
        'deleted',
        'ready-deleted',
        'deleted',
        'ready-deleted',
      ]);
      expect((await store.load()).map((r) => r.address), [
        'existing',
        'ready-existing',
        'unbound',
      ]);
    },
  );

  test('claim detail lookup resolves display ids to local history ids', () {
    const displayTxid =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
    final storageTxid = _reverseHexBytes(displayTxid);
    expect(
      paymentLinkClaimDetailTxids(
        claimTxids: displayTxid,
        historyTxids: [storageTxid],
      ),
      [storageTxid],
    );
    expect(
      paymentLinkClaimDestinationPoolFromDetails(
        claimTxids: displayTxid,
        details: [
          rust_sync.TransactionDetail(
            transparentOmissions: const [],
            txidHex: storageTxid,
            detailsComplete: true,
            provisional: false,
            txKind: 'sent',
            sourcePool: 'shielded',
            outputs: [
              rust_sync.TransactionDetailOutput(
                usesOrchardReceiver: false,
                address: 'unrelated-output',
                amountZatoshi: BigInt.from(1),
                pool: 'shielded',
              ),
              rust_sync.TransactionDetailOutput(
                usesOrchardReceiver: false,
                address: 'destination-ua',
                amountZatoshi: BigInt.from(445000000),
                pool: 'ironwood',
              ),
            ],
            transparentRecipients: const [],
          ),
        ],
        destinationAddress: 'destination-ua',
        expectedAmountZatoshi: BigInt.from(445000000),
      ),
      'ironwood',
    );
    // A just-broadcast claim may not be visible in the retained wallet yet;
    // metadata hydration then stays optional instead of blocking the claim.
    expect(
      paymentLinkClaimDetailTxids(
        claimTxids: displayTxid,
        historyTxids: const [],
      ),
      isEmpty,
    );
    expect(
      paymentLinkClaimDestinationPoolFromDetails(
        claimTxids: displayTxid,
        details: const [],
        destinationAddress: 'destination-ua',
        expectedAmountZatoshi: BigInt.from(445000000),
      ),
      isNull,
    );
  });

  test(
    'pool enrichment requires every claim detail and destination output',
    () {
      rust_sync.TransactionDetail detail(
        String txid,
        String pool, {
        String address = 'destination',
      }) => rust_sync.TransactionDetail(
        transparentOmissions: const [],
        txidHex: txid,
        detailsComplete: true,
        provisional: false,
        txKind: 'sent',
        outputs: [
          rust_sync.TransactionDetailOutput(
            usesOrchardReceiver: false,
            address: address,
            amountZatoshi: BigInt.from(50000),
            pool: pool,
          ),
        ],
        transparentRecipients: const [],
      );
      String? pool(List<rust_sync.TransactionDetail> details) =>
          paymentLinkClaimDestinationPoolFromDetails(
            claimTxids: 'a,b',
            details: details,
            destinationAddress: 'destination',
            expectedAmountZatoshi: BigInt.from(100000),
          );
      // Both missing local history and a failed detail lookup yield a subset.
      expect(
        paymentLinkClaimDetailTxids(claimTxids: 'a,b', historyTxids: ['a']),
        ['a'],
      );
      expect(pool([detail('a', 'ironwood')]), isNull);
      expect(
        pool([detail('a', 'ironwood'), detail('unrelated', 'ironwood')]),
        isNull,
      );
      expect(pool([detail('a', 'ironwood'), detail('a', 'ironwood')]), isNull);
      expect(pool([detail('a', 'ironwood'), detail('b', 'orchard')]), 'mixed');
      expect(pool([detail('a', 'ironwood'), detail('b', '')]), isNull);
      expect(
        pool([
          detail('a', 'ironwood'),
          detail('b', 'ironwood', address: 'other'),
        ]),
        isNull,
      );
      expect(
        pool([detail('a', 'ironwood'), detail('b', 'ironwood')]),
        'ironwood',
      );
      expect(
        pool([
          detail('b', 'ironwood'),
          detail('a', 'ironwood'),
          detail('other', 'orchard'),
        ]),
        'ironwood',
      );
    },
  );

  test(
    'pool enrichment matches Orchard and Ironwood receivers, not Sapling',
    () {
      const historical = 'u1-sapling-orchard';
      const projection = 'u1-orchard-projection';
      for (final (pool, usesOrchard) in [
        ('shielded', true),
        ('ironwood', true),
        ('shielded', false),
        ('transparent', false),
      ]) {
        var comparisons = 0;
        final result = paymentLinkClaimDestinationPoolFromDetails(
          claimTxids: 'claim',
          details: [
            rust_sync.TransactionDetail(
              transparentOmissions: const [],
              txidHex: 'claim',
              detailsComplete: true,
              provisional: false,
              txKind: 'sent',
              outputs: [
                rust_sync.TransactionDetailOutput(
                  address: historical,
                  amountZatoshi: BigInt.from(50000),
                  pool: pool,
                  usesOrchardReceiver: usesOrchard,
                ),
              ],
              transparentRecipients: const [],
            ),
          ],
          destinationAddress: projection,
          expectedAmountZatoshi: BigInt.from(50000),
          sameOrchardReceiver: (first, second) {
            comparisons++;
            return first == historical && second == projection;
          },
        );
        expect(result, usesOrchard ? pool : isNull);
        expect(comparisons, usesOrchard ? 1 : 0);
      }
    },
  );

  group('claim destination hydration', () {
    final api = _ClaimDestinationRustApi();
    late _ClaimDestinationAccountNotifier accounts;
    late ProviderContainer container;
    late PaymentLinkService service;
    late _ClaimMarketDataSource marketData;
    late _ClaimPreviewMarketData previewPrice;
    late bool pricingEnabled;
    late Directory supportDirectory;
    late _PaymentLinkServiceReceivedStorage receivedStorage;
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    setUpAll(() => RustLib.initMock(api: api));
    tearDownAll(RustLib.dispose);

    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      supportDirectory = await Directory.systemTemp.createTemp(
        'vizor-claim-destination-',
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            pathChannel,
            (_) async => supportDirectory.path,
          );
      api.reset();
      accounts = _ClaimDestinationAccountNotifier();
      marketData = _ClaimMarketDataSource();
      pricingEnabled = true;
      receivedStorage = _PaymentLinkServiceReceivedStorage();
      container = ProviderContainer(
        overrides: [
          swapFeatureEnabledProvider.overrideWith((ref) => pricingEnabled),
          zecMarketDataSourceProvider.overrideWithValue(marketData),
          zecHomeMarketDataStateProvider.overrideWith(() {
            return previewPrice = _ClaimPreviewMarketData();
          }),
          accountProvider.overrideWith(() => accounts),
          syncProvider.overrideWith(
            () => FakeSyncNotifier(
              SyncState(scannedHeight: 100, chainTipHeight: 100),
            ),
          ),
          appSecurityProvider.overrideWith(_UnlockedSecurityNotifier.new),
          rpcEndpointProvider.overrideWith(_ClaimDestinationRpcNotifier.new),
          paymentLinkRecoveryStoreProvider.overrideWithValue(
            PaymentLinkRecoveryStore(_FakePaymentLinkRecoveryStorage()),
          ),
          paymentLinkReceivedStoreProvider.overrideWithValue(
            PaymentLinkReceivedStore(receivedStorage),
          ),
        ],
      );
      await container.read(accountProvider.future);
      service = container.read(paymentLinkServiceProvider);
    });

    tearDown(() async {
      container.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathChannel, null);
      await supportDirectory.delete(recursive: true);
    });

    test(
      'new card reserves follow Rust and an old quote is rejected',
      () async {
        api.feePolicyRate = 5000;
        Future<void> validate(int reserve, int fundingFee) =>
            service.validateFundingReserve(
              BigInt.from(reserve),
              fundingFeeZatoshi: BigInt.from(fundingFee),
            );
        final changed = throwsA(isA<PaymentLinkBatchQuoteChanged>());
        await validate(10000, 200000);
        api.feePolicyRate = 1000;
        await expectLater(validate(10000, 10000), changed);
        await validate(2000, 10000);
        // From new keys, funding from more than ten notes puts three on the
        // card, which cost more to claim.
        api.newKeys = true;
        await expectLater(validate(2000, 10000), changed);
        await validate(64000, 160000);
        await expectLater(validate(64000, 224000), changed);
        await validate(80000, 224000);
        await validate(80000, 120000);
        api
          ..newKeys = false
          ..feePolicyRate = 5000;
      },
    );

    test('a card funded from many new notes sets more aside', () async {
      addTearDown(() => api.newKeys = false);
      api
        ..newKeys = true
        ..fundingFee = 224000;
      final quote = await service.quoteFunding(
        amountZatoshi: BigInt.from(3000000),
        sourceAccountUuid: 'receiver',
      );
      expect(api.estimatedAmounts, [3064000, 3080000].map(BigInt.from));
      expect(quote.claimFeeReserveZatoshi, BigInt.from(80000));
      expect(quote.fundingFeeZatoshi, BigInt.from(224000));
    });

    test('a second quote that became a key switch is kept', () async {
      addTearDown(() => api.newKeys = false);
      api
        ..newKeys = true
        ..fundingFee = 224000
        ..largerFundingFee = 120000
        ..estimatedAmounts.clear();
      addTearDown(() => api.largerFundingFee = null);
      final quote = await service.quoteFunding(
        amountZatoshi: BigInt.from(806000),
        sourceAccountUuid: 'receiver',
      );
      expect(quote.claimFeeReserveZatoshi, BigInt.from(80000));
      expect(quote.fundingFeeZatoshi, BigInt.from(120000));
    });

    test('an upgrade hold while proposing a group drops its drafts', () async {
      accounts.select('account-1', 'u1account-1address');
      api.proposeBatchError = StateError(_sendHoldRefusal);
      final store = container.read(paymentLinkRecoveryStoreProvider);
      final links = [
        for (final address in ['u1batchcardone', 'u1batchcardtwo'])
          VizorPaymentLink(
            network: 'main',
            address: address,
            amountZatoshi: BigInt.from(100000),
            mnemonic: _link().mnemonic,
            birthdayHeight: 3_456_789,
            label: 'Payment link',
            createdAt: DateTime.utc(2026, 8, 5, 12),
          ),
      ];
      await store.saveBatchDrafts(
        batchId: 'batch-1',
        links: links,
        sourceAccountUuid: 'account-1',
        claimFeeReserveZatoshi: BigInt.from(10000),
      );

      await expectLater(
        container
            .read(paymentLinkBatchOperationsProvider)
            .fundBatch(
              PaymentLinkBatchDraft(
                id: 'batch-1',
                links: links,
                quote: PaymentLinkBatchQuote(
                  sourceAccountUuid: 'account-1',
                  count: 2,
                  recipientAmountZatoshi: BigInt.from(100000),
                  fundingFeeZatoshi: BigInt.from(15000),
                ),
              ),
            ),
        throwsA(
          isA<PaymentLinkBatchPreSubmissionFailure>().having(
            (failure) => failure.hold,
            'hold',
            NetworkUpgradeHold.hold,
          ),
        ),
      );
      expect(await store.load(), isEmpty);
    });

    test(
      'recovery removes a ready setup card and its wallet after recipient deletion',
      () async {
        api.poolFixture = true; // The wallet DB still contains another account.
        final link = _link();
        final store = container.read(paymentLinkReceivedStoreProvider);
        await store.saveReady(link, setupAccountUuid: 'deleted-account');
        final directory = Directory(
          '${supportDirectory.path}/${paymentLinkClaimWalletDirectoryName(link)}',
        );
        await directory.create();
        await File(
          '${directory.path}/zcash_wallet.db',
        ).writeAsString('claim DB');

        final records = await container.read(
          paymentLinkClaimRecoveryRunnerProvider,
        )();

        expect(records, isEmpty);
        expect(await store.load(), isEmpty);
        expect(await directory.exists(), isFalse);
        expect(api.claimSyncCalls, 0);
      },
    );

    for (final address in ['u1legacy', 'u1current', 'u1legacy-projection']) {
      test('completed receipt $address survives secret cleanup', () async {
        final link = _link().withResolvedMetadata(address: address);
        api.validGiftAddresses.add(address);
        final store = container.read(paymentLinkReceivedStoreProvider);
        await store.saveReady(link);
        await store.markReceiving(
          address: address,
          destinationAccountUuid: 'receiver',
          claimTxids: 'aabb',
          claimSubmittedAt: DateTime.utc(2026, 8, 6),
        );
        await store.markReceived(address: address);
        await store.clearConfirmedClaimSecret(address: address);
        final records = await store.load();
        expect(records.single.claimLink, isNull);
        final reopened = VizorPaymentLink.parse(
          link.toRecoveryUri().toString(),
        );
        final resolved = await paymentLinkWithRetainedAddress(
          reopened,
          records,
        );
        expect(resolved.address, address);
        expect((await store.find(resolved.address))?.claimTxids, 'aabb');
        expect((await store.load()).single.claimLink, isNull);
      });
    }

    test(
      'completed receipt lookup derives keys once across many records',
      () async {
        final records = [
          for (var i = 0; i < 100; i++)
            PaymentLinkReceivedRecord.fromLink(
              _link().withResolvedMetadata(address: 'unrelated-$i'),
            ).copyWith(claimLink: null),
          PaymentLinkReceivedRecord.fromLink(_link()).copyWith(claimLink: null),
        ];
        final reopened = VizorPaymentLink.parse(
          _link().toRecoveryUri().toString(),
        );
        final result = await paymentLinkWithRetainedAddress(reopened, records);
        expect(result.address, _link().address);
        expect(api.giftVariantLookups, 1);
      },
    );

    test('pending receipt lookup does not derive keys', () async {
      final reopened = VizorPaymentLink.parse(
        _link().toRecoveryUri().toString(),
      );
      final result = await paymentLinkWithRetainedAddress(reopened, [
        PaymentLinkReceivedRecord.fromLink(_link()),
      ]);
      expect(result.address, _link().address);
      expect(api.giftVariantLookups, 0);
    });

    test('completed receipts reject unrelated seeds and networks', () async {
      final unrelated = PaymentLinkReceivedRecord.fromLink(
        _link().withResolvedMetadata(address: 'u1unrelated'),
      ).copyWith(claimLink: null);
      final otherNetwork = PaymentLinkReceivedRecord.fromLink(
        VizorPaymentLink(
          network: 'regtest',
          address: _link().address,
          amountZatoshi: _link().amountZatoshi,
          mnemonic: _link().mnemonic,
          birthdayHeight: _link().birthdayHeight,
          label: _link().label,
          createdAt: _link().createdAt,
        ),
      ).copyWith(claimLink: null);
      final reopened = VizorPaymentLink.parse(
        _link().toRecoveryUri().toString(),
      );
      final resolved = await paymentLinkWithRetainedAddress(reopened, [
        unrelated,
        otherNetwork,
      ]);
      expect(resolved.knownAddress, isNull);
    });

    test(
      'unresolved v2 links create and reopen the current claim wallet',
      () async {
        final wallet = container.read(Provider(PaymentLinkClaimWallet.new));
        final link = VizorPaymentLink.parse(_link().toUri().toString());
        expect(link.knownAddress, isNull);
        final opened = await wallet.createOrOpen(link);
        expect(opened.existed, isFalse);
        expect(
          opened.directory.path,
          '${supportDirectory.path}/${paymentLinkClaimWalletDirectoryName(link)}',
        );
        await File(opened.dbPath).writeAsString('current');
        final reopened = await wallet.createOrOpen(link);
        expect(reopened.existed, isTrue);
        expect(reopened.dbPath, opened.dbPath);
      },
    );

    test(
      'claim wallet accepts a migrated legacy-index projection only',
      () async {
        final wallet = container.read(Provider(PaymentLinkClaimWallet.new));
        final migratedProjection = rust_wallet.AccountInfo(
          uuid: 'claim-wallet',
          birthdayHeight: 0,
          name: 'Gift Card claim',
          isSeedAnchor: true,
          isHardware: false,
        );
        api.validGiftAddresses.addAll({_link().address, 'u1legacy-projection'});

        api.claimWalletAddress = 'u1legacy-projection';
        expect(
          await wallet.matchesLink(
            dbPath: 'claim-wallet.db',
            link: _link(),
            accounts: [migratedProjection],
          ),
          isTrue,
        );
        api.claimWalletAddress = 'u1wrong-wallet';
        expect(
          await wallet.matchesLink(
            dbPath: 'claim-wallet.db',
            link: _link(),
            accounts: [
              rust_wallet.AccountInfo(
                uuid: 'claim-wallet',
                birthdayHeight: 0,
                name: 'Gift Card claim',
                isSeedAnchor: true,
                isHardware: false,
              ),
            ],
          ),
          isFalse,
        );
        expect(
          await wallet.matchesLink(
            dbPath: 'claim-wallet.db',
            link: _link().withResolvedMetadata(address: 'u1wrong-advertised'),
            accounts: [migratedProjection],
          ),
          isFalse,
        );
        expect(
          await wallet.matchesLink(
            link: _link(),
            dbPath: 'claim-wallet.db',
            accounts: [migratedProjection, migratedProjection],
          ),
          isFalse,
        );
      },
    );

    for (final legacyExists in [false, true]) {
      for (final currentExists in [false, true]) {
        test(
          'claim wallet lookup: legacy=$legacyExists current=$currentExists',
          () async {
            final wallet = container.read(Provider(PaymentLinkClaimWallet.new));
            final legacy = Directory(
              '${supportDirectory.path}/$_legacyClaimDirectory',
            );
            final current = Directory(
              '${supportDirectory.path}/${paymentLinkClaimWalletDirectoryName(_link())}',
            );
            // An empty legacy directory must not hide a current DB.
            await legacy.create();
            if (legacyExists) {
              await File(
                '${legacy.path}/zcash_wallet.db',
              ).writeAsString('legacy');
              await File(
                '${legacy.path}/zcash_wallet.db-wal',
              ).writeAsString('wal');
            }
            if (currentExists) {
              await current.create();
              await File(
                '${current.path}/zcash_wallet.db',
              ).writeAsString('current');
            }
            final opened = await wallet.createOrOpen(_link());
            expect(
              opened.directory.path,
              legacyExists ? legacy.path : current.path,
            );
            expect(opened.existed, legacyExists || currentExists);
            if (legacyExists) {
              expect(await File(opened.dbPath).readAsString(), 'legacy');
              expect(await File('${opened.dbPath}-wal').readAsString(), 'wal');
              final store = container.read(paymentLinkReceivedStoreProvider);
              final record = await store.saveReady(_link());
              expect(await wallet.deleteRetained(record), isTrue);
              expect(await legacy.exists(), isFalse);
              if (currentExists) {
                expect(
                  await File('${current.path}/zcash_wallet.db').readAsString(),
                  'current',
                );
              }
            }
          },
        );
      }
    }

    test('a Card claimed elsewhere is removed only after its wallet', () async {
      final store = container.read(paymentLinkReceivedStoreProvider);
      final wallet = container.read(Provider(PaymentLinkClaimWallet.new));
      final record = await store.saveReady(_link());
      await store.setAvailability(
        record.address,
        PaymentLinkAvailability.claimedElsewhere,
      );
      final directory = (await wallet.locate(_link())).directory;
      await directory.create(recursive: true);

      // A wallet that cannot be deleted keeps the Card for another try.
      Process.runSync('chmod', ['a-w', supportDirectory.path]);
      try {
        await expectLater(
          service.removeReceivedCard(record.address),
          throwsStateError,
        );
      } finally {
        Process.runSync('chmod', ['u+w', supportDirectory.path]);
      }
      expect(await directory.exists(), isTrue);
      expect(await store.find(record.address), isNotNull);

      await service.removeReceivedCard(record.address);
      expect(api.cancelledClaimSyncs, isNotEmpty);
      expect(
        api.cancelledClaimSyncs,
        everyElement(paymentLinkClaimWalletDirectoryName(_link())),
      );
      expect(await directory.exists(), isFalse);
      expect(await store.find(record.address), isNull);
    });

    test(
      'removing a Card also cancels its interrupted import journal',
      () async {
        final link = _link();
        final store = container.read(paymentLinkReceivedStoreProvider);
        final journal = container.read(giftClaimImportStoreProvider);
        final handoff = GiftClaimImportHandoff(
          link: link,
          accountUuidsBeforeSetup: const {},
        );
        await journal.save(handoff);
        journal.resetMemory();
        await store.saveReady(link);
        await store.setAvailability(
          link.address,
          PaymentLinkAvailability.claimedElsewhere,
        );
        // Capture the handoff before deletion to model a queued recovery.
        final previouslyLoaded = (await journal.load())!;
        await service.removeReceivedCard(link.address);
        var recovered = false;
        await journal.transferToReceived(previouslyLoaded, () async {
          recovered = true;
          await store.saveReady(link);
          return true;
        });
        expect(recovered, isFalse);
        expect(await journal.load(), isNull);
        expect(await store.find(link.address), isNull);
      },
    );

    for (final setupCard in [false, true]) {
      test(
        'an unfunded inspection keeps an automatic setup Card retryable=$setupCard',
        () async {
          final link = _link();
          api
            ..poolFixture = true
            ..emptyClaimWallet = true
            ..claimHistory = [];
          final wallet = container.read(Provider(PaymentLinkClaimWallet.new));
          final location = await wallet.locate(link);
          await location.directory.create(recursive: true);
          await File(location.dbPath).writeAsString('claim DB fixture');
          final store = container.read(paymentLinkReceivedStoreProvider);
          await store.saveReady(
            link,
            setupAccountUuid: setupCard ? 'receiver' : null,
          );
          final inspection = await service.inspectClaim(
            link,
            allowLongSync: true,
          );
          expect(inspection.availability, PaymentLinkAvailability.noBalance);
          expect(inspection.waitingForFundingConfirmations, isTrue);
          expect(
            (await store.find(link.address))!.availability,
            setupCard
                ? PaymentLinkAvailability.unchecked
                : PaymentLinkAvailability.noBalance,
          );
        },
      );
    }

    for (final pendingSetup in [false, true]) {
      test(
        'inspection cleanup preserves a partial account journal=$pendingSetup',
        () async {
          final link = _link();
          final wallet = container.read(Provider(PaymentLinkClaimWallet.new));
          final directory = (await wallet.locate(link)).directory;
          await directory.create(recursive: true);
          if (pendingSetup) {
            await const FlutterSecureStorage().write(
              key: kPendingAccountMnemonicStorageKey,
              value: 'pending encrypted account setup',
            );
          }
          await service.discardClaimInspection(
            PaymentLinkClaimInspection(
              link: link,
              directory: directory,
              dbPath: '${directory.path}/zcash_wallet.db',
              accountUuid: 'claim-account',
              totalZatoshi: link.amountZatoshi,
              claimableZatoshi: link.amountZatoshi,
              feeZatoshi: BigInt.from(10000),
              fundingConfirmationCount: 2,
              waitingForFundingConfirmations: false,
              availability: PaymentLinkAvailability.available,
            ),
          );
          expect(await directory.exists(), pendingSetup);
        },
      );
    }

    test('a Card that may still hold funds is not removed', () async {
      final store = container.read(paymentLinkReceivedStoreProvider);
      final wallet = container.read(Provider(PaymentLinkClaimWallet.new));
      final record = await store.saveReady(_link());
      await store.setAvailability(
        record.address,
        PaymentLinkAvailability.noBalance,
      );
      final directory = (await wallet.locate(_link())).directory;
      await directory.create(recursive: true);

      await expectLater(
        service.removeReceivedCard(record.address),
        throwsStateError,
      );
      expect(api.cancelledClaimSyncs, isEmpty);
      expect(await directory.exists(), isTrue);
      expect(await store.find(record.address), isNotNull);
    });

    for (final currentExists in [false, true]) {
      test(
        'legacy submitting recovery with current cache=$currentExists',
        () async {
          api.poolFixture = true;
          api.localClaimTxids = ['old', 'pending'];
          api.claimHistory = [_transaction(txid: 'pending', txKind: 'sent')];
          final store = container.read(paymentLinkReceivedStoreProvider);
          final link = _link();
          await store.saveReady(link);
          await store.markClaimStarted(
            address: link.address,
            destinationAccountUuid: 'receiver',
            priorTxids: ['old'],
          );
          // Simulate the v1 link persisted by the pre-upgrade app.
          final saved =
              jsonDecode(receivedStorage.value!) as Map<String, dynamic>;
          final legacyPayload = base64Url.encode(
            utf8.encode(
              jsonEncode({
                'v': 1,
                'network': link.network,
                'address': link.address,
                'amountZatoshi': link.amountZatoshi.toString(),
                'mnemonic': link.mnemonic,
                'birthdayHeight': link.birthdayHeight,
                'label': link.label,
                'createdAt': link.createdAt.toIso8601String(),
              }),
            ),
          );
          (saved['records'] as List).single['claimLink'] = link
              .toUri()
              .replace(fragment: 'v1=$legacyPayload')
              .toString();
          receivedStorage.value = jsonEncode(saved);
          final legacy = Directory(
            '${supportDirectory.path}/$_legacyClaimDirectory',
          );
          await legacy.create();
          final legacyDbPath = '${legacy.path}/zcash_wallet.db';
          await File(legacyDbPath).writeAsString('retained attempt');
          if (currentExists) {
            final current = Directory(
              '${supportDirectory.path}/${paymentLinkClaimWalletDirectoryName(link)}',
            );
            await current.create();
            await File(
              '${current.path}/zcash_wallet.db',
            ).writeAsString('new cache');
          }
          await container.read(syncProvider.future);
          final recovered = (await service.inspectReceivedLinkClaims(
            await store.load(),
            allowResubmit: false,
          )).single;
          expect(recovered.status, PaymentLinkReceivedStatus.receiving);
          expect(recovered.claimTxids, 'pending');
          expect(api.claimSyncDbPaths, isNotEmpty);
          expect(api.claimSyncDbPaths, everyElement(legacyDbPath));
          expect(await store.countReceivingForAccount('receiver'), 1);

          // An expired attempt must become retryable and release account deletion.
          api.claimHistory = [
            _transaction(txid: 'pending', txKind: 'sent', expiredUnmined: true),
          ];
          final settled = (await service.inspectReceivedLinkClaims(
            await store.load(),
            allowResubmit: false,
          )).single;
          expect(settled.status, PaymentLinkReceivedStatus.readyToClaim);
          expect(settled.availability, PaymentLinkAvailability.failed);
          expect(await store.countReceivingForAccount('receiver'), 0);
        },
      );
    }

    for (final oldTransactions in [
      <String>[],
      ['old-attempt'],
    ]) {
      test(
        'legacy submitting without baseline remains protected: $oldTransactions',
        () async {
          api.poolFixture = true;
          api.localClaimTxids = oldTransactions;
          final store = container.read(paymentLinkReceivedStoreProvider);
          final link = _link();
          await store.saveReady(link);
          await store.markClaimStarted(
            address: link.address,
            destinationAccountUuid: 'receiver',
          );
          final payload =
              jsonDecode(receivedStorage.value!) as Map<String, dynamic>;
          final row =
              (payload['records'] as List).single as Map<String, dynamic>;
          for (final field in ['availability', 'archived', 'claimPriorTxids']) {
            row.remove(field);
          }
          receivedStorage.value = jsonEncode(payload);
          final directory = Directory(
            '${supportDirectory.path}/${paymentLinkClaimWalletDirectoryName(link)}',
          );
          await directory.create();
          final db = File('${directory.path}/zcash_wallet.db');
          await db.writeAsString('keep claim wallet');
          for (final allowResubmit in [false, true]) {
            final restored = (await service.inspectReceivedLinkClaims(
              await store.load(),
              allowResubmit: allowResubmit,
            )).single;
            expect(restored.status, PaymentLinkReceivedStatus.submitting);
            expect(restored.availability, PaymentLinkAvailability.checking);
            expect(restored.claimTxids, isNull);
            expect(restored.claimPriorTxids, isNull);
            expect(restored.canArchive, isFalse);
            expect(restored.claimLink!.toUri(), link.toUri());
            expect(await store.countReceivingForAccount('receiver'), 1);
          }
          expect(api.claimSyncCalls, 0);
          expect(await db.readAsString(), 'keep claim wallet');
        },
      );
    }

    test(
      'a known empty baseline can still settle an interrupted new claim',
      () async {
        api.poolFixture = true;
        final store = container.read(paymentLinkReceivedStoreProvider);
        final link = _link();
        await store.saveReady(link);
        await store.markClaimStarted(
          address: link.address,
          destinationAccountUuid: 'receiver',
          priorTxids: [],
        );
        final directory = Directory(
          '${supportDirectory.path}/${paymentLinkClaimWalletDirectoryName(link)}',
        );
        await directory.create();
        await File(
          '${directory.path}/zcash_wallet.db',
        ).writeAsString('claim wallet');
        final restored = (await service.inspectReceivedLinkClaims(
          await store.load(),
          allowResubmit: false,
        )).single;
        expect(restored.status, PaymentLinkReceivedStatus.readyToClaim);
        expect(restored.availability, PaymentLinkAvailability.failed);
        expect(restored.claimLink, isNotNull);
        expect(api.claimSyncModes, isEmpty);
        expect(await store.countReceivingForAccount('receiver'), 0);
      },
    );

    test('an unreadable card does not block another observed receipt', () async {
      api.poolFixture = true;
      api.observedConfirmations = 1;
      api.unreadableClaims.add('broken');
      final store = container.read(paymentLinkReceivedStoreProvider);
      final links = [
        _link(),
        _link().withResolvedMetadata(address: 'u1secondcard'),
      ];
      api.validGiftAddresses.add('u1secondcard');
      for (var i = 0; i < links.length; i++) {
        await store.saveReady(links[i]);
        await store.markReceiving(
          address: links[i].address,
          destinationAccountUuid: 'receiver',
          claimTxids: i == 0 ? 'broken' : 'good',
          claimSubmittedAt: DateTime.utc(2026, 10, 6),
        );
      }
      final directory = Directory(
        '${supportDirectory.path}/${paymentLinkClaimWalletDirectoryName(_link())}',
      );
      await directory.create();
      await File('${directory.path}/zcash_wallet.db').writeAsString('retained');
      final records = await service.inspectReceivedLinkClaims(
        await store.load(),
        allowResubmit: false,
      );
      expect(
        records.firstWhere((r) => r.claimTxids == 'broken').status,
        PaymentLinkReceivedStatus.receiving,
      );
      expect(
        records.firstWhere((r) => r.claimTxids == 'good').status,
        PaymentLinkReceivedStatus.received,
      );
    });

    for (final unreadable in [false, true]) {
      test(
        'legacy receiving reconciles its receipt with unreadable cache=$unreadable',
        () async {
          api.poolFixture = true;
          if (unreadable) api.unreadableClaims.add('a,b');
          api.localClaimTxids = ['a', 'b'];
          final store = container.read(paymentLinkReceivedStoreProvider);
          final link = _link();
          await store.saveReady(link);
          await store.markClaimStarted(
            address: link.address,
            destinationAccountUuid: 'receiver',
          );
          await store.markReceiving(
            address: link.address,
            destinationAccountUuid: 'receiver',
            claimTxids: 'a,b',
          );
          final payload =
              jsonDecode(receivedStorage.value!) as Map<String, dynamic>;
          final row =
              (payload['records'] as List).single as Map<String, dynamic>;
          for (final field in ['availability', 'archived', 'claimPriorTxids']) {
            row.remove(field);
          }
          receivedStorage.value = jsonEncode(payload);
          final directory = Directory(
            '${supportDirectory.path}/${paymentLinkClaimWalletDirectoryName(link)}',
          );
          await directory.create();
          await File(
            '${directory.path}/zcash_wallet.db',
          ).writeAsString('keep claim wallet');
          await container.read(syncProvider.future);
          final restored = (await service.inspectReceivedLinkClaims(
            await store.load(),
            allowResubmit: false,
          )).single;
          expect(restored.status, PaymentLinkReceivedStatus.received);
          expect(restored.claimTxids, 'a,b');
          expect(restored.claimPriorTxids, isNull);
          expect(
            restored.claimLink,
            isNotNull,
          ); // Only one confirmation so far.
          expect(api.claimSyncModes, unreadable ? isEmpty : [false]);
          expect(await store.countReceivingForAccount('receiver'), 0);
        },
      );
    }

    for (final observation in [null, -1]) {
      test(
        'receipt fallback distinguishes legacy from incomplete observation: $observation',
        () async {
          api.poolFixture = true;
          api.observedConfirmations = observation;
          api.localClaimTxids = ['a', 'b'];
          final store = container.read(paymentLinkReceivedStoreProvider);
          final link = _link();
          await store.saveReady(link);
          await store.markReceiving(
            address: link.address,
            destinationAccountUuid: 'receiver',
            claimTxids: 'a,b',
            claimSubmittedAt: DateTime.utc(2026, 10, 7),
          );
          final directory = Directory(
            '${supportDirectory.path}/${paymentLinkClaimWalletDirectoryName(link)}',
          );
          await directory.create();
          final db = File('${directory.path}/zcash_wallet.db');
          await db.writeAsString('keep claim wallet');
          await container.read(syncProvider.future);
          final restored = (await service.inspectReceivedLinkClaims(
            await store.load(),
            allowResubmit: false,
          )).single;
          expect(
            restored.status,
            observation == null
                ? PaymentLinkReceivedStatus.received
                : PaymentLinkReceivedStatus.receiving,
          );
          expect(restored.claimLink, isNotNull);
          expect(await db.exists(), isTrue);
        },
      );
    }

    test(
      'unreadable legacy cache cleans up only after six verified confirmations',
      () async {
        api.poolFixture = true;
        api.localClaimTxids = ['a', 'b'];
        api.unreadableClaims.add('a,b');
        final store = container.read(paymentLinkReceivedStoreProvider);
        final link = _link();
        await store.saveReady(link);
        await store.markReceiving(
          address: link.address,
          destinationAccountUuid: 'receiver',
          claimTxids: 'a,b',
          claimSubmittedAt: DateTime.utc(2026, 10, 7),
        );
        final directory = Directory(
          '${supportDirectory.path}/${paymentLinkClaimWalletDirectoryName(link)}',
        );
        await directory.create();
        final db = File('${directory.path}/zcash_wallet.db');
        await db.writeAsString('keep claim wallet');
        await container.read(syncProvider.future);
        final sync = container.read(syncProvider.notifier) as FakeSyncNotifier;
        // Tip alone must not authorize destruction of recovery data.
        sync.emit(SyncState(scannedHeight: 104, chainTipHeight: 105));
        final waiting = (await service.inspectReceivedLinkClaims(
          await store.load(),
          allowResubmit: false,
        )).single;
        expect(waiting.status, PaymentLinkReceivedStatus.received);
        expect(waiting.claimLink, isNotNull);
        expect(await db.exists(), isTrue);
        sync.emit(SyncState(scannedHeight: 105, chainTipHeight: 105));
        final settled = (await service.inspectReceivedLinkClaims(
          await store.load(),
          allowResubmit: false,
        )).single;
        expect(settled.status, PaymentLinkReceivedStatus.received);
        expect(settled.claimTxids, 'a,b');
        expect(settled.claimLink, isNull);
        expect(await db.exists(), isFalse);
      },
    );

    for (final price in [200.0, null, 0.0, double.nan, -1.0, double.infinity]) {
      test('claim persists fresh fiat or enclosed fallback: $price', () async {
        container.listen(zecHomeMarketDataStateProvider, (_, _) {});
        previewPrice.setPrice(price);
        api.poolFixture = true;
        api.estimateGate = Completer<rust_sync.SendMaxEstimateResult>();
        final submission = service.claimPreparedLink(_claimSession());
        final failed = expectLater(submission, throwsStateError);
        await api.estimateStarted.future;
        final record =
            (await container.read(paymentLinkReceivedStoreProvider).load())
                .single;
        expect(marketData.calls, 0);
        expect(record.fiatSnapshot!.amount, price == 200.0 ? 0.2 : 0.1);
        expect(record.claimLink!.presentation!.fiatSnapshot!.amount, 0.1);
        api.estimateGate!.completeError(StateError('preparation failed'));
        await failed;
      });
    }

    for (final latePrice in [200.0, null]) {
      test(
        'pending preview price never delays claim or replaces fallback: $latePrice',
        () async {
          container.listen(zecHomeMarketDataStateProvider, (_, _) {});
          marketData.pending = Completer<ZecMarketData?>();
          api.poolFixture = true;
          api.estimateGate = Completer<rust_sync.SendMaxEstimateResult>();
          final submission = service.claimPreparedLink(_claimSession());
          final failed = expectLater(submission, throwsStateError);
          // Both the shared preview and any accidental new lookup stay pending.
          await api.estimateStarted.future.timeout(const Duration(seconds: 3));
          final store = container.read(paymentLinkReceivedStoreProvider);
          expect((await store.load()).single.fiatSnapshot!.amount, 0.1);
          previewPrice.setPrice(latePrice);
          await Future<void>.delayed(Duration.zero);
          expect((await store.load()).single.fiatSnapshot!.amount, 0.1);
          expect(marketData.calls, 0);
          api.estimateGate!.completeError(StateError('preparation failed'));
          await failed;
        },
      );
    }

    test('disabled pricing keeps enclosed fiat without a request', () async {
      container.listen(zecHomeMarketDataStateProvider, (_, _) {});
      previewPrice.setPrice(200);
      pricingEnabled = false;
      container.invalidate(swapFeatureEnabledProvider);
      marketData.price = 200;
      api.poolFixture = true;
      api.estimateGate = Completer<rust_sync.SendMaxEstimateResult>();
      final submission = service.claimPreparedLink(_claimSession());
      final failed = expectLater(submission, throwsStateError);
      await api.estimateStarted.future;
      final record =
          (await container.read(paymentLinkReceivedStoreProvider).load())
              .single;
      expect(marketData.calls, 0);
      expect(record.fiatSnapshot!.amount, 0.1);
      api.estimateGate!.completeError(StateError('preparation failed'));
      await failed;
    });

    test('claim without a preview never starts a price request', () async {
      marketData.throwOnFetch = true;
      api.poolFixture = true;
      api.estimateGate = Completer<rust_sync.SendMaxEstimateResult>();
      final submission = service.claimPreparedLink(_claimSession());
      final failed = expectLater(submission, throwsStateError);
      await api.estimateStarted.future;
      final record =
          (await container.read(paymentLinkReceivedStoreProvider).load())
              .single;
      expect(record.fiatSnapshot!.amount, 0.1);
      expect(marketData.calls, 0);
      api.estimateGate!.completeError(StateError('preparation failed'));
      await failed;
    });

    for (final age in [
      const Duration(minutes: 3),
      const Duration(seconds: -1),
    ]) {
      test('claim ignores a preview price with age $age', () async {
        container.listen(zecHomeMarketDataStateProvider, (_, _) {});
        previewPrice.setPrice(200, fetchedAt: DateTime.now().subtract(age));
        api.poolFixture = true;
        api.estimateGate = Completer<rust_sync.SendMaxEstimateResult>();
        final failed = expectLater(
          service.claimPreparedLink(_claimSession()),
          throwsStateError,
        );
        await api.estimateStarted.future;
        final record =
            (await container.read(paymentLinkReceivedStoreProvider).load())
                .single;
        expect(record.fiatSnapshot!.amount, 0.1);
        expect(marketData.calls, 0);
        api.estimateGate!.completeError(StateError('preparation failed'));
        await failed;
      });
    }

    test(
      'recovery cannot settle a submission still preparing transactions',
      () async {
        api.poolFixture = true;
        api.estimateGate = Completer<rust_sync.SendMaxEstimateResult>();
        final submission = service.claimPreparedLink(_claimSession());
        final failed = expectLater(submission, throwsStateError);
        await api.estimateStarted.future;
        final store = container.read(paymentLinkReceivedStoreProvider);
        expect(
          (await store.load()).single.status,
          PaymentLinkReceivedStatus.submitting,
        );
        final records = await service.inspectReceivedLinkClaims(
          await store.load(),
          allowResubmit: false,
        );
        expect(records.single.status, PaymentLinkReceivedStatus.submitting);
        expect(api.claimSyncCalls, 0);
        api.estimateGate!.completeError(StateError('preparation failed'));
        await failed;
        expect(
          (await store.load()).single.availability,
          PaymentLinkAvailability.failed,
        );
      },
    );

    test(
      'retained receipt recovery refreshes a persisted provisional date',
      () async {
        api.poolFixture = true;
        api.localClaimTxids = ['pending'];
        final link = _link().withResolvedMetadata(isCreatedAtProvisional: true);
        api.claimHistory = [
          _transaction(
            txid: 'funding',
            txKind: 'received',
            minedHeight: 95,
            accountBalanceDelta: paymentLinkFundingAmountZatoshi(
              link.amountZatoshi,
            ).toInt(),
            blockTime: 1800000000,
          ),
          _transaction(txid: 'pending', txKind: 'sent'),
        ];
        final store = container.read(paymentLinkReceivedStoreProvider);
        await store.saveReady(link);
        await store.markClaimStarted(
          address: link.address,
          destinationAccountUuid: 'receiver',
        );
        await store.markReceiving(
          address: link.address,
          destinationAccountUuid: 'receiver',
          claimTxids: 'pending',
        );
        final before = (await store.load()).single;
        final directory = Directory(
          '${supportDirectory.path}/${paymentLinkClaimWalletDirectoryName(link)}',
        );
        await directory.create();
        await File(
          '${directory.path}/zcash_wallet.db',
        ).writeAsString('retained');
        await container.read(syncProvider.future);
        final after = (await service.inspectReceivedLinkClaims(
          await store.load(),
          allowResubmit: false,
        )).single;
        expect(
          after.createdAt,
          DateTime.fromMillisecondsSinceEpoch(1800000000000, isUtc: true),
        );
        expect(after.isCreatedAtProvisional, isFalse);
        expect(after.claimLink!.isCreatedAtProvisional, isFalse);
        expect(after.claimTxids, before.claimTxids);
        expect(after.status, before.status);
        expect(after.claimSubmittedAt, before.claimSubmittedAt);
      },
    );

    test('manual and background claim checks serialize their scans', () async {
      api.poolFixture = true;
      api.localClaimTxids = ['pending'];
      api.claimHistory = [_transaction(txid: 'pending', txKind: 'sent')];
      api.syncGate = Completer<void>();
      final store = container.read(paymentLinkReceivedStoreProvider);
      final link = _link();
      await store.saveReady(link);
      await store.markClaimStarted(
        address: link.address,
        destinationAccountUuid: 'receiver',
      );
      await store.markReceiving(
        address: link.address,
        destinationAccountUuid: 'receiver',
        claimTxids: 'pending',
      );
      final directory = Directory(
        '${supportDirectory.path}/${paymentLinkClaimWalletDirectoryName(link)}',
      );
      await directory.create();
      await File(
        '${directory.path}/zcash_wallet.db',
      ).writeAsString('claim-wallet');
      await container.read(syncProvider.future);
      final background = service.inspectReceivedLinkClaims(await store.load());
      await api.syncStarted.future;
      final manual = service.inspectReceivedLinkClaims(
        await store.load(),
        allowResubmit: false,
      );
      await Future<void>.delayed(Duration.zero);
      expect(api.claimSyncModes, [true]);
      api.syncGate!.complete();
      await Future.wait([background, manual]);
      expect(api.claimSyncModes, [true, false]);
      expect(
        (await store.load()).single.status,
        PaymentLinkReceivedStatus.receiving,
      );
    });

    test(
      'deleted claim destinations are cleaned before sync or history lookup',
      () async {
        final store = container.read(paymentLinkReceivedStoreProvider);
        final link = _link();
        await store.saveReady(link);
        await store.markClaimStarted(
          address: link.address,
          destinationAccountUuid: 'deleted-account',
        );
        await store.markReceiving(
          address: link.address,
          destinationAccountUuid: 'deleted-account',
          claimTxids: 'claim-tx',
        );
        await store.markReceived(address: link.address);
        final claimDirectory = Directory(
          '${supportDirectory.path}/${paymentLinkClaimWalletDirectoryName(link)}',
        );
        await claimDirectory.create();
        await File(
          '${claimDirectory.path}/zcash_wallet.db',
        ).writeAsString('claim-wallet');
        final unrelated = File('${supportDirectory.path}/unrelated-wallet.db');
        await unrelated.writeAsString('keep');
        // The fake only supports listing the remaining accounts. Any attempted
        // retained-wallet sync or receiver history query fails this test.
        expect(
          await service.inspectReceivedLinkClaims(await store.load()),
          isEmpty,
        );
        expect(await store.load(), isEmpty);
        expect(await claimDirectory.exists(), isFalse);
        expect(await unrelated.readAsString(), 'keep');
      },
    );

    test(
      'restart recovery keeps failed legs and excludes earlier attempts',
      () async {
        api.poolFixture = true;
        api.localClaimTxids = ['old', 'parent', 'child'];
        api.conflictedTxids = ['child'];
        api.claimHistory = [
          _transaction(txid: 'old', txKind: 'sent', expiredUnmined: true),
          _transaction(txid: 'parent', txKind: 'sent', minedHeight: 95),
          _transaction(txid: 'child', txKind: 'sent'),
        ];
        final store = container.read(paymentLinkReceivedStoreProvider);
        final link = _link();
        await store.saveReady(link);
        await store.markClaimStarted(
          address: link.address,
          destinationAccountUuid: 'receiver',
          priorTxids: ['old'],
        );
        expect((await store.load()).single.claimPriorTxids, ['old']);
        final claimDirectory = Directory(
          '${supportDirectory.path}/${paymentLinkClaimWalletDirectoryName(link)}',
        );
        await claimDirectory.create();
        await File(
          '${claimDirectory.path}/zcash_wallet.db',
        ).writeAsString('claim-wallet');
        await container.read(syncProvider.future);
        final recovered = (await service.inspectReceivedLinkClaims(
          await store.load(),
          allowResubmit: false,
        )).single;
        expect(recovered.status, PaymentLinkReceivedStatus.readyToClaim);
        expect(recovered.availability, PaymentLinkAvailability.failed);
        expect(recovered.destinationAccountUuid, isNull);
        expect(recovered.claimLink, isNotNull);
        expect(recovered.claimPriorTxids, isEmpty);

        // A later attempt must not inherit an older failed transaction.
        await store.markClaimStarted(
          address: link.address,
          destinationAccountUuid: 'receiver',
          priorTxids: ['old', 'parent', 'child'],
        );
        api.localClaimTxids.add('fresh');
        api.claimHistory = [_transaction(txid: 'fresh', txKind: 'sent')];
        final pending = (await service.inspectReceivedLinkClaims(
          await store.load(),
          allowResubmit: false,
        )).single;
        expect(pending.status, PaymentLinkReceivedStatus.receiving);
        expect(pending.claimTxids, 'fresh');
      },
    );

    for (final exactPool in ['orchard', 'sapling']) {
      test(
        'settled legacy card enriches $exactPool from receiver history without claim cache',
        () async {
          api.poolFixture = true;
          api.recipientHistory = [
            rust_sync.TransactionInfo(
              amountIncludesFee: false,
              detailsComplete: true,
              provisional: false,
              feeState: rust_sync.TransactionFeeState.notApplicable,
              txidHex: 'a',
              minedHeight: BigInt.from(100),
              expiredUnmined: false,
              accountBalanceDelta: 50000,
              fee: BigInt.zero,
              blockTime: BigInt.one,
              isTransparent: false,
              txKind: 'received',
              displayAmount: BigInt.from(50000),
              displayPool: 'shielded',
              activityPool: exactPool,
              createdTime: BigInt.one,
            ),
          ];
          final store = container.read(paymentLinkReceivedStoreProvider);
          final link = _link();
          await store.saveReady(link);
          await store.markClaimStarted(
            address: link.address,
            destinationAccountUuid: 'receiver',
          );
          await store.markReceiving(
            address: link.address,
            destinationAccountUuid: 'receiver',
            claimTxids: 'a',
            claimDestinationPool: 'shielded',
          );
          await store.markReceived(address: link.address);
          await store.markClaimRecoveryConfirmed((await store.load()).single);
          await store.clearConfirmedClaimSecret(address: link.address);
          final before = (await store.load()).single;
          final after = (await service.inspectReceivedLinkClaims(
            await store.load(),
          )).single;
          expect(after.claimDestinationPool, exactPool);
          expect(after.status, PaymentLinkReceivedStatus.received);
          expect(after.claimLink, isNull);
          expect(after.updatedAt, before.updatedAt);
          expect(after.claimSubmittedAt, before.claimSubmittedAt);
          expect(api.claimSyncCalls, 0);
          expect(api.detailLookups, 0);
        },
      );
    }

    for (final missing in ['history', 'detail']) {
      test(
        'retries incomplete $missing after receipt without restarting the claim',
        () async {
          api.poolFixture = true;
          api.localClaimTxids = missing == 'history' ? ['a'] : ['a', 'b'];
          api.failingDetailTxids = missing == 'detail' ? {'b'} : {};
          final store = container.read(paymentLinkReceivedStoreProvider);
          final link = _link();
          await store.saveReady(link);
          await store.markClaimStarted(
            address: link.address,
            destinationAccountUuid: 'receiver',
          );
          await store.markReceiving(
            address: link.address,
            destinationAccountUuid: 'receiver',
            claimTxids: 'a,b',
          );
          final claimDirectory = Directory(
            '${supportDirectory.path}/${paymentLinkClaimWalletDirectoryName(link)}',
          );
          await claimDirectory.create();
          await File(
            '${claimDirectory.path}/zcash_wallet.db',
          ).writeAsString('claim-wallet');
          await container.read(syncProvider.future);

          final incomplete = (await service.inspectReceivedLinkClaims(
            await store.load(),
          )).single;
          expect(incomplete.status, PaymentLinkReceivedStatus.received);
          expect(incomplete.claimDestinationPool, isNull);
          expect(incomplete.claimLink, isNotNull);

          api.localClaimTxids = ['a', 'b'];
          api.failingDetailTxids = {};
          final enriched = (await service.inspectReceivedLinkClaims(
            await store.load(),
          )).single;
          expect(enriched.claimDestinationPool, 'ironwood');
          expect(enriched.status, PaymentLinkReceivedStatus.received);
          expect(enriched.isClaimInFlight, isFalse);
          expect(enriched.updatedAt, incomplete.updatedAt);
          expect(enriched.claimSubmittedAt, incomplete.claimSubmittedAt);
          expect(enriched.claimLink, isNotNull);
          final lookupCount = api.detailLookups;
          await service.inspectReceivedLinkClaims(await store.load());
          expect(api.detailLookups, lookupCount);
        },
      );
    }

    test(
      'a locked wallet stops before looking up a claim destination',
      () async {
        accounts.select('account-2', null);
        container.read(appSecurityProvider.notifier).lock();

        await expectLater(
          service.prepareClaim(_link()),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              'Wallet is locked.',
            ),
          ),
        );

        expect(api.requestedAccounts, isEmpty);
        expect(api.validatedAddresses, isEmpty);
        expect(container.read(accountProvider).value?.activeAddress, isNull);
      },
    );

    test(
      'locking during lookup keeps the address cleared and stops preparation',
      () async {
        accounts.select('account-2', 'u1previous-account');
        api.lookupGate = Completer<String>();
        final preparing = service.prepareClaim(_link());
        final expectation = expectLater(
          preparing,
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              'Wallet is locked.',
            ),
          ),
        );
        await api.lookupStarted.future;

        container.read(appSecurityProvider.notifier).lock();
        accounts.clearSensitiveStateForLock();
        expect(container.read(accountProvider).value?.activeAddress, isNull);
        api.lookupGate!.complete('u1account-2address');
        await expectation;

        expect(container.read(appSecurityProvider).requiresUnlock, isTrue);
        expect(
          container.read(accountProvider).value?.activeAccountUuid,
          'account-2',
        );
        expect(container.read(accountProvider).value?.activeAddress, isNull);
        expect(api.validatedAddresses, isEmpty);
      },
    );

    for (final cachedAddress in ['u1previous-account', null]) {
      test(
        'preparation resolves the selected account instead of cache $cachedAddress',
        () async {
          accounts.select('account-2', cachedAddress);
          await expectLater(
            service.prepareClaim(_link()),
            throwsA(isA<_DestinationValidated>()),
          );
          expect(api.requestedAccounts, ['account-2']);
          expect(api.validatedAddresses, ['u1account-2address']);
          expect(
            container.read(accountProvider).value?.activeAddress,
            'u1account-2address',
          );
        },
      );
    }

    test(
      'failed address lookups stop preparation and retry without another switch',
      () async {
        accounts.select('account-2', 'u1previous-account');
        api.failures = 2;
        for (var attempt = 0; attempt < 2; attempt++) {
          await expectLater(service.prepareClaim(_link()), throwsStateError);
          expect(api.validatedAddresses, isEmpty);
          expect(
            container.read(accountProvider).value?.activeAccountUuid,
            'account-2',
          );
        }
        await expectLater(
          service.prepareClaim(_link()),
          throwsA(isA<_DestinationValidated>()),
        );
        expect(api.requestedAccounts, ['account-2', 'account-2', 'account-2']);
        expect(api.validatedAddresses, ['u1account-2address']);
        expect(
          container.read(accountProvider).value?.activeAddress,
          'u1account-2address',
        );
      },
    );

    test(
      'an account switch during lookup rejects the obsolete destination',
      () async {
        accounts.select('account-2', 'u1previous-account');
        api.lookupGate = Completer<String>();
        final preparing = service.prepareClaim(_link());
        final expectation = expectLater(
          preparing,
          throwsA(isA<PaymentLinkClaimDestinationChangedException>()),
        );
        await api.lookupStarted.future;
        accounts.select('account-1', 'u1account-1address');
        api.lookupGate!.complete('u1account-2address');
        await expectation;
        expect(api.validatedAddresses, isEmpty);
        expect(
          container.read(accountProvider).value?.activeAccountUuid,
          'account-1',
        );
        expect(
          container.read(accountProvider).value?.activeAddress,
          'u1account-1address',
        );
      },
    );
  });

  test('classifies failures before funding submission starts', () async {
    final failure = StateError('insufficient balance');

    await expectLater(
      runPaymentLinkFundingSubmission<String>((_) => throw failure),
      throwsA(
        isA<PaymentLinkFundingNotSubmittedException>().having(
          (error) => error.error,
          'error',
          same(failure),
        ),
      ),
    );
  });

  test(
    'preserves ambiguous failures after funding submission starts',
    () async {
      final failure = StateError('broadcast result unavailable');

      await expectLater(
        runPaymentLinkFundingSubmission<String>((markSubmissionStarted) {
          markSubmissionStarted();
          throw failure;
        }),
        throwsA(same(failure)),
      );
    },
  );

  test(
    'an upgrade hold after the submission marker was not submitted',
    () async {
      final failure = StateError(_sendHoldRefusal);

      await expectLater(
        runPaymentLinkFundingSubmission<String>((markSubmissionStarted) {
          markSubmissionStarted();
          throw failure;
        }),
        throwsA(
          isA<PaymentLinkFundingNotSubmittedException>()
              .having((error) => error.error, 'error', same(failure))
              .having(
                (error) => error.afterSubmissionMarker,
                'afterSubmissionMarker',
                isTrue,
              ),
        ),
      );
    },
  );

  test('a funding whose broadcast result is lost stays recoverable', () async {
    final storage = _FakePaymentLinkRecoveryStorage();
    final store = PaymentLinkRecoveryStore(storage);
    final link = _link();
    final failure = StateError('channel closed after broadcast');

    // The composition `createFundedLink` uses: the recovery marker is awaited
    // inside the submission classifier, immediately before the broadcast.
    await expectLater(
      PaymentLinkFundingRecovery(store).fund<String>(
        claimFeeReserveZatoshi: BigInt.from(10000),
        link: link,
        sourceAccountUuid: 'source-account',
        currentChainHeight: () async => 3456800,
        createTransaction: (markSubmissionStarted) =>
            runPaymentLinkFundingSubmission((markLocalSubmission) async {
              await markSubmissionStarted();
              markLocalSubmission();
              throw failure;
            }),
        fundingTxids: (txid) => txid,
      ),
      throwsA(same(failure)),
    );

    final record = (await PaymentLinkRecoveryStore(storage).load()).single;
    expect(record.state, PaymentLinkRecoveryState.draft);
    expect(record.fundingTxids, isNull);
    expect(record.submittedAtHeight, 3456800);
    expect(record.isAmbiguousSubmission, isTrue);
    expect(record.link.mnemonic, link.mnemonic);
  });

  test(
    'a funding that never reached the network leaves nothing behind',
    () async {
      final storage = _FakePaymentLinkRecoveryStorage();
      final store = PaymentLinkRecoveryStore(storage);
      final failure = StateError('proposal failed');

      await expectLater(
        PaymentLinkFundingRecovery(store).fund<String>(
          claimFeeReserveZatoshi: BigInt.from(10000),
          link: _link(),
          sourceAccountUuid: 'source-account',
          currentChainHeight: () async => 3456800,
          createTransaction: (markSubmissionStarted) =>
              runPaymentLinkFundingSubmission((_) async => throw failure),
          fundingTxids: (txid) => txid,
        ),
        throwsA(same(failure)),
      );

      expect(await PaymentLinkRecoveryStore(storage).load(), isEmpty);
    },
  );

  test(
    'a funding Rust refused for the upgrade after its marker leaves nothing',
    () async {
      final storage = _FakePaymentLinkRecoveryStorage();
      final store = PaymentLinkRecoveryStore(storage);
      final failure = StateError(_sendHoldRefusal);

      // The composition `createFundedLink` uses, with the refusal Rust raises
      // before building the transaction.
      await expectLater(
        PaymentLinkFundingRecovery(store).fund<String>(
          claimFeeReserveZatoshi: BigInt.from(10000),
          link: _link(),
          sourceAccountUuid: 'source-account',
          currentChainHeight: () async => 3456800,
          createTransaction: (markSubmissionStarted) =>
              runPaymentLinkFundingSubmission((markLocalSubmission) async {
                await markSubmissionStarted();
                markLocalSubmission();
                throw failure;
              }),
          fundingTxids: (txid) => txid,
        ),
        throwsA(same(failure)),
      );

      expect(await PaymentLinkRecoveryStore(storage).load(), isEmpty);
    },
  );

  test('funding covers the exact recipient amount and claim fee', () {
    final recipientAmount = BigInt.from(100000000);

    expect(
      paymentLinkFundingAmountZatoshi(recipientAmount),
      BigInt.from(100010000),
    );
    expect(
      () => paymentLinkFundingAmountZatoshi(BigInt.zero),
      throwsArgumentError,
    );
  });

  test(
    'funding quote includes deposit and redeem fees in the sender total',
    () {
      final quote = PaymentLinkFundingQuote(
        sourceAccountUuid: 'account-1',
        recipientAmountZatoshi: BigInt.from(100000000),
        fundingFeeZatoshi: BigInt.from(15000),
        claimFeeReserveZatoshi: BigInt.from(10000),
      );

      expect(quote.sourceAccountUuid, 'account-1');
      expect(quote.cardFeeZatoshi, BigInt.from(25000));
      expect(quote.totalDeductedZatoshi, BigInt.from(100025000));
    },
  );

  test('NU7 funding quotes reserve 2000 per card and keep the snapshot', () {
    final reserve = BigInt.from(2000);
    expect(
      paymentLinkFundingAmountZatoshi(
        BigInt.from(100000000),
        claimFeeReserveZatoshi: reserve,
      ),
      BigInt.from(100002000),
    );
    final quote = paymentLinkMaxFundingQuote(
      sourceAccountUuid: 'a',
      maxSpendAmountZatoshi: BigInt.from(100000000),
      fundingFeeZatoshi: reserve,
      claimFeeReserveZatoshi: reserve,
    );
    expect(quote.recipientAmountZatoshi, BigInt.from(99998000));
    final batch = PaymentLinkBatchQuote(
      sourceAccountUuid: 'a',
      count: 2,
      recipientAmountZatoshi: BigInt.from(100000),
      fundingFeeZatoshi: BigInt.from(3000),
      perCardClaimFeeReserveZatoshi: reserve,
    );
    expect(batch.claimFeeReserveZatoshi, BigInt.from(4000));
    expect(batch.totalDeductedZatoshi, BigInt.from(207000));
  });

  test('max funding quote reserves deposit and redeem fees', () {
    final quote = paymentLinkMaxFundingQuote(
      sourceAccountUuid: 'account-1',
      maxSpendAmountZatoshi: BigInt.from(100000000),
      fundingFeeZatoshi: BigInt.from(15000),
    );

    expect(quote.recipientAmountZatoshi, BigInt.from(99990000));
    expect(quote.fundingFeeZatoshi, BigInt.from(15000));
    expect(quote.claimFeeReserveZatoshi, BigInt.from(10000));
    expect(quote.totalDeductedZatoshi, BigInt.from(100015000));
    expect(
      quote.totalDeductedZatoshi,
      BigInt.from(100000000) + quote.fundingFeeZatoshi,
    );
    expect(
      () => paymentLinkMaxFundingQuote(
        sourceAccountUuid: 'account-1',
        maxSpendAmountZatoshi: BigInt.from(10000),
        fundingFeeZatoshi: BigInt.from(15000),
      ),
      throwsStateError,
    );
  });

  test('a funding result with a known status and txid is submitted', () {
    for (final status in const [
      'broadcasted',
      'pending_broadcast',
      'partial_broadcast',
      'broadcast_unknown',
      'broadcasted_storage_failed',
    ]) {
      expect(
        isPaymentLinkFundingSubmitted(status: status, txids: 'funding-txid'),
        isTrue,
        reason: status,
      );
    }

    expect(
      isPaymentLinkFundingSubmitted(status: 'broadcasted', txids: '  '),
      isFalse,
    );
    expect(
      isPaymentLinkFundingSubmitted(
        status: 'unexpected',
        txids: 'funding-txid',
      ),
      isFalse,
    );
  });

  test('share readiness accepts mempool broadcast or one confirmation', () {
    expect(
      paymentLinkConfirmationCount(
        minedHeight: BigInt.from(100),
        chainTipHeight: BigInt.from(104),
      ),
      5,
    );
    expect(
      const PaymentLinkFundingProgress(confirmationCount: 0).isReady,
      isFalse,
    );
    expect(
      const PaymentLinkFundingProgress(
        confirmationCount: 0,
        broadcastAccepted: true,
      ).isReady,
      isTrue,
    );
    expect(
      const PaymentLinkFundingProgress(confirmationCount: 1).isReady,
      isTrue,
    );
    expect(
      paymentLinkConfirmationCount(
        minedHeight: BigInt.zero,
        chainTipHeight: BigInt.from(104),
      ),
      0,
    );
  });

  for (final reserve in [2000, 10000, 64000, 80000, 120000]) {
    test('external card with $reserve reserve remains recognizable', () {
      final tx = _transaction(
        txid: 'funding',
        txKind: 'received',
        minedHeight: 100,
        accountBalanceDelta: 100000 + reserve,
      );
      expect(
        paymentLinkFundingConfirmationCountForClaim(
          recipientAmountZatoshi: BigInt.from(100000),
          transactions: [tx],
          chainTipHeight: BigInt.from(101),
        ),
        2,
      );
    });
  }

  test('claim confirmation count follows the matching funding receive', () {
    final expectedFunding = paymentLinkFundingAmountZatoshi(
      BigInt.from(100000),
    );
    final transactions = [
      _transaction(
        txid: 'funding',
        txKind: 'received',
        minedHeight: 100,
        accountBalanceDelta: expectedFunding.toInt(),
      ),
      _transaction(
        txid: 'dust',
        txKind: 'received',
        minedHeight: 90,
        accountBalanceDelta: 1,
      ),
    ];

    expect(
      paymentLinkFundingConfirmationCountForClaim(
        recipientAmountZatoshi: BigInt.from(100000),
        transactions: transactions,
        chainTipHeight: BigInt.from(100),
      ),
      1,
    );
  });

  test('claim creation time follows the matching funding block time', () {
    final expectedFunding = paymentLinkFundingAmountZatoshi(
      BigInt.from(100000),
    );
    final createdAt = paymentLinkFundingCreatedAt(
      recipientAmountZatoshi: BigInt.from(100000),
      transactions: [
        _transaction(
          txid: 'dust',
          txKind: 'received',
          accountBalanceDelta: 1,
          blockTime: 1800000001,
        ),
        _transaction(
          txid: 'funding',
          txKind: 'received',
          accountBalanceDelta: expectedFunding.toInt(),
          blockTime: 1800000000,
        ),
      ],
    );

    expect(
      createdAt,
      DateTime.fromMillisecondsSinceEpoch(1800000000000, isUtc: true),
    );
  });

  test(
    'claim waits while funding is pending or still in its initial window',
    () {
      expect(
        paymentLinkShouldWaitForFunding(
          recipientAmountZatoshi: BigInt.from(100000),
          totalZatoshi: paymentLinkFundingAmountZatoshi(BigInt.from(100000)),
          fundingConfirmationCount: 1,
          birthdayHeight: 100,
          currentTipHeight: 104,
        ),
        isTrue,
      );
      // The fresh-card window outlasts the claim target: an empty scan this
      // soon cannot rule out funding still in the mempool.
      expect(
        paymentLinkShouldWaitForFunding(
          recipientAmountZatoshi: BigInt.from(100000),
          totalZatoshi: BigInt.zero,
          fundingConfirmationCount: 0,
          birthdayHeight: 100,
          currentTipHeight: 105,
        ),
        isTrue,
      );
      expect(
        paymentLinkShouldWaitForFunding(
          recipientAmountZatoshi: BigInt.from(100000),
          totalZatoshi: BigInt.zero,
          fundingConfirmationCount: 0,
          birthdayHeight: 100,
          currentTipHeight: 106,
        ),
        isFalse,
      );
      expect(
        paymentLinkShouldWaitForFunding(
          recipientAmountZatoshi: BigInt.from(100000),
          totalZatoshi: paymentLinkFundingAmountZatoshi(BigInt.from(100000)),
          fundingConfirmationCount: kPaymentLinkClaimConfirmationTarget,
          birthdayHeight: 100,
          currentTipHeight: 102,
        ),
        isFalse,
      );
    },
  );

  test('matches broadcast and history txids across byte order', () {
    const broadcastTxid =
        '9909fe99c789029bf118c88bd9ee33ed35965fd0f3154dd1a8ec6daa4974c7e3';
    const historyTxid =
        'e3c77449aa6deca8d14d15f3d05f9635ed33eed98bc818f19b0289c799fe0999';

    expect(paymentLinkTxidsMatch(broadcastTxid, historyTxid), isTrue);
    expect(paymentLinkTxidsMatch('0x$broadcastTxid', broadcastTxid), isTrue);
    expect(paymentLinkTxidsMatch(broadcastTxid, 'not-a-txid'), isFalse);
  });

  test('prepared funding recovery requires a non-expired history txid', () {
    const preparedTxid =
        '9909fe99c789029bf118c88bd9ee33ed35965fd0f3154dd1a8ec6daa4974c7e3';
    const historyTxid =
        'e3c77449aa6deca8d14d15f3d05f9635ed33eed98bc818f19b0289c799fe0999';

    expect(
      paymentLinkFundingTransactionExists(
        fundingTxid: preparedTxid,
        transactions: [_transaction(txid: historyTxid, txKind: 'sent')],
      ),
      isTrue,
    );
    expect(
      paymentLinkFundingTransactionExists(
        fundingTxid: preparedTxid,
        transactions: [
          _transaction(txid: historyTxid, txKind: 'sent', expiredUnmined: true),
        ],
      ),
      isFalse,
    );
    expect(
      paymentLinkFundingTransactionExists(
        fundingTxid: preparedTxid,
        transactions: [_transaction(txid: 'different', txKind: 'sent')],
      ),
      isFalse,
    );
  });

  test('funding expires only after every transaction expires unmined', () {
    final expired = _transaction(
      txid: 'expired',
      txKind: 'sent',
      expiredUnmined: true,
    );

    expect(
      paymentLinkFundingExpired(
        fundingTxids: 'expired',
        transactions: [expired],
      ),
      isTrue,
    );
    expect(
      paymentLinkFundingExpired(
        fundingTxids: 'expired,active',
        transactions: [
          expired,
          _transaction(txid: 'active', txKind: 'sent'),
        ],
      ),
      isFalse,
    );
    expect(
      paymentLinkFundingExpired(
        fundingTxids: 'expired,missing',
        transactions: [expired],
      ),
      isFalse,
    );
  });

  test('receipt completes once every claim transaction is mined', () {
    expect(
      paymentLinkReceivedStatusForTransactions(
        claimTxids: 'claim-a,claim-b',
        transactions: [
          _transaction(txid: 'claim-a', txKind: 'received', minedHeight: 12),
          _transaction(txid: 'claim-b', txKind: 'receiving'),
        ],
        chainTipHeight: BigInt.from(18),
      ),
      PaymentLinkReceivedStatus.receiving,
    );
    expect(
      paymentLinkReceivedStatusForTransactions(
        claimTxids: 'claim-a,claim-b',
        transactions: [
          _transaction(txid: 'claim-a', txKind: 'received', minedHeight: 12),
          _transaction(txid: 'claim-b', txKind: 'received', minedHeight: 14),
        ],
        chainTipHeight: BigInt.from(18),
      ),
      PaymentLinkReceivedStatus.received,
    );
    expect(
      paymentLinkReceivedStatusForTransactions(
        claimTxids: 'claim-a,claim-b',
        transactions: [
          _transaction(txid: 'claim-a', txKind: 'received', minedHeight: 12),
          _transaction(txid: 'claim-b', txKind: 'received', minedHeight: 13),
        ],
        chainTipHeight: BigInt.from(18),
      ),
      PaymentLinkReceivedStatus.received,
    );
  });

  test('claim confirmations never outrun the scanned wallet height', () {
    expect(
      paymentLinkVerifiedChainHeight(scannedHeight: 105, chainTipHeight: 106),
      BigInt.from(105),
    );
    expect(
      paymentLinkVerifiedChainHeight(scannedHeight: 106, chainTipHeight: 105),
      BigInt.from(105),
    );
    expect(
      paymentLinkVerifiedChainHeight(scannedHeight: 0, chainTipHeight: 106),
      BigInt.zero,
    );
  });

  test('expired unmined claim becomes actionable again', () {
    expect(
      paymentLinkReceivedStatusForTransactions(
        claimTxids: 'claim-txid',
        transactions: [
          _transaction(
            txid: 'claim-txid',
            txKind: 'receiving',
            expiredUnmined: true,
          ),
        ],
        chainTipHeight: BigInt.from(18),
      ),
      PaymentLinkReceivedStatus.readyToClaim,
    );
  });

  test('retained claim retries only after every transaction expires', () {
    final transactions = [
      _transaction(txid: 'claim-a', txKind: 'sent', expiredUnmined: true),
      _transaction(txid: 'claim-b', txKind: 'sent'),
    ];

    expect(
      paymentLinkClaimTransactionsExpired(
        claimTxids: 'claim-a,claim-b',
        transactions: transactions,
      ),
      isFalse,
    );
    expect(
      paymentLinkClaimTransactionsExpired(
        claimTxids: 'claim-a,missing',
        transactions: transactions,
      ),
      isFalse,
    );
    expect(
      paymentLinkClaimTransactionsExpired(
        claimTxids: 'claim-a',
        transactions: transactions,
      ),
      isTrue,
    );
  });

  test('mixed claim outcomes settle only after every leg is terminal', () {
    final transactions = [
      _transaction(txid: 'mined', txKind: 'sent', minedHeight: 10),
      _transaction(txid: 'expired', txKind: 'sent', expiredUnmined: true),
    ];
    bool settled(String ids, int height, {List<String> conflicts = const []}) =>
        paymentLinkClaimFailureSettled(
          claimTxids: ids,
          transactions: transactions,
          conflictedTxids: conflicts,
          verifiedHeight: BigInt.from(height),
        );
    expect(settled('mined,expired', 15), isTrue);
    expect(settled('mined,expired', 14), isFalse);
    expect(settled('mined,missing', 15), isFalse);
    expect(settled('mined,conflicted', 15, conflicts: ['conflicted']), isTrue);
    expect(settled('mined', 15), isFalse);
    expect(settled('', 15), isFalse);
  });

  test('broadcast and recovery claim IDs use the same protocol byte order', () {
    const displayA =
        '012c6894d79c62d7f49659bf2405b6b67fda282aa89127539d77de76523be0d6';
    const protocolA =
        'd6e03b5276de779d532791a82a28da7fb6b60524bf5996f4d7629cd794682c01';
    const displayB =
        '3b73c8a9b97669586f626db527361744a413af21b483ab25b818f4ac5fad8860';
    const protocolB =
        '6088ad5facf418b825ab83b421af13a444173627b56d626f586976b9a9c8733b';
    final broadcast = paymentLinkBroadcastTxidsToProtocolOrder(
      '$displayA,$displayB',
    );
    expect(broadcast, '$protocolA,$protocolB');
  });

  test('claim exposes only the amount promised by the link', () {
    final recipientAmount = BigInt.from(100000000);

    expect(
      paymentLinkClaimableAmountZatoshi(
        recipientAmountZatoshi: recipientAmount,
        maxSpendableZatoshi: BigInt.from(100000000),
        feeZatoshi: BigInt.from(10000),
      ),
      recipientAmount,
    );
    expect(
      paymentLinkClaimableAmountZatoshi(
        recipientAmountZatoshi: recipientAmount,
        maxSpendableZatoshi: BigInt.from(120000000),
        feeZatoshi: BigInt.from(10000),
      ),
      recipientAmount,
    );
    expect(
      paymentLinkClaimableAmountZatoshi(
        recipientAmountZatoshi: recipientAmount,
        maxSpendableZatoshi: BigInt.from(99989999),
        feeZatoshi: BigInt.from(10000),
      ),
      BigInt.zero,
    );
  });

  test('a claim pays out a rest that could not pay another fee', () {
    BigInt pays(int rest) => paymentLinkClaimableAmountZatoshi(
      recipientAmountZatoshi: BigInt.from(1000000),
      maxSpendableZatoshi: BigInt.from(1000000 + rest),
      feeZatoshi: BigInt.from(64000),
    );

    expect(pays(16000), BigInt.from(1016000));
    expect(pays(64000), BigInt.from(1064000));
    expect(pays(64001), BigInt.from(1000000));
  });

  test('a card that set aside less than the fee pays what is left', () {
    // The card holds its amount and the 10,000 that it set aside.
    BigInt pays(int amount) {
      final max = amount + 10000 - 120000;
      return paymentLinkClaimableAmountZatoshi(
        recipientAmountZatoshi: BigInt.from(amount),
        maxSpendableZatoshi: BigInt.from(max > 0 ? max : 0),
        feeZatoshi: BigInt.from(max > 0 ? 120000 : 0),
      );
    }

    expect(pays(1000000), BigInt.from(890000));
    expect(pays(110001), BigInt.one);
    expect(pays(110000), BigInt.zero);
  });

  test('recognizes every accepted claim broadcast status', () {
    expect(
      paymentLinkClaimBroadcastStatusFromWire('pending_broadcast'),
      PaymentLinkClaimBroadcastStatus.pendingBroadcast,
    );
    expect(
      paymentLinkClaimBroadcastStatusFromWire('partial_broadcast'),
      PaymentLinkClaimBroadcastStatus.partialBroadcast,
    );
    expect(
      paymentLinkClaimBroadcastStatusFromWire('broadcasted'),
      PaymentLinkClaimBroadcastStatus.broadcasted,
    );
    expect(
      () => paymentLinkClaimBroadcastStatusFromWire('unexpected'),
      throwsStateError,
    );
  });

  test(
    'confirmed claims delete retained state before clearing the link',
    () async {
      final storage = _PaymentLinkServiceReceivedStorage();
      final store = PaymentLinkReceivedStore(storage);
      final link = _link();
      await store.saveReady(link);
      await store.markReceiving(
        claimSubmittedAt: DateTime.utc(2026, 8, 28),
        address: link.address,
        destinationAccountUuid: 'receiver-account',
        claimTxids: 'claim-txid',
      );
      await store.markReceived(address: link.address);
      final record = (await store.load()).single;
      final events = <String>[];

      final completed = await finalizeConfirmedPaymentLinkClaim(
        record: record,
        deleteRetainedWallet: (candidate) async {
          expect(candidate.claimLink, isNotNull);
          events.add('delete');
          return true;
        },
        clearClaimSecret: (address) async {
          events.add('mark');
          await store.clearConfirmedClaimSecret(address: address);
        },
      );

      expect(completed, isTrue);
      expect(events, ['delete', 'mark']);
      expect((await store.load()).single.claimLink, isNull);
    },
  );

  test(
    'confirmed claims keep their link when retained cleanup fails',
    () async {
      final storage = _PaymentLinkServiceReceivedStorage();
      final store = PaymentLinkReceivedStore(storage);
      final link = _link();
      await store.saveReady(link);
      await store.markReceiving(
        claimSubmittedAt: DateTime.utc(2026, 8, 28),
        address: link.address,
        destinationAccountUuid: 'receiver-account',
        claimTxids: 'claim-txid',
      );
      await store.markReceived(address: link.address);
      final record = (await store.load()).single;

      final completed = await finalizeConfirmedPaymentLinkClaim(
        record: record,
        deleteRetainedWallet: (_) async => false,
        clearClaimSecret: (_) async => fail('must not clear the retained link'),
      );

      expect(completed, isFalse);
      expect((await store.load()).single.claimLink, isNotNull);
    },
  );

  test(
    'card observation finalizes independently and retries partial cleanup after restart',
    () async {
      final storage = _PaymentLinkServiceReceivedStorage();
      var store = PaymentLinkReceivedStore(storage);
      final link = _link();
      await store.saveReady(link);
      await store.markReceiving(
        address: link.address,
        destinationAccountUuid: 'receiver',
        claimTxids: 'a,b',
        claimSubmittedAt: DateTime.utc(2026, 10, 6),
      );
      var failDeletion = true;
      var calls = 0;
      Future<void> reconcile(int confirmations) async {
        await reconcileObservedPaymentLinkClaimReceipt(
          record: (await store.load()).single,
          confirmationCount: confirmations,
          store: store,
          deleteRetainedWallet: (_) async {
            calls++;
            return !failDeletion;
          },
        );
      }

      await reconcile(1);
      expect(
        (await store.load()).single.status,
        PaymentLinkReceivedStatus.received,
      );
      expect((await store.load()).single.claimLink, isNotNull);
      await reconcile(5);
      expect(calls, 0);
      await reconcile(6);
      expect((await store.load()).single.claimRecoveryConfirmed, isTrue);
      expect((await store.load()).single.claimLink, isNotNull);
      store = PaymentLinkReceivedStore(
        storage,
      ); // Persisted checkpoint outlives DB deletion failure.
      failDeletion = false;
      await reconcile(
        0,
      ); // No new chain data is needed to retry confirmed cleanup.
      expect(calls, 2);
      expect((await store.load()).single.claimLink, isNull);
      expect((await store.load()).single.claimTxids, 'a,b');
    },
  );

  test(
    'one confirmation completes the receipt; six finalizes recovery',
    () async {
      final storage = _PaymentLinkServiceReceivedStorage();
      var store = PaymentLinkReceivedStore(storage);
      final link = _link();
      await store.saveReady(link);
      await store.markClaimStarted(
        address: link.address,
        destinationAccountUuid: 'receiver',
      );
      await store.markReceiving(
        address: link.address,
        destinationAccountUuid: 'receiver',
        claimTxids: 'claim',
      );
      var deleteCalls = 0;
      Future<void> reconcile(int height) async {
        await reconcilePaymentLinkClaimReceipt(
          record: (await store.load()).single,
          transactions: [
            _transaction(txid: 'claim', txKind: 'received', minedHeight: 100),
          ],
          verifiedHeight: BigInt.from(height),
          store: store,
          deleteRetainedWallet: (_) async {
            deleteCalls++;
            return true;
          },
        );
      }

      await reconcile(99);
      expect(
        (await store.load()).single.status,
        PaymentLinkReceivedStatus.receiving,
      );
      await reconcile(100);
      store = PaymentLinkReceivedStore(
        storage,
      ); // Restart between receipt and cleanup.
      final receipt = (await store.load()).single;
      expect(receipt.status, PaymentLinkReceivedStatus.received);
      expect(receipt.isClaimInFlight, isFalse);
      expect(receipt.needsClaimRecovery, isTrue);
      expect(receipt.claimLink, isNotNull);
      expect(deleteCalls, 0);
      // Startup sync state can be unknown, or still behind the mined height.
      for (final height in [0, 99, 100, 104]) {
        await reconcile(height);
        final restored = (await store.load()).single;
        expect(restored.status, PaymentLinkReceivedStatus.received);
        expect(restored.isClaimInFlight, isFalse);
        expect(restored.claimSubmittedAt, receipt.claimSubmittedAt);
        expect(restored.updatedAt, receipt.updatedAt);
      }
      expect((await store.load()).single.claimLink, isNotNull);
      expect(deleteCalls, 0);
      await reconcile(105);
      final finalized = (await store.load()).single;
      expect(finalized.status, PaymentLinkReceivedStatus.received);
      expect(finalized.needsClaimRecovery, isFalse);
      expect(finalized.claimLink, isNull);
      expect(deleteCalls, 1);
    },
  );

  test(
    'missing receipt history does not invalidate a completed claim',
    () async {
      final store = PaymentLinkReceivedStore(
        _PaymentLinkServiceReceivedStorage(),
      );
      final link = _link();
      await store.saveReady(link);
      await store.markClaimStarted(
        address: link.address,
        destinationAccountUuid: 'receiver',
      );
      await store.markReceiving(
        address: link.address,
        destinationAccountUuid: 'receiver',
        claimTxids: 'a,b',
      );
      await store.markReceived(address: link.address);
      for (final history in <List<rust_sync.TransactionInfo>>[
        [],
        [_transaction(txid: 'a', txKind: 'received', minedHeight: 100)],
        [_transaction(txid: 'unrelated', txKind: 'receiving')],
        [_transaction(txid: 'a', txKind: 'sent')],
      ]) {
        await reconcilePaymentLinkClaimReceipt(
          record: (await store.load()).single,
          transactions: history,
          verifiedHeight: BigInt.from(105),
          store: store,
          deleteRetainedWallet: (_) async =>
              fail('Incomplete history cannot finalize recovery'),
        );
        final record = (await store.load()).single;
        expect(record.status, PaymentLinkReceivedStatus.received);
        expect(record.claimLink, isNotNull);
      }
      // A matching expired leg is explicit invalidation even if another leg
      // is still confirmed; an entirely expired claim becomes retryable below.
      await reconcilePaymentLinkClaimReceipt(
        record: (await store.load()).single,
        transactions: [
          _transaction(txid: 'a', txKind: 'received', minedHeight: 100),
          _transaction(txid: 'b', txKind: 'receiving', expiredUnmined: true),
        ],
        verifiedHeight: BigInt.from(105),
        store: store,
        deleteRetainedWallet: (_) async =>
            fail('Invalidated claims must retain recovery'),
      );
      expect(
        (await store.load()).single.status,
        PaymentLinkReceivedStatus.receiving,
      );
    },
  );

  test(
    'a shallow reorg restores pending and retryable receipt states',
    () async {
      final store = PaymentLinkReceivedStore(
        _PaymentLinkServiceReceivedStorage(),
      );
      final link = _link();
      await store.saveReady(link);
      await store.markClaimStarted(
        address: link.address,
        destinationAccountUuid: 'receiver',
      );
      await store.markReceiving(
        address: link.address,
        destinationAccountUuid: 'receiver',
        claimTxids: 'claim',
      );
      await store.markReceived(address: link.address);
      final submittedAt = (await store.load()).single.claimSubmittedAt;
      Future<void> reconcile(rust_sync.TransactionInfo tx) async {
        await reconcilePaymentLinkClaimReceipt(
          record: (await store.load()).single,
          transactions: [tx],
          verifiedHeight: BigInt.from(100),
          store: store,
          deleteRetainedWallet: (_) async =>
              fail('A reorg must not delete recovery material'),
        );
      }

      await reconcile(_transaction(txid: 'claim', txKind: 'receiving'));
      final pending = (await store.load()).single;
      expect(pending.status, PaymentLinkReceivedStatus.receiving);
      expect(pending.claimSubmittedAt, submittedAt);
      expect(pending.claimLink, isNotNull);
      await reconcile(
        _transaction(txid: 'claim', txKind: 'received', expiredUnmined: true),
      );
      final retryable = (await store.load()).single;
      expect(retryable.status, PaymentLinkReceivedStatus.readyToClaim);
      expect(retryable.claimLink, isNotNull);
    },
  );

  test('claim broadcast stops when the wallet locks', () {
    expect(
      () => requireUnlockedPaymentLinkWallet(requiresUnlock: true),
      throwsStateError,
    );
    expect(
      () => requireUnlockedPaymentLinkWallet(requiresUnlock: false),
      returnsNormally,
    );
  });

  test('claim destination must still resolve to the prepared address', () {
    expect(
      () => requireMatchingPaymentLinkClaimDestination(
        preparedAddress: 'u1prepared',
        currentAddress: 'u1prepared',
      ),
      returnsNormally,
    );
    expect(
      () => requireMatchingPaymentLinkClaimDestination(
        preparedAddress: 'u1prepared',
        currentAddress: 'u1changed',
      ),
      throwsA(isA<PaymentLinkClaimDestinationChangedException>()),
    );
  });

  test('accepts any past claim birthday and rejects invalid heights', () {
    const currentTip = 3500000;
    expect(
      validatePaymentLinkClaimBirthday(
        advertisedBirthdayHeight: 1,
        currentTipHeight: currentTip,
      ),
      1,
    );
    expect(
      () => validatePaymentLinkClaimBirthday(
        advertisedBirthdayHeight: 0,
        currentTipHeight: currentTip,
      ),
      throwsFormatException,
    );
    expect(
      () => validatePaymentLinkClaimBirthday(
        advertisedBirthdayHeight: currentTip + 1,
        currentTipHeight: currentTip,
      ),
      throwsFormatException,
    );
  });

  test('flags claim scans beyond the normal lookback', () {
    const currentTip = 3500000;
    expect(
      isLongPaymentLinkSync(
        birthdayHeight: currentTip - kPaymentLinkLongSyncLookbackBlocks,
        currentTipHeight: currentTip,
      ),
      isFalse,
    );
    expect(
      isLongPaymentLinkSync(
        birthdayHeight: currentTip - kPaymentLinkLongSyncLookbackBlocks - 1,
        currentTipHeight: currentTip,
      ),
      isTrue,
    );
  });

  test('claim wallet cache identity uses the account and birthday only', () {
    final link = _link();
    final sameLinkName = paymentLinkClaimWalletDirectoryName(link);
    final differentSecretName = paymentLinkClaimWalletDirectoryName(
      VizorPaymentLink(
        network: link.network,
        address: link.address,
        amountZatoshi: link.amountZatoshi,
        mnemonic:
            'legal winner thank year wave sausage worth useful legal winner thank yellow',
        birthdayHeight: link.birthdayHeight,
        label: link.label,
        createdAt: link.createdAt,
      ),
    );
    final differentBirthdayName = paymentLinkClaimWalletDirectoryName(
      VizorPaymentLink(
        network: link.network,
        address: link.address,
        amountZatoshi: link.amountZatoshi,
        mnemonic: link.mnemonic,
        birthdayHeight: link.birthdayHeight - 1,
        label: link.label,
        createdAt: link.createdAt,
      ),
    );
    final differentSharePayloadName = paymentLinkClaimWalletDirectoryName(
      VizorPaymentLink(
        network: link.network,
        address: link.address,
        amountZatoshi: link.amountZatoshi + BigInt.one,
        mnemonic: link.mnemonic,
        birthdayHeight: link.birthdayHeight,
        label: '${link.label} updated',
        createdAt: link.createdAt.add(const Duration(seconds: 1)),
        presentation: const PaymentLinkPresentation(message: 'Updated'),
      ),
    );

    expect(paymentLinkClaimWalletDirectoryName(link), sameLinkName);
    expect(differentSecretName, isNot(sameLinkName));
    expect(differentBirthdayName, isNot(sameLinkName));
    expect(differentSharePayloadName, sameLinkName);
    expect(sameLinkName, isNot(contains(link.address)));
    expect(sameLinkName, isNot(contains('abandon')));
  });

  test('claim wallet directory name carries the link network', () {
    final mainName = paymentLinkClaimWalletDirectoryName(_link());
    final regtestName = paymentLinkClaimWalletDirectoryName(
      VizorPaymentLink(
        network: 'regtest',
        address: _link().address,
        amountZatoshi: _link().amountZatoshi,
        mnemonic: _link().mnemonic,
        birthdayHeight: _link().birthdayHeight,
        label: _link().label,
        createdAt: _link().createdAt,
      ),
    );

    expect(
      mainName,
      matches(
        RegExp('^${kPaymentLinkClaimWalletDirectoryPrefix}main_[0-9a-f]{64}\$'),
      ),
    );
    expect(
      regtestName,
      matches(
        RegExp(
          '^${kPaymentLinkClaimWalletDirectoryPrefix}regtest_[0-9a-f]{64}\$',
        ),
      ),
    );
    expect(regtestName, isNot(mainName));
  });

  test(
    'hardware funding is rejected before creating a recovery draft',
    () async {
      final storage = _RecordingPaymentLinkRecoveryStorage();
      final container = ProviderContainer(
        overrides: [
          accountProvider.overrideWith(_HardwareAccountNotifier.new),
          rpcEndpointProvider.overrideWith(_ClaimDestinationRpcNotifier.new),
          paymentLinkRecoveryStoreProvider.overrideWithValue(
            PaymentLinkRecoveryStore(storage),
          ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(accountProvider.future);

      await expectLater(
        container
            .read(paymentLinkServiceProvider)
            .createFundedLink(
              amountZatoshi: BigInt.from(100000),
              sourceAccountUuid: 'hardware-account',
            ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'Keystone payment links require the hardware signing flow.',
          ),
        ),
      );
      expect(storage.writeCount, 0);
    },
  );

  test('batch funding after an account switch is a pre-submission failure '
      'that drops the drafts', () async {
    final store = PaymentLinkRecoveryStore(_FakePaymentLinkRecoveryStorage());
    final container = ProviderContainer(
      overrides: [
        accountProvider.overrideWith(_HardwareAccountNotifier.new),
        rpcEndpointProvider.overrideWith(_ClaimDestinationRpcNotifier.new),
        paymentLinkRecoveryStoreProvider.overrideWithValue(store),
      ],
    );
    addTearDown(container.dispose);
    await container.read(accountProvider.future);
    final links = [
      for (final address in ['u1batchcardone', 'u1batchcardtwo'])
        VizorPaymentLink(
          network: 'main',
          address: address,
          amountZatoshi: BigInt.from(100000),
          mnemonic: _link().mnemonic,
          birthdayHeight: 3_456_789,
          label: 'Payment link',
          createdAt: DateTime.utc(2026, 8, 5, 12),
        ),
    ];
    await store.saveBatchDrafts(
      batchId: 'batch-1',
      links: links,
      sourceAccountUuid: 'account-1',
      claimFeeReserveZatoshi: BigInt.from(10000),
    );

    await expectLater(
      container
          .read(paymentLinkBatchOperationsProvider)
          .fundBatch(
            PaymentLinkBatchDraft(
              id: 'batch-1',
              links: links,
              quote: PaymentLinkBatchQuote(
                sourceAccountUuid: 'account-1',
                count: 2,
                recipientAmountZatoshi: BigInt.from(100000),
                fundingFeeZatoshi: BigInt.from(15000),
              ),
            ),
          ),
      // Not an uncertain broadcast: nothing was proposed.
      throwsA(isA<PaymentLinkBatchPreSubmissionFailure>()),
    );
    expect(await store.load(), isEmpty);
  });

  test('a quiesced reset stops a pending claim from being retained', () async {
    final storage = _PaymentLinkServiceReceivedStorage();
    final container = ProviderContainer(
      overrides: [
        appSecurityProvider.overrideWith(_UnlockedSecurityNotifier.new),
        accountProvider.overrideWith(_ClaimDestinationAccountNotifier.new),
        rpcEndpointProvider.overrideWith(_ClaimDestinationRpcNotifier.new),
        paymentLinkClaimRecoveryRunnerProvider.overrideWithValue(
          () async => const [],
        ),
        paymentLinkReceivedStoreProvider.overrideWithValue(
          PaymentLinkReceivedStore(storage),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.read(paymentLinkClaimCoordinatorProvider);
    await container
        .read(paymentLinkClaimLifecycleRegistryProvider)
        .quiesceAndDrain();

    await container
        .read(paymentLinkServiceProvider)
        .retainPendingClaim(_claimSession());

    expect(storage.value, isNull);
  });
}

String _reverseHexBytes(String hex) {
  final bytes = [
    for (var index = 0; index < hex.length; index += 2)
      hex.substring(index, index + 2),
  ];
  return bytes.reversed.join();
}

class _UnlockedSecurityNotifier extends AppSecurityNotifier {
  @override
  AppSecurityState build() =>
      const AppSecurityState(isPasswordConfigured: true, isUnlocked: true);
}

PaymentLinkClaimSession _claimSession() {
  final link = _link();
  return PaymentLinkClaimSession(
    link: link,
    destinationAddress: 'u1receiver',
    destinationAccountUuid: 'account-1',
    directory: Directory('/tmp/vizor-payment-link-service-test'),
    dbPath: '/tmp/vizor-payment-link-service-test/wallet.db',
    accountUuid: 'payment-link-account',
    totalZatoshi: link.amountZatoshi,
    claimableZatoshi: link.amountZatoshi,
    feeZatoshi: BigInt.from(10000),
  );
}

class _PaymentLinkServiceReceivedStorage implements PaymentLinkReceivedStorage {
  String? value;

  @override
  Future<void> delete() async => value = null;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String nextValue) async => value = nextValue;
}

class _HardwareAccountNotifier extends AccountNotifier {
  @override
  AccountState build() => const AccountState(
    accounts: [
      AccountInfo(
        uuid: 'hardware-account',
        name: 'Keystone',
        order: 0,
        isHardware: true,
      ),
    ],
    activeAccountUuid: 'hardware-account',
    activeAddress: 'u1hardwareaddress',
  );
}

class _FakePaymentLinkRecoveryStorage implements PaymentLinkRecoveryStorage {
  String? value;

  @override
  Future<void> delete() async => value = null;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(
    String nextValue, {
    void Function()? validateBeforeWrite,
  }) async {
    validateBeforeWrite?.call();
    value = nextValue;
  }
}

class _RecordingPaymentLinkRecoveryStorage
    implements PaymentLinkRecoveryStorage {
  int writeCount = 0;

  @override
  Future<void> delete() async {}

  @override
  Future<String?> read() async => null;

  @override
  Future<void> write(
    String value, {
    void Function()? validateBeforeWrite,
  }) async {
    validateBeforeWrite?.call();
    writeCount += 1;
  }
}

// Frozen pre-v2 directory for _link(), computed with the address in the hash.
const _legacyClaimDirectory =
    'payment_link_claim_main_'
    'df3533c3dc54740770e230053a1f1962724f8653ec41b84e4d53164d46733494';

const _sendHoldRefusal =
    "Transactions can't be sent this close to the network upgrade. "
    'Try again after it activates.';

VizorPaymentLink _link() {
  return VizorPaymentLink(
    network: 'main',
    address: 'u1paymentlinkaddress',
    presentation: const PaymentLinkPresentation(
      fiatSnapshot: PaymentLinkFiatSnapshot(amount: 0.1),
    ),
    amountZatoshi: BigInt.from(100000),
    mnemonic:
        'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about',
    birthdayHeight: 3_456_789,
    label: 'Payment link',
    createdAt: DateTime.utc(2026, 8, 5, 12),
  );
}

rust_sync.TransactionInfo _transaction({
  required String txid,
  required String txKind,
  int minedHeight = 0,
  bool expiredUnmined = false,
  int accountBalanceDelta = 1,
  int blockTime = 0,
}) {
  return rust_sync.TransactionInfo(
    txidHex: txid,
    minedHeight: BigInt.from(minedHeight),
    expiredUnmined: expiredUnmined,
    accountBalanceDelta: accountBalanceDelta,
    fee: BigInt.zero,
    feeState: rust_sync.TransactionFeeState.notApplicable,
    detailsComplete: true,
    provisional: false,
    amountIncludesFee: false,
    blockTime: BigInt.from(blockTime),
    isTransparent: false,
    txKind: txKind,
    displayAmount: BigInt.one,
    displayPool: 'shielded',
    createdTime: BigInt.zero,
  );
}

// Stop at the first spend-preparation boundary: these tests exercise the real
// prepareClaim destination lookup without creating a claim wallet or syncing.
class _DestinationValidated implements Exception {}

class _ClaimDestinationRustApi implements RustLibApi {
  int feePolicyRate = 5000;
  bool newKeys = false;
  int fundingFee = 0;

  /// The fee of every estimate after the first, if it differs.
  int? largerFundingFee;
  final estimatedAmounts = <BigInt>[];

  @override
  Future<BigInt> crateApiSyncEstimateFee({
    required String dbPath,
    required String network,
    required String accountUuid,
    required String toAddress,
    required BigInt amountZatoshi,
    String? memo,
    String? fundingPool,
  }) async {
    estimatedAmounts.add(amountZatoshi);
    final later = estimatedAmounts.length > 1 ? largerFundingFee : null;
    return BigInt.from(later ?? fundingFee);
  }

  @override
  Future<rust_sync.WalletFeePolicy> crateApiSyncGetWalletFeePolicy({
    required String dbPath,
    required String network,
  }) async => rust_sync.WalletFeePolicy(
    targetHeight: 3500001,
    marginalFeeZatoshi: BigInt.from(feePolicyRate),
    minimumFeeZatoshi: BigInt.from(newKeys ? 64000 : 2 * feePolicyRate),
    newKeys: newKeys,
  );

  final requestedAccounts = <String>[];
  Object? proposeBatchError;
  final validatedAddresses = <String>[];
  var lookupStarted = Completer<void>();
  Completer<String>? lookupGate;
  int failures = 0;
  bool poolFixture = false;
  bool emptyClaimWallet = false;
  List<String> localClaimTxids = [];
  List<String> conflictedTxids = [];
  List<rust_sync.TransactionInfo>? claimHistory;
  List<rust_sync.TransactionInfo>? recipientHistory;
  String? detailActivityPool;
  Set<String> failingDetailTxids = {};
  int detailLookups = 0;
  Completer<rust_sync.SendMaxEstimateResult>? estimateGate;
  var estimateStarted = Completer<void>();
  Completer<void>? syncGate;
  var syncStarted = Completer<void>();
  int? observedConfirmations;
  final unreadableClaims = <String>{};
  int claimCheckCalls = 0;
  int claimSyncCalls = 0;
  List<bool> claimSyncModes = [];
  final cancelledClaimSyncs = <String>[];
  final claimSyncDbPaths = <String>[];
  final validGiftAddresses = <String>{};
  int giftVariantLookups = 0;

  @override
  Future<rust_sync.ProposalResult> crateApiSyncProposePaymentLinkBatch({
    required String dbPath,
    required String network,
    required String accountUuid,
    required String sendFlowId,
    required List<String> addresses,
    required BigInt amountZatoshi,
  }) async => throw proposeBatchError ?? UnimplementedError();

  @override
  Future<rust_sync.SendMaxEstimateResult>
  crateApiSyncEstimatePaymentLinkClaimMax({
    required String dbPath,
    required String network,
    required String accountUuid,
    required String toAddress,
  }) {
    if (emptyClaimWallet) {
      return Future.error(StateError('Insufficient balance'));
    }
    estimateStarted.complete();
    return estimateGate!.future;
  }

  @override
  Future<BigInt> crateApiWalletGetLatestBlockHeight({
    required String lightwalletdUrl,
    required String network,
  }) async => BigInt.from(_link().birthdayHeight + 1);

  @override
  Future<rust_sync.WalletBalance> crateApiSyncGetBalance({
    required String dbPath,
    required String network,
    required String accountUuid,
  }) async => rust_sync.WalletBalance(
    transparentAuthority: rust_sync.TransparentBalanceAuthority.current,
    availability: rust_sync.WalletBalanceAvailability.available,
    transparentPrivate: false,
    transparent: BigInt.zero,
    sapling: BigInt.zero,
    orchard: BigInt.zero,
    ironwood: BigInt.zero,
    transparentLocked: BigInt.zero,
    saplingLocked: BigInt.zero,
    orchardLocked: BigInt.zero,
    ironwoodLocked: BigInt.zero,
    transparentPending: BigInt.zero,
    saplingPending: BigInt.zero,
    orchardPending: BigInt.zero,
    ironwoodPending: BigInt.zero,
    changePendingConfirmation: BigInt.zero,
    pendingSpendable: const [],
    pendingSpendableTipHeight: 0,
    valuePendingSpendability: BigInt.zero,
    uneconomicValue: BigInt.zero,
    spendable: BigInt.zero,
    locked: BigInt.zero,
    total: BigInt.zero,
  );

  @override
  Future<List<rust_wallet.AccountInfo>> crateApiWalletListAccounts({
    required String dbPath,
    required String network,
  }) async {
    if (!poolFixture) return [];
    final isClaimWallet =
        dbPath.contains(paymentLinkClaimWalletDirectoryName(_link())) ||
        dbPath.contains(_legacyClaimDirectory);
    return [
      rust_wallet.AccountInfo(
        uuid: isClaimWallet ? 'claim-wallet' : 'receiver',
        birthdayHeight: 0,
        name: 'Test',
        isSeedAnchor: true,
        isHardware: false,
      ),
    ];
  }

  @override
  Future<rust_sync.PaymentLinkSpendEvidence>
  crateApiSyncGetPaymentLinkSpendEvidence({
    required String dbPath,
    required String accountUuid,
    required String claimTxids,
  }) async => rust_sync.PaymentLinkSpendEvidence(
    allFundsSpentElsewhere: false,
    conflictedTxids: conflictedTxids,
    localClaimTxids: localClaimTxids,
    verifiedHeight: BigInt.from(100),
  );

  @override
  void crateApiSyncCancelPaymentLinkClaimSync({required String claimId}) {
    cancelledClaimSyncs.add(claimId);
  }

  @override
  Future<int?> crateApiSyncGetPaymentLinkClaimConfirmations({
    required String dbPath,
    required String claimTxids,
  }) async {
    if (unreadableClaims.contains(claimTxids)) {
      throw StateError('Unreadable retained DB');
    }
    return observedConfirmations; // null preserves deliberate legacy fixtures.
  }

  @override
  Stream<rust_sync.ApiGiftCardCheckProgress>
  crateApiSyncRunPaymentLinkClaimCheck({
    required bool allowResubmit,
    required String claimId,
    required String dbPath,
    required String lightwalletdUrl,
    required List<String> fallbackUrls,
    required String network,
  }) async* {
    claimCheckCalls++;
    if (!syncStarted.isCompleted) syncStarted.complete();
    await syncGate?.future;
    yield rust_sync.ApiGiftCardCheckProgress(
      phase: 'complete',
      completed: BigInt.one,
      total: BigInt.one,
      fundingHeight: 0,
      checkedHeight: _link().birthdayHeight + 1,
      totalZatoshi: BigInt.zero,
      unspentZatoshi: BigInt.zero,
      complete: true,
    );
  }

  @override
  Future<void> crateApiSyncRunPaymentLinkClaimSync({
    required bool allowResubmit,
    required String claimId,
    required String dbPath,
    required String lightwalletdUrl,
    required String network,
  }) async {
    if (!poolFixture) throw StateError('Unexpected claim sync');
    claimSyncCalls++;
    claimSyncModes.add(allowResubmit);
    claimSyncDbPaths.add(dbPath);
    if (!syncStarted.isCompleted) syncStarted.complete();
    await syncGate?.future;
  }

  @override
  Future<List<rust_sync.TransactionInfo>>
  crateApiSyncGetTransactionRowsForTxids({
    required String dbPath,
    required String network,
    required String accountUuid,
    required List<String> txidHexes,
  }) async => (await crateApiSyncGetTransactionHistory(
    dbPath: dbPath,
    network: network,
    accountUuid: accountUuid,
  )).where((row) => txidHexes.contains(row.txidHex)).toList();

  @override
  Future<List<rust_sync.TransactionInfo>> crateApiSyncGetTransactionHistory({
    required String dbPath,
    required String network,
    required String accountUuid,
    int? limit,
  }) async {
    if (!poolFixture) throw StateError('Unexpected history lookup');
    final isClaimWallet = accountUuid == 'claim-wallet';
    if (isClaimWallet && claimHistory != null) return claimHistory!;
    if (!isClaimWallet && recipientHistory != null) return recipientHistory!;
    return [
      for (final txid in isClaimWallet ? localClaimTxids : ['a', 'b'])
        _transaction(
          txid: txid,
          txKind: isClaimWallet ? 'sent' : 'received',
          minedHeight: 100,
        ),
    ];
  }

  @override
  Future<rust_sync.TransactionDetail> crateApiSyncGetTransactionDetail({
    required String dbPath,
    required String network,
    required String accountUuid,
    required String txidHex,
    required String txKind,
  }) async {
    if (!poolFixture) throw StateError('Unexpected detail lookup');
    detailLookups++;
    if (failingDetailTxids.contains(txidHex)) {
      throw StateError('Detail unavailable');
    }
    return rust_sync.TransactionDetail(
      transparentOmissions: const [],
      txidHex: txidHex,
      detailsComplete: true,
      provisional: false,
      txKind: txKind,
      outputs: [
        rust_sync.TransactionDetailOutput(
          usesOrchardReceiver: false,
          address: 'u1receiveraddress',
          amountZatoshi: BigInt.from(50000),
          pool: 'ironwood',
          activityPool: detailActivityPool,
        ),
      ],
      transparentRecipients: const [],
    );
  }

  @override
  Future<void> crateApiVotingResetVotingSessionState({
    required String dbPath,
    required String accountUuid,
    String? roundId,
  }) async {}

  void reset() {
    claimWalletAddress = _link().address;
    requestedAccounts.clear();
    proposeBatchError = null;
    cancelledClaimSyncs.clear();
    validatedAddresses.clear();
    lookupStarted = Completer<void>();
    lookupGate = null;
    failures = 0;
    poolFixture = false;
    emptyClaimWallet = false;
    localClaimTxids = [];
    conflictedTxids = [];
    claimHistory = null;
    recipientHistory = null;
    detailActivityPool = null;
    failingDetailTxids = {};
    detailLookups = 0;
    estimateGate = null;
    estimateStarted = Completer<void>();
    syncGate = null;
    syncStarted = Completer<void>();
    observedConfirmations = null;
    unreadableClaims.clear();
    claimCheckCalls = 0;
    claimSyncCalls = 0;
    claimSyncModes = [];
    claimSyncDbPaths.clear();
    giftVariantLookups = 0;
    validGiftAddresses
      ..clear()
      ..add(_link().address);
  }

  @override
  Future<List<String>> crateApiWalletGetGiftAddressVariants({
    required String mnemonic,
    required String network,
  }) async {
    giftVariantLookups++;
    if (mnemonic != _link().mnemonic || network != _link().network) {
      throw StateError('Gift address mismatch');
    }
    return validGiftAddresses.toList();
  }

  @override
  Future<void> crateApiWalletValidateGiftAddress({
    required String mnemonic,
    required String network,
    required String address,
  }) async {
    if (mnemonic != _link().mnemonic ||
        network != _link().network ||
        !validGiftAddresses.contains(address)) {
      throw StateError('Gift address mismatch');
    }
  }

  String claimWalletAddress = _link().address;

  @override
  Future<bool> crateApiWalletGiftCardWalletNeedsReimport({
    required String dbPath,
    required String network,
    required String accountUuid,
  }) async => false;

  @override
  Future<String> crateApiWalletGetUnifiedAddress({
    required String dbPath,
    required String network,
    String? accountUuid,
  }) async {
    if (accountUuid == 'claim-wallet') return claimWalletAddress;
    requestedAccounts.add(accountUuid!);
    if (!lookupStarted.isCompleted) lookupStarted.complete();
    if (failures > 0) {
      failures--;
      throw StateError('transient address lookup failure');
    }
    return lookupGate?.future ?? Future.value('u1${accountUuid}address');
  }

  @override
  Future<rust_sync.AddressValidationResult> crateApiSyncValidateAddress({
    required String address,
    required String network,
  }) async {
    validatedAddresses.add(address);
    throw _DestinationValidated();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ClaimDestinationAccountNotifier extends AccountNotifier {
  @override
  AccountState build() => const AccountState();

  void select(String uuid, String? address) {
    state = AsyncData(
      AccountState(activeAccountUuid: uuid, activeAddress: address),
    );
  }
}

class _ClaimDestinationRpcNotifier extends RpcEndpointNotifier {
  @override
  RpcEndpointConfig build() => const RpcEndpointConfig(
    networkName: 'main',
    lightwalletdUrl: 'https://example.invalid:9067',
  );
}

class _ClaimPreviewMarketData extends ZecHomeMarketDataNotifier {
  @override
  ZecHomeMarketDataState build() =>
      const ZecHomeMarketDataState(isLoading: true);

  void setPrice(double? price, {DateTime? fetchedAt}) {
    final data = price == null ? null : ZecMarketData(usdPrice: price);
    state = ZecHomeMarketDataState(
      displayData: data,
      liveData: data,
      fetchedAt: fetchedAt ?? DateTime.now(),
    );
  }
}

class _ClaimMarketDataSource implements ZecMarketDataSource {
  double? price;
  bool throwOnFetch = false;
  Completer<ZecMarketData?>? pending;
  int calls = 0;

  @override
  Future<ZecMarketData?> fetchMarketData() async {
    calls++;
    if (pending != null) return pending!.future;
    if (throwOnFetch) throw StateError('price unavailable');
    return price == null ? null : ZecMarketData(usdPrice: price!);
  }
}

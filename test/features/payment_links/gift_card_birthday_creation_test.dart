import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/features/payment_links/models/vizor_payment_link.dart';
import 'package:zcash_wallet/src/features/payment_links/providers/gift_card_tracking_provider.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_received_store.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_recovery_reconciler.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_recovery_store.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_service.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/network_privacy_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/rust/api/wallet.dart' as rust_wallet;
import 'package:zcash_wallet/src/rust/frb_generated.dart';

// Public BIP-39 vector. No production storage, native wallet or network is used.
const mnemonic =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final api = MockApi();
  setUpAll(() => RustLib.initMock(api: api));
  tearDownAll(RustLib.dispose);
  setUp(() {
    api.generated = 0;
    api.gate = null;
  });

  for (final path in ['software', 'hardware draft', 'batch']) {
    test(
      '$path rejects a failed verification before generating or saving a card',
      () async {
        final h = Harness(
          () async => throw StateError('no independent agreement'),
        );
        await h.container.read(accountProvider.future);
        final service = h.container.read(h.provider);
        final Future<Object?> operation;
        switch (path) {
          case 'software':
            operation = service.createFundedLink(
              amountZatoshi: BigInt.from(1000000),
              sourceAccountUuid: 'source',
            );
          case 'hardware draft':
            operation = service.createFundingDraft(
              amountZatoshi: BigInt.from(1000000),
              sourceAccountUuid: 'source',
            );
          default:
            operation = service.prepareBatch(
              count: 2,
              amountZatoshi: BigInt.from(1000000),
              sourceAccountUuid: 'source',
              presentation: const PaymentLinkPresentation(),
            );
        }
        await expectLater(operation, throwsStateError);
        expect(api.generated, 0);
        expect(h.memory.value, isNull);
      },
    );
  }

  test(
    'verified birthday is preserved by the real draft/store/v3 path',
    () async {
      final h = Harness(() async => 3620244);
      final link = await h.container
          .read(h.provider)
          .createFundingDraft(
            amountZatoshi: BigInt.from(1000000),
            sourceAccountUuid: 'source',
          );
      final saved = (await h.store.load()).single;
      expect(link.birthdayHeight, 3620244);
      expect(saved.link.birthdayHeight, 3620244);
      expect(
        VizorPaymentLink.parse(
          saved.link.toShareUri().toString(),
        ).birthdayHeight,
        3620244,
      );
      expect(api.generated, 1);
    },
  );

  test(
    'Custom raw tip is preserved by the real getter/draft/store/v3 path',
    () async {
      final reads = <(String, String)>[];
      final h = Harness(
        null,
        config: customEndpoint,
        readHeight: (url, network) async {
          reads.add((url, network));
          return BigInt.from(908431);
        },
      );
      final link = await h.container
          .read(h.provider)
          .createFundingDraft(
            amountZatoshi: BigInt.from(1000000),
            sourceAccountUuid: 'source',
          );
      final saved = (await h.store.load()).single;
      expect(link.birthdayHeight, 908431);
      expect(saved.link.birthdayHeight, 908431);
      expect(
        VizorPaymentLink.parse(
          saved.link.toShareUri().toString(),
        ).birthdayHeight,
        908431,
      );
      expect(reads, [(customEndpoint.normalizedLightwalletdUrl, 'main')]);
      expect(api.generated, 1);
    },
  );

  for (final path in ['software', 'hardware draft', 'batch']) {
    test(
      '$path stops before secrets or persistence when Custom is unavailable',
      () async {
        final reads = <(String, String)>[];
        final h = Harness(
          null,
          config: customEndpoint,
          readHeight: (url, network) async {
            reads.add((url, network));
            throw TimeoutException('custom unavailable');
          },
        );
        await h.container.read(accountProvider.future);
        final service = h.container.read(h.provider);
        final Future<Object?> operation;
        switch (path) {
          case 'software':
            operation = service.createFundedLink(
              amountZatoshi: BigInt.from(1000000),
              sourceAccountUuid: 'source',
            );
          case 'hardware draft':
            operation = service.createFundingDraft(
              amountZatoshi: BigInt.from(1000000),
              sourceAccountUuid: 'source',
            );
          default:
            operation = service.prepareBatch(
              count: 2,
              amountZatoshi: BigInt.from(1000000),
              sourceAccountUuid: 'source',
              presentation: const PaymentLinkPresentation(),
            );
        }
        await expectLater(operation, throwsA(isA<TimeoutException>()));
        expect(reads, [(customEndpoint.normalizedLightwalletdUrl, 'main')]);
        expect(api.generated, 0);
        expect(h.memory.value, isNull);
      },
    );
  }

  test(
    'revocation during native account generation prevents persistence',
    () async {
      final h = Harness(() async => 3620244);
      api.gate = Completer<void>();
      final result = h.container
          .read(h.provider)
          .createFundingDraft(
            amountZatoshi: BigInt.from(1000000),
            sourceAccountUuid: 'source',
          );
      final checked = expectLater(result, throwsStateError);
      while (api.generated == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      h.failover.epoch++;
      api.gate!.complete();
      await checked;
      expect(h.memory.value, isNull);
    },
  );
}

class Harness {
  Harness(
    Future<int> Function()? birthday, {
    RpcEndpointConfig config = endpoint,
    RpcEndpointLatestBlockHeightGetter? readHeight,
  }) {
    failover = Failover();
    store = PaymentLinkRecoveryStore(memory);
    final received = PaymentLinkReceivedStore(Memory());
    final reconciler = PaymentLinkRecoveryReconciler(
      store,
      loadCurrentHeight: () async => throw StateError('unexpected recovery'),
      loadScannedHeight: () async => throw StateError('unexpected recovery'),
      loadTransactionsByAccount: (_) async =>
          throw StateError('unexpected recovery'),
      loadLinkFundingHistory: (_) async =>
          throw StateError('unexpected recovery'),
    );
    provider = Provider<PaymentLinkService>(
      (ref) => Service(ref, store, received, reconciler),
    );
    container = ProviderContainer(
      overrides: [
        rpcEndpointProvider.overrideWith(() => Endpoint(config)),
        networkPrivacyProvider.overrideWith(Privacy.new),
        appSecurityProvider.overrideWith(Security.new),
        if (readHeight != null)
          rpcEndpointFailoverLatestBlockHeightGetterProvider.overrideWithValue(
            readHeight,
          ),
        rpcEndpointFailoverProvider.overrideWith(() => failover),
        accountProvider.overrideWith(Accounts.new),
        if (birthday != null)
          giftCardFundingBirthdayGetterProvider.overrideWith(
            (ref) => () async {
              final owner = ref.read(rpcEndpointFailoverProvider.notifier);
              final epoch = owner.giftCardBirthdayEpoch;
              final height = await birthday();
              return GiftCardFundingBirthday(
                height: height,
                requireCurrent: () => owner.requireGiftCardBirthdayCurrent(
                  epoch,
                  network: config.networkName,
                ),
              );
            },
          ),
        giftCardTrackingServiceProvider.overrideWith(
          (ref) => throw StateError('observer disabled'),
        ),
      ],
    );
    addTearDown(container.dispose);
  }
  final memory = Memory();
  late final Failover failover;
  late final PaymentLinkRecoveryStore store;
  late final Provider<PaymentLinkService> provider;
  late final ProviderContainer container;
}

class Service extends PaymentLinkService {
  Service(super.ref, super.store, super.received, super.reconciler);
  @override
  Future<rust_sync.WalletFeePolicy> fundingPolicy({String? network}) async =>
      rust_sync.WalletFeePolicy(
        targetHeight: 3500001,
        marginalFeeZatoshi: BigInt.from(5000),
        minimumFeeZatoshi: BigInt.from(10000),
        newKeys: false,
      );
}

class Memory implements PaymentLinkRecoveryStorage, PaymentLinkReceivedStorage {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(
    String next, {
    void Function()? validateBeforeWrite,
  }) async {
    validateBeforeWrite?.call();
    value = next;
  }

  @override
  Future<void> delete() async {
    value = null;
  }
}

const endpoint = RpcEndpointConfig(
  networkName: 'main',
  lightwalletdUrl: 'https://synthetic.invalid:443',
);

const customEndpoint = RpcEndpointConfig(
  networkName: 'main',
  lightwalletdUrl: 'https://private.invalid:443',
  presetId: kCustomRpcEndpointPresetId,
);

class Endpoint extends RpcEndpointNotifier {
  Endpoint(this.config);
  final RpcEndpointConfig config;
  @override
  RpcEndpointConfig build() => config;
}

class Privacy extends NetworkPrivacyNotifier {
  @override
  NetworkPrivacyState build() => const NetworkPrivacyState.off();
}

class Security extends AppSecurityNotifier {
  @override
  AppSecurityState build() =>
      const AppSecurityState(isPasswordConfigured: false, isUnlocked: false);
}

class Failover extends RpcEndpointFailoverNotifier {
  int epoch = 0;
  @override
  int get giftCardBirthdayEpoch => epoch;
  @override
  void requireGiftCardBirthdayCurrent(int expected, {required String network}) {
    if (expected != epoch) throw StateError('creation revoked');
  }
}

class Accounts extends AccountNotifier {
  @override
  AccountState build() => const AccountState(
    accounts: [AccountInfo(uuid: 'source', name: 'Test', order: 0)],
    activeAccountUuid: 'source',
  );
}

class MockApi implements RustLibApi {
  int generated = 0;
  Completer<void>? gate;
  @override
  Future<rust_wallet.GeneratedSoftwareAccount>
  crateApiWalletGenerateSoftwareAccount({
    required String network,
    required bool newKeys,
  }) async {
    generated++;
    await gate?.future;
    return const rust_wallet.GeneratedSoftwareAccount(
      mnemonic: mnemonic,
      unifiedAddress: 'synthetic-gift-address',
    );
  }

  @override
  Uint8List crateApiWalletGiftMnemonicToEntropy({required String mnemonic}) =>
      Uint8List(16);
  @override
  String crateApiWalletGiftMnemonicFromEntropy({required List<int> entropy}) =>
      mnemonic;
  @override
  Future<void> crateApiWalletValidateGiftAddress({
    required String mnemonic,
    required String network,
    required String address,
  }) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

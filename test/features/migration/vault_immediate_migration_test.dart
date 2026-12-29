import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import 'package:zcash_wallet/src/features/migration/services/ironwood_migration_operation_registry.dart';
import 'package:zcash_wallet/src/features/migration/services/ironwood_migration_service.dart';
import 'package:zcash_wallet/src/features/migration/services/vault_immediate_migration.dart';
import 'package:zcash_wallet/src/features/send/widgets/vault_sign_dialog.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/rust/api/vault_send.dart';
import 'package:zcash_wallet/src/rust/wallet/vault/qr_transport.dart';

void main() {
  late IronwoodMigrationOperationRegistry registry;
  late StreamController<rust_sync.KeystoneMigrationProofStatus> proofs;
  late List<String> polled;

  IronwoodMigrationService service([VaultPayment? prepared]) => _Service(
    prepared,
    getWalletDbPath: () async => '/tmp/wallet.db',
    getStatus: ({required dbPath, required network, required accountUuid}) =>
        throw UnimplementedError(),
    getPrivatePlan:
        ({required dbPath, required network, required accountUuid}) =>
            throw UnimplementedError(),
    secureStore: AppSecureStore.testing(storage: const FlutterSecureStorage()),
    getEndpoint: () => const RpcEndpointConfig(
      networkName: 'test',
      lightwalletdUrl: 'https://lwd.example:443',
    ),
    operationRegistry: registry,
    getKeystoneProofStatus: ({required requestId}) async {
      polled.add(requestId);
      return proofs.stream.first;
    },
  );

  setUp(() {
    registry = IronwoodMigrationOperationRegistry();
    proofs = StreamController.broadcast();
    polled = [];
  });

  rust_sync.KeystoneMigrationProofStatus status({required bool ready}) =>
      rust_sync.KeystoneMigrationProofStatus(
        readyCount: ready ? 1 : 0,
        totalCount: 1,
        isReady: ready,
        isFailed: false,
      );

  test(
    'waiting for Vault migration proofs leaves the account queue free',
    () async {
      final payment = _Payment();
      final completing = service().completeVaultImmediateMigration(
        accountUuid: 'vault-account',
        payment: payment,
        proofPollInterval: Duration.zero,
      );
      await pumpEventQueue();
      expect(polled, ['request-1']);
      // Deletion and status reads take the same queue; it is not held.
      final other = await registry.run(
        network: 'test',
        accountUuid: 'vault-account',
        operation: () async => 'status',
      );
      expect(other, 'status');
      expect(payment.completions, 0);
      proofs.add(status(ready: false));
      await pumpEventQueue();
      proofs.add(status(ready: true));
      final result = await completing;
      expect(result.status, 'broadcasting');
      expect(payment.completions, 1);
    },
  );

  test('a Vault migration release runs in the account queue', () async {
    final payment = _Payment();
    final gate = Completer<void>();
    final running = registry.run(
      network: 'test',
      accountUuid: 'vault-account',
      operation: () => gate.future,
    );
    final releasing = service().discardVaultImmediateMigration(
      accountUuid: 'vault-account',
      payment: payment,
    );
    await pumpEventQueue();
    expect(payment.cancels, 0);
    gate.complete();
    await running;
    await releasing;
    expect(payment.cancels, 1);
  });

  testWidgets('a failed Vault migration cancel is surfaced', (tester) async {
    final payment = _Payment()..cancelFails = true;
    late WidgetRef widgetRef;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ironwoodMigrationServiceProvider.overrideWithValue(service(payment)),
          vaultSignerProvider.overrideWithValue((
            ref, {
            required accountUuid,
            required open,
            valid,
            guidance,
          }) async {
            // The user left the QR page after the request was prepared.
            await open(VaultRequestQrProfile.desktop);
            return null;
          }),
        ],
        child: Consumer(
          builder: (_, ref, _) {
            widgetRef = ref;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    Object? failure;
    await tester.runAsync(() async {
      try {
        await runVaultImmediateMigration(
          widgetRef,
          accountUuid: 'vault-account',
          plan: rust_sync.OrchardMigrationImmediatePlan(
            totalInputZatoshi: BigInt.from(100000),
            feeZatoshi: BigInt.from(1000),
            migratedZatoshi: BigInt.from(99000),
            inputNoteCount: 1,
          ),
        );
      } catch (error) {
        failure = error;
      }
    });
    expect(failure, isA<VaultMigrationCancelFailed>());
    expect(payment.cancels, 1);
  });
}

class _Service extends IronwoodMigrationService {
  _Service(
    this.prepared, {
    required super.getWalletDbPath,
    required super.getStatus,
    required super.getPrivatePlan,
    required super.secureStore,
    super.getEndpoint,
    super.operationRegistry,
    super.getKeystoneProofStatus,
  });

  final VaultPayment? prepared;

  @override
  Future<VaultPayment> prepareVaultImmediateMigration({
    required String accountUuid,
    required rust_sync.OrchardMigrationImmediatePlan approvedPlan,
    required VaultRequestQrProfile qrProfile,
  }) async => prepared!;
}

class _Payment implements VaultPayment {
  int completions = 0;
  int cancels = 0;
  bool cancelFails = false;

  @override
  String migrationRequestId() => 'request-1';

  @override
  Future<rust_sync.IronwoodMigrationResult> completeMigration({
    required String lightwalletdUrl,
  }) async {
    completions++;
    return rust_sync.IronwoodMigrationResult(
      txids: 'tx',
      status: 'broadcasting',
      broadcastedCount: 1,
      totalCount: 1,
      feeZatoshi: BigInt.from(1000),
      migratedZatoshi: BigInt.from(99000),
    );
  }

  @override
  Future<void> cancel() async {
    cancels++;
    if (cancelFails) throw 'Vault payment is busy';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

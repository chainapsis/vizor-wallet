// Run through scripts/vault-e2e/run.sh --vault-mode cli|gui. Real Wallet
// bindings, an isolated public Testnet fixture and a separate Vault signer.
// No Regtest account is relabelled and no public endpoint is contacted.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/rust/api/simple.dart' as simple;
import 'package:zcash_wallet/src/rust/api/sync.dart' as sync;
import 'package:zcash_wallet/src/rust/api/vault.dart';
import 'package:zcash_wallet/src/rust/api/vault_batch.dart';
import 'package:zcash_wallet/src/rust/api/vault_send.dart';
import 'package:zcash_wallet/src/rust/api/wallet.dart' as wallet;
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/rust/wallet/vault/qr_transport.dart';

import 'support/vault_peer.dart';

const _network = 'test';
const _fixture = 'wallet::vault::signing::round_plan::flutter_vault_fixture';

void main() {
  final scenario = Platform.environment['VIZOR_VAULT_CASE'];
  final mode = Platform.environment['VIZOR_VAULT_MODE'];
  test(
    'Vault simulator and Wallet FFI',
    () async {
      await RustLib.init(
        externalLibrary: ExternalLibrary.open(
          Platform.environment['VIZOR_WALLET_FFI']!,
        ),
      );
      addTearDown(RustLib.dispose);
      await simple.configureBonsaiTestnet(height: 4708038);
      await runVaultSimulatorTest(scenario!);
      debugPrint('[$mode] $scenario verified');
    },
    skip: scenario == null
        ? 'Run with scripts/vault-e2e/run.sh --vault-mode cli|gui'
        : false,
    timeout: const Timeout(Duration(minutes: 8)),
  );
}

Future<VaultAccountExport> _scan(
  List<Uint8List> frames, {
  required bool recover,
}) async {
  Future<VaultAccountScanResult> feed(String owner) async {
    VaultAccountScanResult? result;
    for (final frame in frames) {
      result = await receiveVaultAccountFrame(owner: owner, frame: frame);
      if (result.status != 'pending') break;
    }
    return result!;
  }

  if (recover) {
    final wrong = await openVaultAccountScan(walletNetwork: 'main');
    final refused = await feed(wrong);
    expect(refused.status, 'wrong_network');
    expect(refused.account == null, isTrue);
    expect((await feed(wrong)).status, 'closed');
    final cancelled = await openVaultAccountScan(walletNetwork: _network);
    final partial = await receiveVaultAccountFrame(
      owner: cancelled,
      frame: frames.first,
    );
    expect(partial.status, 'pending');
    expect(await closeVaultAccountScan(owner: cancelled), isTrue);
    expect((await feed(cancelled)).status, 'closed');
  }

  final owner = await openVaultAccountScan(walletNetwork: _network);
  try {
    final scanned = await feed(owner);
    expect(scanned.status, 'complete');
    return scanned.account!;
  } finally {
    await closeVaultAccountScan(owner: owner);
  }
}

Future<String> _import(
  VaultAccountExport account,
  String path,
  int birthday,
) async {
  final imported = await importVaultAccount(
    dbPath: path,
    walletNetwork: _network,
    name: 'Fixture Vault',
    canonicalBytes: account.canonicalBytes,
    birthdayHeight: BigInt.from(birthday),
  );
  final existing = await findExistingVaultAccount(
    dbPath: path,
    walletNetwork: _network,
    canonicalBytes: account.canonicalBytes,
  );
  expect(existing == imported.accountUuid, isTrue);
  expect(
    await vaultAccountIdentityMatches(
      dbPath: path,
      walletNetwork: _network,
      accountUuid: imported.accountUuid,
      accountIndex: account.accountIndex,
      ufvk: account.ufvk,
      seedFingerprint: account.seedFingerprint,
    ),
    isTrue,
  );
  return imported.accountUuid;
}

Future<void> runVaultSimulatorTest(String scenario) async {
  final pq = scenario == 'vault.bonsai' || scenario == 'vault.tex';
  final recovery = scenario == 'vault.recovery';
  var peer = await VaultPeer.open(pq: pq);
  final account = await _scan(await peer.account(), recover: recovery);
  expect(account.quantumSafeKeys > 0, pq);
  final fixture = await VaultPipe.start(
    'WALLET_TEST_BIN',
    ['--exact', _fixture, '--ignored', '--nocapture'],
    prefix: 'VAULT_FIXTURE ',
    environment: {'VIZOR_VAULT_CASE': scenario, 'RUST_MIN_STACK': '8388608'},
  );
  final db = await fixture.read();
  final path = db['path'] as String;
  final uuid = await _import(account, path, db['birthday'] as int);
  final funded = await fixture.exchange(account.canonicalBytes);
  if (scenario == 'vault.connect') {
    expect(funded['imported'], isTrue);
    final address = await wallet.getUnifiedAddress(
      dbPath: path,
      network: _network,
      accountUuid: uuid,
    );
    final displayed = await peer.verifyAddress(address);
    await peer.close();
    final checked = await fixture.exchange([address, displayed]);
    expect(checked['verified'], isTrue);
    await fixture.finish();
    return;
  }
  final url = funded['url'] as String;
  final endpoint = Uri.parse(url);
  expect(endpoint.scheme, 'http');
  expect(endpoint.host, '127.0.0.1');
  expect(endpoint.hasPort, isTrue);

  final tex = scenario == 'vault.tex';
  final gift = scenario == 'vault.gift-card';
  var recipient = funded['recipient'] as String;
  if (gift) {
    // As in PaymentLinkService._createFundingLink, generate a fresh bearer
    // account. Only the funding address enters the Vault proposal.
    final card = await wallet.generateSoftwareAccount(network: _network);
    recipient = card.unifiedAddress;
    await wallet.validateGiftAddress(
      mnemonic: card.mnemonic,
      network: _network,
      address: recipient,
    );
  }
  final amount = gift ? 50000 : 100000;
  const flow = 'vault-e2e';
  final proposal = await sync.proposeSend(
    dbPath: path,
    network: _network,
    accountUuid: uuid,
    sendFlowId: flow,
    toAddress: recipient,
    amountZatoshi: BigInt.from(amount),
    fundingPool: pq ? 'quantum_safe_only' : 'shielded_only',
  );
  final payment = await prepareVaultPayment(
    dbPath: path,
    network: _network,
    lightwalletdUrl: url,
    accountUuid: uuid,
    proposalId: proposal.proposalId,
    sendFlowId: flow,
    qrProfile: VaultRequestQrProfile.mobile,
  );
  addTearDown(payment.cancel);
  final plan = await payment.request();
  expect(plan.roundCount, 1);
  expect(plan.originalCount, tex ? 2 : 1);
  var transport = plan.transport;
  final layout = await transport.requestPlayback();
  final frames = [
    for (var index = 0; index < layout.frameCount; index++)
      await transport.requestFrame(index: index, lowDensity: false),
  ];
  // The fixture independently reassembles the outgoing QR bytes, checks
  // the account commitment and absence of the FVK, then returns the digest.
  final checked = await fixture.exchange(frames);
  Future<void> review() => peer.review(
    frames,
    digest: checked['digest'] as String,
    recipient: recipient,
    amount: amount,
    tex: tex,
  );
  if (recovery) {
    expect(frames.length, greaterThan(1));
    peer = await peer.cancelScan(frames);
    await review();
    await peer.reject();
    await transport.cancel();
    transport = (await payment.request()).transport;
    expect(
      listEquals(
        await transport.requestFrame(index: 0, lowDensity: false),
        frames.first,
      ),
      isTrue,
      reason: 'Rejecting a review must preserve the original request',
    );
  }
  await review();
  final response = await peer.approve();
  await peer.close();

  Future<Uint8List> scanResponse(VaultRoundTransport decoder) async {
    VaultRoundResponseProgress? result;
    for (final frame in response) {
      result = await decoder.receiveResponseFrame(frame: frame);
      if (result.response != null) break;
    }
    expect(result?.nativeReceipt, isFalse);
    return result!.response!;
  }

  var signed = await scanResponse(transport);
  if (recovery) {
    final invalid = Uint8List.fromList(signed);
    invalid.last ^= 1;
    await expectLater(
      payment.accept(transport: transport, response: invalid),
      throwsA(
        predicate(
          (e) => e.toString().contains(
            'Vault response does not match this payment',
          ),
        ),
      ),
    );
    await transport.cancel();
    transport = (await payment.request()).transport;
    signed = await scanResponse(transport);
  }
  expect(await payment.accept(transport: transport, response: signed), isTrue);
  await transport.cancel();
  final result = await payment.broadcast(lightwalletdUrl: url);
  expect(result.status, 'broadcasted');
  expect(result.broadcastedCount, tex ? 2 : 1);
  final verified = await fixture.exchange(result.txids.split(','));
  expect(verified['verified'], isTrue);
  await fixture.finish();
}

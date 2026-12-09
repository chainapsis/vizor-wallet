import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/privacy/privacy_mask.dart';
import 'package:zcash_wallet/src/features/address_book/models/address_book_contact.dart';
import 'package:zcash_wallet/src/features/settings/security_diagnostics/security_diagnostics_report.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

final _common = SupportDiagnosticsCommon(
  app: const SecurityDiagnosticsAppInfo(
    version: '0.0.68',
    buildNumber: 68,
    flavor: 'play',
    platform: 'android',
    osVersion: '16',
  ),
  install: null,
  network: const SupportDiagnosticsNetwork(
    networkName: 'main',
    serverPresetId: null,
    torEnabled: true,
    torStatus: 'connected',
    privateQueries: true,
  ),
  generatedAt: DateTime.utc(2026, 12, 9, 10),
);

const _sync = SupportDiagnosticsSync(
  phase: 'scan',
  isSyncing: true,
  isComplete: false,
  scannedHeight: 3642980,
  chainTipHeight: 3643105,
  percentage: 98.42,
);

// A three-receiver address, longer than the 106 characters of a
// single-receiver address rebuilt from the chain.
final _longAddress = 'u1${'a' * 211}';

const _txid =
    '0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20';

rust_sync.SecurityDiagnostics _wallet({
  required List<rust_sync.SecurityDiagnosticSend> sends,
  String? oldestCreated,
}) => rust_sync.SecurityDiagnostics(
  sends: sends,
  hasMore: false,
  oldestLocalCreated: oldestCreated,
  oldestLocalTargetHeight: oldestCreated == null ? null : 3642000,
);

rust_sync.SecurityDiagnosticSend _send({
  String? created,
  int? targetHeight,
  int? minedHeight = 3610400,
  bool expired = false,
  String? address,
  bool hasMemo = false,
}) => rust_sync.SecurityDiagnosticSend(
  txidHex: _txid,
  created: created,
  targetHeight: targetHeight,
  expiryHeight: 3610518,
  minedHeight: minedHeight,
  blockTime: minedHeight == null ? null : 1795600000,
  accountBalanceDelta: -350010000,
  expiredUnmined: expired,
  recipients: [
    rust_sync.SecurityDiagnosticRecipient(
      address: address,
      valueZatoshi: BigInt.from(350000000),
      outputPool: 4,
      hasMemo: hasMemo,
    ),
  ],
);

AddressBookContact _contact(String address) => AddressBookContact(
  id: 'c1',
  label: 'Sam',
  network: AddressBookNetwork.zcash,
  address: address,
  profilePictureId: 'p1',
  createdAtMs: DateTime.utc(2026, 11, 20, 9, 30).millisecondsSinceEpoch,
  updatedAtMs: DateTime.utc(2026, 11, 20, 9, 30).millisecondsSinceEpoch,
);

rust_sync.WalletBalance _balance() {
  final zero = BigInt.zero;
  return rust_sync.WalletBalance(
    availability: rust_sync.WalletBalanceAvailability.available,
    transparentAuthority: rust_sync.TransparentBalanceAuthority.current,
    transparentPrivate: false,
    transparent: zero,
    sapling: zero,
    orchard: BigInt.from(25000000),
    ironwood: BigInt.from(4200000),
    transparentLocked: zero,
    saplingLocked: zero,
    orchardLocked: zero,
    ironwoodLocked: zero,
    transparentPending: zero,
    saplingPending: zero,
    orchardPending: zero,
    ironwoodPending: BigInt.from(4200000),
    changePendingConfirmation: zero,
    valuePendingSpendability: zero,
    uneconomicValue: BigInt.from(4000),
    spendable: BigInt.from(25000000),
    locked: zero,
    total: BigInt.from(29200000),
    pendingSpendable: const [],
    pendingSpendableTipHeight: 3643105,
  );
}

void _expectKeyValueLines(String report) {
  final lines = report.split('\n').skip(1).where((l) => l.isNotEmpty);
  for (final line in lines) {
    expect(line, matches(RegExp(r'^[A-Za-z0-9_.\[\]]+: \S')), reason: line);
  }
}

void main() {
  test('every topic starts with the same header and names itself', () {
    final reports = {
      SupportDiagnosticsTopic.device: buildDeviceReport(_common),
      SupportDiagnosticsTopic.stuckSend: buildStuckSendReport(
        common: _common,
        sync: _sync,
        unmined: const rust_sync.SecurityDiagnosticUnminedSends(
          sends: [],
          hasMore: false,
        ),
      ),
    };
    for (final MapEntry(key: topic, value: report) in reports.entries) {
      final lines = report.split('\n');
      expect(lines[0], kSupportDiagnosticsReportTitle);
      expect(lines[1], 'topic: ${topic.reportName}');
      expect(report, contains('network.server: custom'));
      expect(report, contains('network.tor: on'));
      expect(report, contains('network.privateQueries: on'));
      expect(report, contains('install: not available'));
      _expectKeyValueLines(report);
    }
  });

  test('the device report holds nothing from the wallet', () {
    final report = buildDeviceReport(_common);
    expect(report, isNot(contains('wallet.')));
    expect(report, isNot(contains('balance')));
    expect(report, isNot(contains('sync.')));
  });

  test('an unrecognized send keeps missing local markers as none', () {
    final send = _send(address: 'u1${'b' * 104}', hasMemo: true);
    final report = buildUnrecognizedSendReport(
      common: _common,
      wallet: _wallet(sends: [send]),
      send: send,
      contacts: const [],
    );

    expect(report, contains('topic: unrecognized-send'));
    expect(report, contains('tx.created: none'));
    expect(report, contains('tx.targetHeight: none'));
    expect(report, contains('wallet.oldestLocalCreated: none'));
    expect(report, contains('tx.blockTime: 2026-11-25T09:46:40.000Z'));
    expect(
      report,
      contains(
        'recipient[0].pool: ironwood\n'
        'recipient[0].valueZat: 350000000\n'
        'recipient[0].addressLength: 106\n'
        'recipient[0].memo: present\n'
        'recipient[0].contact: none',
      ),
    );
    expect(report, isNot(contains('contactCreated')));
    expect(report, isNot(contains('balance.')));
    _expectKeyValueLines(report);
  });

  test('a matching contact adds its dates but never its name or address', () {
    final send = _send(
      created: '2026-11-26 10:12:40.000000000Z',
      targetHeight: 3642855,
      address: _longAddress,
    );
    final report = buildUnrecognizedSendReport(
      common: _common,
      wallet: _wallet(
        sends: [send],
        oldestCreated: '2026-11-30 01:00:00.000000000Z',
      ),
      send: send,
      contacts: [_contact(_longAddress)],
    );

    expect(report, contains('tx.created: 2026-11-26 10:12:40.000000000Z'));
    expect(report, contains('recipient[0].addressLength: 213'));
    expect(report, contains('recipient[0].memo: none'));
    expect(report, contains('recipient[0].contact: match'));
    expect(
      report,
      contains('recipient[0].contactCreated: 2026-11-20T09:30:00.000Z'),
    );
    expect(report, isNot(contains(_longAddress)));
    expect(report, isNot(contains(': Sam')));
  });

  test('contact matching is exact, as on the record screen', () {
    final send = _send(address: _longAddress);
    final report = buildUnrecognizedSendReport(
      common: _common,
      wallet: _wallet(sends: [send]),
      send: send,
      contacts: [_contact(_longAddress.toUpperCase())],
    );
    expect(report, contains('recipient[0].contact: none'));
  });

  test('the balance report has sync, account and every pool', () {
    final report = buildBalanceSyncReport(
      common: _common,
      sync: _sync,
      account: const SupportDiagnosticsAccount(
        kind: 'ledger',
        birthdayHeight: 3540001,
        fromWalletLink: false,
      ),
      balance: _balance(),
      migration: null,
    );

    expect(report, contains('topic: balance-sync'));
    expect(report, contains('sync.scannedHeight: 3642980'));
    expect(report, contains('sync.chainTipHeight: 3643105'));
    expect(report, contains('sync.percentage: 98.4'));
    expect(report, contains('sync.failure: none'));
    expect(report, contains('account.kind: ledger'));
    expect(report, contains('account.birthdayHeight: 3540001'));
    for (final pool in ['transparent', 'sapling', 'orchard', 'ironwood']) {
      expect(report, contains('balance.$pool.totalZat: '));
      expect(report, contains('balance.$pool.pendingZat: '));
    }
    expect(report, contains('balance.ironwood.pendingZat: 4200000'));
    expect(report, contains('balance.uneconomicZat: 4000'));
    expect(report, contains('migration: unavailable'));
    expect(report, isNot(contains('recipient')));
    _expectKeyValueLines(report);
  });

  test('a balance that could not be read says so', () {
    final report = buildBalanceSyncReport(
      common: _common,
      sync: _sync,
      account: const SupportDiagnosticsAccount(
        kind: 'software',
        birthdayHeight: null,
        fromWalletLink: true,
      ),
      balance: null,
      migration: const SupportDiagnosticsMigration(
        phase: 'awaiting_denomination_signature',
        pendingTxCount: 2,
        confirmedTxCount: 1,
        totalCount: 4,
      ),
    );
    expect(report, contains('balance: unavailable'));
    expect(report, contains('account.birthdayHeight: none'));
    expect(report, contains('account.fromWalletLink: yes'));
    expect(report, contains('migration.pendingTxCount: 2'));
  });

  test('the stuck-send report lists unmined sends without recipients', () {
    final report = buildStuckSendReport(
      common: _common,
      sync: _sync,
      unmined: rust_sync.SecurityDiagnosticUnminedSends(
        sends: [
          _send(
            created: '2026-12-08 09:12:40.000000000Z',
            targetHeight: 3643000,
            minedHeight: null,
            expired: true,
            address: _longAddress,
          ),
        ],
        hasMore: true,
      ),
    );

    expect(report, contains('topic: stuck-send'));
    expect(report, contains('unmined.count: 1'));
    expect(report, contains('unmined.truncated: yes'));
    expect(report, contains('unmined[0].created: 2026-12-08 09:12:40'));
    expect(report, contains('unmined[0].minedHeight: none'));
    expect(report, contains('unmined[0].state: expired'));
    expect(report, isNot(contains('recipient')));
    expect(report, isNot(contains('addressLength')));
    // Its consent promises IDs, times and heights only.
    expect(report, isNot(contains('Zat')));
    expect(report, isNot(contains('350010000')));
    _expectKeyValueLines(report);
  });

  test('channel values keep only the expected types', () {
    final install = InstallIntegrity.fromChannel({
      'installingPackage': 'com.aurora.store',
      'initiatingPackage': 7,
      'signingCertificates': ['AA', 3],
      'firstInstallTime': 1796600000000,
      'debuggable': 'no',
    });

    expect(install.installingPackage, 'com.aurora.store');
    expect(install.initiatingPackage, isNull);
    expect(install.signingCertificates, ['AA']);
    expect(install.firstInstallTimeMs, 1796600000000);
    expect(install.debuggable, isNull);
  });

  test('privacy mode hides every amount line and nothing else', () {
    final report = buildBalanceSyncReport(
      common: _common,
      sync: _sync,
      account: const SupportDiagnosticsAccount(
        kind: 'software',
        birthdayHeight: 3540001,
        fromWalletLink: false,
      ),
      balance: _balance(),
      migration: null,
    );
    final masked = maskSupportReportAmounts(report);
    final mask = fixedPrivacyMask();

    expect(masked, contains('balance.spendableZat: $mask'));
    expect(masked, contains('balance.orchard.totalZat: $mask'));
    expect(masked, contains('balance.uneconomicZat: $mask'));
    expect(masked, isNot(contains('25000000')));
    expect(masked, contains('sync.scannedHeight: 3642980'));
    expect(masked, contains('account.birthdayHeight: 3540001'));
    expect(masked.split('\n').length, report.split('\n').length);
  });
}

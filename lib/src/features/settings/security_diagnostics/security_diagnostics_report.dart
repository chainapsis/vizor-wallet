// l10n-ignore-file: support report text; fixed English for the support team.
import '../../../core/config/zcash_explorer.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import '../../address_book/models/address_book_contact.dart';
import '../../send/widgets/send_recipient_resolver.dart';

/// What the user asks support about. Each topic carries only the values that
/// question needs, and its consent lists exactly those.
enum SupportDiagnosticsTopic {
  unrecognizedSend('unrecognized-send'),
  balanceSync('balance-sync'),
  stuckSend('stuck-send'),
  device('device');

  const SupportDiagnosticsTopic(this.reportName);
  final String reportName;
}

/// Installer and signing facts the native side reports about this app.
/// Null fields are values the platform did not provide.
class InstallIntegrity {
  const InstallIntegrity({
    this.installingPackage,
    this.initiatingPackage,
    this.originatingPackage,
    this.packageSource,
    this.signingCertificates = const [],
    this.firstInstallTimeMs,
    this.lastUpdateTimeMs,
    this.debuggable,
    this.error,
  });

  factory InstallIntegrity.fromChannel(Map<Object?, Object?> map) {
    String? text(String key) => map[key] is String ? map[key] as String : null;
    int? number(String key) => map[key] is int ? map[key] as int : null;
    return InstallIntegrity(
      installingPackage: text('installingPackage'),
      initiatingPackage: text('initiatingPackage'),
      originatingPackage: text('originatingPackage'),
      packageSource: text('packageSource'),
      signingCertificates: [
        for (final value in (map['signingCertificates'] as List?) ?? const [])
          if (value is String) value,
      ],
      firstInstallTimeMs: number('firstInstallTime'),
      lastUpdateTimeMs: number('lastUpdateTime'),
      debuggable: map['debuggable'] is bool ? map['debuggable'] as bool : null,
      error: text('error'),
    );
  }

  final String? installingPackage;
  final String? initiatingPackage;
  final String? originatingPackage;
  final String? packageSource;
  final List<String> signingCertificates;
  final int? firstInstallTimeMs;
  final int? lastUpdateTimeMs;
  final bool? debuggable;
  final String? error;
}

/// What the report header says about the running app.
class SecurityDiagnosticsAppInfo {
  const SecurityDiagnosticsAppInfo({
    required this.version,
    required this.buildNumber,
    required this.flavor,
    required this.platform,
    required this.osVersion,
  });

  final String version;
  final int buildNumber;
  final String flavor;
  final String platform;
  final String osVersion;
}

/// Network settings. A custom server is reported as "custom", never by its
/// address, which may be someone's own node.
class SupportDiagnosticsNetwork {
  const SupportDiagnosticsNetwork({
    required this.networkName,
    required this.serverPresetId,
    required this.torEnabled,
    required this.torStatus,
    required this.privateQueries,
  });

  final String networkName;

  /// The listed server's id, or null for a custom server.
  final String? serverPresetId;
  final bool torEnabled;
  final String torStatus;
  final bool? privateQueries;
}

/// The values every topic starts with.
class SupportDiagnosticsCommon {
  const SupportDiagnosticsCommon({
    required this.app,
    required this.install,
    required this.network,
    required this.generatedAt,
  });

  final SecurityDiagnosticsAppInfo app;
  final InstallIntegrity? install;
  final SupportDiagnosticsNetwork network;
  final DateTime generatedAt;
}

/// Sync progress as the wallet last reported it.
class SupportDiagnosticsSync {
  const SupportDiagnosticsSync({
    required this.phase,
    required this.isSyncing,
    required this.isComplete,
    required this.scannedHeight,
    required this.chainTipHeight,
    required this.percentage,
    this.lastStartedAt,
    this.lastCompletedAt,
    this.lastFailedAt,
    this.failure,
  });

  final String phase;
  final bool isSyncing;
  final bool isComplete;
  final int scannedHeight;
  final int chainTipHeight;
  final double percentage;
  final DateTime? lastStartedAt;
  final DateTime? lastCompletedAt;
  final DateTime? lastFailedAt;

  /// The failure kind's name, never its message text.
  final String? failure;
}

/// The account the report is about.
class SupportDiagnosticsAccount {
  const SupportDiagnosticsAccount({
    required this.kind,
    required this.birthdayHeight,
    required this.fromWalletLink,
  });

  /// software, keystone or ledger.
  final String kind;
  final int? birthdayHeight;
  final bool fromWalletLink;
}

/// Ironwood migration progress, when a run exists.
class SupportDiagnosticsMigration {
  const SupportDiagnosticsMigration({
    required this.phase,
    required this.pendingTxCount,
    required this.confirmedTxCount,
    required this.totalCount,
  });

  final String phase;
  final int pendingTxCount;
  final int confirmedTxCount;
  final int totalCount;
}

const kSupportDiagnosticsReportTitle = 'Vizor support diagnostics';

String _header(SupportDiagnosticsTopic topic, SupportDiagnosticsCommon common) {
  final app = common.app;
  final network = common.network;
  return [
    kSupportDiagnosticsReportTitle,
    'topic: ${topic.reportName}',
    'generated: ${_utc(common.generatedAt)}',
    'app: ${app.version} (build ${app.buildNumber}, ${_or(app.flavor)})',
    'os: ${app.platform} ${app.osVersion}',
    ..._installLines(common.install),
    'network: ${network.networkName}',
    'network.server: ${network.serverPresetId ?? 'custom'}',
    'network.tor: ${network.torEnabled ? 'on' : 'off'}',
    'network.torStatus: ${network.torStatus}',
    'network.privateQueries: ${_onOff(network.privateQueries)}',
  ].join('\n');
}

/// Something else: app, installer and network only, nothing from the wallet.
String buildDeviceReport(SupportDiagnosticsCommon common) =>
    _header(SupportDiagnosticsTopic.device, common);

/// A send the user doesn't recognize: its local-creation evidence and how its
/// recipient matches a contact. Addresses are reduced to their length, and
/// contact names and memo text are never included.
String buildUnrecognizedSendReport({
  required SupportDiagnosticsCommon common,
  required rust_sync.SecurityDiagnostics wallet,
  required rust_sync.SecurityDiagnosticSend send,
  required Iterable<AddressBookContact> contacts,
}) {
  final lines = <String>[
    _header(SupportDiagnosticsTopic.unrecognizedSend, common),
    'wallet.oldestLocalCreated: ${_or(wallet.oldestLocalCreated)}',
    'wallet.oldestLocalTargetHeight: ${_or(wallet.oldestLocalTargetHeight)}',
    '',
    ..._sendLines('tx', send),
  ];
  for (var i = 0; i < send.recipients.length; i++) {
    lines.addAll(_recipientLines(i, send.recipients[i], contacts));
  }
  return lines.join('\n');
}

/// Balance or sync looks wrong: sync progress, the account and its balance by
/// pool. No transactions, addresses, contacts or memos. A null [balance] or
/// [migration] means the read failed; no migration reads as phase `idle`.
String buildBalanceSyncReport({
  required SupportDiagnosticsCommon common,
  required SupportDiagnosticsSync sync,
  required SupportDiagnosticsAccount account,
  required rust_sync.WalletBalance? balance,
  required SupportDiagnosticsMigration? migration,
}) {
  return [
    _header(SupportDiagnosticsTopic.balanceSync, common),
    '',
    ..._syncLines(sync),
    'account.kind: ${account.kind}',
    'account.birthdayHeight: ${_or(account.birthdayHeight)}',
    'account.fromWalletLink: ${account.fromWalletLink ? 'yes' : 'no'}',
    ..._balanceLines(balance),
    if (migration == null)
      'migration: unavailable'
    else ...[
      'migration.phase: ${migration.phase}',
      'migration.pendingTxCount: ${migration.pendingTxCount}',
      'migration.confirmedTxCount: ${migration.confirmedTxCount}',
      'migration.totalCount: ${migration.totalCount}',
    ],
  ].join('\n');
}

/// A send failed or is stuck: sends not yet mined, with the times and heights
/// that decide whether they can still be mined. Amounts and recipients are
/// left out, as its consent says: they would tie each ID to a value.
/// `unmined.truncated: yes` says older unmined sends were left out.
String buildStuckSendReport({
  required SupportDiagnosticsCommon common,
  required SupportDiagnosticsSync sync,
  required rust_sync.SecurityDiagnosticUnminedSends unmined,
}) {
  final sends = unmined.sends;
  return [
    _header(SupportDiagnosticsTopic.stuckSend, common),
    '',
    ..._syncLines(sync),
    'unmined.count: ${sends.length}',
    'unmined.truncated: ${unmined.hasMore ? 'yes' : 'no'}',
    for (var i = 0; i < sends.length; i++) ...[
      ..._sendLines('unmined[$i]', sends[i], withAmounts: false),
      'unmined[$i].state: ${sends[i].expiredUnmined ? 'expired' : 'pending'}',
    ],
  ].join('\n');
}

List<String> _sendLines(
  String key,
  rust_sync.SecurityDiagnosticSend send, {
  bool withAmounts = true,
}) => [
  '$key: ${zcashDisplayTxidHex(send.txidHex, ZcashExplorerTxidOrder.protocol)}',
  '$key.created: ${_or(send.created)}',
  '$key.targetHeight: ${_or(send.targetHeight)}',
  '$key.minedHeight: ${_or(send.minedHeight)}',
  '$key.blockTime: ${_seconds(send.blockTime)}',
  '$key.expiryHeight: ${_or(send.expiryHeight)}',
  if (withAmounts) ...[
    '$key.balanceDeltaZat: ${_or(send.accountBalanceDelta)}',
    '$key.recipients: ${send.recipients.length}',
  ],
];

List<String> _syncLines(SupportDiagnosticsSync sync) => [
  'sync.phase: ${_or(sync.phase)}',
  'sync.running: ${sync.isSyncing ? 'yes' : 'no'}',
  'sync.complete: ${sync.isComplete ? 'yes' : 'no'}',
  'sync.scannedHeight: ${sync.scannedHeight}',
  'sync.chainTipHeight: ${sync.chainTipHeight}',
  'sync.percentage: ${sync.percentage.toStringAsFixed(1)}',
  'sync.lastStarted: ${_time(sync.lastStartedAt)}',
  'sync.lastCompleted: ${_time(sync.lastCompletedAt)}',
  'sync.lastFailed: ${_time(sync.lastFailedAt)}',
  'sync.failure: ${_or(sync.failure)}',
];

List<String> _balanceLines(rust_sync.WalletBalance? balance) {
  if (balance == null) return const ['balance: unavailable'];
  final pools = [
    (
      'transparent',
      balance.transparent,
      balance.transparentPending,
      balance.transparentLocked,
    ),
    ('sapling', balance.sapling, balance.saplingPending, balance.saplingLocked),
    ('orchard', balance.orchard, balance.orchardPending, balance.orchardLocked),
    (
      'ironwood',
      balance.ironwood,
      balance.ironwoodPending,
      balance.ironwoodLocked,
    ),
  ];
  return [
    'balance.availability: ${balance.availability.name}',
    'balance.spendableZat: ${balance.spendable}',
    for (final (pool, total, pending, locked) in pools) ...[
      'balance.$pool.totalZat: $total',
      'balance.$pool.pendingZat: $pending',
      'balance.$pool.lockedZat: $locked',
    ],
    'balance.changePendingZat: ${balance.changePendingConfirmation}',
    'balance.awaitingSpendabilityZat: ${balance.valuePendingSpendability}',
    'balance.uneconomicZat: ${balance.uneconomicValue}',
    'balance.transparentAuthority: ${balance.transparentAuthority.name}',
  ];
}

/// One `key: value` per line, like the rest of the report, so a reader can
/// scan it and a script can split each line at its first ": ".
List<String> _recipientLines(
  int index,
  rust_sync.SecurityDiagnosticRecipient recipient,
  Iterable<AddressBookContact> contacts,
) {
  final key = 'recipient[$index]';
  final address = recipient.address;
  final contact = address == null
      ? null
      : sendRecipientContactFor(contacts: contacts, address: address);
  return [
    '$key.pool: ${securityDiagnosticsPoolName(recipient.outputPool)}',
    '$key.valueZat: ${recipient.valueZatoshi}',
    '$key.addressLength: ${address?.length ?? 'none'}',
    '$key.memo: ${recipient.hasMemo ? 'present' : 'none'}',
    '$key.contact: ${contact == null ? 'none' : 'match'}',
    if (contact != null) ...[
      '$key.contactCreated: ${_millis(contact.createdAtMs)}',
      '$key.contactUpdated: ${_millis(contact.updatedAtMs)}',
    ],
  ];
}

/// [report] as privacy mode shows and copies it: every amount line (a key
/// ending in `Zat`) keeps its key and loses its value.
String maskSupportReportAmounts(String report) => report
    .split('\n')
    .map((line) {
      final separator = line.indexOf(': ');
      if (separator < 0 || !line.substring(0, separator).endsWith('Zat')) {
        return line;
      }
      return '${line.substring(0, separator)}: ${fixedPrivacyMask()}';
    })
    .join('\n');

/// `sent_notes.output_pool` codes.
String securityDiagnosticsPoolName(int code) => switch (code) {
  0 => 'transparent',
  2 => 'sapling',
  3 => 'orchard',
  4 => 'ironwood',
  _ => 'pool$code',
};

List<String> _installLines(InstallIntegrity? install) {
  if (install == null) return const ['install: not available'];
  // Android records the installer of the current version: an update made
  // through another store replaces it. Only firstInstall predates updates.
  return [
    if (install.error != null) 'install.error: ${install.error}',
    'install.latest.installing: ${_or(install.installingPackage)}',
    'install.latest.initiating: ${_or(install.initiatingPackage)}',
    'install.latest.originating: ${_or(install.originatingPackage)}',
    'install.latest.source: ${_or(install.packageSource)}',
    'install.firstInstall: ${_millis(install.firstInstallTimeMs)}',
    'install.lastUpdate: ${_millis(install.lastUpdateTimeMs)}',
    'install.debuggable: ${_or(install.debuggable)}',
    if (install.signingCertificates.isEmpty) 'signing.sha256: none',
    for (final certificate in install.signingCertificates)
      'signing.sha256: $certificate',
  ];
}

String _or(Object? value) {
  final text = value?.toString();
  return text == null || text.isEmpty ? 'none' : text;
}

String _onOff(bool? value) =>
    value == null ? 'unknown' : (value ? 'on' : 'off');

String _utc(DateTime time) => time.toUtc().toIso8601String();

String _time(DateTime? time) => time == null ? 'none' : _utc(time);

String _millis(int? millis) => millis == null || millis <= 0
    ? 'unknown'
    : _utc(DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true));

String _seconds(int? seconds) => seconds == null || seconds <= 0
    ? 'none'
    : _utc(DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true));

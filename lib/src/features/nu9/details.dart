import '../../core/config/network_config.dart';
import '../../core/formatting/zec_amount.dart';
import '../../core/l10n/l10n.dart';
import '../../core/privacy/privacy_mask.dart';
import '../../core/widgets/app_icon.dart';
import 'flow.dart';

const _discovery = 'Discovery PIR'; // l10n-ignore: protocol name
const _registry = 'PKI PIR'; // l10n-ignore: protocol name
const _paymentUri = 'ZIP 321'; // l10n-ignore: protocol name
const _kem = 'ML-KEM-768'; // l10n-ignore: protocol name
const _hybrid = '$_kem + Pallas'; // l10n-ignore: algorithm names
const _registration = 'ZKR1'; // l10n-ignore: protocol name
const _backupFormat = 'BIP-39'; // l10n-ignore: protocol name
const _http = 'HTTP'; // l10n-ignore: protocol name
const _mac = 'MAC'; // l10n-ignore: protocol name
const _ecdh = 'ECDH'; // l10n-ignore: protocol name
const _zat = ' zat'; // l10n-ignore: amount denomination

typedef Detail = (String, String);
typedef Summary = ({
  String icon,
  String value,
  List<Detail> rows,
  String? hint,
});

String abbreviated(String value, {int edge = 10}) => value.length > edge * 2 + 1
    ? '${value.substring(0, edge)}…${value.substring(value.length - edge)}'
    : value;

/// Live values come from the wallet. Protocol names and wire units are literal.
Summary summarize(
  AppLocalizations l,
  Stage stage,
  Evidence d, {
  required bool hidden,
}) {
  // Keep the draft and protocol rates readable. Holdings, including change,
  // and historical values use the same masking rules as Home and Activity.
  String draft(Object? n) =>
      '${formatZecAmount(BigInt.from(n as int))} $kZcashDefaultCurrencyTicker';
  String amount(Object? n) =>
      hideAmountIfPrivacyMode(draft(n), privacyModeEnabled: hidden);
  String zat(Object? n) => hideIfPrivacyMode(
    '$n$_zat',
    privacyModeEnabled: hidden && stage == Stage.receivedMixed,
    suffix: _zat,
  );
  String field(String key) => abbreviated(d[key] as String);
  Detail getFee() => (l.commonNetworkFee, zat(d['fee']));
  Detail tx() => ('TxID', field('txid'));
  Detail digest() => ('KeyDigest', field('digest'));
  Detail block() => (l.onboardingBlockHeight, '#${d['height']}');
  Detail rank() => ('rank_index', '${d['rank']}');
  Detail confirms() =>
      (l.activityReceiptConfirmations, '${d['confirmations']}');
  Detail pir() => (_discovery, '${d['discoveryRequests']} × P8');
  Detail delivery() => (l.nu9LabelDelivery, '${d['bytes']} B');
  Detail filler() => (l.nu9LabelPad, l.nu9LabelFiller);
  Summary panel(String icon, String value, List<Detail> rows, [String? hint]) =>
      (icon: icon, value: value, rows: rows, hint: hint);
  return switch (stage) {
    Stage.request => panel(AppIcons.qr, amount(d['balance']), [
      ('req-pqek', '${d['keyBytes']} B'),
      (l.nu9LabelRegistry, '${d['registered']}'),
      digest(),
    ], l.nu9HintFull),
    Stage.paste => panel(AppIcons.paste, draft(d['amount']), [
      (_paymentUri, abbreviated(d['pasted'] as String, edge: 16)),
      (l.nu9LabelVerifiedDigest, field('digest')),
      (_registry, '${d['registryHttp']} B'),
      (l.nu9LabelWallet, amount(d['balance'])),
      getFee(),
    ]),
    Stage.pay || Stage.payFresh => panel(
      AppIcons.arrowTopRight,
      draft(d['amount']),
      [delivery(), filler(), getFee(), tx(), block()],
    ),
    Stage.incoming ||
    Stage.paidShort ||
    Stage.receivedFresh ||
    Stage.claimed ||
    Stage.receivedMixed =>
      panel(AppIcons.arrowBottomLeft, amount(d['balance']), [
        pir(),
        if (stage == Stage.receivedMixed)
          (l.nu9LabelLegacy, amount(d['legacy']))
        else
          (_hybrid, l.nu9LabelVerified),
        tx(),
        confirms(),
        if (stage == Stage.receivedMixed) getFee(),
      ]),
    Stage.newKey ||
    Stage.backup ||
    Stage.fork ||
    Stage.mixed => panel(AppIcons.key, amount(d['balance']), [
      (l.addressBookAddressLabel, field('address')),
      (_kem, '${d['keyBytes']} B'),
      digest(),
      pir(),
    ], stage == Stage.backup ? l.nu9HintRecovery : null),
    Stage.sponsor => panel(AppIcons.shieldKeyhole, '/relay/v1', [
      ('PoW', l.nu9PowDifficulty(d['bits'] as int)),
      digest(),
      (l.nu9LabelSponsor, l.nu9LabelRelay),
    ], l.nu9HintQueued),
    Stage.batch => panel(AppIcons.lock, '${d['confirmations']} / 10', [
      (_registration, '${d['keys']} × 1,188 B'),
      (l.nu9LabelFee, zat(d['fee'])),
      tx(),
      confirms(),
    ], l.nu9HintQueued),
    Stage.available => panel(AppIcons.search, '/registry/v1', [
      (l.nu9LabelDepth, '${d['depth']}'),
      rank(),
      ('P8', '${d['selfCheck']} × ${l.nu9LabelVerified}'),
      (l.nu9LabelUnlock, '${d['confirmations']} / 10'),
    ]),
    Stage.unlock || Stage.short => panel(AppIcons.qr, '${d['bytes']} B', [
      rank(),
      confirms(),
      digest(),
    ], l.nu9HintShort),
    Stage.lookup => panel(AppIcons.search, '${d['queries']} × P8', [
      (l.nu9LabelShort, abbreviated(d['pasted'] as String, edge: 16)),
      rank(),
      (l.nu9LabelVerifiedDigest, field('digest')),
      (l.commonAmount, draft(d['amount'])),
      getFee(),
    ], l.nu9HintShort),
    Stage.channel => panel(AppIcons.link, l.nu9LabelChannelKey, [
      digest(),
      tx(),
      (l.nu9LabelWallet, amount(d['balance'])),
      (l.commonAmount, draft(d['amount'])),
    ], l.nu9HintChannel),
    Stage.first ||
    Stage.second ||
    Stage.third => panel(AppIcons.arrowTopRight, draft(d['amount']), [
      ('counter', '${d['counter']}'),
      (l.nu9LabelChannel, d['tag'] as String),
      (_registry, '${d['registryHttp']} B'),
      tx(),
    ], l.nu9HintChannel),
    Stage.synced => panel(AppIcons.checkCircle, amount(d['amount']), [
      for (final c in d['history'] as List)
        ('#${c['height']}', abbreviated(c['txid'] as String)),
      pir(),
      (l.nu9LabelWallet, amount(d['balance'])),
    ]),
    Stage.diversify => panel(AppIcons.key, _kem, [
      (l.nu9LabelDiversifier, '${d['index']}'),
      (l.nu9LabelOriginal, field('original')),
      (l.nu9LabelNew, field('digest')),
      (l.nu9LabelWallet, amount(d['balance'])),
    ]),
    Stage.register => panel(AppIcons.paid, zat(d['fee']), [
      (_registration, '${d['keys']} × 1,188 B'),
      (l.nu9LabelPad, '${d['padding']} × 1,188 B'),
      tx(),
      block(),
    ]),
    Stage.giftDraft => panel(AppIcons.giftCardOutline, draft(d['amount']), [
      (l.nu9LabelWallet, amount(d['balance'])),
      delivery(),
      getFee(),
    ], l.nu9HintGift),
    Stage.gift => panel(AppIcons.giftCard, draft(d['amount']), [
      (l.nu9LabelLink, l.nu9LabelPrivate),
      tx(),
      getFee(),
      block(),
    ], l.nu9HintGift),
    Stage.open => panel(AppIcons.giftCardOutline, draft(d['amount']), [
      (l.nu9LabelIndependent, field('address')),
      digest(),
      (l.nu9LabelWallet, amount(d['balance'])),
    ], l.nu9HintGift),
    Stage.sweep => panel(AppIcons.arrowBottomLeft, draft(d['amount']), [
      (l.nu9LabelChange, amount(d['change'])),
      getFee(),
      tx(),
      block(),
    ]),
    Stage.wipe => panel(AppIcons.lock, _backupFormat, [
      (l.nu9LabelDatabase, l.nu9LabelErased),
      digest(),
    ], l.nu9HintRecovery),
    Stage.offline => panel(AppIcons.arrowTopRight, draft(d['amount']), [
      block(),
      tx(),
      (l.nu9LabelBoundary, '#${d['boundary']}'),
    ], l.nu9HintRecovery),
    Stage.burst => panel(AppIcons.coins, draft(d['amount']), [
      block(),
      (l.nu9LabelRows, '${d['rowEntries']}'),
      (l.nu9LabelOverflow, '${d['overflowEntries']}'),
      tx(),
    ]),
    Stage.restore => panel(AppIcons.importWallet, '$_backupFormat → $_kem', [
      ('kem_root', l.nu9LabelVerified),
      digest(),
      (l.nu9LabelSpan, '${d['spans']}'),
      pir(),
      ('/discovery/v1/overflow/…', '${d['overflowRequests']} × $_http'),
    ]),
    Stage.history => panel(AppIcons.history, amount(d['balance']), [
      (l.nu9LabelCount, '${d['notes']} / ${d['expectedNotes']}'),
      (l.nu9LabelTxs, '${d['transactions']}'),
      for (final c in [d['history'].first, d['history'].last])
        ('#${c['height']}', abbreviated(c['txid'] as String)),
    ]),
    Stage.separate => panel(AppIcons.linkOff, amount(d['pending']), [
      (l.nu9LabelProvisional, field('txid')),
      (l.nu9LabelFork, '#${d['fork']}'),
      block(),
      pir(),
      (l.nu9LabelWallet, amount(d['balance'])),
    ]),
    Stage.rejoin => panel(AppIcons.sync, l.commonSyncing, [
      ('/registry/v1/map', '$_http ${d['registry']}'),
      ('/discovery/v1/map', '$_http ${d['discovery']}'),
      (l.nu9LabelFork, '#${d['fork']}'),
      (l.nu9LabelProvisional, amount(d['pending'])),
      (l.nu9LabelWallet, amount(d['balance'])),
    ], l.nu9HintReorg),
    Stage.retry => panel(AppIcons.checkCircle, amount(d['balance']), [
      (l.nu9LabelOrphan, field('orphan')),
      tx(),
      ('Ziggura × 2', field('hash')), // l10n-ignore: node name and count
      (l.nu9LabelParity, l.nu9LabelEqual),
    ]),
    Stage.stale => panel(AppIcons.shieldKeyhole, 'validate_freshness', [
      ('/registry/v1/map', l.nu9LabelGuard),
      ('/discovery/v1/map', l.nu9LabelGuard),
      block(),
    ]),
    Stage.wrongKey => panel(AppIcons.shieldKeyhole, 'KeyDigest', [
      rank(),
      (_registry, '${d['registryRequests']} × P8'),
      (l.nu9LabelChannelKey, field('digest')),
      ('DigestMismatch', l.nu9LabelGuard),
    ]),
    Stage.badHint => panel(AppIcons.shieldKeyhole, 'ChaCha20-Poly1305', [
      ('P8 · 8,192 B', l.nu9LabelGuard),
      (_mac, l.nu9LabelGuard),
      tx(),
      (l.nu9LabelWallet, amount(d['balance'])),
    ]),
    Stage.downgrade => panel(AppIcons.lock, l.nu9LabelNoSend, [
      ('req-pqek', l.nu9LabelMissing),
      (_ecdh, l.nu9LabelGuard),
      digest(),
    ]),
    Stage.quote => panel(AppIcons.coins, zat(d['fee']), [
      (l.commonAmount, draft((d['pq'] as int) + (d['legacy'] as int))),
      (l.nu9LabelOutputs, '${d['outputs']} × ${d['bytes']} B'),
      (
        l.nu9LabelPerOutput,
        '1 + ⌈${d['bytes']} / 272⌉ = ${d['logical'] ~/ d['outputs']}',
      ),
      (l.nu9LabelActions, '${d['outputs']} + ${d['extra']} = ${d['logical']}'),
      (l.nu9LabelMarginal, zat(d['marginal'])),
    ], l.nu9HintFee),
    Stage.sendMixed => panel(AppIcons.paid, draft(d['amount']), [
      (l.nu9LabelPq, draft(d['pq'])),
      (l.nu9LabelLegacy, draft(d['legacy'])),
      (l.nu9LabelChange, amount(d['change'])),
      filler(),
      getFee(),
    ]),
  };
}

import 'dart:convert';
import 'dart:typed_data';

import '../../core/l10n/l10n.dart';

enum Stage {
  request,
  paste,
  pay,
  incoming,
  newKey,
  sponsor,
  batch,
  available,
  unlock,
  short,
  lookup,
  paidShort,
  channel,
  first,
  second,
  third,
  synced,
  diversify,
  register,
  payFresh,
  receivedFresh,
  giftDraft,
  gift,
  open,
  sweep,
  claimed,
  backup,
  wipe,
  offline,
  burst,
  restore,
  history,
  fork,
  separate,
  rejoin,
  retry,
  stale,
  wrongKey,
  badHint,
  downgrade,
  mixed,
  quote,
  sendMixed,
  receivedMixed;

  String title(AppLocalizations l) => switch (this) {
    request => l.nu9StepFull,
    paste => l.nu9StepPaste,
    pay || payFresh => l.nu9StepSend,
    incoming ||
    paidShort ||
    receivedFresh ||
    claimed ||
    receivedMixed => l.nu9StepReceive,
    newKey || backup || fork || mixed => l.nu9StepAccount,
    sponsor => l.nu9StepQueue,
    batch => l.nu9StepBatch,
    available => l.nu9StepPublished,
    unlock || short => l.nu9StepShort,
    lookup => l.nu9StepLookup,
    channel => l.nu9StepReady,
    first || second || third => '${l.nu9StepTag} · ${index - first.index}',
    synced => l.nu9StepSync,
    diversify => l.nu9StepFresh,
    register => l.nu9StepSelf,
    giftDraft => l.nu9LabelGift,
    gift => l.nu9StepLink,
    open => l.nu9StepOpen,
    sweep => l.nu9StepSweep,
    wipe => l.nu9StepWipe,
    offline => l.nu9StepOffline,
    burst => l.nu9StepBurst,
    restore => l.nu9StepRestore,
    history => l.nu9StepHistory,
    separate => l.nu9StepPartition,
    rejoin => l.nu9StepRejoin,
    retry => l.nu9StepRetry,
    stale => l.nu9StepStale,
    wrongKey => l.nu9StepMismatch,
    badHint => l.nu9StepMac,
    downgrade => l.nu9StepDowngrade,
    quote => l.nu9StepQuote,
    sendMixed => l.nu9StepMixed,
  };

  String action(AppLocalizations l) => switch (this) {
    paste || lookup => l.sendPasteAction,
    pay || first || second || third || payFresh || sendMixed => l.homeSend,
    incoming ||
    paidShort ||
    synced ||
    receivedFresh ||
    claimed ||
    receivedMixed => l.nu9ActionSync,
    sponsor => l.nu9ActionRelay,
    register => l.nu9ActionSelf,
    gift => l.nu9ActionCreateGift,
    open => l.nu9ActionOpenGift,
    sweep => l.nu9ActionSweep,
    wipe => l.nu9ActionErase,
    restore => l.nu9ActionRestore,
    separate => l.nu9ActionFork,
    rejoin => l.nu9ActionRejoin,
    retry => l.commonRetry,
    wrongKey || badHint || downgrade => l.nu9ActionCheck,
    quote => l.nu9ActionReview,
    _ => l.commonContinue,
  };
}

enum Scenario {
  full(1, [Stage.request, Stage.paste, Stage.pay, Stage.incoming]),
  relay(2, [
    Stage.newKey,
    Stage.sponsor,
    Stage.batch,
    Stage.available,
    Stage.unlock,
  ]),
  contact(3, [Stage.short, Stage.lookup, Stage.pay, Stage.paidShort]),
  recurring(4, [
    Stage.channel,
    Stage.first,
    Stage.second,
    Stage.third,
    Stage.synced,
  ]),
  diversified(5, [
    Stage.diversify,
    Stage.register,
    Stage.unlock,
    Stage.lookup,
    Stage.payFresh,
    Stage.receivedFresh,
  ]),
  gift(6, [
    Stage.giftDraft,
    Stage.gift,
    Stage.open,
    Stage.sweep,
    Stage.claimed,
    Stage.sponsor,
    Stage.batch,
    Stage.unlock,
  ]),
  // The deep history case deliberately runs last, beyond the first full span.
  reorg(8, [Stage.fork, Stage.separate, Stage.rejoin, Stage.retry]),
  checks(9, [Stage.stale, Stage.wrongKey, Stage.badHint, Stage.downgrade]),
  mixed(10, [Stage.mixed, Stage.quote, Stage.sendMixed, Stage.receivedMixed]),
  restore(7, [
    Stage.backup,
    Stage.wipe,
    Stage.offline,
    Stage.burst,
    Stage.restore,
    Stage.history,
  ]);

  const Scenario(this.id, this.steps);
  final int id;
  final List<Stage> steps;

  String title(AppLocalizations l) => switch (this) {
    full => l.nu9TitleFull,
    relay => l.nu9TitleRelay,
    contact => l.nu9TitleShort,
    recurring => l.nu9TitleChannel,
    diversified => l.nu9TitleDiversify,
    gift => l.nu9TitleGift,
    reorg => l.nu9TitleFork,
    checks => l.nu9TitleGuards,
    mixed => l.nu9TitleMixed,
    restore => l.nu9TitleRestore,
  };
}

typedef Evidence = Map<String, dynamic>;

/// The request QR carries UTF-8. Short addresses are encoded directly as 79
/// binary bytes. Only the clipboard representation uses unpadded base64url.
Uint8List? paymentPayload(Stage stage, Evidence data) {
  final text =
      switch (stage) {
            Stage.request => data['uri'],
            Stage.short || Stage.unlock => data['short'],
            Stage.lookup || Stage.paste => data['pasted'],
            _ => null,
          }
          as String?;
  if (text == null) return null;
  if (stage == Stage.request || stage == Stage.paste) {
    return utf8.encode(text);
  }
  final bytes = base64Url.decode(base64Url.normalize(text));
  if (bytes.length != 79) throw const FormatException('Short receiver length');
  return bytes;
}

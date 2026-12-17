import 'dart:convert';
import 'dart:typed_data';

import '../../core/profile_pictures.dart' show kDefaultProfilePictureId;

/// The presentation follows these screens in order. Automatic progress belongs
/// to the wallet. Actor changes and network events belong to the presenter.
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
  lookingUp,
  verified,
  lookup,
  paidShort,
  channel,
  first,
  secondReview,
  second,
  thirdReview,
  third,
  synced,
  diversify,
  registerReview,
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
  restoring,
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
  quote,
  sendMixed,
  receivedMixed;

  bool get isQr => this == request || this == short || this == unlock;
  bool get hasCopy => isQr || this == gift;
  bool get automatic => switch (this) {
    sponsor ||
    batch ||
    available ||
    lookingUp ||
    sweep ||
    restoring ||
    rejoin => true,
    _ => false,
  };

  bool get presenterAction => switch (this) {
    request ||
    short ||
    unlock ||
    gift ||
    backup ||
    wipe ||
    offline ||
    fork ||
    separate ||
    retry ||
    history ||
    synced => true,
    _ => false,
  };

  bool get isRecurringResult =>
      this == first || this == second || this == third;
  bool get isRecurringReview =>
      this == channel || this == secondReview || this == thirdReview;
  bool get notice =>
      this == stale || this == wrongKey || this == badHint || this == downgrade;
}

enum Account {
  alice('pfp-03'),
  bob('pfp-02'),
  newWallet('pfp-11'),
  empty(kDefaultProfilePictureId),
  morgan('pfp-05'),
  sam('pfp-08'),
  robin('pfp-07');

  const Account(this.avatar);
  final String avatar;

  // The empty device and the gift recipient have the same visible name.
  String get labelKey => this == empty ? newWallet.name : name;
}

enum Scenario {
  full([Stage.request, Stage.paste, Stage.pay, Stage.incoming]),
  relay([
    Stage.newKey,
    Stage.sponsor,
    Stage.batch,
    Stage.available,
    Stage.unlock,
  ]),
  contact([
    Stage.short,
    Stage.lookingUp,
    Stage.verified,
    Stage.lookup,
    Stage.pay,
    Stage.paidShort,
  ]),
  recurring([
    Stage.channel,
    Stage.first,
    Stage.secondReview,
    Stage.second,
    Stage.thirdReview,
    Stage.third,
    Stage.synced,
  ]),
  diversified([
    Stage.diversify,
    Stage.registerReview,
    Stage.register,
    Stage.unlock,
    Stage.lookup,
    Stage.payFresh,
    Stage.receivedFresh,
  ]),
  gift([
    Stage.giftDraft,
    Stage.gift,
    Stage.open,
    Stage.sweep,
    Stage.claimed,
    Stage.batch,
    Stage.unlock,
  ]),
  restore([
    Stage.backup,
    Stage.wipe,
    Stage.offline,
    Stage.burst,
    Stage.restoring,
    Stage.restore,
    Stage.history,
  ]),
  reorg([Stage.fork, Stage.separate, Stage.rejoin, Stage.retry]),
  checks([Stage.stale, Stage.wrongKey, Stage.badHint, Stage.downgrade]),
  mixed([Stage.quote, Stage.sendMixed, Stage.receivedMixed]);

  const Scenario(this.steps);
  final List<Stage> steps;
  int get id => index + 1;

  Account owner(Stage stage) => switch (this) {
    full || contact => switch (stage) {
      Stage.request ||
      Stage.short ||
      Stage.incoming ||
      Stage.paidShort => Account.bob,
      _ => Account.alice,
    },
    relay => Account.bob,
    recurring => stage == Stage.synced ? Account.bob : Account.alice,
    diversified =>
      stage == Stage.lookup || stage == Stage.payFresh
          ? Account.bob
          : Account.alice,
    gift =>
      stage == Stage.giftDraft || stage == Stage.gift
          ? Account.alice
          : Account.newWallet,
    restore => switch (stage) {
      Stage.wipe ||
      Stage.offline ||
      Stage.burst ||
      Stage.restoring => Account.empty,
      _ => Account.morgan,
    },
    reorg || checks => Account.sam,
    mixed => stage == Stage.receivedMixed ? Account.robin : Account.alice,
  };
}

typedef Evidence = Map<String, dynamic>;

/// All three deliveries in this review have the same encoded length. The
/// node charges the same number of actions for each, including change.
int mixedFeePerOutput(Evidence quote) {
  final outputs = quote['outputs'] as int;
  final actions = quote['logical'] as int;
  final rate = quote['marginal'] as int;
  if (outputs != 3 ||
      actions <= 0 ||
      rate <= 0 ||
      actions % outputs != 0 ||
      quote['fee'] != actions * rate) {
    throw StateError('Inconsistent fee for the two-recipient payment.');
  }
  return actions ~/ outputs * rate;
}

/// The 79-byte receiver has one canonical base64url spelling. Text scanners,
/// the clipboard, and the sender all use those same UTF-8 bytes.
String receiveText(Stage stage, Evidence data) {
  if (stage == Stage.request) return data['uri'] as String;
  final text = data['short'] as String;
  final bytes = base64Url.decode(base64Url.normalize(text));
  if (bytes.length != 79 ||
      base64Url.encode(bytes).replaceAll('=', '') != text) {
    throw const FormatException('Invalid short receiver');
  }
  return text;
}

Uint8List? paymentPayload(Stage stage, Evidence data) {
  if (stage.isQr) return utf8.encode(receiveText(stage, data));
  if (stage == Stage.paste || stage == Stage.lookup) {
    return utf8.encode(data['pasted'] as String);
  }
  return null;
}

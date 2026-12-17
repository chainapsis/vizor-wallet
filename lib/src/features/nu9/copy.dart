import 'dart:convert';

import 'package:flutter/widgets.dart';

/// Demo-only translations. The Linux runner installs the matching catalog
/// beside the regtest worker. Neither is included in release wallet assets.
enum DemoLabel {
  alice,
  bob,
  morgan,
  sam,
  robin,
  newWallet,
  full,
  relay,
  contact,
  recurring,
  diversified,
  gift,
  restore,
  reorg,
  checks,
  mixed,
  testNetwork,
  step,
  next,
  switchTo,
  split,
  connect,
  splitEvent,
  connectEvent,
  giftHidden,
  openGift,
  offlineEvent,
  arrivalEvent,
  deleteEvent,
  delete,
  arrival,
  moreArrivals,
  stopped,
  receive,
  longNote,
  animated,
  shortHint,
  getShort,
  shortReady,
  shortCaption,
  share,
  shareReady,
  shareFailed,
  copyFailed,
  privateFound,
  verified,
  getReason,
  regFee,
  free,
  registering,
  accepted,
  registrationSent,
  listed,
  keepUsing,
  lookingUp,
  privateLookup,
  paidBefore,
  again,
  balance,
  newAddress,
  newReason,
  reviewReg,
  registerThis,
  shielded,
  registerAddress,
  registered,
  showAddress,
  registrationReady,
  giftCreate,
  giftReady,
  giftWarning,
  giftReceived,
  giftNet,
  giftSummary,
  backupSaved,
  backupNote,
  welcome,
  importHint,
  restoreAction,
  restoring,
  checking,
  found,
  home,
  back,
  group,
  noPayments,
  catchingUp,
  replaced,
  staleTitle,
  staleBody,
  wrongKeyTitle,
  wrongKeyBody,
  badHintTitle,
  badHintBody,
  downgradeTitle,
  downgradeBody,
  recipient,
  ironwood,
  older,
  feeHint,
  breakdown,
  shieldedChange,
  details,
  tx,
  block,
  fingerprint,
  expectedFingerprint,
  addressChecks,
  paymentChecks,
}

typedef DemoCatalog = Map<DemoLabel, Map<String, String>>;

class DemoCopy extends InheritedWidget {
  const DemoCopy({required this.catalog, required super.child, super.key});

  static DemoCatalog parse(String json) {
    final values = jsonDecode(json) as Map<String, dynamic>;
    return {
      for (final entry in values.entries)
        DemoLabel.values.byName(entry.key): Map<String, String>.from(
          entry.value as Map,
        ),
    };
  }

  final DemoCatalog catalog;

  @override
  bool updateShouldNotify(DemoCopy oldWidget) => oldWidget.catalog != catalog;
}

extension DemoText on BuildContext {
  String demo(DemoLabel label, [Object? first, Object? second]) {
    final catalog = dependOnInheritedWidgetOfExactType<DemoCopy>()!.catalog;
    final language = Localizations.localeOf(this).languageCode;
    final text = catalog[label]![language]!;
    return text
        .replaceAll('{0}', first?.toString() ?? '')
        .replaceAll('{1}', second?.toString() ?? '');
  }
}

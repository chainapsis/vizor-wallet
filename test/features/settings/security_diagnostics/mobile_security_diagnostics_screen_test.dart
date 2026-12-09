@Tags(['mobile'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/config/support_contact.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/privacy/privacy_mask.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/address_book/models/address_book_contact.dart';
import 'package:zcash_wallet/src/features/address_book/providers/address_book_provider.dart';
import 'package:zcash_wallet/src/features/settings/security_diagnostics/mobile_security_diagnostics_screen.dart';
import 'package:zcash_wallet/src/features/settings/security_diagnostics/security_diagnostics_report.dart';
import 'package:zcash_wallet/src/features/settings/security_diagnostics/support_diagnostics_source.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

import '../../../fakes/fake_sync_notifier.dart';

const _txid =
    '0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20';
final _address = 'u1${'c' * 211}';

AppBootstrapState _bootstrap({required bool privacyMode}) => AppBootstrapState(
  initialLocation: '/settings/security-diagnostics',
  initialAccountState: const AccountState(
    accounts: [AccountInfo(uuid: 'account-1', name: 'Main', order: 0)],
    activeAccountUuid: 'account-1',
    activeAddress: 'u1self',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: defaultRpcEndpointConfig('main'),
  explorerUrlTemplate: '',
  themeMode: ThemeMode.dark,
  privacyModeEnabled: privacyMode,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

rust_sync.SecurityDiagnosticSend _send(String txid, {int? minedHeight}) =>
    rust_sync.SecurityDiagnosticSend(
      txidHex: txid,
      expiryHeight: 3610518,
      minedHeight: minedHeight,
      blockTime: minedHeight == null ? null : 1795600000,
      accountBalanceDelta: -350010000,
      expiredUnmined: false,
      recipients: [
        rust_sync.SecurityDiagnosticRecipient(
          address: _address,
          valueZatoshi: BigInt.from(350000000),
          outputPool: 4,
          hasMemo: false,
        ),
      ],
    );

class _Source extends SupportDiagnosticsSource {
  _Source({this.pages, this.failSends = false, this.walletBalance});

  final rust_sync.WalletBalance? walletBalance;

  /// Pages of sends keyed by the cursor that requests them.
  final Map<String?, rust_sync.SecurityDiagnostics>? pages;
  bool failSends;
  final sendRequests = <String?>[];
  int reads = 0;

  @override
  Future<InstallIntegrity?> install() async =>
      const InstallIntegrity(installingPackage: 'com.aurora.store');

  @override
  Future<rust_sync.SecurityDiagnostics> sends(
    WidgetRef ref, {
    String? beforeTxidHex,
  }) async {
    reads++;
    sendRequests.add(beforeTxidHex);
    if (failSends) throw StateError('db busy');
    return pages?[beforeTxidHex] ??
        rust_sync.SecurityDiagnostics(
          sends: [_send(_txid, minedHeight: 3610400)],
          hasMore: false,
        );
  }

  @override
  Future<rust_sync.SecurityDiagnosticUnminedSends> unminedSends(
    WidgetRef ref,
  ) async {
    reads++;
    return rust_sync.SecurityDiagnosticUnminedSends(
      sends: [_send(_txid)],
      hasMore: false,
    );
  }

  @override
  Future<rust_sync.WalletBalance> balance(WidgetRef ref) async {
    reads++;
    return walletBalance ?? (throw StateError('no balance in this test'));
  }

  @override
  Future<SupportDiagnosticsMigration> migration(WidgetRef ref) async =>
      throw StateError('no migration');

  @override
  SupportDiagnosticsSync sync(WidgetRef ref) => const SupportDiagnosticsSync(
    phase: 'scan',
    isSyncing: false,
    isComplete: true,
    scannedHeight: 3643105,
    chainTipHeight: 3643105,
    percentage: 100,
  );

  @override
  SupportDiagnosticsAccount account(WidgetRef ref) =>
      const SupportDiagnosticsAccount(
        kind: 'software',
        birthdayHeight: 3540001,
        fromWalletLink: false,
      );

  @override
  SupportDiagnosticsNetwork network(WidgetRef ref) =>
      const SupportDiagnosticsNetwork(
        networkName: 'main',
        serverPresetId: 'zec-rocks',
        torEnabled: false,
        torStatus: 'off',
        privateQueries: false,
      );
}

class _Contacts implements AddressBookRepository {
  @override
  Future<List<AddressBookContact>> loadContacts() async => [
    AddressBookContact(
      id: 'c1',
      label: 'Sam',
      network: AddressBookNetwork.zcash,
      address: _address,
      profilePictureId: 'p1',
      createdAtMs: DateTime.utc(2026, 11, 20, 9, 30).millisecondsSinceEpoch,
      updatedAtMs: DateTime.utc(2026, 11, 20, 9, 30).millisecondsSinceEpoch,
    ),
  ];

  @override
  Future<void> saveContacts(List<AddressBookContact> contacts) async {}
}

Widget _app({
  required _Source source,
  required List<String> copied,
  bool privacyMode = false,
  bool copyFails = false,
}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(
        _bootstrap(privacyMode: privacyMode),
      ),
      syncProvider.overrideWith(() => FakeSyncNotifier(SyncState())),
      addressBookRepositoryProvider.overrideWithValue(_Contacts()),
    ],
    child: MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      builder: (_, child) => AppTheme(data: AppThemeData.dark, child: child!),
      home: MobileSecurityDiagnosticsScreen(
        source: source,
        copyText: (text) async {
          if (copyFails) throw StateError('clipboard unavailable');
          copied.add(text);
        },
        now: () => DateTime.utc(2026, 12, 9, 10),
      ),
    ),
  );
}

Future<void> _open(WidgetTester tester, String topic) async {
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(ValueKey('security_diagnostics_topic_$topic')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('security_diagnostics_agree')));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.views.first
      ..physicalSize = const Size(520, 1400)
      ..devicePixelRatio = 1.0;
  });

  testWidgets('the page opens on the topic list and reads nothing', (
    tester,
  ) async {
    final source = _Source();
    await tester.pumpWidget(_app(source: source, copied: []));
    await tester.pumpAndSettle();

    expect(find.text('Support diagnostics'), findsOneWidget);
    expect(find.text("A send I didn't make"), findsOneWidget);
    expect(find.text('Balance or sync looks wrong'), findsOneWidget);
    expect(find.text('A send failed or is stuck'), findsOneWidget);
    expect(find.text('Something else'), findsOneWidget);
    expect(source.reads, 0);
  });

  testWidgets('each topic asks for consent, and back returns to the list', (
    tester,
  ) async {
    final source = _Source();
    await tester.pumpWidget(_app(source: source, copied: []));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('security_diagnostics_topic_balance-sync')),
    );
    await tester.pumpAndSettle();

    expect(
      find.text('Your balance by pool, including pending and locked amounts'),
      findsOneWidget,
    );
    expect(source.reads, 0);

    // System back from a topic returns to the topic list, not out of the page.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Something else'), findsOneWidget);
    expect(source.reads, 0);
  });

  testWidgets('tapping a send copies its report', (tester) async {
    final copied = <String>[];
    await tester.pumpWidget(_app(source: _Source(), copied: copied));
    await _open(tester, 'unrecognized-send');

    final row = find.byKey(const ValueKey('security_diagnostics_send_$_txid'));
    expect(
      find.descendant(of: row, matching: find.text('Sam')),
      findsOneWidget,
    );
    await tester.tap(row);
    await tester.pumpAndSettle();

    expect(copied, hasLength(1));
    expect(copied.single, contains('topic: unrecognized-send'));
    expect(
      copied.single,
      contains('install.latest.installing: com.aurora.store'),
    );
    expect(copied.single, contains('recipient[0].contact: match'));
    expect(copied.single, isNot(contains(_address)));
    expect(find.text('Report copied'), findsOneWidget);
  });

  testWidgets('the balance topic previews and copies one report', (
    tester,
  ) async {
    final copied = <String>[];
    await tester.pumpWidget(_app(source: _Source(), copied: copied));
    await _open(tester, 'balance-sync');

    final preview = find.byKey(
      const ValueKey('security_diagnostics_report_preview'),
    );
    expect(preview, findsOneWidget);
    final text = tester.widget<Text>(preview).data!;
    expect(text, contains('topic: balance-sync'));
    expect(text, contains('balance: unavailable'));
    expect(text, contains('migration: unavailable'));
    expect(text, contains('account.birthdayHeight: 3540001'));

    await tester.tap(
      find.byKey(const ValueKey('security_diagnostics_copy_report')),
    );
    await tester.pumpAndSettle();
    expect(copied.single, text);
  });

  testWidgets('privacy mode hides amounts in the preview and the copy', (
    tester,
  ) async {
    final zero = BigInt.zero;
    final balance = rust_sync.WalletBalance(
      availability: rust_sync.WalletBalanceAvailability.available,
      transparentAuthority: rust_sync.TransparentBalanceAuthority.current,
      transparentPrivate: false,
      transparent: zero,
      sapling: zero,
      orchard: BigInt.from(25000000),
      ironwood: zero,
      transparentLocked: zero,
      saplingLocked: zero,
      orchardLocked: zero,
      ironwoodLocked: zero,
      transparentPending: zero,
      saplingPending: zero,
      orchardPending: zero,
      ironwoodPending: zero,
      changePendingConfirmation: zero,
      valuePendingSpendability: zero,
      uneconomicValue: zero,
      spendable: BigInt.from(25000000),
      locked: zero,
      total: BigInt.from(25000000),
      pendingSpendable: const [],
      pendingSpendableTipHeight: 3643105,
    );
    final copied = <String>[];
    await tester.pumpWidget(
      _app(
        source: _Source(walletBalance: balance),
        copied: copied,
        privacyMode: true,
      ),
    );
    await _open(tester, 'balance-sync');

    final shown = tester
        .widget<Text>(
          find.byKey(const ValueKey('security_diagnostics_report_preview')),
        )
        .data!;
    expect(shown, contains('balance.spendableZat: ${fixedPrivacyMask()}'));
    expect(shown, isNot(contains('25000000')));

    await tester.tap(
      find.byKey(const ValueKey('security_diagnostics_copy_report')),
    );
    await tester.pumpAndSettle();
    expect(copied.single, shown);
  });

  testWidgets('the stuck-send topic reports unmined sends', (tester) async {
    await tester.pumpWidget(_app(source: _Source(), copied: []));
    await _open(tester, 'stuck-send');
    final text = tester
        .widget<Text>(
          find.byKey(const ValueKey('security_diagnostics_report_preview')),
        )
        .data!;
    expect(text, contains('unmined.count: 1'));
    expect(text, contains('unmined.truncated: no'));
    expect(text, contains('unmined[0].state: pending'));
    expect(text, isNot(contains('balanceDeltaZat')));
  });

  testWidgets('every report shows where to send it', (tester) async {
    final copied = <String>[];
    await tester.pumpWidget(_app(source: _Source(), copied: copied));
    await _open(tester, 'device');

    final email = find.byKey(const ValueKey('security_diagnostics_copy_email'));
    await tester.ensureVisible(email);
    expect(find.text(kVizorSupportEmail), findsOneWidget);
    await tester.tap(email);
    await tester.pumpAndSettle();
    expect(copied, [kVizorSupportEmail]);
    expect(find.text('Support email copied'), findsOneWidget);
  });

  testWidgets('older sends load after the last one shown', (tester) async {
    const olderTxid =
        '2122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f40';
    final source = _Source(
      pages: {
        null: rust_sync.SecurityDiagnostics(
          sends: [_send(_txid, minedHeight: 3610400)],
          hasMore: true,
        ),
        _txid: rust_sync.SecurityDiagnostics(
          sends: [_send(olderTxid, minedHeight: 3600000)],
          hasMore: false,
        ),
      },
    );
    await tester.pumpWidget(_app(source: source, copied: []));
    await _open(tester, 'unrecognized-send');

    final more = find.byKey(const ValueKey('security_diagnostics_show_more'));
    await tester.ensureVisible(more);
    await tester.tap(more);
    await tester.pumpAndSettle();

    expect(source.sendRequests, [null, _txid]);
    expect(
      find.byKey(const ValueKey('security_diagnostics_send_$olderTxid')),
      findsOneWidget,
    );
    expect(more, findsNothing);
  });

  testWidgets('a failed copy says so', (tester) async {
    await tester.pumpWidget(
      _app(source: _Source(), copied: [], copyFails: true),
    );
    await _open(tester, 'device');
    await tester.tap(
      find.byKey(const ValueKey('security_diagnostics_copy_report')),
    );
    await tester.pumpAndSettle();

    expect(find.text("Couldn't copy the report. Try again."), findsOneWidget);
    expect(find.text('Report copied'), findsNothing);
  });

  testWidgets('send amounts follow privacy mode', (tester) async {
    await tester.pumpWidget(
      _app(source: _Source(), copied: [], privacyMode: true),
    );
    await _open(tester, 'unrecognized-send');

    expect(find.textContaining('3.5 ZEC'), findsNothing);
    expect(find.textContaining(fixedPrivacyMask()), findsOneWidget);
  });

  testWidgets('a send copied in privacy mode leaves its amounts out', (
    tester,
  ) async {
    final copied = <String>[];
    await tester.pumpWidget(
      _app(source: _Source(), copied: copied, privacyMode: true),
    );
    await _open(tester, 'unrecognized-send');
    await tester.tap(find.textContaining(fixedPrivacyMask()));
    await tester.pumpAndSettle();

    expect(copied.single, contains('valueZat: ${fixedPrivacyMask()}'));
    expect(copied.single, isNot(contains('350000000')));
  });

  testWidgets('a failed read offers a retry', (tester) async {
    final source = _Source(failSends: true);
    await tester.pumpWidget(_app(source: source, copied: []));
    await _open(tester, 'unrecognized-send');

    expect(find.text("Couldn't read this wallet's history."), findsOneWidget);
    source.failSends = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('security_diagnostics_send_$_txid')),
      findsOneWidget,
    );
  });
}

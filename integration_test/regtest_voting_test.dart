import 'dart:io';
import 'dart:convert';

import 'package:flutter/material.dart' show InkWell;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_signing_service.dart';
import 'package:zcash_wallet/src/core/config/network_config.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import 'package:zcash_wallet/src/core/storage/wallet_paths.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/features/voting/voting_flow_models.dart';
import 'package:zcash_wallet/src/providers/voting/voting_session_provider.dart';
import 'package:zcash_wallet/src/providers/voting/voting_submission_job_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

import 'support/desktop_onboarding_flow.dart';
import 'package:zcash_wallet/src/features/voting/screens/voting_polls_screen.dart';
import 'support/voting_request_regtest.dart';
import 'support/voting_discovery_regtest.dart';
import 'package:zcash_wallet/src/providers/voting/voting_home_entry_provider.dart';

const _mnemonic =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon '
    'abandon abandon about';
const _bip39Passphrase = 'TREZOR';
const _password = 'Vizor123!';
const _ledger = bool.fromEnvironment('ZCASH_E2E_LEDGER_VOTING');
const _finalTally = bool.fromEnvironment('ZCASH_E2E_FINAL_TALLY');
const _ledgerSignerUrl = String.fromEnvironment(
  'VIZOR_LEDGER_REGTEST_SIGNER_URL',
);
const _roundId = String.fromEnvironment('ZCASH_E2E_VOTE_ROUND_ID');
const _reuseMigratedWallet = bool.fromEnvironment(
  'ZCASH_E2E_REUSE_MIGRATED_WALLET',
);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(initializeZcashWalletRuntime);

  testWidgets('imports an Ironwood wallet and completes a real regtest vote', (
    tester,
  ) async {
    if (_roundId.length != 64) {
      fail('ZCASH_E2E_VOTE_ROUND_ID must be a 64-character round id.');
    }
    addTearDown(_cleanupE2eWalletState);
    if (!_reuseMigratedWallet || _ledger) {
      await _cleanupE2eWalletState();
    }

    var ledgerSignatures = 0;
    await tester.pumpWidget(
      await buildBootstrappedZcashWalletApp(
        overrides: [
          ...votingDiscoveryRegtestOverrides(),
          if (useVotingRequest)
            votingLinkClipboardProvider.overrideWithValue(
              () async => regtestVotingLink(_roundId),
            ),
          if (_ledger)
            ledgerVotingPcztSignerProvider.overrideWith((ref) {
              return (accountUuid, pczt) async {
                final signatures = await _signRegtestPczt(pczt);
                ledgerSignatures += signatures.length;
                _log(
                  'Ledger returned ${signatures.length} verified signatures',
                );
                return signatures;
              };
            }),
        ],
      ),
    );
    if (_ledger) {
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ZcashWalletApp)),
      );
      await container.read(accountProvider.future);
      await container
          .read(appSecurityProvider.notifier)
          .preparePasswordSetup(_password);
      final account = await _ledgerRequest('/account') as Map<String, dynamic>;
      await container
          .read(accountProvider.notifier)
          .importLedgerAccount(
            name: 'Regtest Ledger',
            ufvk: account['ufvk'] as String,
            seedFingerprint: (account['seed_fingerprint'] as List).cast<int>(),
            zip32Index: account['account_index'] as int,
            birthdayHeight: 500,
          );
      container.read(appSecurityProvider.notifier).commitPasswordSetup();
      final imported = (await container.read(
        accountProvider.future,
      )).accounts.single;
      expect(imported.isHardware, isTrue);
      expect(imported.hardwareSignerKind?.name, 'ledger');
      expect(
        await container.read(accountProvider.notifier).getActiveMnemonic(),
        isNull,
      );
    } else if (_reuseMigratedWallet) {
      _log('opening wallet preserved by the Orchard-to-Ironwood E2E');
      await tester.pump(const Duration(milliseconds: 500));
      if (tester.any(find.byKey(const ValueKey('unlock_password_field')))) {
        await _enterText(
          tester,
          const ValueKey('unlock_password_field'),
          _password,
        );
        await _tapButton(tester, const ValueKey('unlock_submit_button'));
      }
    } else {
      _log('importing deterministic Ironwood-funded wallet');
      await _tapButton(tester, const ValueKey('welcome_import_wallet_button'));
      await _tap(
        tester,
        const ValueKey('desktop_import_secret_passphrase_card'),
      );
      await _enterText(
        tester,
        const ValueKey('import_mnemonic_first_word_field'),
        _mnemonic,
      );
      await _tapButton(tester, const ValueKey('bip39_passphrase_action'));
      await _enterText(
        tester,
        const ValueKey('bip39_passphrase_field'),
        _bip39Passphrase,
      );
      await _tapButton(tester, const ValueKey('bip39_passphrase_save_button'));
      await _tapButton(tester, const ValueKey('import_secret_submit_button'));
      await _tapButton(tester, const ValueKey('import_birthday_skip_button'));
      await _tapButton(
        tester,
        const ValueKey('unknown_birthday_confirm_button'),
      );
      await finishDesktopAccountCustomisation(tester);
      await _enterText(
        tester,
        const ValueKey('set_password_password_field'),
        _password,
      );
      await _enterText(
        tester,
        const ValueKey('set_password_confirm_field'),
        _password,
      );
      await _tapButton(tester, const ValueKey('set_password_submit_button'));
    }

    await _pumpUntil(
      tester,
      () => tester.any(
        find.byKey(const ValueKey('home_desktop_balance_amount_text')),
      ),
      description: 'Ironwood balance to sync',
      timeout: const Duration(minutes: 5),
    );

    // Desktop has a permanent sidebar entry. Exercise the same discovery
    // endpoint explicitly because it has no mobile Home refresh lifecycle.
    final homeContainer = ProviderScope.containerOf(
      tester.element(
        find.byKey(const ValueKey('home_desktop_balance_amount_text')),
      ),
    );
    await homeContainer.read(votingHomeRefreshProvider).refresh();
    await expectRegtestDiscoveryPersisted(homeContainer);

    _log('opening signed regtest voting round $_roundId');
    await _tap(tester, const ValueKey('sidebar_voting_button'));
    if (useVotingRequest) {
      await _tapButton(tester, const ValueKey('voting_paste_link'));
      await waitForVotingReview(tester);
    } else {
      await _tapButton(
        tester,
        ValueKey('voting_poll_action_$_roundId'),
        timeout: const Duration(minutes: 2),
      );
    }
    final providerContainer = ProviderScope.containerOf(
      tester.element(find.byKey(const ValueKey('sidebar_voting_button'))),
    );
    await _pumpUntil(
      tester,
      () {
        final session = providerContainer.read(votingSessionProvider(_roundId));
        return session.hasError || session.value?.round != null;
      },
      description: 'voting session round to load',
      timeout: const Duration(minutes: 2),
    );
    var session = providerContainer.read(votingSessionProvider(_roundId));
    if (session.hasError) {
      fail('Voting session failed to load: ${session.error}');
    }
    await _pumpUntil(
      tester,
      () {
        session = providerContainer.read(votingSessionProvider(_roundId));
        final value = session.value;
        return session.hasError ||
            value?.error != null ||
            value?.hasConfirmedVotingEligibility == true;
      },
      description: 'Ironwood voting eligibility to confirm',
      timeout: const Duration(minutes: 10),
    );
    if (session.hasError) {
      fail('Voting eligibility failed: ${session.error}');
    }
    final eligibleSession = session.value!;
    if (!eligibleSession.hasConfirmedVotingEligibility) {
      fail(
        'Voting eligibility was rejected: '
        '${eligibleSession.error?.message ?? 'unknown error'}',
      );
    }
    _log(
      'eligibility confirmed at '
      '${eligibleSession.eligibleWeightZatoshi} zatoshi',
    );

    if (_finalTally) {
      expect(eligibleSession.eligibleWeightZatoshi, BigInt.from(12500000));
    }
    final accountUuid = eligibleSession.accountUuid;
    expect(accountUuid, isNotNull);
    final draftKey = VotingSessionKey(
      roundId: _roundId,
      accountUuid: accountUuid!,
    );

    if (useVotingRequest) {
      expect(
        providerContainer
            .read(votingSubmissionJobProvider(draftKey))
            .isInFlight,
        isFalse,
      );
      expect(
        providerContainer.read(votingDraftProvider(draftKey)).isEmpty,
        isTrue,
      );
    } else {
      for (var proposalId = 1; proposalId <= 4; proposalId++) {
        await _scrollUntilVisible(
          tester,
          ValueKey('voting_proposal_${proposalId}_option_0'),
        );
        await _tap(
          tester,
          ValueKey('voting_proposal_${proposalId}_option_0'),
          timeout: const Duration(minutes: 10),
        );
        await _pumpUntil(
          tester,
          () =>
              providerContainer
                  .read(votingDraftProvider(draftKey))
                  .choices[proposalId] ==
              0,
          description: 'proposal $proposalId selection to persist',
        );
        _log('selected proposal $proposalId');
      }
      expect(providerContainer.read(votingDraftProvider(draftKey)).choices, {
        1: 0,
        2: 0,
        3: 0,
        4: 0,
      });
      await _scrollUntilVisible(
        tester,
        const ValueKey('voting_review_answers_button'),
      );
      await _tapButton(tester, const ValueKey('voting_review_answers_button'));
    }
    await _tapButton(tester, const ValueKey('voting_confirm_submit_button'));

    _log('waiting for real delegation, commitment, and share proofs');
    await _pumpUntil(
      tester,
      () {
        final job = providerContainer.read(
          votingSubmissionJobProvider(draftKey),
        );
        if (job.errorMessage != null) fail('${job.errorMessage}');
        final session = providerContainer.read(votingSessionProvider(_roundId));
        if (session.hasError) fail('Voting session failed: ${session.error}');
        if (session.value?.error != null) {
          fail('${session.value!.error!.message}');
        }
        return tester.any(
          find.byKey(const ValueKey('voting_submission_done_button')),
        );
      },
      description: 'confirmed voting receipt',
      timeout: const Duration(minutes: 40),
    );
    final done = find.byKey(const ValueKey('voting_submission_done_button'));
    final button = tester.widget<AppButton>(done);
    expect(button.onPressed, isNotNull);
    if (_ledger) expect(ledgerSignatures, 1);
    _log(
      'vote completed and confirmation receipt is actionable; ledgerSignatures=$ledgerSignatures',
    );
  }, timeout: const Timeout(Duration(minutes: 45)));
}

Future<void> _scrollUntilVisible(WidgetTester tester, Key key) async {
  final finder = find.byKey(key);
  if (tester.any(finder)) {
    await tester.ensureVisible(finder);
    return;
  }
  final scrollable = find.byType(Scrollable).last;
  await _pumpUntil(
    tester,
    () => tester.any(scrollable),
    description: 'poll list for $key',
  );
  await tester.scrollUntilVisible(
    finder,
    300,
    scrollable: scrollable,
    maxScrolls: 20,
  );
  await tester.pump(const Duration(milliseconds: 250));
}

Future<void> _cleanupE2eWalletState() async {
  if (kZcashDefaultNetworkName != ZcashNetwork.regtest.name) {
    throw StateError('Refusing cleanup outside regtest.');
  }
  rust_sync.setSyncMode(mode: 0);
  rust_sync.cancelFullSync();
  rust_sync.stopMempoolObserver();
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  while ((rust_sync.isSyncRunning() || rust_sync.isMempoolObserverRunning()) &&
      DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  final dbName = await getWalletDbName();
  await AppSecureStore.instance.deleteAll();
  final supportDir = await getWalletSupportDirectory();
  if (!supportDir.existsSync()) return;
  for (final name in [
    dbName,
    '$dbName-shm',
    '$dbName-wal',
    '$dbName.voting',
    '$dbName.voting-journal',
    '$dbName.voting-shm',
    '$dbName.voting-wal',
  ]) {
    final file = File('${supportDir.path}${Platform.pathSeparator}$name');
    if (file.existsSync()) file.deleteSync();
  }
}

Future<void> _tapButton(
  WidgetTester tester,
  Key key, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final finder = find.byKey(key);
  await _pumpUntil(
    tester,
    () {
      if (!tester.any(finder)) return false;
      final widget = tester.widget(finder);
      return widget is! AppButton || widget.onPressed != null;
    },
    description: '$key button to enable',
    timeout: timeout,
  );
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 250));
  final inkWell = find.descendant(of: finder, matching: find.byType(InkWell));
  final hitTestable = tester.any(inkWell)
      ? inkWell.hitTestable()
      : finder.hitTestable();
  await _pumpUntil(
    tester,
    () => tester.any(hitTestable),
    description: '$key button to become hit-testable',
    timeout: timeout,
  );
  await tester.tap(hitTestable);
  await tester.pump(const Duration(milliseconds: 250));
}

Future<void> _tap(
  WidgetTester tester,
  Key key, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final finder = find.byKey(key);
  await _pumpUntil(
    tester,
    () => tester.any(finder),
    description: '$key to appear',
    timeout: timeout,
  );
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 250));
  final inkWell = find.descendant(of: finder, matching: find.byType(InkWell));
  if (tester.any(inkWell)) {
    await _pumpUntil(
      tester,
      () => tester.widget<InkWell>(inkWell).onTap != null,
      description: '$key InkWell to enable',
      timeout: timeout,
    );
    final hitTestable = inkWell.hitTestable();
    if (tester.any(hitTestable)) {
      await tester.tap(hitTestable);
    } else {
      tester.widget<InkWell>(inkWell).onTap!.call();
    }
  } else {
    final hitTestable = finder.hitTestable();
    await _pumpUntil(
      tester,
      () => tester.any(hitTestable),
      description: '$key to become hit-testable',
      timeout: timeout,
    );
    await tester.tap(hitTestable);
  }
  await tester.pump(const Duration(milliseconds: 250));
}

Future<void> _enterText(WidgetTester tester, Key key, String text) async {
  final editable = find.descendant(
    of: find.byKey(key),
    matching: find.byType(EditableText),
  );
  await _pumpUntil(
    tester,
    () => tester.any(editable),
    description: '$key text field',
  );
  await tester.tap(editable);
  await tester.enterText(editable, text);
  await tester.pump(const Duration(milliseconds: 100));
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  required String description,
  Duration timeout = const Duration(seconds: 30),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (condition()) return;
    await tester.pump(const Duration(milliseconds: 100));
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  fail('Timed out waiting for $description.');
}

void _log(String message) {
  debugPrint('[voting-regtest-e2e] $message');
}

Future<List<LedgerVotingSignature>> _signRegtestPczt(List<int> pczt) async {
  final signatures = await _ledgerRequest('/sign', pczt) as List;
  return signatures
      .map(
        (dynamic signature) => LedgerVotingSignature(
          pool: signature['pool'] as int,
          actionIndex: signature['action_index'] as int,
          signature: (signature['signature'] as List).cast<int>(),
        ),
      )
      .toList();
}

Future<dynamic> _ledgerRequest(String path, [List<int>? pczt]) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
  try {
    final uri = Uri.parse('$_ledgerSignerUrl$path');
    final request = await client.openUrl(pczt == null ? 'GET' : 'POST', uri);
    if (pczt != null) {
      request.contentLength = pczt.length;
      request.add(pczt);
    }
    final response = await request.close().timeout(const Duration(minutes: 6));
    final body = await utf8.decoder.bind(response).join();
    if (response.statusCode != 200) {
      throw StateError('Ledger helper HTTP ${response.statusCode}: $body');
    }
    return jsonDecode(body);
  } finally {
    client.close(force: true);
  }
}

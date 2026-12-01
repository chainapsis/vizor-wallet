// Proxy delegation through the real app on a full local stack: Ironwood
// regtest, a PIR server and a vote chain with two registered
// delegates. Run it with scripts/e2e/flutter-macos-regtest-proxy-delegation.sh,
// which brings the stack up, funds this wallet through the real migration
// and passes every define read here.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart' show OffsetLayer;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:zcash_wallet/src/core/widgets/app_tooltip.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_models.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_presentation.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_providers.dart';
import 'package:zcash_wallet/src/features/voting/proxy/widgets/proxy_delegate_widgets.dart';
import 'package:zcash_wallet/src/features/voting/voting_flow_models.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/providers/voting/voting_home_entry_provider.dart';
import 'package:zcash_wallet/src/providers/voting/voting_session_provider.dart';
import 'package:zcash_wallet/src/providers/voting/voting_state.dart';
import 'package:zcash_wallet/src/providers/voting/voting_submission_job_provider.dart';

import 'support/desktop_regtest_flow.dart';
import 'support/mobile_voting_regtest_flow.dart'
    show buildMobileVotingRegtestApp, initializeMobileVotingRegtestRuntime;

const _roundId = String.fromEnvironment('ZCASH_E2E_VOTE_ROUND_ID');
const _gatewayUrl = String.fromEnvironment('ZCASH_E2E_VOTING_GATEWAY_URL');
const _delegateA = String.fromEnvironment('ZCASH_E2E_PROXY_DELEGATE_A');
const _delegateB = String.fromEnvironment('ZCASH_E2E_PROXY_DELEGATE_B');

/// A folder name under the app's temp directory (the sandbox allows no
/// other) to save a screenshot of each delegation screen in, for reviewing
/// the screens by eye; unset saves none.
const _screenshotDir = String.fromEnvironment('ZCASH_E2E_SCREENSHOT_DIR');

/// Delegate A's share of the wallet's ballots, in basis points.
const _shareA = 2500;

/// Delegate B's share.
const _shareB = 5000;

/// The option the wallet's own vote picks on every proposal.
const _keptOption = 0;

/// The English copy the app shows, which the test finds widgets by.
final _l10n = lookupAppLocalizations(const ui.Locale('en'));

/// A delegate the harness registered and ballots for, which the test
/// features: `<index>:<o1,o2,…>:<handle>:<sv1 address>`.
class _HarnessDelegate {
  factory _HarnessDelegate(String define) {
    final parts = define.split(':');
    if (parts.length != 4) {
      fail(
        'A harness delegate is <index>:<options>:<handle>:<address>: $define',
      );
    }
    return _HarnessDelegate._(
      int.parse(parts[0]),
      parts[1].split(',').map(int.parse).toList(growable: false),
      parts[2],
      parts[3],
    );
  }

  _HarnessDelegate._(this.index, this.options, this.handle, this.address);

  /// Registry index `d`.
  final int index;

  /// The ballot the harness posts for it, one option per proposal.
  final List<int> options;

  /// The handle its registry entry carries.
  final String handle;

  /// The entry's account address, `sv1…`.
  final String address;

  /// The app's featured row for it, as Vizor's app data would name it.
  FeaturedDelegate get featured => FeaturedDelegate(
    index: index,
    handle: handle,
    address: address,
    displayName: 'Regtest $handle',
  );

  /// The address's fingerprint: the first 16 data characters after `sv1`,
  /// grouped by four.
  String get fingerprint {
    final data = address.substring('sv1'.length, 'sv1'.length + 16);
    return [for (var i = 0; i < 16; i += 4) data.substring(i, i + 4)].join('-');
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(initializeMobileVotingRegtestRuntime);

  testWidgets(
    'delegates to a listed and a searched delegate, votes the rest and sees them counted',
    (tester) async {
      if (_roundId.length != 64) {
        fail('ZCASH_E2E_VOTE_ROUND_ID must be a 64-character round id.');
      }
      final a = _HarnessDelegate(_delegateA);
      final b = _HarnessDelegate(_delegateB);
      addTearDown(cleanupDesktopRegtestWallet);

      // The harness's delegates stand in for Vizor's featured rows, which
      // ship empty on every network.
      await tester.pumpWidget(
        await buildMobileVotingRegtestApp(
          overrides: [
            proxyFeaturedDelegatesProvider.overrideWithValue([
              a.featured,
              b.featured,
            ]),
          ],
        ),
      );
      const unlock = ValueKey('unlock_password_field');
      const welcome = ValueKey('welcome_import_wallet_button');
      const home = ValueKey('home_desktop_balance_amount_text');
      await pumpUntil(
        tester,
        () => [unlock, welcome, home].any((key) => tester.any(find.byKey(key))),
        description: 'the app to open',
      );
      if (tester.any(find.byKey(unlock))) {
        e2eLog('opening the wallet funded by the migration run');
        await unlockDesktopRegtestWallet(tester);
      } else if (tester.any(find.byKey(welcome))) {
        // An earlier run's teardown removed the wallet; its funds are still
        // on the chain under the same seed.
        e2eLog('importing the funded wallet');
        await importDesktopRegtestWallet(tester);
      }
      final container = ProviderScope.containerOf(
        tester.element(find.byKey(home)),
      );
      await pumpUntil(
        tester,
        () => container.read(syncProvider).value?.isSyncComplete == true,
        description: 'the Ironwood balance to sync',
        timeout: const Duration(minutes: 5),
      );
      await container.read(votingHomeRefreshProvider).refresh();

      e2eLog('opening proxy round $_roundId');
      await tapAppWidget(tester, const ValueKey('sidebar_voting_button'));
      await _scrollTo(tester, 'voting_poll_action_', _roundId);
      await tapAppButton(
        tester,
        ValueKey('voting_poll_action_$_roundId'),
        timeout: const Duration(minutes: 2),
      );
      late VotingSessionState session;
      await pumpUntil(
        tester,
        () {
          final value = container.read(votingSessionProvider(_roundId)).value;
          if (value?.hasConfirmedVotingEligibility != true) return false;
          session = value!;
          return true;
        },
        failIf: () {
          final state = container.read(votingSessionProvider(_roundId));
          if (state.hasError) return 'session failed: ${state.error}';
          return state.value?.error?.message.toString();
        },
        description: 'Ironwood voting eligibility',
        timeout: const Duration(minutes: 10),
      );
      final accountUuid = session.accountUuid!;
      final draftKey = VotingSessionKey(
        roundId: _roundId,
        accountUuid: accountUuid,
      );
      e2eLog('eligible for ${session.eligibleWeightZatoshi} zatoshi');

      // The round's delegation line → PD-2: browse the featured rows, which
      // name both delegates with the address and handle of their entries.
      await tapAppButton(
        tester,
        const ValueKey('proxy_let_delegate_vote'),
        timeout: const Duration(minutes: 2),
      );
      for (final delegate in [a, b]) {
        await pumpUntil(
          tester,
          () => tester.any(
            find.byKey(ValueKey('proxy_delegate_row_${delegate.index}')),
          ),
          failIf: () => tester.any(find.text(_l10n.proxyNotReviewed))
              ? 'a harness delegate is listed as not reviewed'
              : null,
          description: 'listed delegate ${delegate.index} in browse',
          timeout: const Duration(minutes: 2),
        );
      }
      final listed = container.read(proxyDirectoryProvider).value!;
      expect(
        listed.map((entry) => entry.index),
        containsAll([a.index, b.index]),
      );
      expect(
        listed.where((entry) => entry.reviewed).map((e) => e.index),
        containsAll([a.index, b.index]),
        reason: "both delegates' entries match their featured rows",
      );
      for (final delegate in [a, b]) {
        final entry = listed.singleWhere((e) => e.index == delegate.index);
        expect(
          (entry.address, entry.fingerprint),
          (delegate.address, delegate.fingerprint),
        );
      }
      e2eLog('browse lists ${listed.length} delegates');
      await _shot(tester, '01-browse');

      // PD-2: A from the list, then B in the add dialog by exact handle
      // search over the registry cache.
      await tapAppWidget(tester, ValueKey('proxy_delegate_row_${a.index}'));
      await tapAppButton(
        tester,
        const ValueKey('proxy_directory_add_unlisted'),
      );
      await enterAppText(tester, const ValueKey('proxy_add_field'), b.handle);
      final addField = tester.widget<EditableText>(
        find.descendant(
          of: find.byKey(const ValueKey('proxy_add_field')),
          matching: find.byType(EditableText),
        ),
      );
      expect(addField.textInputAction, TextInputAction.search);
      addField.onSubmitted?.call(addField.controller.text);
      // The delegates the add dialog found.
      List<ProxyDelegateListing> found() => [
        for (final row in tester.widgetList<ProxyDelegateListRow>(
          find.descendant(
            of: find.byKey(const ValueKey('proxy_add_dialog')),
            matching: find.byType(ProxyDelegateListRow),
          ),
        ))
          row.entry,
      ];
      await pumpUntil(
        tester,
        () => found().any(
          (entry) =>
              entry.index == b.index &&
              entry.reviewed &&
              entry.handle == b.handle,
        ),
        failIf: () => switch (found()) {
          final entries
              when entries.isNotEmpty &&
                  !entries.any((entry) => entry.index == b.index) =>
            'searching @${b.handle} found ${entries.map((e) => e.index)}',
          _ => null,
        },
        description: 'delegate ${b.index} found by @${b.handle}',
        timeout: const Duration(minutes: 2),
      );
      e2eLog('handle search found delegate ${b.index} as @${b.handle}');
      await _shot(tester, '02-handle-search');
      // B is on the list behind the dialog too, so its row shows twice.
      await tapAppWidget(
        tester,
        ValueKey('proxy_delegate_row_${b.index}'),
        within: const ValueKey('proxy_add_dialog'),
      );
      await tapAppButton(tester, const ValueKey('proxy_add_done'));
      final draft = container.read(proxyAllocationDraftProvider(draftKey));
      expect(draft.delegates.map((d) => d.entry.index), [a.index, b.index]);
      // A choice carries what the user picked: the entry's address and
      // handle.
      expect(draft.delegates.map((d) => d.entry.address), [
        a.address,
        b.address,
      ]);
      expect(draft.delegates.map((d) => d.entry.handle), [a.handle, b.handle]);

      // PD-5: a ZEC amount for each delegate; the wallet keeps the rest.
      await tapAppButton(tester, const ValueKey('proxy_picker_continue'));
      // Kept here: the provider is disposed once the voting screens close.
      final round = await _waitForValue(
        tester,
        () => container.read(proxyRoundContextProvider(draftKey)),
        description: 'the round context',
      );
      await tapAppWidget(tester, const ValueKey('proxy_split_mode_custom'));
      // The split asked for, in whole ballots rounded down, which the
      // planner and the tally must both keep to.
      final eligible = round.eligibleBallots;
      final requested = {
        for (final (delegate, bps) in [(a, _shareA), (b, _shareB)])
          delegate.index: eligible * BigInt.from(bps) ~/ BigInt.from(10000),
      };
      final kept = eligible - requested[a.index]! - requested[b.index]!;
      expect(kept, greaterThan(BigInt.zero));
      for (final delegate in [a, b]) {
        await enterAppText(
          tester,
          ValueKey('proxy_allocation_amount_${delegate.index}'),
          formatProxyBallotsNumber(requested[delegate.index]!),
        );
      }
      final preview = await _waitForValue(
        tester,
        () => container.read(proxyAllocationPreviewProvider(draftKey)),
        description: 'the planner preview',
      );
      final planned = {
        for (final delegation in preview.delegations)
          delegation.delegateIndex: delegation.ballots,
      };
      e2eLog(
        'planned: ${planned[a.index]} to ${a.index}, ${planned[b.index]} to '
        '${b.index}, ${preview.keptBallots} kept, ${preview.dcCount} DCs',
      );
      expect(planned, requested);
      expect(preview.keptBallots, kept);
      await _shot(tester, '03-allocation');

      // Done returns to the round's questions, which now show the split.
      // A delegation that keeps a share is submitted with its answers.
      await tapAppButton(tester, const ValueKey('proxy_allocation_done'));
      await pumpUntil(
        tester,
        () => tester.any(find.byKey(const ValueKey('proxy_line_edit'))),
        description: 'the round to show the split',
        timeout: const Duration(minutes: 2),
      );
      await _shot(tester, '04-questions-split');
      final proposals = proposalsFromRound(session.round!);
      final proposalIds = proposals.map((proposal) => proposal.id).toList();
      for (final proposalId in proposalIds) {
        await tapAppWidget(
          tester,
          ValueKey('voting_proposal_${proposalId}_option_$_keptOption'),
          timeout: const Duration(minutes: 5),
        );
        await pumpUntil(
          tester,
          () =>
              container
                  .read(votingDraftProvider(draftKey))
                  .choices[proposalId] ==
              _keptOption,
          description: 'proposal $proposalId selection to persist',
        );
      }
      await _shot(tester, '05-questions-answered');
      await tapAppButton(
        tester,
        const ValueKey('voting_review_answers_button'),
      );

      // One review: the pre-proving check proves both registry entries
      // from the participation RPC, then one submit commits the delegation and
      // starts the vote job, which sends it before the kept share's casts.
      await pumpUntil(
        tester,
        () {
          final checks = container
              .read(proxyDelegateChecksProvider(draftKey))
              .value;
          // One check per chosen delegate, in the draft's order, and the
          // review's rows drawn, which wait for the round's facts too.
          return checks != null &&
              checks.length == 2 &&
              checks.every((checked) => checked.check == DelegateCheck.ok) &&
              [a, b].every(
                (delegate) => tester.any(
                  find.byKey(ValueKey('proxy_review_row_${delegate.index}')),
                ),
              );
        },
        failIf: () {
          if (tester.any(
            find.byKey(const ValueKey('proxy_review_cannot_verify')),
          )) {
            return 'the registry check could not verify the delegates';
          }
          for (final index in [a.index, b.index]) {
            if (tester.any(
              find.byKey(ValueKey('proxy_review_refused_$index')),
            )) {
              return 'delegate $index was refused at review';
            }
          }
          return null;
        },
        description: 'both delegates to pass the registry check',
        timeout: const Duration(minutes: 3),
      );
      // Confirm shows each delegate's index and fingerprint from the proven
      // entry, in the row's details bubble.
      final confirmed = container
          .read(proxyDelegateChecksProvider(draftKey))
          .value!;
      for (final (position, delegate) in [a, b].indexed) {
        final proven = confirmed[position].listing!;
        expect(
          (proven.index, proven.address, proven.fingerprint),
          (delegate.index, delegate.address, delegate.fingerprint),
        );
        final details = tester.widget<AppTooltip>(
          find.descendant(
            of: find.byKey(ValueKey('proxy_review_row_${delegate.index}')),
            matching: find.byKey(
              ValueKey('proxy_delegate_details_${delegate.index}'),
            ),
          ),
        );
        expect(
          details.richMessage!.toPlainText(),
          allOf(
            contains(_l10n.proxyDelegateNumber(delegate.index)),
            contains(delegate.fingerprint),
          ),
        );
      }
      e2eLog('both delegates passed the registry check');
      await _shot(tester, '06-review');
      await tapAppWidget(tester, const ValueKey('proxy_finality_checkbox'));
      await tapAppButton(
        tester,
        const ValueKey('voting_confirm_submit_button'),
      );

      // One progress screen: the 0x09 batch and its shares, then the kept
      // ballot's casts, through the vote receipt.
      e2eLog('waiting for the delegation and the kept vote to land');
      await _shot(tester, '07-progress');
      await pumpUntil(
        tester,
        () => tester.any(
          find.byKey(const ValueKey('voting_submission_done_button')),
        ),
        failIf: () {
          for (final key in const [
            'proxy_confirm_error',
            'proxy_progress_not_counted',
            'proxy_progress_refused',
          ]) {
            if (tester.any(find.byKey(ValueKey(key)))) {
              return '$key: ${textForKey(tester, ValueKey(key)) ?? '<no text>'}';
            }
          }
          final job = container.read(votingSubmissionJobProvider(draftKey));
          if (job.errorMessage != null) return '${job.errorMessage}';
          return container
              .read(votingSessionProvider(_roundId))
              .value
              ?.error
              ?.message
              .toString();
        },
        description: 'the vote receipt',
        timeout: const Duration(minutes: 30),
      );
      // Held while it settles: the status screen reads only local progress.
      final statusRead = container.listen(
        proxyAllocationStatusProvider(draftKey),
        (_, _) {},
      );
      final status = await _waitForValue(
        tester,
        statusRead.read,
        description: 'the committed delegation',
      );
      statusRead.close();
      expect(
        status.delegations.map((view) => view.stage).toSet(),
        {ProxyDelegationStage.handedOff},
        reason: 'the vote job completes only once the delegation is handed off',
      );
      e2eLog('delegation sent and kept vote confirmed');
      await _shot(tester, '08-done');

      // The delegates ballot with MsgSubmitDelegateBallot from their own
      // keys.
      await ironwoodDriverPost(
        _gatewayUrl,
        '/delegate-ballots',
        timeout: const Duration(minutes: 6),
      );
      e2eLog('the delegates posted their ballots');

      // Done returns to the poll list; the voted round shows each question
      // with the kept vote and both delegates' ballots.
      await tapAppButton(
        tester,
        const ValueKey('voting_submission_done_button'),
      );
      await _scrollTo(tester, 'voting_poll_action_', _roundId);
      await tapAppButton(tester, ValueKey('voting_poll_action_$_roundId'));
      await pumpUntil(
        tester,
        () =>
            tester.any(find.byKey(const ValueKey('proxy_delegation_summary'))),
        description: 'the round status with the delegation',
        timeout: const Duration(minutes: 2),
      );
      await _waitForBallots(
        tester,
        container,
        draftKey,
        [a, b],
        DelegateBallotKind.submitted,
        description: 'both ballots listed',
        timeout: const Duration(minutes: 2),
      );
      await _shot(tester, '09-status-ballots');
      final untilClose = round.voteEndTime.difference(DateTime.now());
      e2eLog(
        'both ballots listed; waiting ${untilClose.inSeconds}s for the close',
      );
      await _waitForBallots(
        tester,
        container,
        draftKey,
        [a, b],
        DelegateBallotKind.counted,
        description: 'both delegations to read Counted',
        timeout: untilClose + const Duration(minutes: 20),
      );
      // Under each question, each delegate's answer reads Counted.
      final counted = '· ${_l10n.proxyCountedLabel}';
      for (final (position, proposal) in proposals.indexed) {
        await _scrollTo(tester, 'proxy_question_status_', proposal.id);
        final lines = find.byKey(
          ValueKey('proxy_question_status_${proposal.id}'),
        );
        final answers = tester
            .widgetList<Text>(
              find.descendant(of: lines, matching: find.byType(Text)),
            )
            .map((text) => text.data ?? '')
            .where((text) => text.endsWith(counted));
        expect(
          answers,
          unorderedEquals([
            for (final delegate in [a, b])
              for (final option in proposal.options)
                if (option.index == delegate.options[position])
                  '${option.label} $counted',
          ]),
          reason: 'question ${proposal.id} shows both delegates\' answers',
        );
      }
      e2eLog('both delegations show Counted');
      await _shot(tester, '10-status-counted');

      // The tally matches a plaintext model of the delegation and the vote.
      final model = <(int, int), BigInt>{};
      void add(int proposal, int option, BigInt ballots) {
        model.update(
          (proposal, option),
          (sum) => sum + ballots,
          ifAbsent: () => ballots,
        );
      }

      for (final (position, proposalId) in proposalIds.indexed) {
        add(proposalId, _keptOption, kept);
        add(proposalId, a.options[position], requested[a.index]!);
        add(proposalId, b.options[position], requested[b.index]!);
      }
      // Counted shows once the round closes, which includes tallying, so the
      // validators may still be committing the tally here.
      final summary = await _tallied();
      final tallied = <(int, int), BigInt>{};
      for (final proposal in summary['proposals'] as List) {
        for (final option in proposal['options'] as List) {
          final value = BigInt.parse('${option['total_value'] ?? 0}');
          if (value == BigInt.zero) continue;
          tallied[(
                int.parse('${proposal['id']}'),
                int.parse('${option['index'] ?? 0}'),
              )] =
              value;
        }
      }
      e2eLog('tally: $tallied; model: $model');
      expect(tallied, model);
    },
    timeout: const Timeout(Duration(minutes: 120)),
  );
}

/// Waits on the round status until it holds one delegation to each of
/// [delegates], in order, whose ballot is of [kind] and picks the
/// delegate's harness option on every question. Reloads the status as the
/// app does when it is reopened.
Future<void> _waitForBallots(
  WidgetTester tester,
  ProviderContainer container,
  VotingSessionKey draftKey,
  List<_HarnessDelegate> delegates,
  DelegateBallotKind kind, {
  required String description,
  required Duration timeout,
}) async {
  var polls = 0;
  await pumpUntil(
    tester,
    () {
      if (++polls % 100 == 0) {
        container.invalidate(proxyAllocationStatusProvider(draftKey));
      }
      final views = container
          .read(proxyAllocationStatusProvider(draftKey))
          .value
          ?.delegations;
      if (views == null || views.length != delegates.length) return false;
      for (final (position, view) in views.indexed) {
        final delegate = delegates[position];
        if (view.delegateIndex != delegate.index ||
            view.ballot?.kind != kind ||
            !listEquals(view.ballot?.options, delegate.options)) {
          return false;
        }
      }
      return true;
    },
    failIf: () {
      final status = container
          .read(proxyAllocationStatusProvider(draftKey))
          .value;
      for (final view in status?.delegations ?? const []) {
        if (view.stage == ProxyDelegationStage.notCounted ||
            view.ballot?.kind == DelegateBallotKind.notCounted) {
          return 'delegate ${view.delegateIndex} was not counted';
        }
      }
      return null;
    },
    description: description,
    timeout: timeout,
  );
}

/// The value of an async provider once its current computation settles,
/// never one kept from an earlier computation while it reloads, failing on
/// the current computation's error.
Future<T> _waitForValue<T>(
  WidgetTester tester,
  AsyncValue<T?> Function() read, {
  required String description,
}) async {
  late T value;
  await pumpUntil(
    tester,
    () {
      final state = read();
      if (state.isLoading || state.hasError) return false;
      final current = state.value;
      if (current == null) return false;
      value = current;
      return true;
    },
    failIf: () {
      final state = read();
      return !state.isLoading && state.hasError ? '${state.error}' : null;
    },
    description: description,
    timeout: const Duration(minutes: 3),
  );
  return value;
}

/// Scrolls the lazily built list of widgets keyed `<prefix><id>` until the
/// one for [id] is built and visible: the poll list, which `round` grows
/// with earlier rounds of the stack, or a round's questions.
Future<void> _scrollTo(WidgetTester tester, String prefix, Object id) async {
  final anyItem = find.byWidgetPredicate(
    (widget) =>
        widget.key is ValueKey<String> &&
        (widget.key! as ValueKey<String>).value.startsWith(prefix),
  );
  await pumpUntil(
    tester,
    () => tester.any(anyItem),
    description: 'the list of $prefix',
    timeout: const Duration(minutes: 2),
  );
  await tester.scrollUntilVisible(
    find.byKey(ValueKey('$prefix$id')),
    300,
    scrollable: find
        .ancestor(of: anyItem.first, matching: find.byType(Scrollable))
        .first,
    maxScrolls: 100,
  );
}

/// Polls the round's vote summary until it reads tallied (status 3), for up
/// to two minutes.
Future<Map<String, Object?>> _tallied() async {
  final deadline = DateTime.now().add(const Duration(minutes: 2));
  while (true) {
    final summary = await ironwoodDriverGet(
      _gatewayUrl,
      '/vote.vizor-vote.invalid/shielded-vote/v1/vote-summary/$_roundId',
    );
    if (summary['status'] == 3) return summary;
    if (DateTime.now().isAfter(deadline)) {
      fail('the round is not tallied: status ${summary['status']}');
    }
    await Future<void>.delayed(const Duration(seconds: 2));
  }
}

/// Saves the app's current frame as `<name>.png` in [_screenshotDir] under
/// the app's temp directory, when it is set.
Future<void> _shot(WidgetTester tester, String name) async {
  if (_screenshotDir.isEmpty) return;
  await tester.pump(const Duration(milliseconds: 300));
  final view = tester.binding.renderViews.first;
  final layer = view.debugLayer! as OffsetLayer;
  final png = await tester.runAsync(() async {
    final image = await layer.toImage(
      Offset.zero & view.flutterView.physicalSize,
    );
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return bytes!.buffer.asUint8List();
  });
  final file = File('${Directory.systemTemp.path}/$_screenshotDir/$name.png');
  file
    ..createSync(recursive: true)
    ..writeAsBytesSync(png!);
  e2eLog('saved screenshot ${file.path}');
}

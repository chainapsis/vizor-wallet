import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/account_provider.dart';
import '../../providers/app_security_provider.dart';
import '../../providers/sync_provider.dart';
import '../../providers/voting/voting_config_provider.dart';
import '../../providers/voting/voting_config_source_provider.dart';
import '../../providers/voting/voting_participation_provider.dart';
import '../../providers/voting/voting_round_visibility_provider.dart';
import '../../providers/voting/voting_service_providers.dart';
import '../../providers/voting/voting_session_provider.dart';
import '../../providers/voting/voting_share_tracking_registry_provider.dart';
import '../../providers/voting/voting_state.dart';
import '../../providers/voting/voting_submission_job_provider.dart';
import '../../services/voting/resolved_voting_config_extensions.dart';
import 'voting_flow_models.dart';
import 'voting_message.dart';
import 'voting_poll_ordering.dart';
import 'voting_request_link.dart';

enum RequestStep {
  checking,
  choose,
  sync,
  eligibility,
  invalid,
  network,
  closed,
  ineligible,
  voted,
  unfinished,
  timeout,
  failed,
  changed,
  conflict,
  ready,
  cancelled,
}

/// One foreground attempt. No externally supplied decision enters the saved draft.
class VotingRequestFlow extends ChangeNotifier {
  VotingRequestFlow(this.container, this.link, {this.reviewed}) {
    _lock = container.listen(
      appSecurityProvider.select((s) => s.requiresUnlock),
      (_, locked) {
        if (locked) cancel();
      },
    );
    _accounts = container.listen(accountProvider, (_, next) {
      if (next.hasValue &&
          !next.requireValue.accounts.any((a) => a.uuid == selected?.uuid) &&
          selected != null) {
        cancel();
      }
    });
  }

  final ProviderContainer container;
  final VotingRequestLink link;
  final VotingRequestBallot? reviewed;
  late final ProviderSubscription<bool> _lock;
  late final ProviderSubscription<AsyncValue<AccountState>> _accounts;
  final present = Completer<void>();
  RequestStep step = RequestStep.checking;
  AccountInfo? selected;
  VotingRoundDetails? round;
  String? _source;
  VotingRequestBallot? ballot;
  VotingSessionState? session;
  bool _cancelled = false;
  bool _running = false;
  AccountState get accounts =>
      container.read(accountProvider).value ?? const AccountState();
  bool get canChoose => reviewed == null && accounts.accounts.length > 1;
  bool get cancelled => _cancelled;
  bool get _valid =>
      !_cancelled && !container.read(appSecurityProvider).requiresUnlock;

  void select(AccountInfo account) {
    if (step != RequestStep.choose) return;
    selected = account;
    notifyListeners();
  }

  void _set(RequestStep value) {
    if (_cancelled) return;
    step = value;
    if (!present.isCompleted &&
        !const {
          RequestStep.checking,
          RequestStep.sync,
          RequestStep.eligibility,
        }.contains(value)) {
      present.complete();
    }
    notifyListeners();
  }

  void cancel() {
    if (_cancelled) return;
    _set(RequestStep.cancelled);
    _cancelled = true;
  }

  @override
  void dispose() {
    _cancelled = true;
    _lock.close();
    _accounts.close();
    super.dispose();
  }

  void chooseAgain() => _set(RequestStep.choose);
  void acceptConflict() => _set(RequestStep.ready);

  Future<void> run({bool choose = true}) async {
    if (_running || !_valid) return;
    _running = true;
    final registry = container.read(votingShareTrackingRegistryProvider);
    final release = registry.beginBackgroundWork();
    try {
      if (release == null) throw StateError('Wallet busy');
      final id = link.roundId;
      final previous = reviewed;
      _set(RequestStep.checking);
      if (container.read(votingRpcEndpointConfigProvider).networkName !=
          link.network) {
        _set(RequestStep.network);
        return;
      }
      final configProvider = votingConfigProvider;
      if (!container.read(configProvider).isLoading) {
        await container.read(configProvider.notifier).refresh();
      }
      if (!_valid) return;
      final config = await container.read(configProvider.future);
      if (!_valid) return;
      if (container.read(votingConfigRefreshFailureProvider) != null) {
        throw StateError('Config refresh failed');
      }
      if (!config.isRoundAuthenticated(id)) {
        _set(RequestStep.invalid);
        return;
      }
      final api = container.read(votingApiClientProvider(config.apiServers));
      final details = VotingRoundDetails.fromStatus(
        await api.getRoundStatus(id),
      );
      if (!_valid) return;
      if (isHiddenTestVotingRoundTitle(details.title) &&
          !await container.read(showTestVotingRoundsProvider.future)) {
        _set(RequestStep.invalid);
        return;
      }
      if (!_valid) return;
      if (!link.matches(details) ||
          !config.authenticatedRounds.any(
            (r) =>
                r.roundId.toLowerCase() == id &&
                listEquals(r.eaPk, details.eaPk),
          )) {
        _set(RequestStep.invalid);
        return;
      }
      if (round != null &&
          (_source != config.sourceFingerprint ||
              !VotingRequestBallot.sameRound(round!, details))) {
        _set(RequestStep.changed);
        return;
      }
      _source = config.sourceFingerprint;
      round = details;
      if (!VotingRequestBallot.active(details)) {
        _set(
          votingPollListStatus(details.status) != VotingPollListStatus.active ||
                  details.voteEndTime?.isBefore(DateTime.now()) == true
              ? RequestStep.closed
              : RequestStep.invalid,
        );
        return;
      }
      if (previous != null &&
          !previous.accepts(details, config.sourceFingerprint)) {
        _set(RequestStep.changed);
        return;
      }
      final wallet = await container.read(accountProvider.future);
      if (!_valid) return;
      if (!wallet.hasAccounts) {
        cancel();
        return;
      }
      if (choose || selected == null) {
        selected = wallet.activeAccount ?? wallet.accounts.first;
      }
      if (choose && canChoose) {
        _set(RequestStep.choose);
        return;
      }
      final account = selected!;
      final key = VotingSessionKey(roundId: id, accountUuid: account.uuid);
      if (!wallet.accounts.any((a) => a.uuid == account.uuid) ||
          (previous != null &&
              (previous.key != key ||
                  wallet.activeAccountUuid != account.uuid))) {
        _set(RequestStep.changed);
        return;
      }
      if (wallet.activeAccountUuid != account.uuid) {
        _set(RequestStep.eligibility);
        await container
            .read(accountProvider.notifier)
            .switchAccount(account.uuid);
        if (!_valid) return;
        await container.read(syncProvider.notifier).refreshAfterAccountSwitch();
      }
      bool current() =>
          _valid &&
          accounts.activeAccountUuid == account.uuid &&
          !registry.isQuiesced(account.uuid) &&
          container.read(votingRpcEndpointConfigProvider).networkName ==
              link.network &&
          container.read(configProvider).value?.sourceFingerprint ==
              config.sourceFingerprint;
      if (!current()) {
        _set(RequestStep.changed);
        return;
      }
      final candidate =
          previous ??
          VotingRequestBallot(
            link: link,
            key: key,
            round: details,
            source: config.sourceFingerprint,
            draft: VotingDraftState(choices: link.choices),
          );
      final provider = votingSessionProvider(id);
      _set(RequestStep.eligibility);
      final state = await container.refresh(provider.future);
      if (!current() || state.accountUuid != account.uuid) {
        _set(RequestStep.changed);
        return;
      }
      if (state.roundPlan?.completedForDisplay == true) {
        _set(RequestStep.voted);
        return;
      }
      if (!candidate.allOpen(state) ||
          container.read(votingSubmissionJobProvider(key)).hasVisibleJob) {
        _set(RequestStep.unfinished);
        return;
      }
      final notifier = container.read(provider.notifier);
      final listener = container.listen(provider, (_, next) {
        if (next.value?.phase == VotingSessionPhase.waitingForWalletSync) {
          _set(RequestStep.sync);
        }
      });
      try {
        await notifier.ensureWalletReadyForVoting(cancelled: () => !current());
      } finally {
        listener.close();
      }
      if (!current()) {
        _set(RequestStep.changed);
        return;
      }
      final error = container.read(provider).requireValue.error;
      if (error != null) {
        _set(
          error.message is VotingWalletSyncTimeout
              ? RequestStep.timeout
              : RequestStep.failed,
        );
        return;
      }
      _set(RequestStep.eligibility);
      final source = container
          .read(votingConfigSourceProvider)
          .value
          ?.sourceUrl;
      if (source == null) throw StateError('Missing voting source');
      if (container.read(votingParticipationSourceSupportedProvider)(
        link.network,
        source,
      )) {
        final participation = await container
            .read(votingParticipationProvider)
            .checkVotingRequest(details);
        if (!current()) {
          _set(RequestStep.changed);
          return;
        }
        if (participation == null ||
            (!participation.complete && !participation.remainingEligible)) {
          _set(RequestStep.failed);
          return;
        }
        if (participation.unavailable) {
          _set(RequestStep.voted);
          return;
        }
      }
      await notifier.refreshEligibleWeight();
      if (!current()) {
        _set(RequestStep.changed);
        return;
      }
      final fresh = container.read(provider).requireValue;
      if (!fresh.hasConfirmedVotingEligibility) {
        _set(
          fresh.error?.isEligibilityFailure == true
              ? RequestStep.ineligible
              : RequestStep.failed,
        );
        return;
      }
      if (fresh.accountUuid != key.accountUuid ||
          !candidate.allOpen(fresh) ||
          !candidate.accepts(fresh.round!, fresh.config!.sourceFingerprint)) {
        _set(RequestStep.changed);
        return;
      }
      final saved = await container
          .read(votingDraftProvider(key).notifier)
          .ensureLoaded();
      if (!current()) {
        _set(RequestStep.changed);
        return;
      }
      session = fresh;
      ballot = candidate;
      _set(
        previous == null &&
                !saved.isEmpty &&
                !mapEquals(saved.choices, candidate.draft.choices)
            ? RequestStep.conflict
            : RequestStep.ready,
      );
    } catch (_) {
      if (_valid) _set(RequestStep.failed);
    } finally {
      release?.call();
      _running = false;
    }
  }
}

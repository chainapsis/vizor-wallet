import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:shared_preferences/shared_preferences.dart';

import '../app_bootstrap.dart';

/// Assign each announcement a unique, increasing release number. Never reuse
/// or renumber it, even when retiring earlier announcements.
typedef HomeAnnouncement = ({
  int sequence,
  ProviderListenable<AsyncValue<bool>> active,
});

final configuredHomeAnnouncementsProvider = Provider<List<HomeAnnouncement>>(
  (_) => const [],
);

/// Start before onboarding, even when none of the upgrades are active yet.
final homeAnnouncementHistoryProvider =
    AsyncNotifierProvider<HomeAnnouncementHistory, List<HomeAnnouncement>>(
      HomeAnnouncementHistory.new,
    );

/// Preview only. Claim the slot when Home can actually present the UI.
final homeAnnouncementProvider = Provider<HomeAnnouncement?>((ref) {
  final candidates = ref.watch(homeAnnouncementHistoryProvider).asData?.value;
  return _newestActive(candidates, ref.watch);
});

HomeAnnouncement? _newestActive(
  List<HomeAnnouncement>? candidates,
  AsyncValue<bool> Function(ProviderListenable<AsyncValue<bool>>) evaluate,
) {
  if (candidates == null || candidates.isEmpty) return null;

  // Start every check before deciding. Only a definitive false lets an
  // older announcement through, even if a refresh retains previous data.
  final results = [for (final item in candidates) evaluate(item.active)];
  for (final (index, result) in results.indexed) {
    if (result.isLoading || result.hasError) return null;
    if (result.requireValue) return candidates[index];
  }
  return null;
}

class HomeAnnouncementHistory extends AsyncNotifier<List<HomeAnnouncement>> {
  bool _slotUsed = false;
  HomeAnnouncement? _presented;

  static const _excludedThrough = 'vizor_announcement_excluded_through';
  String _seenThrough(String network) =>
      'vizor_announcement_seen_through_$network';

  @override
  FutureOr<List<HomeAnnouncement>> build() {
    final configured = ref.watch(configuredHomeAnnouncementsProvider);
    if (configured.isEmpty || _slotUsed) return const [];
    final startup = ref.watch(appBootstrapProvider);
    if (startup.hasBlockingFailure || startup.passwordRotationRecoveryFailed) {
      return const [];
    }
    return _load(configured, startup);
  }

  Future<List<HomeAnnouncement>> _load(
    List<HomeAnnouncement> configured,
    AppBootstrapState startup,
  ) async {
    if (!startup.hasWallet) {
      await _exclude(configured);
      return const [];
    }
    final prefs = await SharedPreferences.getInstance();
    if (_slotUsed || !ref.mounted) return const [];
    final excluded = prefs.getInt(_excludedThrough) ?? 0;
    final seen = prefs.getInt(_seenThrough(startup.network)) ?? 0;
    return configured
        .where((item) => item.sequence > excluded && item.sequence > seen)
        .toList()
      ..sort((a, b) => b.sequence.compareTo(a.sequence));
  }

  /// A second host, a route re-entry or a later activation cannot claim
  /// another slot in this app scope. Only dismissal survives a relaunch.
  HomeAnnouncement? takeForPresentation() {
    if (_slotUsed) return null;
    final candidate = _newestActive(state.asData?.value, ref.read);
    if (candidate == null) return null;
    _slotUsed = true;
    _presented = candidate;
    state = const AsyncData([]);
    return candidate;
  }

  Future<void> dismiss() async {
    final presented = _presented;
    if (presented == null) return;
    _presented = null;
    final key = _seenThrough(ref.read(appBootstrapProvider).network);
    final prefs = await SharedPreferences.getInstance();
    if (presented.sequence > (prefs.getInt(key) ?? 0)) {
      await prefs.setInt(key, presented.sequence);
    }
  }

  Future<void> excludeAfterWalletReset() async {
    final configured = ref.read(configuredHomeAnnouncementsProvider);
    if (configured.isEmpty) return;
    _slotUsed = true;
    _presented = null;
    state = const AsyncData([]);
    await _exclude(configured);
  }

  Future<void> _exclude(List<HomeAnnouncement> configured) async {
    final prefs = await SharedPreferences.getInstance();
    final latest = configured
        .map((item) => item.sequence)
        .reduce((a, b) => a > b ? a : b);
    if (latest > (prefs.getInt(_excludedThrough) ?? 0)) {
      await prefs.setInt(_excludedThrough, latest);
    }
  }
}

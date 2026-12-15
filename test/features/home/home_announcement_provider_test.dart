import 'dart:async';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';
import 'package:zcash_wallet/src/providers/home_announcement_provider.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  final alwaysActive = Provider<AsyncValue<bool>>((_) => const AsyncData(true));
  final inactive = Provider<AsyncValue<bool>>((_) => const AsyncData(false));

  Future<ProviderContainer> launch(
    AppBootstrapState startup, {
    int sequence = 1,
    List<HomeAnnouncement>? announcements,
    Provider<AsyncValue<bool>>? active,
  }) async {
    final container = ProviderContainer(
      overrides: [
        appBootstrapProvider.overrideWithValue(startup),
        configuredHomeAnnouncementsProvider.overrideWithValue(
          announcements ??
              [(sequence: sequence, active: active ?? alwaysActive)],
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(homeAnnouncementHistoryProvider.future);
    return container;
  }

  for (final newestMatches in [true, false]) {
    test(
      'starts all checks and waits only for higher priority results (newest matches: $newestMatches)',
      () async {
        final started = <int>{};
        final checks = {
          for (final i in [1, 2, 3]) i: Completer<bool>(),
        };
        final app = await launch(
          _wallet(),
          announcements: [
            for (final i in [2, 1, 3])
              (
                sequence: i,
                active: FutureProvider<bool>((_) {
                  started.add(i);
                  return checks[i]!.future;
                }),
              ),
          ],
        );
        final preview = app.listen(homeAnnouncementProvider, (_, _) {});
        final history = app.read(homeAnnouncementHistoryProvider.notifier);
        expect(started, {1, 2, 3});
        checks[2]!.complete(true);
        await app.pump();
        expect(preview.read(), isNull);
        expect(history.takeForPresentation(), isNull);

        checks[3]!.complete(newestMatches);
        await app.pump();
        final expected = newestMatches ? 3 : 2;
        expect(preview.read()?.sequence, expected);
        expect(history.takeForPresentation()?.sequence, expected);
        checks[1]!.complete(true);
        await app.pump();
        expect(preview.read(), isNull);
        expect(history.takeForPresentation(), isNull);
      },
    );
  }

  test(
    'a newer error blocks fallback until the condition explicitly resolves false',
    () async {
      AsyncValue<bool> result = AsyncError(
        StateError('offline'),
        StackTrace.current,
      );
      final newest = Provider<AsyncValue<bool>>((_) => result);
      final app = await launch(
        _wallet(),
        announcements: [
          (sequence: 1, active: alwaysActive),
          (sequence: 2, active: newest),
        ],
      );
      final history = app.read(homeAnnouncementHistoryProvider.notifier);
      expect(app.read(homeAnnouncementProvider), isNull);
      expect(history.takeForPresentation(), isNull);
      result = const AsyncData(false);
      app.invalidate(newest);
      expect(app.read(homeAnnouncementProvider)?.sequence, 1);
      expect(history.takeForPresentation()?.sequence, 1);
    },
  );

  test(
    'rechecks before presentation and ignores stale data during refresh',
    () async {
      final refresh = Completer<bool>();
      var refreshing = false;
      final gate = FutureProvider<bool>(
        (_) => refreshing ? refresh.future : false,
      );
      final app = await launch(
        _wallet(),
        announcements: [
          (sequence: 1, active: alwaysActive),
          (sequence: 2, active: gate),
        ],
      );
      final history = app.read(homeAnnouncementHistoryProvider.notifier);
      await app.read(gate.future);
      expect(app.read(homeAnnouncementProvider)?.sequence, 1);
      refreshing = true;
      app.invalidate(gate);
      expect(history.takeForPresentation(), isNull);
      expect(app.read(homeAnnouncementProvider), isNull);
      refresh.complete(true);
      await app.read(gate.future);
      expect(history.takeForPresentation()?.sequence, 2);
    },
  );

  test(
    'one slot per launch, newest active first, no backlog after dismissal',
    () async {
      var activated = false;
      final pending = Provider<AsyncValue<bool>>((_) => AsyncData(activated));
      final announcements = [
        (sequence: 1, active: alwaysActive),
        (sequence: 3, active: pending),
        (sequence: 2, active: alwaysActive),
      ];
      final app = await launch(_wallet(), announcements: announcements);
      final history = app.read(homeAnnouncementHistoryProvider.notifier);
      expect(history.takeForPresentation()?.sequence, 2);
      expect(history.takeForPresentation(), isNull);
      activated = true;
      app.invalidate(pending);
      expect(app.read(homeAnnouncementProvider), isNull);
      await history.dismiss();
      expect(history.takeForPresentation(), isNull);
      activated = false;
      final reopened = await launch(_wallet(), announcements: announcements);
      expect(reopened.read(homeAnnouncementProvider), isNull);
      activated = true;
      reopened.invalidate(pending);
      expect(reopened.read(homeAnnouncementProvider)?.sequence, 3);
    },
  );

  test(
    'new installs skip all registered announcements, even inactive ones',
    () async {
      await launch(
        AppBootstrapState.empty,
        announcements: [
          (sequence: 5, active: inactive),
          (sequence: 4, active: alwaysActive),
        ],
      );
      final restored = await launch(
        _wallet(),
        announcements: [
          (sequence: 4, active: alwaysActive),
          (sequence: 5, active: alwaysActive),
        ],
      );
      expect(restored.read(homeAnnouncementProvider), isNull);
      final later = await launch(_wallet(), sequence: 6);
      expect(later.read(homeAnnouncementProvider)?.sequence, 6);
    },
  );

  test('no configured announcement needs no startup or storage', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(
      await container.read(homeAnnouncementHistoryProvider.future),
      isEmpty,
    );
    expect(container.read(homeAnnouncementProvider), isNull);
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
  });

  test(
    'first launch excludes creation and restores even before activation',
    () async {
      final fresh = await launch(AppBootstrapState.empty, active: inactive);
      expect(fresh.read(homeAnnouncementProvider), isNull);
      for (final birthday in [null, 1, 4000000]) {
        final reopened = await launch(_wallet(birthday: birthday));
        expect(reopened.read(homeAnnouncementProvider), isNull);
      }
      final next = await launch(_wallet(), sequence: 2);
      expect(next.read(homeAnnouncementProvider)?.sequence, 2);
    },
  );

  test(
    'activation only controls presentation and dismissal covers all accounts on one network',
    () async {
      var active = false;
      final gate = Provider<AsyncValue<bool>>((_) => AsyncData(active));
      final existing = await launch(_wallet(), active: gate);
      expect(existing.read(homeAnnouncementProvider), isNull);
      active = true;
      existing.invalidate(gate);
      expect(existing.read(homeAnnouncementProvider)?.sequence, 1);
      final history = existing.read(homeAnnouncementHistoryProvider.notifier);
      expect(history.takeForPresentation()?.sequence, 1);
      await history.dismiss();
      expect(existing.read(homeAnnouncementProvider), isNull);
      final switched = await launch(_wallet(uuid: 'another'));
      expect(switched.read(homeAnnouncementProvider), isNull);
      final other = await launch(_wallet(network: 'test'));
      expect(other.read(homeAnnouncementProvider)?.sequence, 1);
    },
  );

  test(
    'startup failures leave the choice open for a successful retry',
    () async {
      for (final startup in [
        AppBootstrapState.blocked(
          failureKind: AppBootstrapFailureKind.startupFailure,
          failureMessage: 'Startup failed',
        ),
        _wallet(recoveryFailed: true),
      ]) {
        final failed = await launch(startup);
        expect(failed.read(homeAnnouncementProvider), isNull);
        expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
      }
      final retry = await launch(_wallet());
      expect(retry.read(homeAnnouncementProvider)?.sequence, 1);
    },
  );

  test(
    'reset excludes the current upgrade even after immediate reimport',
    () async {
      final existing = await launch(_wallet());
      expect(existing.read(homeAnnouncementProvider), isNotNull);
      await existing
          .read(homeAnnouncementHistoryProvider.notifier)
          .excludeAfterWalletReset();
      expect(existing.read(homeAnnouncementProvider), isNull);
      final restored = await launch(_wallet(birthday: 1));
      expect(restored.read(homeAnnouncementProvider), isNull);
      final next = await launch(_wallet(), sequence: 2);
      expect(next.read(homeAnnouncementProvider)?.sequence, 2);
    },
  );
}

AppBootstrapState _wallet({
  int? birthday,
  String uuid = 'first',
  String network = 'main',
  bool recoveryFailed = false,
}) => AppBootstrapState(
  initialLocation: '/unlock',
  initialAccountState: AccountState(
    accounts: [
      AccountInfo(
        uuid: uuid,
        name: 'Primary',
        order: 0,
        birthdayHeight: birthday,
      ),
    ],
    activeAccountUuid: uuid,
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: network,
  rpcEndpointConfig: defaultRpcEndpointConfig(network),
  themeMode: ThemeMode.system,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: false,
  passwordRotationRecoveryFailed: recoveryFailed,
);

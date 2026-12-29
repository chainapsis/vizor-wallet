import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/navigation/external_action_guard_provider.dart';
import 'package:zcash_wallet/src/core/theme/app_spacing.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_loading_icon.dart';
import 'package:zcash_wallet/src/features/onboarding/unlock_screen.dart';
import 'package:zcash_wallet/src/features/settings/screens/settings_seed_phrase_screen.dart';
import 'package:zcash_wallet/src/features/updates/release_notes.dart';
import 'package:zcash_wallet/src/features/updates/release_notes_dialog.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';
import 'package:zcash_wallet/src/providers/network_privacy_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/providers/windows_update_provider.dart';

import 'fakes/fake_sync_notifier.dart';

void _expectDownloadLayout(WidgetTester tester) {
  final later = tester.getRect(find.widgetWithText(AppButton, 'Later'));
  final notes = tester.getRect(find.widgetWithText(AppButton, 'What’s new'));
  final download = tester.getRect(find.widgetWithText(AppButton, 'Download'));
  expect(later.center.dy, download.center.dy);
  expect(notes.center.dy, download.center.dy);
  expect(notes.left - later.right, greaterThan(AppSpacing.xxs));
  expect(download.left - notes.right, closeTo(AppSpacing.xxs, 0.01));
}

void main() {
  testWidgets(
    'protection hides updates and rejects an already captured restart',
    (tester) async {
      final updates = _RecordingReadyWindowsUpdateNotifier();
      await tester.pumpWidget(
        _appHarness(
          windowsUpdateOverride: windowsUpdateProvider.overrideWith(
            () => updates,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final restart = tester
          .widget<AppButton>(find.widgetWithText(AppButton, 'Restart'))
          .onPressed!;
      final container = ProviderScope.containerOf(
        tester.element(find.byType(UnlockScreen)),
        listen: false,
      );
      final lease = container
          .read(externalActionGuardProvider.notifier)
          .tryProtect()!;
      restart();
      await tester.pumpAndSettle();
      expect(updates.restarts, 0);
      expect(find.text('Update ready'), findsNothing);
      lease.release();
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(AppButton, 'Restart'));
      expect(updates.restarts, 1);
    },
  );

  testWidgets('missing notes disable only their button and then disappear', (
    tester,
  ) async {
    final response = Completer<ReleaseNotes?>();
    await tester.pumpWidget(
      _appHarness(
        extraOverrides: [
          releaseNotesProvider.overrideWith((ref, version) => response.future),
        ],
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    final notes = find.widgetWithText(AppButton, 'What’s new');
    final download = find.widgetWithText(AppButton, 'Download');
    _expectDownloadLayout(tester);
    final later = find.widgetWithText(AppButton, 'Later');
    final laterPosition = tester.getTopLeft(later);
    expect(tester.widget<AppButton>(notes).onPressed, isNull);
    expect(find.byType(AppLoadingIcon), findsOneWidget);
    expect(tester.widget<AppButton>(download).onPressed, isNotNull);
    response.complete(null);
    await tester.pumpAndSettle();
    expect(notes, findsNothing);
    expect(tester.getTopLeft(later), laterPosition);
    expect(find.byType(AppLoadingIcon), findsNothing);
    expect(tester.widget<AppButton>(download).onPressed, isNotNull);
  });

  for (final status in [
    WindowsUpdateStatus.available,
    WindowsUpdateStatus.ready,
  ]) {
    testWidgets('backup flow hides ${status.name} update prompts', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1080, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _appHarness(
          bootstrap: _backupBootstrap,
          windowsUpdateOverride: windowsUpdateProvider.overrideWith(
            () => _AvailableWindowsUpdateNotifier(status: status),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final promptTitle = status == WindowsUpdateStatus.ready
          ? 'Update ready'
          : 'Update 9.9.9 available';
      expect(find.byType(SettingsSeedPhraseScreen), findsOneWidget);
      expect(find.text(promptTitle), findsNothing);
      expect(find.widgetWithText(AppButton, 'Restart'), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('desktop_seed_backup_intro_continue')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(EditableText), findsOneWidget);
      expect(find.text(promptTitle), findsNothing);
      expect(find.widgetWithText(AppButton, 'Restart'), findsNothing);

      GoRouter.of(
        tester.element(find.byType(SettingsSeedPhraseScreen)),
      ).go('/settings');
      await tester.pumpAndSettle();
      expect(find.byType(SettingsSeedPhraseScreen), findsNothing);
      expect(find.text(promptTitle), findsOneWidget);
      if (status == WindowsUpdateStatus.ready) {
        expect(find.widgetWithText(AppButton, 'Restart'), findsOneWidget);
      }
    });
  }

  testWidgets('windows update prompt is visible on unlock route', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(_appHarness());
    await tester.pump();

    expect(find.byType(UnlockScreen), findsOneWidget);
    expect(find.text('Update 9.9.9 available'), findsOneWidget);
    expect(find.text('Download now or keep working.'), findsOneWidget);
  });

  for (final status in [
    WindowsUpdateStatus.available,
    WindowsUpdateStatus.downloading,
    WindowsUpdateStatus.ready,
  ]) {
    testWidgets(
      'notes for ${status.name} hide the global prompt until closed',
      (tester) async {
        await tester.pumpWidget(
          _appHarness(
            windowsUpdateOverride: windowsUpdateProvider.overrideWith(
              () => _AvailableWindowsUpdateNotifier(status: status),
            ),
            extraOverrides: [
              releaseNotesProvider.overrideWith(
                (ref, version) async => ReleaseNotes.parse(
                  version,
                  '# Vizor Wallet v9.9.9\n\nRead **this** first.',
                ),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        if (status == WindowsUpdateStatus.available) {
          _expectDownloadLayout(tester);
        }
        await tester.tap(find.text('What’s new'));
        await tester.pumpAndSettle();
        expect(find.byType(ReleaseNotesDialog), findsOneWidget);
        expect(find.text('Vizor v9.9.9'), findsOneWidget);
        expect(
          find.text('Read this first.', findRichText: true),
          findsOneWidget,
        );
        expect(find.text('What’s new'), findsNothing);
        expect(find.byTooltip('Close'), findsNothing);
        await tester.tap(find.widgetWithText(AppButton, 'Close'));
        await tester.pumpAndSettle();
        expect(find.byType(ReleaseNotesDialog), findsNothing);
        expect(find.text('What’s new'), findsOneWidget);
      },
    );
  }

  testWidgets('setup rejects a restart captured on an eligible route', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1080, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final updates = _RecordingReadyWindowsUpdateNotifier();
    await tester.pumpWidget(
      _appHarness(
        bootstrap: _backupBootstrap,
        windowsUpdateOverride: windowsUpdateProvider.overrideWith(
          () => updates,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final router = GoRouter.of(
      tester.element(find.byType(SettingsSeedPhraseScreen)),
    );
    router.go('/settings');
    await tester.pumpAndSettle();
    final restart = tester
        .widget<AppButton>(find.widgetWithText(AppButton, 'Restart'))
        .onPressed!;

    router.go('/setup/backup');
    await tester.pumpAndSettle();
    restart();
    await tester.pumpAndSettle();
    expect(updates.restarts, 0);
    expect(find.byType(SettingsSeedPhraseScreen), findsOneWidget);
    expect(find.text('Update ready'), findsNothing);

    router.go('/settings');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(AppButton, 'Restart'));
    expect(updates.restarts, 1);
  });

  testWidgets('Tor-connected download asks before continuing through Tor', (
    tester,
  ) async {
    final downloads = <String>[];
    await tester.pumpWidget(
      _appHarness(
        windowsUpdateOverride: windowsUpdateProvider.overrideWith(
          () => _RecordingAvailableWindowsUpdateNotifier(downloads),
        ),
        extraOverrides: [
          networkPrivacyProvider.overrideWith(_TorOnPrivacyNotifier.new),
        ],
      ),
    );
    await tester.pump();

    await tester.tap(find.widgetWithText(AppButton, 'Download'));
    await tester.pumpAndSettle();

    expect(find.text('Use Tor for this update?'), findsOneWidget);
    expect(downloads, isEmpty);

    await tester.tap(find.widgetWithText(AppButton, 'Continue with Tor'));
    await tester.pumpAndSettle();

    expect(downloads, ['download']);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(UnlockScreen)),
    );
    expect(container.read(networkPrivacyProvider).torEnabled, isTrue);
  });

  testWidgets('direct update waits until Tor has been turned off', (
    tester,
  ) async {
    final events = <String>[];
    final torDisabled = Completer<void>();
    await tester.pumpWidget(
      _appHarness(
        windowsUpdateOverride: windowsUpdateProvider.overrideWith(
          () => _RecordingAvailableWindowsUpdateNotifier(events),
        ),
        extraOverrides: [
          networkPrivacyProvider.overrideWith(
            () => _DeferredTorDisablePrivacyNotifier(events, torDisabled),
          ),
        ],
      ),
    );
    await tester.pump();

    await tester.tap(find.widgetWithText(AppButton, 'Download'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(AppButton, 'Turn off Tor and update'));
    await tester.pump();

    expect(events, ['disable:start']);

    torDisabled.complete();
    await tester.pumpAndSettle();

    expect(events, ['disable:start', 'disable:done', 'download']);
  });

  testWidgets('failed Tor disable keeps the update blocked and explains why', (
    tester,
  ) async {
    final events = <String>[];
    await tester.pumpWidget(
      _appHarness(
        windowsUpdateOverride: windowsUpdateProvider.overrideWith(
          () => _RecordingAvailableWindowsUpdateNotifier(events),
        ),
        extraOverrides: [
          networkPrivacyProvider.overrideWith(
            () => _FailingTorDisablePrivacyNotifier(events),
          ),
        ],
      ),
    );
    await tester.pump();

    await tester.tap(find.widgetWithText(AppButton, 'Download'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(AppButton, 'Turn off Tor and update'));
    await tester.pumpAndSettle();

    expect(events, ['disable']);
    expect(find.text("Couldn't turn off Tor"), findsOneWidget);
    expect(
      find.textContaining('Tor remains on, so Vizor kept the update blocked.'),
      findsOneWidget,
    );
    expect(downloadsFrom(events), isEmpty);
  });

  testWidgets('unavailable Tor updater route stays fail-closed with guidance', (
    tester,
  ) async {
    final events = <String>[];
    await tester.pumpWidget(
      _appHarness(
        windowsUpdateOverride: windowsUpdateProvider.overrideWith(
          () => _RecordingAvailableWindowsUpdateNotifier(events),
        ),
        extraOverrides: [
          networkPrivacyProvider.overrideWith(
            _TorUpdatesUnavailablePrivacyNotifier.new,
          ),
        ],
      ),
    );
    await tester.pump();

    await tester.tap(find.widgetWithText(AppButton, 'Download'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(AppButton, 'Continue with Tor'));
    await tester.pumpAndSettle();

    expect(find.text('Software updates unavailable over Tor'), findsOneWidget);
    expect(find.textContaining('Retry updates in Settings'), findsOneWidget);
    expect(downloadsFrom(events), isEmpty);
  });

  testWidgets('background download failure stays visible with retry guidance', (
    tester,
  ) async {
    final events = <String>[];
    await tester.pumpWidget(
      _appHarness(
        windowsUpdateOverride: windowsUpdateProvider.overrideWith(
          () => _BackgroundFailureWindowsUpdateNotifier(events),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Downloading update'), findsOneWidget);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(UnlockScreen)),
    );
    final notifier = container.read(windowsUpdateProvider.notifier);
    (notifier as _BackgroundFailureWindowsUpdateNotifier).failDownload();
    await tester.pumpAndSettle();

    expect(find.text('Update failed'), findsOneWidget);
    // The native text is only logged; the prompt shows the app's copy.
    expect(
      find.text("Couldn't complete the update. Try again."),
      findsOneWidget,
    );
    expect(
      find.textContaining('Signed feed verification failed.'),
      findsNothing,
    );
    expect(find.widgetWithText(AppButton, 'Dismiss'), findsOneWidget);

    await tester.tap(find.widgetWithText(AppButton, 'Try again'));
    await tester.pump();

    expect(events, ['retry']);
  });

  testWidgets('an automatic check failure does not interrupt the user', (
    tester,
  ) async {
    final notifier = _BackgroundFailureWindowsUpdateNotifier(<String>[]);
    await tester.pumpWidget(
      _appHarness(
        windowsUpdateOverride: windowsUpdateProvider.overrideWith(
          () => notifier,
        ),
      ),
    );
    await tester.pump();

    notifier.failAutomaticCheck();
    await tester.pumpAndSettle();

    expect(find.text('Update failed'), findsNothing);
  });

  testWidgets('dismissing one failure still shows the next one', (
    tester,
  ) async {
    final notifier = _BackgroundFailureWindowsUpdateNotifier(<String>[]);
    await tester.pumpWidget(
      _appHarness(
        windowsUpdateOverride: windowsUpdateProvider.overrideWith(
          () => notifier,
        ),
      ),
    );
    await tester.pump();

    notifier.failDownload();
    await tester.pumpAndSettle();
    expect(find.text('Update failed'), findsOneWidget);

    await tester.tap(find.widgetWithText(AppButton, 'Dismiss'));
    await tester.pumpAndSettle();
    expect(find.text('Update failed'), findsNothing);

    // A second attempt that fails must not inherit the first dismissal.
    notifier.failDownload(ordinal: 2);
    await tester.pumpAndSettle();
    expect(find.text('Update failed'), findsOneWidget);
  });

  testWidgets(
    'Tor-connected startup checks once without route-switch duplication',
    (tester) async {
      final checks = <String>[];
      await tester.pumpWidget(
        _appHarness(
          windowsUpdateOverride: windowsUpdateProvider.overrideWith(
            () => _TrackingWindowsUpdateNotifier(checks),
          ),
          extraOverrides: [
            networkPrivacyProvider.overrideWith(_TorOnPrivacyNotifier.new),
          ],
        ),
      );
      await tester.pump();
      expect(checks, ['check']);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(UnlockScreen)),
      );
      final notifier = container.read(networkPrivacyProvider.notifier);
      (notifier as _TorOnPrivacyNotifier).setDirect();
      await tester.pump();

      expect(checks, ['check']);
    },
  );

  testWidgets('restored Tor updater route retries the startup check', (
    tester,
  ) async {
    final checks = <String>[];
    await tester.pumpWidget(
      _appHarness(
        windowsUpdateOverride: windowsUpdateProvider.overrideWith(
          () => _TrackingWindowsUpdateNotifier(checks),
        ),
        extraOverrides: [
          networkPrivacyProvider.overrideWith(
            _TorUpdatesUnavailablePrivacyNotifier.new,
          ),
        ],
      ),
    );
    await tester.pump();
    expect(checks, ['check']);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(UnlockScreen)),
    );
    final notifier = container.read(networkPrivacyProvider.notifier);
    (notifier as _TorUpdatesUnavailablePrivacyNotifier).restoreUpdates();
    await tester.pump();

    expect(checks, ['check', 'check']);
  });
}

Widget _appHarness({
  Override? windowsUpdateOverride,
  List<Override> extraOverrides = const [],
  AppBootstrapState? bootstrap,
}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(bootstrap ?? _lockedBootstrap),
      syncProvider.overrideWith(FakeSyncNotifier.new),
      windowsUpdateOverride ??
          windowsUpdateProvider.overrideWith(
            _AvailableWindowsUpdateNotifier.new,
          ),
      ...extraOverrides,
    ],
    child: const ZcashWalletApp(),
  );
}

final _lockedBootstrap = AppBootstrapState(
  initialLocation: '/unlock',
  initialAccountState: const AccountState(
    accounts: [AccountInfo(uuid: 'account-1', name: 'Account 1', order: 0)],
    activeAccountUuid: 'account-1',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: defaultRpcEndpointConfig('main'),
  themeMode: ThemeMode.system,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: false,
  passwordRotationRecoveryFailed: false,
);

final _backupBootstrap = AppBootstrapState(
  initialLocation: '/setup/backup',
  initialAccountState: const AccountState(
    accounts: [
      AccountInfo(
        uuid: 'account-1',
        name: 'Account 1',
        order: 0,
        setupPending: true,
      ),
    ],
    activeAccountUuid: 'account-1',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: defaultRpcEndpointConfig('main'),
  themeMode: ThemeMode.system,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

class _AvailableWindowsUpdateNotifier extends WindowsUpdateNotifier {
  _AvailableWindowsUpdateNotifier({
    this.status = WindowsUpdateStatus.available,
  });

  final WindowsUpdateStatus status;

  @override
  WindowsUpdateState build() {
    return WindowsUpdateState(
      supported: true,
      status: status,
      currentVersion: '1.0.0',
      appId: 'Vizor',
      repoUrl: 'https://updates.example.invalid/vizor',
      availableVersion: '9.9.9',
      downloadProgress: 0,
      pendingRestart: status == WindowsUpdateStatus.ready,
      torProxyReady: false,
      message: '',
    );
  }
}

class _RecordingAvailableWindowsUpdateNotifier
    extends _AvailableWindowsUpdateNotifier {
  _RecordingAvailableWindowsUpdateNotifier(this.events);

  final List<String> events;

  @override
  Future<WindowsUpdateDownloadResult> downloadUpdate() async {
    events.add('download');
    return const WindowsUpdateDownloadResult.started();
  }
}

class _TrackingWindowsUpdateNotifier extends WindowsUpdateNotifier {
  _TrackingWindowsUpdateNotifier(this.checks);

  final List<String> checks;

  @override
  WindowsUpdateState build() => WindowsUpdateState.initial();

  @override
  Future<void> checkOnStartup() async {
    checks.add('check');
  }
}

class _BackgroundFailureWindowsUpdateNotifier extends WindowsUpdateNotifier {
  _BackgroundFailureWindowsUpdateNotifier(this.events);

  final List<String> events;

  @override
  WindowsUpdateState build() => const WindowsUpdateState(
    supported: true,
    status: WindowsUpdateStatus.downloading,
    currentVersion: '1.0.0',
    appId: 'Vizor',
    repoUrl: 'https://updates.example.invalid/vizor',
    availableVersion: '9.9.9',
    downloadProgress: 42,
    pendingRestart: false,
    torProxyReady: true,
    message: '',
  );

  void failDownload({int ordinal = 1}) {
    // The user started this download, so its failure has to reach them.
    _fail(WindowsUpdateFailure(userInitiated: true, ordinal: ordinal));
  }

  void failAutomaticCheck() {
    _fail(const WindowsUpdateFailure(userInitiated: false, ordinal: 1));
  }

  void _fail(WindowsUpdateFailure failure) {
    state = WindowsUpdateState(
      supported: true,
      status: WindowsUpdateStatus.failed,
      currentVersion: '1.0.0',
      appId: 'Vizor',
      repoUrl: 'https://updates.example.invalid/vizor',
      availableVersion: '9.9.9',
      downloadProgress: 42,
      pendingRestart: false,
      torProxyReady: true,
      message: 'Signed feed verification failed.',
      failure: failure,
    );
  }

  @override
  Future<void> checkForUpdates() async {
    events.add('retry');
  }
}

class _TorOnPrivacyNotifier extends NetworkPrivacyNotifier {
  @override
  NetworkPrivacyState build() => const NetworkPrivacyState(
    torEnabled: true,
    status: NetworkPrivacyConnectionStatus.connected,
  );

  void setDirect() {
    state = const NetworkPrivacyState.off();
  }
}

class _DeferredTorDisablePrivacyNotifier extends _TorOnPrivacyNotifier {
  _DeferredTorDisablePrivacyNotifier(this.events, this.torDisabled);

  final List<String> events;
  final Completer<void> torDisabled;

  @override
  Future<void> setTorEnabled(bool enabled) async {
    assert(!enabled);
    events.add('disable:start');
    await torDisabled.future;
    state = const NetworkPrivacyState.off();
    events.add('disable:done');
  }
}

class _FailingTorDisablePrivacyNotifier extends _TorOnPrivacyNotifier {
  _FailingTorDisablePrivacyNotifier(this.events);

  final List<String> events;

  @override
  Future<void> setTorEnabled(bool enabled) async {
    assert(!enabled);
    events.add('disable');
    state = const NetworkPrivacyState(
      torEnabled: true,
      status: NetworkPrivacyConnectionStatus.failed,
      targetTorEnabled: false,
      error: 'sync did not stop',
    );
  }
}

class _TorUpdatesUnavailablePrivacyNotifier extends NetworkPrivacyNotifier {
  @override
  NetworkPrivacyState build() => const NetworkPrivacyState(
    torEnabled: true,
    status: NetworkPrivacyConnectionStatus.connected,
    softwareUpdatesAvailable: false,
  );

  void restoreUpdates() {
    state = const NetworkPrivacyState(
      torEnabled: true,
      status: NetworkPrivacyConnectionStatus.connected,
    );
  }
}

List<String> downloadsFrom(List<String> events) =>
    events.where((event) => event == 'download').toList();

class _RecordingReadyWindowsUpdateNotifier
    extends _AvailableWindowsUpdateNotifier {
  _RecordingReadyWindowsUpdateNotifier()
    : super(status: WindowsUpdateStatus.ready);
  int restarts = 0;

  @override
  Future<void> applyUpdateAndRestart() async => restarts++;
}

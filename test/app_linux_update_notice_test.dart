import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/widgets/app_loading_icon.dart';
import 'package:zcash_wallet/src/features/onboarding/unlock_screen.dart';
import 'package:zcash_wallet/src/features/updates/release_notes.dart';
import 'package:zcash_wallet/src/features/updates/release_notes_dialog.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';
import 'package:zcash_wallet/src/providers/linux_update_provider.dart';
import 'package:zcash_wallet/src/providers/network_privacy_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';

import 'fakes/fake_sync_notifier.dart';

void main() {
  testWidgets('shows the standard Linux release notice while Tor is off', (
    tester,
  ) async {
    await _pumpUpdateNotice(tester, torEnabled: false);

    expect(find.byType(UnlockScreen), findsOneWidget);
    expect(find.text('Vizor 1.2.3 is available.'), findsOneWidget);
    expect(find.text('Open in browser'), findsOneWidget);
    expect(find.textContaining('outside Vizor’s Tor connection'), findsNothing);
  });

  testWidgets('slow notes keep the browser action and Tor warning available', (
    tester,
  ) async {
    final response = Completer<ReleaseNotes?>();
    await _pumpUpdateNotice(tester, torEnabled: true, notes: response.future);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(seconds: 10));
    final button = find.widgetWithText(TextButton, 'What’s new');
    expect(tester.widget<TextButton>(button).onPressed, isNull);
    expect(find.byType(AppLoadingIcon), findsOneWidget);
    expect(find.text('Open in browser').hitTestable(), findsOneWidget);
    response.complete(_linuxNotes);
    await tester.pumpAndSettle();
    expect(find.byType(AppLoadingIcon), findsNothing);
    await tester.tap(find.text('What’s new'));
    await tester.pumpAndSettle();
    expect(find.byType(ReleaseNotesDialog), findsOneWidget);
    expect(find.text('Vizor v1.2.3'), findsOneWidget);
    expect(find.text('Change for Linux.', findRichText: true), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Open in browser'), findsOneWidget);
    expect(
      find.textContaining('outside Vizor’s Tor connection'),
      findsOneWidget,
    );
  });

  testWidgets('missing notes remove the loader and leave the release action', (
    tester,
  ) async {
    final response = Completer<ReleaseNotes?>();
    await _pumpUpdateNotice(tester, torEnabled: false, notes: response.future);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(AppLoadingIcon), findsOneWidget);
    response.complete(null);
    await tester.pumpAndSettle();
    expect(find.byType(AppLoadingIcon), findsNothing);
    expect(find.text('What’s new'), findsNothing);
    expect(find.text('Open in browser').hitTestable(), findsOneWidget);
  });

  testWidgets('never offers notes from an inconsistent release tag', (
    tester,
  ) async {
    await _pumpUpdateNotice(
      tester,
      torEnabled: false,
      notes: Future.value(_linuxNotes),
      tag: 'release/v1.2.4',
    );
    await tester.pumpAndSettle();
    expect(find.text('What’s new'), findsNothing);
    expect(find.text('Open in browser'), findsOneWidget);
  });

  testWidgets('warns about the external browser while Tor is on', (
    tester,
  ) async {
    await _pumpUpdateNotice(tester, torEnabled: true);

    expect(
      find.text(
        'Vizor 1.2.3 is available. The release page opens in your browser, '
        'outside Vizor’s Tor connection.',
      ),
      findsOneWidget,
    );
    expect(find.text('Open in browser'), findsOneWidget);
  });
}

final _linuxNotes = ReleaseNotes.parse(
  '1.2.3',
  '# Vizor Wallet v1.2.3\n\nChange for Linux.',
);

Future<void> _pumpUpdateNotice(
  WidgetTester tester, {
  required bool torEnabled,
  Future<ReleaseNotes?>? notes,
  String tag = 'release/v1.2.3',
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appBootstrapProvider.overrideWithValue(_lockedBootstrap),
        syncProvider.overrideWith(FakeSyncNotifier.new),
        networkPrivacyProvider.overrideWith(
          () => _TestNetworkPrivacyNotifier(torEnabled),
        ),
        releaseNotesProvider.overrideWith((ref, version) => notes),
        linuxUpdateProvider.overrideWith(
          (ref) async => LinuxUpdateInfo(
            version: '1.2.3',
            assetVersion: '1.2.3',
            buildNumber: 123,
            releaseTag: tag,
            releaseUrl:
                'https://github.com/chainapsis/vizor-wallet/releases/tag/release/v1.2.3',
            appImageUrl: 'https://updates.example/Vizor.AppImage',
            sha256Url: 'https://updates.example/Vizor.AppImage.sha256',
            signatureUrl: 'https://updates.example/Vizor.AppImage.asc',
            zsyncUrl: null,
          ),
        ),
      ],
      child: const ZcashWalletApp(),
    ),
  );
  await tester.pump();
  await tester.pump();
}

class _TestNetworkPrivacyNotifier extends NetworkPrivacyNotifier {
  _TestNetworkPrivacyNotifier(this.torEnabled);

  final bool torEnabled;

  @override
  NetworkPrivacyState build() => torEnabled
      ? const NetworkPrivacyState(
          torEnabled: true,
          status: NetworkPrivacyConnectionStatus.connected,
        )
      : const NetworkPrivacyState.off();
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

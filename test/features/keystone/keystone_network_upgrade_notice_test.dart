import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/keystone/providers/keystone_network_upgrade_notice_provider.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/keystone_scan_help.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/keystone_signing_modal.dart';
import 'package:zcash_wallet/src/providers/post_quantum_activation_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';

import '../../fakes/fake_sync_notifier.dart';
import '../../support/app_test_fonts.dart';

const _notice = ValueKey('keystone_network_upgrade_notice');
const _link = ValueKey('keystone_firmware_link');
const _activation = 300;

Future<bool> _noticeAt({required int tip, int scanned = 0}) async {
  final container = ProviderContainer(
    overrides: [
      syncProvider.overrideWith(
        () => FakeSyncNotifier(
          SyncState(chainTipHeight: tip, scannedHeight: scanned),
        ),
      ),
      postQuantumActiveAtHeightProvider.overrideWithValue(
        (height) => height >= _activation,
      ),
    ],
  );
  addTearDown(container.dispose);
  await container.read(syncProvider.future);
  return container.read(keystoneNetworkUpgradeNoticeProvider);
}

Widget _app(Widget child) => MaterialApp(
  localizationsDelegates: appLocalizationsDelegates,
  builder: (context, child) => AppTheme(data: AppThemeData.dark, child: child!),
  home: Center(child: SizedBox(width: 760, height: 720, child: child)),
);

KeystoneSigningModal _modal({required bool notice}) => KeystoneSigningModal(
  phase: KeystoneSigningModalPhase.ready,
  urParts: const ['ur:zcash-sign-batch/request'],
  error: null,
  title: 'Confirm with Keystone',
  subtitle: 'Scan with Keystone',
  instruction: null,
  primaryLabel: null,
  onPrimary: null,
  secondaryLabel: 'Cancel',
  onSecondary: () {},
  networkUpgradeNotice: notice,
);

void main() {
  setUpAll(loadAppTestFonts);

  group('keystoneNetworkUpgradeNoticeProvider', () {
    test('turns on when the next block is at activation', () async {
      expect(await _noticeAt(tip: _activation - 2), isFalse);
      expect(await _noticeAt(tip: _activation - 1), isTrue);
      expect(await _noticeAt(tip: _activation + 50), isTrue);
    });

    test('uses the higher of the chain tip and the scanned height', () async {
      expect(await _noticeAt(tip: 0, scanned: _activation - 1), isTrue);
    });

    test('stays off before the wallet knows a tip', () async {
      expect(await _noticeAt(tip: 0), isFalse);
    });
  });

  testWidgets('the notice links to the firmware page', (tester) async {
    await tester.pumpWidget(_app(const KeystoneNetworkUpgradeNotice()));

    expect(find.byKey(_notice), findsOneWidget);
    expect(find.byKey(_link), findsOneWidget);
    expect(
      find.textContaining('does not support the latest network upgrade'),
      findsOneWidget,
    );
  });

  testWidgets('the signing modal shows the notice only when asked', (
    tester,
  ) async {
    await tester.pumpWidget(_app(_modal(notice: false)));
    await tester.pump();
    expect(find.byKey(_notice), findsNothing);

    await tester.pumpWidget(_app(_modal(notice: true)));
    await tester.pump();
    expect(find.byKey(_notice), findsOneWidget);
  });
}

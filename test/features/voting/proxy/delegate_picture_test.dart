import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/voting/proxy/delegate_mode_models.dart';
import 'package:zcash_wallet/src/features/voting/proxy/delegate_picture.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_repository.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_routes.dart';
import 'package:zcash_wallet/src/features/voting/proxy/widgets/proxy_delegate_widgets.dart';

import 'support/delegate_mode_test_harness.dart';
import 'support/proxy_test_harness.dart';
import 'support/proxy_values.dart';

/// A shared asset standing in for a bundled delegate picture.
const _picturePath = 'assets/illustrations/donation_vizor_badge.webp';

/// Alice's listing, reviewed unless told otherwise.
ProxyDelegateListing _alice({bool reviewed = true}) => proxyListingOf(
  index: 17,
  reviewed: reviewed,
  handle: 'alice_votes',
  displayName: 'Alice',
);

/// Pumps [child] with [pictures] as the bundled pictures.
Future<void> _pump(
  WidgetTester tester,
  Widget child,
  Map<String, String> pictures,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        delegatePicturesProvider.overrideWith((ref) async => pictures),
      ],
      child: MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: AppTheme(
          data: AppThemeData.light,
          child: Scaffold(body: child),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  group('ProxyDelegateAvatar', () {
    testWidgets('a reviewed delegate shows the picture bundled for its key', (
      tester,
    ) async {
      final alice = _alice();
      await _pump(tester, ProxyDelegateSummary(entry: alice), {
        alice.key.dk: _picturePath,
      });

      expect(find.image(const AssetImage(_picturePath)), findsOne);
      expect(find.byType(ProxyIdenticon), findsNothing);
    });

    testWidgets('the identicon shows without a bundled picture', (
      tester,
    ) async {
      await _pump(tester, ProxyDelegateSummary(entry: _alice()), {
        'zvdk1someone_else': _picturePath,
      });

      expect(find.byType(ProxyIdenticon), findsOne);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('an unreviewed delegate never shows a bundled picture', (
      tester,
    ) async {
      final alice = _alice(reviewed: false);
      await _pump(tester, ProxyDelegateSummary(entry: alice), {
        alice.key.dk: _picturePath,
      });

      expect(find.byType(ProxyIdenticon), findsOne);
      expect(find.byType(Image), findsNothing);
    });
  });

  group('screens', () {
    testWidgets("PD-2 shows a reviewed delegate's bundled picture", (
      tester,
    ) async {
      final scenario = proxyTestScenario();
      final alice = proxyEntry(scenario, 'alice_votes');
      final bjorn = proxyEntry(scenario, 'bjorn_dev');

      await pumpProxyRoute(
        tester,
        proxyDelegateDirectoryRoute(kProxyTestRoundId),
        scenario: scenario,
        pictures: {alice.key.dk: _picturePath},
      );
      Finder inRow(ProxyDelegateListing entry, Finder matching) =>
          find.descendant(
            of: find.byKey(ValueKey('proxy_delegate_row_${entry.index}')),
            matching: matching,
          );
      expect(inRow(alice, find.byType(Image)), findsOne);
      expect(inRow(bjorn, find.byType(Image)), findsNothing);
      expect(inRow(bjorn, find.byType(ProxyIdenticon)), findsOne);
    });

    testWidgets("DG-8 shows the delegate's own picture once Vizor lists it", (
      tester,
    ) async {
      for (final listed in [false, true]) {
        final scenario = delegateRegisteredScenario();
        scenario.status = DelegateModeView(
          status: scenario.status.status,
          listed: listed,
        );

        await pumpDelegateRoute(
          tester,
          kDelegateModePath,
          scenario: scenario,
          overrides: [
            delegatePicturesProvider.overrideWith(
              (ref) async => {kDelegateTestKey.dk: _picturePath},
            ),
          ],
        );

        final identity = find.byKey(const ValueKey('delegate_identity'));
        expect(
          find.descendant(of: identity, matching: find.byType(Image)),
          listed ? findsOne : findsNothing,
          reason: 'listed: $listed',
        );
      }
    });
  });
}

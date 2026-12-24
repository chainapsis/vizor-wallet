import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/payment_links/models/gift_card_usage.dart';
import 'package:zcash_wallet/src/features/payment_links/providers/gift_card_tracking_provider.dart';
import 'package:zcash_wallet/src/features/payment_links/services/gift_card_tracking_service.dart';
import 'package:zcash_wallet/src/features/payment_links/widgets/gift_card_usage_status.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../support/payment_links_screen_support.dart'
    show paymentLinksBootstrap;

class _CountingTracker extends Fake implements GiftCardTrackingService {
  int polls = 0;

  @override
  Future<void> refresh({bool force = false}) async {
    expect(force, isFalse);
    polls++;
  }
}

void main() {
  testWidgets('tracking timing is scoped to the app override', (tester) async {
    final defaults = ProviderContainer();
    addTearDown(defaults.dispose);
    expect(defaults.read(giftCardTrackingTimingProvider), const (
      pollInterval: Duration(seconds: 30),
      minRefreshInterval: Duration(seconds: 30),
    ));
    final tracker = _CountingTracker();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appBootstrapProvider.overrideWithValue(paymentLinksBootstrap),
          giftCardTrackingServiceProvider.overrideWithValue(tracker),
          giftCardTrackingTimingProvider.overrideWithValue(const (
            pollInterval: Duration(seconds: 1),
            minRefreshInterval: Duration(milliseconds: 500),
          )),
        ],
        child: const GiftCardTrackingScope(child: SizedBox()),
      ),
    );
    expect(tracker.polls, 1);
    await tester.pump(const Duration(milliseconds: 999));
    expect(tracker.polls, 1);
    await tester.pump(const Duration(milliseconds: 1));
    expect(tracker.polls, 2);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    expect(tracker.polls, 2);
  });

  testWidgets('only the failed card displays a card-specific update error', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        giftCardUsageProvider(
          'bad',
        ).overrideWith((ref) async => const GiftCardUsage()),
        giftCardUsageProvider(
          'good',
        ).overrideWith((ref) async => const GiftCardUsage()),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: AppTheme(
            data: AppThemeData.dark,
            child: const Scaffold(
              body: Column(
                children: [
                  GiftCardUsageStatusView(key: ValueKey('bad'), address: 'bad'),
                  GiftCardUsageStatusView(
                    key: ValueKey('good'),
                    address: 'good',
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final notifier = container.read(giftCardTrackingStateProvider.notifier);
    final failures = {'bad'};
    notifier.update(false, false, failures);
    failures.clear(); // Published state must not share a mutable caller set.
    await tester.pump();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('bad')),
        matching: find.textContaining('Update failed'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('good')),
        matching: find.textContaining('Update failed'),
      ),
      findsNothing,
    );
    notifier.update(false, true);
    await tester.pump();
    expect(find.textContaining('Update failed'), findsNWidgets(2));
    notifier.update(false, false);
    await tester.pump();
    expect(find.textContaining('Update failed'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'shows cached use independently of update errors and refreshes reactively',
    (tester) async {
      var usage = GiftCardUsage(
        status: GiftCardUsageStatus.unused,
        checkedAt: DateTime.utc(2026),
      );
      final container = ProviderContainer(
        overrides: [
          giftCardUsageProvider('card').overrideWith((ref) async => usage),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            home: AppTheme(
              data: AppThemeData.dark,
              child: const Scaffold(
                body: GiftCardUsageStatusView(
                  address: 'card',
                  showCheckedAt: true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Card use: Unused'), findsOneWidget);
      container
          .read(giftCardTrackingStateProvider.notifier)
          .update(false, true);
      await tester.pump();
      expect(find.text('Card use: Unused · Update failed'), findsOneWidget);
      usage = GiftCardUsage(
        status: GiftCardUsageStatus.used,
        checkedAt: DateTime.utc(2026),
        cleaned: true,
      );
      container.invalidate(giftCardUsageProvider('card'));
      await tester.pumpAndSettle();
      expect(find.text('Card use: Used'), findsOneWidget);
      expect(find.textContaining('Last checked:'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

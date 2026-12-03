import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/navigation/route_owned_redirect.dart';
import 'package:zcash_wallet/src/core/sharing/nearby_sharing.dart';
import 'package:zcash_wallet/src/core/sharing/nearby_sharing_content.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/payment_request_flow_provider.dart';
import 'package:zcash_wallet/src/providers/sync_keep_awake_provider.dart';

class _Accounts extends AccountNotifier {
  @override
  FutureOr<AccountState> build() => const AccountState(
    accounts: [AccountInfo(uuid: 'a', name: 'Alice', order: 0)],
    activeAccountUuid: 'a',
    activeAddress: 'u1alice',
  );
  void switchForTest() => state = const AsyncData(
    AccountState(
      accounts: [AccountInfo(uuid: 'b', name: 'Bob', order: 0)],
      activeAccountUuid: 'b',
      activeAddress: 'u1bob',
    ),
  );
}

class _Security extends AppSecurityNotifier {
  @override
  AppSecurityState build() =>
      const AppSecurityState(isPasswordConfigured: true, isUnlocked: true);
  void lockForTest() => state = const AppSecurityState(
    isPasswordConfigured: true,
    isUnlocked: false,
  );
}

class _Enabled extends NearbySharingEnabledNotifier {
  @override
  bool build() => true;
}

class _Flow extends PaymentRequestFlowNotifier {
  @override
  PaymentRequestFlowState? build() => null;
}

class _Native extends NearbySharingNative {
  final calls = <String?>[];
  final tokens = <String?>[];
  @override
  Future<bool> isSupported() async => true;
  @override
  Future<void> setOffer(String? uri, String title, {String? token}) async {
    calls.add(uri);
    tokens.add(token);
  }
}

void main() {
  late ProviderContainer container;
  late GoRouter router;
  late _Native native;
  late RouteOwnedNavigationObserver observer;

  Future<void> mount(
    WidgetTester tester, {
    bool request = false,
    bool receive = false,
  }) async {
    native = _Native();
    observer = RouteOwnedNavigationObserver();
    container = ProviderContainer(
      overrides: [
        appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
        accountProvider.overrideWith(_Accounts.new),
        appSecurityProvider.overrideWith(_Security.new),
        nearbySharingEnabledProvider.overrideWith(_Enabled.new),
        nearbySharingNativeProvider.overrideWithValue(native),
        syncKeepAwakePrivacyLockVisibleProvider.overrideWithValue(false),
        paymentRequestFlowProvider.overrideWith(_Flow.new),
      ],
    );
    router = GoRouter(
      initialLocation: receive
          ? '/send'
          : request
          ? '/receive/request'
          : '/home',
      observers: [observer],
      routes: [
        GoRoute(
          path: '/home',
          builder: (_, _) => const NearbySharingContent(
            path: '/home',
            useActiveAddress: true,
            child: Scaffold(body: Text('Home')),
          ),
        ),
        GoRoute(
          path: '/receive/request',
          builder: (_, _) => const NearbySharingContent(
            path: '/receive/request',
            uri: 'zcash:u1alice?amount=0.12345678',
            accountUuid: 'a',
            network: 'main',
            child: Scaffold(body: Text('Request')),
          ),
        ),
        GoRoute(
          path: '/send',
          builder: (_, _) => NearbySharingContent(
            path: '/send',
            receiveOnly: true,
            enabled: receive,
            child: const Scaffold(body: Text('Send')),
          ),
        ),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          routerConfig: router,
          localizationsDelegates: appLocalizationsDelegates,
        ),
      ),
    );
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      router.dispose();
      observer.dispose();
      container.dispose();
      native.dispose();
    });
  }

  testWidgets(
    'receiving is scoped to an unlocked visible route without exposing our address',
    (tester) async {
      await mount(tester, receive: true);
      expect(native.calls.last, isNull);
      expect(
        native.tokens.last,
        isNotNull,
        reason: 'a receiver has an offer token but no address',
      );
      (container.read(appSecurityProvider.notifier) as _Security).lockForTest();
      expect(native.tokens.last, isNull);
      await tester.pumpAndSettle();
      expect(native.tokens.last, isNull);
    },
  );

  testWidgets('withdraws before navigation and republishes after returning', (
    tester,
  ) async {
    await mount(tester);
    expect(native.calls.last, 'zcash:u1alice');
    unawaited(router.push('/send'));
    await tester.pump();
    expect(native.calls.last, isNull);
    await tester.pumpAndSettle();
    expect(native.calls.last, isNull);
    router.pop();
    await tester.pump();
    expect(native.calls.last, isNull, reason: 'outgoing route has not settled');
    await tester.pumpAndSettle();
    expect(native.calls.last, 'zcash:u1alice');
  });

  testWidgets('a popup covers the share source until its exit completes', (
    tester,
  ) async {
    await mount(tester);
    unawaited(
      showDialog<void>(
        context: router.routerDelegate.navigatorKey.currentContext!,
        builder: (_) => const AlertDialog(content: Text('Covered')),
      ),
    );
    await tester.pumpAndSettle();
    expect(native.calls.last, isNull);
    router.pop();
    await tester.pump();
    expect(native.calls.last, isNull);
    await tester.pumpAndSettle();
    expect(native.calls.last, 'zcash:u1alice');
  });

  testWidgets(
    'system sharing inactivity does not revoke the handed-off provider',
    (tester) async {
      await mount(tester);
      final calls = native.calls.length;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(native.calls.length, calls);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(native.calls.length, calls);
    },
  );

  testWidgets('locking revokes already offered content', (tester) async {
    await mount(tester);
    (container.read(appSecurityProvider.notifier) as _Security).lockForTest();
    expect(native.calls.last, isNull);
    await tester.pumpAndSettle();
    expect(native.calls.last, isNull);
  });

  testWidgets('an old request is not rebound to a newly selected account', (
    tester,
  ) async {
    await mount(tester, request: true);
    expect(native.calls.last, 'zcash:u1alice?amount=0.12345678');
    (container.read(accountProvider.notifier) as _Accounts).switchForTest();
    await tester.pumpAndSettle();
    expect(native.calls.last, isNull);
  });

  testWidgets('background revokes and foreground rechecks content', (
    tester,
  ) async {
    await mount(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(native.calls.last, isNull);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(native.calls.last, 'zcash:u1alice');
  });
}

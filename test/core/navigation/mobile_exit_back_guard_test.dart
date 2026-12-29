@Tags(['mobile'])
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/core/navigation/mobile_exit_back_guard.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

_ExitBackTestRouter _exitBackRouter({
  MobileExitBackGuard? exitBackGuard,
  String initialLocation = '/home',
  List<RouteBase> routes = const [],
  bool Function()? handleBackAboveRouter,
}) {
  final navigatorKey = GlobalKey<NavigatorState>();
  final guard =
      exitBackGuard ?? MobileExitBackGuard(platform: TargetPlatform.android);
  late final GoRouter router;
  final dispatcher = MobileExitBackDispatcher(
    exitBackGuard: guard,
    navigatorKey: navigatorKey,
    canPop: () => router.canPop(),
    currentLocation: () =>
        router.routerDelegate.currentConfiguration.uri.toString(),
    handleBackAboveRouter: handleBackAboveRouter,
  );
  addTearDown(dispatcher.dispose);
  router = GoRouter(
    navigatorKey: navigatorKey,
    initialLocation: initialLocation,
    routes: routes.isEmpty
        ? [
            _placeholderRoute('/home', 'Home route'),
            _placeholderRoute('/detail', 'Detail route'),
          ]
        : routes,
  );
  return _ExitBackTestRouter(
    router: router,
    dispatcher: dispatcher,
    exitBackGuard: guard,
  );
}

class _ExitBackTestRouter {
  const _ExitBackTestRouter({
    required this.router,
    required this.dispatcher,
    required this.exitBackGuard,
  });

  final GoRouter router;
  final MobileExitBackDispatcher dispatcher;
  final MobileExitBackGuard exitBackGuard;
}

GoRoute _placeholderRoute(String path, String label) => GoRoute(
  path: path,
  builder: (_, _) => Center(child: Text(label)),
);

/// Stand-in for a migration screen's back scope: a route that cannot pop but
/// still wants the back press.
class _RouteLevelBackHandler extends StatelessWidget {
  const _RouteLevelBackHandler({required this.label, this.onBack});

  final String label;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (didPop) return;
      onBack?.call();
    },
    child: Center(child: Text(label)),
  );
}

Widget _app(
  _ExitBackTestRouter testRouter, {
  AppThemeData theme = AppThemeData.dark,
}) => MaterialApp.router(
  localizationsDelegates: appLocalizationsDelegates,
  routeInformationProvider: testRouter.router.routeInformationProvider,
  routeInformationParser: testRouter.router.routeInformationParser,
  routerDelegate: testRouter.router.routerDelegate,
  backButtonDispatcher: testRouter.dispatcher,
  onNavigationNotification: testRouter.dispatcher.handleNavigationNotification,
  builder: (_, child) => AppTheme(data: theme, child: child!),
);

List<MethodCall> _capturePlatformCalls(WidgetTester tester) {
  final calls = <MethodCall>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      calls.add(call);
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  return calls;
}

int _systemNavigatorPopCallCount(List<MethodCall> calls) =>
    calls.where((call) => call.method == 'SystemNavigator.pop').length;

void _clearExitHint(_ExitBackTestRouter testRouter) {
  testRouter.exitBackGuard.reset();
  MobileExitBackGuard.dismissVisibleHint();
}

const _exitHintMessage = 'Go back again to exit';

void main() {
  tearDown(MobileExitBackGuard.dismissVisibleHint);

  testWidgets('an above-router modal answers root back before the exit hint', (
    tester,
  ) async {
    final platformCalls = _capturePlatformCalls(tester);
    var modalIsUp = true;
    final testRouter = _exitBackRouter(
      handleBackAboveRouter: () {
        if (!modalIsUp) return false;
        modalIsUp = false;
        return true;
      },
    );
    await tester.pumpWidget(_app(testRouter));
    await tester.pumpAndSettle();

    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();

    expect(
      modalIsUp,
      isFalse,
      reason: 'the press dismissed the card, not the screen under it',
    );
    expect(
      find.text(_exitHintMessage),
      findsNothing,
      reason: 'a press the card consumed must not arm the exit hint',
    );
    expect(_systemNavigatorPopCallCount(platformCalls), 0);

    // With the card gone the next press behaves exactly as before.
    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();
    expect(find.text(_exitHintMessage), findsOneWidget);
    expect(_systemNavigatorPopCallCount(platformCalls), 0);
    _clearExitHint(testRouter);
  });

  for (final location in [
    '/receive',
    '/gift',
    '/onboarding/secret-passphrase',
    '/onboarding/set-passcode',
    '/add-account',
  ]) {
    testWidgets('root $location delegates back to its own PopScope', (
      tester,
    ) async {
      final platformCalls = _capturePlatformCalls(tester);
      var backCalls = 0;
      final testRouter = _exitBackRouter(
        initialLocation: location,
        routes: [
          GoRoute(
            path: location,
            builder: (_, _) => _RouteLevelBackHandler(
              label: 'Gift route',
              onBack: () => backCalls++,
            ),
          ),
        ],
      );
      await tester.pumpWidget(_app(testRouter));
      await tester.pumpAndSettle();
      await testRouter.dispatcher.didPopRoute();
      await testRouter.dispatcher.didPopRoute();
      await tester.pump();
      expect(backCalls, 2);
      expect(_systemNavigatorPopCallCount(platformCalls), 0);
      expect(find.text(_exitHintMessage), findsNothing);
    });
  }

  testWidgets(
    'android root back reaches Quantum-Safe /receive?pool=transparent fallback',
    (tester) async {
      final platformCalls = _capturePlatformCalls(tester);
      final testRouter = _exitBackRouter(
        initialLocation: '/receive?pool=transparent',
        routes: [
          _placeholderRoute('/home', 'Home route'),
          GoRoute(
            path: '/receive',
            builder: (context, _) => _RouteLevelBackHandler(
              label: 'Receive route',
              onBack: () => GoRouter.of(context).go('/home'),
            ),
          ),
        ],
      );
      await tester.pumpWidget(_app(testRouter));
      await tester.pumpAndSettle();

      expect(find.text('Receive route'), findsOneWidget);
      expect(testRouter.router.canPop(), isFalse);

      expect(await testRouter.dispatcher.didPopRoute(), isTrue);
      await tester.pumpAndSettle();

      expect(find.text('Home route'), findsOneWidget);
      expect(find.text(_exitHintMessage), findsNothing);
      expect(_systemNavigatorPopCallCount(platformCalls), 0);
    },
  );

  testWidgets('android root back shows a lower exit hint before exiting', (
    tester,
  ) async {
    final platformCalls = _capturePlatformCalls(tester);
    final testRouter = _exitBackRouter();
    await tester.pumpWidget(_app(testRouter));
    await tester.pumpAndSettle();

    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();

    final surfaceFinder = find.byKey(
      const ValueKey('mobile_exit_back_hint_surface'),
    );
    expect(find.text(_exitHintMessage), findsOneWidget);
    expect(surfaceFinder, findsOneWidget);

    final screenHeight = tester.getSize(find.byType(MaterialApp)).height;
    final hintCenter = tester.getCenter(surfaceFinder);
    expect(hintCenter.dy, greaterThan(screenHeight * 0.55));
    expect(hintCenter.dy, lessThan(screenHeight * 0.8));
    expect(_systemNavigatorPopCallCount(platformCalls), 0);

    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();
    expect(_systemNavigatorPopCallCount(platformCalls), 1);
    expect(find.text(_exitHintMessage), findsNothing);
  });

  testWidgets('android root back requires the second press inside the window', (
    tester,
  ) async {
    final testRouter = _exitBackRouter();
    await tester.pumpWidget(_app(testRouter));
    await tester.pumpAndSettle();

    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();
    expect(find.text(_exitHintMessage), findsOneWidget);

    await tester.pump(MobileExitBackGuard.confirmationWindow);
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.text(_exitHintMessage), findsNothing);

    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();
    expect(find.text(_exitHintMessage), findsOneWidget);
    _clearExitHint(testRouter);
  });

  testWidgets('android root back confirmation resets after app lifecycle', (
    tester,
  ) async {
    final platformCalls = _capturePlatformCalls(tester);
    final testRouter = _exitBackRouter();
    await tester.pumpWidget(_app(testRouter));
    await tester.pumpAndSettle();

    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();
    expect(find.text(_exitHintMessage), findsOneWidget);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();

    expect(find.text(_exitHintMessage), findsNothing);

    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();
    expect(find.text(_exitHintMessage), findsOneWidget);
    expect(_systemNavigatorPopCallCount(platformCalls), 0);
    _clearExitHint(testRouter);
  });

  testWidgets('android root back guard covers unlock and onboarding routes', (
    tester,
  ) async {
    final platformCalls = _capturePlatformCalls(tester);
    final testRouter = _exitBackRouter(
      initialLocation: '/unlock',
      routes: [
        _placeholderRoute('/unlock', 'Unlock route'),
        _placeholderRoute('/welcome', 'Welcome route'),
      ],
    );
    await tester.pumpWidget(_app(testRouter));
    await tester.pumpAndSettle();

    expect(find.text('Unlock route'), findsOneWidget);

    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();
    expect(find.text(_exitHintMessage), findsOneWidget);
    expect(_systemNavigatorPopCallCount(platformCalls), 0);

    testRouter.exitBackGuard.reset();
    MobileExitBackGuard.dismissVisibleHint();
    testRouter.router.go('/welcome');
    await tester.pumpAndSettle();
    expect(find.text('Welcome route'), findsOneWidget);

    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();
    expect(find.text(_exitHintMessage), findsOneWidget);
    expect(_systemNavigatorPopCallCount(platformCalls), 0);
    _clearExitHint(testRouter);
  });

  testWidgets('android pushed routes pop before the exit hint is considered', (
    tester,
  ) async {
    final testRouter = _exitBackRouter();
    await tester.pumpWidget(_app(testRouter));
    await tester.pumpAndSettle();

    testRouter.router.push('/detail');
    await tester.pumpAndSettle();
    expect(find.text('Detail route'), findsOneWidget);

    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pumpAndSettle();

    expect(find.text('Detail route'), findsNothing);
    expect(find.text('Home route'), findsOneWidget);
    expect(find.text(_exitHintMessage), findsNothing);
  });

  testWidgets('exit hint follows the resolved app theme', (tester) async {
    final testRouter = _exitBackRouter();
    await tester.pumpWidget(_app(testRouter, theme: AppThemeData.light));
    await tester.pumpAndSettle();

    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();

    final decoration =
        tester
                .widget<DecoratedBox>(
                  find.byKey(const ValueKey('mobile_exit_back_hint_surface')),
                )
                .decoration
            as BoxDecoration;
    expect(decoration.color, AppThemeData.light.colors.background.inverse);

    final text = tester.widget<Text>(
      find.byKey(const ValueKey('mobile_exit_back_hint_text')),
    );
    expect(text.style?.color, AppThemeData.light.colors.text.inverse);
    expect(text.style?.decoration, TextDecoration.none);
    _clearExitHint(testRouter);
  });

  testWidgets('android root back reaches migration routes that cannot pop', (
    tester,
  ) async {
    final platformCalls = _capturePlatformCalls(tester);
    var handledBacks = 0;
    final testRouter = _exitBackRouter(
      initialLocation: '/migration/options',
      routes: [
        _placeholderRoute('/home', 'Home route'),
        GoRoute(
          path: '/migration/options',
          builder: (_, _) => _RouteLevelBackHandler(
            label: 'Migration options route',
            onBack: () => handledBacks++,
          ),
        ),
      ],
    );
    await tester.pumpWidget(_app(testRouter));
    await tester.pumpAndSettle();

    expect(find.text('Migration options route'), findsOneWidget);
    expect(testRouter.router.canPop(), isFalse);

    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();

    expect(handledBacks, 1);
    expect(find.text(_exitHintMessage), findsNothing);
    expect(_systemNavigatorPopCallCount(platformCalls), 0);
  });

  testWidgets('a migration route that blocks back never shows the exit hint', (
    tester,
  ) async {
    final platformCalls = _capturePlatformCalls(tester);
    final testRouter = _exitBackRouter(
      initialLocation: '/migration/private/start',
      routes: [
        _placeholderRoute('/home', 'Home route'),
        GoRoute(
          path: '/migration/private/start',
          // No fallback: the screen is holding back while work is in flight.
          builder: (_, _) =>
              const _RouteLevelBackHandler(label: 'Migration start route'),
        ),
      ],
    );
    await tester.pumpWidget(_app(testRouter));
    await tester.pumpAndSettle();

    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();
    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();

    expect(find.text('Migration start route'), findsOneWidget);
    expect(find.text(_exitHintMessage), findsNothing);
    expect(_systemNavigatorPopCallCount(platformCalls), 0);
  });

  testWidgets('a migration route without a back handler still exits', (
    tester,
  ) async {
    final platformCalls = _capturePlatformCalls(tester);
    final testRouter = _exitBackRouter(
      initialLocation: '/migration/intro',
      routes: [
        _placeholderRoute('/home', 'Home route'),
        _placeholderRoute('/migration/intro', 'Migration intro route'),
      ],
    );
    await tester.pumpWidget(_app(testRouter));
    await tester.pumpAndSettle();

    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();
    expect(find.text(_exitHintMessage), findsOneWidget);
    expect(_systemNavigatorPopCallCount(platformCalls), 0);

    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();
    expect(_systemNavigatorPopCallCount(platformCalls), 1);
  });

  testWidgets('android root back reaches a deep-linked send that cannot pop', (
    tester,
  ) async {
    final platformCalls = _capturePlatformCalls(tester);
    var handledBacks = 0;
    // A `zcash:` payment URI opens /send with `go`, so it is the whole stack.
    // Skipping the route layer there shows the exit hint while the screen's
    // toolbar arrow goes to /home — the two back affordances must agree.
    final testRouter = _exitBackRouter(
      initialLocation: '/send',
      routes: [
        _placeholderRoute('/home', 'Home route'),
        GoRoute(
          path: '/send',
          builder: (_, _) => _RouteLevelBackHandler(
            label: 'Send route',
            onBack: () => handledBacks++,
          ),
        ),
      ],
    );
    await tester.pumpWidget(_app(testRouter));
    await tester.pumpAndSettle();

    expect(find.text('Send route'), findsOneWidget);
    expect(testRouter.router.canPop(), isFalse);

    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();

    expect(handledBacks, 1);
    expect(find.text(_exitHintMessage), findsNothing);
    expect(_systemNavigatorPopCallCount(platformCalls), 0);
  });

  testWidgets('a send step that blocks back never shows the exit hint', (
    tester,
  ) async {
    final platformCalls = _capturePlatformCalls(tester);
    final testRouter = _exitBackRouter(
      initialLocation: '/send/review',
      routes: [
        _placeholderRoute('/home', 'Home route'),
        GoRoute(
          path: '/send/review',
          // No fallback: the screen is holding back while the send is being
          // prepared.
          builder: (_, _) =>
              const _RouteLevelBackHandler(label: 'Send review route'),
        ),
      ],
    );
    await tester.pumpWidget(_app(testRouter));
    await tester.pumpAndSettle();

    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();
    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();

    expect(find.text('Send review route'), findsOneWidget);
    expect(find.text(_exitHintMessage), findsNothing);
    expect(_systemNavigatorPopCallCount(platformCalls), 0);
  });

  testWidgets(
    'android root back reaches a deep-linked Gift Card screen that cannot pop',
    (tester) async {
      final platformCalls = _capturePlatformCalls(tester);
      var handledBacks = 0;
      // An incoming Card link opens /payment-links with `go`, so the wizard's
      // local steps sit on a stack that cannot pop.
      final testRouter = _exitBackRouter(
        initialLocation: '/payment-links',
        routes: [
          _placeholderRoute('/home', 'Home route'),
          GoRoute(
            path: '/payment-links',
            builder: (_, _) => _RouteLevelBackHandler(
              label: 'Gift Card route',
              onBack: () => handledBacks++,
            ),
          ),
        ],
      );
      await tester.pumpWidget(_app(testRouter));
      await tester.pumpAndSettle();

      expect(testRouter.router.canPop(), isFalse);
      expect(await testRouter.dispatcher.didPopRoute(), isTrue);
      await tester.pump();

      expect(handledBacks, 1);
      expect(find.text(_exitHintMessage), findsNothing);
      expect(_systemNavigatorPopCallCount(platformCalls), 0);
    },
  );

  testWidgets('a Gift Card page without a step back still exits', (
    tester,
  ) async {
    final platformCalls = _capturePlatformCalls(tester);
    final testRouter = _exitBackRouter(
      initialLocation: '/payment-links',
      routes: [
        _placeholderRoute('/home', 'Home route'),
        _placeholderRoute('/payment-links', 'Gift Card route'),
      ],
    );
    await tester.pumpWidget(_app(testRouter));
    await tester.pumpAndSettle();

    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();
    expect(find.text(_exitHintMessage), findsOneWidget);

    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();
    expect(_systemNavigatorPopCallCount(platformCalls), 1);
  });

  testWidgets('a send route without a back handler still exits', (
    tester,
  ) async {
    final platformCalls = _capturePlatformCalls(tester);
    final testRouter = _exitBackRouter(
      initialLocation: '/send/status',
      routes: [
        _placeholderRoute('/home', 'Home route'),
        _placeholderRoute('/send/status', 'Send status route'),
      ],
    );
    await tester.pumpWidget(_app(testRouter));
    await tester.pumpAndSettle();

    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();
    expect(find.text(_exitHintMessage), findsOneWidget);
    expect(_systemNavigatorPopCallCount(platformCalls), 0);

    expect(await testRouter.dispatcher.didPopRoute(), isTrue);
    await tester.pump();
    expect(_systemNavigatorPopCallCount(platformCalls), 1);
  });

  testWidgets(
    'a route outside the listed flows keeps the immediate exit hint',
    (tester) async {
      var handledBacks = 0;
      final testRouter = _exitBackRouter(
        initialLocation: '/settings',
        routes: [
          _placeholderRoute('/home', 'Home route'),
          GoRoute(
            path: '/settings',
            builder: (_, _) => _RouteLevelBackHandler(
              label: 'Settings route',
              onBack: () => handledBacks++,
            ),
          ),
        ],
      );
      await tester.pumpWidget(_app(testRouter));
      await tester.pumpAndSettle();

      expect(await testRouter.dispatcher.didPopRoute(), isTrue);
      await tester.pump();

      // The delegate-first path is scoped to `/migration` and `/send`;
      // everywhere else the root back press goes straight to the exit hint as
      // before.
      expect(handledBacks, 0);
      expect(find.text(_exitHintMessage), findsOneWidget);
      _clearExitHint(testRouter);
    },
  );

  testWidgets('non-Android mobile platforms do not intercept root back', (
    tester,
  ) async {
    final testRouter = _exitBackRouter(
      exitBackGuard: MobileExitBackGuard(platform: TargetPlatform.iOS),
    );
    await tester.pumpWidget(_app(testRouter));
    await tester.pumpAndSettle();

    expect(await testRouter.dispatcher.didPopRoute(), isFalse);
    await tester.pump();
    expect(find.text(_exitHintMessage), findsNothing);
  });
}

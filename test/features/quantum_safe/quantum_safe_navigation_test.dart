import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/features/quantum_safe/quantum_safe_navigation.dart';

void main() {
  testWidgets('a vault Send that Home opened returns to Home', (tester) async {
    final router = GoRouter(
      initialLocation: '/home',
      routes: [
        GoRoute(path: '/home', builder: (_, _) => const Text('home')),
        GoRoute(
          path: '/send',
          builder: (context, _) => GestureDetector(
            onTap: () => returnToQuantumSafeStorage(context),
            child: const Text('leave send'),
          ),
        ),
        GoRoute(path: '/settings', builder: (_, _) => const Text('settings')),
        GoRoute(
          path: kQuantumSafeStorageRoute,
          builder: (_, _) => const Text('vault'),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(child: MaterialApp.router(routerConfig: router)),
    );
    unawaited(router.push('/send'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('leave send'));
    await tester.pumpAndSettle();

    expect(find.text('home'), findsOneWidget);
    expect(router.canPop(), isFalse);
  });
}

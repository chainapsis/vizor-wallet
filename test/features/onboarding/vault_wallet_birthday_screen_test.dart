import '../../support/birthday_test_endpoints.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'dart:async';
import 'dart:typed_data';

import '../../support/vault_onboarding_test_support.dart' as scan;
import '../../support/vault_test_async.dart' show settle;
import '../../figma_compare/figma_compare_font_loader.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/onboarding/import/import_birthday_estimator.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_onboarding_progress_scope.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_customise_account_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_account_scan_controller.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_wallet_birthday_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_account_confirmation_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/shared/onboarding_flow_args.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';
import 'package:zcash_wallet/src/rust/api/vault.dart' as native;

const _mobile = kAppFormFactor == AppFormFactor.mobile;
final _modeHeight = _mobile
    ? find.byKey(const ValueKey('mobile_import_birthday_mode_height'))
    : find.text('Enter the block height');
final _continue = find.byKey(
  ValueKey(
    _mobile
        ? 'mobile_import_birthday_continue'
        : 'vault_birthday_submit_button',
  ),
);

ImportBirthdayMetadata _metadata() => ImportBirthdayMetadata(
  saplingActivationHeight: 419200,
  saplingActivationDate: DateTime(2018, 10, 28),
  tipHeight: 3600000,
  tipDate: DateTime(2026, 11, 14),
);

VaultAccountDraft _draft() => VaultAccountDraft.fromNative(
  walletNetwork: 'main',
  account: native.VaultAccountExport(
    canonicalBytes: Uint8List.fromList([1, 2, 3]),
    ufvk: 'public-test-only',
    accountIndex: 0,
    seedFingerprint: Uint8List(32),
    accountCommitment: Uint8List(32),
    quantumSafeKeys: 0,
    hasShieldedKeys: false,
  ),
);

class _Network extends RpcEndpointNotifier {
  @override
  RpcEndpointConfig build() => defaultRpcEndpointConfig('main');
}

Future<ProviderContainer> _mount(
  WidgetTester tester, {
  int? confirmed,
  bool startAtAccount = false,
  BirthdayTestEndpoints? endpoints,
  Future<ImportBirthdayMetadata> Function({
    required RpcEndpointConfig endpoint,
  })?
  loader,
  required Future<ImportBirthdayMetadata> metadata,
  ValueChanged<CustomiseAccountArgs>? onConfirmed,
  ValueNotifier<VaultBirthdayArgs>? argsUpdates,
}) async {
  await tester.binding.setSurfaceSize(
    const Size(_mobile ? 393 : 1000, _mobile ? 852 : 900),
  );
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final args = VaultBirthdayArgs(
    draft: _draft(),
    initialBirthdayHeight: confirmed,
  );
  final router = GoRouter(
    initialLocation: startAtAccount
        ? '/onboarding/vault/account'
        : '/onboarding/vault/birthday',
    routes: [
      GoRoute(
        path: '/onboarding/vault/account',
        builder: (_, _) => VaultAccountConfirmationScreen(args: args),
      ),
      GoRoute(
        path: '/onboarding/vault/birthday',
        builder: (_, _) => argsUpdates == null
            ? VaultWalletBirthdayScreen(args: args)
            : ValueListenableBuilder<VaultBirthdayArgs>(
                valueListenable: argsUpdates,
                builder: (_, value, _) =>
                    VaultWalletBirthdayScreen(args: value),
              ),
      ),
      GoRoute(
        path: _mobile
            ? '/onboarding/customise-account'
            : '/onboarding/vault/customise-account',
        builder: (_, state) {
          onConfirmed?.call(
            mobileOnboardingPayload(state.extra) as CustomiseAccountArgs,
          );
          return const Text('Name route');
        },
      ),
    ],
  );
  addTearDown(router.dispose);
  final container = ProviderContainer(
    overrides: [
      appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
      rpcEndpointProvider.overrideWith(_Network.new),
      rpcEndpointFailoverProvider.overrideWith(
        () => endpoints ?? BirthdayTestEndpoints(),
      ),
      importBirthdayMetadataLoaderProvider.overrideWithValue(
        loader ?? ({required endpoint}) => metadata,
      ),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: appSupportedLocales(),

        routerConfig: router,
        builder: (_, child) => AppTheme(
          data: AppThemeData.light,
          child: MobileOnboardingProgressFrame(
            child: Material(type: MaterialType.transparency, child: child!),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return container;
}

/// The date comes first, and the height starts blank.
Future<void> _expectEmptyEntry(WidgetTester tester) async {
  expect(find.byType(TextField), findsNothing);
  await tester.tap(_modeHeight);
  await tester.pumpAndSettle();
  expect(
    tester.widget<TextField>(find.byType(TextField)).controller!.text,
    isEmpty,
  );
}

void main() {
  setUpAll(loadFigmaCompareFonts);
  testWidgets('account confirmation leads to an empty birthday', (
    tester,
  ) async {
    await _mount(
      tester,
      startAtAccount: true,
      metadata: Future.value(_metadata()),
    );
    await tester.pumpAndSettle();
    expect(find.text('Vault found'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('vault_account_confirmation_continue')),
    );
    await tester.pumpAndSettle();
    await _expectEmptyEntry(tester);
    expect(find.text('Account found'), findsNothing);
    expect(find.text('Vault found'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'the birthday stays empty after the production wrapper retries metadata',
    (tester) async {
      final fallback = defaultRpcEndpointConfig(
        'main',
      ).copyWith(lightwalletdUrl: 'https://birthday-fallback.invalid');
      final endpoints = BirthdayTestEndpoints(fallback: fallback);
      final attempted = <String>[];
      await _mount(
        tester,
        metadata: Future.value(_metadata()),
        endpoints: endpoints,
        loader: ({required endpoint}) async {
          attempted.add(endpoint.normalizedLightwalletdUrl);
          if (attempted.length == 1) {
            throw TimeoutException('synthetic primary unavailable');
          }
          return _metadata();
        },
      );
      await tester.pumpAndSettle();
      expect(attempted, [
        defaultRpcEndpointConfig('main').normalizedLightwalletdUrl,
        fallback.normalizedLightwalletdUrl,
      ]);
      expect(endpoints.operations, ['import birthday metadata']);
      await _expectEmptyEntry(tester);
      expect(tester.takeException(), isNull);
    },
  );

  if (_mobile) {
    testWidgets('goOnboarding Back restores the confirmed numeric height', (
      tester,
    ) async {
      final draft = _draft();
      final setup = CustomiseAccountArgs(
        setupArgs: SetPasswordScreenArgs.importVault(
          draft: draft,
          birthdayHeight: 2400123,
        ),
      );
      VaultBirthdayArgs? backArgs;
      final router = GoRouter(
        initialLocation: '/onboarding/customise-account',
        routes: [
          GoRoute(
            path: '/onboarding/customise-account',
            builder: (_, _) => MobileCustomiseAccountScreen(args: setup),
          ),
          GoRoute(
            path: '/onboarding/vault/birthday',
            builder: (_, state) {
              backArgs =
                  mobileOnboardingPayload(state.extra) as VaultBirthdayArgs;
              return VaultWalletBirthdayScreen(args: backArgs!);
            },
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
            rpcEndpointProvider.overrideWith(_Network.new),
            rpcEndpointFailoverProvider.overrideWith(BirthdayTestEndpoints.new),
            vaultBirthdayMetadataEnabledProvider.overrideWithValue(false),
          ],
          child: MaterialApp.router(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: appSupportedLocales(),

            routerConfig: router,
            builder: (_, child) => AppTheme(
              data: AppThemeData.light,
              child: MobileOnboardingProgressFrame(child: child!),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        router.canPop(),
        isFalse,
        reason: 'exercise goOnboarding, not the retained-page pop path',
      );
      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.pumpAndSettle();
      expect(
        router.routeInformationProvider.value.uri.path,
        '/onboarding/vault/birthday',
      );
      expect(backArgs!.initialBirthdayHeight, 2400123);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '2400123',
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('scanner forwards no height, and only after retirement', (
    tester,
  ) async {
    final api = scan.ScanApi()..response = Completer();
    final h = await scan.mount(tester, api: api, network: 'main');
    h.cameras.first.stream.add(Uint8List.fromList([8, 1, 16, 1]));
    api.response!.complete(scan.complete());
    await settle(tester);
    expect(h.confirmation, isNull);
    h.cameras.first.stopped.complete(true);
    await settle(tester);
    expect(h.confirmation, isNotNull);
    expect(h.confirmation!.initialBirthdayHeight, isNull);
  });

  testWidgets('Vault birthday restores the confirmed height as a number', (
    tester,
  ) async {
    final pending = Completer<ImportBirthdayMetadata>();
    await _mount(tester, confirmed: 2400123, metadata: pending.future);
    expect(find.text('2400123'), findsOneWidget);
    pending.complete(_metadata());
    await tester.pumpAndSettle();
    expect(find.text('2400123'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the birthday stays empty when metadata fails', (tester) async {
    final pending = Completer<ImportBirthdayMetadata>();
    await _mount(tester, metadata: pending.future);
    pending.completeError(StateError('test-only metadata unavailable'));
    await tester.pumpAndSettle();
    await _expectEmptyEntry(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('late tip cannot overwrite an earlier user input', (
    tester,
  ) async {
    final pending = Completer<ImportBirthdayMetadata>();
    await _mount(tester, metadata: pending.future);
    await tester.tap(_modeHeight);
    await tester.pump();
    await tester.enterText(find.byType(TextField), '2400000');
    pending.complete(_metadata());
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '2400000',
    );
  });

  testWidgets('a new account does not keep the previous height', (
    tester,
  ) async {
    final updates = ValueNotifier(
      VaultBirthdayArgs(draft: _draft(), initialBirthdayHeight: 2400123),
    );
    addTearDown(updates.dispose);
    await _mount(
      tester,
      metadata: Future.value(_metadata()),
      argsUpdates: updates,
    );
    await tester.pumpAndSettle();
    expect(find.text('2400123'), findsOneWidget);
    updates.value = VaultBirthdayArgs(draft: _draft());
    await tester.pumpAndSettle();
    await _expectEmptyEntry(tester);
    expect(tester.takeException(), isNull);
  });

  for (final height in [2400000, 2600000]) {
    testWidgets('confirms the entered height: $height', (tester) async {
      CustomiseAccountArgs? confirmed;
      await _mount(
        tester,
        metadata: Future.value(_metadata()),
        onConfirmed: (value) => confirmed = value,
      );
      await tester.pumpAndSettle();
      await tester.tap(_modeHeight);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '$height');
      await tester.pump();
      await tester.ensureVisible(_continue);
      await tester.tap(_continue);
      await tester.pumpAndSettle();
      expect(confirmed!.setupArgs.importBirthdayHeight, height);
      final back = confirmed!.setupArgs.backRouteExtra as VaultBirthdayArgs;
      expect(back.initialBirthdayHeight, height);
      expect(tester.takeException(), isNull);
    });
  }
}

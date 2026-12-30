@Tags(['mobile'])
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:zcash_wallet/src/features/swap/domain/near_intents_service_status.dart';
import 'package:zcash_wallet/src/features/swap/providers/near_intents_service_status_provider.dart';
import 'support/service_status_fixture.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/layout/mobile/mobile_top_nav.dart';
import 'package:zcash_wallet/src/core/navigation/mobile_routes.dart';
import 'package:zcash_wallet/src/core/profile_pictures.dart';
import 'package:zcash_wallet/src/core/privacy/privacy_mask.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/features/address_book/models/address_book_contact.dart';
import 'package:zcash_wallet/src/features/address_book/providers/address_book_provider.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_address_wait_provider.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_composer_preferences_store.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_state_provider.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_zec_staging_address_service.dart';
import 'package:zcash_wallet/src/features/swap/screens/mobile/mobile_swap_screen.dart';
import 'package:zcash_wallet/src/features/swap/widgets/mobile/mobile_swap_review_content.dart';
import 'package:zcash_wallet/src/features/swap/widgets/mobile/mobile_swap_slippage_stepper_modal.dart';
import 'package:zcash_wallet/src/features/swap/widgets/mobile/mobile_swap_address_edit_modal.dart';
import 'package:zcash_wallet/src/features/swap/widgets/swap_confidential_ui.dart';
import 'package:zcash_wallet/src/features/address_scan/widgets/mobile_address_scan_card.dart';
import 'package:zcash_wallet/src/services/qr_scanner.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/receive_address_provider.dart';
import 'package:zcash_wallet/src/providers/enhance_pir_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/providers/wallet_pir_server_provider.dart';
import 'package:zcash_wallet/src/rust/api/one_time_ivk.dart'
    show SwapAccountReadiness;

import '../../fakes/fake_sync_notifier.dart';

import '../../support/full_text_expectations.dart';
import '../../support/leading_decimal_input.dart';
import '../../support/test_l10n.dart';
import '../../support/widget_test_viewport.dart';
import 'support/static_near_intents_swap_provider.dart';
import 'support/test_swap_rates.dart';

const _accountState = AccountState(
  accounts: [
    AccountInfo(
      uuid: 'account-1',
      name: 'Account1',
      order: 0,
      profilePictureId: kDefaultProfilePictureId,
    ),
  ],
  activeAccountUuid: 'account-1',
  activeAddress: 'u1swapmodaladdress',
);

AppBootstrapState _bootstrap({bool privacyMode = false, bool vault = false}) =>
    AppBootstrapState(
      initialLocation: '/home',
      nearSwapPrivacyEnabled: vault,
      initialAccountState: vault
          ? _accountState.copyWith(
              accounts: const [
                AccountInfo(
                  uuid: 'account-1',
                  name: 'Vault',
                  order: 0,
                  isHardware: true,
                  hardwareSignerKind: HardwareSignerKind.vault,
                  zip32AccountIndex: 0,
                ),
              ],
            )
          : _accountState,
      initialSyncSnapshot: AppSyncSnapshot.empty,
      network: 'main',
      rpcEndpointConfig: defaultRpcEndpointConfig('main'),
      themeMode: ThemeMode.dark,
      privacyModeEnabled: privacyMode,
      isPasswordConfigured: true,
      isUnlocked: true,
      passwordRotationRecoveryFailed: false,
    );

Widget _app({
  NearIntentsServiceStatus? serviceStatus,
  _MobileDelayedQuoteSwapProvider? swapProvider,
  SwapState? seededState,
  SwapComposerPreferencesStore? composerPreferencesStore,
  List<AddressBookContact> addressBookContacts = const [],
  bool vault = false,
  bool oneTimeZecAddress = false,
  int chainTipHeight = 0,
  int scannedHeight = 0,
  BigInt? ironwoodBalance,
  bool privacyMode = false,
  bool restoring = false,
}) => ProviderScope(
  overrides: [
    appBootstrapProvider.overrideWithValue(
      _bootstrap(privacyMode: privacyMode, vault: vault),
    ),
    nearIntentsServiceStatusProvider.overrideWith(
      () => FixtureServiceStatusNotifier(serviceStatus),
    ),
    addressBookRepositoryProvider.overrideWithValue(
      _FakeAddressBookRepository(addressBookContacts),
    ),
    swapIntentProvider.overrideWithValue(
      swapProvider ?? const StaticNearIntentsSwapProvider(),
    ),
    if (seededState != null)
      swapStateProvider.overrideWith(() => _SeededSwapNotifier(seededState)),
    if (composerPreferencesStore != null)
      swapComposerPreferencesStoreProvider.overrideWithValue(
        composerPreferencesStore,
      ),
    syncProvider.overrideWith(
      () => FakeSyncNotifier(
        SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          orchardBalance: BigInt.from(100000000),
          spendableBalance: BigInt.from(100000000),
          chainTipHeight: chainTipHeight,
          scannedHeight: scannedHeight,
          ironwoodBalance:
              ironwoodBalance ??
              (oneTimeZecAddress ? BigInt.from(100000000) : null),
        ),
      ),
    ),
    if (vault) receiveAddressServiceProvider.overrideWith(_OrdinaryAddress.new),
    if (oneTimeZecAddress)
      swapUsesOneTimeAddressProvider.overrideWithValue(true),
    if (restoring)
      swapAccountReadinessReaderProvider.overrideWithValue(
        (_) async => const SwapAccountReadiness(
          seedWalk: true,
          lookups: false,
          awaitingAdmission: false,
        ),
      ),
    walletPirServerProvider.overrideWith(_NoWalletPirServers.new),
  ],
  child: MaterialApp.router(
    localizationsDelegates: appLocalizationsDelegates,
    routerConfig: GoRouter(
      initialLocation: '/home',
      routes: buildMobileRoutes(entryRoutes: const []),
    ),
    builder: (_, child) => AppTheme(data: AppThemeData.dark, child: child!),
  ),
);

class _OrdinaryAddress extends ReceiveAddressService {
  _OrdinaryAddress(super.ref);

  @override
  Future<String> reserveOrchardAddress({required String accountUuid}) async =>
      'u1ordinary';
}

void main() {
  testWidgets('the direction arrows turn half a turn on each flip', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Swap').last);
    await tester.pumpAndSettle();
    Finder button() => find.byWidgetPredicate(
      (widget) =>
          widget is GestureDetector &&
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith('swap_direction_'),
    );
    double turns() => tester
        .widget<RotationTransition>(
          find.descendant(
            of: button(),
            matching: find.byType(RotationTransition),
          ),
        )
        .turns
        .value;

    expect(turns(), 0);
    await tester.tap(button());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    // Mid-turn, not snapped to the end by the flip's remount.
    expect(turns(), inExclusiveRange(0, 0.5));
    await tester.pumpAndSettle();
    expect(turns(), 0.5);
    await tester.tap(button());
    await tester.pumpAndSettle();
    // The same way round again.
    expect(turns(), 1);
  });

  testWidgets('service notice can be dismissed before using mobile Swap', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_app(serviceStatus: serviceStatusFixture()));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Swap').last);
    await tester.pumpAndSettle();
    expect(find.text('Swaps may not work right now.'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('near_intents_service_notice_ok')),
    );
    await tester.pumpAndSettle();
    final button = find.byKey(const ValueKey('mobile_swap_review_button'));
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    expect(button.hitTestable(), findsOneWidget);
    expect(tester.widget<AppButton>(button).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('slippage buttons stay above the keyboard on a compact route', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Swap').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_settings_button')));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 216);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('mobile_swap_slippage_value')),
      '1.25',
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    for (final key in [
      'swap_slippage_update_button',
      'swap_slippage_cancel_button',
    ]) {
      final button = find.byKey(ValueKey(key));
      expect(tester.getRect(button).bottom, lessThanOrEqualTo(352));
      expect(button.hitTestable(), findsOneWidget);
    }
    await tester.tap(find.byKey(const ValueKey('swap_slippage_update_button')));
    await tester.pumpAndSettle();
    expect(find.byType(MobileSwapSlippageStepperModal), findsNothing);
    await tester.tap(find.byKey(const ValueKey('swap_settings_button')));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(find.byType(MobileSwapSlippageStepperModal), findsNothing);
  });

  testWidgets('amount input displays a leading zero and keeps the cursor', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Swap').last);
    await tester.pumpAndSettle();
    for (var mode = 0; mode < 2; mode++) {
      if (mode == 1) {
        await tester.tap(
          find.byKey(const ValueKey('swap_fiat_value_mode_icon')),
        );
        await tester.pumpAndSettle();
      }
      for (final key in ['swap_amount_field', 'swap_receive_amount_field']) {
        await expectLeadingDecimalInput(tester, find.byKey(ValueKey(key)));
      }
    }
  });

  testWidgets('review actions use the mobile button height', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: Scaffold(
          body: AppTheme(
            data: AppThemeData.dark,
            child: Center(
              child: SizedBox(
                width: 329,
                child: MobileSwapReviewActions(
                  expired: false,
                  starting: false,
                  sendsZec: false,
                  onCancelReview: () {},
                  onReviewAgain: () {},
                  onStartIntent: () {},
                ),
              ),
            ),
          ),
        ),
      ),
    );

    expect(
      tester.getSize(find.byKey(const ValueKey('swap_start_button'))).height,
      50,
    );
    expect(
      tester
          .getSize(find.byKey(const ValueKey('swap_review_cancel_button')))
          .height,
      50,
    );
  });

  testWidgets('slippage stepper buttons use the mobile button height', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: Scaffold(
          body: AppTheme(
            data: AppThemeData.dark,
            child: MobileSwapSlippageStepperModal(
              slippageBps: 100,
              confidential: false,
              onSubmitted: (_, _) {},
              onCancel: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(
      tester.getSize(find.byKey(const ValueKey('mobile_swap_slippage_minus'))),
      const Size(60, 50),
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('mobile_swap_slippage_plus'))),
      const Size(60, 50),
    );
    expect(find.bySemanticsLabel('Decrease slippage'), findsOneWidget);
    expect(find.bySemanticsLabel('Increase slippage'), findsOneWidget);
  });

  testWidgets('stepper stays put below 2 percent', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: Scaffold(
          body: AppTheme(
            data: AppThemeData.dark,
            child: MobileSwapSlippageStepperModal(
              slippageBps: 200,
              confidential: false,
              onSubmitted: (_, _) {},
              onCancel: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final field = find.byKey(const ValueKey('mobile_swap_slippage_value'));
    final minus = find.byKey(const ValueKey('mobile_swap_slippage_minus'));
    final plus = find.byKey(const ValueKey('mobile_swap_slippage_plus'));
    final fieldRect = tester.getRect(field);
    final minusRect = tester.getRect(minus);
    final plusRect = tester.getRect(plus);

    await tester.tap(minus);
    await tester.pump();

    // The value field widens for 1.9; its vertical bounds stay fixed.
    expect(tester.getRect(field).top, fieldRect.top);
    expect(tester.getRect(field).bottom, fieldRect.bottom);
    expect(tester.getRect(minus), minusRect);
    expect(tester.getRect(plus), plusRect);
    semantics.dispose();
  });

  testWidgets(
    'slippage input normalizes leading decimals and keeps range checks',
    (tester) async {
      var submittedBps = 0;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: Scaffold(
            body: AppTheme(
              data: AppThemeData.dark,
              child: MobileSwapSlippageStepperModal(
                slippageBps: 100,
                confidential: false,
                onSubmitted: (value, _) => submittedBps = value,
                onCancel: () {},
              ),
            ),
          ),
        ),
      );
      final field = find.byKey(const ValueKey('mobile_swap_slippage_value'));
      await expectLeadingDecimalInput(
        tester,
        field,
        onIncompleteAmount: () {
          expect(
            tester
                .widget<AppButton>(
                  find.byKey(const ValueKey('swap_slippage_update_button')),
                )
                .onPressed,
            isNull,
          );
        },
      );
      final controller = tester.widget<TextField>(field).controller!;
      for (final invalid in ['a.7', '.7%', '1 2', '1..2']) {
        await tester.enterText(field, invalid);
        await tester.pump();
        expect(controller.text, '0.5');
      }
      await tester.enterText(field, '0.555');
      await tester.pump();
      expect(controller.text, '0.5');
      await tester.enterText(field, '5.01');
      await tester.pump();
      expect(
        tester
            .widget<AppButton>(
              find.byKey(const ValueKey('swap_slippage_update_button')),
            )
            .onPressed,
        isNull,
      );
      await tester.enterText(field, ',5');
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('swap_slippage_update_button')),
      );
      await tester.pump();
      expect(submittedBps, 50);
      await tester.tap(find.byKey(const ValueKey('mobile_swap_slippage_plus')));
      await tester.pump();
      expect(controller.text, '0.6');
    },
  );

  testWidgets('slippage stepper changes by 0.1 percent per tap', (
    tester,
  ) async {
    var submittedBps = 0;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: Scaffold(
          body: AppTheme(
            data: AppThemeData.dark,
            child: MobileSwapSlippageStepperModal(
              slippageBps: 100,
              confidential: false,
              onSubmitted: (value, _) => submittedBps = value,
              onCancel: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    TextField field() =>
        tester.widget(find.byKey(const ValueKey('mobile_swap_slippage_value')));

    expect(field().controller!.text, '1');

    await tester.tap(find.byKey(const ValueKey('mobile_swap_slippage_plus')));
    await tester.pump();
    expect(field().controller!.text, '1.1');

    await tester.tap(find.byKey(const ValueKey('mobile_swap_slippage_minus')));
    await tester.pump();
    expect(field().controller!.text, '1');

    await tester.tap(find.byKey(const ValueKey('swap_slippage_update_button')));
    await tester.pump();
    expect(submittedBps, 0);

    await tester.tap(find.byKey(const ValueKey('mobile_swap_slippage_minus')));
    await tester.pump();
    expect(field().controller!.text, '0.9');

    await tester.tap(find.byKey(const ValueKey('swap_slippage_update_button')));
    await tester.pump();
    expect(submittedBps, 90);
  });

  testWidgets(
    'settings sheet sets confidential and marks the settings button',
    (tester) async {
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Swap').last);
      await tester.pumpAndSettle();
      final settings = find.byKey(const ValueKey('swap_settings_button'));
      // The muted mark shows the setting exists; it turns crimson when on.
      expect(
        find.descendant(
          of: settings,
          matching: find.byType(SwapConfidentialIcon),
        ),
        findsOneWidget,
      );
      final mark = find.descendant(
        of: settings,
        matching: find.byWidgetPredicate(
          (widget) => widget is SwapConfidentialIcon && widget.on,
        ),
      );
      expect(mark, findsNothing);

      await tester.tap(settings);
      await tester.pumpAndSettle();
      expect(find.text('Swap settings'), findsOneWidget);
      // Opening the sheet to flip confidential must not raise the keypad.
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('mobile_swap_slippage_value')),
            )
            .focusNode!
            .hasFocus,
        isFalse,
      );
      AppButton update() => tester.widget<AppButton>(
        find.byKey(const ValueKey('swap_slippage_update_button')),
      );
      expect(update().onPressed, isNull);
      final feedback = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'HapticFeedback.vibrate') {
            feedback.add(call.arguments);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      // The whole row flips it, its text included, with a selection tick.
      await tester.tap(
        find.textContaining('Hides the link between your deposit and payout'),
      );
      await tester.pumpAndSettle();
      expect(update().onPressed, isNotNull);
      expect(feedback, ['HapticFeedbackType.selectionClick']);
      await tester.tap(find.byKey(const ValueKey('swap_confidential_switch')));
      await tester.pumpAndSettle();
      expect(update().onPressed, isNull);
      await tester.tap(find.byKey(const ValueKey('swap_confidential_switch')));
      await tester.pumpAndSettle();
      // The flip enables Update and waits for it.
      expect(mark, findsNothing);
      expect(update().onPressed, isNotNull);
      await tester.tap(
        find.byKey(const ValueKey('swap_slippage_update_button')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(MobileSwapSlippageStepperModal), findsNothing);
      expect(mark, findsOneWidget);

      // Turning it off ticks once, as the row flips; Update adds none.
      feedback.clear();
      await tester.tap(settings);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('swap_confidential_switch')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('swap_slippage_update_button')),
      );
      await tester.pumpAndSettle();
      expect(mark, findsNothing);
      expect(feedback, ['HapticFeedbackType.selectionClick']);
    },
  );

  testWidgets('a failed price load turns the main button into Retry', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        seededState: const SwapState(
          direction: SwapDirection.zecToExternal,
          amountText: '0.5',
          receiveAmountText: '',
          destinationText: '0x52908400098527886e0f7030069857d2e4169ee7',
          externalAsset: SwapAsset.usdt,
          reviewVisible: false,
          intents: [],
          pricingLoadFailed: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Swap').last);
    await tester.pumpAndSettle();

    expect(find.text('--'), findsOneWidget);
    expect(find.text(r'$--'), findsNWidgets(2));
    expect(find.textContaining('Prices could not be loaded'), findsOneWidget);
    final button = find.byKey(const ValueKey('mobile_swap_review_button'));
    expect(
      find.descendant(of: button, matching: find.text('Retry')),
      findsOneWidget,
    );
    expect(tester.widget<AppButton>(button).onPressed, isNotNull);
  });

  testWidgets('a missing standard quote offers the confidential route', (
    tester,
  ) async {
    // Seeded rather than quoted: this harness has no address services, and
    // the failure classification has its own provider tests.
    await tester.pumpWidget(
      _app(
        seededState: SwapState(
          direction: SwapDirection.zecToExternal,
          amountText: '0.5',
          receiveAmountText: '',
          destinationText: '0x52908400098527886e0f7030069857d2e4169ee7',
          externalAsset: SwapAsset.usdc,
          reviewVisible: false,
          intents: const [],
          quoteError: const SwapNotice(SwapNoticeKind.noQuoteForAmount),
          quoteNoLiquidity: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Swap').last);
    await tester.pumpAndSettle();

    final review = find.byKey(const ValueKey('mobile_swap_review_button'));
    expect(find.text('No quote for this amount'), findsOneWidget);
    expect(
      find.descendant(
        of: review,
        matching: find.text('Get confidential quote'),
      ),
      findsOneWidget,
    );
    await tester.tap(review);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MobileSwapScreen)),
    );
    expect(container.read(swapStateProvider).confidential, isTrue);
  });

  testWidgets('swap composer CTA fits on narrow Android-sized screens', (
    tester,
  ) async {
    await _setNarrowMobileViewport(tester);
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    await tester.tap(find.bySemanticsLabel('Swap').last);
    await tester.pumpAndSettle();

    expect(find.byType(MobileSwapScreen), findsOneWidget);
    expect(find.text('Add recipient address'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final screen = tester.getRect(find.byType(MaterialApp));
    final button = tester.getRect(
      find.byKey(const ValueKey('mobile_swap_review_button')),
    );
    expect(button.right, lessThanOrEqualTo(screen.right - AppSpacing.sm));
  });

  testWidgets('swap modal rides the root navigator and covers the whole '
      'screen, tab bar included', (tester) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    await tester.tap(find.bySemanticsLabel('Swap').last);
    await tester.pumpAndSettle();
    expect(find.byType(MobileSwapScreen), findsOneWidget);

    await tester.tap(find.text('Add recipient address'));
    await tester.pumpAndSettle();
    expect(find.byType(MobileSwapAddressEditModal), findsOneWidget);

    // The dialog barrier spans the full screen — including the status
    // bar strip at the very top and the floating tab bar at the bottom
    // (neither was covered by the old inline overlay).
    final screen = tester.getRect(find.byType(MaterialApp));
    final barrier = tester.getRect(find.byType(ModalBarrier).last);
    expect(barrier, screen);
    // Custom root dialogs share the same mobile width cap as ordinary sheets.
    expect(
      tester.getSize(find.byType(MobileSwapAddressEditModal)).width,
      lessThanOrEqualTo(440 - 2 * AppSpacing.sm),
    );

    // A tap in the top strip — which the old inline overlay left
    // uncovered — now hits the barrier and dismisses the modal.
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.byType(MobileSwapAddressEditModal), findsNothing);
    expect(find.byType(MobileSwapScreen), findsOneWidget);

    // The bottom strip, where the floating tab bar sits, is covered too.
    // The modal is the shared mobile sheet, so the gap under its card
    // belongs to the sheet, as on every other mobile sheet: a tap there
    // neither reaches the tab bar nor switches branches.
    await tester.tap(find.text('Add recipient address'));
    await tester.pumpAndSettle();
    expect(find.byType(MobileSwapAddressEditModal), findsOneWidget);
    await tester.tapAt(Offset(screen.center.dx, screen.bottom - 4));
    await tester.pumpAndSettle();
    expect(find.byType(MobileSwapScreen), findsOneWidget);
  });

  testWidgets('matched contact shows in the editor and names the chip', (
    tester,
  ) async {
    const contactAddress = '0x52908400098527886e0f7030069857d2e4169ee7';
    await tester.pumpWidget(
      _app(
        addressBookContacts: const [
          AddressBookContact(
            id: 'treasury',
            label: 'Treasury',
            network: AddressBookNetwork.ethereum,
            address: contactAddress,
            profilePictureId: 'default',
            createdAtMs: 0,
            updatedAtMs: 0,
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.bySemanticsLabel('Swap').last);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add recipient address'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_destination_field')),
      contactAddress,
    );
    await tester.pumpAndSettle();

    // Live match feedback in the editor's reserved message line.
    expect(
      find.byKey(const ValueKey('swap_destination_contact_match')),
      findsOneWidget,
    );
    expect(find.text('Treasury'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('swap_address_update_button')));
    await tester.pumpAndSettle();

    // The composer chip shows the contact name instead of the address.
    final chipText = tester.widget<Text>(
      find.descendant(
        of: find.byKey(const ValueKey('swap_destination_value')),
        matching: find.byType(Text),
      ),
    );
    expect(chipText.data, 'Treasury');
  });

  testWidgets('cancel inside the address editor closes the modal route', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    await tester.tap(find.bySemanticsLabel('Swap').last);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add recipient address'));
    await tester.pumpAndSettle();
    expect(find.byType(MobileSwapAddressEditModal), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(MobileSwapAddressEditModal), findsNothing);
    expect(find.byType(MobileSwapScreen), findsOneWidget);
  });

  testWidgets('swap tab has no back or close button while editing amounts', (
    tester,
  ) async {
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Swap').last);
    await tester.pumpAndSettle();

    expect(find.bySemanticsLabel('Back'), findsNothing);
    expect(find.bySemanticsLabel('Close'), findsNothing);
    final field = find.descendant(
      of: find.byKey(const ValueKey('swap_amount_field')),
      matching: find.byType(TextField),
    );
    await tester.enterText(field, '0.25');
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();

    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    expect(tester.widget<TextField>(field).controller!.text, '0.25');
    expect(find.bySemanticsLabel('Back'), findsNothing);
    expect(find.bySemanticsLabel('Close'), findsNothing);

    // The existing native keyboard action can still dismiss the input.
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isFalse);
    expect(tester.widget<TextField>(field).controller!.text, '0.25');
    expect(find.bySemanticsLabel('Back'), findsNothing);
    expect(find.bySemanticsLabel('Close'), findsNothing);
  });

  testWidgets('typing an amount keeps the labels shown and the field intact', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Swap').last);
    await tester.pumpAndSettle();

    // The "You pay" / "You receive" labels stay pinned — they are no longer
    // hidden on input — and the focused amount field keeps the SAME
    // EditableText element across the keystroke rebuild (the title/amount/
    // bottom rows are keyed). Recreating the EditableText is exactly what
    // tears down the live platform text-input connection and dismisses the
    // keyboard on device, so we assert the element survives.
    expect(find.text('You receive'), findsOneWidget);
    final field = find.byKey(const ValueKey('swap_receive_amount_field'));
    final editableFinder = find.descendant(
      of: field,
      matching: find.byType(EditableText),
    );
    await tester.tap(field);
    await tester.pump();
    final EditableTextState stateBefore = tester.state(editableFinder);

    await tester.enterText(field, '5');
    await tester.pump();

    // The label stays put...
    expect(find.text('You receive'), findsOneWidget);
    // ...and the EditableText is the same element, not a recreated one.
    final EditableTextState stateAfter = tester.state(editableFinder);
    expect(identical(stateBefore, stateAfter), isTrue);
    expect(stateAfter.widget.focusNode.hasFocus, isTrue);
  });

  testWidgets('fiat amount input rejects a third fractional digit', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Swap').last);
    await tester.pumpAndSettle();

    final field = find.byKey(const ValueKey('swap_receive_amount_field'));
    final textField = find.descendant(
      of: field,
      matching: find.byType(TextField),
    );
    await tester.tap(field);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('swap_fiat_value_mode_icon')));
    await tester.pumpAndSettle();

    await tester.enterText(field, '5.12');
    await tester.pump();
    expect(tester.widget<TextField>(textField).controller?.text, '5.12');

    await tester.enterText(field, '5.123');
    await tester.pump();
    expect(tester.widget<TextField>(textField).controller?.text, '5.12');
  });

  testWidgets('Vault payout skips the one-time history wait and label', (
    tester,
  ) async {
    await _setNarrowMobileViewport(tester);
    await tester.pumpWidget(
      _app(
        vault: true,
        restoring: true,
        composerPreferencesStore: _MobileComposerPreferencesStore(null),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Swap').last);
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MobileSwapScreen)),
    );
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.externalToZec);
    notifier.updateAmount('25');
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    await tester.pumpAndSettle();

    expect(container.read(nearSwapPrivacyProvider), isTrue);
    expect(container.read(swapAddressWaitProvider(false)), isNull);
    expect(
      find.byKey(const ValueKey('swap_one_time_address_payout')),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('mobile_swap_review_button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      container.read(swapStateProvider).reviewAddressPlan?.oneClickRecipient,
      'u1ordinary',
    );
    expect(find.byType(MobileSwapReviewContent), findsOneWidget);
    expect(find.text('One-time address'), findsNothing);
  });

  testWidgets('a one-time refund address waits for sync on the button', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(oneTimeZecAddress: true, chainTipHeight: 1000, scannedHeight: 900),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Swap').last);
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '0.5',
    );
    await tester.tap(find.text('Add recipient address'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('swap_destination_field')),
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.tap(find.byKey(const ValueKey('swap_address_update_button')));
    await tester.pumpAndSettle();

    final button = find.byKey(const ValueKey('mobile_swap_review_button'));
    expect(
      find.descendant(of: button, matching: find.text('Waiting for sync…')),
      findsOneWidget,
    );
    expect(tester.widget<AppButton>(button).onPressed, isNull);
    expect(
      find.byKey(const ValueKey('swap_one_time_address_refund')),
      findsOneWidget,
    );
  });

  testWidgets('an unfinished history check whose round waits for a server '
      'asks for one, and the button opens the server picker', (tester) async {
    await tester.pumpWidget(_app(oneTimeZecAddress: true, restoring: true));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Swap').last);
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MobileSwapScreen)),
    );
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.externalToZec);
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    container.read(swapRecoveryNeedsServerProvider.notifier).set(true);
    await tester.pumpAndSettle();

    final button = find.byKey(const ValueKey('mobile_swap_review_button'));
    expect(
      find.descendant(of: button, matching: find.text('Choose a server')),
      findsOneWidget,
    );
    await tester.tap(button);
    await tester.pumpAndSettle();
    final title = find.text('Private query server');
    expect(title, findsOneWidget);
    Navigator.of(tester.element(title)).pop();
    await tester.pumpAndSettle();

    // Choosing a server clears it, and the address is prepared as usual.
    container.read(swapRecoveryNeedsServerProvider.notifier).set(false);
    // The preparing slot's loader keeps animating, so this never settles.
    await tester.pump();
    expect(
      find.descendant(of: button, matching: find.text('Preparing address…')),
      findsOneWidget,
    );
    expect(tester.widget<AppButton>(button).onPressed, isNull);
  });

  for (final privacy in [false, true]) {
    testWidgets('a one-time refund address is funded from Ironwood only'
        '${privacy ? ', with the balance masked in privacy mode' : ''}', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          oneTimeZecAddress: true,
          ironwoodBalance: BigInt.from(10000000),
          privacyMode: privacy,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Swap').last);
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('swap_amount_field')),
        '0.5',
      );
      await tester.tap(find.text('Add recipient address'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('swap_destination_field')),
        '0x52908400098527886e0f7030069857d2e4169ee7',
      );
      await tester.tap(
        find.byKey(const ValueKey('swap_address_update_button')),
      );
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('mobile_swap_review_button')),
          matching: find.text('Not enough ZEC'),
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'Private swaps use Ironwood ZEC only. '
          'You have ${privacy ? fixedPrivacyMask() : '0.1'}\u00A0ZEC there.',
        ),
        findsOneWidget,
      );
    });
  }

  testWidgets('the Ironwood shortfall wraps in full with large text on a '
      'narrow screen', (tester) async {
    await ignoringFlexOverflows(() async {
      await setWidgetTestViewport(tester, const Size(320, 568));
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        _app(oneTimeZecAddress: true, ironwoodBalance: BigInt.from(10000000)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Swap').last);
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('swap_amount_field')),
        '0.5',
      );
      await tester.pumpAndSettle();

      await expectTextFullyShown(
        tester,
        'Private swaps use Ironwood ZEC only. You have 0.1\u00A0ZEC there.',
      );
    });
  });

  testWidgets(
    'review quote loading shows loader and disables slippage settings',
    (tester) async {
      final swapProvider = _MobileDelayedQuoteSwapProvider();
      await tester.pumpWidget(_app(swapProvider: swapProvider));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Swap').last);
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('swap_amount_field')),
        '0.5',
      );
      await tester.tap(find.text('Add recipient address'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('swap_destination_field')),
        '0x52908400098527886e0f7030069857d2e4169ee7',
      );
      await tester.tap(
        find.byKey(const ValueKey('swap_address_update_button')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('mobile_swap_review_button')));
      await tester.pump();

      expect(find.text('Getting quote'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('mobile_swap_review_button')),
          matching: find.byWidgetPredicate(
            (widget) => widget is AppIcon && widget.name == AppIcons.loader,
          ),
        ),
        findsOneWidget,
      );
      expect(
        tester
            .widget<AppButton>(
              find.byKey(const ValueKey('swap_settings_button')),
            )
            .onPressed,
        isNull,
      );

      await tester.tap(find.byKey(const ValueKey('swap_settings_button')));
      await tester.pump();
      expect(find.byType(MobileSwapSlippageStepperModal), findsNothing);

      swapProvider.completeQuote();
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    },
  );

  testWidgets('unsupported restored asset shows why review is unavailable', (
    tester,
  ) async {
    final baseUsdc = SwapAsset.live(
      assetId: 'removed-base-usdc',
      symbol: 'USDC',
      blockchain: 'base',
      decimals: 6,
    );
    await tester.pumpWidget(
      _app(
        swapProvider: _MobileDelayedQuoteSwapProvider(
          supportedAssets: const [],
        ),
        composerPreferencesStore: _MobileComposerPreferencesStore(
          SwapComposerPreferences(
            direction: SwapDirection.zecToExternal,
            externalAsset: baseUsdc,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Swap').last);
    await tester.pumpAndSettle();

    expect(
      find.text('USDC on Base is not currently supported.'),
      findsOneWidget,
    );
  });

  testWidgets('address editor remember toggle has no nickname or avatar form', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Swap').last);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add recipient address'));
    await tester.pumpAndSettle();
    expect(find.byType(MobileSwapAddressEditModal), findsOneWidget);

    // Toggling "Remember this address" must save hands-free (auto-named +
    // random avatar, like the desktop editor) — it must NOT reveal a nickname
    // field or an avatar picker.
    final remember = find.byKey(const ValueKey('swap_address_remember_toggle'));
    expect(remember, findsOneWidget);
    await tester.tap(remember);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('swap_address_nickname_field')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_address_avatar_button')),
      findsNothing,
    );
  });

  testWidgets('QR scan returns to address editor before committing address', (
    tester,
  ) async {
    const scannedAddress = '0x52908400098527886e0f7030069857d2e4169ee7';

    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Swap').last);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add recipient address'));
    await tester.pumpAndSettle();
    expect(find.byType(MobileSwapAddressEditModal), findsOneWidget);
    final semantics = tester.ensureSemantics();
    expect(
      tester.getSemantics(
        find.byKey(const ValueKey('swap_address_scan_button')),
      ),
      isSemantics(label: 'Scan QR code', isButton: true),
    );
    expect(
      tester.getSemantics(
        find.byKey(const ValueKey('swap_address_contacts_button')),
      ),
      isSemantics(label: 'Open contacts', isButton: true),
    );
    semantics.dispose();

    await tester.tap(find.byKey(const ValueKey('swap_address_scan_button')));
    await tester.pumpAndSettle();
    expect(find.byType(MobileAddressScanCard), findsOneWidget);

    final scanner = tester.widget<MobileAddressScanCard>(
      find.byType(MobileAddressScanCard),
    );
    // The caption names the destination chain, not the Zcash default.
    expect(scanner.caption, isNotNull);
    expect(scanner.caption, isNot(testL10n.addressScanZcashPrompt));
    expect(
      (await scanner.resolve('https://example.com/pay')).error,
      testL10n.commonQrNoAddress,
    );
    expect(
      (await scanner.resolve(
        'zcash:t1HsdDMzmJfq4vc7T17XYjEkLMLvbgM1fCi',
      )).error,
      testL10n.addressScanWrongNetworkNamed('Zcash'),
    );
    scanner.onScanned(scannedAddress);
    await tester.pumpAndSettle();

    expect(find.byType(MobileSwapAddressEditModal), findsOneWidget);
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey('swap_destination_field')),
          )
          .controller
          ?.text,
      scannedAddress,
    );
    expect(
      find.byKey(const ValueKey('swap_address_remember_toggle')),
      findsOneWidget,
    );

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(find.byType(MobileSwapAddressEditModal), findsNothing);
    expect(find.text('Add recipient address'), findsOneWidget);

    await tester.tap(find.text('Add recipient address'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_address_scan_button')));
    await tester.pumpAndSettle();
    // Through the camera this time, so the card's own checks run inside the
    // swap modal route.
    tester
        .widget<PlainQrScannerView>(
          find.byType(PlainQrScannerView, skipOffstage: false),
        )
        .onComplete('ethereum:$scannedAddress?value=1');
    await tester.pumpAndSettle();
    expect(find.byType(MobileAddressScanCard), findsNothing);
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey('swap_destination_field')),
          )
          .controller
          ?.text,
      scannedAddress,
    );

    await tester.tap(find.byKey(const ValueKey('swap_address_update_button')));
    await tester.pumpAndSettle();

    expect(find.byType(MobileSwapAddressEditModal), findsNothing);
    expect(find.text('Add recipient address'), findsNothing);
  });

  // Other mobile flows still use the shared close affordance.
  testWidgets('MobileTopNav.back renders a close affordance for a cross '
      'backIcon', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        builder: (_, child) => AppTheme(data: AppThemeData.dark, child: child!),
        home: Builder(
          builder: (context) => MobileTopNav.back(
            title: 'Swap',
            backIcon: AppIcons.cross,
            onBack: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.bySemanticsLabel('Close'), findsOneWidget);
    expect(find.bySemanticsLabel('Back'), findsNothing);
  });
}

Future<void> _setNarrowMobileViewport(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(432, 960);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

class _MobileDelayedQuoteSwapProvider implements SwapProvider {
  _MobileDelayedQuoteSwapProvider({this.supportedAssets = swapExternalAssets});

  final _quoteGate = Completer<void>();
  final List<SwapAsset> supportedAssets;

  void completeQuote() {
    if (!_quoteGate.isCompleted) _quoteGate.complete();
  }

  @override
  String get providerLabel => 'NEAR Intents';

  @override
  Future<List<SwapAsset>> listSupportedExternalAssets() async =>
      supportedAssets;

  @override
  Future<SwapQuote> quote(SwapQuoteRequest request) async {
    await _quoteGate.future;
    return SwapQuote.estimate(
      direction: request.direction,
      externalAsset: request.externalAsset,
      externalPerZec: testSwapRate(request.externalAsset),
      mode: request.mode,
      amount: request.amount,
      providerLabel: providerLabel,
      slippageBps: request.slippageBps ?? 50,
    );
  }

  @override
  Future<SwapIntentSnapshot> startSwap(SwapQuote quote) async {
    return SwapIntentSnapshot.fromQuote(quote);
  }

  @override
  Future<SwapIntentSnapshot> getStatus(
    String intentId, {
    String? depositMemo,
  }) async {
    final quote = SwapQuote.estimate(
      direction: SwapDirection.zecToExternal,
      externalAsset: SwapAsset.usdc,
      externalPerZec: testSwapRate(SwapAsset.usdc),
      sellAmount: 1,
      providerLabel: providerLabel,
    );
    return SwapIntentSnapshot.fromQuote(quote, id: intentId);
  }

  @override
  Future<SwapIntentSnapshot> submitDepositTransaction({
    required String depositAddress,
    required String txHash,
    String? depositMemo,
    String? nearSenderAccount,
  }) async {
    final quote = SwapQuote.estimate(
      direction: SwapDirection.zecToExternal,
      externalAsset: SwapAsset.usdc,
      externalPerZec: testSwapRate(SwapAsset.usdc),
      sellAmount: 1,
      providerLabel: providerLabel,
    );
    return SwapIntentSnapshot.fromQuote(quote, id: depositAddress);
  }
}

class _MobileComposerPreferencesStore implements SwapComposerPreferencesStore {
  _MobileComposerPreferencesStore(this.preferences);

  SwapComposerPreferences? preferences;

  @override
  Future<SwapComposerPreferences?> loadPreferences({
    required String accountUuid,
  }) async => preferences;

  @override
  Future<void> savePreferences({
    required String accountUuid,
    required SwapComposerPreferences preferences,
  }) async {
    this.preferences = preferences;
  }
}

class _FakeAddressBookRepository implements AddressBookRepository {
  _FakeAddressBookRepository(List<AddressBookContact> contacts)
    : contacts = [...contacts];

  final List<AddressBookContact> contacts;

  @override
  Future<List<AddressBookContact>> loadContacts() async => [...contacts];

  @override
  Future<void> saveContacts(List<AddressBookContact> contacts) async {
    this.contacts
      ..clear()
      ..addAll(contacts);
  }
}

/// A private query server picker with no servers, which opens without
/// storage or native calls.
class _NoWalletPirServers extends WalletPirServerNotifier {
  @override
  Future<WalletPirServerState> build() async =>
      const WalletPirServerState(source: null);
}

class _SeededSwapNotifier extends SwapNotifier {
  _SeededSwapNotifier(this.initialState);

  final SwapState initialState;

  @override
  SwapState build() => initialState;
}

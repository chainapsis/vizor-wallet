import 'dart:ui' as ui;
import 'package:zcash_wallet/src/core/config/network_config.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import '../../fakes/fake_sync_notifier.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zcash_wallet/src/providers/privacy_mode_provider.dart';
import 'package:zcash_wallet/src/features/pay/widgets/pay_wizard_stepper.dart';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import '../../support/app_test_fonts.dart';
import '../../support/test_l10n.dart';
import 'vault_dialog_checks.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/src/core/layout/mobile/app_mobile_sheet.dart';
import 'package:zcash_wallet/src/core/layout/mobile/mobile_top_nav.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_surface_card.dart';
import 'package:zcash_wallet/figma_compare/figma_compare_app.dart';
import 'package:zcash_wallet/figma_compare/figma_compare_scenarios.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:zcash_wallet/src/core/theme/app_theme_host.dart';
import 'package:zcash_wallet/src/core/widgets/app_tappable.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/widgets/app_modal_card.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_radio_card.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/post_quantum_amount_view.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/post_quantum_vault_views.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/post_quantum_vault_background.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_vault_flow.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_vault_screens.dart';

class _PickerPrivacy extends PrivacyModeNotifier {
  @override
  bool build() => false;

  void hide() => state = true;
}

void postQuantumControlTests() {
  setUpAll(loadAppTestFonts);
  for (final about in [false, true]) {
    testWidgets(
      'vault education keeps its heading and actions (about=$about)',
      (tester) async {
        const mobile = kAppFormFactor == AppFormFactor.mobile;
        await tester.binding.setSurfaceSize(
          mobile ? const Size(393, 852) : const Size(1080, 720),
        );
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          FigmaCompareApp(
            scenario: figmaCompareScenarios.firstWhere(
              (s) => s.id == (about ? 'pq-about' : 'pq-intro'),
            ),
            themeMode: ThemeMode.light,
            captureBoundaryKey: GlobalKey(),
          ),
        );
        await tester.pump(const Duration(milliseconds: 400));
        final artwork = find.byKey(const ValueKey('home_nu8_background'));
        expect(tester.getTopLeft(artwork), Offset.zero);
        final title = about ? 'Post-quantum vault' : 'Zcash Bonsai Update';
        if (mobile) {
          expect(
            tester.widget<MobileTopNav>(find.byType(MobileTopNav)).title,
            title,
          );
        }
        expect(find.text('How it works?'), findsOneWidget);
        final protection = find.text('Protected against quantum computers');
        expect(protection, findsOneWidget);
        expect(tester.getSize(protection).height, lessThan(24));
        final card = find.ancestor(
          of: protection,
          matching: find.byType(MobileSurfaceCard),
        );
        expect(card, about ? findsNothing : findsOneWidget);
        if (!about) {
          final cta = find.widgetWithText(AppButton, 'Get Started');
          expect(tester.getSize(cta).width, mobile ? 361 : 160);
          if (mobile) {
            tester.view.padding = FakeViewPadding(
              bottom: 34 * tester.view.devicePixelRatio,
            );
            addTearDown(tester.view.resetPadding);
            await tester.pump();
            expect(tester.getTopLeft(cta).dy, 692);
          }
          expect(
            tester.widget<AppButton>(cta).trailing,
            mobile ? isA<AppIcon>() : isNull,
          );
          await tester.binding.setSurfaceSize(
            mobile ? const Size(320, 568) : const Size(900, 520),
          );
          await tester.pumpAndSettle();
          // Capture scenarios suppress pointer events. Check the docked
          // buttons against the actual viewport after shrinking the window.
          final viewport = tester.getRect(find.byType(FigmaCompareApp));
          for (final button in [
            cta,
            find.widgetWithText(AppButton, 'How it works?'),
          ]) {
            final bounds = tester.getRect(button);
            expect(viewport.intersect(bounds), bounds);
            expect(tester.widget<AppButton>(button).onPressed, isNotNull);
          }
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
  for (final hasFunds in [false, true]) {
    for (final theme in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets('vault pair surfaces and taps ($hasFunds, $theme)', (
        tester,
      ) async {
        final previousShadows = debugDisableShadows;
        debugDisableShadows = false;
        try {
          await tester.binding.setSurfaceSize(const Size(800, 720));
          addTearDown(() => tester.binding.setSurfaceSize(null));
          final boundaryKey = GlobalKey();
          var deposits = 0, withdrawals = 0, receives = 0;
          await tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: appSupportedLocales(),
              builder: (context, child) =>
                  AppThemeHost(themeMode: theme, child: child!),
              home: RepaintBoundary(
                key: boundaryKey,
                child: PostQuantumVaultContent(
                  amountText: hasFunds ? '1' : '0',
                  hasFunds: hasFunds,
                  showBackground: false,
                  onDeposit: () => deposits++,
                  onWithdraw: () => withdrawals++,
                  onReceive: () => receives++,
                ),
              ),
            ),
          );
          await tester.pump();
          final left = find.byKey(
            ValueKey('vault_action_pill_${AppIcons.plus}'),
          );
          final right = find.byKey(
            ValueKey(
              'vault_action_pill_${hasFunds ? AppIcons.minus : AppIcons.qr}',
            ),
          );
          final leftRect = tester.getRect(left);
          final rightRect = tester.getRect(right);
          expect(rightRect.top, leftRect.top);
          expect(rightRect.size, leftRect.size);
          final boundary =
              boundaryKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          await tester.runAsync(() async {
            final image = await boundary.toImage();
            final bytes = (await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!;
            // Mirror interior points away from the different plus/minus/QR glyphs.
            // A neighbor's wide purple shadow must not tint either button surface.
            for (final fraction in [.15, .85]) {
              final inset = (leftRect.width * fraction).round();
              final a = Offset(
                leftRect.left + inset,
                leftRect.top + leftRect.height * .75,
              );
              final b = Offset(
                rightRect.right - 1 - inset,
                rightRect.top + rightRect.height * .75,
              );
              for (var channel = 0; channel < 3; channel++) {
                int sample(Offset point) => bytes.getUint8(
                  (point.dy.round() * image.width + point.dx.round()) * 4 +
                      channel,
                );
                expect((sample(a) - sample(b)).abs(), lessThanOrEqualTo(2));
              }
            }
            image.dispose();
          });
          await tester.tap(left);
          await tester.tap(right);
          expect(deposits, 1);
          expect(withdrawals, hasFunds ? 1 : 0);
          expect(receives, hasFunds ? 0 : 1);
          expect(
            find.text('Withdraw'),
            hasFunds ? findsOneWidget : findsNothing,
          );
          expect(tester.takeException(), isNull);
        } finally {
          debugDisableShadows = previousShadows;
        }
      });
    }
  }

  testWidgets('deposit warnings keep the icon column and acknowledgement gap', (
    tester,
  ) async {
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    await tester.binding.setSurfaceSize(
      mobile ? const Size(393, 852) : const Size(1080, 720),
    );
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      FigmaCompareApp(
        scenario: figmaCompareScenarios.firstWhere(
          (s) => s.id == 'pq-before-move',
        ),
        themeMode: ThemeMode.light,
        captureBoundaryKey: GlobalKey(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    final card = find.byType(MobileSurfaceCard);
    final warning = find.descendant(
      of: card,
      matching: find.byWidgetPredicate(
        (widget) => widget is AppIcon && widget.name == AppIcons.warningCircle,
      ),
    );
    expect(tester.getSize(warning), const Size.square(16));
    final cardRect = tester.getRect(card);
    expect(tester.getCenter(warning).dx - cardRect.left, 26);
    final acknowledgement = find.ancestor(
      of: find.textContaining('I understand that my funds'),
      matching: find.byType(AppTappable),
    );
    expect(
      tester.getTopLeft(acknowledgement).dy - cardRect.bottom,
      mobile ? 28 : 24,
    );
  });

  testWidgets(
    'Vault balance details cover the full amount only while confirming',
    (tester) async {
      final message = testL10n.quantumVaultBalanceTooltip('0.7 ZEC', '0.3 ZEC');
      expect(message, 'Available: 0.7 ZEC · Confirming: 0.3 ZEC');
      Future<void> render(String? tooltip) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: appSupportedLocales(),
            builder: (context, child) =>
                AppThemeHost(themeMode: ThemeMode.dark, child: child!),
            home: PostQuantumVaultContent(
              amountText: '1',
              balanceTooltip: tooltip,
              hasFunds: true,
              showBackground: false,
            ),
          ),
        );
        await tester.pump();
      }

      await render(message);
      final hourglass = find.byWidgetPredicate(
        (w) => w is AppIcon && w.name == AppIcons.time,
      );
      final tooltip = find.byTooltip(message);
      expect(hourglass, findsOneWidget);
      final bounds = tester.getRect(tooltip);
      expect(bounds.height, greaterThanOrEqualTo(44));
      expect(bounds.contains(tester.getCenter(hourglass)), isTrue);
      final amount = bounds.centerLeft + const Offset(3, 0);
      if (kAppFormFactor == AppFormFactor.mobile) {
        final details = find.semantics.byLabel('Show details');
        expect(
          details.evaluate().single,
          isSemantics(
            isButton: true,
            hasTapAction: true,
            value: '1 $kZcashDefaultCurrencyTicker',
            tooltip: message,
          ),
        );
        tester.semantics.tap(details);
        await tester.pumpAndSettle();
        expect(find.text(message), findsOneWidget);
        await render(null);
        await tester.pumpAndSettle();
        expect(details, findsNothing);
        expect(find.text(message), findsNothing);
        await render(message);
        await tester.tapAt(amount);
      } else {
        const device = 42;
        final mouse = TestGesture(
          dispatcher: tester.sendEventToBinding,
          device: device,
          kind: ui.PointerDeviceKind.mouse,
        );
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);
        await mouse.moveTo(amount);
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(device),
          SystemMouseCursors.click,
        );
      }
      await tester.pumpAndSettle();
      expect(find.text(message), findsOneWidget);
      await render(null);
      await tester.pumpAndSettle();
      expect(hourglass, findsNothing);
      expect(tooltip, findsNothing);
      expect(find.text(message), findsNothing);
    },
  );

  testWidgets('Withdraw is enabled for a funded vault', (tester) async {
    await tester.binding.setSurfaceSize(
      kAppFormFactor == AppFormFactor.mobile
          ? const Size(393, 852)
          : const Size(1080, 850),
    );
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      FigmaCompareApp(
        scenario: figmaCompareScenarios.firstWhere((s) => s.id == 'pq-vault'),
        themeMode: ThemeMode.light,
        captureBoundaryKey: GlobalKey(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    final withdraw = find.ancestor(
      of: find.text('Withdraw'),
      matching: find.byType(AppTappable),
    );
    expect(withdraw, findsOneWidget);
    expect(tester.widget<AppTappable>(withdraw).onTap, isNotNull);
    final send = find.ancestor(
      of: find.text('Send'),
      matching: find.byType(AppTappable),
    );
    expect(tester.widget<AppTappable>(send).onTap, isNotNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'vault keeps the Figma anchors and the canonical label on one line',
    (tester) async {
      final mobile = kAppFormFactor == AppFormFactor.mobile;
      await tester.binding.setSurfaceSize(
        mobile ? const Size(393, 852) : const Size(1080, 720),
      );
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        FigmaCompareApp(
          scenario: figmaCompareScenarios.firstWhere((s) => s.id == 'pq-vault'),
          themeMode: ThemeMode.light,
          captureBoundaryKey: GlobalKey(),
        ),
      );
      await tester.pump();
      final content = find.byType(PostQuantumVaultContent);
      Finder within(Finder f) => find.descendant(of: content, matching: f);
      final amount = within(
        find.byWidgetPredicate(
          (w) => w is Text && w.textSpan?.toPlainText() == '143.133312 ZEC',
        ),
      );
      expect(tester.getTopLeft(amount).dy, closeTo(mobile ? 365 : 322, 1));
      final caption = within(find.text('Withdraw'));
      expect(
        tester.getSize(caption).height,
        lessThanOrEqualTo(mobile ? 17.1 : 16.1),
      );
      final info = within(
        find.text(
          'Protected by Bonsai keys\n'
          'Assets in the post-quantum vault are not shielded, and are visible onchain',
        ),
      );
      final body = tester.getRect(content);
      expect(
        tester.getBottomLeft(info).dy,
        closeTo(body.bottom - (mobile ? 37 : 16), 1),
      );
      final help = tester.getRect(within(find.byType(AppButton)));
      expect(help.right, closeTo(mobile ? 373 : 1059, .1));
      expect(help.width, mobile ? 44 : 36);
      final background = tester.getRect(
        find.byType(PostQuantumVaultBackground),
      );
      expect(background.top, lessThan(body.top));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'desktop vault title badge centers icon and label across locales',
    (tester) async {
      if (kAppFormFactor == AppFormFactor.mobile) return;
      await tester.binding.setSurfaceSize(const Size(1080, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final scenario = figmaCompareScenarios.firstWhere(
        (s) => s.id == 'pq-vault',
      );
      for (final language in [AppLanguage.en, AppLanguage.ko, AppLanguage.zh]) {
        await tester.pumpWidget(
          FigmaCompareApp(
            scenario: scenario,
            themeMode: ThemeMode.dark,
            locale: language.locale,
            captureBoundaryKey: GlobalKey(),
          ),
        );
        await tester.pump();
        final l10n = lookupAppLocalizations(language.locale);
        final titleFinder = find.text(l10n.quantumSafeStorageTitle);
        expect(titleFinder, findsOneWidget);
        final rowFinder = find
            .ancestor(of: titleFinder, matching: find.byType(Row))
            .first;
        final badgeBox = find.ancestor(
          of: rowFinder,
          matching: find.byWidgetPredicate(
            (w) => w is SizedBox && w.width == 178 && w.height == 36,
          ),
        );
        expect(badgeBox, findsOneWidget);
        final badgeRect = tester.getRect(badgeBox);
        final contentRect = tester.getRect(rowFinder);
        expect(contentRect.center.dx, closeTo(badgeRect.center.dx, 0.5));
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('vault content fits narrow, short and enlarged text layouts', (
    tester,
  ) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final size in [
      const Size(320, 440),
      const Size(416, 600),
      const Size(800, 656),
    ]) {
      await tester.binding.setSurfaceSize(size);
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: appSupportedLocales(),
          builder: (context, child) =>
              AppThemeHost(themeMode: ThemeMode.dark, child: child!),
          home: PostQuantumVaultContent(
            amountText: '143.133312',
            hasFunds: true,
            phase: 0,
            onSend: () {},
            onDeposit: () {},
            onWithdraw: () {},
            onReceive: () {},
          ),
        ),
      );
      await tester.pump();
      final receive = find.ancestor(
        of: find.text('Receive'),
        matching: find.byType(AppTappable),
      );
      await tester.ensureVisible(receive);
      await tester.pump();
      expect(receive.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }
  });

  for (final deposit in [true, false]) {
    testWidgets(
      'Vault amount input keeps Pay editing behavior (deposit=$deposit)',
      (tester) async {
        const mobile = kAppFormFactor == AppFormFactor.mobile;
        await tester.binding.setSurfaceSize(
          mobile ? const Size(393, 852) : const Size(1080, 720),
        );
        addTearDown(() => tester.binding.setSurfaceSize(null));
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpWidget(
          FigmaCompareApp(
            scenario: figmaCompareScenarios.firstWhere(
              (s) => s.id == (deposit ? 'pq-deposit' : 'pq-withdraw'),
            ),
            themeMode: ThemeMode.light,
            captureBoundaryKey: GlobalKey(),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        final input = find.byType(TextField);
        final field = tester.widget<TextField>(input);
        final controller = field.controller!;
        expect(
          tester
              .widget<EditableText>(find.byType(EditableText))
              .focusNode
              .hasFocus,
          isTrue,
        );
        expect(field.cursorWidth, mobile ? 3 : 2);
        expect(field.textAlign, mobile ? TextAlign.center : TextAlign.start);
        expect(tester.getSize(input).width, mobile ? 56 : 30);
        expect(
          find.byType(PayWizardStepper),
          deposit && !mobile ? findsOneWidget : findsNothing,
        );
        // Compare the glyph bounds, since the field itself can stay put
        // while selection-dependent letter spacing shifts the last digit.
        const digit = TextSelection(baseOffset: 0, extentOffset: 1);
        final hint = tester.renderObject<RenderParagraph>(
          find.descendant(of: input, matching: find.text('0')),
        );
        final hintBox = hint.getBoxesForSelection(digit).single.toRect();
        final center = hint.localToGlobal(hintBox.center);
        await tester.enterText(input, '0');
        for (final offset in [1, 0]) {
          controller.selection = TextSelection.collapsed(offset: offset);
          await tester.pump();
          final editable = tester
              .state<EditableTextState>(find.byType(EditableText))
              .renderEditable;
          final box = editable.getBoxesForSelection(digit).single.toRect();
          expect(box.width, closeTo(hintBox.width, .01));
          expect(editable.localToGlobal(box.center).dx, closeTo(center.dx, .5));
        }
        await tester.enterText(input, ',5');
        await tester.pump();
        expect(controller.text, '0.5');
        expect(controller.selection.extentOffset, 3);
        await tester.enterText(input, '1.23456789');
        await tester.enterText(input, '1.234567890');
        await tester.pump();
        expect(controller.text, '1.23456789');
        expect(controller.selection.extentOffset, 10);
        final view = tester.widget<PostQuantumAmountView>(
          find.byType(PostQuantumAmountView),
        );
        expect(view.destinationAddress, isNotEmpty);
        expect(view.onContinue, isNotNull);
        if (mobile) {
          expect(
            tester
                .getSize(
                  find.ancestor(
                    of: find.text('Continue'),
                    matching: find.byType(AppButton),
                  ),
                )
                .width,
            361,
          );
          await tester.binding.setSurfaceSize(const Size(320, 640));
          tester.view.viewInsets = const FakeViewPadding(bottom: 600);
          addTearDown(tester.view.resetViewInsets);
        }
        tester.platformDispatcher.textScaleFactorTestValue = 1.5;
        await tester.enterText(input, '21000000.00000001');
        await tester.pump();
        expect(controller.text, '21000000.00000001');
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  test('Deposit maps each source to its own funding pool', () {
    String pool(QuantumVaultSource source) => QuantumVaultMoveDraft(
      accountUuid: 'account-1',
      source: source,
      address: 'vault',
      amountZatoshi: BigInt.one,
    ).fundingPool;

    expect(pool(QuantumVaultSource.shielded), 'ironwood');
    expect(pool(QuantumVaultSource.transparent), 'transparent');
  });

  testWidgets('Deposit balances refresh and preserve the selected source', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(
      (kAppFormFactor == AppFormFactor.mobile
          ? const Size(393, 852)
          : const Size(1080, 850)),
    );
    addTearDown(() => tester.binding.setSurfaceSize(null));
    QuantumVaultSource? result;
    final privacy = _PickerPrivacy();
    SyncState balances(
      int shielded,
      int transparent, {
      String account = 'active',
    }) => SyncState(
      accountUuid: account,
      hasBalanceData: true,
      displayIronwoodBalance: BigInt.from(shielded * 100000000),
      transparentBalance: BigInt.from(transparent * 100000000),
    );
    final sync = FakeSyncNotifier(balances(1, 2));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          privacyModeProvider.overrideWith(() => privacy),
          syncProvider.overrideWith(() => sync),
        ],
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: appSupportedLocales(),
          builder: (context, child) =>
              AppThemeHost(themeMode: ThemeMode.light, child: child!),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await choosePostQuantumSource(
                    context,
                    selected: QuantumVaultSource.transparent,
                    watchBalances: watchDepositBalances('active'),
                  );
                },
                child: const Text('Open picker'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open picker'));
    await tester.pumpAndSettle();
    expect(find.byType(MobileRadioCard), findsNWidgets(2));
    expect(find.textContaining('Entire balance'), findsNothing);
    expect(
      find.text('Shielded: 1.00 $kZcashDefaultCurrencyTicker'),
      findsOneWidget,
    );
    expect(
      find.text('Transparent: 2.00 $kZcashDefaultCurrencyTicker'),
      findsOneWidget,
    );
    expectVaultDialogText(
      tester,
      find.byType(
        kAppFormFactor == AppFormFactor.mobile
            ? MobileModalScaffold
            : AppModalCard,
      ),
    );
    await tester.tap(find.textContaining('Shielded:'));
    await tester.pumpAndSettle();
    sync.emit(balances(4, 5));
    await tester.pumpAndSettle();
    expect(
      find.text('Shielded: 4.00 $kZcashDefaultCurrencyTicker'),
      findsOneWidget,
    );
    expect(
      find.text('Transparent: 5.00 $kZcashDefaultCurrencyTicker'),
      findsOneWidget,
    );
    sync.emit(balances(6, 7, account: 'other'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('— $kZcashDefaultCurrencyTicker'),
      findsNWidgets(2),
    );
    privacy.hide();
    sync.emit(balances(8, 9));
    await tester.pump();
    for (final value in ['8.00', '9.00']) {
      expect(
        find.textContaining('$value $kZcashDefaultCurrencyTicker'),
        findsNothing,
      );
      expect(find.bySemanticsLabel(RegExp(RegExp.escape(value))), findsNothing);
    }
    expect(find.textContaining('••••••'), findsNWidgets(2));
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(result, QuantumVaultSource.shielded);
  });
}

void main() => postQuantumControlTests();

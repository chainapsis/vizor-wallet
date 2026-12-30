@Tags(['desktop'])
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_pane_modal_overlay.dart';
import 'package:zcash_wallet/src/features/accounts/widgets/account_edit_modal.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';
import 'package:zcash_wallet/src/features/swap/widgets/swap_asset_picker.dart';
import 'package:zcash_wallet/src/features/swap/widgets/swap_slippage_modal.dart';

import '../../support/app_test_fonts.dart';

const _modal = ValueKey('modal');
const _first = ValueKey('first');
const _last = ValueKey('last');
const _open = ValueKey('open');

FocusNode _buttonFocus(WidgetTester tester, Key key) => Focus.of(
  tester.element(
    find
        .descendant(of: find.byKey(key), matching: find.byType(MouseRegion))
        .first,
  ),
);

Widget _app(Widget child) => MaterialApp(
  localizationsDelegates: appLocalizationsDelegates,
  builder: (_, child) => AppTheme(data: AppThemeData.light, child: child!),
  home: Scaffold(
    body: GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () {
        final primary = FocusManager.instance.primaryFocus;
        if (primary != null && primary is! FocusScopeNode) primary.unfocus();
      },
      child: child,
    ),
  ),
);

Widget _card(String title, {Key first = _first, Key last = _last}) => SizedBox(
  width: 300,
  height: 220,
  child: ColoredBox(
    color: Colors.white,
    child: Column(
      children: [
        Text(title),
        AppButton(key: first, onPressed: () {}, child: const Text('First')),
        AppButton(key: last, onPressed: () {}, child: const Text('Last')),
      ],
    ),
  ),
);

Widget _form(String kind) => switch (kind) {
  'account' => AccountEditModal(
    accountUuid: 'test-account',
    accountName: 'Savings',
    initialName: 'Savings',
    profilePictureId: 'pfp-01',
    profilePictureChanged: false,
    onEditProfilePicture: () {},
    onNameChanged: (_) {},
    onCancel: () {},
    onUpdate: (_) async {},
  ),
  'asset' => SwapAssetPicker(
    assets: SwapAsset.values,
    selected: SwapAsset.usdc,
    receiving: true,
    onSelected: (_) {},
    onClose: () {},
  ),
  _ => SwapSlippageModal(
    slippageBps: 123,
    confidential: false,
    onSubmitted: (_, _) {},
    onCancel: () {},
  ),
};

void main() {
  setUpAll(loadAppTestFonts);
  for (final platform in [
    TargetPlatform.macOS,
    TargetPlatform.windows,
    TargetPlatform.linux,
  ]) {
    final variant = TargetPlatformVariant({platform});
    group('$platform', () {
      testWidgets(
        'opening takes keyboard focus and closing restores the opener',
        (tester) async {
          var show = false;
          var dismisses = 0;
          await tester.pumpWidget(
            _app(
              StatefulBuilder(
                builder: (_, setState) => Stack(
                  children: [
                    Align(
                      alignment: Alignment.topLeft,
                      child: AppButton(
                        key: _open,
                        onPressed: () => setState(() => show = true),
                        child: const Text('Open'),
                      ),
                    ),
                    if (show)
                      AppPaneModalOverlay(
                        key: _modal,
                        onDismiss: () => setState(() {
                          dismisses++;
                          show = false;
                        }),
                        child: _card('Title'),
                      ),
                  ],
                ),
              ),
            ),
          );
          final opener = _buttonFocus(tester, _open)..requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          await tester.pump();
          expect(opener.hasFocus, isFalse);
          expect(
            FocusManager.instance.primaryFocus!.context!
                .findAncestorWidgetOfExactType<AppPaneModalOverlay>(),
            isNotNull,
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pump();
          await tester.pump();
          expect(dismisses, 1);
          expect(find.byKey(_modal), findsNothing);
          expect(opener.hasPrimaryFocus, isTrue);
        },
        variant: variant,
      );

      testWidgets('Tab and Shift Tab stay inside the modal', (tester) async {
        var dismisses = 0;
        await tester.pumpWidget(
          _app(
            Stack(
              children: [
                Align(
                  alignment: Alignment.topLeft,
                  child: AppButton(
                    key: _open,
                    onPressed: () {},
                    child: const Text('Outside'),
                  ),
                ),
                AppPaneModalOverlay(
                  onDismiss: () => dismisses++,
                  child: _card('Title'),
                ),
              ],
            ),
          ),
        );
        await tester.pump();
        _buttonFocus(tester, _last).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(_buttonFocus(tester, _first).hasPrimaryFocus, isTrue);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();
        expect(_buttonFocus(tester, _last).hasPrimaryFocus, isTrue);
        expect(_buttonFocus(tester, _open).hasFocus, isFalse);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        expect(dismisses, 1);
      }, variant: variant);

      testWidgets(
        'stacked modals dismiss top first and restore the lower keyboard target',
        (tester) async {
          var top = false;
          var lowerDismisses = 0;
          var upperDismisses = 0;
          late StateSetter update;
          await tester.pumpWidget(
            _app(
              StatefulBuilder(
                builder: (_, setState) {
                  update = setState;
                  return Stack(
                    children: [
                      AppPaneModalOverlay(
                        key: const ValueKey('lower'),
                        onDismiss: () => lowerDismisses++,
                        child: _card('Lower'),
                      ),
                      if (top)
                        AppPaneModalOverlay(
                          key: const ValueKey('upper'),
                          onDismiss: () => setState(() {
                            upperDismisses++;
                            top = false;
                          }),
                          child: _card(
                            'Upper',
                            first: const ValueKey('upper-first'),
                            last: const ValueKey('upper-last'),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          );
          await tester.pump();
          final lowerButton = _buttonFocus(tester, _first)..requestFocus();
          await tester.pump();
          update(() => top = true);
          await tester.pump();
          await tester.pump();
          expect(lowerButton.hasFocus, isFalse);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pump();
          await tester.pump();
          expect(upperDismisses, 1);
          expect(lowerDismisses, 0);
          expect(lowerButton.hasPrimaryFocus, isTrue);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          expect(lowerDismisses, 1);
        },
        variant: variant,
      );

      testWidgets(
        'a covered modal waits for its route and acquires focus on return',
        (tester) async {
          var show = false;
          var dismisses = 0;
          late StateSetter update;
          late BuildContext routeContext;
          await tester.pumpWidget(
            _app(
              StatefulBuilder(
                builder: (context, setState) {
                  routeContext = context;
                  update = setState;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      AppButton(
                        key: _open,
                        onPressed: () {},
                        child: const Text('Background'),
                      ),
                      if (show)
                        AppPaneModalOverlay(
                          onDismiss: () => dismisses++,
                          child: _card('Covered modal'),
                        ),
                    ],
                  );
                },
              ),
            ),
          );
          final dialogFocus = FocusNode();
          final dialog = showDialog<void>(
            context: routeContext,
            builder: (_) => Dialog(
              child: AppButton(
                focusNode: dialogFocus,
                autofocus: true,
                onPressed: () {},
                child: const Text('Dialog action'),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(dialogFocus.hasPrimaryFocus, isTrue);
          update(() => show = true);
          await tester.pump();
          await tester.pump();
          expect(dialogFocus.hasPrimaryFocus, isTrue);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          await dialog;
          expect(dismisses, 0);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pump();
          expect(dismisses, 1);
          await tester.pumpWidget(const SizedBox());
          dialogFocus.dispose();
        },
        variant: variant,
      );

      testWidgets(
        'child autofocus survives entry and replacement keeps Escape',
        (tester) async {
          final input = FocusNode();
          var form = true;
          var dismisses = 0;
          late StateSetter update;
          await tester.pumpWidget(
            _app(
              StatefulBuilder(
                builder: (_, setState) {
                  update = setState;
                  return Stack(
                    children: [
                      AppPaneModalOverlay(
                        onDismiss: () => dismisses++,
                        child: form
                            ? SizedBox(
                                width: 300,
                                height: 200,
                                child: TextField(
                                  focusNode: input,
                                  autofocus: true,
                                ),
                              )
                            : _card('Replacement'),
                      ),
                    ],
                  );
                },
              ),
            ),
          );
          await tester.pump();
          await tester.pump();
          expect(input.hasPrimaryFocus, isTrue);
          update(() => form = false);
          await tester.pump();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          expect(dismisses, 1);
          await tester.pumpWidget(const SizedBox());
          input.dispose();
        },
        variant: variant,
      );

      testWidgets(
        'blocked dismissal and Escape repeat do not reach lower modals',
        (tester) async {
          var lower = 0;
          var upper = 0;
          await tester.pumpWidget(
            _app(
              Stack(
                children: [
                  AppPaneModalOverlay(
                    onDismiss: () => lower++,
                    child: _card('Lower'),
                  ),
                  AppPaneModalOverlay(
                    barrierDismissible: false,
                    onDismiss: () => upper++,
                    child: _card(
                      'Upper',
                      first: const ValueKey('upper-first'),
                      last: const ValueKey('upper-last'),
                    ),
                  ),
                ],
              ),
            ),
          );
          await tester.pump();
          await tester.pump();
          await tester.tapAt(const Offset(4, 4), kind: PointerDeviceKind.mouse);
          await tester.pump();
          expect(upper, 0);
          await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
          await tester.sendKeyRepeatEvent(LogicalKeyboardKey.escape);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
          await tester.pump();
          expect(upper, 1);
          expect(lower, 0);
        },
        variant: variant,
      );

      for (final kind in ['account', 'asset', 'slippage']) {
        testWidgets('$kind keeps Escape after a text field loses focus', (
          tester,
        ) async {
          tester.view.physicalSize = const Size(1280, 1000);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          var dismisses = 0;
          await tester.pumpWidget(
            _app(
              Stack(
                children: [
                  AppPaneModalOverlay(
                    onDismiss: () => dismisses++,
                    child: _form(kind),
                  ),
                ],
              ),
            ),
          );
          await tester.pump();
          await tester.pump();
          final field = find.byType(EditableText).first;
          await tester.tap(field, kind: PointerDeviceKind.mouse);
          await tester.pump();
          expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
          if (kind == 'account') {
            final rect = tester.getRect(find.byType(AccountEditModal));
            await tester.tapAt(
              rect.topLeft + const Offset(8, 8),
              kind: PointerDeviceKind.mouse,
            );
          } else {
            await tester.tap(
              find.text(kind == 'asset' ? 'Select asset' : 'Slippage').first,
              kind: PointerDeviceKind.mouse,
            );
          }
          await tester.pump();
          expect(
            tester.widget<EditableText>(field).focusNode.hasFocus,
            isFalse,
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pump();
          expect(dismisses, 1);
        }, variant: variant);
      }

      testWidgets('slippage preset selection keeps Escape available', (
        tester,
      ) async {
        var dismisses = 0;
        await tester.pumpWidget(
          _app(
            Stack(
              children: [
                AppPaneModalOverlay(
                  onDismiss: () => dismisses++,
                  child: _form('slippage'),
                ),
              ],
            ),
          ),
        );
        await tester.pump();
        await tester.tap(
          find.byType(EditableText),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('swap_slippage_100bps')),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(dismisses, 1);
      }, variant: variant);
    });
  }
}

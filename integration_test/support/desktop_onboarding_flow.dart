import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';

var _nextDesktopOnboardingPointer = 9000;

/// Completes import personalisation, or observes creation reaching security/Home.
Future<void> finishDesktopAccountCustomisation(
  WidgetTester tester, {
  Duration timeout = const Duration(minutes: 4),
}) async {
  final finishButton = find.byKey(
    const ValueKey('customise_account_finish_button'),
  );
  final deadline = DateTime.now().add(timeout);

  while (DateTime.now().isBefore(deadline)) {
    if (find
            .byKey(const ValueKey('set_password_password_field'))
            .hitTestable()
            .evaluate()
            .isNotEmpty ||
        find
            .byKey(const ValueKey('home_desktop_send_button'))
            .hitTestable()
            .evaluate()
            .isNotEmpty ||
        find
            .byKey(const ValueKey('home_desktop_receive_first_button'))
            .hitTestable()
            .evaluate()
            .isNotEmpty) {
      return;
    }
    final enabled = finishButton.evaluate().any(
      (element) =>
          element.widget is AppButton &&
          (element.widget as AppButton).onPressed != null,
    );
    if (enabled) {
      await tester.ensureVisible(finishButton);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(finishButton, pointer: _nextDesktopOnboardingPointer++);
      await tester.pump(const Duration(milliseconds: 250));
      return;
    }
    await tester.pump(const Duration(milliseconds: 100));
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }

  fail('Timed out waiting for desktop account customisation to be enabled.');
}

/// Completes the desktop import birthday step: skips when [height] is 0 (legacy
/// zcashd regtest), or enters [height] explicitly (e.g. 2 for Zakura/Zebra so
/// lightwalletd serves the prior tree).
Future<void> selectDesktopImportBirthday(
  WidgetTester tester, {
  required int height,
  Duration timeout = const Duration(seconds: 30),
}) async {
  Future<void> tapEnabledAppButton(Key key) async {
    final finder = find.byKey(key);
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (tester.any(finder) &&
          tester.widget<AppButton>(finder).onPressed != null) {
        await tester.ensureVisible(finder);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(finder, pointer: _nextDesktopOnboardingPointer++);
        await tester.pump(const Duration(milliseconds: 250));
        return;
      }
      await tester.pump(const Duration(milliseconds: 100));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    fail('Timed out waiting for $key button to be enabled.');
  }

  if (height == 0) {
    await tapEnabledAppButton(const ValueKey('import_birthday_skip_button'));
    await tapEnabledAppButton(
      const ValueKey('unknown_birthday_confirm_button'),
    );
    return;
  }

  final tab = find.text('Enter the block height');
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (tester.any(tab)) break;
    await tester.pump(const Duration(milliseconds: 100));
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  if (!tester.any(tab)) {
    fail('Timed out waiting for birthday block height tab.');
  }
  await tester.tap(tab, pointer: _nextDesktopOnboardingPointer++);
  await tester.pump(const Duration(milliseconds: 250));
  await tester.enterText(find.byType(EditableText), height.toString());
  await tester.pump();
  await tapEnabledAppButton(const ValueKey('import_birthday_submit_button'));
}

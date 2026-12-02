import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_tooltip.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_models.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_presentation.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_providers.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_routes.dart';
import 'package:zcash_wallet/src/features/voting/proxy/screens/proxy_add_delegate_dialog.dart';
import 'package:zcash_wallet/src/features/voting/proxy/widgets/proxy_delegate_widgets.dart';

import '../../../support/test_l10n.dart';
import 'support/mock_proxy_delegation.dart';
import 'support/proxy_test_harness.dart';

final _directory = proxyDelegateDirectoryRoute(kProxyTestRoundId);

/// The row of delegate [index] in the list.
Finder _row(int index) => find.byKey(ValueKey('proxy_delegate_row_$index'));

/// The row of delegate [index] in the add dialog.
Finder _dialogRow(int index) => find.descendant(
  of: find.byType(ProxyAddDelegateForm),
  matching: _row(index),
);

/// Whether delegate [index]'s row can be tapped.
bool _enabled(WidgetTester tester, int index) => tester
    .widget<ProxyCheckCircle>(
      find.descendant(of: _row(index), matching: find.byType(ProxyCheckCircle)),
    )
    .enabled;

/// Taps delegate [index]'s row.
Future<void> _toggle(WidgetTester tester, int index) async {
  await tester.ensureVisible(_row(index));
  await tester.tap(_row(index));
  await settleProxy(tester);
}

/// Types [query] into the list's search.
Future<void> _search(WidgetTester tester, String query) async {
  await tester.enterText(
    find.descendant(
      of: find.byKey(const ValueKey('proxy_directory_search')),
      matching: find.byType(EditableText),
    ),
    query,
  );
  await settleProxy(tester);
}

/// Opens the add dialog and submits [text] in its field.
Future<void> _add(WidgetTester tester, String text) async {
  final link = find.byKey(const ValueKey('proxy_directory_add_unlisted'));
  await tester.ensureVisible(link);
  await tester.tap(link);
  await settleProxy(tester);
  await tester.enterText(
    find.descendant(
      of: find.byKey(const ValueKey('proxy_add_field')),
      matching: find.byType(EditableText),
    ),
    text,
  );
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await settleProxy(tester);
}

/// Every active delegate, in handle order.
List<ProxyDelegateListing> _choosable(ProxyMockScenario scenario) => [
  for (final entry in scenario.delegates)
    if (!entry.blocked) entry,
]..sort((a, b) => a.handle.compareTo(b.handle));

void main() {
  group('PD-2 list', () {
    testWidgets('shows every active registered delegate in list order', (
      tester,
    ) async {
      final scenario = proxyTestScenario();
      await pumpProxyRoute(tester, _directory, scenario: scenario);
      final shown = _choosable(scenario);
      for (final entry in scenario.delegates) {
        expect(
          _row(entry.index),
          shown.contains(entry) ? findsOne : findsNothing,
          reason: entry.handle,
        );
      }
      final tops = [
        for (final entry in shown.take(4))
          tester.getTopLeft(_row(entry.index)).dy,
      ];
      expect(tops, [...tops]..sort(), reason: 'rows follow the list order');
      expect(find.text(testL10n.proxyListCount(shown.length)), findsOne);
    });

    testWidgets('rows keep the number and fingerprint in the info bubble', (
      tester,
    ) async {
      final scenario = proxyTestScenario();
      await pumpProxyRoute(tester, _directory, scenario: scenario);
      final alice = proxyEntry(scenario, 'alice_votes');
      expect(
        find.text(formatProxyDelegateId(alice.index, alice.fingerprint)),
        findsNothing,
      );
      final tip = tester.widget<AppTooltip>(
        find.byKey(ValueKey('proxy_delegate_details_${alice.index}')),
      );
      final bubble = tip.richMessage!.toPlainText();
      expect(bubble, contains(testL10n.proxyDelegateNumber(alice.index)));
      expect(bubble, contains(alice.fingerprint));
    });

    testWidgets('search filters by handle as you type', (tester) async {
      final scenario = proxyTestScenario();
      await pumpProxyRoute(tester, _directory, scenario: scenario);
      final total = _choosable(scenario).length;
      await _search(tester, 'alice');
      expect(_row(proxyEntry(scenario, 'alice_votes').index), findsOne);
      expect(_row(proxyEntry(scenario, 'bjorn_dev').index), findsNothing);
      expect(find.text(testL10n.proxyListMatches(1, total)), findsOne);
      await _search(tester, '@BJORN');
      expect(_row(proxyEntry(scenario, 'bjorn_dev').index), findsOne);
      await _search(tester, 'nobody');
      expect(find.text(testL10n.proxyNoListMatches('nobody')), findsOne);
    });
  });

  group('PD-2 picker', () {
    testWidgets('stops at 8 delegates', (tester) async {
      final scenario = proxyTestScenario();
      final harness = await pumpProxyRoute(
        tester,
        _directory,
        scenario: scenario,
      );
      final listed = _choosable(scenario);
      for (final entry in listed.take(8)) {
        await _toggle(tester, entry.index);
      }
      expect(find.text(testL10n.proxyChosenFull(8)), findsOne);
      for (final entry in listed.skip(8)) {
        expect(_enabled(tester, entry.index), isFalse, reason: entry.handle);
      }
      final notifier = harness.container.read(
        proxyAllocationDraftProvider(kProxyTestKey).notifier,
      );
      expect(notifier.toggle(listed.last), isFalse);
      await _toggle(tester, listed.first.index);
      expect(find.text(testL10n.proxyChosenCount(7)), findsOne);
      expect(_enabled(tester, listed.last.index), isTrue);
    });

    testWidgets('Continue opens the allocation editor', (tester) async {
      final scenario = proxyTestScenario();
      final harness = await pumpProxyRoute(
        tester,
        _directory,
        scenario: scenario,
      );
      final continueButton = find.byKey(
        const ValueKey('proxy_picker_continue'),
      );
      expect(tester.widget<AppButton>(continueButton).onPressed, isNull);
      await _toggle(tester, proxyEntry(scenario, 'alice_votes').index);
      await tester.tap(continueButton);
      await settleProxy(tester);
      expect(harness.location, proxyAllocationRoute(kProxyTestRoundId));
    });
  });

  group('PD-2 add by handle or address', () {
    testWidgets('a handle finds its delegate with its fingerprint, and '
        'checking adds them', (tester) async {
      final scenario = proxyTestScenario();
      final harness = await pumpProxyRoute(
        tester,
        _directory,
        scenario: scenario,
      );
      final kofi = proxyEntry(scenario, 'kofi_m');
      await _add(tester, '@kofi_m');
      expect(
        find.text(formatProxyDelegateId(kofi.index, kofi.fingerprint)),
        findsOne,
      );
      expect(
        find.descendant(
          of: _dialogRow(kofi.index),
          matching: find.byType(ProxyIdenticon),
        ),
        findsOne,
      );
      await tester.tap(_dialogRow(kofi.index));
      await settleProxy(tester);
      final draft = harness.container.read(
        proxyAllocationDraftProvider(kProxyTestKey),
      );
      expect(
        draft.toRequest(kProxyTestRoundId).choices.single,
        ProxyDelegateChoice(
          delegateIndex: kofi.index,
          percentBps: kProxyFullBps,
          handle: 'kofi_m',
          address: kofi.address,
        ),
        reason: 'the choice carries what the dialog showed',
      );
    });

    testWidgets('a pasted address finds its delegate', (tester) async {
      final scenario = proxyTestScenario();
      await pumpProxyRoute(tester, _directory, scenario: scenario);
      await _add(tester, mockProxyDelegateAddress('kofi_m').address);
      expect(_dialogRow(proxyEntry(scenario, 'kofi_m').index), findsOne);
    });

    testWidgets('an unknown handle says so', (tester) async {
      await pumpProxyRoute(tester, _directory, scenario: proxyTestScenario());
      await _add(tester, 'nobody_here');
      expect(find.text(testL10n.proxyNoSearchResults('nobody_here')), findsOne);
    });
  });
}

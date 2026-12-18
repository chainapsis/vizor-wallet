import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/voting/screens/voting_request_modal.dart';
import 'package:zcash_wallet/src/features/voting/voting_request_flow.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';

import '../../support/test_l10n.dart';

void votingRequestModalTests() {
  testWidgets(
    'shows current account separately from the choice and waits for Continue',
    (tester) async {
      const accounts = AccountState(
        activeAccountUuid: 'a',
        accounts: [
          AccountInfo(uuid: 'a', name: 'Personal', order: 0),
          AccountInfo(
            uuid: 'b',
            name: 'Savings',
            order: 1,
            isHardware: true,
            hardwareSignerKind: HardwareSignerKind.keystone,
          ),
        ],
      );
      var selected = accounts.activeAccount!;
      var step = RequestStep.choose;
      var cancelled = false;
      var retried = false;
      Future<void> showPanel() => tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: AppTheme(
            data: AppThemeData.light,
            child: Scaffold(
              body: Center(
                child: StatefulBuilder(
                  builder: (context, setState) => VotingRequestPanel(
                    step: step,
                    accounts: accounts,
                    selected: selected,
                    roundTitle: 'Grants',
                    onSelect: (account) => setState(() => selected = account),
                    onCancel: () => cancelled = true,
                    onContinue: () => setState(() {
                      if (step == RequestStep.timeout) retried = true;
                      step = RequestStep.sync;
                    }),
                    onChooseAgain: null,
                    onOpenPoll: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await showPanel();
      expect(find.text(testL10n.votingRequestCurrent), findsOneWidget);
      expect(find.text('Keystone'), findsOneWidget);
      await tester.tap(find.text('Savings'));
      await tester.pump();
      expect(selected.uuid, 'b');
      expect(step, RequestStep.choose);
      expect(find.text(testL10n.votingRequestCurrent), findsOneWidget);
      await tester.tap(find.text(testL10n.commonContinue));
      await tester.pump();
      expect(find.text(testL10n.votingRequestTitle), findsOneWidget);
      expect(find.text('Grants'), findsOneWidget);
      expect(find.text('Savings'), findsOneWidget);
      expect(find.text('Personal'), findsNothing);
      expect(find.text(testL10n.votingRequestSync), findsOneWidget);
      await tester.tap(find.text(testL10n.commonCancel));
      expect(cancelled, isTrue);
      step = RequestStep.timeout;
      await showPanel();
      await tester.tap(find.text(testL10n.commonRetry));
      expect(retried, isTrue);
      await tester.pumpWidget(const SizedBox());
    },
  );
}

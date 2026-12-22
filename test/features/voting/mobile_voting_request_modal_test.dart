@Tags(['mobile'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_profile_picture.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_radio_card.dart';
import 'package:zcash_wallet/src/features/voting/screens/voting_request_modal.dart';
import 'package:zcash_wallet/src/features/voting/voting_request_flow.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';

import '../../support/test_l10n.dart';
import 'voting_request_modal_cases.dart';

void main() {
  votingRequestModalTests();

  testWidgets(
    'narrow account cards keep the current badge when selection moves',
    (tester) async {
      const accounts = AccountState(
        activeAccountUuid: 'a',
        accounts: [
          AccountInfo(uuid: 'a', name: 'Personal long-term savings', order: 0),
          AccountInfo(uuid: 'b', name: 'Expenses', order: 1),
        ],
      );
      var selected = accounts.activeAccount!;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: AppTheme(
            data: AppThemeData.light,
            child: Scaffold(
              body: SizedBox(
                width: 320,
                child: StatefulBuilder(
                  builder: (context, setState) => VotingRequestPanel(
                    step: RequestStep.choose,
                    accounts: accounts,
                    selected: selected,
                    roundTitle: null,
                    onSelect: (account) => setState(() => selected = account),
                    onCancel: () {},
                    onContinue: () {},
                    onChooseAgain: null,
                    onOpenPoll: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      final cards = find.byType(MobileRadioCard);
      expect(cards, findsNWidgets(2));
      expect(find.byType(AppProfilePicture), findsNWidgets(2));
      expect(
        tester.getTopLeft(cards.last).dy - tester.getBottomLeft(cards.first).dy,
        AppSpacing.s,
      );
      Iterable<bool> selection() => tester
          .widgetList<MobileRadioCard>(cards)
          .map((card) => card.selected);
      expect(selection(), [true, false]);
      await tester.tap(find.byType(AppProfilePicture).last);
      await tester.pump();
      expect(selection(), [false, true]);
      final badge = find.descendant(
        of: cards.first,
        matching: find.text(testL10n.votingRequestCurrent),
      );
      expect(badge, findsOneWidget);
      expect(tester.getSize(badge).width, greaterThan(0));
      expect(
        tester.getSemantics(cards.first).label,
        contains(testL10n.votingRequestCurrent),
      );
    },
  );
}

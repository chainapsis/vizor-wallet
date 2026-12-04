import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:zcash_wallet/src/core/privacy/privacy_mask.dart';
import 'package:zcash_wallet/src/features/send/widgets/transparent_withdrawal_button.dart';
import 'package:zcash_wallet/src/providers/privacy_mode_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart';

class _HiddenBalance extends PrivacyModeNotifier {
  @override
  bool build() => true;
}

void main() {
  testWidgets(
    'withdrawal review masks every amount and identifies the address and checked block',
    (tester) async {
      final review = TransparentWithdrawalReview(
        accountUuid: 'test',
        address: 'review destination',
        checkedHeight: BigInt.from(456),
        proposalId: BigInt.one,
        needsSaplingParams: false,
        shieldedZatoshi: BigInt.from(100000000),
        transparentZatoshi: BigInt.from(200000000),
        amountZatoshi: BigInt.from(299990000),
        feeZatoshi: BigInt.from(10000),
        pendingZatoshi: BigInt.from(20000),
        lockedZatoshi: BigInt.from(30000),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [privacyModeProvider.overrideWith(_HiddenBalance.new)],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: WithdrawalAmounts(review: review, includeDestination: true),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final labels = tester
          .widgetList<Text>(find.byType(Text))
          .map((text) => text.data ?? '')
          .join('\n');
      expect(fixedPrivacyMask().allMatches(labels), hasLength(6));
      expect(labels, contains('block 456'));
      expect(labels, contains('publicly links'));
      expect(find.text(review.address), findsOneWidget);
    },
  );
}

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/ledger/ledger_bonsai.dart';
import 'package:zcash_wallet/src/rust/api/ledger.dart';

void main() {
  test('the time left counts 11 s a coin, then the average of coins done', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(
      ledgerBonsaiPaymentProgressProvider.notifier,
    );
    final start = DateTime(2026, 12, 11, 12);
    LedgerBonsaiPaymentProgress signing(int coin, int atSeconds) {
      notifier.report(
        'flow',
        LedgerBonsaiPaymentEvent(
          step: LedgerBonsaiPaymentStep.signing,
          coin: coin,
          coins: 6,
        ),
        now: start.add(Duration(seconds: atSeconds)),
      );
      return container.read(ledgerBonsaiPaymentProgressProvider)!;
    }

    DateTime at(int seconds) => start.add(Duration(seconds: seconds));

    // No coin is done: 11 s each, so 4 s into the first, 62 s are left.
    var progress = signing(1, 0);
    expect(progress.timeLeft(at(4)), const Duration(seconds: 62));

    // Two coins took 20 s, so each takes 10 s.
    progress = signing(3, 20);
    expect(progress.timeLeft(at(25)), const Duration(seconds: 35));
    expect(progress.signedFraction(at(25)), closeTo(2.5 / 6, 1e-9));

    // A coin that runs over its estimate counts as done, not as more.
    progress = signing(6, 50);
    expect(progress.timeLeft(at(65)), Duration.zero);
    expect(progress.signedFraction(at(65)), 1.0);
  });
}

import 'package:zcash_wallet/src/rust/api/restore.dart';
import 'package:zcash_wallet/src/features/onboarding/import/restore_discovery_attempt.dart';

final restoreBirthdayTestBounds = RestoreBirthdayBounds(
  minimumHeight: BigInt.from(419200),
  minimumTime: 1540779337,
  tableHeight: BigInt.from(3500000),
  tableTime: 1785000000,
  maximumHeight: BigInt.from(4000000),
);
RestoreDiscoveryAttempt testRestoreAttempt(bool tor) =>
    RestoreDiscoveryAttempt.withToken(
      BigInt.one,
      Duration(seconds: tor ? 60 : 30),
      (_) {},
    );

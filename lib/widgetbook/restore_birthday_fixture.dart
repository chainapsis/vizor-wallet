import '../src/core/config/rpc_endpoint_config.dart';
import '../src/features/onboarding/import/import_birthday_estimator.dart';
import '../src/rust/api/restore.dart';

final widgetbookRestoreBirthdayBounds = RestoreBirthdayBounds(
  minimumHeight: BigInt.from(419200),
  minimumTime: 1540779337,
  tableHeight: BigInt.from(3500000),
  tableTime: 1785000000,
  maximumHeight: BigInt.from(4000000),
);

Future<RestoreBirthday> widgetbookRestoreBirthdayDate(
  RpcEndpointConfig endpoint,
  DateTime date,
) async => const RestoreBirthday(height: 2500000, tableLimited: false);

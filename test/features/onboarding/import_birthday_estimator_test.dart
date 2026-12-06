import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    as frb;
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/features/onboarding/import/import_birthday_estimator.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/rust/api/restore.dart' as restore;

typedef _LoadMetadataWithEndpoint =
    Future<ImportBirthdayMetadata> Function({
      required RpcEndpointConfig endpoint,
    });

typedef _EstimateBirthdayWithEndpoint =
    Future<int> Function({
      required RpcEndpointConfig endpoint,
      required DateTime selectedDate,
    });

void main() {
  final api = _BirthdayApi();
  setUpAll(() => RustLib.initMock(api: api));
  tearDownAll(RustLib.dispose);
  setUp(api.urls.clear);

  test(
    'offline mainnet date path never resolves or calls a network endpoint',
    () async {
      final selected = DateTime(2026, 12, 3, 18);
      final result = await RestoreBirthdayEstimator.estimate(
        endpoint: defaultRpcEndpointConfig('main'),
        selectedDate: selected,
        runWithEndpoint: (_) => throw StateError('network must not be called'),
      );
      expect(result.height, 3500000);
      expect(result.tableLimited, isTrue);
      expect(
        api.localTarget,
        importBirthdaySearchDate(selected).toUtc().millisecondsSinceEpoch ~/
            1000,
      );
      expect(api.urls, isEmpty);
    },
  );

  test('manual lower, upper, u32 and observed tip boundaries are local', () {
    RestoreHeightIssue? validate(String text, [int? tip]) =>
        RestoreBirthdayEstimator.validateHeight(
          text,
          minimum: 419200,
          maximum: 4000000,
          tipHeight: tip,
        );
    expect(validate('419199'), RestoreHeightIssue.belowMinimum);
    expect(validate('419200'), isNull);
    expect(validate('4000000'), isNull);
    expect(validate('4000001'), RestoreHeightIssue.aboveMaximum);
    expect(validate('4294967295'), RestoreHeightIssue.aboveMaximum);
    expect(
      validate('99999999999999999999999999'),
      RestoreHeightIssue.aboveMaximum,
    );
    expect(validate('3500001', 3500000), RestoreHeightIssue.aboveMaximum);
    expect(validate('3500000', 3500000), isNull);
    expect(validate(''), RestoreHeightIssue.belowMinimum);
    expect(api.urls, isEmpty);
  });

  test('keeps the 7-day birthday safety margin', () {
    expect(
      importBirthdaySearchDate(DateTime(2026, 8, 7, 18, 30)),
      DateTime(2026, 7, 31),
    );
  });

  test('estimator APIs accept the configured RPC endpoint', () {
    final _LoadMetadataWithEndpoint loadMetadata =
        ImportBirthdayEstimator.loadMetadata;
    final _EstimateBirthdayWithEndpoint estimateBirthdayHeight =
        ImportBirthdayEstimator.estimateBirthdayHeight;

    expect(loadMetadata, isNotNull);
    expect(estimateBirthdayHeight, isNotNull);
  });

  test(
    'known mainnet tip estimates locally while routing is unavailable',
    () async {
      final height = await ImportBirthdayEstimator.estimateBirthdayHeight(
        endpoint: defaultRpcEndpointConfig('main'),
        selectedDate: DateTime(2026, 8, 7),
        metadata: ImportBirthdayMetadata(
          saplingActivationHeight: 419200,
          saplingActivationDate: DateTime(2018, 10, 28),
          tipHeight: 3_500_000,
          tipDate: DateTime(2026, 8, 8),
        ),
        runWithEndpoint: (_) async =>
            throw StateError('Network privacy blocked endpoint selection.'),
      );

      expect(height, 123456);
      expect(api.knownTip, BigInt.from(3_500_000));
      expect(api.mainnetFastPath, isTrue);
    },
  );

  test(
    'an estimate without tip metadata resolves its network endpoint',
    () async {
      const selected = RpcEndpointConfig(
        networkName: 'main',
        lightwalletdUrl: 'https://selected.example:443',
      );
      var resolutions = 0;
      final height = await ImportBirthdayEstimator.estimateBirthdayHeight(
        endpoint: defaultRpcEndpointConfig('main'),
        selectedDate: DateTime(2026, 8, 7),
        runWithEndpoint: (action) {
          resolutions++;
          return action(selected);
        },
      );

      expect(height, 123456);
      expect(resolutions, 1);
      expect(api.urls, ['https://selected.example:443']);
      expect(api.knownTip, isNull);
    },
  );
}

class _BirthdayApi extends RustLibApi {
  final urls = <String>[];
  BigInt? knownTip;
  bool? mainnetFastPath;

  int? localTarget;
  @override
  restore.RestoreBirthdayEstimate
  crateApiRestoreEstimateMainnetRestoreBirthday({
    required frb.PlatformInt64 targetEpochSeconds,
  }) {
    localTarget = targetEpochSeconds;
    return restore.RestoreBirthdayEstimate(
      height: BigInt.from(3500000),
      tableLimited: true,
    );
  }

  @override
  Future<BigInt> crateApiNetworkPrivacyEstimateImportBirthdayHeight({
    required String lightwalletdUrl,
    required frb.PlatformInt64 targetEpochSeconds,
    required bool useMainnetFastPath,
    BigInt? tipHeight,
    int? tipTime,
  }) async {
    urls.add(lightwalletdUrl);
    knownTip = tipHeight;
    mainnetFastPath = useMainnetFastPath;
    return BigInt.from(123456);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/features/ledger/ledger_capability.dart';
import 'package:zcash_wallet/src/features/ledger/ledger_error_codes.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_app_readiness_service.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_connection_service.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_mobile_ble_service.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_signing_progress.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_signing_service.dart';
import 'package:zcash_wallet/src/rust/api/ledger.dart';
import 'package:zcash_wallet/src/rust/wallet/ledger.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';

void main() {
  final api = _Api();
  setUpAll(() => RustLib.initMock(api: api));
  tearDownAll(RustLib.dispose);

  for (final compact in [false, true]) {
    for (final version in ['3.11.0', '3.11.2']) {
      test(
        'USB review refusal on $version is scoped to the signing attempt ($compact)',
        () async {
          final c = ProviderContainer(
            overrides: [
              appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
              ledgerStaticCapabilityProvider.overrideWithValue(
                const LedgerCapability.supported(),
              ),
              ledgerWalletDbPathProvider.overrideWithValue(
                () async => '/fixture.db',
              ),
              ledgerConnectionServiceProvider.overrideWith(
                (ref) => _ReadyUsbConnection(ref, version),
              ),
            ],
          );
          addTearDown(c.dispose);
          api.failure = 'ledger_status_5501: Device declined';
          addTearDown(() => api.failure = null);
          final signing = compact
              ? c.read(ledgerActionPcztSignerProvider)('account', [1])
              : c.read(ledgerPcztSignerProvider)('account', [1]);
          await expectLater(
            signing,
            throwsA(
              version == '3.11.2'
                  ? isA<LedgerReviewRefused>()
                  : isA<StateError>(),
            ),
          );
        },
      );
    }
  }

  for (final compact in [false, true]) {
    test(
      'USB ${compact ? "action" : "full"} signer publishes model with first sending event',
      () async {
        final c = ProviderContainer(
          overrides: [
            appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
            ledgerStaticCapabilityProvider.overrideWithValue(
              const LedgerCapability.supported(),
            ),
            ledgerWalletDbPathProvider.overrideWithValue(
              () async => '/fixture.db',
            ),
            ledgerConnectionServiceProvider.overrideWith(_UsbConnection.new),
          ],
        );
        addTearDown(c.dispose);
        final observed = <LedgerSigningProgress>[];
        c.listen(ledgerSigningProgressProvider, (_, value) {
          if (value != null) observed.add(value);
        });
        Future<void> sign() async {
          if (compact) {
            await c.read(ledgerActionPcztSignerProvider)('account', [1]);
          } else {
            await c.read(ledgerPcztSignerProvider)('account', [1]);
          }
        }

        api.model = 'stax';
        await sign();
        expect(api.compact, compact);
        final sending = observed
            .where((p) => p.stage == LedgerSigningStage.sending)
            .single;
        expect(sending.deviceModel, 'stax');
        expect(c.read(ledgerSigningProgressProvider)?.deviceModel, 'stax');
        expect(
          c.read(ledgerSigningProgressProvider)?.stage,
          LedgerSigningStage.finishing,
        );

        observed.clear();
        api.model = null;
        await sign();
        expect(
          observed.every((p) => p.deviceModel == null),
          isTrue,
          reason:
              'A later USB connection must not inherit the preceding Stax model.',
        );
      },
    );
  }

  for (final compact in [false, true]) {
    for (final (version, memoHash, nu7Branch, nu8Branch) in [
      ('3.9.3', false, false, false),
      ('3.9.4', true, false, false),
      ('3.10.0', true, true, false),
      ('3.11.0', true, true, false),
      ('3.11.1', true, true, false),
      ('3.11.2', true, true, false),
      ('3.11.3', true, true, false),
      ('3.12.0', true, true, true),
    ]) {
      test('USB ${compact ? "action" : "full"} signer tells Rust what '
          'app $version can sign', () async {
        final c = ProviderContainer(
          overrides: [
            appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
            ledgerStaticCapabilityProvider.overrideWithValue(
              const LedgerCapability.supported(),
            ),
            ledgerWalletDbPathProvider.overrideWithValue(
              () async => '/fixture.db',
            ),
            ledgerConnectionServiceProvider.overrideWith(
              (ref) => _ReadyUsbConnection(ref, version),
            ),
          ],
        );
        addTearDown(c.dispose);
        api.appSupport = null;
        api.appVersion = null;
        if (compact) {
          await c.read(ledgerActionPcztSignerProvider)('account', [1]);
        } else {
          await c.read(ledgerPcztSignerProvider)('account', [1]);
        }
        expect(
          api.appSupport,
          LedgerAppSupport(
            memoHash: memoHash,
            nu7Branch: nu7Branch,
            orchardToIronwood: nu7Branch,
            userAddress: ledgerSupportsUserAddress(version),
            nu8Branch: nu8Branch,
          ),
        );
        // The signing session is held to the app readiness verified.
        expect(api.appVersion, version);
      });
    }
  }
}

/// Publishes app readiness before the transport callback, as the real service
/// does, so the signer reads the version the connection just verified.
class _ReadyUsbConnection extends LedgerConnectionService {
  _ReadyUsbConnection(this._readyRef, this._version) : super(_readyRef);

  final Ref _readyRef;
  final String _version;

  @override
  Future<T> run<T>({
    required String accountUuid,
    required Future<T> Function() usb,
    required Future<T> Function(LedgerMobileBleService mobile) bluetooth,
    void Function(LedgerBleDevice device)? onBluetoothConnected,
  }) {
    _readyRef
        .read(ledgerAppReadinessStateProvider.notifier)
        .update(LedgerAppReadinessState.ready(_version));
    return usb();
  }
}

class _UsbConnection extends LedgerConnectionService {
  _UsbConnection(super.ref);

  @override
  Future<T> run<T>({
    required String accountUuid,
    required Future<T> Function() usb,
    required Future<T> Function(LedgerMobileBleService mobile) bluetooth,
    void Function(LedgerBleDevice device)? onBluetoothConnected,
  }) => usb();
}

class _Api extends RustLibApi {
  String? model;
  bool? compact;
  LedgerAppSupport? appSupport;
  String? appVersion;
  String? failure;

  @override
  Stream<LedgerSigningEvent> crateApiLedgerLedgerSignWithProgress({
    required String dbPath,
    required String accountUuid,
    required List<int> pcztBytes,
    required String network,
    required bool compact,
    required LedgerAppSupport appSupport,
    String? appVersion,
  }) {
    this.compact = compact;
    this.appSupport = appSupport;
    this.appVersion = appVersion;
    return Stream.fromIterable([
      LedgerSigningEvent(
        phase: 'sending',
        deviceModel: model,
        signatures: const [],
      ),
      const LedgerSigningEvent(phase: 'reviewing', signatures: []),
      if (failure != null)
        LedgerSigningEvent(
          phase: 'failed',
          error: failure,
          signatures: const [],
        ),
      const LedgerSigningEvent(phase: 'finishing', signatures: []),
      LedgerSigningEvent(
        phase: 'complete',
        signedPczt: Uint8List.fromList([2]),
        signatures: const [],
      ),
    ]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_app_readiness_service.dart';
import 'package:zcash_wallet/src/features/receive/widgets/bonsai_ledger_usb_check.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';

class _Device implements LedgerAppReadinessDevice {
  final reads = <Completer<LedgerDeviceAppSnapshot>>[];

  @override
  Future<LedgerDeviceAppSnapshot> queryZcashApp() {
    final request = Completer<LedgerDeviceAppSnapshot>();
    reads.add(request);
    return request.future;
  }

  @override
  Future<LedgerDeviceAppSnapshot> requestOpenZcashApp() =>
      throw StateError('The USB check should only read the open app.');
}

void main() {
  testWidgets(
    'USB check can retry and reports the device version with the Bonsai gate',
    (tester) async {
      final device = _Device();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ledgerAppReadinessDeviceForTransportProvider(
              LedgerConnectionTransport.usb,
            ).overrideWithValue(device),
          ],
          child: const MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            home: Scaffold(body: BonsaiLedgerUsbCheck()),
          ),
        ),
      );
      await tester.pump();
      expect(device.reads, hasLength(1));
      final retry = find.widgetWithText(TextButton, 'Try again');
      expect(tester.widget<TextButton>(retry).onPressed, isNull);
      for (final (status, expected) in [
        (
          LedgerDeviceAppStatus.disconnected,
          'Connect and unlock your Ledger with USB, then try again.',
        ),
        (LedgerDeviceAppStatus.locked, 'Unlock your Ledger, then try again.'),
        (
          LedgerDeviceAppStatus.dashboard,
          'Open the Zcash app on your Ledger, then try again.',
        ),
      ]) {
        device.reads.last.complete(LedgerDeviceAppSnapshot(status: status));
        await tester.pumpAndSettle();
        expect(find.text(expected), findsOneWidget);
        await tester.tap(retry);
        await tester.pump();
      }
      device.reads.last.completeError(Exception('USB device unavailable'));
      await tester.pumpAndSettle();
      expect(
        find.text('Connect and unlock your Ledger with USB, then try again.'),
        findsOneWidget,
      );
      await tester.tap(retry);
      await tester.pump();
      device.reads.last.complete(
        const LedgerDeviceAppSnapshot(
          status: LedgerDeviceAppStatus.open,
          version: '3.10.0',
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Connected to the Zcash app 3.10.0 over USB.'),
        findsOneWidget,
      );
      expect(
        find.textContaining('addresses and signing are unavailable'),
        findsOneWidget,
      );
      expect(device.reads, hasLength(5));
    },
  );
}

import 'package:flutter/services.dart';
import 'package:zcash_wallet/src/core/sharing/nearby_sharing.dart';

import 'dart:async';

import 'package:zcash_wallet/src/core/navigation/incoming_link_entry_policy.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/navigation/external_action_guard_provider.dart';
import 'package:zcash_wallet/src/core/navigation/payment_uri_drain_policy.dart';
import 'package:zcash_wallet/src/core/navigation/shared_payment_inbox.dart';
import 'package:zcash_wallet/src/core/navigation/shared_payment_intake.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/onboarding/welcome.dart';
import 'package:zcash_wallet/src/features/settings/widgets/custom_endpoint_settings_panel.dart';
import 'package:zcash_wallet/src/features/payment_links/models/vizor_payment_link.dart';
import 'package:zcash_wallet/src/features/payment_links/providers/payment_link_intake_provider.dart';
import 'package:zcash_wallet/src/features/send/services/payment_request_precheck.dart';
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/network_privacy_provider.dart';
import 'package:zcash_wallet/src/providers/payment_request_flow_provider.dart';
import 'package:zcash_wallet/src/providers/payment_uri_prefill_provider.dart';
import 'package:zcash_wallet/src/providers/shared_payment_inbox_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/services/incoming_uri_service.dart';
import 'package:zcash_wallet/src/services/shared_payment_service.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import 'fakes/fake_sync_notifier.dart';
import 'support/test_l10n.dart';
import 'support/payment_links_screen_support.dart'
    show loadPaymentLinksTestFonts;

// Both link products arrive on one native channel and are now dispatched by
// one host. Two things have to hold at once:
//
//  1. each kind still reaches its own intake — the merge did not silently
//     leave one of them handled by the other's parser;
//  2. they defer to each other. A Gift Card navigates to `/payment-links`,
//     which would tear a ZIP-321 request card off the screen mid-answer, so
//     it waits for the card and opens when the card is gone.
void main() {
  setUpAll(loadPaymentLinksTestFonts);
  const account = AccountInfo(
    uuid: 'account-1',
    name: 'Account 1',
    order: 0,
    isSeedAnchor: true,
  );

  const walletState = AccountState(
    accounts: [account],
    activeAccountUuid: 'account-1',
    activeAddress: 'u1active',
  );

  late _FakeSharedPaymentService sharedPayments;

  Future<(ProviderContainer, GoRouter, _FakeIncomingUriService)> pumpHost(
    WidgetTester tester, {
    bool hasWallet = true,
    bool connecting = false,
    SharedImageQrCodes? readQrCodes,
  }) async {
    if (!hasWallet) {
      await tester.binding.setSurfaceSize(const Size(1080, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
    }
    final incomingUris = _FakeIncomingUriService();
    addTearDown(incomingUris.dispose);
    sharedPayments = _FakeSharedPaymentService();
    addTearDown(sharedPayments.dispose);

    final router = GoRouter(
      initialLocation: hasWallet ? '/home' : '/welcome',
      routes: [
        for (final path in [
          '/home',
          '/send',
          '/welcome',
          '/unlock',
          '/payment-links',
          '/gift',
        ])
          GoRoute(
            path: path,
            builder: (_, _) => !hasWallet && path == '/welcome'
                ? const WelcomeScreen(animateBackground: false)
                : Scaffold(body: Text('screen $path')),
          ),
      ],
    );
    addTearDown(router.dispose);

    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appBootstrapProvider.overrideWithValue(
            hasWallet
                ? _unlockedBootstrapWithWallet(walletState)
                : AppBootstrapState.empty,
          ),
          accountProvider.overrideWith(
            () => _ControllableAccountNotifier(
              hasWallet ? walletState : const AccountState(),
            ),
          ),
          if (!hasWallet)
            networkPrivacyProvider.overrideWith(
              () => _WelcomePrivacy(connecting: connecting),
            ),
          syncProvider.overrideWith(FakeSyncNotifier.new),
          paymentRequestPrecheckProvider.overrideWithValue(_readyPrecheck()),
          incomingUriServiceProvider.overrideWithValue(incomingUris),
          sharedPaymentServiceProvider.overrideWithValue(sharedPayments),
          sharedPaymentInboxProvider.overrideWith((ref) {
            final inbox = SharedPaymentInbox(
              intake: SharedPaymentIntake(
                readQrCodes: readQrCodes ?? (_) async => const [],
              ),
              events: sharedPayments.stream,
            );
            ref.onDispose(inbox.dispose);
            return inbox;
          }),
        ],
        child: Consumer(
          builder: (context, ref, _) {
            container = ProviderScope.containerOf(context, listen: false);
            return MaterialApp.router(
              localizationsDelegates: appLocalizationsDelegates,
              routerConfig: router,
              builder: (context, child) => AppTheme(
                data: AppThemeData.dark,
                child: buildIncomingLinkHostForTest(
                  router: router,
                  child: child!,
                ),
              ),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (container, router, incomingUris);
  }

  testWidgets(
    'nearby receipt enters existing request review and is not a payment or Gift Card',
    (tester) async {
      final (container, router, _) = await pumpHost(tester);
      const channel = NearbySharingNative.channel;
      String? token;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'setOffer') {
          token = (call.arguments as Map)['token'] as String?;
        }
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      final publisher = container.read(nearbySharingPublisherProvider);
      final owner = Object();
      publisher.publish(owner, null, 'Receive');
      await tester.pump();
      expect(token, isNotNull);
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('onTransfer', {
            'token': token,
            'transferId': 'transfer-1',
            'state': 'received',
            'uri': 'zcash:u1recipient?amount=0.5&memo=SGVsbG8',
          }),
        ),
        (_) {},
      );
      await tester.pumpAndSettle();
      final request = container.read(paymentRequestFlowProvider);
      expect(request, isNotNull);
      expect(request!.prefill.requestSource, PaymentRequestSource.pastedLink);
      expect(request.prefill.address, 'u1recipient');
      expect(container.read(paymentLinkIntakeProvider).pendingLink, isNull);
      expect(router.routerDelegate.currentConfiguration.uri.path, '/home');
      publisher.release(owner);
    },
  );

  testWidgets('a Gift link enters desktop setup from an empty Welcome', (
    tester,
  ) async {
    final (_, router, incomingUris) = await pumpHost(tester, hasWallet: false);
    incomingUris.emit(_paymentLink.toUri().toString());
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/gift');
  });

  testWidgets('Gift entry waits for the desktop network editor to close', (
    tester,
  ) async {
    final (container, router, incomingUris) = await pumpHost(
      tester,
      hasWallet: false,
    );
    await tester.tap(
      find.byKey(const ValueKey('welcome_endpoint_settings_button')),
    );
    await tester.pump();
    incomingUris.emit(_paymentLink.toUri().toString());
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/welcome');
    expect(container.read(paymentLinkIntakeProvider).pendingLink, isNotNull);
    tester
        .widget<CustomEndpointSettingsPanel>(
          find.byType(CustomEndpointSettingsPanel),
        )
        .onClose!();
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/gift');
  });

  testWidgets('Gift entry resumes when Welcome transport becomes ready', (
    tester,
  ) async {
    final (container, router, incomingUris) = await pumpHost(
      tester,
      hasWallet: false,
      connecting: true,
    );
    incomingUris.emit(_paymentLink.toUri().toString());
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/welcome');
    (container.read(networkPrivacyProvider.notifier) as _WelcomePrivacy)
        .ready();
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/gift');
  });

  testWidgets('a Gift Card waits for protection and resumes after release', (
    tester,
  ) async {
    final (container, router, incomingUris) = await pumpHost(tester);
    final lease = container
        .read(externalActionGuardProvider.notifier)
        .tryProtect()!;
    incomingUris.emit(_paymentLink.toUri().toString());
    await tester.pumpAndSettle();
    expect(router.routerDelegate.currentConfiguration.uri.path, '/home');
    expect(container.read(paymentLinkIntakeProvider).pendingLink, isNotNull);
    lease.release();
    await tester.pumpAndSettle();
    expect(
      router.routerDelegate.currentConfiguration.uri.path,
      '/payment-links',
    );
  });

  testWidgets(
    'scheduled Gift Card navigation rechecks protection before going',
    (tester) async {
      final (container, router, _) = await pumpHost(tester);
      container
          .read(paymentLinkIntakeProvider.notifier)
          .receive(_paymentLink.toUri().toString());
      // Intake schedules navigation for the next frame. Persistence starts in
      // the same turn, before that callback runs.
      final lease = container
          .read(externalActionGuardProvider.notifier)
          .tryProtect()!;
      await tester.pumpAndSettle();
      expect(router.routerDelegate.currentConfiguration.uri.path, '/home');
      lease.release();
      await tester.pumpAndSettle();
      expect(
        router.routerDelegate.currentConfiguration.uri.path,
        '/payment-links',
      );
    },
  );

  testWidgets('one host routes each link kind to its own intake', (
    tester,
  ) async {
    final (container, router, incomingUris) = await pumpHost(tester);

    incomingUris.emit('zcash:u1recipient?amount=0.5');
    await tester.pumpAndSettle();

    expect(
      container.read(paymentRequestFlowProvider),
      isNotNull,
      reason: 'the zcash: link became a request card',
    );
    expect(
      container.read(paymentLinkIntakeProvider).pendingLink,
      isNull,
      reason: 'and it did not leak into the Gift Card queue',
    );
    expect(router.routerDelegate.currentConfiguration.uri.path, '/home');

    // Answer the card so the Gift Card is not deferred by it.
    container.read(paymentRequestFlowProvider.notifier).clear();
    await tester.pumpAndSettle();

    incomingUris.emit(_paymentLink.toUri().toString());
    await tester.pumpAndSettle();

    expect(
      container.read(paymentLinkIntakeProvider).pendingLink,
      isNotNull,
      reason: 'the https link became a queued Gift Card',
    );
    expect(
      container.read(paymentUriPrefillProvider),
      isNull,
      reason: 'and it never reached the ZIP-321 park',
    );
    expect(
      router.routerDelegate.currentConfiguration.uri.path,
      '/payment-links',
    );
  });

  testWidgets('a Gift Card waits for a presented request card and opens once '
      'it is answered', (tester) async {
    final (container, router, incomingUris) = await pumpHost(tester);

    incomingUris.emit('zcash:u1recipient?amount=0.5');
    await tester.pumpAndSettle();
    expect(container.read(paymentRequestFlowProvider), isNotNull);

    incomingUris.emit(_paymentLink.toUri().toString());
    await tester.pumpAndSettle();

    expect(
      router.routerDelegate.currentConfiguration.uri.path,
      '/home',
      reason: 'navigating now would unmount the card the user is answering',
    );
    expect(
      container.read(paymentLinkIntakeProvider).pendingLink,
      isNotNull,
      reason: 'the Gift Card waits, it is not dropped',
    );
    expect(
      find.text(IncomingLinkNotice.giftBusy.text(testL10n)),
      findsOneWidget,
    );

    // The user answers the card. The Gift Card is released by the same
    // listener that watches the card's own state.
    container.read(paymentRequestFlowProvider.notifier).clear();
    await tester.pumpAndSettle();

    expect(
      router.routerDelegate.currentConfiguration.uri.path,
      '/payment-links',
    );
  });

  testWidgets('an unknown link on the Vizor host is dropped without a word', (
    tester,
  ) async {
    final (container, router, incomingUris) = await pumpHost(tester);

    incomingUris.emit('https://link.vizor.cash/not-a-route#v1=secret');
    await tester.pumpAndSettle();

    expect(container.read(paymentRequestFlowProvider), isNull);
    expect(container.read(paymentUriPrefillProvider), isNull);
    expect(container.read(paymentLinkIntakeProvider).pendingLink, isNull);
    expect(router.routerDelegate.currentConfiguration.uri.path, '/home');
    // No ZIP-321 rejection sentence: the link never reached that parser.
    expect(find.textContaining('payment link'), findsNothing);
  });

  // The share sheet is a third way in on the same host. What it shares is
  // resolved into one of the two link kinds and then takes that kind's lane.
  testWidgets('a complete shared address becomes a request card for it', (
    tester,
  ) async {
    final (container, router, _) = await pumpHost(tester);

    sharedPayments.emit(const SharedText(_sharedAddress, seq: 1));
    await tester.pumpAndSettle();

    final flow = container.read(paymentRequestFlowProvider);
    expect(
      flow?.prefill.address,
      _sharedAddress,
      reason: 'the address went through the ZIP-321 lane as zcash:<address>',
    );
    expect(
      flow?.prefill.requestSource,
      PaymentRequestSource.pastedLink,
      reason: 'a share is reviewed like a pasted link, not re-scanned',
    );
    expect(router.routerDelegate.currentConfiguration.uri.path, '/home');
  });

  testWidgets('a complete shared URI preserves label, amount, and memo', (
    tester,
  ) async {
    final (container, _, _) = await pumpHost(tester);
    sharedPayments.emit(
      const SharedText(
        'zcash:$_sharedAddress?label=Coffee%20for%20two&amount=0.5&memo=aGk_',
        seq: 1,
      ),
    );
    await tester.pumpAndSettle();

    final prefill = container.read(paymentRequestFlowProvider)?.prefill;
    expect(prefill?.address, _sharedAddress);
    expect(prefill?.label, 'Coffee for two');
    expect(prefill?.amountText, '0.5');
    expect(prefill?.memoText, 'hi?');
  });

  for (final input in ['OS link', 'Android shared text', 'Android shared QR']) {
    testWidgets(
      'a batch from the $input is refused without replacing a request',
      (tester) async {
        const batch =
            'zcash:$_sharedAddress?amount=0.5'
            '&address.1=u1second&amount.1=1';
        final (container, router, incomingUris) = await pumpHost(
          tester,
          readQrCodes: (_) async => [batch],
        );

        void deliverBatch(int seq) {
          switch (input) {
            case 'OS link':
              incomingUris.emit(batch);
            case 'Android shared text':
              sharedPayments.emit(SharedText(batch, seq: seq));
            case 'Android shared QR':
              sharedPayments.emit(SharedImage('/cache/batch.png', seq: seq));
          }
        }

        deliverBatch(1);
        await tester.pumpAndSettle();
        expect(
          find.text(PaymentUriNotice.unsupported.text(testL10n)),
          findsOneWidget,
        );
        expect(container.read(paymentRequestFlowProvider), isNull);
        expect(container.read(paymentUriPrefillProvider), isNull);
        expect(router.state.uri.path, '/home');

        incomingUris.emit('zcash:$_sharedAddress?amount=0.75&memo=aGk_');
        await tester.pumpAndSettle();
        final current = container.read(paymentRequestFlowProvider);
        expect(current?.prefill.amountText, '0.75');
        expect(current?.prefill.memoText, 'hi?');

        deliverBatch(2);
        await tester.pumpAndSettle();
        expect(container.read(paymentRequestFlowProvider), same(current));
        expect(container.read(paymentUriPrefillProvider), isNull);
        expect(router.state.uri.path, '/home');
      },
    );
  }

  testWidgets('a shared URI with an unencoded label never opens a request', (
    tester,
  ) async {
    final (container, router, _) = await pumpHost(tester);
    sharedPayments.emit(
      const SharedText(
        'zcash:$_sharedAddress?label=Coffee for two&amount=0.5',
        seq: 1,
      ),
    );
    await tester.pumpAndSettle();

    expect(container.read(paymentRequestFlowProvider), isNull);
    expect(container.read(paymentUriPrefillProvider), isNull);
    expect(router.state.uri.path, '/home');
  });

  testWidgets('shared text without a payment is answered with a notice', (
    tester,
  ) async {
    final (container, _, _) = await pumpHost(tester);

    sharedPayments.emit(const SharedText('Hello world', seq: 1));
    await tester.pumpAndSettle();

    expect(container.read(paymentRequestFlowProvider), isNull);
    expect(container.read(paymentUriPrefillProvider), isNull);
    expect(
      find.text(SharedPaymentNotice.noPayment.text(testL10n)),
      findsOneWidget,
    );
  });

  // The runner numbers links and shares alike and announces a link's number
  // on the share channel, so the fake does what the runner would: the link
  // is announced there as well as delivered on its own channel.
  testWidgets('a link tapped while a shared image is still being read wins '
      'over the older share', (tester) async {
    final reading = Completer<List<String>>();
    final (container, _, incomingUris) = await pumpHost(
      tester,
      readQrCodes: (_) => reading.future,
    );

    sharedPayments.emit(const SharedImage('/cache/shared.png', seq: 1));
    await tester.pump();
    sharedPayments.emit(const SharedCaptured(seq: 2));
    incomingUris.emit('zcash:u1recipient?amount=0.5');
    await tester.pumpAndSettle();
    expect(
      container.read(paymentRequestFlowProvider)?.prefill.address,
      'u1recipient',
    );

    reading.complete(['zcash:$_sharedAddress?amount=1']);
    await tester.pumpAndSettle();

    expect(
      container.read(paymentRequestFlowProvider)?.prefill.address,
      'u1recipient',
      reason: 'the older share must not replace the newer link',
    );
  });

  testWidgets('a Gift Card read from a shared image still arrives when a '
      'newer link came first', (tester) async {
    final reading = Completer<List<String>>();
    final (container, _, incomingUris) = await pumpHost(
      tester,
      readQrCodes: (_) => reading.future,
    );

    sharedPayments.emit(const SharedImage('/cache/gift.png', seq: 1));
    await tester.pump();
    sharedPayments.emit(const SharedCaptured(seq: 2));
    incomingUris.emit('zcash:u1recipient?amount=0.5');
    await tester.pumpAndSettle();
    expect(container.read(paymentRequestFlowProvider), isNotNull);

    reading.complete([_paymentLink.toUri().toString()]);
    await tester.pumpAndSettle();

    expect(
      container.read(paymentLinkIntakeProvider).pendingLink,
      isNotNull,
      reason: 'Gift Cards queue; a newer payment does not discard one',
    );
    expect(
      container.read(paymentRequestFlowProvider)?.prefill.address,
      'u1recipient',
      reason: 'and the newer payment card is untouched',
    );
  });

  testWidgets('a shared Gift Card link reaches the Gift Card intake', (
    tester,
  ) async {
    final (container, router, _) = await pumpHost(tester);

    sharedPayments.emit(SharedText(_paymentLink.toUri().toString(), seq: 1));
    await tester.pumpAndSettle();

    expect(container.read(paymentLinkIntakeProvider).pendingLink, isNotNull);
    expect(
      container.read(paymentUriPrefillProvider),
      isNull,
      reason: 'the link never reached the ZIP-321 park',
    );
    expect(
      router.routerDelegate.currentConfiguration.uri.path,
      '/payment-links',
    );
  });
}

/// Shaped like a unified address, so the share intake hands it on; the
/// precheck fake above accepts any address, so it never reaches Rust.
const _sharedAddress =
    'u1qpzry9x8gf2tvdw0s3jn54khce6mua7lqpzry9x8gf2tvdw0s3jn54khce6mua7l';

class _FakeSharedPaymentService extends SharedPaymentService {
  final StreamController<List<SharedIntakeEvent>> _payloads =
      StreamController<List<SharedIntakeEvent>>.broadcast();

  @override
  Stream<List<SharedIntakeEvent>> get stream => _payloads.stream;

  @override
  Future<void> initialize() async {}

  /// One push from the runner holding just [event].
  void emit(SharedIntakeEvent event) => _payloads.add([event]);

  @override
  Future<void> dispose() async {
    await _payloads.close();
  }
}

class _FakeIncomingUriService extends IncomingUriService {
  final StreamController<String> _uris = StreamController<String>.broadcast();

  @override
  Stream<IncomingUriEvent> get events => uriStream.map(IncomingUriEvent.new);

  @override
  Stream<String> get uriStream => _uris.stream;

  @override
  Future<void> initialize() async {}

  void emit(String uri) => _uris.add(uri);

  @override
  Future<void> dispose() async {
    await _uris.close();
  }
}

final _paymentLink = VizorPaymentLink(
  network: 'main',
  address: 'u1giftcardaddress',
  amountZatoshi: BigInt.from(100000000),
  mnemonic: List.filled(24, 'abandon').join(' '),
  birthdayHeight: 3000000,
  label: 'Gift Card',
  createdAt: DateTime.utc(2026, 8, 28),
);

PaymentRequestPrecheck _readyPrecheck() => PaymentRequestPrecheck(
  readNetworkName: () => kZcashDefaultNetworkName,
  spendableIsAuthoritativeNow: () => true,
  validateAddress: ({required String address, required String network}) async =>
      rust_sync.AddressValidationResult(
        isValid: true,
        addressType: 'unified',
        wrongNetwork: false,
      ),
  proposeTransfer:
      ({
        required String accountUuid,
        required String sendFlowId,
        required String address,
        required String addressType,
        required BigInt amountZatoshi,
        String? memo,
        bool isPaymentRequest = false,
        String? requestedBy,
        BigInt? requestedAmountZatoshi,
      }) async => SendReviewArgs(
        proposalId: BigInt.one,
        sendFlowId: sendFlowId,
        proposalAccountUuid: accountUuid,
        address: address,
        addressType: addressType,
        amountZatoshi: amountZatoshi,
        feeZatoshi: BigInt.from(10000),
        needsSaplingParams: false,
        isPaymentRequest: isPaymentRequest,
      ),
  discardProposal:
      ({
        required BigInt proposalId,
        required String sendFlowId,
        required String logContext,
        required String accountUuid,
      }) async => true,
);

AppBootstrapState _unlockedBootstrapWithWallet(AccountState accountState) =>
    AppBootstrapState(
      initialLocation: '/home',
      initialAccountState: accountState,
      initialSyncSnapshot: AppSyncSnapshot.empty,
      network: 'main',
      rpcEndpointConfig: defaultRpcEndpointConfig('main'),
      themeMode: ThemeMode.dark,
      privacyModeEnabled: false,
      isPasswordConfigured: true,
      isUnlocked: true,
      passwordRotationRecoveryFailed: false,
    );

class _ControllableAccountNotifier extends AccountNotifier {
  _ControllableAccountNotifier(this._initial);

  final AccountState _initial;

  @override
  FutureOr<AccountState> build() => _initial;
}

class _WelcomePrivacy extends NetworkPrivacyNotifier {
  _WelcomePrivacy({required this.connecting});
  final bool connecting;

  @override
  NetworkPrivacyState build() => connecting
      ? const NetworkPrivacyState(
          torEnabled: true,
          status: NetworkPrivacyConnectionStatus.connecting,
        )
      : const NetworkPrivacyState.off();

  void ready() => state = const NetworkPrivacyState.off();
}

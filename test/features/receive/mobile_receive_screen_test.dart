@Tags(['mobile'])
library;

import 'package:zcash_wallet/src/features/settings/widgets/wallet_pir_server_settings.dart';
import 'package:zcash_wallet/src/providers/quantum_safe_discovery_provider.dart';

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/features/ledger/ledger_capability.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_account_scan_screen.dart'
    show kVaultQuantumSafeScanLocation;
import 'package:zcash_wallet/src/features/quantum_safe/quantum_safe_navigation.dart';
import 'package:zcash_wallet/src/core/layout/mobile/app_mobile_sheet.dart';
import 'package:zcash_wallet/src/core/navigation/mobile_exit_back_guard.dart';
import '../../support/app_test_fonts.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/profile_pictures.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_memo_sheet.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_toast.dart';
import 'package:zcash_wallet/src/features/receive/screens/mobile/mobile_receive_request_screen.dart';
import 'package:zcash_wallet/src/features/receive/screens/mobile/mobile_receive_screen.dart';
import 'package:zcash_wallet/src/features/receive/services/request_qr_export.dart';
import 'package:zcash_wallet/src/features/receive/widgets/receive_address_widgets.dart';
import 'package:zcash_wallet/src/features/receive/widgets/request/request_qr_surface.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/receive_address_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/providers/zec_price_change_provider.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import '../../support/test_l10n.dart';

import '../../fakes/fake_sync_notifier.dart';
import '../../fixtures/orchard_receive_address.dart';
import 'hardware_receive_cases.dart';
import 'receive_qr_bitmap_cases.dart';

const _shielded = 'u1tvg2412a23kshieldedaddressk64123hhq6d';
const _transparent = 't1aWwWwqk3jYGkZc7nLGuTvuM8hDywMZCo';
const _freshTransparent = 't1freshWwqk3jYGkZc7nLGuTvuM8hDywMZCo';

const _accountState = AccountState(
  accounts: [
    AccountInfo(
      uuid: 'account-1',
      name: 'Account Name',
      order: 0,
      profilePictureId: kDefaultProfilePictureId,
    ),
  ],
  activeAccountUuid: 'account-1',
  activeAddress: _shielded,
);

const _keystoneAccountState = AccountState(
  accounts: [
    AccountInfo(
      uuid: 'account-1',
      name: 'Keystone Vault',
      order: 0,
      isHardware: true,
      hardwareSignerKind: HardwareSignerKind.keystone,
    ),
  ],
  activeAccountUuid: 'account-1',
  activeAddress: _shielded,
);

const _ledgerAccountState = AccountState(
  accounts: [
    AccountInfo(
      uuid: 'account-1',
      name: 'Ledger Vault',
      order: 0,
      isHardware: true,
      hardwareSignerKind: HardwareSignerKind.ledger,
    ),
  ],
  activeAccountUuid: 'account-1',
  activeAddress: _shielded,
);

AppBootstrapState _bootstrap(AccountState accountState) => AppBootstrapState(
  initialLocation: '/receive',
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

const _pq = 'turegtest1qx8f9d2k7m2pq4vz6wl0n3h5s8t2c7r9y4e6u1a3j5g7b9d2k7m2xa0';

class _SwitchableAccounts extends AccountNotifier {
  @override
  AccountState build() => _accountState;

  void select(AccountState account) => state = AsyncData(account);
}

class _BonsaiAddress extends BonsaiReceiveAddressNotifier {
  _BonsaiAddress(super.accountUuid);
  @override
  AsyncValue<String> build() => const AsyncData(_pq);
}

class _FakeReceiveAddressService implements ReceiveAddressService {
  var renewals = 0;
  var transparentLoads = 0;
  var transparentAddress = _transparent;
  String? cachedTransparentAddress;

  @override
  String? getCachedTransparentAddress(String accountUuid) =>
      cachedTransparentAddress;

  @override
  Future<String> loadShieldedAddress({
    required String accountUuid,
    String? currentShieldedAddress,
  }) async => currentShieldedAddress ?? _shielded;

  @override
  Future<String> loadTransparentReceiveAddress({
    required String accountUuid,
  }) async {
    transparentLoads++;
    return transparentAddress;
  }

  @override
  Future<String> renewShieldedAddress({required String accountUuid}) async {
    renewals++;
    return orchardReceiveAddress;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RetryAddress extends BonsaiReceiveAddressNotifier {
  _RetryAddress(this.load) : super('account-1');
  final AsyncValue<String> Function() load;
  @override
  AsyncValue<String> build() => load();
}

class _PendingReceiveAddressService extends _FakeReceiveAddressService {
  final shielded = Completer<String>();
  final transparent = Completer<String>();

  @override
  Future<String> loadShieldedAddress({
    required String accountUuid,
    String? currentShieldedAddress,
  }) => shielded.future;

  @override
  Future<String> loadTransparentReceiveAddress({required String accountUuid}) {
    transparentLoads++;
    return transparent.future;
  }
}

/// The QR placeholder spinner animates indefinitely, so pumpAndSettle
/// would time out; settle with bounded pumps instead.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _pumpReceive(
  WidgetTester tester,
  _FakeReceiveAddressService service, {
  List<Override> extraOverrides = const [],
  AccountState accountState = _accountState,
}) async {
  // The test-only Ahem font renders every glyph as a full-width square,
  // so the longest share label needs ~520px here; real fonts fit a
  // 393pt phone comfortably.
  tester.view.physicalSize = const Size(520, 932);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    _app(service, extraOverrides: extraOverrides, accountState: accountState),
  );
  await _settle(tester);
}

class _HardwareReceiveService extends ReceiveAddressService {
  _HardwareReceiveService(super.ref);

  @override
  Future<String> loadTransparentReceiveAddress({
    required String accountUuid,
  }) async => _transparent;
}

Widget _app(
  _FakeReceiveAddressService? service, {
  FakeSyncNotifier? sync,
  List<Override> extraOverrides = const [],
  AccountState accountState = _accountState,
}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(_bootstrap(accountState)),
      syncProvider.overrideWith(() => sync ?? FakeSyncNotifier(SyncState())),
      if (service == null)
        receiveAddressServiceProvider.overrideWith(_HardwareReceiveService.new)
      else
        receiveAddressServiceProvider.overrideWithValue(service),
      ...extraOverrides,
    ],
    child: MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      builder: (_, child) => AppTheme(data: AppThemeData.dark, child: child!),
      routerConfig: GoRouter(
        initialLocation: '/receive',
        routes: [
          GoRoute(path: '/home', builder: (_, _) => const Text('Wallet home')),
          GoRoute(
            path: '/receive',
            builder: (_, _) => const MobileReceiveScreen(),
          ),
          GoRoute(
            path: Uri.parse(kVaultQuantumSafeScanLocation).path,
            builder: (_, state) => Text(state.uri.toString()),
          ),
          GoRoute(
            path: kQuantumSafeHowItWorksRoute,
            builder: (_, _) => const Text('Vault help'),
          ),
          GoRoute(
            path: '/settings',
            builder: (_, _) => const Text('Settings screen'),
          ),
          GoRoute(
            path: kReceiveRequestPath,
            builder: (_, state) => MobileReceiveRequestScreen(
              target: state.extra! as ReceiveRequestTarget,
            ),
          ),
        ],
      ),
    ),
  );
}

/// A price the test can move after the request was created.
class _PriceNotifier extends Notifier<double?> {
  @override
  double? build() => 70;

  void set(double? value) => state = value;
}

final _priceProvider = NotifierProvider<_PriceNotifier, double?>(
  _PriceNotifier.new,
);

void main() {
  registerReceiveQrBitmapTests();
  registerHardwareReceiveTests((tester, ledger, address) async {
    await _pumpReceive(
      tester,
      _FakeReceiveAddressService(),
      accountState: ledger ? _ledgerAccountState : _keystoneAccountState,
      extraOverrides: [
        quantumSafeReceiveAvailableProvider.overrideWithValue(true),
        address,
      ],
    );
    tester.view.physicalSize = const Size(393, 852);
  });

  testWidgets('Vault key help scans only after Open camera', (tester) async {
    await loadAppTestFonts();
    await _pumpReceive(
      tester,
      _FakeReceiveAddressService(),
      accountState: const AccountState(
        accounts: [
          AccountInfo(
            uuid: 'account-1',
            name: 'Vault account',
            order: 0,
            isHardware: true,
            hardwareSignerKind: HardwareSignerKind.vault,
            zip32AccountIndex: 0,
          ),
        ],
        activeAccountUuid: 'account-1',
        activeAddress: _shielded,
      ),
      extraOverrides: [
        quantumSafeReceiveAvailableProvider.overrideWithValue(true),
        bonsaiReceiveAddressProvider.overrideWith2(
          (_) => _RetryAddress(
            () => const AsyncError(
              VaultQuantumSafeKeyRequired(),
              StackTrace.empty,
            ),
          ),
        ),
      ],
    );
    tester.view.physicalSize = const Size(393, 852);
    await tester.tap(find.text('Transparent'));
    await _settle(tester);
    final share = find.text(testL10n.receiveVaultShareKeys);
    final sheet = find.byType(MobileModalScaffold);
    final scan = find.text(kVaultQuantumSafeScanLocation);
    await tester.tap(share);
    await _settle(tester);
    expect(sheet, findsOneWidget);
    expect(find.text('Share your Vizor Vault public key'), findsOneWidget);
    expect(find.text(testL10n.receiveVaultShowQr), findsOneWidget);
    expect(
      find.textContaining('Connect Vizor Wallet', findRichText: true),
      findsOneWidget,
    );
    expect(find.text(testL10n.receiveVaultScanWithVizor), findsOneWidget);
    expect(scan, findsNothing);

    await tester.tap(find.bySemanticsLabel(testL10n.commonClose));
    await _settle(tester);
    expect(sheet, findsNothing);
    expect(scan, findsNothing);

    await tester.tap(share);
    await _settle(tester);
    await tester.tap(find.text(testL10n.receiveVaultOpenCamera));
    await _settle(tester);
    expect(sheet, findsNothing);
    expect(scan, findsOneWidget);
  });

  for (final pool in ['shielded', 'post-quantum', 'legacy']) {
    testWidgets(
      'NU8 options share the selected $pool address and open its help',
      (tester) async {
        await loadAppTestFonts();
        const channel = MethodChannel('dev.fluttercommunity.plus/share');
        final messenger = tester.binding.defaultBinaryMessenger;
        final shared = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'share');
          shared.add(call.arguments['text'] as String);
          return 'shared';
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await _pumpReceive(
          tester,
          _FakeReceiveAddressService(),
          extraOverrides: [
            quantumSafeReceiveAvailableProvider.overrideWithValue(true),
            bonsaiReceiveAddressProvider.overrideWith2(_BonsaiAddress.new),
          ],
        );
        if (pool != 'shielded') {
          await tester.tap(find.text('Transparent'));
          await _settle(tester);
        }
        if (pool == 'legacy') {
          await tester.tap(find.text('Legacy'));
          await _settle(tester);
        }
        await _openAddressOptions(tester);
        expect(find.byType(MobileModalScaffold), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('receive_share_button')));
        await _settle(tester);
        await _settle(tester);
        expect(shared, [
          switch (pool) {
            'shielded' => _shielded,
            'legacy' => _transparent,
            _ => _pq,
          },
        ]);
        await _openAddressOptions(tester);
        await tester.tap(find.byKey(const ValueKey('receive_about_button')));
        await _settle(tester);
        await _settle(tester);
        expect(
          find.text(switch (pool) {
            'shielded' => 'Shielded address',
            'legacy' => 'Transparent address',
            _ => 'Vault help',
          }),
          findsOneWidget,
        );
      },
    );
  }
  testWidgets('cached addresses remain copyable while both reads are pending', (
    tester,
  ) async {
    final copied = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final service = _PendingReceiveAddressService()
      ..cachedTransparentAddress = _transparent;
    await _pumpReceive(tester, service);
    expect(
      service.transparentLoads,
      1,
      reason: 'Legacy prefetch does not wait for Shielded',
    );
    final copy = find.byKey(const ValueKey('mobile_receive_copy'));
    final copyState = tester.state(copy);
    expect(tester.widget<AppButton>(copy).onPressed, isNotNull);
    await tester.tap(copy);
    await tester.pump();
    expect(copied.last, _shielded);
    await tester.tap(find.text('Transparent'));
    await tester.pump();
    expect(tester.state(copy), same(copyState));
    expect(tester.widget<AppButton>(copy).onPressed, isNotNull);
    await tester.tap(copy);
    await tester.pump();
    expect(copied.last, _transparent);
    service.transparent.complete(_freshTransparent);
    service.shielded.complete(_shielded);
    await _settle(tester);
    await tester.tap(copy);
    await tester.pump();
    expect(copied.last, _freshTransparent);
  });

  testWidgets('an uncached selected address cannot be copied until ready', (
    tester,
  ) async {
    final service = _PendingReceiveAddressService();
    await _pumpReceive(tester, service);
    await tester.tap(find.text('Transparent'));
    await tester.pump();
    final copy = find.byKey(const ValueKey('mobile_receive_copy'));
    expect(tester.widget<AppButton>(copy).onPressed, isNull);
    service.transparent.complete(_freshTransparent);
    service.shielded.complete(_shielded);
    await _settle(tester);
    expect(tester.widget<AppButton>(copy).onPressed, isNotNull);
    expect(
      tester
          .widget<ReceiveAddressLine>(find.byType(ReceiveAddressLine))
          .address,
      _freshTransparent,
    );
  });

  testWidgets('failed entry refreshes retain cached receive addresses', (
    tester,
  ) async {
    final service = _PendingReceiveAddressService()
      ..cachedTransparentAddress = _transparent;
    await _pumpReceive(tester, service);
    service.shielded.completeError(StateError('offline'));
    service.transparent.completeError(StateError('offline'));
    await tester.pump();
    final copy = find.byKey(const ValueKey('mobile_receive_copy'));
    expect(tester.widget<AppButton>(copy).onPressed, isNotNull);
    expect(
      tester
          .widget<ReceiveAddressLine>(find.byType(ReceiveAddressLine))
          .address,
      _shielded,
    );
    await tester.tap(find.text('Transparent'));
    await tester.pump();
    expect(tester.widget<AppButton>(copy).onPressed, isNotNull);
    expect(
      tester
          .widget<ReceiveAddressLine>(find.byType(ReceiveAddressLine))
          .address,
      _transparent,
    );
  });
  for (final pending in [false, true]) {
    testWidgets(
      'Ledger PQ receive distinguishes sync from first setup (pending=$pending)',
      (tester) async {
        await loadAppTestFonts();
        await _pumpReceive(
          tester,
          _FakeReceiveAddressService(),
          accountState: _ledgerAccountState,
          extraOverrides: [
            quantumSafeReceiveAvailableProvider.overrideWithValue(true),
            bonsaiReceiveAddressProvider.overrideWith2(
              (id) => _RetryAddress(
                () => AsyncError(
                  pending
                      ? const HardwareAddressSyncPending()
                      : const HardwareAddressPreparationRequired(),
                  StackTrace.current,
                ),
              ),
            ),
          ],
        );
        tester.view.physicalSize = const Size(375, 812);
        await _settle(tester);
        final message = find.text(
          pending
              ? testL10n.receiveSyncingAddress
              : testL10n.receivePrepareLedgerBody,
        );
        expect(message, findsNothing);
        await tester.tap(find.text('Transparent'));
        await _settle(tester);
        expect(message, findsOneWidget);
        if (!pending) {
          final prepare = find.byKey(
            const ValueKey('receive_prepare_ledger_address'),
          );
          expect(tester.getSize(prepare), const Size(192, 44));
          expect(tester.widget<AppButton>(prepare).leading, isNull);
          expect(
            find.byWidgetPredicate(
              (w) => w is AppIcon && w.name == AppIcons.ledger && w.size == 52,
            ),
            findsOneWidget,
          );
          expect(find.byKey(const ValueKey('receive_options')), findsNothing);
        }
        expect(find.text(testL10n.keystoneBonsaiAddressBody), findsNothing);
        expect(find.text(testL10n.commonRetry), findsNothing);
        expect(
          find
              .byKey(const ValueKey('receive_prepare_ledger_address'))
              .hitTestable(),
          findsOneWidget,
        );
        expect(find.text(testL10n.keystoneBonsaiKeysTitle), findsNothing);
        expect(find.text(testL10n.receiveAddressLoadFailed), findsNothing);
        await tester.tap(
          find.byKey(const ValueKey('receive_transparent_kind_legacy')),
        );
        await _settle(tester);
        expect(message, findsNothing);
      },
    );
  }
  testWidgets(
    'Keystone lookup failure offers details and retries without setup',
    (tester) async {
      await loadAppTestFonts();
      var reads = 0;
      await _pumpReceive(
        tester,
        _FakeReceiveAddressService(),
        accountState: _keystoneAccountState,
        extraOverrides: [
          quantumSafeReceiveAvailableProvider.overrideWithValue(true),
          bonsaiReceiveAddressProvider.overrideWith2(
            (id) => _RetryAddress(
              () => ++reads == 1
                  ? AsyncError(StateError('lookup failed'), StackTrace.current)
                  : const AsyncData(_pq),
            ),
          ),
        ],
      );
      await tester.tap(find.text('Transparent'));
      await _settle(tester);
      expect(find.text(testL10n.receiveHardwareErrorTitle), findsOneWidget);
      expect(find.text(testL10n.receiveHardwareRetryHint), findsOneWidget);
      expect(find.text(testL10n.keystoneBonsaiShare), findsNothing);
      expect(find.byKey(const ValueKey('receive_key_help')), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('untranslated_details_button')),
      );
      await _settle(tester);
      final details = find.byKey(const ValueKey('untranslated_details_text'));
      expect(
        tester.widget<SelectableText>(details).data,
        contains('lookup failed'),
      );
      Navigator.of(tester.element(details)).pop();
      await _settle(tester);
      expect(reads, 1);
      await tester.tap(find.text(testL10n.commonRetry));
      await _settle(tester);
      expect(reads, 2);
      expect(find.byKey(const ValueKey('mobile_receive_copy')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('receive_hardware_placeholder')),
        findsNothing,
      );
    },
  );

  testWidgets('Ledger Receive offers retry after an app update', (
    tester,
  ) async {
    await loadAppTestFonts();
    await _pumpReceive(
      tester,
      _FakeReceiveAddressService(),
      accountState: _ledgerAccountState,
      extraOverrides: [
        quantumSafeReceiveAvailableProvider.overrideWithValue(true),
        bonsaiReceiveAddressProvider.overrideWith2(
          (id) => _RetryAddress(
            () => AsyncError(
              const LedgerBonsaiUpdateRequired(),
              StackTrace.current,
            ),
          ),
        ),
      ],
    );
    tester.view.physicalSize = const Size(375, 812);
    await tester.tap(find.text('Transparent'));
    await _settle(tester);
    expect(find.text(testL10n.ledgerBonsaiUpdateRequired), findsOneWidget);
    expect(
      find
          .byKey(const ValueKey('receive_quantum_safe_ledger_retry'))
          .hitTestable(),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('mobile_receive_copy')), findsNothing);
  });

  testWidgets(
    'Ledger Retry reads the cached address again after a read error',
    (tester) async {
      var ready = false;
      await _pumpReceive(
        tester,
        _FakeReceiveAddressService(),
        accountState: _ledgerAccountState,
        extraOverrides: [
          quantumSafeReceiveAvailableProvider.overrideWithValue(true),
          bonsaiReceiveAddressProvider.overrideWith2(
            (id) => _RetryAddress(
              () => ready
                  ? const AsyncData(_pq)
                  : AsyncError(
                      StateError('address unavailable'),
                      StackTrace.current,
                    ),
            ),
          ),
        ],
      );
      await tester.tap(find.text('Transparent'));
      await _settle(tester);
      expect(
        find
            .byKey(const ValueKey('receive_quantum_safe_ledger_retry'))
            .hitTestable(),
        findsOneWidget,
      );
      expect(find.text(testL10n.receiveHardwareErrorTitle), findsOneWidget);
      expect(find.text(testL10n.receivePrepareAddress), findsNothing);
      ready = true;
      await tester.tap(
        find.byKey(const ValueKey('receive_quantum_safe_ledger_retry')),
      );
      await _settle(tester);
      expect(find.byKey(const ValueKey('mobile_receive_copy')), findsOneWidget);
      expect(find.text(testL10n.receiveHardwareErrorTitle), findsNothing);
    },
  );
  for (final size in [const Size(320, 568), const Size(393, 852)]) {
    testWidgets('Keystone aligns Share with Copy on $size', (tester) async {
      await loadAppTestFonts();
      var ready = false;
      await _pumpReceive(
        tester,
        _FakeReceiveAddressService(),
        accountState: _keystoneAccountState,
        extraOverrides: [
          quantumSafeReceiveAvailableProvider.overrideWithValue(true),
          bonsaiReceiveAddressProvider.overrideWith2(
            (id) => _RetryAddress(
              () => ready
                  ? const AsyncData('turegtest1recovered')
                  : AsyncError(
                      const KeystoneBonsaiKeysNeeded(),
                      StackTrace.current,
                    ),
            ),
          ),
        ],
      );
      tester.view.physicalSize = size;
      await _settle(tester);
      final copy = find.byKey(const ValueKey('mobile_receive_copy'));
      final bounds = tester.getRect(copy);
      expect(copy.hitTestable(), findsOneWidget);
      expect(bounds.bottom, lessThanOrEqualTo(size.height));
      final share = find.text(testL10n.keystoneBonsaiShare);
      expect(share, findsNothing);
      await tester.tap(find.text('Transparent'));
      await _settle(tester);
      expect(share.hitTestable(), findsOneWidget);
      final button = find.ancestor(of: share, matching: find.byType(AppButton));
      expect(tester.getSize(button), bounds.size);
      expect(tester.getRect(button), bounds);
      expect(
        find.byKey(const ValueKey('receive_key_help')).hitTestable(),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('receive_options')), findsNothing);
      expect(copy, findsNothing);
      expect(find.text(testL10n.commonRetry), findsNothing);
      expect(find.text(testL10n.receiveAddressLoadFailed), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('receive_transparent_kind_legacy')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.getRect(copy), bounds);
      expect(find.byKey(const ValueKey('receive_options')), findsOneWidget);
      await _settle(tester);
      expect(share, findsNothing);
      expect(tester.getRect(copy), bounds);
      await tester.tap(
        find.byKey(const ValueKey('receive_transparent_kind_quantum_safe')),
      );
      await _settle(tester);
      ready = true;
      ProviderScope.containerOf(
        tester.element(share),
        listen: false,
      ).invalidate(bonsaiReceiveAddressProvider('account-1'));
      await _settle(tester);
      expect(share, findsNothing);
      expect(tester.getRect(copy), bounds);
    });
  }
  for (final (label, accountState) in [
    ('software', _accountState),
    ('Keystone', _keystoneAccountState),
    ('Ledger', _ledgerAccountState),
  ]) {
    testWidgets(
      'a private query server that is only slow is not called failed ($label)',
      (tester) async {
        await _pumpReceive(
          tester,
          _FakeReceiveAddressService(),
          accountState: accountState,
          extraOverrides: [
            quantumSafeReceiveAvailableProvider.overrideWithValue(true),
            bonsaiReceiveAddressProvider('account-1').overrideWith(
              () => _PrivateServerFailed(
                'account-1',
                'private post-quantum discovery is still catching up',
              ),
            ),
          ],
        );
        await tester.tap(find.text('Transparent'));
        await _settle(tester);
        expect(
          find.text(testL10n.receivePostQuantumServerSlowBody),
          findsOneWidget,
        );
        expect(
          find.text(testL10n.receivePostQuantumServerFailedBody),
          findsNothing,
        );
        for (final action in ['retry', 'change']) {
          expect(
            find.byKey(ValueKey('receive_private_server_$action')),
            findsOneWidget,
          );
        }
      },
    );
  }
  for (final (label, accountState) in [
    ('software', _accountState),
    ('Keystone', _keystoneAccountState),
    ('Ledger', _ledgerAccountState),
  ]) {
    testWidgets(
      'a failed private query server offers a retry and other servers ($label)',
      (tester) async {
        final notifier = _PrivateServerFailed('account-1');
        await _pumpReceive(
          tester,
          _FakeReceiveAddressService(),
          accountState: accountState,
          extraOverrides: [
            quantumSafeReceiveAvailableProvider.overrideWithValue(true),
            bonsaiReceiveAddressProvider(
              'account-1',
            ).overrideWith(() => notifier),
          ],
        );
        await tester.tap(find.text('Transparent'));
        await _settle(tester);
        expect(
          find.text(testL10n.receivePostQuantumServerFailedTitle),
          findsOneWidget,
        );
        expect(find.text(testL10n.receiveAddressLoadFailed), findsNothing);
        expect(find.text(testL10n.commonRetry), findsNothing);
        expect(find.text(testL10n.commonShowDetails), findsNothing);
        final retry = find.byKey(
          const ValueKey('receive_private_server_retry'),
        );
        await tester.ensureVisible(retry);
        await _settle(tester);
        await tester.tap(retry);
        await _settle(tester);
        expect(notifier.retries, 1);
        final change = find.byKey(
          const ValueKey('receive_private_server_change'),
        );
        await tester.ensureVisible(change);
        await _settle(tester);
        await tester.tap(change);
        await _settle(tester);
        final servers = find.byType(WalletPirServerSettings);
        expect(servers, findsOneWidget);
        // The new server is asked as soon as the list closes.
        Navigator.of(tester.element(servers)).pop();
        await _settle(tester);
        expect(notifier.retries, 2);
      },
    );
  }
  testWidgets('PQ errors stay on the PQ tab and retry reloads its address', (
    tester,
  ) async {
    var attempts = 0;
    await _pumpReceive(
      tester,
      _FakeReceiveAddressService(),
      extraOverrides: [
        quantumSafeReceiveAvailableProvider.overrideWithValue(true),
        bonsaiReceiveAddressProvider('account-1').overrideWith(
          () => _RetryAddress(
            () => ++attempts == 1
                ? AsyncError(StateError('offline'), StackTrace.current)
                : const AsyncData('turegtest1recovered'),
          ),
        ),
      ],
    );
    final error = find.text(testL10n.receiveAddressLoadFailed);
    final retry = find.text(testL10n.commonRetry);
    expect(find.bySemanticsLabel('Copy shielded address'), findsOneWidget);
    expect(error, findsNothing);
    expect(retry, findsNothing);
    await tester.tap(find.text('Transparent'));
    await _settle(tester);
    expect(error, findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('receive_transparent_kind_legacy')),
    );
    await _settle(tester);
    expect(error, findsNothing);
    expect(retry, findsNothing);
    expect(
      tester
          .widget<ReceiveAddressLine>(find.byType(ReceiveAddressLine))
          .address,
      _transparent,
    );
    await tester.tap(
      find.byKey(const ValueKey('receive_transparent_kind_quantum_safe')),
    );
    await _settle(tester);
    expect(error, findsOneWidget);
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await _settle(tester);
    expect(attempts, 2);
    expect(error, findsNothing);
    expect(retry, findsNothing);
    expect(
      tester
          .widget<ReceiveAddressLine>(find.byType(ReceiveAddressLine))
          .address,
      'turegtest1recovered',
    );
  });

  testWidgets('shows Shielded by default with copy and the address options', (
    tester,
  ) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());
    expect(find.text('Receive ZEC'), findsOneWidget);
    expect(find.text('Account Name'), findsOneWidget);
    expect(find.bySemanticsLabel('Copy shielded address'), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('receive_address_type_tabs'))),
      const Size(284, 44),
    );
    expect(find.byKey(const ValueKey('receive_options')), findsOneWidget);
    await _openAddressOptions(tester);
    expect(find.text('Share shielded address'), findsOneWidget);
    expect(find.text('Request Shielded ZEC'), findsOneWidget);
    expect(find.text('About Shielded address'), findsOneWidget);
  });

  testWidgets('the selected address stays visible while the cards slide', (
    tester,
  ) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());
    await tester.tap(find.text('Transparent'));
    await tester.pump();
    for (final elapsed in [33, 33, 300]) {
      await tester.pump(Duration(milliseconds: elapsed));
      final line = find.byType(ReceiveAddressLine);
      expect(line, findsOneWidget);
      expect(
        find.byKey(const ValueKey('mobile_receive_address_line_transparent')),
        findsOneWidget,
      );
      expect(
        find.ancestor(of: line, matching: find.byType(Opacity)),
        findsNothing,
      );
      expect(tester.widget<ReceiveAddressLine>(line).address, _transparent);
    }
  });

  testWidgets('switching to Transparent updates address and copy semantics', (
    tester,
  ) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());
    await tester.tap(find.text('Transparent'));
    await _settle(tester);
    expect(find.bySemanticsLabel('Copy transparent address'), findsOneWidget);
    expect(
      find.textContaining(_transparent.substring(0, 13), findRichText: true),
      findsOneWidget,
    );
    expect(
      tester
          .widget<ReceiveAddressLine>(find.byType(ReceiveAddressLine))
          .scaleToFit,
      isTrue,
    );
  });

  testWidgets('slides the codes apart and out past the content edge', (
    tester,
  ) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());

    expect(
      tester.widget<PageView>(find.byType(PageView)).clipBehavior,
      Clip.none,
    );
    await tester.tap(find.text('Transparent'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));

    Rect card(String pool) => tester.getRect(
      find.descendant(
        of: find.byKey(
          ValueKey('mobile_receive_qr_$pool'),
          skipOffstage: false,
        ),
        matching: find.byType(ReceiveQrSurface, skipOffstage: false),
      ),
    );
    final shielded = card('shielded');
    final transparent = card('transparent');
    expect(shielded.right, lessThan(transparent.left));
    expect(transparent.left - shielded.right, greaterThan(AppSpacing.md));

    await _settle(tester);
    expect(card('transparent').center.dx, moreOrLessEquals(260, epsilon: 1));
  });

  testWidgets('updates hidden transparent address after sync completes', (
    tester,
  ) async {
    final service = _FakeReceiveAddressService();
    await _pumpReceive(tester, service);

    expect(
      find.textContaining(_shielded.substring(0, 13), findRichText: true),
      findsOneWidget,
    );
    expect(service.transparentLoads, 1);

    service.transparentAddress = _freshTransparent;
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MobileReceiveScreen)),
      listen: false,
    );
    final syncNotifier =
        container.read(syncProvider.notifier) as FakeSyncNotifier;
    syncNotifier.emit(
      SyncState(
        accountUuid: _accountState.activeAccountUuid,
        hasAccountScopedData: true,
        lastSyncCompletedAt: DateTime.utc(2026, 6, 24, 12),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(service.transparentLoads, 2);

    await tester.tap(find.text('Transparent'));
    await _settle(tester);

    expect(
      find.textContaining(
        _freshTransparent.substring(0, 13),
        findRichText: true,
      ),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel('Copy transparent address'), findsOneWidget);
  });

  testWidgets('updates hidden transparent address after sync fails', (
    tester,
  ) async {
    final service = _FakeReceiveAddressService();
    await _pumpReceive(tester, service);

    expect(
      find.textContaining(_shielded.substring(0, 13), findRichText: true),
      findsOneWidget,
    );
    expect(service.transparentLoads, 1);

    service.transparentAddress = _freshTransparent;
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MobileReceiveScreen)),
      listen: false,
    );
    final syncNotifier =
        container.read(syncProvider.notifier) as FakeSyncNotifier;
    syncNotifier.emit(
      SyncState(
        accountUuid: _accountState.activeAccountUuid,
        hasAccountScopedData: true,
        lastSyncFailedAt: DateTime.utc(2026, 6, 24, 12),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(service.transparentLoads, 2);

    await tester.tap(find.text('Transparent'));
    await _settle(tester);

    expect(
      find.textContaining(
        _freshTransparent.substring(0, 13),
        findRichText: true,
      ),
      findsOneWidget,
    );
  });

  testWidgets('updates hidden transparent address after sync stops', (
    tester,
  ) async {
    final service = _FakeReceiveAddressService();
    await _pumpReceive(tester, service);

    expect(
      find.textContaining(_shielded.substring(0, 13), findRichText: true),
      findsOneWidget,
    );
    expect(service.transparentLoads, 1);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(MobileReceiveScreen)),
      listen: false,
    );
    final syncNotifier =
        container.read(syncProvider.notifier) as FakeSyncNotifier;
    syncNotifier.emit(
      SyncState(
        accountUuid: _accountState.activeAccountUuid,
        hasAccountScopedData: true,
        isSyncing: true,
      ),
    );
    await tester.pump();

    service.transparentAddress = _freshTransparent;
    syncNotifier.emit(
      SyncState(
        accountUuid: _accountState.activeAccountUuid,
        hasAccountScopedData: true,
        isSyncing: false,
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(service.transparentLoads, 2);

    await tester.tap(find.text('Transparent'));
    await _settle(tester);

    expect(
      find.textContaining(
        _freshTransparent.substring(0, 13),
        findRichText: true,
      ),
      findsOneWidget,
    );
  });

  testWidgets('swipes between shielded and transparent receive codes', (
    tester,
  ) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());

    await tester.drag(
      find.byKey(const ValueKey('mobile_receive_qr_pager')),
      const Offset(-320, 0),
    );
    await _settle(tester);

    expect(find.byKey(const ValueKey('receive_options')), findsOneWidget);
    expect(find.bySemanticsLabel('Copy transparent address'), findsOneWidget);

    await tester.drag(
      find.byKey(const ValueKey('mobile_receive_qr_pager')),
      const Offset(320, 0),
    );
    await _settle(tester);

    expect(find.byKey(const ValueKey('receive_options')), findsOneWidget);
    expect(find.bySemanticsLabel('Copy shielded address'), findsOneWidget);
  });

  testWidgets('the pool chip follows the pager mid-swipe', (tester) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());
    final chip = find.byKey(
      const ValueKey('receive_address_type_tabs_indicator'),
    );
    final start = tester.getRect(chip).left;
    // Labels are recoloured by the chip's position rather than per tab.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('receive_address_type_tabs')),
        matching: find.byType(ShaderMask),
      ),
      findsOneWidget,
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('mobile_receive_qr_pager'))),
    );
    await gesture.moveBy(const Offset(-40, 0));
    await gesture.moveBy(const Offset(-80, 0));
    await tester.pump();
    final midway = tester.getRect(chip).left;

    await gesture.moveBy(const Offset(-200, 0));
    await gesture.up();
    await _settle(tester);
    final end = tester.getRect(chip).left;

    expect(midway, greaterThan(start + 1));
    expect(midway, lessThan(end - 1));
    expect(find.bySemanticsLabel('Copy transparent address'), findsOneWidget);
  });

  testWidgets('draws a scan-first QR for Keystone accounts', (tester) async {
    await _pumpReceive(
      tester,
      _FakeReceiveAddressService(),
      accountState: _keystoneAccountState,
    );

    expect(
      tester
          .widget<ReceiveQrSurface>(find.byType(ReceiveQrSurface))
          .scanOptimized,
      isTrue,
    );
  });

  testWidgets('keeps the dot QR for software accounts', (tester) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());

    expect(
      tester
          .widget<ReceiveQrSurface>(find.byType(ReceiveQrSurface))
          .scanOptimized,
      isFalse,
    );
  });

  testWidgets('renew requests a fresh shielded address', (tester) async {
    final service = _FakeReceiveAddressService();
    await _pumpReceive(tester, service);

    await tester.tap(find.bySemanticsLabel('Generate new shielded address'));
    await _settle(tester);

    expect(service.renewals, 1);
    expect(
      find.textContaining('u1ddnjsdcpm36', findRichText: true),
      findsOneWidget,
    );
    expect(
      tester.widget<ReceiveQrSurface>(find.byType(ReceiveQrSurface)).address,
      orchardReceiveAddress,
    );
  });

  testWidgets('copy puts the selected address on the clipboard', (
    tester,
  ) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await _pumpReceive(tester, _FakeReceiveAddressService());

    await tester.tap(find.bySemanticsLabel('Copy shielded address'));
    await _settle(tester);

    expect(copied, [_shielded]);
    expect(find.text('Address copied'), findsOneWidget);
  });

  testWidgets('the help icon opens the explainer for the selected pool', (
    tester,
  ) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());

    await _openAddressOptions(tester);
    await tester.tap(find.byKey(const ValueKey('receive_about_button')));
    await _settle(tester);
    await _settle(tester);
    expect(find.text('Shielded address'), findsOneWidget);
    expect(find.text('Strong privacy by default.'), findsOneWidget);
    // The mobile explainer adapts the renew bullet to touch.
    expect(
      find.textContaining('tap the renew button', findRichText: true),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('receive_address_info_close')));
    await _settle(tester);
    expect(find.text('Strong privacy by default.'), findsNothing);

    await tester.tap(find.text('Transparent'));
    await _settle(tester);
    await _openAddressOptions(tester);
    await tester.tap(find.byKey(const ValueKey('receive_about_button')));
    await _settle(tester);
    await _settle(tester);
    expect(find.text('Transparent address'), findsOneWidget);
    expect(find.text('Publicly visible'), findsOneWidget);
    expect(
      find.textContaining('publicly visible on-chain', findRichText: true),
      findsOneWidget,
    );
    expect(
      find.textContaining(
        'next transparent address will automatically change',
        findRichText: true,
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining(
        'Vizor will guide you to shield the balance',
        findRichText: true,
      ),
      findsOneWidget,
    );
    // The explainer uses the filled shield, as does the shielded pool tab.
    expect(
      find.byWidgetPredicate(
        (widget) => widget is AppIcon && widget.name == AppIcons.shieldKeyhole,
      ),
      findsAtLeastNWidgets(1),
    );
    expect(
      find.byWidgetPredicate(
        (widget) => widget is AppIcon && widget.name == AppIcons.renew,
      ),
      findsAtLeastNWidgets(1),
    );
  });

  for (final systemBack in [false, true]) {
    final action = systemBack ? 'system Back' : 'the back button';
    testWidgets('root Receive returns home via $action', (tester) async {
      await _pumpReceive(tester, _FakeReceiveAddressService());
      final router = GoRouter.of(
        tester.element(find.byType(MobileReceiveScreen)),
      );
      expect(router.canPop(), isFalse);

      if (systemBack) {
        await tester.binding.handlePopRoute();
      } else {
        await tester.tap(find.bySemanticsLabel('Back'));
      }
      await _settle(tester);

      expect(find.text('Wallet home'), findsOneWidget);
      expect(find.byType(MobileReceiveScreen), findsNothing);
    });
  }

  testWidgets('pushed Receive returns to the previous route', (tester) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());
    final router = GoRouter.of(
      tester.element(find.byType(MobileReceiveScreen)),
    );
    router.go('/settings');
    await _settle(tester);
    unawaited(router.push<void>('/receive'));
    await _settle(tester);
    expect(router.canPop(), isTrue);

    await tester.tap(find.bySemanticsLabel('Back'));
    await _settle(tester);

    expect(find.text('Settings screen'), findsOneWidget);
    expect(find.byType(MobileReceiveScreen), findsNothing);
  });

  testWidgets('Back dismisses address options before leaving Receive', (
    tester,
  ) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());
    await _openAddressOptions(tester);
    expect(
      find.byKey(const ValueKey('receive_request_button')),
      findsOneWidget,
    );
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.byKey(const ValueKey('receive_request_button')), findsNothing);
    expect(find.byType(MobileReceiveScreen), findsOneWidget);
  });

  testWidgets(
    'Android production MobileExitBackDispatcher delegates root /receive?pool=transparent to /home',
    (tester) async {
      tester.view.physicalSize = const Size(520, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final platformCalls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          platformCalls.add(call);
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final navigatorKey = GlobalKey<NavigatorState>();
      final exitBackGuard = MobileExitBackGuard(
        platform: TargetPlatform.android,
      );
      addTearDown(MobileExitBackGuard.dismissVisibleHint);
      late final GoRouter router;
      final dispatcher = MobileExitBackDispatcher(
        exitBackGuard: exitBackGuard,
        navigatorKey: navigatorKey,
        canPop: () => router.canPop(),
        currentLocation: () =>
            router.routerDelegate.currentConfiguration.uri.toString(),
      );
      addTearDown(dispatcher.dispose);
      router = GoRouter(
        navigatorKey: navigatorKey,
        initialLocation: '/receive?pool=transparent',
        routes: [
          GoRoute(path: '/home', builder: (_, _) => const Text('Wallet home')),
          GoRoute(
            path: '/receive',
            builder: (_, state) => MobileReceiveScreen(
              initialType: state.uri.queryParameters['pool'] == 'transparent'
                  ? ReceiveAddressType.transparent
                  : ReceiveAddressType.shielded,
            ),
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appBootstrapProvider.overrideWithValue(_bootstrap(_accountState)),
            syncProvider.overrideWith(() => FakeSyncNotifier(SyncState())),
            receiveAddressServiceProvider.overrideWithValue(
              _FakeReceiveAddressService(),
            ),
          ],
          child: MaterialApp.router(
            localizationsDelegates: appLocalizationsDelegates,
            routeInformationProvider: router.routeInformationProvider,
            routeInformationParser: router.routeInformationParser,
            routerDelegate: router.routerDelegate,
            backButtonDispatcher: dispatcher,
            onNavigationNotification: dispatcher.handleNavigationNotification,
            builder: (_, child) =>
                AppTheme(data: AppThemeData.dark, child: child!),
          ),
        ),
      );
      await _settle(tester);

      expect(router.canPop(), isFalse);
      expect(find.byType(MobileReceiveScreen), findsOneWidget);

      expect(await dispatcher.didPopRoute(), isTrue);
      await _settle(tester);

      expect(find.text('Wallet home'), findsOneWidget);
      expect(find.byType(MobileReceiveScreen), findsNothing);
      expect(find.text('Go back again to exit'), findsNothing);
      expect(
        platformCalls.where((call) => call.method == 'SystemNavigator.pop'),
        isEmpty,
      );
    },
  );

  testWidgets(
    'root Receive still falls back to /home after rebuilding while address options sheet is open',
    (tester) async {
      final pendingService = _PendingReceiveAddressService();
      await _pumpReceive(tester, pendingService);

      final router = GoRouter.of(
        tester.element(find.byType(MobileReceiveScreen)),
      );
      expect(router.canPop(), isFalse);

      // Open the root-navigator modal sheet so GoRouter.canPop() flips to true.
      await _openAddressOptions(tester);
      expect(
        find.byKey(const ValueKey('receive_request_button')),
        findsOneWidget,
      );
      expect(router.canPop(), isTrue);

      // Complete pending address reads while the modal sheet is mounted so
      // MobileReceiveScreen calls setState and rebuilds under router.canPop()==true.
      pendingService.transparent.complete(_freshTransparent);
      pendingService.shielded.complete(orchardReceiveAddress);
      await _settle(tester);
      expect(
        find.byKey(const ValueKey('receive_request_button')),
        findsOneWidget,
      );

      // First system Back dismisses the modal sheet.
      await tester.binding.handlePopRoute();
      await _settle(tester);
      expect(
        find.byKey(const ValueKey('receive_request_button')),
        findsNothing,
      );
      expect(find.byType(MobileReceiveScreen), findsOneWidget);
      expect(router.canPop(), isFalse);

      // Second system Back must still trigger PopScope -> router.go('/home').
      await tester.binding.handlePopRoute();
      await _settle(tester);
      expect(find.text('Wallet home'), findsOneWidget);
      expect(find.byType(MobileReceiveScreen), findsNothing);
    },
  );

  testWidgets('the text-only request can be opened with a keyboard', (
    tester,
  ) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());
    await _openAddressOptions(tester);
    Focus.of(
      tester.element(
        find.descendant(
          of: find.byKey(const ValueKey('receive_request_button')),
          matching: find.byType(Text),
        ),
      ),
    ).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _settle(tester);
    await _settle(tester);
    expect(find.byKey(const ValueKey('request_amount_input')), findsOneWidget);
  });

  testWidgets('composes a request and shares it with its QR image', (
    tester,
  ) async {
    final shares = <({int pngBytes, String fileName})>[];
    await _pumpReceive(
      tester,
      _FakeReceiveAddressService(),
      extraOverrides: [
        zecLiveUsdUnitPriceProvider.overrideWithValue(70),
        requestShareHandlerProvider.overrideWithValue(({
          required png,
          required fileName,
        }) async {
          shares.add((pngBytes: png.length, fileName: fileName));
        }),
      ],
    );

    await _openRequestFromSheet(tester);

    expect(find.byKey(const ValueKey('request_amount_input')), findsOneWidget);
    // Shielded requests offer the message step; transparent ones do not.
    expect(find.byKey(const ValueKey('request_message_row')), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('request_amount_input')),
      ',5',
    );
    await _settle(tester);

    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('request_amount_conversion_text')),
          )
          .data,
      r'$ 35.00',
    );

    await tester.tap(find.byKey(const ValueKey('request_create_button')));
    await _settle(tester);

    final uri = 'zcash:$_shielded?amount=0.5';
    expect(
      tester.widget<RequestQrSurface>(find.byType(RequestQrSurface)).data,
      uri,
    );

    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('request_share_button')));
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await tester.pump();
    });
    await tester.pump();

    expect(shares, hasLength(1));
    expect(shares.single.fileName, kRequestQrShareFileName);
    expect(shares.single.pngBytes, greaterThan(0));
  });

  for (final step in ['receive', 'compose', 'memo', 'result']) {
    testWidgets('changing accounts on $step returns to the new receive QR', (
      tester,
    ) async {
      final accounts = _SwitchableAccounts();
      await _pumpReceive(
        tester,
        _FakeReceiveAddressService(),
        extraOverrides: [accountProvider.overrideWith(() => accounts)],
      );
      tester.view.physicalSize = const Size(1024, 900);
      await _settle(tester);
      if (step != 'receive') {
        await _openRequestFromSheet(tester);
        await tester.enterText(
          find.byKey(const ValueKey('request_amount_input')),
          '1',
        );
        await _settle(tester);
      }
      if (step == 'memo') {
        await tester.tap(find.byKey(const ValueKey('request_message_row')));
        await _settle(tester);
      }
      if (step == 'result') {
        await tester.tap(find.byKey(const ValueKey('request_create_button')));
        await _settle(tester);
        accounts.select(_accountState.copyWith(activeAddress: 'u1renewed'));
        await _settle(tester);
        expect(
          tester.widget<RequestQrSurface>(find.byType(RequestQrSurface)).data,
          'zcash:$_shielded?amount=1',
        );
      }

      accounts.select(
        AccountState(
          accounts: [
            ..._accountState.accounts,
            const AccountInfo(
              uuid: 'account-2',
              name: 'Second account',
              order: 1,
            ),
          ],
          activeAccountUuid: 'account-2',
          activeAddress: 'u1secondaccount',
        ),
      );
      await _settle(tester);
      if (step == 'memo') {
        expect(find.byType(MobileMemoSheet), findsOneWidget);
        await tester.binding.handlePopRoute();
        await _settle(tester);
      }
      await _settle(tester);
      expect(find.byType(MobileReceiveRequestScreen), findsNothing);
      expect(find.byType(RequestQrSurface), findsNothing);
      expect(
        tester.widget<ReceiveQrSurface>(find.byType(ReceiveQrSurface)).address,
        'u1secondaccount',
      );
    });
  }

  testWidgets('system Back on the request result returns to compose', (
    tester,
  ) async {
    await _pumpReceive(
      tester,
      _FakeReceiveAddressService(),
      extraOverrides: [zecLiveUsdUnitPriceProvider.overrideWithValue(70)],
    );
    await _openRequestFromSheet(tester);
    await tester.enterText(
      find.byKey(const ValueKey('request_amount_input')),
      '0.5',
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('request_create_button')));
    await _settle(tester);
    expect(find.byType(RequestQrSurface), findsOneWidget);

    // The platform Back edits the request like the chevron; it must not pop
    // the whole sheet and lose the typed amount.
    await tester.binding.handlePopRoute();
    await _settle(tester);

    expect(find.byType(RequestQrSurface), findsNothing);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('request_amount_input')))
          .controller
          ?.text,
      '0.5',
    );
  });

  testWidgets('the request message is added and cleared in the message sheet', (
    tester,
  ) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());

    await _openRequestFromSheet(tester);
    await tester.enterText(
      find.byKey(const ValueKey('request_amount_input')),
      '0.5',
    );
    await _settle(tester);

    // The line under the card opens Send's message sheet with the request's
    // own copy: anyone given the link can read the message.
    await tester.tap(find.byKey(const ValueKey('request_message_row')));
    await _settle(tester);
    final sheet = find.byType(MobileMemoSheet);
    expect(sheet, findsOneWidget);
    expect(
      find.descendant(of: sheet, matching: find.text('Add a message')),
      findsWidgets,
    );
    expect(
      find.descendant(
        of: sheet,
        matching: find.text('Anyone you send the link to can read this'),
      ),
      findsOneWidget,
    );
    await tester.enterText(
      find.byKey(const ValueKey('mobile_send_memo_editable')),
      'Table 4',
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('mobile_send_memo_save')));
    await _settle(tester);
    expect(sheet, findsNothing);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('request_message_preview')))
          .data,
      'Table 4',
    );

    // Reopened on the saved message, the sheet offers to clear it.
    await tester.tap(find.byKey(const ValueKey('request_message_row')));
    await _settle(tester);
    final clear = find.byKey(const ValueKey('mobile_send_memo_clear'));
    expect(
      find.descendant(of: clear, matching: find.text('Clear')),
      findsOneWidget,
    );
    await tester.tap(clear);
    await _settle(tester);
    expect(find.byKey(const ValueKey('request_message_preview')), findsNothing);

    // And the message is gone from the request, not just from the line.
    await tester.tap(find.byKey(const ValueKey('request_create_button')));
    await _settle(tester);
    expect(
      tester.widget<RequestQrSurface>(find.byType(RequestQrSurface)).data,
      'zcash:$_shielded?amount=0.5',
    );
  });

  testWidgets('a message character a memo cannot carry leaves the field too', (
    tester,
  ) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());

    await _openRequestFromSheet(tester);
    await tester.enterText(
      find.byKey(const ValueKey('request_amount_input')),
      '0.5',
    );
    await _settle(tester);

    await tester.tap(find.byKey(const ValueKey('request_message_row')));
    await _settle(tester);
    // U+202E cannot travel in a ZIP-321 memo, so the sheet drops it as it is
    // typed. The field has to say so: a link that differs from what is on
    // screen is a silent, unrecoverable edit.
    final field = find.byKey(const ValueKey('mobile_send_memo_editable'));
    await tester.enterText(field, 'Table\u202E 4');
    await _settle(tester);

    expect(tester.widget<TextField>(field).controller!.text, 'Table 4');
    expect(find.text('7/512'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mobile_send_memo_save')));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('request_create_button')));
    await _settle(tester);
    expect(
      tester.widget<RequestQrSurface>(find.byType(RequestQrSurface)).data,
      'zcash:$_shielded?amount=0.5&memo=VGFibGUgNA',
    );
  });

  testWidgets('copies the request link from the result step', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add(
            (call.arguments as Map<Object?, Object?>)['text']! as String,
          );
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await _pumpReceive(tester, _FakeReceiveAddressService());

    await _openRequestFromSheet(tester);
    await tester.enterText(
      find.byKey(const ValueKey('request_amount_input')),
      '0.25',
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('request_create_button')));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('request_copy_link_button')));
    await _settle(tester);

    expect(copied, ['zcash:$_shielded?amount=0.25']);
    expect(find.text('Request link copied'), findsOneWidget);
  });

  testWidgets('a failing share offers the link instead', (tester) async {
    await _pumpReceive(
      tester,
      _FakeReceiveAddressService(),
      extraOverrides: [
        requestShareHandlerProvider.overrideWithValue(({
          required png,
          required fileName,
        }) async {
          throw StateError('no share sheet');
        }),
      ],
    );

    await _openRequestFromSheet(tester);
    await tester.enterText(
      find.byKey(const ValueKey('request_amount_input')),
      '0.5',
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('request_create_button')));
    await _settle(tester);

    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('request_share_button')));
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await tester.pump();
    });
    await tester.pump();

    final toast = tester.widget<AppToast>(find.byType(AppToast));
    expect(
      toast.message,
      "Couldn't share this request. Copy the link instead.",
    );
    expect(toast.tone, AppToastTone.destructive);
    expect(toast.iconName, AppIcons.cancel);
  });

  testWidgets('a failing copy offers the share sheet instead', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          throw PlatformException(code: 'clipboard_unavailable');
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await _pumpReceive(tester, _FakeReceiveAddressService());

    await _openRequestFromSheet(tester);
    await tester.enterText(
      find.byKey(const ValueKey('request_amount_input')),
      '0.5',
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('request_create_button')));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('request_copy_link_button')));
    await _settle(tester);

    final toast = tester.widget<AppToast>(find.byType(AppToast));
    expect(
      toast.message,
      "Couldn't copy the request link. Try sharing it instead.",
    );
    expect(toast.tone, AppToastTone.destructive);
    expect(toast.iconName, AppIcons.cancel);
    expect(find.text(testL10n.receiveRequestLinkCopied), findsNothing);
  });

  testWidgets('a USD request keeps the ZEC it was created with when the price '
      'moves', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add(
            (call.arguments as Map<Object?, Object?>)['text']! as String,
          );
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await _pumpReceive(
      tester,
      _FakeReceiveAddressService(),
      extraOverrides: [
        zecLiveUsdUnitPriceProvider.overrideWith(
          (ref) => ref.watch(_priceProvider),
        ),
      ],
    );

    await _openRequestFromSheet(tester);
    await tester.tap(find.byKey(const ValueKey('request_amount_mode_toggle')));
    await _settle(tester);
    await tester.enterText(
      find.byKey(const ValueKey('request_amount_input')),
      '35',
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('request_create_button')));
    await _settle(tester);

    // $35 at $70/ZEC.
    expect(
      tester.widget<RequestQrSurface>(find.byType(RequestQrSurface)).data,
      'zcash:$_shielded?amount=0.5',
    );

    final container = ProviderScope.containerOf(
      tester.element(find.byKey(const ValueKey('request_copy_link_button'))),
    );
    container.read(_priceProvider.notifier).set(35);
    await _settle(tester);

    expect(
      tester.widget<RequestQrSurface>(find.byType(RequestQrSurface)).data,
      'zcash:$_shielded?amount=0.5',
    );
    // Copy hands out the same snapshot the QR shows.
    await tester.tap(find.byKey(const ValueKey('request_copy_link_button')));
    await _settle(tester);
    expect(copied, ['zcash:$_shielded?amount=0.5']);
  });

  testWidgets('requests a transparent address without a message step', (
    tester,
  ) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());

    await tester.tap(find.text('Transparent'));
    await _settle(tester);
    await _openRequestFromSheet(tester);

    expect(find.byKey(const ValueKey('request_amount_input')), findsOneWidget);
    expect(find.byKey(const ValueKey('request_message_row')), findsNothing);

    await tester.enterText(
      find.byKey(const ValueKey('request_amount_input')),
      '1',
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('request_create_button')));
    await _settle(tester);

    expect(
      tester.widget<RequestQrSurface>(find.byType(RequestQrSurface)).data,
      'zcash:$_transparent?amount=1',
    );
  });

  // Initialize the Rust mock only for these final tests.
  registerPrivateReceiveKeyTests((tester, sync, overrides) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(null, sync: sync, extraOverrides: overrides));
  });
}

Future<void> _openAddressOptions(WidgetTester tester) async {
  if (find.byKey(const ValueKey('receive_request_button')).evaluate().isEmpty) {
    await tester.tap(find.byKey(const ValueKey('receive_options')));
    await _settle(tester);
  }
}

Future<void> _openRequestFromSheet(WidgetTester tester) async {
  await _openAddressOptions(tester);
  await tester.tap(find.byKey(const ValueKey('receive_request_button')));
  await _settle(tester); // Dismiss the sheet.
  await _settle(tester); // Push the request page.
}

class _PrivateServerFailed extends BonsaiReceiveAddressNotifier {
  _PrivateServerFailed(
    super.accountUuid, [
    this.error = 'private post-quantum discovery failed: server unavailable',
  ]);
  final String error;
  var retries = 0;

  @override
  AsyncValue<String> build() => AsyncError(error, StackTrace.current);

  @override
  Future<void> retryAddress() async => retries++;
}

import '../../support/vault_ui_capture.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_new_keys_provider.dart';
import 'package:zcash_wallet/src/features/send/widgets/vault_sign_dialog.dart'
    show VaultSigningPage;
import 'package:zcash_wallet/src/providers/post_quantum_activation_provider.dart';
import '../../support/pool_migration_harness.dart';
import '../../support/home_initialization_checks.dart';
import '../../support/home_keystone_address_checks.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:zcash_wallet/src/features/home/widgets/home_activity_skeleton.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zcash_wallet/src/features/send/services/note_consolidation_service.dart';
import 'package:zcash_wallet/src/features/home/providers/nu9_preparation_provider.dart';
import 'package:zcash_wallet/src/features/home/services/nu9_preparation_dismissal.dart';
import 'package:zcash_wallet/src/features/activity/swap_activity_row_items_provider.dart';
import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    as frb;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/config/swap_feature_config.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/widgets/app_toast.dart';
import 'package:zcash_wallet/src/features/activity/screens/activity_screen.dart';
import 'package:zcash_wallet/src/features/activity/screens/activity_transaction_status_screen.dart';
import 'package:zcash_wallet/src/features/activity/gift_card_activity_index.dart';
import 'package:zcash_wallet/src/features/home/screens/home_screen.dart';
import 'package:zcash_wallet/src/features/home/services/transparent_shielding_service.dart'
    show VaultShieldRetry, vaultShieldRetryProvider;
import 'package:zcash_wallet/src/features/settings/screens/settings_screen.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_signing_service.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_signed_operation_service.dart';
import 'package:zcash_wallet/src/features/migration/providers/ironwood_migration_announcement_provider.dart';
import 'package:zcash_wallet/src/features/migration/providers/pool_migration_provider.dart';
import 'package:zcash_wallet/src/features/migration/providers/ironwood_migration_coordinator_provider.dart';
import 'package:zcash_wallet/src/features/migration/screens/ironwood_migration_flow_screen.dart';
import 'package:zcash_wallet/src/features/pay/screens/pay_screen.dart';
import 'package:zcash_wallet/src/features/receive/screens/receive_screen.dart';
import 'package:zcash_wallet/src/features/send/models/send_prefill_args.dart';
import 'package:zcash_wallet/src/features/send/screens/send_screen.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';
import 'package:zcash_wallet/src/features/swap/providers/pay_selected_asset_store.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_state_provider.dart';
import 'package:zcash_wallet/src/core/widgets/app_tooltip.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/features/swap/providers/swap_activity_store.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_payout_discovery_provider.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';
import 'package:zcash_wallet/src/providers/zec_price_change_provider.dart';
import 'package:zcash_wallet/src/providers/sync_failure.dart';
import 'package:zcash_wallet/src/providers/network_privacy_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';
import 'package:zcash_wallet/src/providers/enhance_pir_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/core/storage/wallet_balance_cache.dart';
import 'package:zcash_wallet/src/features/home/widgets/post_quantum_home.dart';
import 'package:zcash_wallet/src/features/activity/activity_eta_provider.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../fakes/fake_enhance_pir_notifier.dart';
import '../../fakes/fake_sync_notifier.dart';
import '../../support/wallet_path_read_blocker.dart';
import '../../fakes/fake_zec_market_data_cache.dart';
import 'package:zcash_wallet/src/providers/pending_activity_evidence_provider.dart';
import '../../support/test_l10n.dart';

class _ReadyEndpoint extends RpcEndpointFailoverNotifier {
  @override
  RpcEndpointFailoverState build() {
    final endpoint = defaultRpcEndpointConfig(
      'main',
    ).copyWith(presetId: kManualUsRpcEndpointPresetId);
    return RpcEndpointFailoverState(
      primary: endpoint,
      current: endpoint,
      fallbackCandidates: const [],
    );
  }
}

class _PreparationPreview extends Fake implements NoteConsolidationService {
  final requests = <String>[];

  @override
  Future<Nu9PreparationQuote?> loadNu9Preparation({
    required String accountUuid,
  }) async {
    requests.add(accountUuid);
    return Nu9PreparationQuote(
      status: rust_sync.NoteConsolidationStatus(
        spendableNoteCount: 40,
        orchardSpendableNoteCount: 0,
        ironwoodSpendableNoteCount: 40,
        txActionsCountMax: 50,
        targetNotesMax: 10,
        maxInputsPerBatch: 31,
        batchesNeededCount: 1,
        notesToConsolidateCount: 31,
        estimatedTotalFeeZatoshi: BigInt.from(155000),
        canConsolidate: true,
        poolName: 'ironwood',
      ),
      approvals: const ['preview'],
    );
  }
}

void main() {
  testWidgets('Home offers Update Vault keys for missing NU9 keys', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1080, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final state = _syncedSyncState.copyWith(
      oldKeys: rust_sync.OldKeysBalance(
        spendable: BigInt.zero,
        pending: BigInt.zero,
        switched: false,
      ),
    );
    final overrides = [
      vaultShieldedKeysMissingProvider(
        'account-1',
      ).overrideWith((_) async => true),
    ];
    const capture = ValueKey('vault_home_capture');
    await tester.pumpWidget(
      RepaintBoundary(
        key: capture,
        child: _appHarness(
          '/home',
          syncState: state,
          hardwareSignerKind: HardwareSignerKind.vault,
          overrides: overrides,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Update Vault keys'), findsOneWidget);
    await saveVaultUiCapture(
      tester,
      find.byKey(capture),
      'home-desktop',
      settle: false,
    );
  });

  registerHomeKeystoneAddressChecks(
    (signer, active, funded, overrides) => _appHarness(
      '/home',
      syncState: funded ? _vaultOnlySyncState : _syncedSyncState,
      hardwareSignerKind: signer,
      quantumSafe: active,
      overrides: overrides,
    ),
  );
  registerHomeInitializationChecks(
    mobile: false,
    app: (state, notifier, cards) => _appHarness(
      '/home',
      syncState: state,
      syncNotifier: notifier,
      giftCardActivityFuture: cards,
    ),
    home: () => find.byType(HomeScreen),
    importing: () => find.textContaining('Importing'),
  );

  // Render with the real app fonts instead of the square-glyph test font.
  // The test font is much wider than Geist/Young Serif, which overflows the
  // balance row in ways the running app does not.
  setUpAll(() async {
    final fonts = <String, List<String>>{
      'Geist': [
        'assets/fonts/Geist-Regular.ttf',
        'assets/fonts/Geist-Medium.ttf',
        'assets/fonts/Geist-SemiBold.ttf',
        'assets/fonts/Geist-Bold.ttf',
      ],
      'Young Serif': ['assets/fonts/YoungSerif-Regular.ttf'],
    };
    for (final entry in fonts.entries) {
      final loader = FontLoader(entry.key);
      for (final asset in entry.value) {
        loader.addFont(rootBundle.load(asset));
      }
      await loader.load();
    }
  });

  for (final blocked in [false, true]) {
    testWidgets(
      'NU9 coexists only with an unmovable hardware balance (paused: $blocked)',
      (tester) async {
        await tester.pumpWidget(
          _appHarness(
            '/home',
            overrides: [
              poolMigrationOfferProvider(
                poolMigrationTestCrossing,
              ).overrideWithValue(
                blocked
                    ? PoolMigrationOffer(
                        amount: BigInt.one,
                        plan: null,
                        paused: true,
                      )
                    : null,
              ),
              unmovablePoolBalanceProvider(
                poolMigrationTestCrossing,
              ).overrideWithValue(BigInt.one),
              nu9PreparationReminderProvider.overrideWith(
                (ref) async => (
                  accountUuid: 'account-1',
                  dismissal: Nu9PreparationDismissal('main', 'account-1'),
                ),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(
            const ValueKey('pool_migration_banner_sapling_to_ironwood'),
          ),
          findsOneWidget,
        );
        expect(
          find.text(testL10n.homeNu9Title),
          blocked ? findsNothing : findsOneWidget,
        );
      },
    );
  }

  testWidgets('NU9 keeps its place while refreshing the same wallet', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final refresh = Completer<bool>();
    var checks = 0;
    await tester.pumpWidget(
      _appHarness(
        '/home',
        overrides: [
          rpcEndpointFailoverProvider.overrideWith(_ReadyEndpoint.new),
          nu9PreparationAccountProvider.overrideWithValue('account-1'),
          nu9PreparationWindowProvider.overrideWith(
            (ref) => ++checks == 1 ? Future.value(true) : refresh.future,
          ),
          noteConsolidationServiceProvider.overrideWithValue(
            _PreparationPreview(),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    final title = find.text(testL10n.homeNu9Title);
    final container = ProviderScope.containerOf(
      tester.element(title),
      listen: false,
    );
    container.invalidate(nu9PreparationWindowProvider);
    await tester.pump();
    await tester.pump();
    expect(checks, 2);
    expect(title, findsOneWidget);
    refresh.complete(false);
    await tester.pumpAndSettle();
    expect(title, findsNothing);
  });

  testWidgets('software Home never requests a NU9 quote', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preview = _PreparationPreview();
    await tester.pumpWidget(
      _appHarness(
        '/home',
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          isSyncComplete: true,
          scannedHeight: 100,
          chainTipHeight: 100,
          ironwoodBalance: BigInt.from(200000000),
        ),
        overrides: [
          nu9PreparationWindowProvider.overrideWith((ref) async => true),
          noteConsolidationServiceProvider.overrideWithValue(preview),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('home_nu9_open')), findsNothing);
    expect(preview.requests, isEmpty);
  });

  testWidgets('NU9 opens a review and Cancel keeps the Home invitation', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preview = _PreparationPreview();
    await tester.pumpWidget(
      _appHarness(
        '/home',
        hardwareSignerKind: HardwareSignerKind.keystone,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          isSyncComplete: true,
          scannedHeight: 100,
          chainTipHeight: 100,
          ironwoodBalance: BigInt.from(200000000),
        ),
        overrides: [
          nu9PreparationWindowProvider.overrideWith((ref) async => true),
          noteConsolidationServiceProvider.overrideWithValue(preview),
        ],
      ),
    );
    await tester.pumpAndSettle();
    final body = tester.widget<Text>(find.text(testL10n.homeNu9HardwareBody));
    final action = tester.renderObject<RenderParagraph>(
      find.text(testL10n.homeNu9Review),
    );
    expect(body.style?.fontSize, AppTypography.bodySmall.fontSize);
    expect(action.text.style?.fontSize, AppTypography.labelMedium.fontSize);
    final open = find.byKey(const ValueKey('home_nu9_open'));
    await Scrollable.ensureVisible(tester.element(open), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(find.text(testL10n.sendConsolidateNu9Intro), findsOneWidget);
    final later = find.text(testL10n.commonCancel);
    await tester.ensureVisible(later);
    await tester.tap(later);
    await tester.pumpAndSettle();
    expect(later, findsNothing);
    expect(find.text(testL10n.homeNu9Title), findsOneWidget);
    expect(
      await Nu9PreparationDismissal('main', 'account-1').isDismissed(),
      isFalse,
    );
    expect(preview.requests, everyElement('account-1'));
  });

  testWidgets('NU9 silently hides the only setup card', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final dismissal = Nu9PreparationDismissal('main', 'account-1');
    await tester.pumpWidget(
      _appHarness(
        '/home',
        hardwareSignerKind: HardwareSignerKind.ledger,
        overrides: [
          nu9PreparationReminderProvider.overrideWith(
            (ref) async => await dismissal.isDismissed()
                ? null
                : (accountUuid: 'account-1', dismissal: dismissal),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(testL10n.homeNu9HardwareBody), findsOneWidget);
    expect(find.text(testL10n.homeNu9Review), findsOneWidget);
    final close = find.byKey(const ValueKey('home_nu9_dismiss'));
    await tester.ensureVisible(close);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(await dismissal.isDismissed(), isTrue);
    expect(find.text(testL10n.homeNu9Title), findsNothing);
    expect(find.byType(AppToast), findsNothing);
  });

  testWidgets('NU9 defers to a migration action', (tester) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        ironwoodHomeMigrationCtaState:
            const IronwoodHomeMigrationCtaState.start(
              network: 'main',
              accountUuid: 'account-1',
            ),
        overrides: [
          nu9PreparationReminderProvider.overrideWith(
            (ref) async => (
              accountUuid: 'account-1',
              dismissal: Nu9PreparationDismissal('main', 'account-1'),
            ),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(testL10n.homeNu9Title), findsNothing);
  });

  testWidgets(
    'Home and sidebar keep Shielded separate from both public pools',
    (tester) async {
      SyncState pools(int vault) => SyncState(
        accountUuid: 'account-1',
        hasAccountScopedData: true,
        isSyncComplete: true,
        ironwoodBalance: BigInt.from(500000000),
        transparentBalance: BigInt.from(200000000),
        quantumSafeTotalBalance: BigInt.from(vault),
        totalBalance: BigInt.from(700000000),
      );
      final sync = FakeSyncNotifier(pools(300000000));
      await tester.pumpWidget(
        _appHarness('/home', quantumSafe: true, syncNotifier: sync),
      );
      await tester.pumpAndSettle();
      for (final vault in [3, 4]) {
        sync.emit(pools(vault * 100000000));
        await tester.pump();
        expect(find.text('Shielded'), findsOneWidget);
        expect(find.text('Total'), findsNothing);
        expect(_desktopHeroText(tester), '5');
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('sidebar_account_balance')),
              )
              .data,
          '5 ZEC',
        );
        expect(find.text('Transparent: 2 ZEC'), findsOneWidget);
        expect(find.text('Post-quantum: $vault ZEC'), findsOneWidget);
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'Home switches all Vault move rows together while unrelated funds change',
    (tester) async {
      BigInt zec(int amount) => BigInt.from(amount * 100000000);
      SyncState pools(int other, {bool settled = false}) => SyncState(
        accountUuid: 'account-1',
        hasAccountScopedData: true,
        isSyncComplete: true,
        ironwoodBalance: zec(2),
        orchardBalance: zec(other),
        transparentBalance: zec(1),
        quantumSafeTotalBalance: zec(settled ? 3 : 5),
        totalBalance: zec(other + 3),
        homeHoldings: settled
            ? null
            : rust_sync.VaultHomeBalance(
                ironwood: zec(0),
                transparent: zec(1),
                quantumSafe: zec(5),
              ),
      );
      final sync = FakeSyncNotifier(pools(1));
      await tester.pumpWidget(
        _appHarness('/home', quantumSafe: true, syncNotifier: sync),
      );
      await tester.pumpAndSettle();
      for (final (other, settled, shielded, vault) in [
        (1, false, 1, 5),
        (2, false, 2, 5),
        (2, true, 4, 3),
      ]) {
        sync.emit(pools(other, settled: settled));
        await tester.pumpAndSettle();
        expect(_desktopHeroText(tester), '$shielded');
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('sidebar_account_balance')),
              )
              .data,
          '$shielded ZEC',
        );
        expect(find.text('Transparent: 1 ZEC'), findsOneWidget);
        expect(find.text('Post-quantum: $vault ZEC'), findsOneWidget);
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'home privacy mode masks desktop balance without duplicate ticker',
    (tester) async {
      await tester.pumpWidget(
        _appHarness(
          '/home',
          privacyModeEnabled: true,
          syncState: SyncState(
            accountUuid: 'account-1',
            hasAccountScopedData: true,
            orchardBalance: BigInt.from(14_312_000_000),
            spendableBalance: BigInt.from(14_312_000_000),
            totalBalance: BigInt.from(14_312_000_000),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('••••••'), findsNWidgets(2));
      expect(
        find.byKey(const ValueKey('home_desktop_balance_fiat_text')),
        findsOneWidget,
      );
      expect(find.text('ZEC'), findsOneWidget);
      expect(find.text('•••••• ZEC ZEC'), findsNothing);
    },
  );

  testWidgets('home desktop import view fits its number in the slot under a '
      'larger text scale', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final slot = find.byKey(
      const ValueKey('home_desktop_importing_progress_slot'),
    );

    // Home shows the import view while blocks remain to scan
    // ([SyncState.isImportingAccount]).
    for (final (state, label) in [
      // A new job shows 0% from the start.
      (
        SyncState(
          accountUuid: 'account-1',
          isSyncing: true,
          phase: kSyncPhaseActiveUtxo,
          remainingScanBlocks: 1000,
        ),
        '0%',
      ),
      (
        SyncState(
          accountUuid: 'account-1',
          isSyncing: true,
          phase: 'scan',
          percentage: 0.32,
          remainingScanBlocks: 1000,
        ),
        '32%',
      ),
    ]) {
      // A fresh scope for each state.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(_appHarness('/home', syncState: state));
      expect(tester.takeException(), isNull);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);

      // Laid out at its full height (nothing clipped) and drawn inside the
      // slot.
      final text = find.text(label);
      final paragraph = tester.renderObject<RenderParagraph>(text);
      expect(
        paragraph.size.height,
        greaterThanOrEqualTo(
          paragraph.getMaxIntrinsicHeight(paragraph.size.width) - 0.01,
        ),
      );
      final slotRect = tester.getRect(slot);
      final textRect = tester.getRect(text);
      expect(slotRect.size, const Size(340, 48));
      expect(textRect.top, greaterThanOrEqualTo(slotRect.top - 0.01));
      expect(textRect.bottom, lessThanOrEqualTo(slotRect.bottom + 0.01));
    }
  });

  for (final privacyModeEnabled in [false, true]) {
    testWidgets(
      'home desktop zero balance with privacy mode $privacyModeEnabled',
      (tester) async {
        final semantics = tester.ensureSemantics();
        await tester.pumpWidget(
          _appHarness(
            '/home',
            privacyModeEnabled: privacyModeEnabled,
            syncState: SyncState(
              accountUuid: 'account-1',
              hasAccountScopedData: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final amount = find.byKey(
          const ValueKey('home_desktop_balance_amount_text'),
        );
        final expected = privacyModeEnabled ? '••••••' : '0';
        expect(tester.widget<Text>(amount).data, expected);
        expect(tester.getSemantics(amount).label, expected);
        expect(
          find.text('0'),
          privacyModeEnabled ? findsNothing : findsOneWidget,
        );
        expect(find.textContaining('ZEC ZEC'), findsNothing);
        expect(find.bySemanticsLabel(RegExp('ZEC ZEC')), findsNothing);
        semantics.dispose();
      },
    );
  }

  testWidgets('home desktop shows fiat balance when pricing is available', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          orchardBalance: BigInt.from(14_312_000_000),
          spendableBalance: BigInt.from(14_312_000_000),
          totalBalance: BigInt.from(14_312_000_000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('home_desktop_balance_fiat_text')),
      findsOneWidget,
    );
    expect(find.text(r'$10.02K'), findsOneWidget);

    final colors = AppThemeData.light.colors;
    final fiatText = tester.widget<Text>(
      find.byKey(const ValueKey('home_desktop_balance_fiat_text')),
    );
    expect(fiatText.style?.color, colors.text.homeCard.withValues(alpha: 0.8));
    expect(fiatText.style?.fontSize, 14);

    final shieldIcon = tester.widget<AppIcon>(
      find.byKey(const ValueKey('home_desktop_shielded_balance_icon')),
    );
    expect(shieldIcon.color, colors.text.homeCard);

    expect(
      find.byKey(const ValueKey('home_desktop_balance_price_change_text')),
      findsNothing,
    );
  });

  testWidgets('home desktop keeps the balance and actions still without fiat', (
    tester,
  ) async {
    final balance = BigInt.from(14_312_000_000);
    final state = SyncState(
      accountUuid: 'account-1',
      hasAccountScopedData: true,
      orchardBalance: balance,
      spendableBalance: balance,
      totalBalance: balance,
    );
    Future<List<Rect>> layout({required bool priced}) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        _appHarness(
          '/home',
          syncState: state,
          swapEnabled: priced,
          priceChange24hPct: 1.25,
        ),
      );
      await tester.pumpAndSettle();
      for (final key in ['fiat_text', 'price_change_text']) {
        expect(
          find.byKey(ValueKey('home_desktop_balance_$key')),
          priced ? findsOneWidget : findsNothing,
        );
      }
      return [
        for (final key in [
          'balance_amount_text',
          'send_button',
          'receive_button',
        ])
          tester.getRect(find.byKey(ValueKey('home_desktop_$key'))),
      ];
    }

    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final scale in [1.0, 1.3]) {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      expect(await layout(priced: false), await layout(priced: true));
    }
  });

  testWidgets('home desktop shows a green positive 24h price change', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        priceChange24hPct: 1.253,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          orchardBalance: BigInt.from(14_312_000_000),
          spendableBalance: BigInt.from(14_312_000_000),
          totalBalance: BigInt.from(14_312_000_000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('+ 1.25% (24h)'), findsOneWidget);
    final changeText = tester.widget<Text>(
      find.byKey(const ValueKey('home_desktop_balance_price_change_text')),
    );
    expect(
      changeText.style?.color,
      AppThemeData.light.colors.text.homeCardPositive,
    );
  });

  testWidgets('home desktop shows a destructive negative 24h price change', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        priceChange24hPct: -0.25852,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          orchardBalance: BigInt.from(14_312_000_000),
          spendableBalance: BigInt.from(14_312_000_000),
          totalBalance: BigInt.from(14_312_000_000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('- 0.26% (24h)'), findsOneWidget);
    final changeText = tester.widget<Text>(
      find.byKey(const ValueKey('home_desktop_balance_price_change_text')),
    );
    expect(
      changeText.style?.color,
      AppThemeData.light.colors.text.homeCardNegative,
    );
  });

  testWidgets('home desktop content tracks pane center on scaled screens', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 864);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      _appHarness(
        '/home',
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          orchardBalance: BigInt.from(14_312_000_000),
          spendableBalance: BigInt.from(14_312_000_000),
          totalBalance: BigInt.from(14_312_000_000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final contentFinder = find.byKey(const ValueKey('home_desktop_content'));
    final contentCenter = tester.getCenter(contentFinder).dx;
    final contentTop = tester.getTopLeft(contentFinder).dy;
    const shellPadding = 8.0;
    const sidebarWidth = 256.0;
    const sidebarGap = 8.0;
    const viewportWidth = 1400.0;
    const viewportHeight = 864.0;
    const paneLeft = shellPadding + sidebarWidth + sidebarGap;
    const paneWidth =
        viewportWidth - (shellPadding * 2) - sidebarWidth - sidebarGap;
    const paneCenter = paneLeft + (paneWidth / 2);
    const paneHeight = viewportHeight - (shellPadding * 2);
    const referencePaneHeight = 704.0;
    const referenceContentTop = 48.0;
    const expectedContentTop =
        shellPadding +
        referenceContentTop +
        ((paneHeight - referencePaneHeight) / 2);

    expect(contentCenter, moreOrLessEquals(paneCenter, epsilon: 0.1));
    expect(contentTop, moreOrLessEquals(expectedContentTop, epsilon: 0.1));
  });

  testWidgets('a wallet with funds only in the vault offers Send', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness('/home', syncState: _vaultOnlySyncState, quantumSafe: true),
    );
    await tester.pumpAndSettle();

    expect(find.byType(PostQuantumHomeRow), findsOneWidget);
    expect(
      find.byKey(const ValueKey('home_desktop_send_button')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('home_desktop_receive_first_button')),
      findsNothing,
    );
  });

  testWidgets('a wallet with funds only in Sapling is not a new one', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          saplingBalance: BigInt.from(300000000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('home_desktop_send_button')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('home_desktop_receive_first_button')),
      findsNothing,
    );
  });

  testWidgets('Send on a vault-only wallet opens the vault Send', (
    tester,
  ) async {
    final extra = await _sendExtraFromHome(tester, _vaultOnlySyncState);

    expect(extra, isA<SendPrefillArgs>());
    expect((extra! as SendPrefillArgs).fromVault, isTrue);
  });

  testWidgets('Send with Shielded and vault funds opens the ordinary Send', (
    tester,
  ) async {
    final extra = await _sendExtraFromHome(
      tester,
      SyncState(
        accountUuid: 'account-1',
        hasAccountScopedData: true,
        orchardBalance: BigInt.from(100000000),
        spendableBalance: BigInt.from(100000000),
        totalBalance: BigInt.from(100000000),
        quantumSafeSnapshot: _vaultOnlySyncState.quantumSafeSnapshot,
      ),
    );

    expect(extra, isNull);
  });

  testWidgets('Send with only Sapling and vault funds opens the vault Send', (
    tester,
  ) async {
    final extra = await _sendExtraFromHome(
      tester,
      SyncState(
        accountUuid: 'account-1',
        hasAccountScopedData: true,
        saplingBalance: BigInt.from(100000000),
        quantumSafeSnapshot: _vaultOnlySyncState.quantumSafeSnapshot,
      ),
    );

    expect((extra! as SendPrefillArgs).fromVault, isTrue);
  });

  testWidgets('home desktop send action opens send screen', (tester) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          orchardBalance: BigInt.from(14_312_000_000),
          spendableBalance: BigInt.from(14_312_000_000),
          totalBalance: BigInt.from(14_312_000_000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('home_desktop_send_button')));
    await _pumpUntilPresent(tester, find.byType(SendScreen));

    expect(find.byType(SendScreen), findsOneWidget);
  });

  testWidgets('home desktop send hover uses dark primary label hover color', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        themeMode: ThemeMode.dark,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          orchardBalance: BigInt.from(14_312_000_000),
          spendableBalance: BigInt.from(14_312_000_000),
          totalBalance: BigInt.from(14_312_000_000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final sendButton = find.byKey(const ValueKey('home_desktop_send_button'));
    final sendText = find.descendant(
      of: sendButton,
      matching: find.text('Send'),
    );

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(sendButton));
    await tester.pump();

    final textWidget = tester.widget<Text>(sendText);
    expect(
      textWidget.style?.color,
      AppThemeData.dark.colors.button.primary.labelHover,
    );
  });

  for (final theme in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets('home secondary actions brighten on hover and press ($theme)', (
      tester,
    ) async {
      await tester.pumpWidget(
        _appHarness(
          '/home',
          themeMode: theme,
          syncState: SyncState(
            accountUuid: 'account-1',
            hasAccountScopedData: true,
            orchardBalance: BigInt.from(100000000),
            spendableBalance: BigInt.from(100000000),
            totalBalance: BigInt.from(100000000),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      for (final action in ['receive', 'pay']) {
        final button = find.byKey(ValueKey('home_desktop_${action}_button'));
        final pill = find.descendant(
          of: button,
          matching: find.byType(AnimatedContainer),
        );
        Color fill() {
          final box = tester.widget<AnimatedContainer>(pill);
          return (box.decoration! as ShapeDecoration).color!;
        }

        final idle = fill();
        expect(
          idle,
          AppThemeData.dark.colors.text.homeCard.withValues(alpha: 0.08),
        );
        final center = tester.getCenter(button);
        await mouse.moveTo(center);
        await tester.pumpAndSettle();
        final hover = fill();
        expect(hover.a, greaterThan(idle.a));
        await mouse.down(center);
        await tester.pump(const Duration(milliseconds: 150));
        expect(fill().a, greaterThan(hover.a));
        await mouse.moveTo(Offset.zero);
        await mouse.up();
        await tester.pumpAndSettle();
        expect(fill(), idle);
      }
    });
  }

  testWidgets('home desktop receive action opens receive screen', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          orchardBalance: BigInt.from(14_312_000_000),
          spendableBalance: BigInt.from(14_312_000_000),
          totalBalance: BigInt.from(14_312_000_000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('home_desktop_receive_button')));
    await _pumpUntilPresent(tester, find.byType(ReceiveScreen));

    expect(find.byType(ReceiveScreen), findsOneWidget);
  });

  for (final leavesOrchard in [false, true]) {
    testWidgets('home desktop opens a move out of Sapling under the card'
        '${leavesOrchard ? ', with the one out of Orchard inside' : ''}', (
      tester,
    ) async {
      await tester.pumpWidget(
        _appHarness(
          '/home',
          ironwoodHomeMigrationCtaState: leavesOrchard
              ? const IronwoodHomeMigrationCtaState.start(
                  network: 'main',
                  accountUuid: 'account-1',
                )
              : const IronwoodHomeMigrationCtaState.hidden(),
          syncState: SyncState(
            accountUuid: 'account-1',
            hasAccountScopedData: true,
            orchardBalance: BigInt.from(14_312_000_000),
            spendableBalance: BigInt.from(14_312_000_000),
            totalBalance: BigInt.from(14_312_000_000),
          ),
          overrides: [
            poolMigrationOfferProvider(
              poolMigrationTestCrossing,
            ).overrideWithValue(
              PoolMigrationOffer.of(poolMigrationTestPlan([300004000])),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      final orchard = find.byKey(
        const ValueKey('home_desktop_ironwood_migration_cta_button'),
      );
      final sapling = find.byKey(
        const ValueKey('pool_migration_banner_sapling_to_ironwood'),
      );
      expect(orchard, leavesOrchard ? findsOneWidget : findsNothing);
      expect(find.text('Migrate 3.00004 ZEC from Sapling'), findsOneWidget);
      expect(tester.getSize(sapling), const Size(396, 52));
      if (leavesOrchard) {
        expect(tester.getSize(orchard), const Size(364, 52));
        expect(
          tester.getTopLeft(orchard).dy,
          lessThan(tester.getTopLeft(sapling).dy),
        );
        expect(find.text('Migrate 143.12 ZEC from Orchard'), findsOneWidget);
      }
      for (final action in ['send', 'receive', 'pay']) {
        expect(
          find.byKey(ValueKey('home_desktop_${action}_button')),
          findsOneWidget,
        );
      }

      await tester.tap(sapling);
      await _pumpUntilPresent(tester, find.byType(PoolMigrationIntroScreen));
    });
  }

  testWidgets(
    'home desktop enables wallet actions but keeps shielding disabled while migration is required',
    (tester) async {
      await tester.pumpWidget(
        _appHarness(
          '/home',
          ironwoodHomeMigrationCtaState:
              const IronwoodHomeMigrationCtaState.start(
                network: 'main',
                accountUuid: 'account-1',
              ),
          syncState: SyncState(
            accountUuid: 'account-1',
            hasAccountScopedData: true,
            orchardBalance: BigInt.from(14_312_000_000),
            transparentBalance: BigInt.from(242_000_000),
            canShieldTransparentBalance: true,
            spendableBalance: BigInt.from(14_312_000_000),
            totalBalance: BigInt.from(14_554_000_000),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(
          const ValueKey('home_desktop_ironwood_migration_required_pill'),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(
          const ValueKey('home_desktop_ironwood_migration_background'),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(
          const ValueKey('home_desktop_ironwood_migration_cta_button'),
        ),
        findsOneWidget,
      );
      expect(find.text('Migrate to Ironwood'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('home_desktop_send_button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('home_desktop_receive_button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('home_desktop_pay_button')),
        findsOneWidget,
      );
      final shieldSemantics = tester.widget<Semantics>(
        find.byKey(const ValueKey('home_shield_balance_button')),
      );
      expect(shieldSemantics.properties.enabled, isFalse);
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('home_desktop_balance_amount_text')),
            )
            .style
            ?.color,
        AppThemeData.light.colors.text.disabled,
      );
      await tester.tap(find.byKey(const ValueKey('home_desktop_send_button')));
      await _pumpUntilPresent(tester, find.byType(SendScreen));
      expect(find.byType(SendScreen), findsOneWidget);
    },
  );

  testWidgets('home Ironwood migration CTA opens prepare gate and intro', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        ironwoodHomeMigrationCtaState:
            const IronwoodHomeMigrationCtaState.start(
              network: 'main',
              accountUuid: 'account-1',
            ),
        ironwoodMigrationFlowData: IronwoodMigrationFlowData(
          amountZatoshi: BigInt.from(14_312_000_000),
          accountName: 'Account 1',
          profilePictureId: 'pfp-03',
        ),
        migrationStatusGetter:
            ({required dbPath, required network, required accountUuid}) {
              return Future.value(
                _migrationStatus(kIronwoodMigrationReadyPhase),
              );
            },
        failIfMigrationResolverLoads: true,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          orchardBalance: BigInt.from(14_312_000_000),
          spendableBalance: BigInt.from(14_312_000_000),
          totalBalance: BigInt.from(14_312_000_000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('home_desktop_ironwood_migration_cta_button')),
    );
    await _pumpUntilPresent(tester, find.text('Zcash Network Upgrade'));

    expect(find.byType(IronwoodMigrationFlowScreen), findsOneWidget);
    expect(find.text('Zcash Network Upgrade'), findsOneWidget);
  });

  testWidgets(
    'home desktop uses Ironwood balance and enables actions during migration',
    (tester) async {
      await tester.pumpWidget(
        _appHarness(
          '/home',
          swapEnabled: true,
          ironwoodHomeMigrationCtaState: IronwoodHomeMigrationCtaState.resume(
            network: 'main',
            accountUuid: 'account-1',
            status: _migrationStatus(
              kIronwoodMigrationWaitingDenomConfirmationsPhase,
              activeRunId: 'run-1',
              parts: [
                rust_sync.MigrationPartStatus(
                  partIndex: 0,
                  valueZatoshi: BigInt.from(10_000_000_000),
                  state: rust_sync.MigrationPartState.scheduled,
                  confirmationCount: 0,
                  confirmationTarget: 3,
                ),
              ],
            ),
          ),
          migrationCoordinatorStatus: _migrationStatus(
            kIronwoodMigrationWaitingDenomConfirmationsPhase,
            activeRunId: 'run-1',
          ),
          syncState: SyncState(
            accountUuid: 'account-1',
            hasAccountScopedData: true,
            orchardBalance: BigInt.from(221_000_000),
            orchardLockedBalance: BigInt.from(9_779_000_000),
            ironwoodBalance: BigInt.from(4_011_000_000),
            transparentBalance: BigInt.from(1_412_000_000),
            canShieldTransparentBalance: true,
            spendableBalance: BigInt.from(4_011_000_000),
            totalBalance: BigInt.from(15_644_000_000),
          ),
        ),
      );
      await tester.pump();
      await _pumpUntilPresent(
        tester,
        find.byKey(
          const ValueKey('home_desktop_ironwood_migration_cta_button'),
        ),
      );

      expect(find.text('100 ZEC still migrating'), findsOneWidget);
      expect(find.text('40.11'), findsOneWidget);
      expect(find.text('Shielded'), findsOneWidget);
      expect(find.text('Shielded balance (Ironwood)'), findsNothing);
      expect(find.text('Migration Required'), findsNothing);
      expect(
        find.byKey(
          const ValueKey('home_desktop_ironwood_migration_cta_button'),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('home_desktop_send_button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('home_desktop_receive_button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('home_desktop_pay_button')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Semantics>(
              find.byKey(const ValueKey('home_shield_balance_button')),
            )
            .properties
            .enabled,
        isTrue,
      );
      expect(
        find.byKey(const ValueKey('sidebar_orchard_home_row')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('sidebar_migration_progress_button')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('sidebar_home_button')), findsOneWidget);
    },
  );

  testWidgets('home desktop CTA flags a migration stopped by the upgrade', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        ironwoodHomeMigrationCtaState: IronwoodHomeMigrationCtaState.stopped(
          network: 'main',
          accountUuid: 'account-1',
          status: _migrationStatus(kIronwoodMigrationStoppedByUpgradePhase),
        ),
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          orchardBalance: BigInt.from(340_000_000),
          ironwoodBalance: BigInt.from(210_000_000),
          spendableBalance: BigInt.from(210_000_000),
          totalBalance: BigInt.from(550_000_000),
        ),
      ),
    );
    await tester.pump();
    await _pumpUntilPresent(
      tester,
      find.byKey(const ValueKey('home_desktop_ironwood_migration_cta_button')),
    );

    expect(find.text('Migration stopped by network upgrade'), findsOneWidget);
    expect(find.textContaining('still migrating'), findsNothing);
    expect(
      find.byKey(
        const ValueKey('home_desktop_ironwood_migration_stopped_icon'),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('home_desktop_ironwood_migration_background')),
      findsNothing,
    );
  });

  testWidgets('home keeps completed Ironwood visible during migration sync', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        swapEnabled: true,
        ironwoodHomeMigrationCtaState: IronwoodHomeMigrationCtaState.resume(
          network: 'main',
          accountUuid: 'account-1',
          status: _migrationStatus(
            kIronwoodMigrationBroadcastScheduledPhase,
            activeRunId: 'run-1',
          ),
        ),
        migrationCoordinatorStatus: _migrationStatus(
          kIronwoodMigrationBroadcastScheduledPhase,
          activeRunId: 'run-1',
        ),
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          isSyncing: true,
          orchardBalance: BigInt.zero,
          displayOrchardBalance: BigInt.from(200_000_000),
          displayOrchardLockedBalance: BigInt.from(800_000_000),
          ironwoodBalance: BigInt.zero,
          displayIronwoodBalance: BigInt.from(4_011_000_000),
          spendableBalance: BigInt.zero,
          displaySpendableBalance: BigInt.from(4_011_000_000),
          displaySpendableFreshness:
              SpendableBalanceFreshness.lastCompletedSync,
          totalBalance: BigInt.zero,
          displayTotalBalance: BigInt.from(4_011_000_000),
          displayShieldedBalance: BigInt.from(4_011_000_000),
        ),
      ),
    );
    await tester.pump();
    await _pumpUntilPresent(
      tester,
      find.byKey(const ValueKey('home_desktop_send_button')),
    );

    expect(find.text('40.11'), findsOneWidget);
    expect(find.text('10 ZEC still migrating'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('home_desktop_send_button')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('home_desktop_pay_button')), findsNothing);
    expect(find.text('0'), findsNothing);
  });

  testWidgets('home waits for confirmation after Orchard holdings reach zero', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        ironwoodHomeMigrationCtaState: IronwoodHomeMigrationCtaState.resume(
          network: 'main',
          accountUuid: 'account-1',
          status: _migrationStatus(
            kIronwoodMigrationWaitingConfirmationsPhase,
            activeRunId: 'run-1',
          ),
        ),
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          ironwoodBalance: BigInt.from(4_011_000_000),
          spendableBalance: BigInt.from(4_011_000_000),
          totalBalance: BigInt.from(4_011_000_000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Waiting for confirmation...'), findsOneWidget);
    expect(find.text('0 ZEC still migrating'), findsNothing);
  });

  testWidgets('home desktop shielded balance includes Ironwood funds', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        ironwoodHomeBalancePresentationMode:
            IronwoodHomeBalancePresentationMode.ironwoodOnly,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          ironwoodBalance: BigInt.from(14_312_000_000),
          spendableBalance: BigInt.from(14_312_000_000),
          totalBalance: BigInt.from(14_312_000_000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('143.12'), findsOneWidget);
    expect(find.text('Shielded'), findsOneWidget);
    expect(find.text('Shielded balance (Ironwood)'), findsNothing);
    expect(find.text('0'), findsNothing);
  });

  testWidgets('home desktop keeps transparent funds a pending spend holds', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          orchardBalance: BigInt.from(44_291_641),
          transparentLockedBalance: BigInt.from(12_345_678),
          spendableBalance: BigInt.from(44_291_641),
          totalBalance: BigInt.from(56_637_319),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Transparent: 0.12345 ZEC'), findsOneWidget);
  });

  testWidgets('home desktop uses compact balance precision for long decimals', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          orchardBalance: BigInt.from(44_291_641),
          transparentBalance: BigInt.from(12_345_678),
          canShieldTransparentBalance: true,
          spendableBalance: BigInt.from(44_291_641),
          totalBalance: BigInt.from(56_637_319),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('home_desktop_balance_amount_text')),
          )
          .data,
      '0.44291',
    );
    expect(find.text('0.44291641'), findsNothing);
    expect(find.text('Transparent: 0.12345 ZEC'), findsOneWidget);
  });

  testWidgets(
    'home desktop completed Ironwood mode labels and shows only Ironwood',
    (tester) async {
      await tester.pumpWidget(
        _appHarness(
          '/home',
          ironwoodHomeBalancePresentationMode:
              IronwoodHomeBalancePresentationMode.ironwoodOnly,
          syncState: SyncState(
            accountUuid: 'account-1',
            hasAccountScopedData: true,
            orchardBalance: BigInt.from(1_000_000),
            ironwoodBalance: BigInt.from(4_011_000_000),
            spendableBalance: BigInt.from(4_012_000_000),
            totalBalance: BigInt.from(4_012_000_000),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Shielded'), findsOneWidget);
      expect(find.text('Shielded balance (Ironwood)'), findsNothing);
      expect(find.text('40.11'), findsOneWidget);
      expect(find.text('40.12'), findsNothing);
    },
  );

  testWidgets('home desktop pay action opens exact-output pay screen', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          orchardBalance: BigInt.from(14_312_000_000),
          spendableBalance: BigInt.from(14_312_000_000),
          totalBalance: BigInt.from(14_312_000_000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Shielded'), findsOneWidget);
    expect(find.text('Shielded balance (Ironwood)'), findsNothing);
    final sendRect = tester.getRect(
      find.byKey(const ValueKey('home_desktop_send_button')),
    );
    final receiveRect = tester.getRect(
      find.byKey(const ValueKey('home_desktop_receive_button')),
    );
    final payRect = tester.getRect(
      find.byKey(const ValueKey('home_desktop_pay_button')),
    );
    final payIcon = tester.widget<AppIcon>(
      find.descendant(
        of: find.byKey(const ValueKey('home_desktop_pay_button')),
        matching: find.byType(AppIcon),
      ),
    );
    // Home now shows the Figma labelled 90px Pay pill.
    expect(payIcon.size, 16);
    expect(
      find.ancestor(
        of: find.byKey(const ValueKey('home_desktop_pay_button')),
        matching: find.byType(Tooltip),
      ),
      findsNothing,
    );
    expect(payRect.width, moreOrLessEquals(90, epsilon: 0.1));
    expect(payRect.top, moreOrLessEquals(sendRect.top, epsilon: 0.1));
    expect(payRect.bottom, moreOrLessEquals(sendRect.bottom, epsilon: 0.1));
    expect(receiveRect.left, greaterThan(sendRect.right));
    expect(payRect.left, greaterThan(receiveRect.right));
    expect(find.text('NEW'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('home_desktop_pay_button')));
    await _pumpUntilPresent(tester, find.byType(PayScreen));

    final container = ProviderScope.containerOf(
      tester.element(find.byType(PayScreen)),
    );
    final state = container.read(swapStateProvider);
    expect(find.byType(PayScreen), findsOneWidget);
    // The wizard opens on the amount-first step.
    expect(find.byKey(const ValueKey('pay_wizard_title')), findsOneWidget);
    expect(find.byKey(const ValueKey('pay_amount_step')), findsOneWidget);
    expect(find.byKey(const ValueKey('pay_amount_input')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('pay_recipient_search_field')),
      findsNothing,
    );
    expect(state.direction, SwapDirection.zecToExternal);
    expect(state.quoteMode, SwapQuoteMode.exactOutput);
    expect(state.payMode, isTrue);
    expect(state.amountText, isEmpty);
    expect(state.receiveAmountText, isEmpty);
    expect(state.destinationText, isEmpty);
  });

  testWidgets('home desktop hides pay when swap is disabled', (tester) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        swapEnabled: false,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          orchardBalance: BigInt.from(14_312_000_000),
          spendableBalance: BigInt.from(14_312_000_000),
          totalBalance: BigInt.from(14_312_000_000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('home_desktop_pay_button')), findsNothing);
  });

  testWidgets('home hides pay without a spendable balance', (tester) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('home_desktop_pay_button')), findsNothing);
  });

  testWidgets('home desktop see all action opens activity screen', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        swapEnabled: true,
        swapActivityStore: _FakeSwapActivityStore([
          _swapActivityRecord(id: 'swap-see-all'),
        ]),
      ),
    );
    await _pumpUntilPresent(tester, find.text('Swapping...'));

    await tester.tap(
      find.byKey(const ValueKey('home_desktop_activity_see_all_button')),
    );
    await _pumpUntilPresent(tester, find.byType(ActivityScreen));

    expect(find.byType(ActivityScreen), findsOneWidget);
  });

  testWidgets('Home shows ETA in place of the compact pending pool', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        swapEnabled: false,
        etaLabels: const {'pending-receive': ActivityEta.standard},
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          recentTransactions: [_pendingReceivingTx(txidHex: 'pending-receive')],
        ),
      ),
    );
    await _pumpUntilPresent(tester, find.text('Receiving ...'));
    expect(find.text('Est. 1–3 min'), findsOneWidget);
    expect(find.text('Shielded'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('home activity opens before receipt loading completes', (
    tester,
  ) async {
    final history = Completer<List<rust_sync.TransactionInfo>>();
    final tx = _receivedZecTx(
      txidHex: 'a' * 64,
      amountZatoshi: 100000000,
      blockTime: 1764150000,
    );
    ActivityTransactionStatusArgs? suppliedArgs;
    final router = GoRouter(
      initialLocation: '/home',
      routes: [
        GoRoute(path: '/home', builder: (_, _) => const HomeScreen()),
        GoRoute(
          path: '/activity/tx/:txid',
          builder: (_, state) {
            suppliedArgs = state.extra as ActivityTransactionStatusArgs;
            return ActivityTransactionStatusScreen(
              args: suppliedArgs!,
              historyLoader: (_, _) => history.future,
              detailLoader: (_, _) async => null,
            );
          },
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      _appHarness(
        '/home',
        router: router,
        swapEnabled: false,
        syncState: _syncedSyncState.copyWith(recentTransactions: [tx]),
      ),
    );
    await _pumpUntilPresent(tester, find.text('Received'));
    WalletPathReadBlocker();
    await tester.tap(find.text('Received'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Received successfully'), findsOneWidget);
    expect(history.isCompleted, isFalse);
    expect(suppliedArgs!.sourceAccountUuid, 'account-1');
    expect(suppliedArgs!.initialTransaction, same(tx));
    expect(suppliedArgs!.initialDetail, isNull);
  });

  testWidgets('home recent activity keeps untimed pending receives visible', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        swapEnabled: false,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          recentTransactions: [
            for (var i = 0; i < 5; i++)
              _receivedZecTx(
                txidHex: 'confirmed-$i',
                hybridEncryption: i == 3,
                discoveredByPir: i == 3,
                amountZatoshi: (i + 1) * 10_000_000,
                blockTime: 1_700_000_000 + i,
              ),
            _pendingReceivingTx(txidHex: 'pending-receive'),
          ],
        ),
      ),
    );
    await _pumpUntilPresent(tester, find.text('Receiving ...'));

    expect(find.text('Receiving ...'), findsOneWidget);
    expect(find.text('Received'), findsNWidgets(4));
    expect(find.text('PQ encrypted'), findsOneWidget);
    expect(find.text('PIR'), findsOneWidget);
  });

  group('the private check notice speaks only for the rows Home shows', () {
    // Seven receives, newest last; Home shows the newest five.
    Future<void> pumpWith(
      WidgetTester tester,
      Set<int> waiting, {
      rust_sync.TransparentStopReason? stop,
    }) async {
      await tester.pumpWidget(
        _appHarness(
          '/home',
          swapEnabled: false,
          privateQueriesEnabled: true,
          syncState: SyncState(
            accountUuid: 'account-1',
            hasAccountScopedData: true,
            transparentAuthority: stop == null
                ? rust_sync.TransparentBalanceAuthority.current
                : rust_sync.TransparentBalanceAuthority.stopped,
            transparentStop: stop,
            recentTransactions: [
              for (var i = 0; i < 7; i++)
                _receivedZecTx(
                  txidHex: 'received-$i',
                  amountZatoshi: (i + 1) * 10_000_000,
                  blockTime: 1_700_000_000 + i,
                  provisional: waiting.contains(i),
                ),
            ],
          ),
        ),
      );
      await _pumpUntilPresent(tester, find.text('Received'));
    }

    testWidgets(
      'an incompatible server replaces checking with recovery guidance',
      (tester) async {
        await pumpWith(tester, {
          5,
          6,
        }, stop: rust_sync.TransparentStopReason.incompatibleServer);
        expect(find.text(testL10n.activityPrivateCheckNotice), findsNothing);
        expect(find.text(testL10n.activityRowCheckingPrivately), findsNothing);
        expect(
          find.text(testL10n.homeTransparentStopIncompatibleServer),
          findsOneWidget,
        );
        expect(find.text('Transparent: Recovery stopped'), findsOneWidget);
        final hint = tester.widget<AppTooltip>(
          find.byKey(const ValueKey('home_transparent_balance_hint')),
        );
        expect(hint.message, testL10n.homeTransparentStopIncompatibleServer);
      },
    );

    testWidgets('waiting rows below the cut show no notice', (tester) async {
      await pumpWith(tester, {0, 1});
      expect(find.text(testL10n.activityPrivateCheckNotice), findsNothing);
    });

    testWidgets('waiting rows Home shows share the notice', (tester) async {
      await pumpWith(tester, {5, 6});
      expect(find.text(testL10n.activityPrivateCheckNotice), findsOneWidget);
    });

    testWidgets('one waiting row is noted too, since rows carry no label', (
      tester,
    ) async {
      await pumpWith(tester, {6});
      expect(find.text(testL10n.activityPrivateCheckNotice), findsOneWidget);
      expect(find.text(testL10n.activityRowCheckingPrivately), findsNothing);
    });
  });

  testWidgets('home recent activity labels Gift Card transactions', (
    tester,
  ) async {
    final created = _sentZecTx(txidHex: 'gift-created');
    final redeemed = _receivedZecTx(
      txidHex: 'gift-redeemed',
      amountZatoshi: 100000,
      blockTime: 1800000001,
    );
    await tester.pumpWidget(
      _appHarness(
        '/home',
        swapEnabled: false,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          recentTransactions: [redeemed, created],
        ),
        giftCardActivityIndex: GiftCardActivityIndex(
          createdTxids: const {'gift-created'},
          redeemedTxids: const {'gift-redeemed'},
          createdMetadataByTxid: {
            'gift-created': GiftCardActivityMetadata(
              claimFeeReserveZatoshi: BigInt.from(10000),
              kind: GiftCardActivityKind.created,
              amountZatoshi: BigInt.from(100000),
              artworkId: 'ruby',
              message: 'Happy birthday!',
            ),
          },
          redeemedMetadataByTxid: {
            'gift-redeemed': GiftCardActivityMetadata(
              kind: GiftCardActivityKind.redeemed,
              amountZatoshi: BigInt.from(100000),
              artworkId: 'crystal',
              message: null,
            ),
          },
        ),
      ),
    );
    await _pumpUntilPresent(tester, find.text('Redeemed a gift card'));

    expect(find.text('Created a gift card'), findsOneWidget);
    expect(find.text('Redeemed a gift card'), findsOneWidget);
    expect(find.text('Sent'), findsNothing);
    expect(find.text('Received'), findsNothing);
  });

  testWidgets('home recent activity suppresses the swap-leg Sent duplicate', (
    tester,
  ) async {
    const depositDisplayOrder =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
    final depositWalletOrder = swapChainTxidToWalletTxidHex(
      depositDisplayOrder,
    )!;

    await tester.pumpWidget(
      _appHarness(
        '/home',
        swapEnabled: true,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          recentTransactions: [_sentZecTx(txidHex: depositWalletOrder)],
        ),
        swapActivityStore: _FakeSwapActivityStore([
          _swapActivityRecord(
            id: 'swap-home-dedupe',
            depositTxHash: depositDisplayOrder,
          ),
        ]),
      ),
    );
    await _pumpUntilPresent(tester, find.text('Swapping...'));

    // The in-flight swap row already carries the signed outgoing amount, so
    // Home hides the standalone Sent broadcast row like the Activity screen.
    expect(find.text('Sent'), findsNothing);
  });

  testWidgets('home checks payouts only for the swaps it shows', (
    tester,
  ) async {
    // One more private payout than Home shows, the oldest first.
    String txid(int i) => i.toRadixString(16).padLeft(64, '0');
    final checked = <String>{};
    await tester.pumpWidget(
      _appHarness(
        '/home',
        swapEnabled: true,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
        ),
        swapActivityStore: _FakeSwapActivityStore([
          for (var i = 0; i < 6; i++)
            _swapActivityRecord(
              id: 'swap-$i',
              status: SwapIntentStatus.complete,
            ).copyWith(
              direction: SwapDirection.externalToZec,
              destinationChainTxHash: txid(i),
              privateAddress: true,
              createdAt: DateTime.utc(2026, 5, 22, i),
            ),
        ]),
        payoutRowsLoader: (_, txids) async {
          checked.addAll(txids);
          return const [];
        },
      ),
    );
    await _pumpUntilPresent(tester, find.text('Swapping...'));
    await tester.pumpAndSettle();

    // Desktop rows title a payout still being found as in progress.
    expect(find.text('Swapping...'), findsNWidgets(5));
    expect(checked, hasLength(5));
    expect(checked, isNot(contains(swapChainTxidToWalletTxidHex(txid(0)))));
  });

  testWidgets('home recent activity keeps the Sent row for refunded swaps', (
    tester,
  ) async {
    const depositDisplayOrder =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
    final depositWalletOrder = swapChainTxidToWalletTxidHex(
      depositDisplayOrder,
    )!;

    await tester.pumpWidget(
      _appHarness(
        '/home',
        swapEnabled: true,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          recentTransactions: [_sentZecTx(txidHex: depositWalletOrder)],
        ),
        swapActivityStore: _FakeSwapActivityStore([
          _swapActivityRecord(
            id: 'swap-home-refunded',
            status: SwapIntentStatus.refunded,
            depositTxHash: depositDisplayOrder,
          ),
        ]),
      ),
    );
    await _pumpUntilPresent(tester, find.text('Swap failed'));

    // Refunded rows render unsigned, so the standalone Sent row stays.
    expect(find.text('Sent'), findsOneWidget);
  });

  testWidgets('home desktop shows transparent balance shield action', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          orchardBalance: BigInt.from(14_312_000_000),
          transparentBalance: BigInt.from(242_000_000),
          canShieldTransparentBalance: true,
          spendableBalance: BigInt.from(14_312_000_000),
          totalBalance: BigInt.from(14_554_000_000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('home_desktop_transparent_balance_strip')),
      findsOneWidget,
    );
    expect(find.text('Transparent: 2.42 ZEC'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('home_shield_balance_button')),
      findsOneWidget,
    );
    expect(find.text('Shield'), findsOneWidget);
  });

  testWidgets('private payment warnings survive hiding both amounts', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        privacyModeEnabled: true,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          percentage: 1,
          transparentAuthority: rust_sync.TransparentBalanceAuthority.lastKnown,
          transparentLastKnownBalance: BigInt.from(242000000),
          transparentPrivate: true,
          transparentCheck: rust_sync.PaymentCheck.failed,
          swapCheck: rust_sync.PaymentCheck.failed,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Partially synced'), findsOneWidget);
    expect(
      find.text('A swap payment or refund may be missing.'),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('home_transparent_balance_hint')),
      findsOneWidget,
    );
    expect(find.textContaining('2.42'), findsNothing);
    expect(find.bySemanticsLabel(RegExp('2[.]42')), findsNothing);
  });

  testWidgets('home desktop shows a stopped recovery with its reason', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          orchardBalance: BigInt.from(14_312_000_000),
          transparentAuthority: rust_sync.TransparentBalanceAuthority.stopped,
          transparentStop: rust_sync.TransparentStopReason.optOutUnfinished,
          transparentPrivate: true,
          spendableBalance: BigInt.from(14_312_000_000),
          totalBalance: BigInt.from(14_312_000_000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('home_desktop_transparent_balance_strip')),
      findsOneWidget,
    );
    expect(
      find.textContaining('Transparent: Recovery stopped'),
      findsOneWidget,
    );
    expect(find.text('Shield'), findsNothing);
    final hint = tester.widget<AppTooltip>(
      find.byKey(const ValueKey('home_transparent_balance_hint')),
    );
    expect(hint.message, contains('Turn it off again'));
  });

  testWidgets('Vizor Vault shielding opens the QR signing page', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        hardwareSignerKind: HardwareSignerKind.vault,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          transparentBalance: BigInt.from(242_000_000),
          canShieldTransparentBalance: true,
          totalBalance: BigInt.from(242_000_000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('home_shield_balance_button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(VaultSigningPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('a kept Vault shield keeps Shield available', (tester) async {
    // The kept shield holds every UTXO, so no new shield can be planned.
    final locked = SyncState(
      accountUuid: 'account-1',
      hasAccountScopedData: true,
      transparentBalance: BigInt.from(242_000_000),
      canShieldTransparentBalance: false,
      totalBalance: BigInt.from(242_000_000),
    );
    await tester.pumpWidget(
      _appHarness(
        '/home',
        hardwareSignerKind: HardwareSignerKind.vault,
        syncState: locked,
        keptVaultShield: true,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('home_shield_balance_button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(VaultSigningPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('Ledger hardware account opens direct shielding approval', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        hardwareSignerKind: HardwareSignerKind.ledger,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          transparentBalance: BigInt.from(242_000_000),
          canShieldTransparentBalance: true,
          totalBalance: BigInt.from(242_000_000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('home_shield_balance_button')));
    await tester.pump();

    expect(
      find.byKey(const ValueKey('ledger_shield_signing_overlay_surface')),
      findsOneWidget,
    );
    expect(find.text('Prepare transaction'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  for (final height in [600.0, 720.0, 900.0]) {
    testWidgets('five skeleton rows match loaded desktop geometry at $height', (
      tester,
    ) async {
      tester.view.physicalSize = Size(1080, height);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final initial = SyncState(
        accountUuid: 'account-1',
        hasBalanceData: true,
        orchardBalance: BigInt.from(250000000),
        totalBalance: BigInt.from(250000000),
      );
      await tester.pumpWidget(_appHarness('/home', syncState: initial));
      await tester.pumpAndSettle();
      final card = find.byKey(const ValueKey('home_desktop_activity_card'));
      final before = tester.getRect(card);
      final rows = [
        for (var i = 0; i < 5; i++)
          tester.getRect(
            find.byKey(ValueKey('home_desktop_activity_skeleton_$i')),
          ),
      ];
      final header = tester.getRect(find.text('Recent activity'));
      final seeAll = tester.getRect(find.text('See all'));
      final balance = tester.getRect(
        find.byKey(const ValueKey('home_desktop_balance_amount_text')),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(HomeScreen)),
      );
      (container.read(syncProvider.notifier) as FakeSyncNotifier).emit(
        initial.copyWith(
          hasRecentTransactionsData: true,
          recentTransactions: [
            for (var i = 0; i < 5; i++)
              _receivedZecTx(
                txidHex: 'geometry-$i',
                amountZatoshi: 100000000,
                blockTime: 1800000000 + i,
              ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.getRect(card), before);
      expect(tester.getRect(find.text('Recent activity')), header);
      expect(tester.getRect(find.text('See all')), seeAll);
      expect(
        tester.getRect(
          find.byKey(const ValueKey('home_desktop_balance_amount_text')),
        ),
        balance,
      );
      for (var i = 0; i < 5; i++) {
        expect(
          tester.getRect(find.byKey(ValueKey('home_desktop_activity_row_$i'))),
          rows[i],
        );
      }
      expect(find.byType(HomeActivitySkeletonRow), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'local card records finish before showing the empty illustration',
    (tester) async {
      final cards = Completer<GiftCardActivityIndex>();
      await tester.pumpWidget(
        _appHarness(
          '/home',
          syncState: _syncedSyncState,
          giftCardActivityFuture: cards.future,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(HomeActivitySkeletonRow), findsNWidgets(5));
      expect(find.text('No activity, yet...'), findsNothing);
      cards.complete(GiftCardActivityIndex.empty);
      await tester.pumpAndSettle();
      expect(find.byType(HomeActivitySkeletonRow), findsNothing);
      expect(find.text('No activity, yet...'), findsOneWidget);
    },
  );

  testWidgets('local card read failure does not look empty or keep skeletons', (
    tester,
  ) async {
    final cards = Completer<GiftCardActivityIndex>();
    await tester.pumpWidget(
      _appHarness(
        '/home',
        syncState: _syncedSyncState,
        giftCardActivityFuture: cards.future,
      ),
    );
    await tester.pumpAndSettle();
    cards.completeError(StateError('local read failed'));
    await tester.pumpAndSettle();
    expect(find.byType(HomeActivitySkeletonRow), findsNothing);
    expect(find.text('Unable to load activity.'), findsOneWidget);
    expect(find.text('No activity, yet...'), findsNothing);
  });

  testWidgets(
    'network sync failure does not classify unread history as empty',
    (tester) async {
      await tester.pumpWidget(
        _appHarness(
          '/home',
          syncState: SyncState(
            accountUuid: 'account-1',
            failure: classifySyncFailure('network: connection failed'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(HomeActivitySkeletonRow), findsNWidgets(5));
      expect(find.text('No activity, yet...'), findsNothing);
    },
  );

  testWidgets('home desktop keeps recovery notice visible', (tester) async {
    await tester.pumpWidget(
      _appHarness('/home', passwordRotationRecoveryFailed: true),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('home_notice_card')), findsOneWidget);
    expect(
      find.text(
        "We couldn't verify the previous password change. Try again or restart Vizor.",
      ),
      findsOneWidget,
    );
  });

  testWidgets(
    'cache miss shows Home with an unloaded balance independently of history',
    (tester) async {
      await tester.pumpWidget(
        _appHarness('/home', syncState: SyncState(accountUuid: 'account-1')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('home_desktop_balance_amount_text')),
        findsOneWidget,
      );
      final amount = tester.widget<Text>(
        find.byKey(const ValueKey('home_desktop_balance_amount_text')),
      );
      expect(amount.data, '—');
      expect(find.byType(HomeActivitySkeletonRow), findsNWidgets(5));
    },
  );

  for (final height in [600.0, 720.0, 900.0]) {
    for (final failed in [false, true]) {
      testWidgets(
        'activity loading and error layout at height=$height failed=$failed',
        (tester) async {
          tester.view.physicalSize = Size(1080, height);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          await tester.pumpWidget(
            _appHarness(
              '/home',
              syncState: SyncState(
                accountUuid: 'account-1',
                hasCachedBalance: true,
                displayTotalBalance: BigInt.from(250000000),
                displayShieldedBalance: BigInt.from(250000000),
                hasRecentTransactionsError: failed,
              ),
            ),
          );
          await tester.pumpAndSettle();
          if (failed) {
            final area = find.byKey(
              const ValueKey('home_desktop_empty_activity'),
            );
            final message = find.text('Unable to load activity.');
            expect(tester.getCenter(message), tester.getCenter(area));
            expect(find.byType(HomeActivitySkeletonRow), findsNothing);
          } else {
            expect(find.byType(HomeActivitySkeletonRow), findsNWidgets(5));
            expect(find.text('Recent activity'), findsOneWidget);
            expect(find.text('See all'), findsOneWidget);
            expect(
              find.byKey(const ValueKey('home_desktop_empty_activity')),
              findsNothing,
            );
          }
          expect(
            find.text('How about running your first ZEC tx?'),
            findsNothing,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('home desktop keeps sync failure notice visible', (tester) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          failure: const SyncFailure(
            kind: SyncFailureKind.network,
            rawMessage: 'network failed',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('home_notice_card')), findsOneWidget);
    expect(find.text(testL10n.syncFailureNetwork), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('private status coverage notice opens privacy settings', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          failure: classifySyncFailure('private status coverage incomplete'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text(
        "Private transaction lookup couldn't determine a transaction's "
        'status. Turn off experimental private queries in Settings to continue '
        'syncing.',
      ),
      findsOneWidget,
    );
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('home_notice_card')),
        matching: find.text('Settings'),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      GoRouterState.of(tester.element(find.byType(SettingsScreen))).uri.path,
      '/settings',
    );
  });

  testWidgets('home desktop retries the Tor route from a Tor failure notice', (
    tester,
  ) async {
    final privacy = _FakeNetworkPrivacyNotifier();
    await tester.pumpWidget(
      _appHarness(
        '/home',
        networkPrivacy: privacy,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          failure: classifySyncFailure(
            'network: network privacy blocked lightwalletd: '
            'Tor connection failed',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text("Tor couldn't connect. Retry, or turn Tor off in Settings."),
      findsOneWidget,
    );
    await tester.tap(find.text('Retry'));
    await tester.pump();

    expect(privacy.retryCalls, 1);
  });

  testWidgets(
    'home desktop retries Tor for the actual automatic endpoint readiness failure',
    (tester) async {
      final privacy = _FakeNetworkPrivacyNotifier();
      await tester.pumpWidget(_appHarness('/home', networkPrivacy: privacy));
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(HomeScreen)),
      );
      final endpoints = container.read(rpcEndpointFailoverProvider.notifier);
      expect(
        isAutomaticRpcEndpointConfig(
          container.read(rpcEndpointFailoverProvider).primary,
        ),
        isTrue,
      );
      Object? readinessError;
      try {
        await endpoints.ensureReady();
      } catch (error) {
        readinessError = error;
      }
      expect(readinessError, isA<StateError>());
      final failure = classifySyncFailure(readinessError!);
      expect(failure.kind, SyncFailureKind.torUnavailable);

      final sync = container.read(syncProvider.notifier) as FakeSyncNotifier;
      sync.emit(
        SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          failure: failure,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text("Tor couldn't connect. Retry, or turn Tor off in Settings."),
        findsOneWidget,
      );
      expect(sync.startSyncs, 0);

      await tester.tap(find.text('Retry'));
      await tester.pump();

      expect(privacy.retryCalls, 1);
      expect(sync.startSyncs, 0);
    },
  );

  testWidgets('home desktop does not re-run a pending Tor disable from Retry', (
    tester,
  ) async {
    // A disable that failed before the runtime switched leaves Tor running
    // with a direct target pending; `retry()` would retry the disable, not
    // the connection the notice is about, so Retry falls back to the sync.
    final privacy = _FakeNetworkPrivacyNotifier(
      initialState: const NetworkPrivacyState(
        torEnabled: true,
        status: NetworkPrivacyConnectionStatus.failed,
        targetTorEnabled: false,
      ),
    );
    await tester.pumpWidget(
      _appHarness(
        '/home',
        networkPrivacy: privacy,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          failure: classifySyncFailure(
            'network: network privacy blocked lightwalletd: '
            'Tor connection failed',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Retry'));
    await tester.pump();

    expect(privacy.retryCalls, 0);
    final sync =
        ProviderScope.containerOf(
              tester.element(find.byType(HomeScreen)),
            ).read(syncProvider.notifier)
            as FakeSyncNotifier;
    expect(sync.startSyncs, 1);
  });

  testWidgets('home desktop scrolls notice and activity together', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 520);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      _appHarness(
        '/home',
        swapEnabled: true,
        passwordRotationRecoveryFailed: true,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          orchardBalance: BigInt.from(14_312_000_000),
          spendableBalance: BigInt.from(14_312_000_000),
          totalBalance: BigInt.from(14_312_000_000),
        ),
        swapActivityStore: _FakeSwapActivityStore([
          for (var index = 0; index < 5; index++)
            _swapActivityRecord(id: 'swap-scroll-$index'),
        ]),
      ),
    );
    await _pumpUntilPresent(tester, find.text('Swapping...'));

    final scrollViewFinder = find.byKey(
      const ValueKey('home_desktop_scroll_view'),
    );
    final scrollableFinder = find.descendant(
      of: scrollViewFinder,
      matching: find.byType(Scrollable),
    );
    final scrollableState = tester.state<ScrollableState>(scrollableFinder);

    expect(tester.getSize(scrollViewFinder).width, greaterThan(420));
    expect(find.byKey(const ValueKey('home_notice_card')), findsOneWidget);
    expect(scrollableState.position.maxScrollExtent, greaterThan(0));

    await tester.drag(scrollViewFinder, const Offset(0, -120));
    await tester.pumpAndSettle();

    expect(scrollableState.position.pixels, greaterThan(0));
  });

  testWidgets('display progress ticks do not rebuild desktop Home content', (
    tester,
  ) async {
    final initial = SyncState(
      accountUuid: 'account-1',
      hasAccountScopedData: true,
      percentage: 1,
      orchardBalance: BigInt.from(100000000),
      spendableBalance: BigInt.from(100000000),
      totalBalance: BigInt.from(100000000),
      recentTransactions: [
        _receivedZecTx(
          txidHex: 'display-progress-home-row',
          amountZatoshi: 100000000,
          blockTime: 1800000000,
        ),
      ],
    );

    await tester.pumpWidget(_appHarness('/home', syncState: initial));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ZcashWalletApp)),
    );
    (container.read(syncProvider.notifier) as FakeSyncNotifier).emit(
      initial.copyWith(
        isSyncing: true,
        percentage: 0.4,
        displayTargetPercentage: 0.5,
        displayTargetBlocks: 10,
      ),
    );
    await tester.pump();

    final balanceFinder = find.byKey(
      const ValueKey('home_desktop_balance_amount_text'),
    );
    final activityFinder = find.byKey(
      const ValueKey('home_desktop_activity_row_0'),
    );
    final balanceBeforeTicks = tester.widget(balanceFinder);
    final activityBeforeTicks = tester.widget(activityFinder);

    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.widget(balanceFinder), same(balanceBeforeTicks));
    expect(tester.widget(activityFinder), same(activityBeforeTicks));
  });
}

SwapIntentRecord _swapActivityRecord({
  required String id,
  SwapIntentStatus status = SwapIntentStatus.processing,
  String? depositTxHash,
}) {
  return SwapIntentRecord(
    id: id,
    providerLabel: 'NEAR Intents',
    pairText: 'ZEC -> USDC',
    sellAmountText: '1.0000 ZEC',
    receiveEstimateText: '70.170000 USDC',
    status: status,
    nextAction: status.name,
    direction: SwapDirection.zecToExternal,
    externalAsset: SwapAsset.usdc,
    depositAddress: 't1home-deposit',
    depositTxHash: depositTxHash,
    providerQuoteId: 'quote-$id',
    accountUuid: 'account-1',
    createdAt: DateTime.utc(2026, 5, 22, 10),
    updatedAt: DateTime.utc(2026, 5, 22, 10),
  );
}

rust_sync.TransactionInfo _sentZecTx({required String txidHex}) {
  return rust_sync.TransactionInfo(
    txidHex: txidHex,
    minedHeight: BigInt.from(2000000),
    expiredUnmined: false,
    accountBalanceDelta: -100000000,
    fee: BigInt.from(15000),
    feeState: rust_sync.TransactionFeeState.known,
    detailsComplete: true,
    provisional: false,
    amountIncludesFee: false,
    blockTime: BigInt.from(1800000000),
    isTransparent: false,
    txKind: 'sent',
    displayAmount: BigInt.from(100000000),
    displayPool: 'shielded',
    createdTime: BigInt.from(1800000000),
  );
}

rust_sync.TransactionInfo _receivedZecTx({
  bool? hybridEncryption,
  bool? discoveredByPir,
  required String txidHex,
  required int amountZatoshi,
  required int blockTime,
  bool provisional = false,
}) {
  return rust_sync.TransactionInfo(
    hybridEncryption: hybridEncryption,
    discoveredByPir: discoveredByPir,
    txidHex: txidHex,
    minedHeight: BigInt.from(2000000),
    expiredUnmined: false,
    accountBalanceDelta: amountZatoshi,
    fee: BigInt.zero,
    feeState: rust_sync.TransactionFeeState.notApplicable,
    detailsComplete: true,
    provisional: provisional,
    awaitsPrivateCheck: provisional,
    amountIncludesFee: false,
    blockTime: BigInt.from(blockTime),
    isTransparent: false,
    txKind: 'received',
    displayAmount: BigInt.from(amountZatoshi),
    displayPool: 'shielded',
    createdTime: BigInt.from(blockTime),
  );
}

rust_sync.TransactionInfo _pendingReceivingTx({required String txidHex}) {
  return rust_sync.TransactionInfo(
    txidHex: txidHex,
    minedHeight: BigInt.zero,
    expiredUnmined: false,
    accountBalanceDelta: 123450000,
    fee: BigInt.zero,
    feeState: rust_sync.TransactionFeeState.notApplicable,
    detailsComplete: true,
    provisional: false,
    amountIncludesFee: false,
    blockTime: BigInt.zero,
    isTransparent: false,
    txKind: 'receiving',
    displayAmount: BigInt.from(123450000),
    displayPool: 'shielded',
    createdTime: BigInt.zero,
  );
}

rust_sync.MigrationStatus _migrationStatus(
  String phase, {
  String? activeRunId,
  List<rust_sync.MigrationPartStatus> parts = const [],
}) {
  return rust_sync.MigrationStatus(
    phase: phase,
    activeRunId: activeRunId,
    targetValuesZatoshi: frb.Uint64List(0),
    preparedNoteCount: 0,
    denominationConfirmationCount: 0,
    denominationConfirmationTarget: 0,
    denominationSplitCompletedCount: 0,
    denominationSplitTotalCount: 0,
    pendingTxCount: 0,
    broadcastedTxCount: 0,
    confirmedTxCount: 0,
    totalCount: 0,
    signedChildPcztCount: 0,
    pendingSplitStageCount: 0,
    canAbandon: false,
    signingBatchLimit: 0,
    scheduleMeanDelayBlocks: 144,
    scheduleMaxDelayBlocks: 576,
    scheduledBroadcasts: const [],
    parts: parts,
  );
}

Widget _appHarness(
  String initialLocation, {
  bool quantumSafe = false,
  List<Override> overrides = const [],
  Map<String, ActivityEta>? etaLabels,
  GoRouter? router,
  bool? swapEnabled,
  bool privacyModeEnabled = false,
  bool passwordRotationRecoveryFailed = false,
  double? priceChange24hPct,
  SyncState? syncState,
  FakeSyncNotifier? syncNotifier,
  SwapActivityStore? swapActivityStore,
  SwapPayoutRowsLoader? payoutRowsLoader,
  GiftCardActivityIndex? giftCardActivityIndex,
  Future<GiftCardActivityIndex>? giftCardActivityFuture,
  ThemeMode themeMode = ThemeMode.system,
  IronwoodHomeMigrationCtaState ironwoodHomeMigrationCtaState =
      const IronwoodHomeMigrationCtaState.hidden(),
  IronwoodHomeBalancePresentationMode? ironwoodHomeBalancePresentationMode,
  rust_sync.MigrationStatus? migrationCoordinatorStatus,
  IronwoodMigrationFlowData? ironwoodMigrationFlowData,
  OrchardMigrationStatusGetter? migrationStatusGetter,
  bool failIfMigrationResolverLoads = false,
  _FakeNetworkPrivacyNotifier? networkPrivacy,
  HardwareSignerKind? hardwareSignerKind,
  bool privateQueriesEnabled = false,
  bool keptVaultShield = false,
}) {
  return ProviderScope(
    overrides: [
      if (keptVaultShield)
        vaultShieldRetryProvider.overrideWith(_KeptVaultShield.new),
      ...overrides,
      if (quantumSafe) postQuantumActiveProvider.overrideWithValue(true),
      if (etaLabels != null)
        activityEtaLabelsProvider.overrideWithValue(etaLabels),
      if (networkPrivacy != null)
        networkPrivacyProvider.overrideWith(() => networkPrivacy),
      zecMarketDataSourceProvider.overrideWithValue(
        _FakeMarketDataSource(priceChange24hPct),
      ),
      zecMarketDataCacheProvider.overrideWithValue(FakeZecMarketDataCache()),
      appBootstrapProvider.overrideWithValue(
        _bootstrap(
          initialLocation,
          privacyModeEnabled: privacyModeEnabled,
          passwordRotationRecoveryFailed: passwordRotationRecoveryFailed,
          themeMode: themeMode,
          hardwareSignerKind: hardwareSignerKind,
        ),
      ),
      syncProvider.overrideWith(
        () => syncNotifier ?? FakeSyncNotifier(syncState ?? _syncedSyncState),
      ),
      if (privateQueriesEnabled)
        enhancePirProvider.overrideWith(() => FakeEnhancePirNotifier(true)),
      ledgerSignedOperationServiceProvider.overrideWithValue(
        const _EmptyLedgerSignedOperationService(),
      ),
      ledgerOperationCancellerProvider.overrideWithValue(() async {}),
      paySelectedAssetStoreProvider.overrideWithValue(
        const _FakePaySelectedAssetStore(),
      ),
      homeMigrationCtaPulseMotionEnabledProvider.overrideWithValue(false),
      if (swapEnabled != null)
        swapFeatureEnabledProvider.overrideWithValue(swapEnabled),
      swapIntentProvider.overrideWithValue(const _FakeSwapProvider()),
      if (swapActivityStore != null)
        swapActivityStoreProvider.overrideWithValue(swapActivityStore),
      if (payoutRowsLoader != null)
        swapPayoutRowsLoaderProvider.overrideWithValue(payoutRowsLoader),
      giftCardActivityIndexProvider.overrideWith(
        (ref, accountUuid) async =>
            giftCardActivityFuture ??
            giftCardActivityIndex ??
            GiftCardActivityIndex.empty,
      ),
      if (swapActivityStore == null)
        swapActivityRowItemsProvider.overrideWith(
          (ref, accountUuid) async => const [],
        ),
      ironwoodHomeMigrationCtaProvider.overrideWith((ref) async {
        return ironwoodHomeMigrationCtaState;
      }),
      ironwoodHomeMigrationPresentationProvider.overrideWithValue(
        ironwoodHomeMigrationCtaState,
      ),
      ironwoodHomeBalancePresentationProvider.overrideWithValue(
        ironwoodHomeBalancePresentationMode ??
            (ironwoodHomeMigrationCtaState.mode ==
                    IronwoodHomeMigrationCtaMode.resume
                ? IronwoodHomeBalancePresentationMode.ironwoodOnly
                : IronwoodHomeBalancePresentationMode.allShielded),
      ),
      if (migrationCoordinatorStatus != null)
        ironwoodMigrationCoordinatorProvider.overrideWith(
          () => _FakeMigrationCoordinator(migrationCoordinatorStatus),
        ),
      ironwoodMigrationRouteCtaProvider.overrideWith((ref) {
        if (failIfMigrationResolverLoads) {
          throw StateError('migration resolver should not load');
        }
        return ironwoodHomeMigrationCtaState;
      }),
      if (ironwoodMigrationFlowData != null)
        ironwoodMigrationFlowDataProvider.overrideWith((ref) {
          return ironwoodMigrationFlowData;
        }),
      if (migrationStatusGetter != null)
        walletDbPathGetterProvider.overrideWithValue(
          () async => '/tmp/wallet.db',
        ),
      if (migrationStatusGetter != null)
        orchardMigrationStatusGetterProvider.overrideWithValue(
          migrationStatusGetter,
        ),
      if (migrationStatusGetter != null)
        ironwoodMigrationInputsProvider.overrideWithValue(
          IronwoodMigrationInputs(
            ironwoodActiveAtTip: true,
            network: 'main',
            accountUuid: 'account-1',
            accountName: 'Account 1',
            profilePictureId: 'pfp-03',
            hasAccountScopedData: true,
            isSyncing: false,
            isBackgroundMode: false,
            isSyncComplete: true,
            hasSyncFailure: false,
            orchardBalance: syncState?.orchardBalance ?? BigInt.zero,
            orchardPendingBalance:
                syncState?.orchardPendingBalance ?? BigInt.zero,
            ironwoodBalance: syncState?.ironwoodBalance ?? BigInt.zero,
            ironwoodPendingBalance:
                syncState?.ironwoodPendingBalance ?? BigInt.zero,
          ),
        ),
    ],
    child: router == null
        ? const ZcashWalletApp()
        : MaterialApp.router(
            localizationsDelegates: appLocalizationsDelegates,
            routerConfig: router,
            builder: (_, child) =>
                AppTheme(data: AppThemeData.dark, child: child!),
          ),
  );
}

class _EmptyLedgerSignedOperationService
    implements LedgerSignedOperationService {
  const _EmptyLedgerSignedOperationService();

  @override
  Future<List<LedgerSignedOperationMetadata>> list() async => const [];

  @override
  Future<String?> checkpoint({
    required String operationId,
    required String accountUuid,
    required LedgerSignedOperationKind kind,
    required List<int> pcztWithProofsBytes,
    required List<int> pcztWithSignaturesBytes,
    String? externalRef,
  }) => throw UnimplementedError();

  @override
  Future<LedgerSignedOperationBroadcastResult> broadcast({
    required String operationId,
    String? spendParamsPath,
    String? outputParamsPath,
  }) => throw UnimplementedError();

  @override
  Future<void> acknowledge(String operationId) => throw UnimplementedError();
}

/// Taps Home's Send for a quantum-safe account and returns the `/send` extra.
Future<Object?> _sendExtraFromHome(WidgetTester tester, SyncState sync) async {
  Object? extra;
  final router = GoRouter(
    initialLocation: '/home',
    routes: [
      GoRoute(path: '/home', builder: (_, _) => const HomeScreen()),
      GoRoute(
        path: '/send',
        builder: (_, state) {
          extra = state.extra;
          return const Text('send route');
        },
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    _appHarness('/home', router: router, syncState: sync, quantumSafe: true),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('home_desktop_send_button')));
  await tester.pumpAndSettle();
  expect(find.text('send route'), findsOneWidget);
  return extra;
}

Future<void> _pumpUntilPresent(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isNotEmpty) return;
  }
}

AppBootstrapState _bootstrap(
  String initialLocation, {
  required bool privacyModeEnabled,
  required bool passwordRotationRecoveryFailed,
  required ThemeMode themeMode,
  HardwareSignerKind? hardwareSignerKind,
}) {
  return AppBootstrapState(
    initialLocation: initialLocation,
    initialAccountState: AccountState(
      accounts: [
        AccountInfo(
          uuid: 'account-1',
          name: 'Account 1',
          order: 0,
          isHardware: hardwareSignerKind != null,
          zip32AccountIndex: hardwareSignerKind == HardwareSignerKind.vault
              ? 0
              : null,
          hardwareSignerKind: hardwareSignerKind,
        ),
      ],
      activeAccountUuid: 'account-1',
      activeAddress: 'u1testaddress',
    ),
    initialSyncSnapshot: AppSyncSnapshot.empty,
    network: 'main',
    rpcEndpointConfig: defaultRpcEndpointConfig('main'),
    themeMode: themeMode,
    privacyModeEnabled: privacyModeEnabled,
    isPasswordConfigured: true,
    isUnlocked: true,
    passwordRotationRecoveryFailed: passwordRotationRecoveryFailed,
  );
}

final _syncedSyncState = SyncState(
  accountUuid: 'account-1',
  hasAccountScopedData: true,
);

/// Nothing Shielded or transparent, 4.8 ZEC in the vault.
final _vaultOnlySyncState = SyncState(
  accountUuid: 'account-1',
  hasAccountScopedData: true,
  quantumSafeSnapshot: QuantumSafeBalanceSnapshot(
    total: BigInt.from(480000000),
    spendable: BigInt.from(480000000),
    tipHeight: 100,
  ),
);

class _FakeMigrationCoordinator extends IronwoodMigrationCoordinator {
  _FakeMigrationCoordinator(this.previewStatus);

  final rust_sync.MigrationStatus previewStatus;

  @override
  IronwoodMigrationCoordinatorState build() {
    return IronwoodMigrationCoordinatorState(
      statuses: {'account-1': previewStatus},
    );
  }
}

class _FakeMarketDataSource implements ZecMarketDataSource {
  const _FakeMarketDataSource(this.change24hPct);

  final double? change24hPct;

  @override
  Future<ZecMarketData?> fetchMarketData() async {
    return ZecMarketData(usdPrice: 70, change24hPct: change24hPct);
  }
}

class _FakePaySelectedAssetStore implements PaySelectedAssetStore {
  const _FakePaySelectedAssetStore();

  @override
  Future<SwapAsset?> loadSelectedAsset({required String accountUuid}) async {
    return null;
  }

  @override
  Future<void> saveSelectedAsset({
    required String accountUuid,
    required SwapAsset asset,
  }) async {}
}

class _FakeSwapActivityStore implements SwapActivityStore {
  const _FakeSwapActivityStore(this.records);

  final List<SwapIntentRecord> records;

  @override
  Future<List<SwapIntentRecord>> loadRecords({
    required String accountUuid,
  }) async {
    return [
      for (final record in records)
        if (record.accountUuid == accountUuid) record,
    ];
  }

  @override
  Future<void> saveRecords({
    required String accountUuid,
    required List<SwapIntentRecord> records,
  }) async {}

  @override
  Future<void> deleteForAccount({required String accountUuid}) async {}
}

class _FakeSwapProvider implements SwapProvider, SwapPricingProvider {
  const _FakeSwapProvider();

  @override
  String get providerLabel => 'NEAR Intents';

  @override
  Future<List<SwapAsset>> listSupportedExternalAssets() async {
    return const [SwapAsset.usdc];
  }

  @override
  Future<SwapPricingSnapshot> loadPricingSnapshot({
    bool forceRefresh = false,
  }) async {
    return SwapPricingSnapshot(
      usdPrices: {SwapAsset.zec: 70, SwapAsset.usdc: 1},
    );
  }

  @override
  Future<SwapQuote> quote(SwapQuoteRequest request) {
    throw UnimplementedError();
  }

  @override
  Future<SwapIntentSnapshot> startSwap(SwapQuote quote) {
    throw UnimplementedError();
  }

  @override
  Future<SwapIntentSnapshot> getStatus(String intentId, {String? depositMemo}) {
    throw UnimplementedError();
  }

  @override
  Future<SwapIntentSnapshot> submitDepositTransaction({
    required String depositAddress,
    required String txHash,
    String? depositMemo,
    String? nearSenderAccount,
  }) {
    throw UnimplementedError();
  }
}

/// Stands in for the live route so the notice's Retry can be observed
/// without a Tor bootstrap: the real `retry()` would call `setTorEnabled`.
class _FakeNetworkPrivacyNotifier extends NetworkPrivacyNotifier {
  _FakeNetworkPrivacyNotifier({
    this.initialState = const NetworkPrivacyState(
      torEnabled: true,
      status: NetworkPrivacyConnectionStatus.failed,
    ),
  });

  final NetworkPrivacyState initialState;
  var retryCalls = 0;

  @override
  NetworkPrivacyState build() => initialState;

  @override
  Future<void> retry() async {
    retryCalls++;
  }
}

String _desktopHeroText(WidgetTester tester) {
  final text = tester.widget<Text>(
    find.byKey(const ValueKey('home_desktop_balance_amount_text')),
  );
  return text.data ?? text.textSpan!.toPlainText();
}

class _KeptVaultShield extends VaultShieldRetry {
  @override
  Set<String> build() {
    super.build();
    return const {'account-1'};
  }
}

// ignore_for_file: depend_on_referenced_packages
// widgetbook is dev-only; see `widgetbook.dart` for the boundary.

import 'dart:math' as math;

import 'package:flutter/material.dart' show MaterialApp, ThemeMode;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../src/app_bootstrap.dart';
import '../src/core/config/rpc_endpoint_config.dart';
import '../src/core/l10n/app_language.dart';
import '../src/core/l10n/locale_typography.dart';
import '../src/core/layout/mobile/app_mobile_sheet.dart';
import '../src/core/profile_pictures.dart';
import '../src/core/theme/app_theme.dart';
import '../src/features/receive/screens/mobile/mobile_receive_screen.dart';
import '../src/features/receive/screens/receive_screen.dart';
import '../src/features/receive/widgets/mobile/receive_address_info_sheet.dart';
import '../src/features/receive/widgets/mobile/receive_options_sheet.dart';
import '../src/features/receive/widgets/receive_desktop_preview.dart';
import '../src/features/receive/widgets/receive_address_widgets.dart';
import '../src/features/receive/widgets/transparent_receive_selector.dart';
import '../src/providers/account_provider.dart';
import '../src/providers/receive_address_provider.dart';
import '../src/providers/sync_provider.dart';
import '../src/providers/zec_price_change_provider.dart';

/// The production desktop pane, for locale captures rather than the static
/// Figma mockup below. All wallet state and addresses are deterministic.
Widget buildReceiveDesktopLiveShieldedUseCase(BuildContext context) =>
    const _ReceiveDesktopLiveHarness(type: ReceiveAddressType.shielded);

Widget buildReceiveDesktopLiveTransparentUseCase(BuildContext context) =>
    const _ReceiveDesktopLiveHarness(type: ReceiveAddressType.transparent);

/// NU8 remains enabled while displaying Shielded, so captures reserve the
/// exact same stage as the Legacy and Post-quantum fixtures.
Widget buildReceiveDesktopNu8ShieldedUseCase(BuildContext context) =>
    const _ReceiveDesktopLiveHarness(
      type: ReceiveAddressType.shielded,
      bonsai: true,
    );
Widget buildReceiveMobileNu8ShieldedUseCase(BuildContext context) =>
    const _ReceiveMobileHarness(
      type: ReceiveAddressType.shielded,
      bonsai: true,
    );

Widget buildReceiveDesktopQuantumSafeUseCase(BuildContext context) =>
    const _ReceiveDesktopLiveHarness(
      type: ReceiveAddressType.transparent,
      bonsai: true,
    );
Widget buildReceiveDesktopPrivateQueriesUseCase(BuildContext context) =>
    const _ReceiveDesktopLiveHarness(
      type: ReceiveAddressType.transparent,
      bonsai: true,
      privateQueries: true,
    );
Widget buildReceiveDesktopPrivateQueriesSlowUseCase(BuildContext context) =>
    const _ReceiveDesktopLiveHarness(
      type: ReceiveAddressType.transparent,
      bonsai: true,
      privateQueries: true,
      slowServer: true,
    );
Widget buildReceiveMobilePrivateQueriesUseCase(BuildContext context) =>
    const _ReceiveMobileHarness(
      type: ReceiveAddressType.transparent,
      bonsai: true,
      privateQueries: true,
    );
Widget buildReceiveMobilePrivateQueriesSlowUseCase(BuildContext context) =>
    const _ReceiveMobileHarness(
      type: ReceiveAddressType.transparent,
      bonsai: true,
      privateQueries: true,
      slowServer: true,
    );
Widget buildReceiveDesktopLegacyUseCase(BuildContext context) =>
    const _ReceiveDesktopLiveHarness(
      type: ReceiveAddressType.transparent,
      bonsai: true,
      kind: TransparentReceiveKind.legacy,
    );
Widget buildReceiveDesktopSubtypeTransitionUseCase(BuildContext context) =>
    MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: false),
      child: const _ReceiveDesktopLiveHarness(
        type: ReceiveAddressType.transparent,
        bonsai: true,
      ),
    );
Widget buildReceiveMobileSubtypeTransitionUseCase(BuildContext context) =>
    MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: false),
      child: const _ReceiveMobileHarness(
        type: ReceiveAddressType.transparent,
        bonsai: true,
      ),
    );
Widget buildReceiveMobileQuantumSafeUseCase(BuildContext context) =>
    const _ReceiveMobileHarness(
      type: ReceiveAddressType.transparent,
      bonsai: true,
    );
Widget buildReceiveMobileLegacyUseCase(BuildContext context) =>
    const _ReceiveMobileHarness(
      type: ReceiveAddressType.transparent,
      bonsai: true,
      kind: TransparentReceiveKind.legacy,
    );

class _ReceiveDesktopLiveHarness extends StatefulWidget {
  const _ReceiveDesktopLiveHarness({
    required this.type,
    this.bonsai = false,
    this.privateQueries = false,
    this.slowServer = false,
    this.kind = TransparentReceiveKind.quantumSafe,
  });

  final ReceiveAddressType type;
  final bool bonsai;

  /// No private query server could load the Post-quantum address.
  final bool privateQueries;

  /// The server works but has not finished, rather than failing.
  final bool slowServer;
  final TransparentReceiveKind kind;

  @override
  State<_ReceiveDesktopLiveHarness> createState() =>
      _ReceiveDesktopLiveHarnessState();
}

class _ReceiveDesktopLiveHarnessState
    extends State<_ReceiveDesktopLiveHarness> {
  late final _router = GoRouter(
    initialLocation: '/receive',
    routes: [
      GoRoute(
        path: '/receive',
        builder: (_, _) => ReceiveScreen(
          initialType: widget.type,
          initialTransparentKind: widget.kind,
        ),
      ),
    ],
  );

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(_mobileReceiveBootstrap),
      quantumSafeReceiveAvailableProvider.overrideWithValue(widget.bonsai),
      if (widget.bonsai)
        bonsaiReceiveAddressProvider.overrideWith2(
          widget.privateQueries
              ? (uuid) => _WidgetbookPrivateQueriesBonsai(
                  uuid,
                  slow: widget.slowServer,
                )
              : _WidgetbookBonsaiAddress.new,
        ),
      syncProvider.overrideWith(() => _WidgetbookSyncNotifier()),
      receiveAddressServiceProvider.overrideWithValue(
        const _WidgetbookReceiveAddressService(),
      ),
      zecLiveUsdUnitPriceProvider.overrideWithValue(70),
    ],
    child: MaterialApp.router(
      debugShowCheckedModeBanner: false,
      locale: Localizations.localeOf(context),
      supportedLocales: appSupportedLocales(preview: true),
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: _router,
      builder: (_, child) => LocaleTypography(child: child!),
    ),
  );
}

Widget buildReceiveDesktopShieldedUseCase(BuildContext context) {
  return const _ReceiveDesktopHarness(
    state: ReceiveDesktopPreviewState.shielded,
  );
}

Widget buildReceiveDesktopTransparentUseCase(BuildContext context) {
  return const _ReceiveDesktopHarness(
    state: ReceiveDesktopPreviewState.transparent,
  );
}

Widget buildReceiveDesktopShieldedModalUseCase(BuildContext context) {
  return const _ReceiveDesktopHarness(
    state: ReceiveDesktopPreviewState.shieldedModal,
  );
}

Widget buildReceiveDesktopTransparentModalUseCase(BuildContext context) {
  return const _ReceiveDesktopHarness(
    state: ReceiveDesktopPreviewState.transparentModal,
  );
}

/// Receive with the "Request ZEC" entry under the copy button.
///
/// Mirrors the live desktop copy/share row and the labelled request below.
Widget buildReceiveDesktopRequestEntryUseCase(BuildContext context) {
  return const _ReceiveDesktopHarness(
    state: ReceiveDesktopPreviewState.shieldedRequestEntry,
  );
}

Widget buildReceiveDesktopTransparentRequestEntryUseCase(BuildContext context) {
  return const _ReceiveDesktopHarness(
    state: ReceiveDesktopPreviewState.transparentRequestEntry,
  );
}

Widget buildReceiveMobileShieldedUseCase(BuildContext context) {
  return const _ReceiveMobileHarness(type: ReceiveAddressType.shielded);
}

Widget buildReceiveMobileTransparentUseCase(BuildContext context) {
  return const _ReceiveMobileHarness(type: ReceiveAddressType.transparent);
}

Widget buildReceiveMobileShieldedSheetUseCase(BuildContext context) {
  return const _ReceiveMobileSheetHarness(type: ReceiveAddressType.shielded);
}

Widget buildReceiveMobileTransparentSheetUseCase(BuildContext context) {
  return const _ReceiveMobileSheetHarness(type: ReceiveAddressType.transparent);
}

Widget buildReceiveMobileOptionsSheetUseCase(BuildContext context) {
  return const _ReceiveOptionsSheetHarness();
}

class _ReceiveDesktopHarness extends StatelessWidget {
  const _ReceiveDesktopHarness({required this.state});

  final ReceiveDesktopPreviewState state;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return ColoredBox(
      color: colors.background.window,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxWidth = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : ReceiveDesktopPreview.size.width;
          final maxHeight = constraints.maxHeight.isFinite
              ? constraints.maxHeight
              : ReceiveDesktopPreview.size.height;
          final contentWidth = math.max(320.0, maxWidth);
          final contentHeight = math.max(240.0, maxHeight);
          final scale = math.min(
            contentWidth / ReceiveDesktopPreview.size.width,
            contentHeight / ReceiveDesktopPreview.size.height,
          );

          return Center(
            child: SizedBox(
              width: ReceiveDesktopPreview.size.width * scale,
              height: ReceiveDesktopPreview.size.height * scale,
              child: FittedBox(
                fit: BoxFit.contain,
                child: ReceiveDesktopPreview(state: state),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _ReceiveMobileHarness extends StatelessWidget {
  const _ReceiveMobileHarness({
    required this.type,
    this.bonsai = false,
    this.privateQueries = false,
    this.slowServer = false,
    this.kind = TransparentReceiveKind.quantumSafe,
  });

  final ReceiveAddressType type;
  final bool bonsai;

  /// No private query server could load the Post-quantum address.
  final bool privateQueries;

  /// The server works but has not finished, rather than failing.
  final bool slowServer;
  final TransparentReceiveKind kind;

  @override
  Widget build(BuildContext context) {
    return ProviderScope(
      overrides: [
        appBootstrapProvider.overrideWithValue(_mobileReceiveBootstrap),
        quantumSafeReceiveAvailableProvider.overrideWithValue(bonsai),
        if (bonsai)
          bonsaiReceiveAddressProvider.overrideWith2(
            privateQueries
                ? (uuid) =>
                      _WidgetbookPrivateQueriesBonsai(uuid, slow: slowServer)
                : _WidgetbookBonsaiAddress.new,
          ),
        syncProvider.overrideWith(() => _WidgetbookSyncNotifier()),
        receiveAddressServiceProvider.overrideWithValue(
          const _WidgetbookReceiveAddressService(),
        ),
      ],
      child: SizedBox(
        width: 393,
        height: 852,
        child: MobileReceiveScreen(
          initialType: type,
          initialTransparentKind: kind,
        ),
      ),
    );
  }
}

class _ReceiveMobileSheetHarness extends StatelessWidget {
  const _ReceiveMobileSheetHarness({required this.type});

  final ReceiveAddressType type;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SizedBox(
      width: 393,
      height: 852,
      child: Stack(
        children: [
          Positioned.fill(child: _ReceiveMobileHarness(type: type)),
          Positioned.fill(
            child: ColoredBox(color: colors.background.neutralScrim),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: IgnorePointer(
              child: MobileModalCard(
                child: ReceiveAddressInfoSheet(type: type),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The mobile Home Receive sheet over the scrim, at the 393x852 artboard.
class _ReceiveOptionsSheetHarness extends StatelessWidget {
  const _ReceiveOptionsSheetHarness();

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SizedBox(
      width: 393,
      height: 852,
      child: Stack(
        children: [
          Positioned.fill(child: ColoredBox(color: colors.background.window)),
          Positioned.fill(
            child: ColoredBox(color: colors.background.neutralScrim),
          ),
          const Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: IgnorePointer(
              child: MobileModalCard(child: ReceiveOptionsSheet()),
            ),
          ),
        ],
      ),
    );
  }
}

const _mobileShieldedAddress =
    'u1tvg2412a23kshieldedaddress000000000000000000000000k64123hhq6d';
const _mobileTransparentAddress = 't1aWwWwqk3jYGkZc7nLGuTvuM8hDywMZCo';

const _mobileAccountState = AccountState(
  accounts: [
    AccountInfo(
      uuid: 'widgetbook-receive',
      name: 'Account Name',
      order: 0,
      profilePictureId: kDefaultProfilePictureId,
    ),
  ],
  activeAccountUuid: 'widgetbook-receive',
  activeAddress: _mobileShieldedAddress,
);

final _mobileReceiveBootstrap = AppBootstrapState(
  initialLocation: '/receive',
  initialAccountState: _mobileAccountState,
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: defaultRpcEndpointConfig('main'),
  themeMode: ThemeMode.dark,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

class _WidgetbookSyncNotifier extends SyncNotifier {
  @override
  Future<SyncState> build() async => SyncState(
    accountUuid: _mobileAccountState.activeAccountUuid,
    hasAccountScopedData: true,
    percentage: 1,
  );
}

class _WidgetbookReceiveAddressService implements ReceiveAddressService {
  const _WidgetbookReceiveAddressService();

  @override
  String? getCachedTransparentAddress(String accountUuid) =>
      _mobileTransparentAddress;

  @override
  Future<String> loadShieldedAddress({
    required String accountUuid,
    String? currentShieldedAddress,
  }) async => currentShieldedAddress ?? _mobileShieldedAddress;

  @override
  Future<String> loadTransparentReceiveAddress({
    required String accountUuid,
  }) async => _mobileTransparentAddress;

  @override
  Future<String> renewShieldedAddress({required String accountUuid}) async =>
      _mobileShieldedAddress;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _WidgetbookPrivateQueriesBonsai extends BonsaiReceiveAddressNotifier {
  _WidgetbookPrivateQueriesBonsai(super.accountUuid, {required this.slow});
  final bool slow;
  @override
  AsyncValue<String> build() => AsyncError(
    // l10n-ignore: Rust's errors, matched rather than shown
    slow
        ? 'private post-quantum discovery is still catching up' // l10n-ignore
        : 'private post-quantum discovery failed: server unavailable',
    StackTrace.empty,
  );
}

class _WidgetbookBonsaiAddress extends BonsaiReceiveAddressNotifier {
  _WidgetbookBonsaiAddress(super.accountUuid);
  @override
  AsyncValue<String> build() => const AsyncData(
    'turegtest1qx8f9d2k7m2pq4vz6wl0n3h5s8t2c7r9y4e6u1a3j5g7b9d2k7m2xa0',
  );
}

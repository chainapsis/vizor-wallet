// ignore_for_file: depend_on_referenced_packages
// DEV-ONLY, UNCOMMITTED. Deterministic captures of what a user actually sees
// after opening a ZIP-321 `zcash:` payment link. Mirrors the provider/Rust
// fakes already used by test/features/send/send_screen_test.dart and the
// Widgetbook mobile send harness, so nothing here touches production storage,
// network, wallet, or Rust state.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../src/app_bootstrap.dart';
import '../src/core/config/rpc_endpoint_config.dart';
import '../src/features/address_book/models/address_book_contact.dart';
import '../src/features/address_book/providers/address_book_provider.dart';
import '../src/features/migration/providers/ironwood_migration_announcement_provider.dart';
import '../src/features/send/models/send_prefill_args.dart';
import '../src/features/send/screens/mobile/mobile_send_screen.dart';
import '../src/features/send/screens/send_screen.dart';
import '../src/features/send/services/recent_send_recipients.dart';
import '../src/features/send/services/send_proving_key_warmup.dart';
import '../src/features/send/widgets/send_recipient_resolver.dart';
import '../src/providers/account_models.dart';
import '../src/providers/sync_provider.dart';
import '../src/providers/zec_price_change_provider.dart';
import '../src/rust/api/sync.dart' as rust_sync;
import '../src/rust/frb_generated.dart';

/// The exact payment link used for the OS-level runtime evidence.
const zip321UnifiedAddress =
    'u1l8xunezsvhq8fgzfl7404m450nwnd76zshscn6nfys7vyz2ywyh4cc5daaq0c7q2su5l'
    'qfh23sp7fkf3kt27ve5948mzpfutvdxs8yzc5r8c2t6p6al2ucw2t8xjzyt7j4mhv3hd0g'
    '4v3v99ggxzxnzk7v0k3ghpt8tqxa8ge87j9xmpva6wafxffgws5l6ts3plhjmnl4lsg3d3'
    'drl2vxs3ah8p99d0sg50s8kvg38w2wr9n6qe';

/// `memo=` decoded from the link, whitespace-preserving (`preserveMemoText`).
const zip321MemoText = '  Invoice #42\nThanks  ';

const _zip321Prefill = SendPrefillArgs(
  id: 'zip321-capture',
  source: 'zcash-uri',
  address: zip321UnifiedAddress,
  amountText: '0.5',
  memoText: zip321MemoText,
  preserveMemoText: true,
  label: 'Coffee shop',
  message: 'Thank you',
);

/// The same link without `memo=`, which is the only way the desktop compose
/// screen lands with the message card collapsed (`_applyPrefill` sets
/// `_messageExpanded = true` whenever the memo is non-empty).
const _zip321PrefillNoMemo = SendPrefillArgs(
  id: 'zip321-capture-no-memo',
  source: 'zcash-uri',
  address: zip321UnifiedAddress,
  amountText: '0.5',
  label: 'Coffee shop',
  message: 'Thank you',
);

// --- (a) desktop /send prefilled from a ZIP-321 link ------------------------

Widget buildZip321DesktopSendPrefillUseCase(BuildContext context) {
  return const _DesktopSendPrefillHarness(prefill: _zip321Prefill);
}

// --- (b) desktop /send, memo card collapsed (link carried no memo) ----------

Widget buildZip321DesktopSendPrefillNoMemoUseCase(BuildContext context) {
  return const _DesktopSendPrefillHarness(prefill: _zip321PrefillNoMemo);
}

// --- (c) mobile /send, route-step mode, jumped to the amount step -----------

Widget buildZip321MobileSendAmountStepUseCase(BuildContext context) {
  return const _MobileSendPrefillHarness();
}

// --- (d) mobile recipient step after the in-place fallback ------------------

Widget buildZip321MobileSendRecipientFallbackUseCase(BuildContext context) {
  return const _MobileSendPrefillHarness(addressValidates: false);
}

// --- (e) mobile /send review answering a labelled payment request ----------

Widget buildZip321MobileSendReviewRequestUseCase(BuildContext context) {
  return const _MobileSendReviewRequestHarness();
}

const _transparentInputsAddress = 't1VmmGiyjVNeCjxDZzg7vZmd99WyzVby9yC';
const _transparentInputsTex = 'tex1s2rt77ggv6q989lr49rkgzmh5slsksa9khdgte';

Widget buildTransparentInputsDesktopUseCase(BuildContext context) =>
    _transparentInputsDesktopCapture();

Widget buildTransparentInputsDesktopContactUseCase(BuildContext context) =>
    _transparentInputsDesktopCapture(contactName: 'Exchange deposit');

Widget buildTransparentInputsDesktopLongContactUseCase(
  BuildContext context,
) => _transparentInputsDesktopCapture(
  contactName:
      'Exchange deposit account with a very long saved recipient name that exceeds the input width',
);

Widget buildTransparentInputsDesktopOwnAccountUseCase(BuildContext context) =>
    _transparentInputsDesktopCapture(ownAccount: true);

Widget _transparentInputsDesktopCapture({
  String? contactName,
  bool ownAccount = false,
}) => _DesktopSendPrefillHarness(
  prefill: const SendPrefillArgs(
    id: 'transparent-inputs-capture',
    source: 'capture',
    address: _transparentInputsAddress,
    amountText: '0.5',
  ),
  contacts: [
    if (contactName != null)
      AddressBookContact(
        id: 'capture-contact',
        label: contactName,
        network: AddressBookNetwork.zcash,
        address: _transparentInputsAddress,
        profilePictureId: 'pfp-02',
        createdAtMs: 0,
        updatedAtMs: 0,
      ),
  ],
  ownAccounts: {
    if (ownAccount)
      _transparentInputsAddress: const AccountInfo(
        uuid: 'capture-own-recipient',
        name: 'Loyal Envoy',
        order: 1,
        profilePictureId: 'pfp-02',
      ),
  },
);

Widget buildTransparentInputsMobileUseCase(BuildContext context) =>
    _transparentInputsMobileCapture();

Widget buildTransparentInputsMobileContactUseCase(BuildContext context) =>
    _transparentInputsMobileCapture(contactName: 'Exchange deposit');

Widget buildTransparentInputsMobileOwnAccountUseCase(BuildContext context) =>
    _transparentInputsMobileCapture(ownAccount: true);

Widget buildTransparentInputsMobileErrorUseCase(BuildContext context) =>
    _transparentInputsMobileCapture(invalid: true);

Widget _transparentInputsMobileCapture({
  String? contactName,
  bool ownAccount = false,
  bool invalid = false,
}) => _captureScope(
  contacts: [
    if (contactName != null)
      AddressBookContact(
        id: 'capture-mobile-contact',
        label: contactName,
        network: AddressBookNetwork.zcash,
        address: _transparentInputsAddress,
        profilePictureId: 'pfp-02',
        createdAtMs: 0,
        updatedAtMs: 0,
      ),
  ],
  ownAccounts: {
    if (ownAccount)
      _transparentInputsAddress: const AccountInfo(
        uuid: 'capture-account',
        name: 'Loyal Envoy',
        order: 0,
        profilePictureId: 'pfp-01',
      ),
  },
  child: MobileSendScreen(
    initialRecipient: invalid ? 'not-an-address' : _transparentInputsAddress,
    validateAddress: invalid
        ? ({required address, required network}) async =>
              const rust_sync.AddressValidationResult(
                isValid: false,
                addressType: '',
                wrongNetwork: false,
              )
        : _captureValidateAddress,
    estimateFee: _captureEstimateFee,
    loadWalletDbPath: () async => '/tmp/capture.db',
  ),
);

// --- harnesses --------------------------------------------------------------

const _accountState = AccountState(
  accounts: [
    AccountInfo(
      uuid: 'capture-account',
      name: 'Account 1',
      order: 0,
      profilePictureId: 'pfp-01',
    ),
  ],
  activeAccountUuid: 'capture-account',
  activeAddress: 'u1activeaddress',
);

final _bootstrap = AppBootstrapState(
  initialLocation: '/send',
  initialAccountState: _accountState,
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: kZcashDefaultNetworkName,
  rpcEndpointConfig: defaultRpcEndpointConfig(kZcashDefaultNetworkName),
  themeMode: ThemeMode.dark,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

class _CaptureSyncNotifier extends SyncNotifier {
  @override
  Future<SyncState> build() async => SyncState(
    accountUuid: 'capture-account',
    hasAccountScopedData: true,
    spendableBalance: BigInt.from(500000000),
    totalBalance: BigInt.from(500000000),
    ironwoodBalance: BigInt.from(500000000),
    percentage: 1,
  );
}

class _CaptureAddressBookRepository implements AddressBookRepository {
  const _CaptureAddressBookRepository(this.contacts);

  final List<AddressBookContact> contacts;

  @override
  Future<List<AddressBookContact>> loadContacts() async => contacts;

  @override
  Future<void> saveContacts(List<AddressBookContact> contacts) async {}
}

Widget _captureScope({
  required Widget child,
  List<AddressBookContact> contacts = const [],
  Map<String, AccountInfo> ownAccounts = const {},
}) => ProviderScope(
  overrides: [
    appBootstrapProvider.overrideWithValue(_bootstrap),
    sendWalletDbPathProvider.overrideWithValue(() async => '/tmp/capture.db'),
    sendProvingKeyWarmupProvider.overrideWithValue(() {}),
    ironwoodHomeMigrationCtaProvider.overrideWithValue(
      const AsyncValue.data(IronwoodHomeMigrationCtaState.hidden()),
    ),
    zecLiveUsdUnitPriceProvider.overrideWithValue(70),
    syncProvider.overrideWith(_CaptureSyncNotifier.new),
    addressBookRepositoryProvider.overrideWithValue(
      _CaptureAddressBookRepository(contacts),
    ),
    ownAccountAddressesProvider.overrideWith((ref) async => ownAccounts),
    recentSendRecipientsProvider.overrideWith(
      (ref, accountUuid) async => const [],
    ),
  ],
  child: child,
);

/// Desktop `SendScreen` calls `rust_sync.validateAddress` directly (no
/// injection seam), so the capture installs the same FRB mock the desktop send
/// widget tests use.
class _DesktopSendPrefillHarness extends StatefulWidget {
  const _DesktopSendPrefillHarness({
    required this.prefill,
    this.contacts = const [],
    this.ownAccounts = const {},
  });

  final SendPrefillArgs prefill;
  final List<AddressBookContact> contacts;
  final Map<String, AccountInfo> ownAccounts;

  @override
  State<_DesktopSendPrefillHarness> createState() =>
      _DesktopSendPrefillHarnessState();
}

class _DesktopSendPrefillHarnessState
    extends State<_DesktopSendPrefillHarness> {
  late final GoRouter _router;

  @override
  void initState() {
    super.initState();
    _ensureRustMock();
    _router = GoRouter(
      initialLocation: '/send',
      routes: [
        GoRoute(path: '/', builder: (_, _) => const SizedBox.shrink()),
        GoRoute(
          path: '/send',
          builder: (_, _) => SendScreen(prefill: widget.prefill),
        ),
        GoRoute(
          path: '/send/review',
          builder: (_, _) => const SizedBox.shrink(),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _captureScope(
      child: Router.withConfig(config: _router),
      contacts: widget.contacts,
      ownAccounts: widget.ownAccounts,
    );
  }
}

class _MobileSendPrefillHarness extends StatelessWidget {
  const _MobileSendPrefillHarness({this.addressValidates = true});

  final bool addressValidates;

  @override
  Widget build(BuildContext context) {
    return _captureScope(
      child: SizedBox(
        width: 393,
        height: 852,
        child: MobileSendScreen(
          // Exactly what lib/src/core/navigation/mobile_routes.dart:152-159
          // hands MobileSendScreen for a SendPrefillArgs on /send.
          useRouteSteps: true,
          initialRecipient: _zip321Prefill.address,
          initialAmount: _zip321Prefill.amountText,
          initialMemo: _zip321Prefill.memoText,
          preserveInitialMemoWhitespace: _zip321Prefill.preserveMemoText,
          loadWalletDbPath: () async => '/tmp/capture.db',
          validateAddress: addressValidates
              ? _captureValidateAddress
              : _captureRejectAddress,
          estimateFee: _captureEstimateFee,
        ),
      ),
    );
  }
}

/// The mobile review step of a send that answers a ZIP-321 request.
///
/// `initialReview` is the screen's own preview seam, so the whole step is
/// reachable from a single static frame — no taps, storage, network, or Rust.
/// The same production review used after either external-request choice.
Widget buildMobilePaymentRequestReviewPreview(SendPrefillArgs prefill) =>
    _MobileSendReviewRequestHarness(prefill: prefill);

class _MobileSendReviewRequestHarness extends StatelessWidget {
  const _MobileSendReviewRequestHarness({this.prefill});
  final SendPrefillArgs? prefill;

  @override
  Widget build(BuildContext context) {
    final request = prefill ?? _zip321Prefill;
    return _captureScope(
      child: SizedBox(
        width: 393,
        height: 852,
        child: MobileSendScreen(
          initialReview: true,
          initialAmountReady: true,
          refreshReviewFeeOnInit: false,
          initialRecipient: request.address,
          initialAddressType: 'unified',
          initialAmount: request.amountText,
          initialFeeZatoshi: BigInt.from(10000),
          isPaymentRequest: true,
          paymentRequestLabel: prefill == null
              ? 'Coinbase Support'
              : request.label,
          initialMemo: prefill?.memoText,
          preserveInitialMemoWhitespace: true,
          requestedAmountZatoshi: BigInt.from(50000000),
          loadWalletDbPath: () async => '/tmp/capture.db',
          validateAddress: _captureValidateAddress,
          estimateFee: _captureEstimateFee,
        ),
      ),
    );
  }
}

Future<rust_sync.AddressValidationResult> _captureValidateAddress({
  required String address,
  required String network,
}) async {
  return rust_sync.AddressValidationResult(
    isValid: true,
    addressType: address == _transparentInputsAddress
        ? 'transparent'
        : 'unified',
    wrongNetwork: false,
    texAddress: address == _transparentInputsAddress
        ? _transparentInputsTex
        : null,
  );
}

Future<rust_sync.AddressValidationResult> _captureRejectAddress({
  required String address,
  required String network,
}) async {
  return const rust_sync.AddressValidationResult(
    isValid: false,
    addressType: '',
    wrongNetwork: false,
  );
}

Future<BigInt> _captureEstimateFee({
  required String dbPath,
  required String network,
  required String accountUuid,
  required String toAddress,
  required BigInt amountZatoshi,
  String? memo,
}) async {
  return BigInt.from(10000);
}

bool _rustMockInstalled = false;

void _ensureRustMock() {
  if (_rustMockInstalled) return;
  _rustMockInstalled = true;
  RustLib.initMock(api: _CaptureRustApi());
}

class _CaptureRustApi implements RustLibApi {
  @override
  Future<rust_sync.AddressValidationResult> crateApiSyncValidateAddress({
    required String address,
    required String network,
  }) async {
    return _captureValidateAddress(address: address, network: network);
  }

  @override
  Future<BigInt> crateApiSyncEstimateFee({
    required String dbPath,
    required String network,
    required String accountUuid,
    required String toAddress,
    required BigInt amountZatoshi,
    String? memo,
    String? fundingPool,
  }) async {
    return BigInt.from(10000);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../src/core/l10n/l10n.dart';
import '../src/core/layout/app_form_factor.dart';
import '../src/features/migration/models/pool_crossing.dart';
import '../src/features/migration/providers/pool_migration_provider.dart';
import '../src/core/widgets/app_button.dart';
import '../src/features/migration/screens/ironwood_migration_flow_screen.dart';
import '../src/features/migration/screens/mobile/mobile_ironwood_migration_flow_screen.dart';
import '../src/features/migration/services/pool_migration_service.dart';
import '../src/features/send/services/send_flow.dart';
import '../src/rust/api/pool_migration.dart' as rust_pool;
import '../src/rust/api/sync.dart' as rust_sync;
import 'screen_use_cases.dart' show buildHomeCaptureScope;

const _sapling = PoolCrossing.saplingToIronwood;
const _mobile = kAppFormFactor == AppFormFactor.mobile;

/// 3.067 ZEC, in one transaction or three. Key switches come after [done] and
/// possibly another that is [confirming].
PoolMigrationPlan _plan(
  int batches, [
  PoolCrossing crossing = _sapling,
  int done = 0,
  bool confirming = false,
]) {
  final all = [
    for (final zatoshi
        in batches == 1
            ? const [306700000]
            : const [250000000, 51200000, 5500000])
      rust_pool.PoolMigrationBatch(
        inputZatoshi: BigInt.from(zatoshi),
        feeZatoshi: BigInt.from(6000),
        noteCount: 4,
        needsNoteRecovery: false,
        publicZatoshi: switch (crossing) {
          PoolCrossing.orchardToIronwood ||
          PoolCrossing.saplingToIronwood => BigInt.from(zatoshi - 6000),
          PoolCrossing.orchardToNewKeys => BigInt.from(zatoshi),
          PoolCrossing.ironwoodToNewKeys => BigInt.zero,
        },
        keystoneSigningTime: crossing.switchesKeys
            ? const rust_sync.ApiKeystoneSigningTime(
                coins: 0,
                signSeconds: 105,
                scanSeconds: 60,
              )
            : null,
      ),
  ];
  return crossing.switchesKeys
      ? PoolMigrationPlan.nextKeySwitch(
          crossing: crossing,
          accountUuid: 'preview-account-1',
          all: all,
          done: done,
          confirming: confirming,
        )
      : PoolMigrationPlan(
          crossing: crossing,
          accountUuid: 'preview-account-1',
          batches: all,
        );
}

Widget buildPoolMigrationHomeUseCase(BuildContext context) => _scope();

/// An account that has yet to leave Orchard as well.
Widget buildPoolMigrationHomeBothUseCase(BuildContext context) =>
    _scope(leavesOrchard: true);

Widget buildPoolMigrationHomeSaplingOnlyUseCase(BuildContext context) =>
    _scope(saplingOnly: true);

Widget buildPoolMigrationHomePausedUseCase(BuildContext context) =>
    _scope(paused: true);

/// Funds that cannot move now: on a hardware account, or held by a transaction
/// a server just refused.
Widget buildPoolMigrationHomeBlockedUseCase(BuildContext context) =>
    _scope(blocked: true);

Widget buildPoolMigrationIntroUseCase(BuildContext context) => _intro(_sapling);

/// The introduction and the sent page from NU9 on, when the move ends in the
/// post-quantum vault.
Widget buildSaplingVaultIntroUseCase(BuildContext context) =>
    _intro(_sapling, nu9: true);

Widget buildSaplingVaultSentUseCase(BuildContext context) =>
    _review(const [SendBroadcastPhase.succeeded], batches: 1, nu9: true);

Widget buildKeySwitchHomeUseCase(BuildContext context) =>
    _scope(crossing: PoolCrossing.ironwoodToNewKeys);

/// The same while the account holds Orchard funds too.
Widget buildOrchardKeySwitchHomeUseCase(BuildContext context) => _scope(
  crossing: PoolCrossing.orchardToNewKeys,
  alsoOffered: PoolCrossing.ironwoodToNewKeys,
);

/// The first of four key switches is mined.
Widget buildKeySwitchHomeProgressUseCase(BuildContext context) => _scope(
  crossing: PoolCrossing.ironwoodToNewKeys,
  batches: 3,
  keySwitchesDone: 1,
);

/// The first of four key switches was just sent.
Widget buildKeySwitchHomeConfirmingUseCase(BuildContext context) => _scope(
  crossing: PoolCrossing.ironwoodToNewKeys,
  batches: 3,
  confirming: true,
);

Widget buildKeySwitchIntroUseCase(BuildContext context) =>
    _intro(PoolCrossing.ironwoodToNewKeys);

/// The first of three.
Widget buildKeySwitchIntroManyUseCase(BuildContext context) =>
    _intro(PoolCrossing.ironwoodToNewKeys, batches: 3);

Widget buildOrchardKeySwitchIntroUseCase(BuildContext context) =>
    _intro(PoolCrossing.orchardToNewKeys);

Widget buildKeySwitchReviewUseCase(BuildContext context) =>
    _review(null, batches: 1, crossing: PoolCrossing.ironwoodToNewKeys);

Widget buildOrchardKeySwitchReviewUseCase(BuildContext context) =>
    _review(null, batches: 1, crossing: PoolCrossing.orchardToNewKeys);

/// The review on a Keystone account, which takes minutes to approve it.
Widget buildKeystoneKeySwitchReviewUseCase(BuildContext context) => _review(
  null,
  batches: 1,
  crossing: PoolCrossing.orchardToNewKeys,
  keystone: true,
);

Widget buildKeySwitchSentUseCase(BuildContext context) => _review(
  const [SendBroadcastPhase.succeeded],
  batches: 1,
  crossing: PoolCrossing.ironwoodToNewKeys,
);

Widget _intro(PoolCrossing crossing, {int batches = 1, bool nu9 = false}) =>
    _scope(
      crossing: crossing,
      batches: batches,
      nu9: nu9,
      screen: _mobile
          ? MobilePoolMigrationIntroScreen(crossing: crossing)
          : PoolMigrationIntroScreen(crossing: crossing),
    );

Widget buildPoolMigrationReviewUseCase(BuildContext context) =>
    _review(null, batches: 1);

/// One that takes three transactions.
Widget buildPoolMigrationReviewManyUseCase(BuildContext context) =>
    _review(null);

Widget buildOrchardMigrationReviewUseCase(BuildContext context) =>
    _review(null, crossing: PoolCrossing.orchardToIronwood, batches: 1);

Widget buildPoolMigrationMovingUseCase(BuildContext context) =>
    _review(const [SendBroadcastPhase.succeeded]);

Widget buildPoolMigrationSentUseCase(BuildContext context) =>
    _review(const [SendBroadcastPhase.succeeded], batches: 1);

Widget buildPoolMigrationQueuedUseCase(BuildContext context) =>
    _review(const [SendBroadcastPhase.pendingBroadcast], batches: 1);

Widget buildPoolMigrationPausedUseCase(BuildContext context) => _review(
  const [SendBroadcastPhase.pendingBroadcast],
  batches: 1,
  frozenPool: _sapling.sourcePool,
);

Widget buildPoolMigrationFailedUseCase(BuildContext context) =>
    _review(const [SendBroadcastPhase.failed], batches: 1);

/// The review, approved unless [outcomes] is null. Its transactions end as
/// [outcomes] say; one past the end never finishes.
Widget _review(
  List<SendBroadcastPhase>? outcomes, {
  PoolCrossing crossing = _sapling,
  int batches = 3,
  String? frozenPool,
  bool nu9 = false,
  bool keystone = false,
}) {
  var sent = 0;
  Future<SendBroadcastOutcome> broadcast({
    required WidgetRef ref,
    required AppLocalizations l10n,
    required SendReviewArgs args,
    KeystoneBroadcastArgs? keystone,
    LedgerBroadcastArgs? ledger,
    required Future<bool> Function() confirmSaplingParamsDownload,
    Future<bool> Function()? shouldAbort,
  }) async {
    if (sent == outcomes!.length) return Completer<Never>().future;
    final phase = outcomes[sent++];
    return SendBroadcastOutcome(
      phase: phase,
      proposalConsumed: true,
      frozenPool: phase == SendBroadcastPhase.pendingBroadcast
          ? frozenPool
          : null,
    );
  }

  final screen = _mobile
      ? MobilePoolMigrationReviewScreen(
          crossing: crossing,
          broadcast: broadcast,
        )
      : PoolMigrationReviewScreen(crossing: crossing, broadcast: broadcast);
  return _scope(
    crossing: crossing,
    batches: batches,
    nu9: nu9,
    keystone: keystone,
    screen: outcomes == null ? screen : _Approve(child: screen),
  );
}

/// Presses the review's button once there is a plan to approve.
class _Approve extends StatefulWidget {
  const _Approve({required this.child});

  final Widget child;

  @override
  State<_Approve> createState() => _ApproveState();
}

class _ApproveState extends State<_Approve> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(_press);
  }

  void _press(Duration _) {
    if (!mounted) return;
    VoidCallback? onPressed;
    void visit(Element element) {
      final widget = element.widget;
      if (widget is AppButton &&
          widget.key == const ValueKey('pool_migration_confirm')) {
        onPressed = widget.onPressed;
      }
      element.visitChildren(visit);
    }

    context.visitChildElements(visit);
    if (onPressed case final press?) return press();
    WidgetsBinding.instance
      ..addPostFrameCallback(_press)
      ..scheduleFrame();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

Widget _scope({
  PoolCrossing crossing = _sapling,
  int batches = 1,
  int keySwitchesDone = 0,
  bool confirming = false,
  bool paused = false,
  bool blocked = false,
  bool leavesOrchard = false,
  bool saplingOnly = false,
  bool nu9 = false,
  bool keystone = false,
  PoolCrossing? alsoOffered,
  Widget? screen,
}) => buildHomeCaptureScope(
  child: screen == null ? null : _PreviewRouter(child: screen),
  leavesOrchard: leavesOrchard,
  keystone: keystone,
  saplingOnly: saplingOnly ? _plan(batches).inputZatoshi : null,
  oldKeys: nu9
      ? rust_sync.OldKeysBalance(
          spendable: _plan(batches, crossing).inputZatoshi,
          pending: BigInt.zero,
          switched: false,
        )
      : null,
  overrides: [
    poolMigrationOfferProvider(crossing).overrideWithValue(
      blocked
          ? null
          : PoolMigrationOffer.of(
              _plan(batches, crossing, keySwitchesDone, confirming),
              paused: paused,
            ),
    ),
    if (alsoOffered != null)
      poolMigrationOfferProvider(
        alsoOffered,
      ).overrideWithValue(PoolMigrationOffer.of(_plan(1, alsoOffered))),
    unmovablePoolBalanceProvider(
      crossing,
    ).overrideWithValue(blocked ? BigInt.from(306700000) : null),
    poolMigrationReviewPlanProvider(
      crossing,
    ).overrideWith((_) async => _plan(batches, crossing)),
    poolMigrationServiceProvider.overrideWithValue(const _PreviewService()),
    poolPauseProvider(crossing).overrideWith(() => _PreviewPause(crossing)),
  ],
);

class _PreviewService implements PoolMigrationService {
  const _PreviewService();

  @override
  Future<PoolMigrationPlan> readPlan(String account, PoolCrossing crossing) =>
      reviewPlan(account, crossing);

  @override
  Future<PoolMigrationPlan> reviewPlan(
    String account,
    PoolCrossing crossing,
  ) async => _plan(1);

  @override
  Future<SendReviewArgs> proposeBatch(
    PoolMigrationPlan plan,
    rust_pool.PoolMigrationBatch batch,
  ) async => SendReviewArgs(
    proposalId: BigInt.one,
    sendFlowId: 'preview',
    proposalAccountUuid: plan.accountUuid,
    address: '',
    addressType: 'unified',
    amountZatoshi: batch.inputZatoshi - batch.feeZatoshi,
    feeZatoshi: batch.feeZatoshi,
    needsSaplingParams: true,
    flowKind: SendFlowKind.poolMigration,
  );
}

class _PreviewPause extends PoolPauseNotifier {
  _PreviewPause(super.crossing);

  @override
  Future<PoolPause?> build() async => null;

  @override
  Future<void> report(int height, String? txid) async {}
}

class _PreviewRouter extends StatefulWidget {
  const _PreviewRouter({required this.child});

  final Widget child;

  @override
  State<_PreviewRouter> createState() => _PreviewRouterState();
}

class _PreviewRouterState extends State<_PreviewRouter> {
  late final GoRouter _router = GoRouter(
    initialLocation: '/migration',
    routes: [GoRoute(path: '/migration', builder: (_, _) => widget.child)],
    errorBuilder: (_, state) => Center(child: Text('${state.uri}')),
  );

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Router.withConfig(config: _router);
}

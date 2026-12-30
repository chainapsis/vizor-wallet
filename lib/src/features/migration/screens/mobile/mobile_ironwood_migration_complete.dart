part of 'mobile_ironwood_migration_flow_screen.dart';

/// The amount shown on a finished migration.
///
/// Single rule on purpose. The dedicated completion route and the status
/// screen's completion branch both render the same result, and the completion
/// provider publishes its own total for routing — three places that could
/// otherwise disagree about what the user migrated.
String migrationCompletedAmountText(
  rust_sync.MigrationStatus status, {
  required String fallbackAmountText,
}) {
  final total = status.parts.isNotEmpty
      ? status.parts.fold<BigInt>(
          BigInt.zero,
          (sum, part) => sum + part.valueZatoshi,
        )
      : status.targetValuesZatoshi.fold<BigInt>(
          BigInt.zero,
          (sum, value) => sum + value,
        );
  final text = total > BigInt.zero
      ? ZecAmount.fromZatoshi(total).compactBalance.amountText
      : fallbackAmountText;
  return '$text ZEC'; // l10n-ignore: amount format
}

/// The finished-migration result, with the behaviour that has to accompany it.
///
/// Owns marking the completion seen so the dedicated route and the status
/// screen cannot drift apart on when a result stops being re-shown. The two
/// reach this surface under different conditions — the route because home
/// found an unseen completion, the status screen because the run it is already
/// showing finished — but once here they must behave identically.
class _MigrationCompleteSurface extends ConsumerStatefulWidget {
  const _MigrationCompleteSurface({
    required this.status,
    required this.onDone,
    required this.fallbackAmountText,
  });

  final rust_sync.MigrationStatus status;
  final VoidCallback onDone;
  final String fallbackAmountText;

  @override
  ConsumerState<_MigrationCompleteSurface> createState() =>
      _MigrationCompleteSurfaceState();
}

class _MigrationCompleteSurfaceState
    extends ConsumerState<_MigrationCompleteSurface> {
  bool _seenRecorded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_markCompletionSeen());
    });
  }

  Future<void> _markCompletionSeen() async {
    if (_seenRecorded || !mounted) return;
    _seenRecorded = true;
    final accountUuid = ref.read(accountProvider).value?.activeAccountUuid;
    if (accountUuid == null) return;
    // Prefer the identity the completion provider itself published. Recomputing
    // it from this status can disagree with the status the provider read, and a
    // key that never matches leaves the run forever unseen, so home would route
    // back to the result on every return. Only trust it for the account on
    // screen: a reloading provider keeps serving its previous value, so right
    // after an account switch the published identity can still be the account
    // the user left.
    final publishedValue = ref.read(ironwoodMigrationCompletionProvider).value;
    final published = publishedValue?.accountUuid == accountUuid
        ? publishedValue
        : null;
    final network =
        published?.network ?? ref.read(ironwoodMigrationInputsProvider).network;
    final completionId =
        published?.completionId ?? ironwoodMigrationCompletionId(widget.status);
    try {
      await ref
          .read(ironwoodMigrationCompletionStoreProvider)
          .markSeen(
            network: network,
            accountUuid: accountUuid,
            completionId: completionId,
          );
    } catch (_) {
      return;
    }
    if (!mounted) return;
    ref.invalidate(ironwoodMigrationCompletionProvider);
  }

  @override
  Widget build(BuildContext context) {
    return _MigrationCompleteView(
      hasRemainder:
          ref.watch(optionalOrchardMigrationProvider).asData?.value != null,
      amountText: hideAmountIfPrivacyMode(
        migrationCompletedAmountText(
          widget.status,
          fallbackAmountText: widget.fallbackAmountText,
        ),
        privacyModeEnabled: ref.watch(privacyModeProvider),
        denomination: 'ZEC', // l10n-ignore: currency ticker
      ),
      onDone: widget.onDone,
    );
  }
}

class _MigrationCompleteView extends StatelessWidget {
  const _MigrationCompleteView({
    required this.amountText,
    this.onDone,
    this.hasRemainder = false,
  });

  final bool hasRemainder;

  /// Required, and never empty. A placeholder default here would be a sample
  /// amount rendered to a real user as their migration result; an empty one
  /// leaves the headline with a blank line where the total belongs. Preview
  /// call sites pass their own sample.
  final String amountText;
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) {
    return _MigrationPage(
      navTitle: context.l10n.migrationMobileCompleteTitle,
      onBack: onDone,
      backgroundColor: const Color(0xFF007F49),
      navForegroundColor: const Color(0xFFFFFFFF),
      bottom: Semantics(
        button: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onDone ?? () {},
          child: Container(
            height: 50,
            decoration: BoxDecoration(
              color: const Color(0xFFF7F7F7),
              borderRadius: BorderRadius.circular(AppRadii.full),
            ),
            alignment: Alignment.center,
            child: Text(
              context.l10n.commonDone,
              style: AppTypography.labelLarge.copyWith(
                color: const Color(0xFF1B1F1F),
              ),
            ),
          ),
        ),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const SizedBox.square(
            dimension: 256,
            child: Image(
              image: AssetImage(
                'assets/illustrations/ironwood_migration_done_coins.webp',
              ),
              fit: BoxFit.contain,
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          Text(
            context.l10n.migrationMobileCompleteHeading(amountText),
            textAlign: TextAlign.center,
            style: AppTypography.displayLarge.copyWith(
              color: const Color(0xFFFFFFFF),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            hasRemainder
                ? context.l10n.migrationCompleteRemainder
                : context.l10n.migrationMobileCompleteBody,
            textAlign: TextAlign.center,
            style: AppTypography.bodyMedium.copyWith(
              color: const Color(0xFFFFFFFF),
            ),
          ),
        ],
      ),
    );
  }
}

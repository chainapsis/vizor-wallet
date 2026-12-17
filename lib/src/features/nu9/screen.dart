import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/config/network_config.dart';
import '../../core/formatting/address_display.dart';
import '../../core/formatting/zec_amount.dart';
import '../../core/l10n/l10n.dart';
import '../../core/privacy/privacy_mask.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_icon.dart';
import '../../core/widgets/app_profile_picture.dart';
import '../../core/widgets/app_toast.dart';
import '../../core/widgets/review_list_row.dart';
import '../../core/widgets/review_wrap_card.dart';
import '../../providers/privacy_mode_provider.dart';
import '../keystone/services/keystone_qr_sizing.dart';
import '../keystone/widgets/keystone_pczt_qr_stage.dart';
import '../keystone/widgets/keystone_signing_qr.dart';
import '../send/widgets/send_review_layout.dart';
import 'copy.dart';
import 'flow.dart';

part 'details.dart';
part 'progress.dart';
part 'receive.dart';
part 'result.dart';
part 'review.dart';

/// The presenter owns scenario navigation. Only wallet actions and information
/// available to the current account belong inside the wallet surface.
class Nu9Screen extends StatelessWidget {
  const Nu9Screen({
    super.key,
    required this.scenario,
    required this.step,
    required this.data,
    required this.onNext,
    required this.busy,
    required this.copyGift,
    required this.share,
    required this.onCopied,
    required this.onRegister,
    required this.copied,
    this.actionKey,
    this.copyKey,
    this.feeKey,
    this.onFeeOpened,
    this.shareKey,
    this.detailsKey,
    this.onDetailsChanged,
  });

  final Scenario scenario;
  final int step;
  final Evidence data;
  final VoidCallback onNext;
  final Future<void> Function() copyGift;
  final Future<ShareResult> Function(ShareParams) share;
  final VoidCallback onCopied;
  final VoidCallback onRegister;
  final bool busy;
  final bool copied;
  final Key? actionKey;
  final Key? copyKey;
  final Key? feeKey;
  final VoidCallback? onFeeOpened;
  final Key? shareKey;
  final Key? detailsKey;
  final ValueChanged<bool>? onDetailsChanged;

  Stage get stage => scenario.steps[step];
  Account get owner => scenario.owner(stage);

  Widget _body() => switch (stage) {
    Stage.request ||
    Stage.short ||
    Stage.unlock ||
    Stage.newKey ||
    Stage.diversify => _Receive(this),
    Stage.paste ||
    Stage.lookup ||
    Stage.channel ||
    Stage.secondReview ||
    Stage.thirdReview ||
    Stage.registerReview ||
    Stage.giftDraft ||
    Stage.open ||
    Stage.quote => _Review(this),
    Stage.sponsor ||
    Stage.batch ||
    Stage.available ||
    Stage.lookingUp ||
    Stage.verified ||
    Stage.sweep ||
    Stage.restoring ||
    Stage.wipe ||
    Stage.offline ||
    Stage.burst => _Progress(this),
    Stage.stale ||
    Stage.wrongKey ||
    Stage.badHint ||
    Stage.downgrade => _Notice(this),
    Stage.pay ||
    Stage.incoming ||
    Stage.paidShort ||
    Stage.first ||
    Stage.second ||
    Stage.third ||
    Stage.synced ||
    Stage.register ||
    Stage.payFresh ||
    Stage.receivedFresh ||
    Stage.gift ||
    Stage.claimed ||
    Stage.backup ||
    Stage.restore ||
    Stage.history ||
    Stage.fork ||
    Stage.separate ||
    Stage.rejoin ||
    Stage.retry ||
    Stage.sendMixed ||
    Stage.receivedMixed => _Result(this),
  };

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Scaffold(
      backgroundColor: colors.background.ground,
      body: AbsorbPointer(
        absorbing: busy,
        child: Center(
          child: Container(
            constraints: const BoxConstraints(maxWidth: 1300),
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
            child: Column(
              children: [
                _Presenter(this),
                Expanded(
                  child: Container(
                    key: const ValueKey('nu9.wallet'),
                    decoration: BoxDecoration(
                      color: colors.background.base,
                      border: Border.all(color: colors.border.regular),
                      borderRadius: BorderRadius.circular(AppRadii.xLarge),
                    ),
                    child: AppToastHost(
                      key: ValueKey((scenario, stage)),
                      child: Column(
                        children: [
                          _WalletHeader(owner),
                          Expanded(
                            child: LayoutBuilder(
                              builder: (context, space) {
                                return SingleChildScrollView(
                                  child: ConstrainedBox(
                                    constraints: BoxConstraints(
                                      minHeight: space.maxHeight,
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        16,
                                        16,
                                        16,
                                        32,
                                      ),
                                      child: Center(child: _body()),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Presenter extends StatelessWidget {
  const _Presenter(this.screen);
  final Nu9Screen screen;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final flow = screen.scenario;
    final stage = screen.stage;
    final step = screen.step;
    final event = switch (stage) {
      Stage.gift => context.demo(DemoLabel.giftHidden),
      Stage.wipe => context.demo(DemoLabel.deleteEvent),
      Stage.offline => context.demo(DemoLabel.offlineEvent),
      Stage.burst => context.demo(
        DemoLabel.arrivalEvent,
        (screen.data['count'] as int) + 1,
      ),
      Stage.separate => context.demo(DemoLabel.splitEvent),
      Stage.rejoin => context.demo(DemoLabel.connectEvent),
      _ => null,
    };
    final action = switch (stage) {
      Stage.request ||
      Stage.short ||
      Stage.unlock when step + 1 < flow.steps.length => context.demo(
        DemoLabel.switchTo,
        context.demo(
          DemoLabel.values.byName(flow.owner(flow.steps[step + 1]).labelKey),
        ),
      ),
      Stage.gift => context.demo(DemoLabel.openGift),
      Stage.backup => context.demo(DemoLabel.delete),
      Stage.wipe => context.demo(DemoLabel.arrival),
      Stage.offline => context.demo(DemoLabel.moreArrivals),
      Stage.fork => context.demo(DemoLabel.split),
      Stage.separate => context.demo(DemoLabel.connect),
      _ => context.demo(DemoLabel.next),
    };
    return SizedBox(
      key: const ValueKey('nu9.presenter'),
      height: 74,
      child: Row(
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: c.border.regular),
              borderRadius: BorderRadius.circular(AppRadii.full),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              child: Text(
                context.demo(DemoLabel.testNetwork),
                style: AppTypography.bodyMediumStrong.copyWith(
                  color: c.text.primary,
                ),
              ),
            ),
          ),
          const SizedBox(width: 24),
          Text(
            '${flow.id.toString().padLeft(2, '0')} / ${Scenario.values.length}',
            style: AppTypography.codeMedium.copyWith(color: c.text.secondary),
          ),
          const SizedBox(width: 16),
          Text(
            context.demo(DemoLabel.values.byName(flow.name)),
            style: AppTypography.bodyLarge.copyWith(color: c.text.accent),
          ),
          const SizedBox(width: 16),
          Text(
            context.demo(DemoLabel.step, step + 1, flow.steps.length),
            style: AppTypography.bodyMedium.copyWith(color: c.text.secondary),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: event != null
                  ? Text(
                      event,
                      textAlign: TextAlign.right,
                      style: AppTypography.bodyLarge.copyWith(
                        color: c.text.primary,
                      ),
                    )
                  : null,
            ),
          ),
          if (screen.busy)
            const _Spinner()
          else if (stage.presenterAction)
            AppButton(
              key: screen.actionKey,
              onPressed: stage.hasCopy && !screen.copied ? null : screen.onNext,
              variant: AppButtonVariant.secondary,
              size: AppButtonSize.medium,
              trailing: const AppIcon(AppIcons.chevronForward, size: 16),
              child: Text(action),
            ),
        ],
      ),
    );
  }
}

class _WalletHeader extends ConsumerWidget {
  const _WalletHeader(this.account);
  final Account account;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final hidden = ref.watch(privacyModeProvider);
    return Container(
      height: 84,
      padding: const EdgeInsets.symmetric(horizontal: 32),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.border.subtle)),
      ),
      child: Row(
        children: [
          SvgPicture.asset(
            'assets/icons/vizor_logo.svg',
            width: 108,
            colorFilter: ColorFilter.mode(c.text.accent, BlendMode.srcIn),
          ),
          const Spacer(),
          IconButton(
            key: const ValueKey('nu9.privacy'),
            tooltip: hidden
                ? context.l10n.sidebarShowBalance
                : context.l10n.sidebarHideBalance,
            onPressed: ref.read(privacyModeProvider.notifier).toggle,
            icon: AppIcon(
              hidden ? AppIcons.eyeClosed : AppIcons.eye,
              size: 22,
              color: c.icon.regular,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Container(
            key: const ValueKey('nu9.account'),
            padding: const EdgeInsets.fromLTRB(5, 5, 20, 5),
            decoration: BoxDecoration(
              color: c.background.ground,
              borderRadius: BorderRadius.circular(AppRadii.full),
              border: Border.all(color: c.border.subtle),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppProfilePicture(
                  profilePictureId: account.avatar,
                  size: AppProfilePictureSize.navLarge,
                ),
                const SizedBox(width: AppSpacing.s),
                Text(
                  context.demo(DemoLabel.values.byName(account.labelKey)),
                  style: AppTypography.bodyLarge.copyWith(color: c.text.accent),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

final _ticker = ZcashNetwork.regtest.currencyTicker;

// The end of a short receiver encodes a small directory position. Include
// more of the preceding key material so two addresses are easier to compare.
String _addressPreview(String text) {
  if (text.length != 106) return truncatedLongAddress(text);
  return [
    text.substring(0, 10),
    text.substring(text.length - 16),
  ].join(kTruncatedAddressSeparator);
}

String _draft(int value) => '${formatZecAmount(BigInt.from(value))} $_ticker';

String _amount(int value, bool hidden, {bool incoming = false}) =>
    hideAmountIfPrivacyMode(
      '${incoming ? '+' : ''}${_draft(value)}',
      privacyModeEnabled: hidden,
      denomination: _ticker,
    );

class _Amount extends StatelessWidget {
  const _Amount(this.value);
  final String value;

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    child: Text.rich(
      serifPrivacyMaskSpan(
        value,
        AppTypography.displayLarge.copyWith(color: context.colors.text.accent),
      ),
      key: const ValueKey('nu9.amount'),
      textAlign: TextAlign.center,
    ),
  );
}

class _Hint extends StatelessWidget {
  const _Hint(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    textAlign: TextAlign.center,
    style: AppTypography.bodyLarge.copyWith(color: context.colors.text.primary),
  );
}

class _Symbol extends StatelessWidget {
  const _Symbol(this.name);
  final String name;

  @override
  Widget build(BuildContext context) {
    final color = context.colors.text.positiveStrong;
    return Center(
      child: Container(
        width: 72,
        height: 72,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: color.withValues(alpha: .10),
        ),
        child: Center(child: AppIcon(name, size: 34, color: color)),
      ),
    );
  }
}

class _Spinner extends StatelessWidget {
  const _Spinner();
  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 20,
    child: CircularProgressIndicator(
      strokeWidth: 2,
      color: context.colors.text.primary,
    ),
  );
}

class _Action extends StatelessWidget {
  const _Action(this.screen, this.label);
  final Nu9Screen screen;
  final String label;
  @override
  Widget build(BuildContext context) => AppButton(
    key: screen.actionKey,
    onPressed: screen.onNext,
    expand: true,
    child: Text(label),
  );
}

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_tooltip.dart';
import '../../../providers/app_security_provider.dart';
import '../models/gift_card_usage.dart';
import '../providers/gift_card_tracking_provider.dart';
import '../../../core/l10n/locale_typography.dart';

/// Keeps observation demand attached to visible product surfaces, not to the
/// lifetime of a global provider or each card row.
class GiftCardTrackingScope extends ConsumerStatefulWidget {
  const GiftCardTrackingScope({required this.child, super.key});
  final Widget child;
  @override
  ConsumerState<GiftCardTrackingScope> createState() =>
      _GiftCardTrackingScopeState();
}

class _GiftCardTrackingScopeState extends ConsumerState<GiftCardTrackingScope> {
  Timer? _timer;
  AppLifecycleListener? _lifecycle;
  void _refresh() {
    if (!mounted) return;
    unawaited(
      ref
          .read(giftCardTrackingServiceProvider)
          .refresh()
          .catchError((Object _) {}),
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
    _lifecycle = AppLifecycleListener(onResume: _refresh);
    final timing = ref.read(giftCardTrackingTimingProvider);
    _timer = Timer.periodic(timing.pollInterval, (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _lifecycle?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(appSecurityProvider, (old, next) {
      if (old?.requiresUnlock == true && !next.requiresUnlock) _refresh();
    });
    return widget.child;
  }
}

class GiftCardUsageStatusView extends ConsumerWidget {
  const GiftCardUsageStatusView({
    required this.address,
    this.showCheckedAt = false,
    this.inline = false,
    this.dateText,
    this.hideStableLabel = false,
    this.savedUsage = const GiftCardUsage(),
    super.key,
  });
  final String address;
  final bool showCheckedAt;
  final bool inline;

  /// Mobile metadata: date and status share a line when they fit.
  final String? dateText;

  /// Hides status text already expressed by a surrounding grouped section.
  /// Transient checking and failure labels remain visible.
  final bool hideStableLabel;
  final GiftCardUsage savedUsage;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final usage = savedUsage.withLatestObservation(
      ref.watch(giftCardUsageProvider(address)).value,
    );
    final state = ref.watch(giftCardTrackingStateProvider);
    final checking = !usage.cleaned && state.checking;
    final failed = !usage.cleaned && !checking && state.failedFor(address);
    final l10n = context.l10n;
    final label = checking && usage.status == GiftCardUsageStatus.unknown
        ? l10n.commonCheckingEllipsis
        : usage.label(l10n);
    final suffixState = usage.cleaned
        ? 'none'
        : state.checking
        ? usage.status == GiftCardUsageStatus.unknown
              ? 'none'
              : 'checking'
        : state.failedFor(address)
        ? 'failed'
        : 'none';
    if (inline) {
      final explanation = usage.explanation(l10n);
      final description = l10n.paymentLinkUsageSemantics(
        label,
        checking
            ? 'checking'
            : failed
            ? 'failed'
            : 'none',
        explanation == null ? 'false' : 'true',
        explanation ?? '',
      );
      final visibleLabel =
          hideStableLabel && usage.status != GiftCardUsageStatus.unknown
          ? checking
                ? l10n.commonCheckingEllipsis
                : failed
                ? l10n.commonUpdateFailed
                : null
          : label;
      final date = dateText;
      final style = AppTypography.bodyMedium.copyWith(
        color: context.colors.text.secondary,
      );
      if (visibleLabel == null) {
        // The section heading already announces the usage state.
        return date == null
            ? const SizedBox.shrink()
            : Text(date, style: style);
      }
      final status = AppTooltip(
        message: description,
        tapToShow: true,
        excludeFromSemantics: true,
        child: Semantics(
          label: description,
          excludeSemantics: true,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: dateText == null
                ? MainAxisAlignment.end
                : MainAxisAlignment.start,
            children: [
              // Reserve space before the label so its right edge stays fixed
              // next to the card actions, including when checking stops.
              if (dateText == null || checking || failed) ...[
                SizedBox(
                  width: 16,
                  height: 16,
                  child: checking || failed
                      ? AppIcon(
                          checking ? AppIcons.loader : AppIcons.warningCircle,
                          size: 16,
                          color: context.colors.icon.regular,
                        )
                      : null,
                ),
                const SizedBox(width: AppSpacing.xxs),
              ],
              Flexible(
                child: Text(
                  visibleLabel,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: dateText == null ? TextAlign.end : TextAlign.start,
                  textWidthBasis: TextWidthBasis.longestLine,
                  style:
                      (dateText == null
                              ? AppTypography.bodySmall
                              : AppTypography.bodyMedium)
                          .copyWith(color: context.colors.text.secondary),
                ),
              ),
            ],
          ),
        ),
      );
      if (date == null) return status;
      return LayoutBuilder(
        builder: (context, constraints) {
          double widthOf(String text) {
            final painter = TextPainter(
              text: TextSpan(
                text: text,
                style: withLocaleFontFallback(context, style),
              ),
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
              locale: Localizations.maybeLocaleOf(context),
            )..layout();
            final width = painter.width;
            painter.dispose();
            return width;
          }

          final indicatorWidth = checking || failed ? 16 + AppSpacing.xxs : 0;
          final fits =
              widthOf(date) +
                  widthOf(' · ') +
                  widthOf(visibleLabel) +
                  indicatorWidth <=
              constraints.maxWidth;
          if (fits) {
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(date, style: style),
                ExcludeSemantics(child: Text(' · ', style: style)),
                Flexible(child: status),
              ],
            );
          }
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(date, style: style),
              status,
            ],
          );
        },
      );
    }
    final checked = usage.checkedAt?.toLocal();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppTooltip(
            message:
                usage.explanation(l10n) ??
                l10n.paymentLinkUsageCardUse(label, suffixState),
            tapToShow: true,
            child: Text(
              l10n.paymentLinkUsageCardUse(label, suffixState),
              style: AppTypography.bodySmall.copyWith(
                color: context.colors.text.secondary,
              ),
            ),
          ),
          if (showCheckedAt && checked != null)
            Text(
              l10n.paymentLinkUsageLastChecked(
                checked.toString().split('.').first,
              ),
              style: AppTypography.bodySmall.copyWith(
                color: context.colors.text.secondary,
              ),
            ),
        ],
      ),
    );
  }
}

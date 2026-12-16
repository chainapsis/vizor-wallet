import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/l10n/l10n.dart';
import '../../core/privacy/privacy_mask.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_icon.dart';
import '../../providers/privacy_mode_provider.dart';
import 'details.dart';
import 'flow.dart';

class Nu9Screen extends ConsumerWidget {
  const Nu9Screen({
    super.key,
    required this.scenario,
    required this.step,
    required this.data,
    required this.onNext,
    required this.busy,
  });
  final Scenario scenario;
  final int step;
  final Evidence data;
  final VoidCallback onNext;
  final bool busy;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    final c = context.colors;
    final mode = ref.watch(privacyModeProvider);
    final stage = scenario.steps[step];
    final end = step == scenario.steps.length - 1;
    final next = end
        ? (scenario == Scenario.values.last ? l.commonDone : l.nu9ActionNext)
        : scenario.steps[step + 1].action(l);
    final summary = summarize(l, stage, data, hidden: mode);
    final alert = stage == Stage.rejoin || scenario == Scenario.checks;
    final color = alert ? c.text.warning : c.text.positiveStrong;
    final guide =
        stage == Stage.request || stage == Stage.unlock || stage == Stage.short;
    final label = stage == Stage.rejoin
        ? l.commonSyncing
        : scenario == Scenario.checks
        ? l.nu9LabelGuard
        : end
        ? l.commonCompleted
        : '${step + 1} / ${scenario.steps.length}';
    return Scaffold(
      backgroundColor: c.background.ground,
      body: SizedBox.expand(
        child: FittedBox(
          fit: BoxFit.contain,
          child: SizedBox(
            width: 1080,
            height: 720,
            child: Row(
              children: [
                _Rail(scenario: scenario, step: step, tip: data['tip'] as int),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(44, 30, 44, 32),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            AppIcon(
                              AppIcons.postQuantum,
                              size: 21,
                              color: c.text.accent,
                            ),
                            const SizedBox(width: 10),
                            Text(
                              scenario == Scenario.mixed
                                  ? l.nu9LabelFeeRevision
                                  : l.nu9LabelVariant,
                              style: AppTypography.labelLarge.copyWith(
                                color: c.text.accent,
                              ),
                            ),
                            const Spacer(),
                            DecoratedBox(
                              decoration: BoxDecoration(
                                color: color.withValues(alpha: .1),
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 13,
                                  vertical: 6,
                                ),
                                child: Text(
                                  label,
                                  style: AppTypography.labelMedium.copyWith(
                                    color: color,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            IconButton(
                              key: const ValueKey('nu9-privacy'),
                              tooltip: mode
                                  ? l.sidebarShowBalance
                                  : l.sidebarHideBalance,
                              onPressed: () => ref
                                  .read(privacyModeProvider.notifier)
                                  .toggle(),
                              icon: AppIcon(
                                mode ? AppIcons.eyeClosed : AppIcons.eye,
                                size: 20,
                              ),
                            ),
                          ],
                        ),
                        Expanded(
                          child: AnimatedSwitcher(
                            // Never cross-fade an unmasked balance into a mask.
                            key: ValueKey(mode),
                            duration: const Duration(milliseconds: 210),
                            child: KeyedSubtree(
                              key: ValueKey((scenario, step)),
                              child: guide
                                  ? _Address(
                                      stage: stage,
                                      data: data,
                                      summary: summary,
                                    )
                                  : _Record(
                                      stage: stage,
                                      summary: summary,
                                      alert: alert,
                                    ),
                            ),
                          ),
                        ),
                        SizedBox(
                          height: 62,
                          child: Center(
                            child: summary.hint == null
                                ? null
                                : Text(
                                    summary.hint!,
                                    textAlign: TextAlign.center,
                                    style: AppTypography.bodyLarge.copyWith(
                                      color: c.text.secondary,
                                    ),
                                  ),
                          ),
                        ),
                        SizedBox(
                          height: 52,
                          width: 350,
                          child: AppButton(
                            key: const ValueKey('nu9-next'),
                            minWidth: 306,
                            onPressed: busy ? null : onNext,
                            child: busy
                                ? Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      SizedBox.square(
                                        dimension: 17,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: c.text.secondary,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Text(
                                        stage == Stage.rejoin
                                            ? l.commonSyncing
                                            : l.commonLoading,
                                      ),
                                    ],
                                  )
                                : Text(next),
                          ),
                        ),
                      ],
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

class _Rail extends StatelessWidget {
  const _Rail({required this.scenario, required this.step, required this.tip});
  final Scenario scenario;
  final int step;
  final int tip;
  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final l = context.l10n;
    return Container(
      width: 312,
      padding: const EdgeInsets.fromLTRB(29, 36, 22, 32),
      decoration: BoxDecoration(
        color: c.background.base,
        border: Border(right: BorderSide(color: c.border.subtle)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SvgPicture.asset(
            'assets/icons/vizor_logo.svg',
            width: 100,
            colorFilter: ColorFilter.mode(c.text.accent, BlendMode.srcIn),
          ),
          const SizedBox(height: 42),
          Text(
            '${scenario.id.toString().padLeft(2, '0')}   /   10',
            style: AppTypography.codeMedium.copyWith(color: c.text.secondary),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 78,
            child: Text(
              scenario.title(l),
              style: AppTypography.headlineMedium.copyWith(
                color: c.text.accent,
              ),
            ),
          ),
          for (var i = 0; i < scenario.steps.length; i++) ...[
            SizedBox(
              height: 48,
              child: Row(
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    width: 28,
                    height: 28,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: i < step
                          ? c.background.utilitySuccessAlpha
                          : i == step
                          ? c.text.accent
                          : c.background.raised,
                    ),
                    child: i < step
                        ? AppIcon(
                            AppIcons.check,
                            size: 17,
                            color: c.text.positiveStrong,
                          )
                        : Text(
                            '${i + 1}',
                            style: AppTypography.labelMedium.copyWith(
                              color: i == step ? c.text.inverse : c.text.muted,
                            ),
                          ),
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Text(
                      scenario.steps[i].title(l),
                      maxLines: 2,
                      style: AppTypography.bodyMediumStrong.copyWith(
                        color: i == step ? c.text.accent : c.text.secondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const Spacer(),
          Divider(color: c.border.subtle),
          const SizedBox(height: 12),
          Row(
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: c.text.positiveStrong,
                ),
                child: const SizedBox.square(dimension: 8),
              ),
              const SizedBox(width: 9),
              Text(
                l.nu9LabelLive,
                style: AppTypography.labelLarge.copyWith(color: c.text.primary),
              ),
            ],
          ),
          const SizedBox(height: 9),
          Text(
            'Ziggura × 2   ·   #$tip', // l10n-ignore: node name, count and height
            style: AppTypography.codeMedium.copyWith(color: c.text.secondary),
          ),
        ],
      ),
    );
  }
}

class _Record extends StatelessWidget {
  const _Record({
    required this.stage,
    required this.summary,
    required this.alert,
  });
  final Stage stage;
  final Summary summary;
  final bool alert;
  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final color = alert ? c.text.warning : c.text.accent;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Container(
          width: 66,
          height: 66,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                color.withValues(alpha: .17),
                color.withValues(alpha: .035),
              ],
            ),
            border: Border.all(color: color.withValues(alpha: .18)),
          ),
          child: AppIcon(summary.icon, size: 33, color: color),
        ),
        const SizedBox(height: 17),
        Text(
          stage.title(context.l10n),
          textAlign: TextAlign.center,
          style: AppTypography.bodyLarge.copyWith(color: c.text.secondary),
        ),
        const SizedBox(height: 10),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text.rich(
            serifPrivacyMaskSpan(
              summary.value,
              AppTypography.displayLarge.copyWith(color: color),
            ),
          ),
        ),
        const SizedBox(height: 27),
        _Details(rows: summary.rows),
      ],
    );
  }
}

class _Address extends StatelessWidget {
  const _Address({
    required this.stage,
    required this.data,
    required this.summary,
  });
  final Stage stage;
  final Evidence data;
  final Summary summary;
  @override
  Widget build(BuildContext context) {
    final full = stage == Stage.request;
    final c = context.colors;
    final payload = data[full ? 'uri' : 'short'] as String;
    final qr = QrCode.fromUint8List(
      data: paymentPayload(stage, data)!,
      errorCorrectLevel: full ? QrErrorCorrectLevel.L : QrErrorCorrectLevel.M,
    );
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          stage.title(context.l10n),
          style: AppTypography.headlineLarge.copyWith(color: c.text.accent),
        ),
        const SizedBox(height: 27),
        Row(
          children: [
            Expanded(
              child: Center(child: _WalletCode(qr: qr)),
            ),
            const SizedBox(width: 21),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text.rich(
                    serifPrivacyMaskSpan(
                      summary.value,
                      AppTypography.headlineLarge.copyWith(
                        color: c.text.accent,
                      ),
                    ),
                  ),
                  const SizedBox(height: 11),
                  Text(
                    full ? abbreviated(payload, edge: 24) : payload,
                    style: AppTypography.codeMedium.copyWith(
                      color: c.text.secondary,
                    ),
                  ),
                  const SizedBox(height: 16),
                  _Details(rows: summary.rows, compact: true),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Reserve a four-module quiet zone and round the QR pitch to physical pixels.
/// The recording viewport scales the canonical Vizor desktop canvas by 1.5.
class _WalletCode extends StatelessWidget {
  const _WalletCode({required this.qr});
  final QrCode qr;
  @override
  Widget build(BuildContext context) {
    final viewport = MediaQuery.sizeOf(context);
    final scale =
        (viewport.width / 1080).clamp(0.1, viewport.height / 720) *
        MediaQuery.devicePixelRatioOf(context);
    final pixels = (324 * scale / (qr.moduleCount + 8)).floor().clamp(1, 20);
    final pitch = pixels / scale;
    return QrImageView.withQr(
      qr: qr,
      size: pitch * (qr.moduleCount + 8),
      padding: EdgeInsets.all(pitch * 4),
      backgroundColor: Colors.white,
      semanticsLabel: context.l10n.commonPaymentRequest,
    );
  }
}

class _Details extends StatelessWidget {
  const _Details({required this.rows, this.compact = false});
  final List<Detail> rows;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: EdgeInsets.symmetric(horizontal: compact ? 13 : 21, vertical: 5),
      decoration: BoxDecoration(
        color: c.background.base,
        border: Border.all(color: c.border.subtle),
        borderRadius: BorderRadius.circular(19),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final row in rows) ...[
            if (row != rows.first) Divider(height: 1, color: c.border.subtle),
            SizedBox(
              height: compact ? 43 : 48,
              child: Row(
                children: [
                  Flexible(
                    flex: compact ? 4 : 5,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        row.$1,
                        style: AppTypography.bodyMedium.copyWith(
                          color: c.text.secondary,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    flex: compact ? 6 : 8,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          row.$2,
                          style: AppTypography.codeMedium.copyWith(
                            color: c.text.accent,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

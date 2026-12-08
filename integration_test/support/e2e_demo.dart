// Demo mode for desktop E2Es. Built with --dart-define=VIZOR_E2E_DEMO=true, a
// run captions each step, pauses after every tap and text entry, and draws
// every frame, so a screen recording of the window reads as a walkthrough.
// Without the define each call here returns at once and runs keep their speed.
//
// Demo events go to the Flutter log as `[e2e-demo] {json}` lines, which
// scripts/e2e/bonsai-demo.py turns into the video crop, step list and explorer
// links.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:window_manager/window_manager.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';

const e2eDemoMode = bool.fromEnvironment('VIZOR_E2E_DEMO');

typedef _CaptionState = ({String step, String? detail, bool compact});

final _caption = ValueNotifier<_CaptionState?>(null);
var _stepCount = 0;
var _captionGeneration = 0;

/// How long a new caption stays in full before it shrinks to a corner tag, so
/// it doesn't hide the screen during long waits.
const _captionHold = Duration(seconds: 4);

/// Returns [app] with the caption overlay on top when demo mode is on, and
/// [app] itself otherwise. The overlay ignores pointers, so taps reach the app.
Widget withE2eDemoOverlay(Widget app) {
  if (!e2eDemoMode) return app;
  return Directionality(
    textDirection: TextDirection.ltr,
    child: Stack(
      fit: StackFit.expand,
      children: [
        app,
        Positioned.fill(
          child: IgnorePointer(
            child: ValueListenableBuilder(
              valueListenable: _caption,
              builder: (context, caption, _) => caption == null
                  ? const SizedBox.shrink()
                  : Align(
                      alignment: caption.compact
                          ? Alignment.bottomRight
                          : Alignment.bottomCenter,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(24, 0, 20, 20),
                        child: _Caption(caption),
                      ),
                    ),
            ),
          ),
        ),
      ],
    ),
  );
}

class _Caption extends StatelessWidget {
  const _Caption(this.caption);

  final _CaptionState caption;

  @override
  Widget build(BuildContext context) {
    if (caption.compact) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: const Color(0xCC101418),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFFF4B728)),
        ),
        child: Text(
          caption.step.split(':').first,
          style: const TextStyle(
            color: Color(0xFFFFFFFF),
            fontSize: 13,
            decoration: TextDecoration.none,
          ),
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xE6101418),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFF4B728), width: 1.5),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            caption.step,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Color(0xFFFFFFFF),
              fontSize: 20,
              fontWeight: FontWeight.w600,
              decoration: TextDecoration.none,
            ),
          ),
          if (caption.detail case final detail?)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                detail,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Color(0xFFD0D4DA),
                  fontSize: 15,
                  decoration: TextDecoration.none,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Shows [step] and [detail] in full, then shrinks them to a corner tag once
/// they have been on screen for [_captionHold] without a newer caption.
void _showCaption(String step, String? detail) {
  final generation = ++_captionGeneration;
  _caption.value = (step: step, detail: detail, compact: false);
  Future<void>.delayed(_captionHold, () {
    if (generation != _captionGeneration) return;
    _caption.value = (step: step, detail: detail, compact: true);
  });
}

/// Captions the next step as "Step N: [title]" and holds it on screen for a
/// moment. The first step also logs the test's name for the video's title
/// card, keeps the window above other windows, so a screen recording sees it,
/// and switches to drawing every frame, so spinners move while the test waits
/// on the chain.
Future<void> e2eDemoStep(WidgetTester tester, String title) async {
  if (!e2eDemoMode) return;
  if (_stepCount == 0) {
    _demoEvent({'event': 'test', 'name': tester.testDescription});
    (tester.binding as LiveTestWidgetsFlutterBinding).framePolicy =
        LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
    if (isDesktopLayoutPlatform) await windowManager.setAlwaysOnTop(true);
  }
  _stepCount++;
  final step = 'Step $_stepCount: $title';
  _showCaption(step, null);
  // A simulator recording holds only the app, so its window is the whole screen.
  final bounds = isDesktopLayoutPlatform
      ? await windowManager.getBounds()
      : Offset.zero & tester.view.physicalSize / tester.view.devicePixelRatio;
  _demoEvent({
    'event': 'step',
    'n': _stepCount,
    'caption': step,
    // Window frame in screen points, top-left origin, for cropping the video.
    'window': [bounds.left, bounds.top, bounds.width, bounds.height],
    'devicePixelRatio': tester.view.devicePixelRatio,
  });
  await e2eDemoPause(tester, const Duration(milliseconds: 1500));
}

/// Shows [detail] under the current step's caption.
Future<void> e2eDemoDetail(WidgetTester tester, String detail) async {
  if (!e2eDemoMode || _caption.value == null) return;
  _showCaption(_caption.value!.step, detail);
  _demoEvent({'event': 'detail', 'n': _stepCount, 'detail': detail});
  await e2eDemoPause(tester);
}

/// Records an on-chain transaction the current step made, so the demo summary
/// can link it on a block explorer.
void e2eDemoProof(String label, String txid, {Object? height}) {
  if (!e2eDemoMode) return;
  _demoEvent({
    'event': 'proof',
    'n': _stepCount,
    'label': label,
    'txid': txid,
    'height': height,
  });
}

/// Lets a viewer see what the last action did. Pumps frames throughout.
Future<void> e2eDemoPause(
  WidgetTester tester, [
  Duration duration = const Duration(seconds: 1),
]) async {
  if (!e2eDemoMode) return;
  final end = DateTime.now().add(duration);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 50));
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

void _demoEvent(Map<String, Object?> event) => debugPrint(
  '[e2e-demo] ${jsonEncode({...event, 't': DateTime.now().millisecondsSinceEpoch})}',
);

@Tags(['desktop'])
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/layout/app_desktop_shell.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/keystone_pczt_qr_stage.dart';
import 'package:zcash_wallet/src/features/airgapped_signing/widgets/airgapped_signing_modal.dart';

import '../../support/app_test_fonts.dart';
import '../../support/keystone_qr_capture.dart';
import '../../support/voting_display_profiles.dart';
import '../../support/voting_qr_frames.dart';

Widget _modal(List<String> parts, {VoidCallback? onCancel}) => Builder(
  builder: (context) => AirgappedSigningModal(
    phase: AirgappedSigningModalPhase.ready,
    urParts: parts,
    error: null,
    title: context.l10n.commonConfirmWithKeystone,
    subtitle: context.l10n.commonScanWithKeystone,
    instruction: context.l10n.commonKeystoneScanTransaction,
    primaryLabel: context.l10n.commonNextStep,
    onPrimary: () {},
    secondaryLabel: context.l10n.commonCancel,
    onSecondary: onCancel,
  ),
);

Widget _app(
  Widget child,
  GlobalKey boundary, {
  double scale = 1,
  Locale? locale,
}) => MaterialApp(
  localizationsDelegates: appLocalizationsDelegates,
  supportedLocales: appSupportedLocales(),
  locale: locale,
  builder: (context, child) => AppTheme(
    data: AppThemeData.light,
    child: MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(scale)),
      child: RepaintBoundary(key: boundary, child: child!),
    ),
  ),
  home: Scaffold(
    body: AppDesktopShell(
      sidebar: const SizedBox.expand(),
      pane: AppDesktopPane(
        padding: EdgeInsets.zero,
        child: Center(child: child),
      ),
    ),
  ),
);

void main() {
  setUpAll(loadAppTestFonts);
  testWidgets(
    'inactive requests hide QR tools and keep error recovery available',
    (tester) async {
      final boundary = GlobalKey();
      for (final failed in [false, true]) {
        await tester.pumpWidget(
          _app(
            AirgappedSigningModal(
              phase: failed
                  ? AirgappedSigningModalPhase.failed
                  : AirgappedSigningModalPhase.preparing,
              title: 'Confirm with Keystone',
              subtitle: null,
              instruction: null,
              error: failed ? 'Cannot prepare request' : null,
              primaryLabel: failed ? 'Try again' : 'Preparing',
              onPrimary: failed ? () {} : null,
              secondaryLabel: 'Cancel',
              onSecondary: () {},
            ),
            boundary,
          ),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey('keystone_qr_enlarge')).hitTestable(),
          findsNothing,
        );
        expect(find.text('Cancel').hitTestable(), findsOneWidget);
        if (failed) {
          expect(find.text('Cannot prepare request'), findsOneWidget);
          expect(find.text('Try again').hitTestable(), findsOneWidget);
          expect(find.byType(KeystonePcztQrStage), findsNothing);
        } else {
          expect(
            Visibility.of(
              tester.element(find.byKey(const ValueKey('keystone_qr_enlarge'))),
            ),
            isFalse,
          );
        }
      }
    },
  );

  testWidgets('wide signing request keeps its QR and cancel target in place', (
    tester,
  ) async {
    await const VotingDisplayProfile('Wide', Size(1440, 900), 1).apply(tester);
    final boundary = GlobalKey();
    Future<void> pumpRequest(bool ready) async {
      await tester.pumpWidget(
        _app(
          AirgappedSigningModal(
            phase: ready
                ? AirgappedSigningModalPhase.ready
                : AirgappedSigningModalPhase.preparing,
            urParts: ready ? votingQrFrames : const [],
            error: null,
            title: 'Sign',
            subtitle: ready ? 'Scan with Keystone' : null,
            instruction: ready ? 'Scan the QR to sign.' : null,
            primaryLabel: ready ? 'Get signature' : 'Preparing',
            onPrimary: ready ? () {} : null,
            secondaryLabel: 'Cancel',
            onSecondary: () {},
          ),
          boundary,
        ),
      );
      await tester.pump();
    }

    await pumpRequest(false);
    final qr = find.byKey(const ValueKey('keystone_qr_normal'));
    final cancel = find.byKey(
      const ValueKey('keystone_signing_secondary_action'),
    );
    final title = find.text('Sign');
    final heading = tester.getRect(title);
    final placeholder = tester.getRect(qr);
    final cancelTarget = tester.getRect(cancel);
    await pumpRequest(true);
    expect(tester.getRect(title), heading);
    expect(tester.getRect(qr), placeholder);
    expect(tester.getRect(cancel), cancelTarget);
    expect(cancel.hitTestable(), findsOneWidget);
  });

  for (final profile in [
    ...desktopVotingProfiles,
    const VotingDisplayProfile('Desktop at 150%', Size(1080, 720), 1.5),
    const VotingDisplayProfile('Desktop at 175%', Size(1080, 720), 1.75),
  ]) {
    testWidgets('shared signing QR normal and focus on ${profile.name}', (
      tester,
    ) async {
      await profile.apply(tester);
      final boundary = GlobalKey();
      await tester.pumpWidget(_app(_modal(votingQrFrames), boundary));
      await tester.pump();
      final normal = find.byKey(const ValueKey('keystone_qr_normal'));
      final modal = tester.widget<AirgappedSigningModal>(
        find.byType(AirgappedSigningModal),
      );
      final instruction = find.text(modal.instruction!);
      final viewport = RenderAbstractViewport.maybeOf(
        tester.renderObject(instruction),
      );
      if (viewport != null) {
        final box = viewport as RenderBox;
        final bounds = box.localToGlobal(Offset.zero) & box.size;
        expect(
          bounds.intersect(tester.getRect(instruction)),
          tester.getRect(instruction),
        );
      }

      final originalQr = tester.getRect(normal);
      await tester.tap(find.byKey(const ValueKey('keystone_scan_help_toggle')));
      await tester.pump();
      final details = tester.getRect(
        find.byKey(const ValueKey('keystone_scan_help_details')),
      );
      final actions = tester.getRect(
        find.byKey(const ValueKey('keystone_signing_primary_action')),
      );
      expect(tester.getRect(normal), originalQr);
      expect(details.overlaps(originalQr), isFalse);
      expect(details.overlaps(actions), isFalse);
      expect(details.bottom, lessThanOrEqualTo(actions.top));

      await checkKeystoneQrFrames(
        tester,
        boundary,
        profile.ratio,
        qr: normal,
        minimumPatternSize: 360,
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('keystone_qr_enlarge')),
      );
      await tester.tap(find.byKey(const ValueKey('keystone_qr_enlarge')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final focus = find.byKey(const ValueKey('keystone_qr_focus'));
      final playback = tester.widget<KeystonePcztQrStage>(focus).playback!;
      final frames = [
        for (var i = 0; i < votingQrFrames.length; i++)
          votingQrFrames[(playback.value + i) % votingQrFrames.length],
      ];
      await checkKeystoneQrFrames(
        tester,
        boundary,
        profile.ratio,
        qr: focus,
        minimumPatternSize: 426,
        frames: frames,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(focus, findsNothing);
      expect(normal, findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
  testWidgets('open focus follows DPR changes and preserves playback', (
    tester,
  ) async {
    await desktopVotingProfiles.first.apply(tester);
    final boundary = GlobalKey();
    final parts = [
      for (final p in votingQrFrames)
        p.replaceFirst('ZCASH-SIGN-BATCH', 'ZCASH-PCZT'),
    ];
    await tester.pumpWidget(_app(_modal(parts), boundary));
    await tester.ensureVisible(
      find.byKey(const ValueKey('keystone_qr_enlarge')),
    );
    await tester.tap(find.byKey(const ValueKey('keystone_qr_enlarge')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final focus = find.byKey(const ValueKey('keystone_qr_focus'));
    final playback = tester.widget<KeystonePcztQrStage>(focus).playback!;
    await desktopVotingProfiles[1].apply(tester);
    await tester.pump();
    expect(tester.widget<KeystonePcztQrStage>(focus).playback, same(playback));
    await checkKeystoneQrFrames(
      tester,
      boundary,
      1.25,
      qr: focus,
      frames: [
        for (var i = 0; i < parts.length; i++)
          parts[(playback.value + i) % parts.length],
      ],
      minimumPatternSize: 426,
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
  testWidgets('replacement and disposal remove the old focused request', (
    tester,
  ) async {
    await desktopVotingProfiles.first.apply(tester);
    final boundary = GlobalKey();
    final request = ValueNotifier(votingQrFrames);
    addTearDown(request.dispose);
    var cancels = 0;
    await tester.pumpWidget(
      _app(
        ValueListenableBuilder(
          valueListenable: request,
          builder: (_, parts, _) => _modal(parts, onCancel: () => cancels++),
        ),
        boundary,
      ),
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('keystone_qr_enlarge')),
    );
    await tester.tap(find.byKey(const ValueKey('keystone_qr_enlarge')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    request.value = const ['UR:REPLACEMENT/A'];
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('keystone_qr_focus')), findsNothing);
    expect(cancels, 0);
    await tester.ensureVisible(
      find.byKey(const ValueKey('keystone_qr_enlarge')),
    );
    await tester.tap(find.byKey(const ValueKey('keystone_qr_enlarge')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('keystone_qr_focus')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
  for (final paintFocusFirst in [false, true]) {
    testWidgets(
      'removing the request removes its dialog (painted: $paintFocusFirst)',
      (tester) async {
        await desktopVotingProfiles.first.apply(tester);
        final boundary = GlobalKey();
        final show = ValueNotifier(true);
        addTearDown(show.dispose);
        await tester.pumpWidget(
          _app(
            ValueListenableBuilder(
              valueListenable: show,
              builder: (_, visible, _) =>
                  visible ? _modal(votingQrFrames) : const SizedBox(),
            ),
            boundary,
          ),
        );
        await tester.tap(find.byKey(const ValueKey('keystone_qr_enlarge')));
        if (paintFocusFirst) {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
        }
        show.value = false;
        await tester.pump();
        await tester.pump();
        expect(find.byKey(const ValueKey('keystone_qr_focus')), findsNothing);
        expect(find.byType(Dialog), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
  for (final locale in ['en', 'ko', 'zh']) {
    testWidgets('large text retains actions and focus at $locale', (
      tester,
    ) async {
      await desktopVotingProfiles.first.apply(tester);
      final boundary = GlobalKey();
      await tester.pumpWidget(
        _app(
          _modal(votingQrFrames),
          boundary,
          scale: 2,
          locale: Locale(locale),
        ),
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('keystone_qr_normal')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('keystone_scan_help_toggle')));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        tester
            .getRect(
              find.byKey(const ValueKey('keystone_signing_secondary_action')),
            )
            .bottom,
        lessThanOrEqualTo(720),
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('keystone_qr_enlarge')),
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('keystone_qr_enlarge')),
      );
      await tester.tap(find.byKey(const ValueKey('keystone_qr_enlarge')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('keystone_qr_close_focus')),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    });
  }
}

@Tags(['mobile'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/layout/mobile/mobile_page_viewport.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/keystone_pczt_qr_stage.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/mobile_keystone_pczt_signing_flow.dart';
import 'package:zcash_wallet/src/features/migration/widgets/mobile/mobile_ironwood_keystone_signing_view.dart';

import '../../support/app_test_fonts.dart';
import '../../support/keystone_qr_capture.dart';
import '../../support/voting_display_profiles.dart';
import '../../support/voting_qr_frames.dart';

void main() {
  setUpAll(loadAppTestFonts);
  for (final profile in mobileVotingProfiles) {
    for (final scale in [1.0, 2.0]) {
      for (final migration in [false, true]) {
        testWidgets(
          '${migration ? 'migration' : 'shared mobile signing'} QR on ${profile.name} at text $scale',
          (tester) async {
            await profile.apply(tester);
            final boundary = GlobalKey();
            final content = migration
                ? MobileIronwoodKeystoneSigningView(
                    state: MobileIronwoodKeystoneSigningViewState.ready,
                    round: MobileIronwoodKeystoneSigningRound.migrationBatch,
                    qrParts: votingQrFrames,
                    qrBuilder: (size) => KeystonePcztQrStage(
                      key: const ValueKey('capture_qr'),
                      phase: KeystonePcztQrStagePhase.ready,
                      urParts: votingQrFrames,
                      error: null,
                      size: size,
                    ),
                    onNext: () {},
                    onCancel: () {},
                  )
                : MobileKeystonePcztSigningFlow(
                    title: 'Confirm transaction',
                    description: 'Scan with Keystone.',
                    keyPrefix: 'capture',
                    preparePczt: (_, _) async =>
                        MobileKeystonePcztSigningPayload(
                          urParts: votingQrFrames,
                          pcztWithProofs: Future.value(const [1]),
                        ),
                    onSigned: (_, _, _, _) async {},
                    friendlyError: (_) => 'Failed',
                    onCancel: () {},
                  );
            await tester.pumpWidget(
              ProviderScope(
                child: MaterialApp(
                  localizationsDelegates: appLocalizationsDelegates,
                  supportedLocales: appSupportedLocales(),
                  locale: Locale(
                    ['en', 'ko', 'zh'][mobileVotingProfiles.indexOf(profile) %
                        3],
                  ),
                  builder: (context, child) => AppTheme(
                    data: AppThemeData.dark,
                    child: MediaQuery(
                      data: MediaQuery.of(
                        context,
                      ).copyWith(textScaler: TextScaler.linear(scale)),
                      child: RepaintBoundary(key: boundary, child: child!),
                    ),
                  ),
                  home: MobilePageViewport(child: content),
                ),
              ),
            );
            await tester.pump();
            await tester.pump();
            await checkKeystoneQrFrames(
              tester,
              boundary,
              profile.ratio,
              qr: find.byKey(
                ValueKey(migration ? 'capture_qr' : 'capture_qr_stage'),
              ),
            );
            for (final key
                in migration
                    ? [
                        'mobile_ironwood_keystone_signing_next',
                        'mobile_ironwood_keystone_signing_cancel',
                      ]
                    : ['capture_get_signature', 'capture_cancel']) {
              final rect = tester.getRect(find.byKey(ValueKey(key)));
              expect(rect.top, greaterThanOrEqualTo(0));
              expect(
                rect.bottom,
                lessThanOrEqualTo(profile.size.height - profile.bottom),
              );
            }
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox());
          },
        );
      }
    }
  }
}

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/formatting/zec_amount.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/privacy_mode_provider.dart';

/// [zatoshi] with its ticker, masked in privacy mode. Call from build.
String poolMigrationAmountText(WidgetRef ref, BigInt zatoshi) =>
    hideAmountIfPrivacyMode(
      ZecAmount.fromZatoshi(zatoshi).activityDetail.toString(),
      privacyModeEnabled: ref.watch(privacyModeProvider),
    );

/// Marks what a move gives away, on a card that is dark on a light page and
/// light on a dark one.
Color migrationTradeoffHighlight(BuildContext context) =>
    context.colors.background.window == AppColors.dark.background.window
    ? const Color(0xFFCA4ADC)
    : const Color(0xFFC06ECE);

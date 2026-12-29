import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_toast.dart';
import '../providers/vault_beta_provider.dart';

/// The same discreet opt-in works on first launch and when adding an account.
class WelcomeTagline extends ConsumerStatefulWidget {
  const WelcomeTagline({super.key});

  @override
  ConsumerState<WelcomeTagline> createState() => _WelcomeTaglineState();
}

class _WelcomeTaglineState extends ConsumerState<WelcomeTagline> {
  int _taps = 0;
  Timer? _reset;

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  void _onTap() {
    _reset?.cancel();
    if (++_taps < 7) {
      _reset = Timer(const Duration(seconds: 1), () => _taps = 0);
      return;
    }
    _taps = 0;
    unawaited(ref.read(vaultBetaProvider.notifier).enable());
    showAppToast(context, context.l10n.vaultBetaEnabled);
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    excludeFromSemantics: true,
    onTap: _onTap,
    child: Text(
      'Shielded\nby default', // l10n-ignore: brand tagline
      textAlign: TextAlign.center,
      style: AppTypography.displayLarge.copyWith(
        color: const Color(0xffffffff),
        fontSize: 56,
        height: 1.02,
        letterSpacing: -1.68,
      ),
    ),
  );
}

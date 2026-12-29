import 'package:flutter/widgets.dart';

import '../../../core/theme/app_theme.dart';

enum OnboardingSidebarArtwork {
  intro,
  keystone,
  walletDetails,
  customiseAccount,
  setPassword,
}

/// Existing desktop artwork and framing shared by hardware onboarding flows.
class OnboardingSidebarIllustration extends StatelessWidget {
  const OnboardingSidebarIllustration({required this.artwork, super.key});

  final OnboardingSidebarArtwork artwork;

  @override
  Widget build(BuildContext context) {
    final theme = context.appTheme == AppThemeData.dark ? 'dark' : 'light';
    final name = switch (artwork) {
      OnboardingSidebarArtwork.intro => 'intro',
      OnboardingSidebarArtwork.keystone => 'keystone',
      OnboardingSidebarArtwork.walletDetails => 'wallet_details',
      OnboardingSidebarArtwork.customiseAccount => 'customise_account',
      OnboardingSidebarArtwork.setPassword => 'set_password',
    };
    final customise = artwork == OnboardingSidebarArtwork.customiseAccount;
    final suffix = customise ? '' : '_$theme';
    return IgnorePointer(
      child: Align(
        alignment: Alignment.bottomCenter,
        child: SizedBox(
          width: 256,
          height: customise ? 430 : 405,
          child: Image.asset(
            'assets/illustrations/desktop/onboarding_${name}_sidebar$suffix.webp',
            fit: BoxFit.cover,
            alignment: Alignment.bottomCenter,
          ),
        ),
      ),
    );
  }
}

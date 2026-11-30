import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/network_privacy_provider.dart';

/// Holds first-run actions and incoming Gift links while an entry settings
/// sheet is open, even when the network transport is ready.
class WelcomeNetworkSettingsNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void setPresented(bool value) {
    if (!ref.mounted) return;
    state = value;
  }
}

final welcomeNetworkSettingsPresentedProvider =
    NotifierProvider<WelcomeNetworkSettingsNotifier, bool>(
      WelcomeNetworkSettingsNotifier.new,
    );

bool welcomeNetworkReady(NetworkPrivacyState state) =>
    !state.isBusy &&
    !(state.status == NetworkPrivacyConnectionStatus.failed &&
        state.torEnabled);

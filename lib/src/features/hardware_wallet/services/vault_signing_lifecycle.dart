import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

bool get _desktop => switch (defaultTargetPlatform) {
  TargetPlatform.macOS ||
  TargetPlatform.windows ||
  TargetPlatform.linux => true,
  _ => false,
};

/// Focus loss keeps desktop scanning visible; a hidden window never scans.
bool isVaultSigningForeground(AppLifecycleState? state) =>
    state == null ||
    state == AppLifecycleState.resumed ||
    (state == AppLifecycleState.inactive && _desktop);

/// Backgrounding suspends presentation, not a retained signing operation.
/// Session/account/auth changes still retire through their existing boundaries.
bool isVaultSigningOwnerRetained(AppLifecycleState? state) =>
    state != AppLifecycleState.detached;

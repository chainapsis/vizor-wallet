// l10n-ignore-file: developer-only demo entry point, never shipped.
// Hardware wallet key switch demo. `scripts/hw-demo/run-macos.sh` and
// `run-ios.sh` build this target with the `hw-demo` Rust feature; see
// `rust/hw_demo/README.md`.

import 'package:desktop_window_bootstrap/desktop_window_bootstrap.dart';
import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import 'src/core/layout/app_layout.dart';
import 'src/features/hw_demo/hw_demo_screen.dart';
import 'src/rust/frb_generated.dart';

/// Opens the demo straight away, without the wallet's own bootstrap, storage
/// or sync.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  if (kAppFormFactor == AppFormFactor.desktop) {
    await initializeDesktopWindow();
    await DesktopWindowBootstrap.initialize(
      visualStyle: DesktopWindowVisualStyle.opaque,
    );
    await windowManager.setAspectRatio(0);
    await windowManager.setMinimumSize(const Size(1280, 800));
    await windowManager.setSize(const Size(1600, 980));
    await windowManager.center();
    await showDesktopWindow();
  }
  runApp(const HwDemoApp());
}

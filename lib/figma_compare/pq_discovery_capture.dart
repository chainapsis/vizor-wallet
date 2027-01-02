import 'dart:async';

import 'package:flutter/material.dart';

import '../src/core/config/pq_discovery_mode.dart';
import '../src/features/settings/widgets/pq_discovery_setting.dart';

Widget buildDesktopPqDiscoveryCapture(BuildContext context) => Center(
  child: PqDiscoveryModal(
    current: PqDiscoveryMode.scanning,
    onCancel: () {},
    onUpdate: (_) async {},
  ),
);

// Keeps the root navigator's sheet inside the screenshot's repaint boundary.
Widget buildMobilePqDiscoveryCapture(BuildContext context) => Navigator(
  onGenerateRoute: (_) =>
      MaterialPageRoute<void>(builder: (_) => const _OpenSheet()),
);

class _OpenSheet extends StatefulWidget {
  const _OpenSheet();

  @override
  State<_OpenSheet> createState() => _OpenSheetState();
}

class _OpenSheetState extends State<_OpenSheet> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(showPqDiscoverySheet(context, PqDiscoveryMode.scanning));
      }
    });
  }

  @override
  Widget build(BuildContext context) => const Scaffold();
}

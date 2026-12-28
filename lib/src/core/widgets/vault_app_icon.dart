import 'package:flutter/widgets.dart';

/// The other app's identity; this never replaces QR or viewing-access content.
class VaultAppIcon extends StatelessWidget {
  const VaultAppIcon({this.size = 40, super.key});

  final double size;

  @override
  Widget build(BuildContext context) => Image.asset(
    'assets/illustrations/vizor_vault_app_icon.webp',
    width: size,
    height: size,
    excludeFromSemantics: true,
  );
}

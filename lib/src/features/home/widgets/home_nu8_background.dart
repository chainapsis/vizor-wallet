import 'package:flutter/widgets.dart';

import '../../../core/layout/app_form_factor.dart';
import '../../../core/theme/app_theme.dart';

/// Figma's Bonsai illustration and its radial/vertical alpha masks. The shared
/// WebPs contain artwork only; the window color remains theme-dependent.
class HomeNu8Background extends StatelessWidget {
  const HomeNu8Background({super.key});

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: context.colors.background.window,
    child: LayoutBuilder(
      builder: (context, constraints) {
        const mobile = kAppFormFactor == AppFormFactor.mobile;
        final width = constraints.maxWidth;
        return Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: width * 720 / (mobile ? 393 : 1080),
              child: Image.asset(
                mobile
                    ? 'assets/illustrations/home_nu8_background_mobile.webp'
                    : 'assets/illustrations/home_nu8_background.webp',
                key: const ValueKey('home_nu8_background'),
                fit: BoxFit.fill,
                excludeFromSemantics: true,
              ),
            ),
          ],
        );
      },
    ),
  );
}

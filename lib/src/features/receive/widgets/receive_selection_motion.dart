import 'package:flutter/widgets.dart';

import '../../../core/layout/app_form_factor.dart';

/// Shared timing for the Receive pool pager and its subordinate selector.
abstract final class ReceiveSelectionMotion {
  static const duration = kAppFormFactor == AppFormFactor.mobile
      ? Duration(milliseconds: 300)
      : Duration(milliseconds: 420);
  static const Curve curve = kAppFormFactor == AppFormFactor.mobile
      ? Cubic(0.32, 0.72, 0, 1)
      : Curves.easeInOutCubic;
}

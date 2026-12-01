import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_toast.dart';
import '../../address_scan/domain/address_scan_payload.dart';

/// Refuses a multi-recipient paste before the recipient controller or any
/// dependent send state is changed.
TextInputFormatter sendRecipientInputFormatter(BuildContext context) =>
    TextInputFormatter.withFunction((previous, next) {
      if (hasMultipleZcashRecipients(next.text) ||
          hasMultipleZcashRecipients(_replacementText(previous, next))) {
        showMultipleRecipientsUnsupported(context);
        return previous;
      }
      return next;
    });

void showMultipleRecipientsUnsupported(BuildContext context) {
  showAppToast(
    context,
    context.l10n.sendScanMultipleRecipientsUnsupported,
    iconName: AppIcons.warning,
    tone: AppToastTone.destructive,
  );
}

/// The pasted link can occupy just the selection in an existing address.
String _replacementText(TextEditingValue previous, TextEditingValue next) {
  final selection = previous.selection;
  if (!selection.isValid || selection.end > previous.text.length) return '';
  final prefix = previous.text.substring(0, selection.start);
  final suffix = previous.text.substring(selection.end);
  final end = next.text.length - suffix.length;
  if (end <= prefix.length ||
      !next.text.startsWith(prefix) ||
      !next.text.endsWith(suffix)) {
    return '';
  }
  return next.text.substring(prefix.length, end);
}

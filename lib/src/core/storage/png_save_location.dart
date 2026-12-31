import 'package:file_selector/file_selector.dart';
import 'package:path_provider/path_provider.dart';

import '../l10n/l10n.dart';

XTypeGroup pngSaveType(AppLocalizations l10n) => XTypeGroup(
  label: l10n.fileTypePng,
  extensions: const ['png'],
  mimeTypes: const ['image/png'],
  uniformTypeIdentifiers: const ['public.png'],
);

/// Asks the platform's own save panel where a PNG the user is exporting
/// should go, and returns the chosen absolute path (null when cancelled).
Future<String?> pickPngSaveLocation(
  AppLocalizations l10n, {
  required String suggestedName,
}) => pickSaveLocation(suggestedName: suggestedName, type: pngSaveType(l10n));

/// Asks the platform's own save panel where an exported file should go, and
/// returns the chosen absolute path (null when cancelled).
///
/// On sandboxed macOS the panel is the only way to reach a folder outside the
/// app container, and it is also where the user confirms replacing a file they
/// already have. It grants access to the chosen file only, so write that file
/// directly rather than through a sibling temporary file.
Future<String?> pickSaveLocation({
  required String suggestedName,
  required XTypeGroup type,
}) async {
  final location = await getSaveLocation(
    suggestedName: suggestedName,
    // Open on Downloads rather than wherever the panel last was: an export is
    // something the user is about to hand to someone else.
    initialDirectory: await _downloadsDirectoryPath(),
    canCreateDirectories: true,
    acceptedTypeGroups: [type],
  );
  return location?.path;
}

/// The platform Downloads folder, or null when the platform has none — the
/// panel then opens wherever it would have anyway.
Future<String?> _downloadsDirectoryPath() async {
  try {
    return (await getDownloadsDirectory())?.path;
  } on Object {
    return null;
  }
}

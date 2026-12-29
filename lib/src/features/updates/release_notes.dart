import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:markdown/markdown.dart' as md;

import '../../core/config/app_version_config.dart';
import '../../core/network/network_http_client.dart';
import '../../providers/network_privacy_provider.dart';

const _maxBytes = 16 * 1024;
final _stableVersion = RegExp(r'^[0-9]+\.[0-9]+\.[0-9]+$');

/// A document for one exact desktop tag. A prerelease must never inherit
/// the stable version's notes, even if the base version is identical.
class ReleaseNotes {
  const ReleaseNotes._(this.version, this.blocks);

  final String version;
  final List<md.Node> blocks;

  static ReleaseNotes? parse(String version, String source) {
    if (!_stableVersion.hasMatch(version) || source.length > _maxBytes) {
      return null;
    }
    final expectedTitle =
        'Vizor Wallet v$version'; // l10n-ignore: release_notes/README.md file format
    final nodes = md.Document(encodeHtml: false).parse(source);
    if (nodes.length < 2 ||
        nodes.first is! md.Element ||
        (nodes.first as md.Element).tag != 'h1' ||
        nodes.first.textContent != expectedTitle ||
        !nodes.skip(1).any((node) => node.textContent.trim().isNotEmpty)) {
      return null;
    }
    return ReleaseNotes._(version, nodes.sublist(1));
  }
}

final releaseNotesClientProvider = Provider<NetworkHttpClient Function()>(
  (_) => NetworkHttpClient.new,
);

/// Fetch optional display copy independently of the actual update. Only the
/// validated target version enters the URL, never a URL from the update feed.
final releaseNotesProvider = FutureProvider.autoDispose
    .family<ReleaseNotes?, String>((ref, version) async {
      if (!_stableVersion.hasMatch(version) ||
          !ref.watch(networkPrivacyProvider.select((s) => s.hasSettledRoute))) {
        return null;
      }

      final client = ref.read(releaseNotesClientProvider)();
      final cancelled = Completer<void>();
      ref.onDispose(() => cancelled.complete());
      try {
        final response = await client.request(
          'GET', // l10n-ignore: HTTP method
          Uri.https(
            'raw.githubusercontent.com',
            '/$kVizorReleaseRepository/refs/tags/release/v$version/release_notes/v$version.md',
          ),
          cancelSignal: cancelled.future,
          maxRedirects: 0,
          maxBodyBytes: _maxBytes,
          timeout: const Duration(seconds: 15),
        );
        if (response.statusCode != HttpStatus.ok || !ref.mounted) return null;
        final notes = ReleaseNotes.parse(
          version,
          utf8.decode(response.bodyBytes),
        );
        if (notes != null) ref.keepAlive();
        return notes;
      } catch (_) {
        // Offline, missing or malformed notes must never block the updater.
        return null;
      } finally {
        client.close(force: true);
      }
    });

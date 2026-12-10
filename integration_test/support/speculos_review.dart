import 'dart:async';
import 'dart:convert';
import 'dart:io';

Future<bool> approveNextSpeculosReview(
  String apiUrl, {
  bool reject = false,
  List<String> expectedUnifiedAddresses = const [],
  bool allowAddressWarning = true,
}) async {
  final client = HttpClient();
  final deadline = DateTime.now().add(const Duration(minutes: 2));
  var reviewStarted = false;
  var addressWarning = false;
  var verificationFailed = false;
  final screens = <String>[];
  try {
    while (DateTime.now().isBefore(deadline)) {
      final screen = await _currentScreenText(client, apiUrl);
      if (screens.lastOrNull != screen) screens.add(screen);
      final normalized = screen
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim()
          .toLowerCase();
      if (normalized.contains('address cannot be checked')) {
        if (!allowAddressWarning) {
          throw StateError(
            'The device could not display the original test address.',
          );
        }
        addressWarning = true;
        reviewStarted = true;
      }
      if (normalized.contains('transaction cannot be verified')) {
        verificationFailed = true;
        reviewStarted = true;
      }
      if (normalized.contains('review') ||
          normalized.contains('export') ||
          normalized.contains('viewing key')) {
        reviewStarted = true;
      }
      if (reviewStarted) {
        if (addressWarning && normalized == 'continue' && !reject) {
          // Continue past this expected fixture warning; approval is still required.
          await _pressButton(client, apiUrl, 'both');
          addressWarning = false;
          await Future<void>.delayed(const Duration(milliseconds: 150));
          continue;
        }
        final rejectionChoice = const {
          'reject',
          'reject transaction',
          'reject export',
          'cancel',
          'close',
        }.contains(normalized);
        if (verificationFailed && rejectionChoice && !reject) {
          await _pressButton(client, apiUrl, 'both');
          throw StateError('The device could not verify the test transaction.');
        }
        final actionable = reject
            ? rejectionChoice
            : normalized.contains('approve') ||
                  normalized.contains('accept') ||
                  normalized.contains('confirm') ||
                  normalized.contains('sign transaction');
        if (actionable) {
          if (!reject && expectedUnifiedAddresses.isNotEmpty) {
            final addressText = screens
                .expand((text) => text.split(RegExp(r'\s+')))
                .where(
                  (word) =>
                      word.isNotEmpty &&
                      word.codeUnits.every(
                        (c) => 'qpzry9x8gf2tvdw0s3jn54khce6mua7l1'.codeUnits
                            .contains(c),
                      ),
                )
                .join();
            for (final address in expectedUnifiedAddresses) {
              if (!addressText.contains(address)) {
                throw StateError(
                  'The complete original UA was missing from device review.',
                );
              }
            }
          }
          await _pressButton(client, apiUrl, 'both');
          return true;
        }
        await _pressButton(
          client,
          apiUrl,
          !reject && normalized.contains('cancel') ? 'left' : 'right',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    throw TimeoutException(
      'Speculos review did not become ${reject ? 'rejectable' : 'approvable'}.',
    );
  } finally {
    client.close();
  }
}

Future<String> _currentScreenText(HttpClient client, String apiUrl) async {
  final request = await client.getUrl(
    Uri.parse('$apiUrl/events?currentscreenonly=true'),
  );
  final response = await request.close();
  final body = await utf8.decoder.bind(response).join();
  if (response.statusCode < 200 || response.statusCode >= 300) {
    throw HttpException(
      'Speculos events returned HTTP ${response.statusCode}.',
    );
  }
  final decoded = jsonDecode(body) as Map<String, dynamic>;
  final events = decoded['events']! as List<dynamic>;
  return events
      .cast<Map<String, dynamic>>()
      .map((event) => event['text'])
      .whereType<String>()
      .join(' ');
}

Future<void> _pressButton(
  HttpClient client,
  String apiUrl,
  String button,
) async {
  final request = await client.postUrl(Uri.parse('$apiUrl/button/$button'));
  request.headers.contentType = ContentType.json;
  request.write(jsonEncode({'action': 'press-and-release'}));
  final response = await request.close();
  await response.drain<void>();
  if (response.statusCode < 200 || response.statusCode >= 300) {
    throw HttpException(
      'Speculos button returned HTTP ${response.statusCode}.',
    );
  }
}

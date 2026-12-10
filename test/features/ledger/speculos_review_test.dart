import 'dart:io';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import '../../../integration_test/support/speculos_review.dart';

void main() {
  Future<void> scenario(
    List<(String, String)> steps, {
    bool reject = false,
    List<String> addresses = const [],
    bool expectFailure = false,
    bool allowAddressWarning = true,
    int? completedSteps,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var index = 0;
    server.listen((request) async {
      request.response.headers.contentType = ContentType.json;
      if (request.uri.path == '/events') {
        request.response.write(
          jsonEncode({
            'events': [
              {'text': steps[index].$1},
            ],
          }),
        );
      } else {
        final button = request.uri.path.split('/').last;
        if (button != steps[index].$2) {
          request.response.statusCode = HttpStatus.badRequest;
        } else {
          index++;
        }
        request.response.write('{}');
      }
      await request.response.close();
    });
    final result = approveNextSpeculosReview(
      'http://127.0.0.1:${server.port}',
      reject: reject,
      expectedUnifiedAddresses: addresses,
      allowAddressWarning: allowAddressWarning,
    );
    if (expectFailure) {
      await expectLater(result, throwsStateError);
    } else {
      expect(await result, isTrue);
    }
    expect(index, completedSteps ?? steps.length);
  }

  test(
    'address warning continues into review and checks every address page',
    () async {
      await scenario(
        [
          ('Address cannot be  checked for 1 output(s)', 'right'),
          ('Continue', 'both'),
          ('Review transaction to send ZEC', 'right'),
          ('Output...ess (1/2) u1qpzr y9x8', 'right'),
          ('Output...ess (2/2) gf2tvd', 'right'),
          ('Sign transaction', 'both'),
        ],
        addresses: ['u1qpzry9x8gf2tvd'],
      );
    },
  );

  test('warning rejection never accepts Continue', () async {
    await scenario([
      ('Address cannot be checked for 1 output(s)', 'right'),
      ('Continue', 'right'),
      ('Reject transaction', 'both'),
    ], reject: true);
  });

  test('refusal body containing rejected is not a rejection button', () async {
    await scenario([
      ('Transaction cannot be verified', 'right'),
      ('This transaction will be rejected.', 'right'),
      ('Reject transaction', 'both'),
    ], reject: true);
  });

  test(
    'an unverified transaction is dismissed without claiming approval',
    () async {
      await scenario([
        ('Transaction cannot be verified', 'right'),
        ('Reject transaction', 'both'),
      ], expectFailure: true);
    },
  );
  test('missing address pages prevent approval', () async {
    await scenario(
      [
        ('Review transaction', 'right'),
        ('Output...ess (1/2) u1qpzr', 'right'),
        ('Sign transaction', 'both'),
      ],
      addresses: ['u1qpzry9x8gf2tvd'],
      expectFailure: true,
      completedSteps: 2,
    );
  });

  test('a known-address scenario refuses a missing-address warning', () async {
    await scenario(
      [('Address cannot be checked for 1 output(s)', 'right')],
      allowAddressWarning: false,
      expectFailure: true,
      completedSteps: 0,
    );
  });
}

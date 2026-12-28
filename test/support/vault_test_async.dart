import 'package:flutter_test/flutter_test.dart';

// Cached SDK broadcast cancellation futures can cross the widget fake clock.
// Drive both queues with bounded turns; settling frames alone is no receipt.
Future<void> flush(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
}

Future<T> drive<T>(WidgetTester tester, Future<T> operation) async {
  var done = false;
  T? result;
  Object? error;
  operation.then(
    (value) {
      result = value;
      done = true;
    },
    onError: (Object e) {
      error = e;
      done = true;
    },
  );
  for (var i = 0; i < 30 && !done; i++) {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  expect(
    done,
    isTrue,
    reason: 'Native camera operation must settle after bounded pumps.',
  );
  if (error != null) throw error!;
  return result as T;
}

Future<void> settle(WidgetTester tester) async {
  await tester.pumpAndSettle();
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
  }
}

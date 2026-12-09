import 'package:flutter_test/flutter_test.dart';

/// Waits until [done] is true, checking every 10 ms, and FAILS the test if
/// it still is not after [timeout]. Use it where a test would otherwise sleep
/// a fixed time and hope: a fixed sleep is too short on a loaded machine and
/// wasted time on a fast one.
///
/// [what] names the awaited thing in the failure message. Real time: inside
/// `testWidgets` call it from `tester.runAsync`.
Future<void> waitUntil(
  bool Function() done, {
  String what = 'the awaited condition',
  Duration timeout = const Duration(seconds: 10),
}) async {
  final waited = Stopwatch()..start();
  while (!done()) {
    if (waited.elapsed > timeout) {
      fail('Timed out after ${timeout.inSeconds} s waiting for $what');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

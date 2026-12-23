import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/scroll/clipboard.dart';

void main() {
  test('waits for confirmed window focus', () async {
    var calls = 0;
    await ScrollClipboard.awaitWindowFocus(probe: () async => ++calls == 3);
    expect(calls, 3);
  });
  test('focus failure terminates', () async {
    await expectLater(
      ScrollClipboard.awaitWindowFocus(
        probe: () async => false,
        timeout: const Duration(milliseconds: 60),
      ),
      throwsA(anything),
    );
  });
}

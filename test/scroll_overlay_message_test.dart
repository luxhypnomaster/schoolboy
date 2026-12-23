import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/scroll/overlay_message.dart';

void main() {
  test('missing transport reply does not block application reply', () async {
    final pending = Completer<void>();
    await sendOverlayMessage(() => pending.future,
        timeout: const Duration(milliseconds: 20));
    expect(pending.isCompleted, isFalse);
  });
  test('transport error remains visible', () async {
    await expectLater(sendOverlayMessage(() async => throw StateError('failed')),
        throwsStateError);
  });
}

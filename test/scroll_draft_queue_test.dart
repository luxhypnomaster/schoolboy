import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/scroll/text_buffer.dart';

void main() {
  final now = DateTime.utc(2027, 1, 1);
  test('one slot survives offline and remains bound to the same recipient until cleared', () {
    final queue = ScrollDraftQueue();
    expect(queue.enqueue('first', 'schoolboy', now), isTrue);
    expect(queue.enqueue('second', 'schoolboy', now), isFalse);
    expect(queue.textFor('student', now), isNull);
    expect(queue.textFor('schoolboy', now.add(const Duration(seconds: 119))), 'first');
    expect(queue.textFor('schoolboy', now), 'first');
    queue.clear();
    expect(queue.textFor('schoolboy', now), isNull);
    expect(queue.enqueue('second', 'schoolboy', now), isTrue);
  });
  test('deadline rejects late delivery and cancellation removes it', () {
    final queue = ScrollDraftQueue();
    queue.enqueue('draft', 'a', now);
    final deadline = now.add(const Duration(minutes: 2));
    expect(queue.expired(deadline), isTrue);
    expect(queue.textFor('a', deadline), isNull);
    queue.clear();
    expect(queue.isPending, isFalse);
    expect(queue.textFor('a', now), isNull);
  });
  test('queue does not alter remote connection or replay an ambiguous write', () {
    final home = File('lib/scroll/home.dart').readAsStringSync();
    final pending = home.split('void _tryPendingDraft()')[1].split('Future<void> _sendDraft')[0];
    final send = home.split('Future<void> _sendDraft(')[1].split('void _enter(')[0];
    expect(pending, contains('tab.ownsShell'));
    expect(pending, isNot(contains('DisconnectCommand')));
    expect(pending, isNot(contains('_onClosed')));
    expect(send, contains('on ScrollDraftNotSent'));
    expect(send, contains('catch (_) {\n      _pendingDraft.clear();'));
    final service = File('lib/services/session_service.dart').readAsStringSync();
    expect(service, contains('retryable = false; // A thrown write'));
  });
  test('multiline waits for bracketed paste, plain text does not', () {
    final queue = ScrollDraftQueue();
    queue.enqueue('a\nb', 'a', now);
    expect(queue.canPaste(bracketed: false), isFalse);
    expect(queue.canPaste(bracketed: true), isTrue);
    queue.clear();
    queue.enqueue('a', 'a', now);
    expect(queue.canPaste(bracketed: false), isTrue);
  });
}

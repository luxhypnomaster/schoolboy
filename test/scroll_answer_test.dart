import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/scroll/answer.dart';
import 'package:iroh_ssh_app/services/session_messages.dart';

void main() {
  test('semantic answer preserves Unicode and excludes metadata', () {
    final answer = ScrollAnswer.decode(jsonEncode({
      'version': 1, 'status': 'ready', 'text': 'Часть 5/5 завершена ✅',
      'answeredAt': '2026-12-22T08:30:00Z', 'thinking': 'not displayed',
    }));
    expect(answer.text, 'Часть 5/5 завершена ✅');
    expect(answer.answeredAt, '2026-12-22T08:30:00Z');
  });
  test('nonready state never displays old text', () {
    for (final status in ['running', 'no_answer', 'incomplete', 'unavailable', 'too_large']) {
      expect(ScrollAnswer.decode(jsonEncode({
        'version': 1, 'status': status, 'text': 'old',
      })).text, isNull);
    }
    expect(() => ScrollAnswer.decode('tmux 4/5'), throwsFormatException);
    expect(() => ScrollAnswer.decode('{"version":1,"status":"ready"}'), throwsFormatException);
  });
  test('answer request is distinct from a raw capture', () {
    final request = ServiceCommand.decode(HistoryCommand('s', 42, answer: true).encode()) as HistoryCommand;
    expect(request.answer, isTrue);
    expect(request.recent, isFalse);
    final raw = ServiceCommand.decode(HistoryCommand('s', 43).encode()) as HistoryCommand;
    expect(raw.answer, isFalse);
    expect(scrollAnswerCommand('schoolboy'), startsWith('python3 -c '));
    expect(() => scrollAnswerCommand("schoolboy; echo bad"), throwsFormatException);
  });
}

import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/scroll/history_page.dart';
void main() {
  test('real shell pages reconstruct snapshot without gaps', () async {
    final dir = await Directory.systemTemp.createTemp('scroll-page-');
    try {
      final lines = List.generate(4003, (i) => i % 17 == 0 ? '' : 'line $i');
      final file = File('${dir.path}/snapshot');
      await file.writeAsString("${lines.join('\n')}\n");
      final pages = <String>[];
      for (final start in [-6000, -4000, -2000]) {
        final command = historyPageCommand('scroll_1', start, start + 1999)
            .replaceFirst('tmux show-buffer -b scroll_1', 'cat "${file.path}"');
        final result = await Process.run('sh', ['-c', command]);
        expect(result.exitCode, 0);
        pages.add(result.stdout as String);
      }
      expect(pages.join(), await file.readAsString());
    } finally {
      await dir.delete(recursive: true);
    }
  }, skip: !Platform.isLinux);

  test('failed snapshot read is not an empty successful page', () async {
    final command = historyPageCommand('scroll_1', -4000, -2001)
        .replaceFirst('tmux show-buffer -b scroll_1', 'false');
    final result = await Process.run('sh', ['-c', command]);
    expect(result.exitCode, isNot(0));
  }, skip: !Platform.isLinux);

  test('line count preserves blank lines and trailing newline', () {
    expect(historyLineCount(''), 0);
    expect(historyLineCount('a\n\n'), 2);
    expect(historyLineCount('a\nb'), 2);
    expect(historyLineCount(List.filled(2000, 'x\n').join()), 2000);
  });
  test('page ranges are disjoint and include blank lines', () {
    expect(historyPageCommand('scroll_1', -4000, -2001), contains('tail -n 4000 | head -n -2000'));
    expect(historyPageCommand('scroll_1', -2000, -1), contains('tail -n 2000'));
  });
  test('reject invalid coordinates and buffer names', () {
    expect(() => historyPageCommand('bad;command', -2000, null), throwsArgumentError);
    expect(() => historyPageCommand('scroll_1', -1, -2), throwsArgumentError);
  });
}

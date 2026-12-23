import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/scroll/history_page.dart';
void main() {
  test('line count preserves blank lines and trailing newline', () {
    expect(historyLineCount(''), 0);
    expect(historyLineCount('a\n\n'), 2);
    expect(historyLineCount('a\nb'), 2);
    expect(historyLineCount(List.filled(2000, 'x\n').join()), 2000);
  });
  test('page ranges are disjoint and include blank lines', () {
    expect(historyPageCommand('scroll_1', -4000, -2001), contains('tail -n 4000 | head -n -2000'));
    expect(historyPageCommand('scroll_1', -2000, -1), endsWith('tail -n 2000'));
  });
  test('reject invalid coordinates and buffer names', () {
    expect(() => historyPageCommand('bad;command', -2000, null), throwsArgumentError);
    expect(() => historyPageCommand('scroll_1', -1, -2), throwsArgumentError);
  });
}

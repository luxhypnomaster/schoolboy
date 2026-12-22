import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/scroll/history_page.dart';
void main() {
  test('page ranges are disjoint and include blank lines', () {
    expect(historyPageCommand('scroll_1', -4000, -2001), contains('first=4000 -v skip=2000'));
    expect(historyPageCommand('scroll_1', -2000, -1), contains('first=2000 -v skip=0'));
  });
  test('reject invalid coordinates and buffer names', () {
    expect(() => historyPageCommand('bad;command', -2000, null), throwsArgumentError);
    expect(() => historyPageCommand('scroll_1', -1, -2), throwsArgumentError);
  });
}

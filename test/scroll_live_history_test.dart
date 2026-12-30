import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/scroll/live_history.dart';
import 'package:xterm/xterm.dart';

void main() {
  test('2000 lines, overlapping snapshots replace instead of append', () async {
    final live = Terminal()..resize(80, 24);
    live.write('PTY stays intact');
    final history = ScrollLiveHistory();
    String capture(int offset) =>
        List.generate(2000, (i) => 'row-${i + offset}\n').join();
    expect(await history.refresh(live, () async => capture(0), () => true), isTrue);
    expect(history.lineCount, 2000);
    expect(history.terminal!.buffer.getText(), contains('row-0'));
    expect(await history.refresh(live, () async => capture(1), () => true), isTrue);
    final text = history.terminal!.buffer.getText();
    expect(text, isNot(contains('row-0')));
    expect(text, contains('row-2000'));
    expect('row-1999'.allMatches(text), hasLength(1));
    expect(await history.refresh(live, () async => capture(1), () => true), isFalse);
    expect(live.buffer.getText(), contains('PTY stays intact'));
    history.terminal!.resize(100, 30);
    expect(live.viewWidth, 80);
    expect(live.viewHeight, 24);
    expect(await history.refresh(live, () async => capture(2), () => true), isTrue);
    expect(history.terminal!.viewWidth, 100);
    expect(history.terminal!.viewHeight, 30);
  });

  test('late, concurrent, browsing and failed captures preserve state', () async {
    final live = Terminal();
    final history = ScrollLiveHistory();
    var following = true;
    bool allowed() => following;
    await history.refresh(live, () async => 'old\n', allowed);
    final previous = history.terminal;
    final pending = Completer<String>();
    final update = history.refresh(live, () => pending.future, allowed);
    expect(await history.refresh(live, () async => 'other', allowed), isFalse);
    following = false;
    pending.complete('late');
    expect(await update, isFalse);
    expect(history.terminal, same(previous));
    following = true;
    expect(await history.refresh(live, () async => throw StateError('failed'), allowed), isFalse);
    expect(history.terminal, same(previous));
    final stale = Completer<String>();
    final next = history.refresh(live, () => stale.future, allowed);
    history.reset();
    stale.complete('old session');
    expect(await next, isFalse);
    expect(history.terminal, isNull);
    expect(await history.refresh(live, () async => 'new session', allowed), isTrue);
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/scroll/terminal_view.dart';
import 'package:xterm/xterm.dart';

void main() {
  testWidgets('long press keeps the first marker while scrolling history', (tester) async {
    final terminal = Terminal(maxLines: 2000)..resize(80, 24);
    for (var i = 0; i < 300; i++) {
      terminal.write('line $i\r\n');
    }
    final key = GlobalKey<ScrollTerminalState>();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ScrollTerminal(
      key: key, terminal: terminal, color: scrollGreen, resize: false,
      onSelection: (_) {}, onNotice: (_) {}, onOlder: () {},
    ))));
    await tester.pump();
    key.currentState!.toStart();
    await tester.pump();
    final view = find.byType(TerminalView);
    final scroll = tester.widget<TerminalView>(view).scrollController!;
    final gesture = await tester.startGesture(const Offset(100, 450));
    await tester.pump(const Duration(milliseconds: 600));
    expect(key.currentState!.selecting, isTrue);
    await gesture.moveBy(const Offset(0, -350));
    await tester.pump();
    await gesture.up();
    expect(scroll.offset, greaterThan(0));
    expect(key.currentState!.selecting, isTrue);
    await tester.longPressAt(const Offset(100, 450));
    await tester.pump();
    final selected = key.currentState!.selectedText();
    expect(selected, isNotNull);
    expect(selected!.split('\n').length, greaterThan(5));
  });

  test('Ctrl+End uses the PTY key protocol', () {
    final output = <String>[];
    final terminal = Terminal(onOutput: output.add);
    terminal.write('\x1b[?1049h');
    expect(terminal.keyInput(TerminalKey.end, ctrl: true), isTrue);
    expect(output.last, '\x1b[1;5F');
  });

  testWidgets('entering history moves away from latest output', (tester) async {
    final terminal = Terminal(maxLines: 2000);
    terminal.resize(80, 24);
    for (var i = 0; i < 300; i++) {
      terminal.write('line $i\r\n');
    }
    final key = GlobalKey<ScrollTerminalState>();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ScrollTerminal(
      key: key,
      terminal: terminal,
      color: scrollGreen,
      resize: false,
      onSelection: (_) {},
      onNotice: (_) {},
    ))));
    await tester.pump();
    final controller = tester.widget<TerminalView>(find.byType(TerminalView)).scrollController!;
    final bottom = controller.position.maxScrollExtent;
    expect(bottom, greaterThan(0));
    key.currentState!.enterHistory();
    await tester.pump();
    expect(key.currentState!.followingLive, isFalse);
    final initial = controller.offset;
    expect(initial, lessThan(bottom));
    await tester.drag(find.byType(TerminalView), const Offset(0, 100));
    await tester.pump();
    final older = controller.offset;
    expect(older, lessThan(initial));
    await tester.drag(find.byType(TerminalView), const Offset(0, -60));
    await tester.pump();
    expect(controller.offset, greaterThan(older));
    key.currentState!.toLive();
    await tester.pump();
    expect(key.currentState!.followingLive, isTrue);
    expect(controller.offset, controller.position.maxScrollExtent);
  });
}

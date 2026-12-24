import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/scroll/terminal_view.dart';
import 'package:xterm/xterm.dart';

void main() {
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

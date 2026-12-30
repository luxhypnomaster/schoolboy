import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/scroll/terminal_view.dart';
import 'package:xterm/xterm.dart';

void main() {
  testWidgets('live buffer scrolls through 200 lines and retains position on output', (tester) async {
    final terminal = Terminal(maxLines: 32768);
    terminal.resize(80, 24);
    for (var i = 0; i < 200; i++) {
      terminal.write('answer line $i\r\n');
    }
    final key = GlobalKey<ScrollTerminalState>();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ScrollTerminal(
      key: key, terminal: terminal, color: scrollGreen, resize: false,
      onSelection: (_) {}, onNotice: (_) {},
    ))));
    await tester.pump();
    final finder = find.byType(TerminalView);
    final controller = tester.widget<TerminalView>(finder).scrollController!;
    final bottom = controller.position.maxScrollExtent;
    expect(bottom, greaterThan(controller.position.viewportDimension));
    for (var i = 0; i < 30 && controller.offset > 0; i++) {
      await tester.drag(finder, const Offset(0, 400));
      await tester.pump();
    }
    expect(controller.offset, controller.position.minScrollExtent);
    expect(key.currentState!.followingLive, isFalse);
    terminal.write('new output\r\n');
    await tester.pump();
    expect(controller.offset, controller.position.minScrollExtent);
    key.currentState!.toLive();
    await tester.pump();
    expect(controller.offset, controller.position.maxScrollExtent);
    expect(key.currentState!.followingLive, isTrue);
    terminal.write('another line\r\n');
    await tester.pump();
    expect(controller.offset, controller.position.maxScrollExtent);
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/scroll/terminal_view.dart';
import 'package:xterm/xterm.dart';

void main() {
  testWidgets('alternate screen without mouse requests history', (tester) async {
    final terminal = Terminal(maxLines: 32768);
    terminal.resize(80, 24);
    terminal.write('\x1b[?1049h');
    expect(terminal.isUsingAltBuffer, isTrue);
    var requests = 0;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ScrollTerminal(
      terminal: terminal, color: scrollGreen, resize: false,
      onSelection: (_) {}, onNotice: (_) {},
      onAlternateHistory: () => requests++,
    ))));
    await tester.pump();
    await tester.dragFrom(const Offset(200, 200), const Offset(0, 100));
    await tester.pump();
    expect(requests, greaterThan(0));
  });
  testWidgets('alternate screen with mouse sends wheel instead of history', (tester) async {
    final terminal = Terminal(maxLines: 32768);
    terminal.resize(80, 24);
    terminal.write('\x1b[?1049h\x1b[?1000h\x1b[?1006h');
    final output = <String>[];
    terminal.onOutput = output.add;
    var requests = 0;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ScrollTerminal(
      terminal: terminal, color: scrollGreen, resize: false,
      onSelection: (_) {}, onNotice: (_) {},
      onAlternateHistory: () => requests++,
    ))));
    await tester.pump();
    await tester.dragFrom(const Offset(200, 200), const Offset(0, 100));
    await tester.pump();
    expect(requests, 0);
    expect(output.join(), contains('\x1b[<64;'));
  });
}

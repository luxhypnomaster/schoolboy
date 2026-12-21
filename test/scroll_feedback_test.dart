import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/scroll/edge_handle.dart';
import 'package:iroh_ssh_app/scroll/ansi_palette.dart';
import 'package:iroh_ssh_app/scroll/history.dart';
import 'package:iroh_ssh_app/scroll/home.dart';
import 'package:iroh_ssh_app/scroll/preferences.dart';
import 'package:iroh_ssh_app/scroll/terminal_view.dart';
import 'package:iroh_ssh_app/services/session_messages.dart';
import 'package:xterm/xterm.dart';

void main() {
  test('floating entry point remains available', () {
    expect(const ScrollHome(overlay: true).overlay, isTrue);
  });

  test('0.1.13 migrates old tab position once; retains subsequent drags', () {
    expect(ScrollPreferences.edgeYFromJson({'edgeYLower': .8}), .65);
    expect(ScrollPreferences.edgeYFromJson({'edgeY': .85}), .65);
    expect(ScrollPreferences.edgeYFromJson({'edgeY': .72, 'edgeGeometryVersion': 2}), .72);
    expect(scrollHandleTop(800, .65) + scrollHandleHeight / 2, 520);
  });

  testWidgets('strip flush right: 4.5 x 36 dp, 24 x 72 dp hit target', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Align(alignment: Alignment.centerRight, child: ScrollEdgeHandle()),
    ));
    final hit = tester.getRect(find.byType(ScrollEdgeHandle));
    final bar = tester.getRect(find.descendant(
      of: find.byType(ScrollEdgeHandle), matching: find.byType(ColoredBox),
    ));
    expect(hit.size, const Size(24, 72));
    expect(bar.size, const Size(4.5, 36));
    expect(bar.right, hit.right);
    expect(bar.center.dy, hit.center.dy);
  });

  test('history preserves SGR and strips cursor/OSC controls', () {
    expect(scrollHistoryAnsi('a\x1b[33mthinking\x1b[0m\n\x1b[2J\x1b]52;c;secret\x07answer'),
      'a\x1b[33mthinking\x1b[0m\r\nanswer');
  });

  test('ANSI gray foreground maps to amber across split SSH frames', () {
    final palette = ScrollAnsiPalette();
    expect(palette.push('text\x1b[38;2;128;'), 'text');
    expect(palette.push('128;128mthink\x1b[38;5;255manswer'), '\x1b[33mthink\x1b[37manswer');
    expect(palette.push('\x1b[48;2;128;128;128m\x1b[38;2;10;20;200m'), '\x1b[48;2;128;128;128m\x1b[38;2;10;20;200m');
  });

  test('recent history and staged input round-trip without changing ordinary input', () {
    final history = ServiceCommand.decode(HistoryCommand('s', 2, recent: true).encode()) as HistoryCommand;
    expect(history.recent, isTrue);
    final input = ServiceCommand.decode(InputCommand(
      sessionId: 's', dataBase64: 'YQ==', request: 'r', part: 2, last: false,
    ).encode()) as InputCommand;
    expect([input.request, input.part, input.last], ['r', 2, false]);
    final ordinary = ServiceCommand.decode(InputCommand(sessionId: 's', dataBase64: 'YQ==').encode()) as InputCommand;
    expect(ordinary.request, isNull);
  });

  testWidgets('new output follows the bottom until the user scrolls up', (tester) async {
    final terminal = Terminal(maxLines: 256);
    final key = GlobalKey<ScrollTerminalState>();
    await tester.pumpWidget(MaterialApp(
      home: SizedBox(width: 350, height: 200, child: ScrollTerminal(
        key: key, terminal: terminal, color: scrollGreen, resize: true,
        onSelection: (_) {}, onNotice: (_) {},
      )),
    ));
    terminal.write(List.generate(120, (i) => 'row $i\r\n').join());
    await tester.pumpAndSettle();
    final view = tester.widget<TerminalView>(find.byType(TerminalView));
    final scroll = view.scrollController!;
    expect(scroll.offset, scroll.position.maxScrollExtent);
    await tester.drag(find.byType(ScrollTerminal), const Offset(0, 100));
    await tester.pumpAndSettle();
    expect(key.currentState!.followingLive, isFalse);
    terminal.write('new output\r\n');
    await tester.pumpAndSettle();
    expect(key.currentState!.followingLive, isFalse);
    key.currentState!.toLive();
    expect(scroll.offset, scroll.position.maxScrollExtent);
  });
}

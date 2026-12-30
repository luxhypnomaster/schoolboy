import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/scroll/live_history.dart';
import 'package:iroh_ssh_app/scroll/terminal_view.dart';
import 'package:xterm/xterm.dart';

void main() {
  for (final projected in [true, false]) {
    testWidgets('pinch reflows cells and preserves ANSI; projection=$projected',
        (tester) async {
      final live = Terminal(maxLines: 32768)..resize(80, 24);
      final history = ScrollLiveHistory();
      const line = 'abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ';
      const colored = '\x1b[31m$line\x1b[0m';
      if (projected) {
        await history.refresh(live, () async => '$colored\n', () => true);
      }
      final terminal = projected ? history.terminal! : live;
      var font = 13.0;
      var zooming = false;
      final sizes = <int>[];
      live.onResize = (width, height, _, _) => sizes.add(width);
      await tester.pumpWidget(MaterialApp(home: Center(child: SizedBox(
        width: 430, height: 240,
        child: StatefulBuilder(builder: (_, update) => ScrollTerminal(
          terminal: terminal, color: scrollGreen,
          resize: projected || !zooming, fontSize: font,
          onSelection: (_) {}, onNotice: (_) {},
          onZoom: (size) => update(() { zooming = true; font = size; }),
          onZoomEnd: () => update(() { zooming = false; }),
        )),
      ))));
      await tester.pumpAndSettle();
      if (!projected) terminal.write('$colored\r\n');
      await tester.pumpAndSettle();

      int colorOfZ() {
        for (var index = 0; index < terminal.buffer.height; index++) {
          final row = terminal.buffer.lines[index];
          for (var i = 0; i < row.length; i++) {
            if (row.getCodePoint(i) == 90) return row.getForeground(i);
          }
        }
        throw StateError('end of colored line lost');
      }

      final initialColor = colorOfZ();
      final initialWidth = terminal.viewWidth;
      sizes.clear();
      final center = tester.getCenter(find.byType(ScrollTerminal));
      final a = await tester.startGesture(center.translate(-20, 0), pointer: 1);
      final b = await tester.startGesture(center.translate(20, 0), pointer: 2);
      await a.moveBy(const Offset(-35, 0));
      await b.moveBy(const Offset(35, 0));
      await tester.pumpAndSettle();
      expect(font, greaterThan(13));
      if (projected) {
        expect(terminal.viewWidth, lessThan(initialWidth));
      } else {
        expect(terminal.viewWidth, initialWidth);
      }
      expect(sizes, isEmpty);
      await b.up();
      await a.up();
      await tester.pumpAndSettle();

      final render = tester.state<TerminalViewState>(find.byType(TerminalView)).renderTerminal;
      expect(terminal.viewWidth, render.size.width ~/ render.cellSize.width);
      expect(terminal.viewWidth, lessThan(initialWidth));
      expect(terminal.buffer.getText(), contains(line));
      expect(colorOfZ(), initialColor);
      if (projected) {
        expect(sizes, isEmpty);
        expect(live.viewWidth, 80);
      } else {
        expect(sizes, [terminal.viewWidth]);
      }
    });
  }
}

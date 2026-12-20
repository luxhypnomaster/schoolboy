import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/scroll/terminal_view.dart';
import 'package:xterm/xterm.dart';

void main() {
  testWidgets('T16–T18: selection covers history and survives new output', (
    tester,
  ) async {
    final terminal = Terminal(maxLines: 256);
    final key = GlobalKey<ScrollTerminalState>();
    var selected = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 520,
            height: 190,
            child: ScrollTerminal(
              key: key,
              terminal: terminal,
              color: scrollGreen,
              resize: true,
              onSelection: (value) => selected = value,
              onNotice: (_) {},
            ),
          ),
        ),
      ),
    );
    final rows = List.generate(120, (i) => 'Школьник $i текст');
    terminal.write(rows.join('\r\n'));
    await tester.pumpAndSettle();
    final finder = find.byType(TerminalView);
    final view = tester.widget<TerminalView>(finder);
    final render = tester.state<TerminalViewState>(finder).renderTerminal;

    Future<void> putMarker(int row, int column) async {
      view.scrollController!.jumpTo((row - 2) * render.lineHeight);
      await tester.pump();
      await tester.longPressAt(
        render.localToGlobal(
          render.getOffset(CellOffset(column, row)) +
              Offset(render.cellSize.width / 3, render.lineHeight / 2),
        ),
      );
      await tester.pump();
    }

    await putMarker(4, 0);
    expect(selected, isTrue);
    await putMarker(101, rows[101].length - 1);
    final text = rows.getRange(4, 102).join('\n');
    expect(key.currentState!.selectedText(), text);
    final position = view.scrollController!.offset;
    terminal.write('\r\nновый вывод');
    await tester.pumpAndSettle();
    expect(key.currentState!.selectedText(), text);
    expect(view.scrollController!.offset, position);

    key.currentState!.clearSelection();
    expect(selected, isFalse);
    expect(key.currentState!.selectedText(), isNull);
    key.currentState!.toLive();
    expect(
      view.scrollController!.offset,
      view.scrollController!.position.maxScrollExtent,
    );
  });
}

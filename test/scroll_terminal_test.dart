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
  testWidgets('T29/T31/T36: output and pinch do not send terminal input', (
    tester,
  ) async {
    final terminal = Terminal();
    final outgoing = <String>[];
    terminal.onOutput = outgoing.add;
    var font = 13.0;
    var finished = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 430,
            height: 240,
            child: StatefulBuilder(
              builder: (_, update) => ScrollTerminal(
                terminal: terminal,
                color: scrollGreen,
                resize: true,
                fontSize: font,
                onZoom: (size) => update(() => font = size),
                onZoomEnd: () => finished = true,
                onSelection: (_) {},
                onNotice: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    terminal.write('ответ без ввода');
    await tester.pump();
    expect(terminal.buffer.getText(), contains('ответ без ввода'));
    final center = tester.getCenter(find.byType(ScrollTerminal));
    final left = await tester.startGesture(
      center.translate(-20, 0),
      pointer: 1,
    );
    final right = await tester.startGesture(
      center.translate(20, 0),
      pointer: 2,
    );
    await left.moveBy(const Offset(-35, 0));
    await right.moveBy(const Offset(35, 0));
    await tester.pump();
    await right.up();
    await left.up();
    expect(font, greaterThan(13));
    expect(finished, isTrue);
    expect(terminal.buffer.getText(), contains('ответ без ввода'));
    expect(outgoing, isEmpty);
  });
}

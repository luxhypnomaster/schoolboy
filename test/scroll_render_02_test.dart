import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/scroll/terminal_view.dart';
import 'package:xterm/xterm.dart';

Widget screen(Terminal terminal, {
  GlobalKey<ScrollTerminalState>? key,
  VoidCallback? history,
  VoidCallback? older,
  VoidCallback? newer,
  ValueChanged<double>? zoom,
  VoidCallback? zoomEnd,
}) => MaterialApp(home: Scaffold(body: ScrollTerminal(
  key: key, terminal: terminal, color: scrollGreen, resize: false,
  onSelection: (_) {}, onNotice: (_) {}, onAlternateHistory: history,
  onOlder: older, onNewer: newer, onZoom: zoom, onZoomEnd: zoomEnd,
)));

Terminal alt({bool mouse = false, bool sgr = true}) {
  final t = Terminal(maxLines: 32768);
  t.resize(80, 24);
  t.write('\x1b[?1049h');
  if (mouse) t.write('\x1b[?1000h${sgr ? '\x1b[?1006h' : ''}');
  return t;
}

void main() {
  testWidgets('one alternate history request per drag; no request upwards', (tester) async {
    final t = alt();
    var requests = 0;
    await tester.pumpWidget(screen(t, history: () => requests++));
    final g = await tester.startGesture(const Offset(200, 200));
    for (var i = 0; i < 10; i++) {
      await g.moveBy(const Offset(0, 20));
      await tester.pump();
    }
    await g.up();
    expect(requests, 1);
    await tester.dragFrom(const Offset(200, 400), const Offset(0, -100));
    expect(requests, 1);
    await tester.dragFrom(const Offset(200, 200), const Offset(0, 100));
    expect(requests, 2);
    await tester.pumpWidget(screen(t));
    await tester.dragFrom(const Offset(200, 200), const Offset(0, 100));
    expect(requests, 2);
  });

  for (final sgr in [true, false]) {
    testWidgets('wheel exact coordinates and both directions, sgr=$sgr', (tester) async {
      final t = alt(mouse: true, sgr: sgr);
      final output = <String>[];
      t.onOutput = output.add;
      var requests = 0;
      await tester.pumpWidget(screen(t, history: () => requests++));
      await tester.pump();
      final render = tester.state<TerminalViewState>(find.byType(TerminalView)).renderTerminal;
      final height = render.lineHeight;
      Offset at(int row) => render.localToGlobal(
        render.getOffset(CellOffset(10, row)) +
        Offset(render.cellSize.width / 2, height / 2));
      output.clear();
      final down = await tester.startGesture(at(5));
      await down.moveBy(Offset(0, 3 * height));
      await down.up();
      expect(output, isNotEmpty);
      expect(output.every((p) => sgr ? p == '\x1b[<64;11;9M' :
        p == String.fromCharCodes([27,91,77,96,43,41])), isTrue);
      output.clear();
      final up = await tester.startGesture(at(8));
      await up.moveBy(Offset(0, -3 * height));
      await up.up();
      expect(output, isNotEmpty);
      expect(output.every((p) => sgr ? p == '\x1b[<65;11;6M' :
        p == String.fromCharCodes([27,91,77,97,43,38])), isTrue);
      expect(requests, 0);
    });
  }

  testWidgets('held pinch survives long press and first release clears ghost', (tester) async {
    final t = alt();
    var requests = 0;
    var zooms = 0;
    var ends = 0;
    await tester.pumpWidget(screen(t, history: () => requests++,
      zoom: (_) => zooms++, zoomEnd: () => ends++));
    final a = await tester.startGesture(const Offset(150, 200), pointer: 11);
    final b = await tester.startGesture(const Offset(250, 200), pointer: 12);
    await tester.pump(const Duration(seconds: 1));
    await a.moveBy(const Offset(-30, 0));
    await b.moveBy(const Offset(30, 0));
    expect(zooms, 2);
    expect(ends, 0);
    // Simulate the other pointer's missing up event.
    await b.up();
    expect(ends, 1);
    final c = await tester.startGesture(const Offset(200, 200), pointer: 13);
    await c.moveBy(const Offset(0, 100));
    await c.up();
    expect(requests, 1);
    expect(zooms, 2);
    await a.cancel();
    expect(ends, 1);
  });

  testWidgets('snapshot switches, pages and explicit live return', (tester) async {
    final live = alt();
    final key = GlobalKey<ScrollTerminalState>();
    await tester.pumpWidget(screen(live, key: key));
    final snapshot = Terminal(maxLines: 32768)..resize(80, 24);
    for (var i = 0; i < 300; i++) {
      snapshot.write('line $i\r\n');
    }
    var older = 0;
    var newer = 0;
    await tester.pumpWidget(screen(snapshot, key: key,
      older: () => older++, newer: () => newer++));
    key.currentState!.enterHistory();
    await tester.pump();
    final scroll = tester.widget<TerminalView>(find.byType(TerminalView)).scrollController!;
    expect(key.currentState!.followingLive, isFalse);
    key.currentState!.toStart();
    await tester.dragFrom(const Offset(200, 200), const Offset(0, 100));
    expect(older, greaterThan(0));
    key.currentState!.toHistoryEnd();
    await tester.dragFrom(const Offset(200, 200), const Offset(0, -100));
    expect(newer, greaterThan(0));
    expect(key.currentState!.followingLive, isFalse);
    expect(scroll.offset, scroll.position.maxScrollExtent);
    await tester.pumpWidget(screen(live, key: key));
    await tester.pump();
    key.currentState!.toLive();
    expect(key.currentState!.followingLive, isTrue);
  });
}

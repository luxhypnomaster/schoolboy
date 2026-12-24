import 'dart:async';
import 'package:iroh_ssh_app/services/scroll_diag.dart';

import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart';

const scrollGreen = Color(0xff39ff14);
const scrollPink = Color(0xffff00dd);
const scrollYellow = Color(0xffffd66b);

class ScrollTerminal extends StatefulWidget {
  const ScrollTerminal({
    super.key,
    required this.terminal,
    required this.color,
    required this.resize,
    required this.onSelection,
    required this.onNotice,
    this.fontSize = 13,
    this.onAlternateHistory,
    this.onOlder,
    this.onNewer,
    this.onZoom,
    this.onZoomEnd,
  });

  final Terminal terminal;
  final Color color;
  final bool resize;
  final ValueChanged<bool> onSelection;
  final ValueChanged<String> onNotice;
  final double fontSize;
  final VoidCallback? onAlternateHistory;
  final VoidCallback? onOlder;
  final VoidCallback? onNewer;
  final ValueChanged<double>? onZoom;
  final VoidCallback? onZoomEnd;

  @override
  State<ScrollTerminal> createState() => ScrollTerminalState();
}

class ScrollTerminalState extends State<ScrollTerminal> {
  final _view = GlobalKey<TerminalViewState>();
  final _highlight = TerminalController();
  final _scroll = ScrollController();
  final _repaint = ValueNotifier(0);
  Buffer? _buffer;
  CellAnchor? _start;
  CellAnchor? _end;
  bool? _dragStart;
  Offset? _dragPosition;
  Timer? _autoScroll;
  bool _frameQueued = false;
  bool _follow = true;
  bool get followingLive => _follow && !selecting;
  final _fingers = <int, Offset>{};
  double? _initialDistance;
  double _initialFont = 13;
  double _wheelRemainder = 0;

  // Route application-owned scrolling to the terminal protocol, not the
  // local scrollback. Same policy as conduit_vt and andssh.
  bool get _applicationScroll => widget.onOlder == null && !selecting &&
      _terminal.mouseMode.reportScroll;

  void _scrollGesture(DragUpdateDetails details) {
    if (!_applicationScroll) {
      if (widget.onAlternateHistory != null && !selecting &&
          _terminal.isUsingAltBuffer && details.delta.dy > 0) {
        widget.onAlternateHistory!.call();
        return;
      }
      _scrollBy(-details.delta.dy);
      return;
    }
    final render = _view.currentState?.renderTerminal;
    if (render == null || render.lineHeight <= 0) return;
    final cell = render.getCellOffset(render.globalToLocal(details.globalPosition));
    final position = CellOffset(cell.x.clamp(0, _terminal.viewWidth - 1),
        (cell.y - _terminal.buffer.scrollBack).clamp(0, _terminal.viewHeight - 1));
    _wheelRemainder += details.delta.dy;
    while (_wheelRemainder.abs() >= render.lineHeight) {
      final up = _wheelRemainder > 0;
      _wheelRemainder += up ? -render.lineHeight : render.lineHeight;
      _terminal.mouseInput(
        up ? TerminalMouseButton.wheelUp : TerminalMouseButton.wheelDown,
        TerminalMouseButtonState.down,
        position,
      );
    }
  }

  void _down(PointerDownEvent event) {
    if (_fingers.containsKey(event.pointer)) _resetTouches();
    _fingers[event.pointer] = event.position;
    if (_fingers.length == 2 && widget.onZoom != null) {
      final fingers = _fingers.values.toList();
      _initialDistance = (fingers[0] - fingers[1]).distance;
      _initialFont = widget.fontSize;
      _stopDrag();
    }
  }

  void _move(PointerMoveEvent event) {
    if (!_fingers.containsKey(event.pointer)) return;
    _fingers[event.pointer] = event.position;
    final original = _initialDistance;
    if (original == null || original < 1 || _fingers.length != 2) return;
    final fingers = _fingers.values.toList();
    widget.onZoom?.call(
      (_initialFont * (fingers[0] - fingers[1]).distance / original)
          .clamp(8, 28)
          .toDouble(),
    );
  }

  void _up(PointerEvent event) {
    _fingers.remove(event.pointer);
    if (_initialDistance != null && _fingers.length < 2) {
      _initialDistance = null;
      widget.onZoomEnd?.call();
    }
  }

  void _resetTouches() {
    final zooming = _initialDistance != null;
    _fingers.clear();
    _initialDistance = null;
    _stopDrag();
    if (zooming) widget.onZoomEnd?.call();
  }

  Terminal get _terminal => widget.terminal;
  bool get selecting => _start != null;

  @override
  void initState() {
    super.initState();
    _terminal.addListener(_scheduleRefresh);
    _scroll.addListener(_repaintMarkers);
  }

  @override
  void didUpdateWidget(ScrollTerminal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.terminal == _terminal) return;
    oldWidget.terminal.removeListener(_scheduleRefresh);
    _terminal.addListener(_scheduleRefresh);
    _scheduleRefresh();
  }

  @override
  void dispose() {
    _terminal.removeListener(_scheduleRefresh);
    _autoScroll?.cancel();
    _start?.dispose();
    _end?.dispose();
    _scroll.dispose();
    _highlight.dispose();
    _repaint.dispose();
    super.dispose();
  }

  void _scheduleRefresh() {
    if (_frameQueued) return;
    _frameQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _frameQueued = false;
      if (!mounted) return;
      if (selecting && !_valid()) {
        clearSelection();
        widget.onNotice(
          'Выбранный текст вытеснен или буфер терминала сменился.',
        );
      }
      if (followingLive) toLive();
      _repaintMarkers();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _repaintMarkers() => _repaint.value++;

  bool _valid() =>
      _buffer == _terminal.buffer &&
      _start?.attached == true &&
      (_end == null || _end!.attached);

  void clearSelection() {
    _start?.dispose();
    _end?.dispose();
    _start = null;
    _end = null;
    _buffer = null;
    _highlight.clearSelection();
    _stopDrag();
    _repaintMarkers();
    widget.onSelection(false);
  }

  void toLive() {
    _follow = true;
    if (_scroll.hasClients && _scroll.position.hasContentDimensions &&
        _scroll.position.pixels != _scroll.position.maxScrollExtent) {
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    }
  }

  /// The gesture opening a snapshot must actually move into older output.
  void enterHistory() {
    toLive();
    if (!_scroll.hasClients || !_scroll.position.hasContentDimensions) return;
    final position = _scroll.position;
    _follow = false;
    _scroll.jumpTo((position.maxScrollExtent - position.viewportDimension * .5)
        .clamp(position.minScrollExtent, position.maxScrollExtent));
  }

  void toStart() {
    _follow = false;
    if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.minScrollExtent);
  }

  void showPrepended(int lines) {
    _follow = false;
    final render = _view.currentState?.renderTerminal;
    if (render != null && _scroll.hasClients) {
      _scroll.jumpTo((lines * render.lineHeight).clamp(0.0, _scroll.position.maxScrollExtent));
    }
  }

  void _scrollBy(double delta) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final next = (position.pixels + delta).clamp(
      position.minScrollExtent, position.maxScrollExtent,
    );
    _follow = (position.maxScrollExtent - next).abs() < 2;
    _scroll.jumpTo(next);
    if (delta < 0 && next <= position.minScrollExtent && !selecting) {
      _follow = false;
      widget.onOlder?.call();
    } else if (delta > 0 && next >= position.maxScrollExtent && !selecting) {
      widget.onNewer?.call();
    }
  }

  CellOffset? _position(Offset global) {
    final render = _view.currentState?.renderTerminal;
    if (render == null || !render.attached || !render.hasSize) return null;
    final local = render.globalToLocal(global);
    final row = render
        .getCellOffset(
          Offset(
            local.dx,
            local.dy.clamp(
              0,
              (render.size.height - 1).clamp(0, double.infinity),
            ),
          ),
        )
        .y;
    final buffer = _terminal.buffer;
    if (row < 0 || row >= buffer.height) return null;
    final origin = render.getOffset(CellOffset(0, row));
    final line = buffer.lines[row];
    var column = ((local.dx - origin.dx) / render.cellSize.width).floor().clamp(
      0,
      line.length,
    );
    if (column > 0 &&
        column < line.length &&
        line.getWidth(column) == 0 &&
        line.getWidth(column - 1) == 2) {
      column--;
    }
    return CellOffset(column.clamp(0, line.length), row);
  }

  void _setMarker(CellOffset cell, {required bool start}) {
    final anchor = _terminal.buffer.createAnchorFromOffset(cell);
    if (start) {
      _start?.dispose();
      _start = anchor;
    } else {
      _end?.dispose();
      _end = anchor;
    }
    final range = _range();
    if (range != null) {
      _highlight.setSelection(
        _terminal.buffer.createAnchorFromOffset(range.begin),
        _terminal.buffer.createAnchorFromOffset(range.end),
        mode: SelectionMode.line,
      );
    }
    widget.onSelection(true);
    _repaintMarkers();
  }

  void _mark(LongPressStartDetails details) {
    if (selecting && !_valid()) clearSelection();
    if (_start != null && _end != null) clearSelection();
    final start = _start == null;
    final position = _position(details.globalPosition);
    if (position == null) return;
    _follow = false;
    _buffer = _terminal.buffer;
    _setMarker(position, start: start);
  }

  void selectToEnd() {
    if (!_valid()) return;
    final buffer = _terminal.buffer;
    for (var row = buffer.height - 1; row >= _start!.y; row--) {
      final line = buffer.lines[row];
      for (var column = line.length - 1; column >= 0; column--) {
        if (line.getCodePoint(column) == 0) continue;
        var last = column;
        if (last > 0 &&
            line.getWidth(last) == 0 &&
            line.getWidth(last - 1) == 2) {
          last--;
        }
        final end = CellOffset(last, row);
        if (!end.isBefore(_start!.offset)) _setMarker(end, start: false);
        return;
      }
    }
  }

  BufferRangeLine? _range() {
    if (!_valid()) return null;
    final start = _start!.offset;
    final end = _end?.offset;
    if (end == null) return BufferRangeLine(start, start);
    final lower = start.isBefore(end) ? start : end;
    final upper = start.isBefore(end) ? end : start;
    final line = _terminal.buffer.lines[upper.y];
    final width = upper.x < line.length
        ? line.getWidth(upper.x).clamp(1, 2)
        : 0;
    return BufferRangeLine(
      lower,
      CellOffset((upper.x + width).clamp(0, line.length), upper.y),
    );
  }

  String? selectedText() {
    final range = _end == null ? null : _range();
    return range == null ? null : _terminal.buffer.getText(range);
  }

  Offset? _markerPosition(CellAnchor? anchor) {
    if (anchor?.attached != true) return null;
    final render = _view.currentState?.renderTerminal;
    if (render == null || !render.attached || !render.hasSize) return null;
    final offset =
        render.getOffset(anchor!.offset) + Offset(0, render.lineHeight * .8);
    if (offset.dy < 0 || offset.dy > render.size.height) return null;
    return offset;
  }

  void _panStart(DragStartDetails details) {
    _wheelRemainder = 0;
    ScrollDiag.event('SCROLL_ALT_BUFFER', _terminal.isUsingAltBuffer ? 1 : 0);
    ScrollDiag.event('SCROLL_MOUSE_REPORT', _terminal.mouseMode.reportScroll ? 1 : 0);
    ScrollDiag.event('SCROLL_POINTERS', _fingers.length);
    if (_scroll.hasClients && _scroll.position.hasContentDimensions) {
      ScrollDiag.event('SCROLL_MAX_EXTENT', _scroll.position.maxScrollExtent.round());
    }
    if (!_valid()) return;
    final render = _view.currentState?.renderTerminal;
    if (render == null) return;
    final local = render.globalToLocal(details.globalPosition);
    final start = _markerPosition(_start);
    final end = _markerPosition(_end);
    final startDistance = start == null
        ? double.infinity
        : (start - local).distance;
    final endDistance = end == null ? double.infinity : (end - local).distance;
    if (startDistance > 22 && endDistance > 22) return;
    _dragStart = startDistance <= endDistance;
    _dragPosition = details.globalPosition;
    _autoScroll = Timer.periodic(const Duration(milliseconds: 45), (_) {
      if (_dragStart == null || !_valid()) return;
      final render = _view.currentState?.renderTerminal;
      if (render == null) return;
      final position = render.globalToLocal(_dragPosition!);
      if (position.dy < render.lineHeight) {
        _scrollBy(-render.lineHeight);
      } else if (position.dy > render.size.height - render.lineHeight) {
        _scrollBy(render.lineHeight);
      }
      _moveMarker();
    });
  }

  void _moveMarker() {
    if (_dragStart == null || !_valid()) return;
    final position = _position(_dragPosition!);
    if (position != null) _setMarker(position, start: _dragStart!);
  }

  void _stopDrag() {
    _wheelRemainder = 0;
    _autoScroll?.cancel();
    _autoScroll = null;
    _dragStart = null;
    _dragPosition = null;
  }

  @override
  Widget build(BuildContext context) {
    _scheduleRefresh();
    final base = TerminalThemes.defaultTheme;
    final theme = TerminalTheme(
      cursor: widget.color,
      selection: const Color(0x665bafaa),
      foreground: widget.color,
      background: Colors.transparent,
      black: base.black,
      red: base.red,
      green: widget.color,
      yellow: scrollYellow,
      blue: base.blue,
      magenta: base.magenta,
      cyan: base.cyan,
      white: widget.color,
      // Preserve source ANSI roles; muted terminal activity is amber.
      brightBlack: scrollYellow,
      brightRed: base.brightRed,
      brightGreen: widget.color,
      brightYellow: scrollYellow,
      brightBlue: base.brightBlue,
      brightMagenta: base.brightMagenta,
      brightCyan: base.brightCyan,
      brightWhite: widget.color,
      searchHitBackground: base.searchHitBackground,
      searchHitBackgroundCurrent: base.searchHitBackgroundCurrent,
      searchHitForeground: base.searchHitForeground,
    );
    return Listener(
      onPointerDown: _down,
      onPointerMove: _move,
      onPointerUp: _up,
      onPointerCancel: _up,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPressStart: (details) {
          if (_initialDistance == null) _mark(details);
        },
        onPanStart: _panStart,
        onPanUpdate: (details) {
          if (_initialDistance != null) return;
          if (_dragStart == null) {
            _scrollGesture(details);
          } else {
            _dragPosition = details.globalPosition;
            _moveMarker();
          }
        },
        onPanEnd: (_) => _resetTouches(),
        onPanCancel: _resetTouches,
        child: ClipRect(
          child: CustomPaint(
            foregroundPainter: _MarkerPainter(
              _repaint,
              () => _markerPosition(_start),
              () => _markerPosition(_end),
            ),
            child: IgnorePointer(
              child: TerminalView(
                _terminal,
                key: _view,
                controller: _highlight,
                scrollController: _scroll,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                backgroundOpacity: 0,
                autoResize: widget.resize,
                readOnly: true,
                hardwareKeyboardOnly: true,
                simulateScroll: false,
                scrollOnInput: false,
                theme: theme,
                textStyle: TerminalStyle(fontSize: widget.fontSize),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MarkerPainter extends CustomPainter {
  _MarkerPainter(Listenable listen, this.start, this.end)
    : super(repaint: listen);

  final Offset? Function() start;
  final Offset? Function() end;

  @override
  void paint(Canvas canvas, Size size) {
    void corner(Offset? position, Color color, double direction) {
      if (position == null) return;
      final point = Offset(
        position.dx.clamp(2, (size.width - 2).clamp(2, double.infinity)),
        position.dy,
      );
      final paint = Paint()
        ..color = color
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round;
      final horizontal = point.dx + 8 * direction;
      canvas.drawLine(
        point,
        Offset(horizontal.clamp(1, size.width), point.dy),
        paint,
      );
      canvas.drawLine(point, point.translate(0, -9), paint);
    }

    corner(start(), scrollGreen, 1);
    corner(end(), scrollPink, -1);
  }

  @override
  bool shouldRepaint(_MarkerPainter oldDelegate) => true;
}

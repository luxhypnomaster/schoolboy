import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:xterm/xterm.dart';

import 'history_page.dart';

/// App-private, append-only recording. The raw PTY bytes are authoritative;
/// the readable index records changed rendered frames, including alt screens.
class ScrollSessionArchive {
  ScrollSessionArchive(this.directory, {required this.onError}) {
    unawaited(directory.then<void>((_) {}, onError: (Object error, StackTrace stack) {
      _failed = true;
      onError();
    }));
    _decoded.stream.transform(const Utf8Decoder(allowMalformed: true))
        .listen(_terminal.write);
  }

  final Future<Directory> directory;
  final void Function() onError;
  final _decoded = StreamController<List<int>>(sync: true);
  final _terminal = Terminal(maxLines: historyPageSize);
  final _pendingBytes = BytesBuilder();
  Timer? _timer;
  Future<void> _writes = Future<void>.value();
  String _previous = '';
  int _statusRows = 0;
  bool _statusTop = false;
  bool _closed = false;
  bool _failed = false;

  static Future<Directory> location(String target, String tmux) async {
    final root = await getApplicationSupportDirectory();
    // Encode the whole identity, not a process-local session number.
    final key = base64Url.encode(utf8.encode(jsonEncode([target, tmux])));
    final parts = RegExp('.{1,100}').allMatches(key).map((m) => m.group(0)!);
    return Directory('${root.path}/scroll-history/${parts.join('/')}');
  }

  void resize(int width, int height) {
    if (width > 0 && height > 0) _terminal.resize(width, height);
  }

  // Only omit rows identified by tmux, never match text that may be agent output.
  void configureTmuxStatus(String status, String position) {
    final rows = status == 'on' ? 1 : int.tryParse(status) ?? 0;
    if (rows < 0 || rows > 5 || (position != 'top' && position != 'bottom')) return;
    if (rows == _statusRows && (position == 'top') == _statusTop) return;
    flush();
    _statusRows = rows;
    _statusTop = position == 'top';
    _previous = _frame();
  }

  String _frame() {
    final buffer = _terminal.buffer;
    if (!_terminal.isUsingAltBuffer || _statusRows == 0 ||
        _statusRows >= buffer.viewHeight) {
      return buffer.getText().trimRight();
    }
    return buffer.getText(BufferRangeLine(
      CellOffset(0, _statusTop ? buffer.scrollBack + _statusRows : 0),
      CellOffset(buffer.viewWidth - 1, buffer.height - 1 - (_statusTop ? 0 : _statusRows)),
    )).trimRight();
  }

  void add(List<int> bytes) {
    if (_closed || bytes.isEmpty) return;
    _pendingBytes.add(bytes);
    _decoded.add(bytes);
    _timer ??= Timer(const Duration(milliseconds: 200), flush);
  }

  // Raw bytes retain even transient frames. The text index is intentionally
  // a sampled, readable view: fullscreen apps may redraw or hide prior text.
  void flush() {
    _timer?.cancel();
    _timer = null;
    final bytes = _pendingBytes.takeBytes();
    if (bytes.isEmpty) return;
    final frame = _frame();
    var added = '';
    if (frame.isNotEmpty && frame != _previous) {
      // Append only new logical lines when consecutive frames overlap.
      final before = _previous.split('\n');
      final after = frame.split('\n');
      var common = before.length < after.length ? before.length : after.length;
      while (common > 0) {
        var match = true;
        for (var i = 0; i < common; i++) {
          if (before[before.length - common + i] != after[i]) {
            match = false;
            break;
          }
        }
        if (match) break;
        common--;
      }
      var prefix = 0;
      while (prefix < before.length && prefix < after.length &&
          before[prefix] == after[prefix]) {
        prefix++;
      }
      added = after.skip(prefix > common ? prefix : common).join('\n');
      _previous = frame;
    }
    _writes = _writes.then((_) async {
      final dir = await directory;
      await dir.create(recursive: true);
      await File('${dir.path}/output.pty')
          .writeAsBytes(bytes, mode: FileMode.append, flush: true);
      if (added.isNotEmpty) {
        await File('${dir.path}/history.txt')
            .writeAsString('$added\n', mode: FileMode.append, flush: true);
      }
    }).catchError((Object error) {
      if (!_failed) {
        _failed = true;
        onError();
      }
    });
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _decoded.close();
    flush();
    await _writes;
  }

  /// Read at most one page of lines; never load the whole archive into RAM.
  static Future<({int start, int end, String text})> page(
    Directory directory, {int? end, int size = historyPageSize}
  ) async {
    final file = File('${directory.path}/history.txt');
    if (!await file.exists()) return (start: 0, end: 0, text: '');
    final length = await file.length();
    final lines = Queue<String>();
    var count = 0;
    await for (final line in file.openRead(0, length)
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())) {
      if (end != null && count >= end) break;
      lines.addLast(line);
      count++;
      if (lines.length > size) lines.removeFirst();
    }
    return (start: count - lines.length, end: count, text: lines.join('\n'));
  }
}

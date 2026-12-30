import 'package:xterm/xterm.dart';

import 'ansi_palette.dart';
import 'history.dart';
import 'history_page.dart';

/// The tmux view is separate from the interactive PTY; snapshots replace
/// rather than append, so overlapping captures cannot duplicate output.
class ScrollLiveHistory {
  Terminal? terminal;
  String? _lastCapture;
  bool _busy = false;
  int _generation = 0;

  int get lineCount => historyLineCount(_lastCapture ?? '');

  void reset() {
    _generation++;
    terminal = null;
    _lastCapture = null;
  }

  Future<bool> refresh(
    Terminal live,
    Future<String> Function() capture,
    bool Function() canApply,
  ) async {
    if (_busy || !canApply()) return false;
    final generation = _generation;
    _busy = true;
    try {
      final text = await capture();
      if (generation != _generation || !canApply() ||
          text.isEmpty || text == _lastCapture) {
        return false;
      }
      final snapshot = Terminal(maxLines: 32768);
      snapshot.resize(live.viewWidth, live.viewHeight);
      snapshot.write(ScrollAnsiPalette().push(scrollHistoryAnsi(text)));
      // Resizing the read-only projection must keep the actual PTY sized.
      snapshot.onResize = (width, height, pixelWidth, pixelHeight) {
        if (live.viewWidth != width || live.viewHeight != height) {
          live.resize(width, height, pixelWidth, pixelHeight);
        }
      };
      terminal = snapshot;
      _lastCapture = text;
      return true;
    } catch (_) {
      // A failed read must not erase the last available output.
      return false;
    } finally {
      _busy = false;
    }
  }
}

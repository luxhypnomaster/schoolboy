/// tmux capture-pane -e returns SGR colors as well as text. Accept only SGR
/// control sequences, not cursor motion, clipboard OSC, or other controls.
String scrollHistoryAnsi(String captured) {
  final safe = StringBuffer();
  final pattern = RegExp(r'\x1b\[[0-9;:]*m|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b\[[0-?]*[ -/]*[@-~]|[\x00-\x09\x0b-\x1f\x7f-\x9f]');
  var start = 0;
  for (final m in pattern.allMatches(captured)) {
    safe.write(captured.substring(start, m.start));
    final value = m.group(0)!;
    if (value.startsWith('\x1b[') && value.endsWith('m')) {
      safe.write(value);
    } else if (value == '\t') {
      safe.write(value);
    }
    start = m.end;
  }
  safe.write(captured.substring(start));
  return safe.toString().replaceAll('\n', '\r\n');
}

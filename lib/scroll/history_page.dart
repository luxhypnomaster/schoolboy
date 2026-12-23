/// Page coordinates are relative to the immutable snapshot's end.
const historyPageSize = 2000;
String historyPageCommand(String buffer, int start, int? end) {
  if (!RegExp(r'^scroll_[0-9]+$').hasMatch(buffer) ||
      start >= 0 || (end != null && (end >= 0 || end < start))) {
    throw ArgumentError('invalid history page');
  }
  final skip = end == null ? 0 : -end - 1;
  // tail and head stream the snapshot with bounded page output.
  return "tmux list-buffers -F '#{buffer_name}' | grep -Fxq $buffer && "
      "tmux show-buffer -b $buffer | tail -n ${-start}"
      "${skip == 0 ? '' : ' | head -n -$skip'}";
}

int historyLineCount(String text) =>
    text.isEmpty ? 0 : '\n'.allMatches(text).length +
        (text.endsWith('\n') ? 0 : 1);


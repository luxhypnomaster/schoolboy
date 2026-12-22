/// Page coordinates are relative to the immutable snapshot's end.
const historyPageSize = 2000;
String historyPageCommand(String buffer, int start, int? end) {
  if (!RegExp(r'^scroll_[0-9]+$').hasMatch(buffer) ||
      start >= 0 || (end != null && (end >= 0 || end < start))) {
    throw ArgumentError('invalid history page');
  }
  final skip = end == null ? 0 : -end - 1;
  // awk counts every line, including blank lines. No overlapping pages.
  return "tmux show-buffer -b $buffer | awk -v first=${-start} -v skip=$skip "
      "'{a[NR]=\$0} END {for(i=NR-first+1;i<=NR-skip;i++) if(i>0) print a[i]}'";
}

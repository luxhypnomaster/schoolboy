/// Preserve the program's ANSI formatting, remapping its muted foreground
/// palette to amber and its neutral light foreground to the Scroll text color.
/// This is a presentation mapping, not a classifier of an agent's thoughts.
class ScrollAnsiPalette {
  String _pending = '';
  static final _partial = RegExp(r'\x1b(?:\[[0-9;:]*)?$');
  static final _sgr = RegExp(r'\x1b\[([0-9;]*)m');

  String push(String chunk) {
    var text = _pending + chunk;
    _pending = '';
    final partial = _partial.firstMatch(text);
    if (partial != null && text.length - partial.start <= 128) {
      _pending = text.substring(partial.start);
      text = text.substring(0, partial.start);
    }
    return text.replaceAllMapped(_sgr, _mapSgr);
  }

  static String _mapSgr(Match match) {
    final parts = match.group(1)!.split(';');
    final result = <String>[];
    for (var i = 0; i < parts.length; i++) {
      final code = parts[i];
      // Treat the extended color as one unit; don't rewrite components,
      // background colors, or unrelated style codes.
      if ((code == '38' || code == '48' || code == '58') && i + 1 < parts.length) {
        final count = parts[i + 1] == '5' ? 3 : parts[i + 1] == '2' ? 5 : 0;
        if (count > 0 && i + count <= parts.length) {
          final color = parts.sublist(i, i + count);
          String? mapped;
          if (code == '38' && count == 3) {
            final index = int.tryParse(color[2]) ?? -1;
            if (index == 8 || (index >= 238 && index <= 249)) mapped = '33';
            if (index == 7 || index == 15 || (index >= 250 && index <= 255)) mapped = '37';
          } else if (code == '38' && count == 5) {
            final rgb = color.skip(2).map(int.tryParse).toList();
            if (rgb.every((v) => v != null && v >= 0 && v <= 255)) {
              final values = rgb.cast<int>()..sort();
              final level = (values[0] + values[1] + values[2]) / 3;
              if (values[2] - values[0] <= 18 && level >= 70) {
                mapped = level < 185 ? '33' : '37';
              }
            }
          }
          result.addAll(mapped == null ? color : [mapped]);
          i += count - 1;
          continue;
        }
      }
      result.add(code);
    }
    return '\x1b[${result.join(';')}m';
  }
}

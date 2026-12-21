import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

class ScrollPreferences {
  String? target;
  String? overlaySessionId;
  String tmux = '';
  bool disconnected = false;
  bool floating = true;
  bool pink = false;
  double height = .5;
  double opacity = .92;
  double edgeY = .65;
  double fontSize = 10;
  int clipBytes = 192 * 1024;

  static Future<File> _file() async {
    final directory = await getApplicationSupportDirectory();
    return File('${directory.path}/scroll.json');
  }

  static Future<ScrollPreferences> load() async {
    final result = ScrollPreferences();
    final file = await _file();
    if (!await file.exists()) return result;
    final value = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    return result
      ..target = value['target'] as String?
      ..overlaySessionId = value['overlaySessionId'] as String?
      ..tmux = value['tmux'] as String? ?? ''
      ..disconnected = value['disconnected'] == true
      ..floating = value['floating'] != false
      ..pink = value['pink'] == true
      ..height = (value['height'] as num? ?? .5).toDouble().clamp(.08, .88)
      ..opacity = (value['opacity'] as num? ?? .92).toDouble().clamp(.08, 1.0)
      ..fontSize = (value['fontSize'] as num? ?? 10).toDouble().clamp(8, 28)
      ..edgeY = (value['edgeY'] as num? ?? (1 - (1 - (value['edgeYLower'] as num? ?? .8)) * 1.75)).toDouble().clamp(.35, .98)
      ..clipBytes = (value['clipBytes'] as int? ?? 192 * 1024).clamp(
        16384,
        384 * 1024,
      );
  }

  Future<void> _pending = Future<void>.value();

  Future<void> save() {
    final snapshot = jsonEncode({
      'target': target,
      'overlaySessionId': overlaySessionId,
      'tmux': tmux,
      'disconnected': disconnected,
      'floating': floating,
      'pink': pink,
      'height': height,
      'opacity': opacity,
      'edgeY': edgeY,
      'fontSize': fontSize,
      'clipBytes': clipBytes,
    });
    final previous = _pending;
    return _pending = () async {
      try {
        await previous;
      } on FileSystemException {
        // Retry with the latest settings.
      }
      final file = await _file();
      await file.parent.create(recursive: true);
      final pending = File('${file.path}.pending');
      await pending.writeAsString(snapshot, flush: true);
      await pending.rename(file.path);
    }();
  }
}

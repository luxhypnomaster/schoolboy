import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

class ScrollPreferences {
  String? target;
  String? profileId;
  String? overlaySessionId;
  String? logicalSessionId;
  String tmux = '';
  bool disconnected = false;
  bool floating = true;
  bool pink = false;
  double height = .5;
  double opacity = .92;
  static const defaultEdgeY = .65;
  double edgeY = defaultEdgeY;

  static double edgeYFromJson(Map<String, dynamic> value) =>
      value['edgeGeometryVersion'] == 2
          ? (value['edgeY'] as num? ?? defaultEdgeY).toDouble().clamp(.35, .98)
          : defaultEdgeY;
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
      ..profileId = value['profileId'] as String?
      ..overlaySessionId = value['overlaySessionId'] as String?
      ..logicalSessionId = value['logicalSessionId'] as String?
      ..tmux = value['tmux'] as String? ?? ''
      ..disconnected = value['disconnected'] == true
      ..floating = value['floating'] != false
      ..pink = value['pink'] == true
      ..height = (value['height'] as num? ?? .5).toDouble().clamp(.08, .88)
      ..opacity = (value['opacity'] as num? ?? .92).toDouble().clamp(.08, 1.0)
      ..fontSize = (value['fontSize'] as num? ?? 10).toDouble().clamp(8, 28)
      // Migrate pre-0.1.13 installations once to the agreed position.
      ..edgeY = edgeYFromJson(value)
      ..clipBytes = (value['clipBytes'] as int? ?? 192 * 1024).clamp(
        16384,
        384 * 1024,
      );
  }

  Future<void> _pending = Future<void>.value();

  Future<void> save() {
    final snapshot = jsonEncode({
      'target': target,
      'profileId': profileId,
      'overlaySessionId': overlaySessionId,
      'logicalSessionId': logicalSessionId,
      'tmux': tmux,
      'disconnected': disconnected,
      'floating': floating,
      'pink': pink,
      'height': height,
      'opacity': opacity,
      'edgeY': edgeY,
      'edgeGeometryVersion': 2,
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

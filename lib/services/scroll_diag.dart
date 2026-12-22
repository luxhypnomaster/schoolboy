import 'dart:async';
import 'dart:convert';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'dart:io';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class ScrollDiag {
  static const enabled = bool.fromEnvironment('SCROLL_DIAG', defaultValue: true);
  static const _channel = MethodChannel('schoolboy/diag');
  static void event(String name, [int? size]) {
    if (!enabled || !Platform.isAndroid) return;
    unawaited(_send(name, size, true));
  }
  static void received(String name, int? size) {
    if (enabled && Platform.isAndroid) unawaited(_send(name, size, false));
  }
  static Future<void> _send(String name, int? size, bool relay) async {
    try {
      await _channel.invokeMethod<void>('record', {'event': name, 'size': size});
    } catch (_) {
      if (relay) {
        try {
          FlutterForegroundTask.sendDataToTask(jsonEncode({'type': 'scroll_diag', 'event': name, 'size': size}));
        } catch (_) {}
      }
      debugPrint('SKL-DIAG $name bytes=${size ?? -1}');
    }
  }
  static void install() {
    if (!enabled || !Platform.isAndroid) return;
    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      event('FLUTTER_ERROR');
      previous?.call(details);
    };
    final old = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (error, stack) {
      event('DART_UNHANDLED_ERROR');
      return old?.call(error, stack) ?? false;
    };
  }
}

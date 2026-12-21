import 'dart:io';
import 'dart:ui' as ui;
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';

class ScrollAndroid {
  static const _channel = MethodChannel('schoolboy/scroll');

  static Future<bool> canFloat() => FlutterOverlayWindow.isPermissionGranted();

  static Future<bool> requestFloat() async =>
      await FlutterOverlayWindow.requestPermission() ?? false;

  static Future<void> window({
    required double width,
    required double height,
    required double edgeY,
    required bool edgeAnchor,
    bool serviceMenu = false,
  }) async {
    final display = ui.PlatformDispatcher.instance.views.first.display;
    final sw = display.size.width / display.devicePixelRatio;
    final sh = display.size.height / display.devicePixelRatio;
    if (!sw.isFinite || !sh.isFinite || sw < 24 || sh < 72) {
      throw PlatformException(code: 'invalid_display_size', message: '$sw x $sh');
    }
    final w = edgeAnchor ? 24 : (sw * width).round().clamp(1, sw.floor());
    final int h = edgeAnchor ? 72 : serviceMenu ? sh.floor() : (sh * height).round().clamp(math.min(104, sh.floor()), sh.floor()).toInt();
    final maxY = sh - h;
    final y = edgeAnchor ? (sh * edgeY.clamp(.75, .98) - h / 2).clamp(math.min(sh * .75, maxY), maxY).round() : 0;
    if (await FlutterOverlayWindow.isActive()) {
      final updated = await FlutterOverlayWindow.updateOverlay(
        x: 0, y: y, width: w, height: h, enableDrag: false,
      );
      if (updated != true) throw PlatformException(code: 'overlay_resize_failed');
    } else {
      await FlutterOverlayWindow.showOverlay(
        width: w, height: h, alignment: OverlayAlignment.topRight,
        startPosition: OverlayPosition(0, y.toDouble()),
        overlayTitle: 'Свиток', enableDrag: false,
      );
    }
  }

  static Future<void> background() async {
    await _channel.invokeMethod<bool>('background');
  }

  static Future<void> hide() async {
    if (await FlutterOverlayWindow.isActive() && await FlutterOverlayWindow.closeOverlay() != true) {
      throw PlatformException(code: 'overlay_close_failed');
    }
  }

  static Future<void> focus(bool focused) async {
    final updated = await FlutterOverlayWindow.updateFlag(
      focused ? OverlayFlag.focusPointer : OverlayFlag.defaultFlag,
    );
    if (updated != true) throw PlatformException(code: 'overlay_focus_failed');
  }

  static Future<File?> importFile() async {
    final path = await _channel.invokeMethod<String>('import');
    return path == null ? null : File(path);
  }

  static Future<void> exportFile(File file, {required bool share}) => _channel
      .invokeMethod<void>('export', {'path': file.path, 'share': share});

  static void listen(Future<dynamic> Function(MethodCall) callback) =>
      _channel.setMethodCallHandler(callback);

  static Future<String?> takeSharedFile() =>
      _channel.invokeMethod<String>('takeSharedFile');
}

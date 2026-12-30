import 'package:iroh_ssh_app/services/scroll_diag.dart';
import 'dart:io';
import 'dart:ui' as ui;
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';

import 'edge_handle.dart';
import 'clipboard.dart';

class ScrollAndroid {
  static const _channel = MethodChannel('schoolboy/scroll');
  static const _activityChannel = MethodChannel('schoolboy/overlay_activity');

  static Future<void> resetInactiveOverlay() => _channel.invokeMethod<void>('resetInactiveOverlay');

  static Future<void> showExitNotification() => _channel.invokeMethod<void>('showExitNotification');

  static Future<void> cancelExitNotification() => _channel.invokeMethod<void>('cancelExitNotification');

  static Future<void> exitApplication() => _channel.invokeMethod<void>('exitApplication');

  static Future<void> waitUntilClosed() async {
    for (var i = 0; i < 40; i++) {
      if (!await FlutterOverlayWindow.isActive()) return;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    throw PlatformException(code: 'overlay_close_timeout');
  }

  static Future<void> finishActivity() =>
      _activityChannel.invokeMethod<void>('finishActivity');

  static Future<void> prepareActivity() async {
    if (await _activityChannel.invokeMethod<bool>('prepareActivity') != true) {
      throw PlatformException(code: 'activity_unavailable');
    }
  }

  static Future<bool> claimLaunch() async => await _channel.invokeMethod<bool>('claimLaunch') == true;

  static Future<void> releaseLaunch() async { await _channel.invokeMethod<bool>('releaseLaunch'); }

  static Future<bool> canFloat() => FlutterOverlayWindow.isPermissionGranted();

  static Future<bool> requestFloat() async =>
      await FlutterOverlayWindow.requestPermission() ?? false;

  static Future<void> window({
    required double width,
    required double height,
    required double edgeY,
    required bool edgeAnchor,
    bool serviceMenu = false,
    bool allowCreate = false,
  }) async {
    ScrollDiag.event('WINDOW_REQUEST');
    final display = ui.PlatformDispatcher.instance.views.first.display;
    final sw = display.size.width / display.devicePixelRatio;
    final sh = display.size.height / display.devicePixelRatio;
    if (!sw.isFinite || !sh.isFinite || sw < 24 || sh < 72) {
      throw PlatformException(code: 'invalid_display_size', message: '$sw x $sh');
    }
    final w = edgeAnchor ? scrollHandleWidth : (sw * width).round().clamp(1, sw.floor());
    final int h = edgeAnchor ? scrollHandleHeight : serviceMenu ? sh.floor() : (sh * height).round().clamp(math.min(104, sh.floor()), sh.floor()).toInt();
    // The pinned overlay plugin clamps y=0 to the status bar's lower edge.
    final y = edgeAnchor ? scrollHandleTop(sh, edgeY) : 0;
    ScrollDiag.event('WINDOW_WIDTH', w);
    ScrollDiag.event('WINDOW_HEIGHT', h);
    if (await FlutterOverlayWindow.isActive()) {
      final updated = await FlutterOverlayWindow.updateOverlay(
        x: 0, y: y, width: w, height: h, enableDrag: false,
      );
      if (updated != true) throw PlatformException(code: 'overlay_resize_failed');
      if (Platform.isAndroid) {
        final geometry = await ScrollClipboard.channel.invokeListMethod<int>('anchorExpandedOverlay', {'expanded': !edgeAnchor});
        if (geometry != null && geometry.length == 4) {
          ScrollDiag.event('WINDOW_INSET_TOP_PX', geometry[0]);
          ScrollDiag.event('WINDOW_PARAM_Y_PX', geometry[1]);
          ScrollDiag.event('WINDOW_GRAVITY', geometry[2]);
          ScrollDiag.event('WINDOW_FIT_INSETS', geometry[3]);
        }
      }
    } else if (allowCreate) {
      await FlutterOverlayWindow.showOverlay(
        width: w, height: h, alignment: OverlayAlignment.topRight,
        startPosition: OverlayPosition(0, y.toDouble()),
        overlayTitle: 'Свиток', enableDrag: false,
      );
    }
  }

  static Future<void> foreground() async {
    if (await _channel.invokeMethod<bool>('foreground') != true) {
      throw PlatformException(code: 'activity_unavailable');
    }
  }

  static Future<void> visible(bool visible) async {
    ScrollDiag.event(visible ? 'WINDOW_SHOW' : 'WINDOW_HIDE');
    if (await FlutterOverlayWindow.setOverlayVisible(visible: visible) != true) {
      throw PlatformException(code: 'overlay_visibility_failed');
    }
  }

  static Future<void> background() async {
    await _channel.invokeMethod<bool>('background');
  }

  static Future<void> backgroundForLaunch() async {
    if (await _channel.invokeMethod<bool>('background') != true) {
      throw PlatformException(code: 'activity_background_failed');
    }
  }

  static Future<void> hide() async {
    ScrollDiag.event('WINDOW_CLOSE');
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

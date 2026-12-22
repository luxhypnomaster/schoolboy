import 'package:iroh_ssh_app/services/scroll_diag.dart';
import 'dart:io';
import 'dart:async';
import 'dart:ui' as ui;
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';

import 'edge_handle.dart';

class ScrollAndroid {
  static const _channel = MethodChannel('schoolboy/scroll');
  static const _focusChannel = MethodChannel('schoolboy/overlay_focus');
  static Completer<void>? _focusPending;
  static void listenFocus(void Function() outside) {
    _focusChannel.setMethodCallHandler((call) async {
      if (call.method == 'focusChanged') {
        final gained = call.arguments == true;
        ScrollDiag.event(gained ? 'FOCUS_GAINED' : 'FOCUS_LOST');
        if (gained && _focusPending?.isCompleted == false) _focusPending!.complete();
      } else if (call.method == 'outside') {
        outside();
      }
    });
  }

  static Future<void> acquireFocus() async {
    final existing = _focusPending;
    if (existing != null) return existing.future;
    final pending = Completer<void>();
    _focusPending = pending;
    // Attach an error handler before any platform await.
    unawaited(pending.future.catchError((Object _) {}));
    ScrollDiag.event('FOCUS_REQUEST');
    try {
      if (await _focusChannel.invokeMethod<bool>('hasFocus') != true) {
        if (pending.isCompleted) return await pending.future;
        await focus(true);
      }
      if (await _focusChannel.invokeMethod<bool>('hasFocus') == true && !pending.isCompleted) pending.complete();
      await pending.future.timeout(const Duration(seconds: 3));
    } catch (error, stack) {
      if (!pending.isCompleted) pending.completeError(error, stack);
      ScrollDiag.event('FOCUS_REQUEST_ERROR');
      try { await focus(false); } catch (_) {}
      rethrow;
    } finally {
      if (identical(_focusPending, pending)) _focusPending = null;
    }
  }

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
    } else {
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

  static Future<void> hide() async {
    ScrollDiag.event('WINDOW_CLOSE');
    if (await FlutterOverlayWindow.isActive() && await FlutterOverlayWindow.closeOverlay() != true) {
      throw PlatformException(code: 'overlay_close_failed');
    }
  }

  static Future<void> focus(bool focused) async {
    if (!focused && _focusPending?.isCompleted == false) {
      _focusPending!.completeError(PlatformException(code: 'focus_cancelled'));
    }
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

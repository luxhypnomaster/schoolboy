import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// The floating Service has no Activity to forward Android Back to Flutter.
class OverlayMenuBack {
  static const _channel = MethodChannel('schoolboy/overlay_menu_back');

  static void listen(Future<bool> Function() onBack) {
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'back') throw MissingPluginException();
      return onBack();
    });
  }

  static void stopListening() => _channel.setMethodCallHandler(null);

  static Future<void> setEnabled(bool enabled) async {
    // An unavailable native hook must not prevent the on-screen controls
    // from opening or closing a menu.
    try {
      await _channel.invokeMethod<bool>('setEnabled', enabled);
    } on PlatformException {
      return;
    } on MissingPluginException {
      return;
    }
  }

  static Future<bool> pop(
    NavigatorState? navigator, {
    required bool menuActive,
    required bool activityHandoff,
  }) async {
    if (!menuActive || activityHandoff || navigator == null ||
        !navigator.mounted || !navigator.canPop()) {
      return false;
    }
    // maybePop honors PopScope (e.g. while sending a terminal draft).
    // No SystemNavigator.pop: never finish the app or pop the root.
    return navigator.maybePop();
  }
}

import 'dart:io';
import 'package:flutter/services.dart';

class ScrollClipboard {
  static const channel = MethodChannel('schoolboy/clipboard');

  static Future<void> awaitWindowFocus({
    Future<bool> Function()? probe,
    Duration timeout = const Duration(seconds: 3),
  }) async {
    if (probe == null && !Platform.isAndroid) return;
    final check = probe ?? () async =>
        await channel.invokeMethod<bool>('hasWindowFocus') == true;
    final watch = Stopwatch()..start();
    while (watch.elapsed < timeout) {
      if (await check().timeout(timeout - watch.elapsed)) return;
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    throw PlatformException(code: 'clipboard_focus_timeout');
  }

  static Future<String?> readText() async {
    if (!Platform.isAndroid) {
      return (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    }
    return channel.invokeMethod<String>('readText');
  }

  static Future<void> writeText(String text) async {
    if (!Platform.isAndroid) {
      await Clipboard.setData(ClipboardData(text: text));
      return;
    }
    if (await channel.invokeMethod<bool>('writeText', {'text': text}) != true) {
      throw PlatformException(code: 'clipboard_write_failed');
    }
  }
}

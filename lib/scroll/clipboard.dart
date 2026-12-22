import 'dart:io';
import 'package:flutter/services.dart';

class ScrollClipboard {
  static const channel = MethodChannel('schoolboy/clipboard');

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

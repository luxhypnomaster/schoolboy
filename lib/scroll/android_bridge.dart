import 'dart:io';

import 'package:flutter/services.dart';

class ScrollAndroid {
  static const _channel = MethodChannel('schoolboy/scroll');

  static Future<bool> canFloat() async =>
      await _channel.invokeMethod<bool>('canFloat') ?? false;

  static Future<bool> requestFloat() async =>
      await _channel.invokeMethod<bool>('requestFloat') ?? false;

  static Future<void> window({
    required double width,
    required double height,
    required double edgeY,
    required bool edgeAnchor,
  }) => _channel.invokeMethod<void>('window', {
    'width': width,
    'height': height,
    'edgeY': edgeY,
    'edgeAnchor': edgeAnchor,
  });

  static Future<void> hide() => _channel.invokeMethod<void>('hide');

  static Future<void> focus(bool focused) =>
      _channel.invokeMethod<void>('focus', focused);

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

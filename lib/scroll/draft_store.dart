import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';

/// Private per-profile draft storage. Callers must serialize ownership
/// across the Activity and overlay engines.
class ScrollDraftStore {
  Future<void> _pending = Future<void>.value();

  Future<File> _file(String profile) async {
    final directory = await getApplicationSupportDirectory();
    final key = base64Url.encode(utf8.encode(profile));
    return File('${directory.path}/scroll-drafts/$key.txt');
  }

  Future<String> load(String profile) async {
    await _pending;
    final file = await _file(profile);
    return await file.exists() ? await file.readAsString() : '';
  }

  Future<void> save(String profile, String text) {
    final previous = _pending;
    final operation = () async {
      try { await previous; } on FileSystemException { /* retry latest */ }
      final file = await _file(profile);
      await file.parent.create(recursive: true);
      final temporary = await file.parent.createTemp('draft-');
      try {
        final pending = File('${temporary.path}/text');
        await pending.writeAsString(text, flush: true);
        await pending.rename(file.path);
      } finally {
        await temporary.delete(recursive: true);
      }
    }();
    _pending = operation;
    return operation;
  }
}

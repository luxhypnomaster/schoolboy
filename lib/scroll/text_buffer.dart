import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// The report and its clipboard-sized parts are independent of the UI.
class ScrollReport {
  ScrollReport(this.text);

  final String text;

  List<String> fragments(int byteLimit) {
    // Budget conservatively for both encodings and reserve room for metadata.
    final capacity = max(8, byteLimit - 4096);
    final fragments = <String>[];
    var start = 0;
    var end = 0;
    var newline = 0;
    var bytes = 0;
    while (end < text.length) {
      final unit = text.codeUnitAt(end);
      final pair =
          unit >= 0xd800 &&
          unit <= 0xdbff &&
          end + 1 < text.length &&
          (text.codeUnitAt(end + 1) & 0xfc00) == 0xdc00;
      final size = pair ? 4 : (unit >= 0x800 ? 3 : 2);
      if (bytes + size > capacity) {
        final split = newline > start ? newline : end;
        fragments.add(text.substring(start, split));
        start = split;
        end = split;
        bytes = 0;
        continue;
      }
      bytes += size;
      end += pair ? 2 : 1;
      if (unit == 10) newline = end;
    }
    fragments.add(text.substring(start));
    return fragments;
  }

  Future<void> write(File file) async {
    await file.writeAsString(text, encoding: utf8, flush: true);
  }
}

/// Explicit draft. Only printable text, LF, and tabs can reach bracketed paste.
class ScrollDraft {
  static const byteLimit = 8 * 1024 * 1024;
  static final _unsafe = RegExp(r'[\x00-\x08\x0b-\x1f\x7f-\x9f]');

  static String prepare(String text, {required bool bracketed}) {
    final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    if (_unsafe.hasMatch(normalized)) {
      throw const FormatException('Удалите управляющие символы из поручения.');
    }
    if (!bracketed &&
        (normalized.contains('\n') || normalized.contains('\t'))) {
      throw const FormatException(
        'Терминал ещё не включил bracketed paste. Многострочный ввод удержан в черновике.',
      );
    }
    if (utf8.encode(normalized).length > byteLimit) {
      throw const FormatException('Поручение превышает 8 МиБ.');
    }
    return normalized;
  }

  static Future<String> read(File file) async {
    if (await file.length() > byteLimit) {
      throw const FormatException('Файл превышает 8 МиБ.');
    }
    return file.readAsString(encoding: utf8);
  }
}

/// Single volatile outbox slot. Cleared only after delivery, expiry or cancellation.
class ScrollDraftQueue {
  static const wait = Duration(minutes: 2);
  ({String text, String recipient, DateTime deadline})? _pending;

  bool get isPending => _pending != null;
  bool matches(String? recipient) => _pending?.recipient == recipient && isPending;
  bool expired(DateTime now) => _pending != null && !now.isBefore(_pending!.deadline);

  bool enqueue(String text, String recipient, DateTime now) {
    if (isPending || text.isEmpty || recipient.isEmpty) return false;
    _pending = (text: text, recipient: recipient, deadline: now.add(wait));
    return true;
  }

  bool canPaste({required bool bracketed}) {
    final text = _pending?.text;
    if (text == null) return false;
    return bracketed || !text.contains(RegExp(r'[\r\n\t]'));
  }

  String? textFor(String recipient, DateTime now) {
    if (!matches(recipient) || expired(now)) return null;
    return _pending!.text;
  }

  void clear() => _pending = null;
}

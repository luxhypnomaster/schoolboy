import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/scroll/text_buffer.dart';

void main() {
  test('T27 joins clipboard fragments exactly, including Cyrillic and wide code points', () {
    final text =
        'Начало\r\n'
        '${List.filled(7000, 'Кириллица 🧪 ').join()}\n'
        'Последняя строка  \n';
    const limit = 16 * 1024;
    final parts = ScrollReport(text).fragments(limit);
    expect(parts.length, greaterThan(2));
    expect(parts.first, 'Начало\r\n');
    expect(parts.join(), text);
    for (final part in parts) {
      expect(
        max(utf8.encode(part).length, part.length * 2) + 4096,
        lessThanOrEqualTo(limit),
      );
      expect(utf8.decode(utf8.encode(part)), part);
    }
  });

  test('T25 imports and exports over 2 MiB of UTF-8 byte for byte', () async {
    final directory = await Directory.systemTemp.createTemp('scroll-text-test');
    addTearDown(() => directory.delete(recursive: true));
    final input = File('${directory.path}/input.md');
    final output = File('${directory.path}/output.txt');
    final original = List.filled(115000, 'Школьник 🌱\r\n').join();
    final bytes = utf8.encode(original);
    expect(bytes.length, greaterThanOrEqualTo(2 * 1024 * 1024));
    await input.writeAsBytes(bytes);
    final incoming = await ScrollDraft.read(input);
    await ScrollReport(incoming).write(output);
    expect(await output.readAsBytes(), orderedEquals(bytes));
    final hashes = await Process.run('sha256sum', [input.path, output.path]);
    expect(hashes.exitCode, 0);
    final sum = (hashes.stdout as String).trim().split('\n');
    expect(sum[1].split(' ').first, sum[0].split(' ').first);
  });

  test('T26 guards multiline when bracketed paste is absent and rejects embedded controls', () {
    expect(
      ScrollDraft.prepare('строка 1\r\nстрока 2\r', bracketed: true),
      'строка 1\nстрока 2\n',
    );
    expect(
      () => ScrollDraft.prepare('one\ntwo', bracketed: false),
      throwsFormatException,
    );
    expect(
      () => ScrollDraft.prepare('one\x1b[201~two', bracketed: true),
      throwsFormatException,
    );
    expect(ScrollDraft.prepare('one', bracketed: false), 'one');
  });
}

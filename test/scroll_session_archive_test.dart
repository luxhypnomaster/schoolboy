import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/scroll/session_archive.dart';

void main() {
  test('archive retains raw bytes, pages past 2000 lines, and reopens', () async {
    final directory = await Directory.systemTemp.createTemp('scroll-archive');
    addTearDown(() => directory.delete(recursive: true));
    final errors = <bool>[];
    final archive = ScrollSessionArchive(Future.value(directory),
      onError: () => errors.add(true));
    final expected = StringBuffer();
    for (var start = 0; start < 2500; start += 100) {
      final batch = List.generate(100, (i) => 'line ${start + i}\r\n').join();
      expected.write(batch);
      archive.add(utf8.encode(batch));
      archive.flush();
    }
    await archive.close();
    expect(errors, isEmpty);
    expect(await File('${directory.path}/output.pty').readAsBytes(),
      utf8.encode(expected.toString()));
    final recent = await ScrollSessionArchive.page(directory);
    expect(recent.end, 2500);
    expect(recent.start, 500);
    expect(recent.text, startsWith('line 500\n'));
    expect(recent.text, endsWith('line 2499'));
    final older = await ScrollSessionArchive.page(directory, end: recent.start);
    expect(older.start, 0);
    expect(older.text, startsWith('line 0\n'));
    expect(older.text, endsWith('line 499'));

    final reopened = ScrollSessionArchive(Future.value(directory),
      onError: () => errors.add(true));
    final bytes = utf8.encode('Привет\r\n');
    reopened.add(bytes.sublist(0, 1));
    reopened.add(bytes.sublist(1));
    await reopened.close();
    final last = await ScrollSessionArchive.page(directory, size: 2);
    expect(last.end, 2501);
    expect(last.text, 'line 2499\nПривет');
    expect(errors, isEmpty);
  });

  test('confirmed tmux status rows are excluded only from readable archive', () async {
    final directory = await Directory.systemTemp.createTemp('scroll-status');
    addTearDown(() => directory.delete(recursive: true));
    final archive = ScrollSessionArchive(Future.value(directory),
      onError: () => fail('archive write failed'));
    archive.resize(80, 5);
    archive.configureTmuxStatus('on', 'bottom');
    const first = '\x1b[?1049h\x1b[Hagent says [student] bash*\x1b[5;1H[student] 20:54';
    const second = '\x1b[5;1H[student] 20:55';
    archive.add(utf8.encode(first));
    archive.flush();
    archive.add(utf8.encode(second));
    await archive.close();
    final page = await ScrollSessionArchive.page(directory);
    expect(page.text, 'agent says [student] bash*');
    expect(await File('${directory.path}/output.pty').readAsBytes(),
      utf8.encode(first + second));
  });

  test('alternate screen redraws keep earlier frames and exact raw bytes', () async {
    final directory = await Directory.systemTemp.createTemp('scroll-alt');
    addTearDown(() => directory.delete(recursive: true));
    final archive = ScrollSessionArchive(Future.value(directory),
      onError: () => fail('archive write failed'));
    const first = '\x1b[?1049hfirst answer';
    const second = '\x1b[2J\x1b[Hsecond answer';
    archive.add(utf8.encode(first));
    archive.flush();
    archive.add(utf8.encode(second));
    await archive.close();
    final page = await ScrollSessionArchive.page(directory);
    expect(page.text, contains('first answer'));
    expect(page.text, contains('second answer'));
    expect(await File('${directory.path}/output.pty').readAsBytes(),
      utf8.encode(first + second));
  });
}

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/scroll/history_page.dart';

void main() {
  test('recent request retains 2000 rows from a real tmux pane', () async {
    final socket = 'scroll-test-${DateTime.now().microsecondsSinceEpoch}';
    Future<String> capture(String command) async {
      final result = await Process.run('sh', [
        '-c', command.replaceAll('tmux ', 'tmux -L $socket '),
      ]);
      expect(result.exitCode, 0, reason: '$command: ${result.stderr}');
      return result.stdout as String;
    }

    try {
      final launched = await Process.run('tmux', [
        '-L', socket, '-f', '/dev/null', 'new-session', '-d',
        '-x', '80', '-y', '24', '-s', 'fixture',
        "sh -c 'seq 0 2399; echo CAPTURE_READY; sleep 60'",
      ]);
      expect(launched.exitCode, 0, reason: launched.stderr.toString());
      expect((await capture(tmuxStatusCommand('fixture'))).trim(),
        matches(r'^(on|1)\s+bottom$'));
      await capture("tmux set-option -t '=fixture:' status-position top");
      expect((await capture(tmuxStatusCommand('fixture'))).trim(),
        matches(r'^(on|1)\s+top$'));
      await capture("tmux set-option -t '=fixture:' status off");
      expect((await capture(tmuxStatusCommand('fixture'))).trim(),
        matches(r'^off\s+top$'));
      final command = historyCaptureCommand('fixture', recent: true);
      String current = '';
      for (var i = 0; i < 50; i++) {
        current = await capture(command);
        if (current.contains('CAPTURE_READY')) break;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(current, contains('CAPTURE_READY'));
      expect(historyLineCount(current), greaterThanOrEqualTo(2000));
      expect(current.split('\n'), contains('1000'));
      expect(current.split('\n'), contains('2399'));
      final old = await capture(command.replaceFirst('-S -2000', '-S -200'));
      expect(old.split('\n'), isNot(contains('1000')));
      expect(old.split('\n'), contains('2399'));
    } finally {
      await Process.run('tmux', ['-L', socket, 'kill-server']);
    }
  }, skip: !Platform.isLinux);
}

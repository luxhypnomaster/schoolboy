import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/scroll/pairing.dart';
import 'package:iroh_ssh_app/services/connection_storage.dart';
import 'package:iroh_ssh_app/services/session_messages.dart';

void main() {
  Map<String, dynamic> qr() => {
    'type': 'schoolboy',
    'version': 1,
    'name': 'Школьник',
    'transport': 'iroh',
    'endpoint': 'a' * 64,
    'username': 'schoolboy',
    'port': 22,
    'tmux': 'schoolboy',
    'host_key': 'SHA256:${'A' * 43}',
    'pair_endpoint': 'b' * 64,
    'pair_token': 'D' * 43,
  };

  test('T37 parses compact UTF-8 and classifies legacy and sample QR', () {
    final text = utf8.decode(utf8.encode(jsonEncode(qr())));
    final parsed = SchoolboyQr.parse(text)!;
    expect(parsed.target, 'schoolboy@${'a' * 64}');
    expect(parsed.port, 22);
    expect(parsed.tmux, 'schoolboy');
    expect(parsed.hostKey, 'SHA256:${'A' * 43}');
    expect(parsed.sample, isFalse);
    expect(SchoolboyQr.parse('schoolboy@${'a' * 64}'), isNull);
    final sample = qr()
      ..['pair_endpoint'] = ''
      ..['pair_token'] = '';
    expect(SchoolboyQr.parse(jsonEncode(sample))!.sample, isTrue);
  });

  test('generic agent QR accepts independent users and sessions', () {
    for (final user in ['student', 'friend', 'agent_3']) {
      final parsed = SchoolboyQr.parse(jsonEncode({
        ...qr(), 'type': 'scroll-agent', 'username': user,
        'name': 'Agent', 'tmux': user,
      }))!;
      expect(parsed.target, '$user@${'a' * 64}');
      expect(parsed.tmux, user);
    }
    expect(() => SchoolboyQr.parse(jsonEncode({
      ...qr(), 'type': 'scroll-agent', 'username': 'bad@host',
    })), throwsFormatException);
  });

  test('T37 rejects invalid schema without exposing QR contents', () {
    for (final fields in [
      {'version': 2},
      {'version': 1.0},
      {'port': 0},
      {'port': '22'},
      {'host_key': 'SHA256:short'},
      {'pair_token': ''},
      {'tmux': ';exit'},
      {'pair_endpoint': 'a' * 64},
      {'username': 'root'},
      {'extra': 'field'},
    ]) {
      expect(
        () => SchoolboyQr.parse(jsonEncode({...qr(), ...fields})),
        throwsFormatException,
      );
    }
    expect(
      () => SchoolboyQr.parse('{"pair_token":"secret"'),
      throwsA(
        isA<FormatException>().having(
          (e) => e.toString(),
          'message',
          isNot(contains('secret')),
        ),
      ),
    );
  });

  test('T33 saves pinned host key and identity without pairing material', () {
    final parsed = SchoolboyQr.parse(jsonEncode(qr()))!;
    final profile = SavedConnection(
      target: parsed.target,
      identityIds: ['local:scroll'],
      hostKey: parsed.hostKey,
      tmuxSession: parsed.tmux,
      irohPort: parsed.port,
    );
    final serialized = jsonEncode(profile.toJson());
    expect(serialized, isNot(contains(parsed.token)));
    expect(serialized, isNot(contains(parsed.pairEndpoint)));
    final restored = SavedConnection.fromJson(
      jsonDecode(serialized) as Map<String, dynamic>,
    );
    expect(restored.hostKey, parsed.hostKey);
    expect(restored.tmuxSession, parsed.tmux);
    expect(restored.identityIds, ['local:scroll']);
    final command = ConnectCommand(
      username: 'schoolboy',
      displayName: parsed.target,
      keyNames: [],
      relayUrls: [],
      extraRelayUrls: [],
      keysOnly: true,
      tmuxSession: restored.tmuxSession,
      hostKey: restored.hostKey,
    );
    expect(
      (ServiceCommand.decode(command.encode()) as ConnectCommand).hostKey,
      parsed.hostKey,
    );
  });
}

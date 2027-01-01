import 'dart:async';
import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/models/connection_type.dart';
import 'package:iroh_ssh_app/services/background_session.dart';

class _Client implements SSHClient {
  final reply = Completer<void>();
  int pings = 0;
  bool closed = false;

  @override
  bool get isClosed => closed;

  @override
  Future<void> ping() {
    pings++;
    return reply.future;
  }

  @override
  Future<void> close() async {
    closed = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BackgroundSession _session({ConnectionType type = ConnectionType.ssh}) =>
    BackgroundSession(
      sessionId: 'health',
      displayName: 'health',
      username: 'student',
      port: 22,
      identities: [],
      connectionType: type,
    );

void main() {
  test('connected SSH requires a remote reply, not local connected state', () async {
    final client = _Client();
    final session = _session()..debugAttachSsh(client);
    final health = session.checkHealth();
    expect(client.pings, 1);
    client.reply.complete();
    expect(await health, isTrue);
    expect(session.state, SessionState.connected);
    expect(client.closed, isFalse);
  });

  test('reattach does not confirm ready before a remote reply', () async {
    final client = _Client();
    final session = BackgroundSession(
      sessionId: 'health', displayName: 'health', username: 'student',
      port: 22, identities: [], connectionType: ConnectionType.ssh,
      keysOnly: true, tmuxSession: 'student',
    )..debugAttachSsh(client);
    final events = <String>[];
    session.onSendToUi = events.add;
    session.onAttach();
    expect(events, isEmpty);
    expect(client.pings, 1);
    client.reply.complete();
    await session.checkHealth();
    await Future<void>.delayed(Duration.zero);
    expect(events.single, contains('shell_ready'));
  });

  test('draft and periodic check share one remote ping', () async {
    final client = _Client();
    final session = _session()..debugAttachSsh(client);
    final first = session.checkHealth();
    final second = session.checkHealth();
    expect(client.pings, 1);
    client.reply.complete();
    expect(await first, isTrue);
    expect(await second, isTrue);
  });

  test('disconnected state still releases resources exactly once', () async {
    final client = _Client();
    final session = _session()..debugAttachSsh(client);
    session.state = SessionState.disconnected;
    var ended = 0;
    session.onSessionEnded = () => ended++;
    await Future.wait([session.disconnect(), session.disconnect()]);
    expect(client.closed, isTrue);
    expect(ended, 1);
  });

  testWidgets('silent remote times out, closes and ends session once', (tester) async {
    final client = _Client();
    final session = _session()..debugAttachSsh(client);
    final events = <Map<String, dynamic>>[];
    var ended = 0;
    session.uiAttached = true;
    session.onSendToUi = (data) => events.add(jsonDecode(data) as Map<String, dynamic>);
    session.onSessionEnded = () => ended++;
    final health = session.checkHealth();
    await tester.pump(const Duration(seconds: 5));
    expect(await health, isFalse);
    expect(session.state, SessionState.disconnected);
    expect(client.closed, isTrue);
    expect(ended, 1);
    expect(events.single['reason'], 'Соединение прервано.');
    client.reply.complete();
    await tester.pump();
    expect(await session.checkHealth(), isFalse);
    expect(ended, 1);
  });

  test('failed or already closed SSH is not healthy', () async {
    final client = _Client();
    final session = _session()..debugAttachSsh(client);
    final health = session.checkHealth();
    client.reply.completeError(StateError('transport lost'));
    expect(await health, isFalse);
    expect(session.state, SessionState.disconnected);
    final closed = _Client()..closed = true;
    final other = _session()..debugAttachSsh(closed);
    expect(await other.checkHealth(), isFalse);
    expect(closed.pings, 0);
  });

  test('late reply after disconnect does not restore connectivity', () async {
    final client = _Client();
    final session = _session()..debugAttachSsh(client);
    final health = session.checkHealth();
    await session.disconnect();
    client.reply.complete();
    expect(await health, isFalse);
    expect(session.state, SessionState.disconnected);
  });

  test('local session does not need an SSH transport', () async {
    final session = _session(type: ConnectionType.local);
    expect(await session.checkHealth(), isFalse);
    session.state = SessionState.connected;
    expect(await session.checkHealth(), isTrue);
  });
}

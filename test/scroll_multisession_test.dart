import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/services/session_messages.dart';

void main() {
  test('list request correlation survives IPC', () {
    final command = ServiceCommand.decode(ListSessionsCommand(requestId: 'r1').encode()) as ListSessionsCommand;
    expect(command.requestId, 'r1');
    final event = ServiceEvent.decode(SessionListEvent(sessions: [], requestId: command.requestId).encode()) as SessionListEvent;
    expect(event.requestId, 'r1');
    expect(event.sessions, isEmpty);
  });
  test('legacy list request remains compatible', () {
    expect((ServiceCommand.decode(ListSessionsCommand().encode()) as ListSessionsCommand).requestId, isNull);
  });
  test('logical identity survives session summary serialization', () {
    final summary = SessionSummary(sessionId: 'session_2', logicalSessionId: 'agent-a', displayName: 'host', username: 'user', port: 22, state: 'connected');
    expect(SessionSummary.fromJson(summary.toJson()).logicalSessionId, 'agent-a');
  });

  test('terminal reuse preserves each agent and SSH identity', () {
    ConnectCommand connect({
      String endpoint = 'a',
      String user = 'schoolboy',
      String tmux = 'schoolboy',
      String pin = 'pin-a',
      String key = 'local:schoolboy',
      String request = 'scan',
    }) => ConnectCommand(
      endpointId: endpoint,
      keysOnly: true,
      tmuxSession: tmux,
      hostKey: pin,
      connectRequest: request,
      username: user,
      displayName: '$user@$endpoint',
      keyNames: [],
      identityIds: [key],
      relayUrls: [],
      extraRelayUrls: [],
    );

    final session = connect().logicalSessionId;
    expect(connect(request: 'retry').logicalSessionId, session);
    expect(connect(endpoint: 'b').logicalSessionId, isNot(session));
    expect(connect(user: 'student', tmux: 'student').logicalSessionId, isNot(session));
    expect(connect(tmux: 'other').logicalSessionId, isNot(session));
    expect(connect(pin: 'pin-b').logicalSessionId, isNot(session));
    expect(connect(key: 'local:other').logicalSessionId, isNot(session));
    final restored = ServiceCommand.decode(connect().encode()) as ConnectCommand;
    expect(restored.logicalSessionId, session);
  });
}

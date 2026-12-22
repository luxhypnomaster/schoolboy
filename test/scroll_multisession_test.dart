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
}

import 'package:iroh_ssh_app/services/scroll_diag.dart';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:iroh_ssh_app/models/connection_type.dart';
import 'package:iroh_ssh_app/services/background_session.dart';
import 'package:iroh_ssh_app/services/key_storage.dart';
import 'package:iroh_ssh_app/services/identity_selection.dart';
import 'package:iroh_ssh_app/services/session_messages.dart';
import 'package:iroh_ssh_app/services/transfer_notifications.dart';
import 'package:iroh_ssh_app/src/rust/api/simple.dart';
import 'package:iroh_ssh_app/src/rust/frb_generated.dart';

@pragma('vm:entry-point')
void startCallback() {
  FlutterForegroundTask.setTaskHandler(SshSessionService());
}

class SshSessionService extends TaskHandler {
  final Map<String, BackgroundSession> _sessions = {};
  int _sessionCounter = 0;
  final _uiOwners = <String, String>{};
  final _drafts = <String, _PendingDraft>{};
  final _pendingStarts = <String>{};

  /// Per-transfer progress notifications, driven from this (service) isolate.
  /// A Cancel tap routes here and is dispatched to the owning session. Created
  /// in [onStart] — NOT as a field — because its constructor installs a
  /// MethodChannel handler, which requires the isolate's binding to exist first.
  TransferNotifications? _notifications;

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    // The service isolate needs a binding before any MethodChannel is touched.
    WidgetsFlutterBinding.ensureInitialized();
    ScrollDiag.install();
    ScrollDiag.event('SERVICE_START');
    await RustLib.init();
    _notifications = TransferNotifications()..onCancel = _onTransferCancelled;
  }

  void _onTransferCancelled(String requestId) {
    for (final session in _sessions.values) {
      if (session.hasTransfer(requestId)) {
        session.cancelTransfer(requestId);
        return;
      }
    }
  }

  @override
  void onReceiveData(Object data) {
    if (data is! String) return;
    try {
      final envelope = jsonDecode(data) as Map<String, dynamic>;
      if (envelope['type'] == 'scroll_diag') {
        final name = envelope['event'];
        final size = envelope['size'];
        if (name is String && RegExp(r'^[A-Z0-9_]{1,64}
        final id = envelope['sessionId'] as String?;
        final owner = envelope['uiOwner'] as String?;
        _sendToUi(jsonEncode({
          'type': 'scroll_health_ack', 'sessionId': id, 'uiOwner': owner,
          'sequence': envelope['sequence'],
          'ready': id != null && owner != null && _uiOwners[id] == owner &&
              _sessions[id]?.state == SessionState.connected,
        }));
        return;
      }
      final command = ServiceCommand.decode(data);
      final id = envelope['sessionId'] as String?;
      final owner = envelope['uiOwner'] as String?;
      if (id != null) {
        if (command is AttachCommand && owner != null) {
          if (!_sessions.containsKey(id)) return;
          if (_uiOwners[id] != owner) _drafts.remove(id);
          _uiOwners[id] = owner;
        } else if (command is InputCommand || command is ResizeCommand ||
            command is DetachCommand || command is HistoryCommand) {
          if (_uiOwners[id] != owner) {
            if (command is InputCommand && command.request != null) {
              _draftAck(command, owner, false);
            } else if (command is HistoryCommand) {
              _sendToUi(HistoryChunkEvent(id, command.request, done: true, error: true).encode());
            }
            return;
          }
          if (command is DetachCommand) {
            _uiOwners.remove(id);
            _drafts.remove(id);
          }
        }
      }
      _handleCommand(command);
      if (command is AttachCommand && owner != null && id != null) {
        _sendToUi(jsonEncode({'type': 'ui_owner_ack', 'sessionId': id, 'uiOwner': owner}));
      }
    } catch (e) {
      _sendToUi(ErrorEvent(message: 'Failed to parse command: $e').encode());
    }
  }

  void _handleCommand(ServiceCommand command) {
    switch (command) {
      case ConnectCommand():
        _handleConnect(command);
      case ReconnectCommand():
        _handleReconnect(command);
      case DisconnectCommand():
        _handleDisconnect(command);
      case InputCommand():
        _handleInput(command);
      case ResizeCommand():
        _handleResize(command);
      case HistoryCommand():
        final session = _sessions[command.sessionId];
        if (session == null) {
          _sendToUi(HistoryChunkEvent(command.sessionId, command.request, done: true, error: true).encode());
        } else {
          session.sendHistory(command.request, recent: command.recent);
        }
      case AttachCommand():
        _handleAttach(command);
      case DetachCommand():
        _handleDetach(command);
      case ListSessionsCommand():
        _handleListSessions();
      case HostKeyResponseCommand():
        _sessions[command.sessionId]?.handleHostKeyResponse(command);
      case AuthResponseCommand():
        _handleAuthResponse(command);
      case SftpListCommand() ||
            SftpStatCommand() ||
            SftpMkdirCommand() ||
            SftpRenameCommand() ||
            SftpRemoveCommand() ||
            SftpDownloadCommand() ||
            SftpUploadCommand() ||
            SftpInitialDirCommand() ||
            SftpCancelCommand():
        _handleSftp(command);
    }
  }

  Future<void> _handleConnect(ConnectCommand command) async {
    final sessionId = 'session_${_sessionCounter++}';

    try {
      switch (command.connectionType) {
        case ConnectionType.iroh:
          await _handleConnectIroh(sessionId, command);
        case ConnectionType.ssh:
          await _handleConnectSsh(sessionId, command);
        case ConnectionType.local:
          await _handleConnectLocalShell(sessionId, command);
      }
    } catch (e) {
      _sendToUi(ErrorEvent(
        sessionId: sessionId,
        connectRequest: command.connectRequest,
        message: e.toString(),
      ).encode());
    }
  }

  Future<void> _handleConnectIroh(String sessionId, ConnectCommand command) async {
    final keys = await KeyStorage.instance.listKeys();
    final selectedIds = command.identityIds ?? [
      ...command.keyNames.map(localIdentityId),
      ...command.openKeychainKeys.map(externalIdentityId),
    ];
    final identities = resolveIdentities(
      selectedIds, keys, command.openKeychainKeys,
    );

    final port = await connectIroh(
      endpointId: command.endpointId!,
      relayUrls: command.relayUrls,
      extraRelayUrls: command.extraRelayUrls,
    );

    final session = BackgroundSession(
      sessionId: sessionId,
      displayName: command.displayName,
      username: command.username,
      port: port,
      identities: identities,
      connectionType: ConnectionType.iroh,
      kind: command.kind,
      keysOnly: command.keysOnly,
      tmuxSession: command.tmuxSession,
      hostKey: command.hostKey,
      endpointId: command.endpointId,
      relayUrls: command.relayUrls,
      extraRelayUrls: command.extraRelayUrls,
    );

    _startSession(sessionId, session, command);
  }

  Future<void> _handleConnectSsh(String sessionId, ConnectCommand command) async {
    final keys = await KeyStorage.instance.listKeys();
    final selectedIds = command.identityIds ?? [
      ...command.keyNames.map(localIdentityId),
      ...command.openKeychainKeys.map(externalIdentityId),
    ];
    final identities = resolveIdentities(
      selectedIds, keys, command.openKeychainKeys,
    );

    final session = BackgroundSession(
      sessionId: sessionId,
      displayName: command.displayName,
      username: command.username,
      port: command.sshPort ?? 22,
      identities: identities,
      connectionType: ConnectionType.ssh,
      kind: command.kind,
      keysOnly: command.keysOnly,
      tmuxSession: command.tmuxSession,
      hostKey: command.hostKey,
      sshHost: command.host,
      sshPort: command.sshPort ?? 22,
    );

    _startSession(sessionId, session, command);
  }

  Future<void> _handleConnectLocalShell(String sessionId, ConnectCommand command) async {
    final session = BackgroundSession(
      sessionId: sessionId,
      displayName: command.displayName,
      username: command.username,
      port: 0,
      identities: [],
      connectionType: ConnectionType.local,
      kind: command.kind,
    );

    _startSession(sessionId, session, command);
  }

  void _startSession(String sessionId, BackgroundSession session, ConnectCommand command) {
    session.onSendToUi = _sendToUi;
    session.onSessionEnded = () => _removeSession(sessionId);
    session.notifications = _notifications;
    session.uiAttached = !command.keysOnly;
    _sessions[sessionId] = session;

    _sendToUi(ConnectedEvent(
      sessionId: sessionId,
      displayName: command.displayName,
      username: command.username,
      port: session.port,
      connectionType: command.connectionType,
      kind: command.kind,
      host: command.host,
      connectRequest: command.connectRequest,
    ).encode());

    _updateNotification();

    if (command.keysOnly) {
      _pendingStarts.add(sessionId);
    } else {
      session.connect();
    }
  }

  Future<void> _handleReconnect(ReconnectCommand command) async {
    final session = _sessions[command.sessionId];
    if (session == null) return;

    try {
      await session.reconnect();
    } catch (e) {
      // connectIroh failed — write error to terminal and send ErrorEvent
      final errorMsg = '\r\nError: $e\r\n';
      final bytes = utf8.encode(errorMsg);
      session.replayBuffer.write(bytes);
      if (session.uiAttached) {
        _sendToUi(OutputEvent(
          sessionId: command.sessionId,
          dataBase64: base64Encode(bytes),
        ).encode());
      }
      session.state = SessionState.disconnected;
      _sendToUi(ErrorEvent(
        sessionId: command.sessionId,
        message: e.toString(),
      ).encode());
    }
  }

  Future<void> _handleDisconnect(DisconnectCommand command) async {
    final session = _sessions[command.sessionId];
    if (session == null) return;
    await session.disconnect();
    if (_sessions.containsKey(command.sessionId)) _removeSession(command.sessionId);
  }

  void _handleInput(InputCommand command) {
    final session = _sessions[command.sessionId];
    if (command.request == null) {
      session?.handleInput(base64Decode(command.dataBase64));
      return;
    }
    final id = command.sessionId;
    final owner = _uiOwners[id];
    var accepted = false;
    try {
      if (session == null || owner == null || session.state != SessionState.connected) return;
      if (command.part == 0) _drafts[id] = _PendingDraft(command.request!);
      final pending = _drafts[id];
      if (pending == null || pending.request != command.request || pending.nextPart != command.part) return;
      final chunk = base64Decode(command.dataBase64);
      if (chunk.length > 32768 || pending.bytes.length + chunk.length > 8 * 1024 * 1024 + 64) return;
      pending.bytes.add(chunk);
      pending.nextPart++;
      if (command.last) {
        _drafts.remove(id);
        accepted = session.handleInput(pending.bytes.takeBytes());
      } else {
        accepted = true;
      }
    } finally {
      if (!accepted) _drafts.remove(id);
      _draftAck(command, owner, accepted);
    }
  }

  void _draftAck(InputCommand command, String? owner, bool accepted) {
    _sendToUi(jsonEncode({
      'type': 'draft_ack', 'sessionId': command.sessionId, 'uiOwner': owner,
      'request': command.request, 'part': command.part, 'accepted': accepted,
    }));
  }

  void _handleResize(ResizeCommand command) {
    final session = _sessions[command.sessionId];
    if (session == null) return;
    session.handleResize(command.width, command.height);
  }

  void _handleAttach(AttachCommand command) {
    final session = _sessions[command.sessionId];
    if (session == null) return;
    // The attach response precedes every live frame and the ready event.
    // Send replay data
    final replayData = session.replayBuffer.read();
    ScrollDiag.event('REPLAY_SEND', replayData.length);
    if (replayData.isNotEmpty) {
      _sendToUi(ReplayEvent(
        sessionId: command.sessionId,
        dataBase64: base64Encode(replayData),
      ).encode());
    }
    session.onAttach();
    if (_pendingStarts.remove(command.sessionId)) session.connect();
  }

  void _handleDetach(DetachCommand command) {
    final session = _sessions[command.sessionId];
    if (session == null) return;
    session.onDetach();
  }

  void _handleListSessions() {
    final summaries = _sessions.values.map((s) => SessionSummary(
          sessionId: s.sessionId,
          displayName: s.displayName,
          username: s.username,
          port: s.port,
          state: s.state.name,
          kind: s.kind,
          connectionType: s.connectionType,
          host: s.sshHost,
        )).toList();
    _sendToUi(SessionListEvent(sessions: summaries).encode());
  }

  void _handleAuthResponse(AuthResponseCommand command) {
    final session = _sessions[command.sessionId];
    if (session == null) return;
    session.handleAuthResponse(command.response);
  }

  void _handleSftp(ServiceCommand command) {
    final sessionId = switch (command) {
      SftpListCommand() => command.sessionId,
      SftpStatCommand() => command.sessionId,
      SftpMkdirCommand() => command.sessionId,
      SftpRenameCommand() => command.sessionId,
      SftpRemoveCommand() => command.sessionId,
      SftpDownloadCommand() => command.sessionId,
      SftpUploadCommand() => command.sessionId,
      SftpInitialDirCommand() => command.sessionId,
      SftpCancelCommand() => command.sessionId,
      _ => null,
    };
    if (sessionId == null) return;
    _sessions[sessionId]?.handleSftp(command);
  }

  void _removeSession(String sessionId) {
    _pendingStarts.remove(sessionId);
    _uiOwners.remove(sessionId);
    _drafts.remove(sessionId);
    final removed = _sessions.remove(sessionId);
    _updateNotification();
    if (_sessions.isEmpty && removed?.keysOnly != true) {
      FlutterForegroundTask.stopService();
    } else if (_sessions.isEmpty) {
      FlutterForegroundTask.updateService(
        notificationTitle: 'Свиток',
        notificationText: 'Школьник · Отключён',
      );
    }
  }

  /// The session-keeping foreground notification (separate from the per-transfer
  /// progress notifications, which the background isolate owns natively).
  void _updateNotification() {
    final count = _sessions.length;
    if (count > 0) {
      FlutterForegroundTask.updateService(
        notificationTitle: 'Свиток',
        notificationText: '$count active session${count > 1 ? 's' : ''}',
      );
    }
  }

  void _sendToUi(String data) {
    FlutterForegroundTask.sendDataToMain(data);
  }

  @override
  void onNotificationButtonPressed(String id) {
    if (id == 'disconnect_all') {
      _disconnectAllAndStop();
    }
  }

  Future<void> _disconnectAllAndStop() async {
    for (final session in _sessions.values.toList()) {
      await session.disconnect();
    }
    _sessions.clear();
    _drafts.clear();
    _uiOwners.clear();
    FlutterForegroundTask.stopService();
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    for (final session in _sessions.values.toList()) {
      await session.disconnect();
    }
    _sessions.clear();
    _drafts.clear();
    _uiOwners.clear();
    try {
      await disconnectAll();
    } catch (_) {}
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    // Not used — eventAction is set to nothing()
  }
}

class _PendingDraft {
  _PendingDraft(this.request);
  final String request;
  final bytes = BytesBuilder(copy: false);
  int nextPart = 0;
}
).hasMatch(name)) {
          ScrollDiag.received(name, size is int ? size : null);
        }
        return;
      }
      if (envelope['type'] == 'scroll_health') {
        final id = envelope['sessionId'] as String?;
        final owner = envelope['uiOwner'] as String?;
        _sendToUi(jsonEncode({
          'type': 'scroll_health_ack', 'sessionId': id, 'uiOwner': owner,
          'sequence': envelope['sequence'],
          'ready': id != null && owner != null && _uiOwners[id] == owner &&
              _sessions[id]?.state == SessionState.connected,
        }));
        return;
      }
      final command = ServiceCommand.decode(data);
      final id = envelope['sessionId'] as String?;
      final owner = envelope['uiOwner'] as String?;
      if (id != null) {
        if (command is AttachCommand && owner != null) {
          if (!_sessions.containsKey(id)) return;
          if (_uiOwners[id] != owner) _drafts.remove(id);
          _uiOwners[id] = owner;
        } else if (command is InputCommand || command is ResizeCommand ||
            command is DetachCommand || command is HistoryCommand) {
          if (_uiOwners[id] != owner) {
            if (command is InputCommand && command.request != null) {
              _draftAck(command, owner, false);
            } else if (command is HistoryCommand) {
              _sendToUi(HistoryChunkEvent(id, command.request, done: true, error: true).encode());
            }
            return;
          }
          if (command is DetachCommand) {
            _uiOwners.remove(id);
            _drafts.remove(id);
          }
        }
      }
      _handleCommand(command);
      if (command is AttachCommand && owner != null && id != null) {
        _sendToUi(jsonEncode({'type': 'ui_owner_ack', 'sessionId': id, 'uiOwner': owner}));
      }
    } catch (e) {
      _sendToUi(ErrorEvent(message: 'Failed to parse command: $e').encode());
    }
  }

  void _handleCommand(ServiceCommand command) {
    switch (command) {
      case ConnectCommand():
        _handleConnect(command);
      case ReconnectCommand():
        _handleReconnect(command);
      case DisconnectCommand():
        _handleDisconnect(command);
      case InputCommand():
        _handleInput(command);
      case ResizeCommand():
        _handleResize(command);
      case HistoryCommand():
        final session = _sessions[command.sessionId];
        if (session == null) {
          _sendToUi(HistoryChunkEvent(command.sessionId, command.request, done: true, error: true).encode());
        } else {
          session.sendHistory(command.request, recent: command.recent);
        }
      case AttachCommand():
        _handleAttach(command);
      case DetachCommand():
        _handleDetach(command);
      case ListSessionsCommand():
        _handleListSessions();
      case HostKeyResponseCommand():
        _sessions[command.sessionId]?.handleHostKeyResponse(command);
      case AuthResponseCommand():
        _handleAuthResponse(command);
      case SftpListCommand() ||
            SftpStatCommand() ||
            SftpMkdirCommand() ||
            SftpRenameCommand() ||
            SftpRemoveCommand() ||
            SftpDownloadCommand() ||
            SftpUploadCommand() ||
            SftpInitialDirCommand() ||
            SftpCancelCommand():
        _handleSftp(command);
    }
  }

  Future<void> _handleConnect(ConnectCommand command) async {
    final sessionId = 'session_${_sessionCounter++}';

    try {
      switch (command.connectionType) {
        case ConnectionType.iroh:
          await _handleConnectIroh(sessionId, command);
        case ConnectionType.ssh:
          await _handleConnectSsh(sessionId, command);
        case ConnectionType.local:
          await _handleConnectLocalShell(sessionId, command);
      }
    } catch (e) {
      _sendToUi(ErrorEvent(
        sessionId: sessionId,
        connectRequest: command.connectRequest,
        message: e.toString(),
      ).encode());
    }
  }

  Future<void> _handleConnectIroh(String sessionId, ConnectCommand command) async {
    final keys = await KeyStorage.instance.listKeys();
    final selectedIds = command.identityIds ?? [
      ...command.keyNames.map(localIdentityId),
      ...command.openKeychainKeys.map(externalIdentityId),
    ];
    final identities = resolveIdentities(
      selectedIds, keys, command.openKeychainKeys,
    );

    final port = await connectIroh(
      endpointId: command.endpointId!,
      relayUrls: command.relayUrls,
      extraRelayUrls: command.extraRelayUrls,
    );

    final session = BackgroundSession(
      sessionId: sessionId,
      displayName: command.displayName,
      username: command.username,
      port: port,
      identities: identities,
      connectionType: ConnectionType.iroh,
      kind: command.kind,
      keysOnly: command.keysOnly,
      tmuxSession: command.tmuxSession,
      hostKey: command.hostKey,
      endpointId: command.endpointId,
      relayUrls: command.relayUrls,
      extraRelayUrls: command.extraRelayUrls,
    );

    _startSession(sessionId, session, command);
  }

  Future<void> _handleConnectSsh(String sessionId, ConnectCommand command) async {
    final keys = await KeyStorage.instance.listKeys();
    final selectedIds = command.identityIds ?? [
      ...command.keyNames.map(localIdentityId),
      ...command.openKeychainKeys.map(externalIdentityId),
    ];
    final identities = resolveIdentities(
      selectedIds, keys, command.openKeychainKeys,
    );

    final session = BackgroundSession(
      sessionId: sessionId,
      displayName: command.displayName,
      username: command.username,
      port: command.sshPort ?? 22,
      identities: identities,
      connectionType: ConnectionType.ssh,
      kind: command.kind,
      keysOnly: command.keysOnly,
      tmuxSession: command.tmuxSession,
      hostKey: command.hostKey,
      sshHost: command.host,
      sshPort: command.sshPort ?? 22,
    );

    _startSession(sessionId, session, command);
  }

  Future<void> _handleConnectLocalShell(String sessionId, ConnectCommand command) async {
    final session = BackgroundSession(
      sessionId: sessionId,
      displayName: command.displayName,
      username: command.username,
      port: 0,
      identities: [],
      connectionType: ConnectionType.local,
      kind: command.kind,
    );

    _startSession(sessionId, session, command);
  }

  void _startSession(String sessionId, BackgroundSession session, ConnectCommand command) {
    session.onSendToUi = _sendToUi;
    session.onSessionEnded = () => _removeSession(sessionId);
    session.notifications = _notifications;
    session.uiAttached = !command.keysOnly;
    _sessions[sessionId] = session;

    _sendToUi(ConnectedEvent(
      sessionId: sessionId,
      displayName: command.displayName,
      username: command.username,
      port: session.port,
      connectionType: command.connectionType,
      kind: command.kind,
      host: command.host,
      connectRequest: command.connectRequest,
    ).encode());

    _updateNotification();

    if (command.keysOnly) {
      _pendingStarts.add(sessionId);
    } else {
      session.connect();
    }
  }

  Future<void> _handleReconnect(ReconnectCommand command) async {
    final session = _sessions[command.sessionId];
    if (session == null) return;

    try {
      await session.reconnect();
    } catch (e) {
      // connectIroh failed — write error to terminal and send ErrorEvent
      final errorMsg = '\r\nError: $e\r\n';
      final bytes = utf8.encode(errorMsg);
      session.replayBuffer.write(bytes);
      if (session.uiAttached) {
        _sendToUi(OutputEvent(
          sessionId: command.sessionId,
          dataBase64: base64Encode(bytes),
        ).encode());
      }
      session.state = SessionState.disconnected;
      _sendToUi(ErrorEvent(
        sessionId: command.sessionId,
        message: e.toString(),
      ).encode());
    }
  }

  Future<void> _handleDisconnect(DisconnectCommand command) async {
    final session = _sessions[command.sessionId];
    if (session == null) return;
    await session.disconnect();
    if (_sessions.containsKey(command.sessionId)) _removeSession(command.sessionId);
  }

  void _handleInput(InputCommand command) {
    final session = _sessions[command.sessionId];
    if (command.request == null) {
      session?.handleInput(base64Decode(command.dataBase64));
      return;
    }
    final id = command.sessionId;
    final owner = _uiOwners[id];
    var accepted = false;
    try {
      if (session == null || owner == null || session.state != SessionState.connected) return;
      if (command.part == 0) _drafts[id] = _PendingDraft(command.request!);
      final pending = _drafts[id];
      if (pending == null || pending.request != command.request || pending.nextPart != command.part) return;
      final chunk = base64Decode(command.dataBase64);
      if (chunk.length > 32768 || pending.bytes.length + chunk.length > 8 * 1024 * 1024 + 64) return;
      pending.bytes.add(chunk);
      pending.nextPart++;
      if (command.last) {
        _drafts.remove(id);
        accepted = session.handleInput(pending.bytes.takeBytes());
      } else {
        accepted = true;
      }
    } finally {
      if (!accepted) _drafts.remove(id);
      _draftAck(command, owner, accepted);
    }
  }

  void _draftAck(InputCommand command, String? owner, bool accepted) {
    _sendToUi(jsonEncode({
      'type': 'draft_ack', 'sessionId': command.sessionId, 'uiOwner': owner,
      'request': command.request, 'part': command.part, 'accepted': accepted,
    }));
  }

  void _handleResize(ResizeCommand command) {
    final session = _sessions[command.sessionId];
    if (session == null) return;
    session.handleResize(command.width, command.height);
  }

  void _handleAttach(AttachCommand command) {
    final session = _sessions[command.sessionId];
    if (session == null) return;
    // The attach response precedes every live frame and the ready event.
    // Send replay data
    final replayData = session.replayBuffer.read();
    ScrollDiag.event('REPLAY_SEND', replayData.length);
    if (replayData.isNotEmpty) {
      _sendToUi(ReplayEvent(
        sessionId: command.sessionId,
        dataBase64: base64Encode(replayData),
      ).encode());
    }
    session.onAttach();
    if (_pendingStarts.remove(command.sessionId)) session.connect();
  }

  void _handleDetach(DetachCommand command) {
    final session = _sessions[command.sessionId];
    if (session == null) return;
    session.onDetach();
  }

  void _handleListSessions() {
    final summaries = _sessions.values.map((s) => SessionSummary(
          sessionId: s.sessionId,
          displayName: s.displayName,
          username: s.username,
          port: s.port,
          state: s.state.name,
          kind: s.kind,
          connectionType: s.connectionType,
          host: s.sshHost,
        )).toList();
    _sendToUi(SessionListEvent(sessions: summaries).encode());
  }

  void _handleAuthResponse(AuthResponseCommand command) {
    final session = _sessions[command.sessionId];
    if (session == null) return;
    session.handleAuthResponse(command.response);
  }

  void _handleSftp(ServiceCommand command) {
    final sessionId = switch (command) {
      SftpListCommand() => command.sessionId,
      SftpStatCommand() => command.sessionId,
      SftpMkdirCommand() => command.sessionId,
      SftpRenameCommand() => command.sessionId,
      SftpRemoveCommand() => command.sessionId,
      SftpDownloadCommand() => command.sessionId,
      SftpUploadCommand() => command.sessionId,
      SftpInitialDirCommand() => command.sessionId,
      SftpCancelCommand() => command.sessionId,
      _ => null,
    };
    if (sessionId == null) return;
    _sessions[sessionId]?.handleSftp(command);
  }

  void _removeSession(String sessionId) {
    _pendingStarts.remove(sessionId);
    _uiOwners.remove(sessionId);
    _drafts.remove(sessionId);
    final removed = _sessions.remove(sessionId);
    _updateNotification();
    if (_sessions.isEmpty && removed?.keysOnly != true) {
      FlutterForegroundTask.stopService();
    } else if (_sessions.isEmpty) {
      FlutterForegroundTask.updateService(
        notificationTitle: 'Свиток',
        notificationText: 'Школьник · Отключён',
      );
    }
  }

  /// The session-keeping foreground notification (separate from the per-transfer
  /// progress notifications, which the background isolate owns natively).
  void _updateNotification() {
    final count = _sessions.length;
    if (count > 0) {
      FlutterForegroundTask.updateService(
        notificationTitle: 'Свиток',
        notificationText: '$count active session${count > 1 ? 's' : ''}',
      );
    }
  }

  void _sendToUi(String data) {
    FlutterForegroundTask.sendDataToMain(data);
  }

  @override
  void onNotificationButtonPressed(String id) {
    if (id == 'disconnect_all') {
      _disconnectAllAndStop();
    }
  }

  Future<void> _disconnectAllAndStop() async {
    for (final session in _sessions.values.toList()) {
      await session.disconnect();
    }
    _sessions.clear();
    _drafts.clear();
    _uiOwners.clear();
    FlutterForegroundTask.stopService();
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    for (final session in _sessions.values.toList()) {
      await session.disconnect();
    }
    _sessions.clear();
    _drafts.clear();
    _uiOwners.clear();
    try {
      await disconnectAll();
    } catch (_) {}
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    // Not used — eventAction is set to nothing()
  }
}

class _PendingDraft {
  _PendingDraft(this.request);
  final String request;
  final bytes = BytesBuilder(copy: false);
  int nextPart = 0;
}

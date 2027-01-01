import '../scroll/history_page.dart';
import '../scroll/session_archive.dart';
import 'scroll_diag.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io' show File, Platform;
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_pty/flutter_pty.dart';
import 'package:iroh_ssh_app/models/connection_type.dart';
import 'package:iroh_ssh_app/models/tab_kind.dart';
import 'package:iroh_ssh_app/services/fs/local_fs.dart';
import 'package:iroh_ssh_app/services/download_storage.dart';
import 'package:iroh_ssh_app/services/known_hosts.dart';
import 'package:iroh_ssh_app/services/fs/remote_fs.dart';
import 'package:iroh_ssh_app/services/fs/sftp_fs.dart';
import 'package:iroh_ssh_app/services/fs/upload_naming.dart';
import 'package:iroh_ssh_app/services/media_store.dart';
import 'package:iroh_ssh_app/services/session_messages.dart';
import 'package:iroh_ssh_app/services/ssh_authentication.dart';
import 'package:iroh_ssh_app/services/terminal_replay_buffer.dart';
import 'package:iroh_ssh_app/services/transfer_notification.dart';
import 'package:iroh_ssh_app/services/transfer_notifications.dart';
import 'package:iroh_ssh_app/src/rust/api/simple.dart';
import 'package:path/path.dart' as p;

enum SessionState { connecting, connected, disconnected }

/// Bookkeeping for one in-flight SFTP/local transfer: enough to drive its
/// progress notification (direction, name, size, progress), publish a finished
/// download, and abort it. Held in [BackgroundSession._activeTransfers], keyed
/// by requestId. All of this lives in the foreground-service isolate.
class TransferInfo {
  final String label;
  final bool isUpload;

  /// Local file written by a download or read by an upload. Managed downloads
  /// are staged durably until publication succeeds.
  final String localPath;

  /// For a download: if set, publish [localPath] to public Downloads under this
  /// name when finished. Null for uploads.
  final String? publishName;
  final DownloadFile? downloadFile;

  int? total; // filled in asynchronously once the size is known
  int transferred = 0;
  late final StreamSubscription<int> sub;

  /// Last time the notification was refreshed, to throttle updates (a fast
  /// transfer emits every 256 KB — far too often to re-post the notification).
  DateTime lastNotifAt = DateTime.fromMillisecondsSinceEpoch(0);

  TransferInfo({
    required this.label,
    required this.isUpload,
    required this.localPath,
    this.publishName,
    this.downloadFile,
    this.total,
  });
}

class BackgroundSession {
  final String sessionId;
  final String displayName;
  final String username;
  int port;
  final List<SSHIdentity> identities;
  final ConnectionType connectionType;
  final TabKind kind;
  final DownloadStorage downloadStorage;
  final KnownHosts knownHosts;
  final bool keysOnly;
  final String? tmuxSession;
  final String? hostKey;
  int _width = 80;
  int _height = 24;
  Completer<bool>? _hostKeyCompleter;
  HostKeyRequestEvent? _hostKeyRequest;
  int _hostKeyCounter = 0;
  int _connectionGeneration = 0;

  /// Connection parameters needed for reconnection.
  final String? endpointId;
  final List<String> relayUrls;
  final List<String> extraRelayUrls;

  /// Direct SSH connection parameters.
  final String? sshHost;
  final int? sshPort;

  SSHClient? _client;
  SSHSession? _session;
  Pty? _pty;

  /// File-manager backend (SFTP for iroh/ssh, local fs for local), set when
  /// [kind] is [TabKind.files]. Null for terminal sessions.
  RemoteFs? _fs;

  /// In-flight SFTP transfers keyed by requestId, so a cancel can abort them.
  final Map<String, TransferInfo> _activeTransfers = {};

  /// True if this session owns the transfer with [requestId] (for routing a
  /// notification Cancel tap to the right session).
  bool hasTransfer(String requestId) => _activeTransfers.containsKey(requestId);

  /// Native per-transfer progress notifications (set by the service). All
  /// transfer UI lives here — nothing crosses to the UI isolate.
  TransferNotifications? notifications;

  SessionState state = SessionState.connecting;
  final TerminalReplayBuffer replayBuffer = TerminalReplayBuffer();
  bool uiAttached = false;

  /// Callback to send events to the UI (set by the service).
  void Function(String data)? onSendToUi;

  /// Called when the session has ended and should be removed.
  void Function()? onSessionEnded;

  /// Pending auth prompt completer — waits for UI to respond.
  Completer<String>? _authCompleter;

  /// Queued auth prompts waiting for UI to attach.
  final List<_PendingAuthPrompt> _pendingAuthPrompts = [];

  // Stdout/stderr batching
  static const _batchDuration = Duration(milliseconds: 2);
  final _stdoutBuffer = BytesBuilder(copy: false);
  Timer? _stdoutFlushTimer;
  final _stderrBuffer = BytesBuilder(copy: false);
  Timer? _stderrFlushTimer;

  StreamSubscription? _ptyOutputSubscription;

  BackgroundSession({
    required this.sessionId,
    required this.displayName,
    required this.username,
    required this.port,
    required this.identities,
    this.connectionType = ConnectionType.iroh,
    this.kind = TabKind.terminal,
    this.endpointId,
    this.keysOnly = false,
    this.tmuxSession,
    this.hostKey,
    this.relayUrls = const [],
    this.extraRelayUrls = const [],
    this.sshHost,
    this.sshPort,
    DownloadStorage? downloadStorage,
    KnownHosts? knownHosts,
  }) : downloadStorage = downloadStorage ?? DownloadStorage(),
       knownHosts = knownHosts ?? KnownHosts.instance;

  ScrollSessionArchive? _archive;

  Future<void> connect() async {
    if (Platform.isAndroid && kind == TabKind.terminal && tmuxSession != null && _archive == null) {
      _archive = ScrollSessionArchive(
        ScrollSessionArchive.location(displayName, tmuxSession!),
        onError: () {
          ScrollDiag.event('SCROLL_ARCHIVE_WRITE_ERROR');
          _sendStatus('Не удалось записать архив Свитка.');
        },
      )..resize(_width, _height);
    }
    switch (connectionType) {
      case ConnectionType.iroh:
      case ConnectionType.ssh:
        await _connectSsh();
      case ConnectionType.local:
        if (kind == TabKind.files) {
          _connectLocalFiles();
        } else {
          _connectLocalShell();
        }
    }
  }

  Future<void> _connectSsh() async {
    state = SessionState.connecting;
    final connectHost =
        connectionType == ConnectionType.ssh ? sshHost! : 'localhost';
    final connectPort =
        connectionType == ConnectionType.ssh ? (sshPort ?? 22) : port;
    _sendStatus('Connecting to $connectHost:$connectPort...');

    final generation = ++_connectionGeneration;
    try {
      final tmux = tmuxSession;
      if (tmux != null && !RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(tmux)) {
        throw const FormatException('Укажите имя существующей сессии tmux.');
      }
      _sendStatus('Authenticating...');
      final client = await connectAuthenticatedSsh(
        host: connectHost,
        port: connectPort,
        username: username,
        identities: identities,
        keysOnly: keysOnly,
        onVerifyHostKey: keysOnly || connectionType == ConnectionType.ssh
            ? verifyHostKey
            : null,
        onPasswordRequest: () => _requestAuth('Password: ', echo: false),
        onUserInfoRequest: (request) async {
          if (request.prompts.isEmpty) return [];
          final responses = <String>[];
          for (final prompt in request.prompts) {
            final response =
                await _requestAuth(prompt.promptText, echo: prompt.echo);
            responses.add(response);
          }
          return responses;
        },
        onUserauthBanner: (banner) {
          final bytes = utf8.encode(banner.replaceAll('\n', '\r\n'));
          replayBuffer.write(bytes);
          _forwardOutput(bytes);
        },
        onClientCreated: (client) {
          if (generation != _connectionGeneration ||
              state == SessionState.disconnected) {
            throw StateError('Connection cancelled');
          }
          _client = client;
        },
      );
      if (generation != _connectionGeneration) {
        client.close();
        return;
      }
      _client = client;

      if (kind == TabKind.files) {
        // Open an SFTP channel over the same authenticated connection instead
        // of a shell. ShellReadyEvent doubles as the "fs ready" signal.
        _fs = SftpFs(await _client!.sftp());
        state = SessionState.connected;
        _sendShellReady();
      } else {
        final pty = SSHPtyConfig(width: _width, height: _height);
        final session = tmux == null
            ? await client.shell(pty: pty)
            : await client.execute("exec tmux attach-session -f ignore-size -t '=$tmux'", pty: pty);
        if (generation != _connectionGeneration) {
          session.close();
          return;
        }
        _session = session;
        session.resizeTerminal(_width, _height);

        state = SessionState.connected;
        _sendShellReady();

        _session!.stdout.listen((data) {
          if (generation != _connectionGeneration) return;
          _stdoutBuffer.add(data);
          _stdoutFlushTimer ??= Timer(_batchDuration, _flushStdout);
        });

        _session!.stderr.listen((data) {
          if (generation != _connectionGeneration) return;
          _stderrBuffer.add(data);
          _stderrFlushTimer ??= Timer(_batchDuration, _flushStderr);
        });

        if (tmux != null && _archive != null) {
          unawaited(_configureArchiveStatus(client, tmux, generation));
        }
        session.done.then((_) {
          if (generation != _connectionGeneration) return;
          _flushStdout();
          _flushStderr();
          final exitCode = session.exitCode;
          disconnect(reason: tmux != null && exitCode != null && exitCode != 0
              ? 'Не удалось присоединиться к tmux (код $exitCode).'
              : exitCode == null ? 'Соединение прервано.' : 'Сессия закрыта.');
        }, onError: (Object error, StackTrace stack) {
          if (generation != _connectionGeneration) return;
          unawaited(disconnect(reason: 'Соединение прервано.'));
        });
      }
    } catch (e) {
      if (generation != _connectionGeneration) return;
      _client?.close();
      _cancelHostKeyRequest();
      final errorMsg = '\r\nError: $e\r\n';
      final bytes = utf8.encode(errorMsg);
      replayBuffer.write(bytes);
      _forwardOutput(bytes);
      _sendError(e.toString());
      if (keysOnly) {
        await disconnect(reason: e.toString());
      } else {
        state = SessionState.disconnected;
      }
    }
  }

  // The archive uses the actual tmux status geometry, not a text heuristic.
  // Optional metadata must never delay PTY readiness.
  Future<void> _configureArchiveStatus(SSHClient client, String tmux, int generation) async {
    SSHSession? channel;
    var expired = false;
    try {
      channel = await client.execute(tmuxStatusCommand(tmux)).then((value) {
        if (expired) value.close();
        return value;
      }).timeout(const Duration(seconds: 5));
      final output = await channel.stdout.cast<List<int>>().transform(const Utf8Decoder()).join()
          .timeout(const Duration(seconds: 5));
      await channel.done.timeout(const Duration(seconds: 5));
      final fields = output.trim().split(RegExp(r'\s+'));
      if (channel.exitCode == 0 && fields.length == 2 &&
          generation == _connectionGeneration) {
        _archive?.configureTmuxStatus(fields[0], fields[1]);
      }
    } catch (_) {
      // Unknown geometry: keep the full frame and the complete raw recording.
    } finally {
      expired = true;
      channel?.close();
    }
  }

  /// Check the authenticated remote transport, not just the local session state.
  Future<bool>? _healthCheck;
  int? _healthGeneration;

  Future<bool> checkHealth() {
    if (state != SessionState.connected) return Future.value(false);
    if (connectionType == ConnectionType.local) return Future.value(true);
    final generation = _connectionGeneration;
    if (_healthGeneration == generation && _healthCheck != null) return _healthCheck!;
    _healthGeneration = generation;
    return _healthCheck = _checkSshHealth().whenComplete(() {
      if (_healthGeneration == generation) _healthCheck = null;
    });
  }

  Future<bool> _checkSshHealth() async {
    final client = _client;
    final generation = _connectionGeneration;
    try {
      if (client == null || client.isClosed) {
        throw StateError('SSH connection closed');
      }
      await client.ping().timeout(const Duration(seconds: 5));
      if (!client.isClosed) {
        return generation == _connectionGeneration &&
            state == SessionState.connected;
      }
    } catch (_) {
      // A missed SSH reply means this transport cannot be reused.
    }
    if (generation == _connectionGeneration &&
        state == SessionState.connected) {
      await disconnect(reason: 'Соединение прервано.');
    }
    return false;
  }

  @visibleForTesting
  void debugAttachSsh(SSHClient client) {
    _client = client;
    state = SessionState.connected;
  }

  @visibleForTesting
  Future<bool> verifyHostKey(String type, List<int> fingerprint) async {
    final pin = hostKey;
    if (pin != null && (type != 'ssh-ed25519' || utf8.decode(fingerprint) != pin)) {
      _sendError('Ключ SSH-хоста не совпадает с QR агента.');
      return false;
    }
    final generation = _connectionGeneration;
    final accepted = await knownHosts.verify(
      host: sshHost ?? "iroh-${endpointId!}",
      port: sshPort ?? 22,
      keyType: type,
      fingerprint: fingerprint,
      confirm: (challenge) async {
        if (generation != _connectionGeneration ||
            state == SessionState.disconnected) {
          return false;
        }
        if (pin != null) return true;
        final completer = Completer<bool>();
        _hostKeyCompleter = completer;
        _hostKeyRequest = HostKeyRequestEvent(
          sessionId: sessionId,
          requestId: 'host_key_${_hostKeyCounter++}',
          challenge: challenge,
        );
        if (uiAttached) onSendToUi?.call(_hostKeyRequest!.encode());
        final trusted = await completer.future;
        _hostKeyRequest = null;
        _hostKeyCompleter = null;
        return trusted && generation == _connectionGeneration;
      },
    ).catchError((Object error) {
      _sendError('Could not verify SSH host key: $error');
      return false;
    });
    return accepted &&
        generation == _connectionGeneration &&
        state != SessionState.disconnected;
  }

  void handleHostKeyResponse(HostKeyResponseCommand command) {
    if (command.sessionId == sessionId &&
        command.requestId == _hostKeyRequest?.requestId &&
        _hostKeyCompleter?.isCompleted == false) {
      _hostKeyCompleter!.complete(command.accepted);
    }
  }

  void _cancelHostKeyRequest() {
    _connectionGeneration++;
    if (_hostKeyCompleter?.isCompleted == false) {
      _hostKeyCompleter!.complete(false);
    }
    _hostKeyRequest = null;
  }

  void _connectLocalShell() {
    state = SessionState.connecting;
    _sendStatus('Starting local shell...');

    try {
      final shell = Platform.environment['SHELL'] ?? 'sh';
      _pty = Pty.start(shell, columns: 80, rows: 24);

      state = SessionState.connected;
      _sendShellReady();

      _ptyOutputSubscription = _pty!.output.listen((data) {
        _stdoutBuffer.add(data);
        _stdoutFlushTimer ??= Timer(_batchDuration, _flushStdout);
      });

      _pty!.exitCode.then((_) {
        disconnect(reason: 'Shell exited');
      });
    } catch (e) {
      final errorMsg = '\r\nError: $e\r\n';
      final bytes = utf8.encode(errorMsg);
      replayBuffer.write(bytes);
      _forwardOutput(bytes);
      state = SessionState.disconnected;
      _sendError(e.toString());
    }
  }

  void _connectLocalFiles() {
    state = SessionState.connecting;
    _sendStatus('Opening local files...');
    _fs = LocalFs();
    state = SessionState.connected;
    _sendShellReady();
  }

  /// Test-only: attach a fake [RemoteFs] and mark the session connected, so the
  /// SFTP/transfer orchestration ([handleSftp], notifications, publish, cancel)
  /// can be exercised without a real connection.
  @visibleForTesting
  void debugAttachFs(RemoteFs fs) {
    _fs = fs;
    state = SessionState.connected;
  }

  // =========================================================================
  // SFTP / file-manager command handling
  // =========================================================================

  /// Dispatch an SFTP command (routed here by the service) to [_fs] and stream
  /// results/progress/errors back to the UI, correlated by requestId.
  Future<void> handleSftp(ServiceCommand command) async {
    switch (command) {
      case SftpListCommand():
        await _sftpGuarded(command.requestId, () async {
          final entries = await _fs!.list(command.path);
          _sendSftp(SftpListResultEvent(
            sessionId: sessionId,
            requestId: command.requestId,
            entries: entries,
          ));
        });
      case SftpStatCommand():
        await _sftpGuarded(command.requestId, () async {
          final entry = await _fs!.stat(command.path);
          _sendSftp(SftpStatResultEvent(
            sessionId: sessionId,
            requestId: command.requestId,
            entry: entry,
          ));
        });
      case SftpMkdirCommand():
        await _sftpOk(command.requestId, () => _fs!.mkdir(command.path));
      case SftpRenameCommand():
        await _sftpOk(
            command.requestId, () => _fs!.rename(command.from, command.to));
      case SftpRemoveCommand():
        await _sftpOk(command.requestId,
            () => _fs!.remove(command.path, recursive: command.recursive));
      case SftpDownloadCommand():
        await _sftpDownload(command);
      case SftpUploadCommand():
        await _sftpUpload(command);
      case SftpInitialDirCommand():
        await _sftpGuarded(command.requestId, () async {
          final dir = await _fs!.initialDir();
          _sendSftp(
            SftpPathResultEvent(
              sessionId: sessionId,
              requestId: command.requestId,
              path: dir,
              navigationRoot: _fs is LocalFs
                  ? (_fs as LocalFs).navigationRoot
                  : null,
            ),
          );
        });
      case SftpCancelCommand():
        await cancelTransfer(command.requestId);
      default:
        break;
    }
  }

  Future<void> _sftpDownload(SftpDownloadCommand command) async {
    await _sftpGuarded(command.requestId, () async {
      final fs = _fs!;
      final file = command.publishName == null
          ? null
          : await downloadStorage.create(command.publishName!);
      // A tab can disconnect while storage is being allocated. No notification
      // (and thus no Cancel action) exists until registration below.
      if (_fs != fs) {
        await file?.delete();
        return;
      }
      final localPath = file?.path ?? command.localPath;
      _sftpTransfer(
        command.requestId,
        label: p.posix.basename(command.remotePath),
        isUpload: false,
        localPath: localPath,
        publishName: command.publishName,
        downloadFile: file,
        open: () => fs.download(command.remotePath, localPath),
      );
      _resolveTotal(
        command.requestId,
        () => _statSizeQuietly(command.remotePath),
      );
    });
  }

  /// Start an upload, first choosing a non-clobbering remote name: uploading a
  /// file whose name already exists in the target directory creates
  /// `name (1).ext`, `name (2).ext`, … rather than overwriting it. The
  /// notification label reflects the final name.
  ///
  /// Resolving the name needs an SFTP `listdir` round trip, so this awaits
  /// before registering the transfer — safe because a Cancel can only come from
  /// the transfer's notification, which doesn't exist until [_sftpTransfer] runs.
  Future<void> _sftpUpload(SftpUploadCommand command) async {
    final fs = _fs;
    if (fs == null) {
      _sendSftp(SftpErrorEvent(
        sessionId: sessionId,
        requestId: command.requestId,
        message: 'File manager not ready',
      ));
      return;
    }
    final remotePath = await resolveUploadTarget(
      dir: p.posix.dirname(command.remotePath),
      name: p.posix.basename(command.remotePath),
      join: fs.join,
      listNames: (dir) async => (await fs.list(dir)).map((e) => e.name).toList(),
    );
    _sftpTransfer(
      command.requestId,
      label: p.posix.basename(remotePath),
      isUpload: true,
      localPath: command.localPath,
      open: () => fs.upload(command.localPath, remotePath),
    );
    _resolveTotal(
        command.requestId, () => _fileLengthQuietly(command.localPath));
  }

  /// Abort an in-flight transfer (from the notification's Cancel action) and
  /// remove its notification. For a download the partial temp file is deleted.
  Future<void> cancelTransfer(String requestId) async {
    final info = _activeTransfers.remove(requestId);
    if (info == null) return;
    await info.sub.cancel();
    if (!info.isUpload) await _deleteDownload(info);
    await notifications?.cancel(requestId);
  }

  /// Abort every in-flight transfer (on disconnect/reconnect): cancel the
  /// subscription, drop any partial download temp file, and clear its notification.
  Future<void> _abortAllTransfers() async {
    for (final entry in _activeTransfers.entries.toList()) {
      await entry.value.sub.cancel();
      if (!entry.value.isUpload) await _deleteDownload(entry.value);
      await notifications?.cancel(entry.key);
    }
    _activeTransfers.clear();
  }

  /// Resolve a transfer's total size (for the notification %) without blocking
  /// its start. No-op if the transfer was already cancelled/finished.
  Future<void> _resolveTotal(
      String requestId, Future<int?> Function() get) async {
    final total = await get();
    final info = _activeTransfers[requestId];
    if (info != null && total != null) {
      info.total = total;
      _showProgress(requestId, info);
    }
  }

  Future<int?> _statSizeQuietly(String path) async {
    try {
      return (await _fs?.stat(path))?.size;
    } catch (_) {
      return null;
    }
  }

  Future<int?> _fileLengthQuietly(String path) async {
    try {
      return await File(path).length();
    } catch (_) {
      return null;
    }
  }

  void _sendSftp(ServiceEvent event) {
    if (onSendToUi != null) onSendToUi!(event.encode());
  }

  Future<void> _sftpGuarded(
      String requestId, Future<void> Function() op) async {
    if (_fs == null) {
      _sendSftp(SftpErrorEvent(
        sessionId: sessionId,
        requestId: requestId,
        message: 'File manager not ready',
      ));
      return;
    }
    try {
      await op();
    } catch (e) {
      _sendSftp(SftpErrorEvent(
        sessionId: sessionId,
        requestId: requestId,
        message: e.toString(),
      ));
    }
  }

  Future<void> _sftpOk(String requestId, Future<void> Function() op) async {
    await _sftpGuarded(requestId, () async {
      await op();
      _sendSftp(SftpOkEvent(sessionId: sessionId, requestId: requestId));
    });
  }

  void _sftpTransfer(
    String requestId, {
    required String label,
    required bool isUpload,
    required String localPath,
    String? publishName,
    DownloadFile? downloadFile,
    required Stream<int> Function() open,
  }) {
    if (_fs == null) {
      _sendSftp(SftpErrorEvent(
        sessionId: sessionId,
        requestId: requestId,
        message: 'File manager not ready',
      ));
      return;
    }
    final info = TransferInfo(
      label: label,
      isUpload: isUpload,
      localPath: localPath,
      publishName: publishName,
      downloadFile: downloadFile,
    );
    info.sub = open().listen(
      (transferred) {
        // Ignore late events after a cancel removed the transfer, so its
        // notification isn't re-created.
        if (!_activeTransfers.containsKey(requestId)) return;
        info.transferred = transferred;
        // Throttle notification refreshes — posting on every 256 KB chunk
        // floods the platform/main thread (NotificationManager.notify) and ANRs.
        final now = DateTime.now();
        if (now.difference(info.lastNotifAt) >=
            const Duration(milliseconds: 400)) {
          info.lastNotifAt = now;
          _showProgress(requestId, info);
        }
      },
      onError: (e) {
        _activeTransfers.remove(requestId);
        if (!isUpload) _deleteDownload(info);
        notifications?.show(
          requestId: requestId,
          title: label,
          text: 'Failed: $e',
          isUpload: isUpload,
          ongoing: false,
          showCancel: false,
        );
      },
      onDone: () {
        _activeTransfers.remove(requestId);
        _finishTransfer(requestId, info);
      },
      cancelOnError: true,
    );
    _activeTransfers[requestId] = info;
    _showProgress(requestId, info);
  }

  void _showProgress(String requestId, TransferInfo info) {
    notifications?.show(
      requestId: requestId,
      title: info.label,
      text: transferText(info.transferred, info.total),
      isUpload: info.isUpload,
      max: info.total ?? 0,
      progress: info.transferred,
      indeterminate: info.total == null,
      ongoing: true,
      showCancel: true,
    );
  }

  /// Finalize a completed transfer: publish a download to public Downloads,
  /// show the final notification, and tell the UI to refresh its listing.
  Future<void> _finishTransfer(String requestId, TransferInfo info) async {
    String resultText;
    String? openUri;
    if (info.isUpload) {
      resultText = 'Uploaded';
    } else if (info.publishName != null) {
      SavedDownload? saved;
      try {
        saved = await MediaStore.saveToDownloads(
          sourcePath: info.localPath,
          displayName: info.publishName!,
        );
      } catch (e) {
        final location = info.downloadFile?.localDisplayPath ?? info.localPath;
        final message =
            'Could not save to Downloads: $e. File kept at $location';
        await notifications?.show(
          requestId: requestId,
          title: info.label,
          text: message,
          isUpload: false,
          ongoing: false,
          showCancel: false,
        );
        _sendSftp(
          SftpErrorEvent(
            sessionId: sessionId,
            requestId: requestId,
            message: message,
          ),
        );
        return;
      }
      if (saved != null) {
        await _deleteDownload(info);
        resultText = 'Saved to ${saved.displayPath}';
        openUri = saved.uri; // tapping the finished notification opens the file
      } else {
        final location = info.downloadFile?.localDisplayPath ?? info.localPath;
        resultText = 'Saved to $location (public Downloads unavailable)';
      }
    } else {
      resultText = 'Saved';
    }
    await notifications?.show(
      requestId: requestId,
      title: info.label,
      text: resultText,
      isUpload: info.isUpload,
      ongoing: false,
      showCancel: false,
      openUri: openUri,
    );
    // Let the tab refresh its listing (e.g. show a just-uploaded file).
    _sendSftp(SftpDoneEvent(sessionId: sessionId, requestId: requestId));
  }

  Future<void> _deleteDownload(TransferInfo info) async {
    if (info.downloadFile != null) {
      await info.downloadFile!.delete();
    } else {
      await _deleteQuietly(info.localPath);
    }
  }

  Future<void> _deleteQuietly(String path) async {
    try {
      final f = File(path);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  void _flushStdout() {
    _stdoutFlushTimer = null;
    final bytes = _stdoutBuffer.takeBytes();
    _archive?.add(bytes);
    replayBuffer.write(bytes);
    _forwardOutput(bytes);
  }

  void _flushStderr() {
    _stderrFlushTimer = null;
    final bytes = _stderrBuffer.takeBytes();
    _archive?.add(bytes);
    replayBuffer.write(bytes);
    _forwardOutput(bytes);
  }

  void _forwardOutput(List<int> bytes) {
    if (uiAttached && onSendToUi != null) {
      final encoded = base64Encode(bytes);
      onSendToUi!('{"type":"output","sessionId":"$sessionId","data":"$encoded"}');
    }
  }

  void _sendStatus(String message) {
    final bytes = utf8.encode(keysOnly ? '\x1b[33m$message\x1b[0m\r\n' : '$message\r\n');
    replayBuffer.write(bytes);
    _forwardOutput(bytes);
  }

  void _sendError(String message) {
    if (onSendToUi != null) {
      onSendToUi!(ErrorEvent(
        sessionId: sessionId,
        message: message,
      ).encode());
    }
  }

  void _sendShellReady() {
    if (onSendToUi != null) {
      onSendToUi!(ShellReadyEvent(sessionId: sessionId).encode());
    }
  }

  Future<String> _requestAuth(String prompt, {required bool echo}) async {
    if (uiAttached && onSendToUi != null) {
      _authCompleter = Completer<String>();
      onSendToUi!(
        '{"type":"auth_prompt","sessionId":"$sessionId",'
        '"prompt":${jsonEncode(prompt)},"echo":$echo}',
      );
      return _authCompleter!.future;
    } else {
      // Queue the prompt until UI attaches
      final completer = Completer<String>();
      _pendingAuthPrompts.add(_PendingAuthPrompt(
        prompt: prompt,
        echo: echo,
        completer: completer,
      ));
      return completer.future;
    }
  }

  void handleAuthResponse(String response) {
    if (_authCompleter != null && !_authCompleter!.isCompleted) {
      _authCompleter!.complete(response);
      _authCompleter = null;
    }
  }

  bool handleInput(Uint8List data) {
    if (state != SessionState.connected) return false;
    if (connectionType == ConnectionType.local) {
      final pty = _pty;
      if (pty == null) return false;
      pty.write(data);
    } else {
      final session = _session;
      if (session == null || _client?.isClosed != false) return false;
      session.write(data);
    }
    return true;
  }

  bool _capturingHistory = false;
  String? _historyBuffer;

  /// A separate read-only SSH channel captures logical lines from the active
  /// tmux pane without entering copy-mode or writing to either terminal.
  Future<void> sendHistory(int request, {bool recent = false, int? start, int? end}) async {
    void send({String data = '', bool done = false, bool error = false}) {
      if (uiAttached) {
        onSendToUi?.call(HistoryChunkEvent(
          sessionId, request, data: data, done: done, error: error,
        ).encode());
      }
    }

    final client = _client;
    final target = tmuxSession;
    if (_capturingHistory || target == null || client == null ||
        state != SessionState.connected || !RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(target)) {
      send(done: true, error: true);
      return;
    }
    _capturingHistory = true;
    SSHSession? capture;
    var expired = false;
    try {
      String command;
      if (start == null) {
        command = historyCaptureCommand(target, recent: recent);
      } else {
        if (end == null) {
          final old = _historyBuffer;
          final buffer = 'scroll_${DateTime.now().microsecondsSinceEpoch}';
          _historyBuffer = buffer;
          command = "${old == null ? '' : 'tmux delete-buffer -b $old; '}tmux capture-pane -e -J -S - -b $buffer -t '=$target:' && ${historyPageCommand(buffer, start, null)}";
        } else {
          final buffer = _historyBuffer;
          if (buffer == null) throw StateError('history snapshot unavailable');
          command = historyPageCommand(buffer, start, end);
        }
      }
      capture = await client.execute(command).then((value) {
        if (expired) value.close();
        return value;
      }).timeout(const Duration(seconds: 5));
      var total = 0;
      await for (final data in capture.stdout.timeout(const Duration(seconds: 8))) {
        total += data.length;
        if (total > 4 * 1024 * 1024) throw const FormatException('history limit');
        for (var start = 0; start < data.length; start += 32768) {
          final end = (start + 32768).clamp(0, data.length);
          send(data: base64Encode(Uint8List.sublistView(data, start, end)));
        }
      }
      await capture.done.timeout(const Duration(seconds: 5));
      send(done: true, error: capture.exitCode != 0);
    } catch (_) {
      send(done: true, error: true);
    } finally {
      expired = true;
      capture?.close();
      _capturingHistory = false;
    }
  }

  void handleResize(int width, int height) {
    _width = width;
    _height = height;
    _archive?.resize(width, height);
    if (connectionType == ConnectionType.local) {
      _pty?.resize(height, width);
    } else {
      _session?.resizeTerminal(width, height);
    }
  }

  void onAttach() {
    uiAttached = true;
    // Repeat an unanswered prompt: the first event may precede the tab mount.
    if (_hostKeyRequest != null) onSendToUi?.call(_hostKeyRequest!.encode());

    if (state == SessionState.connected) {
      if (keysOnly && tmuxSession != null) {
        unawaited(_confirmAttachedShell());
      } else {
        _sendShellReady();
      }
    }

    // Send any pending auth prompts
    if (_pendingAuthPrompts.isNotEmpty && onSendToUi != null) {
      final pending = _pendingAuthPrompts.removeAt(0);
      _authCompleter = pending.completer;
      onSendToUi!(
        '{"type":"auth_prompt","sessionId":"$sessionId",'
        '"prompt":${jsonEncode(pending.prompt)},"echo":${pending.echo}}',
      );
    }
  }

  Future<void> _confirmAttachedShell() async {
    final generation = _connectionGeneration;
    try {
      if (await checkHealth() && uiAttached &&
          generation == _connectionGeneration && state == SessionState.connected) {
        _sendShellReady();
      }
    } catch (_) {
      if (generation == _connectionGeneration) _sendError('SSH connection closed');
    }
  }

  void onDetach() {
    uiAttached = false;
  }

  Future<void> reconnect() async {
    if (_closing != null) throw StateError('Connection closing');
    state = SessionState.connecting;
    _cancelHostKeyRequest();
    // Clean up old connection
    _ptyOutputSubscription?.cancel();
    _ptyOutputSubscription = null;
    _pty?.kill();
    _pty = null;
    await _abortAllTransfers();
    await _fs?.close();
    _fs = null;
    _session?.close();
    _client?.close();
    _session = null;
    _client = null;
    _stdoutFlushTimer?.cancel();
    _stderrFlushTimer?.cancel();
    if (_stdoutBuffer.length > 0) _flushStdout();
    if (_stderrBuffer.length > 0) _flushStderr();
    _archive?.flush();
    _archive?.configureTmuxStatus('off', 'bottom');
    if (_authCompleter?.isCompleted == false) _authCompleter!.complete('');
    _authCompleter = null;
    for (final pending in _pendingAuthPrompts) {
      pending.completer.complete('');
    }
    _pendingAuthPrompts.clear();

    if (connectionType == ConnectionType.iroh) {
      // Clean up old iroh tunnel
      try {
        await disconnectIroh(port: port);
      } catch (_) {}

      // Establish new iroh tunnel
      _sendStatus('Reconnecting...');
      port = await connectIroh(
        endpointId: endpointId!,
        relayUrls: relayUrls,
        extraRelayUrls: extraRelayUrls,
      );
    } else {
      _sendStatus('Reconnecting...');
    }

    // Start connection
    await connect();
  }

  Future<void>? _closing;

  Future<void> disconnect({String reason = 'Disconnected'}) =>
      _closing ??= _disconnect(reason);

  Future<void> _disconnect(String reason) async {
    _cancelHostKeyRequest();
    state = SessionState.disconnected;
    _stdoutFlushTimer?.cancel();
    _stderrFlushTimer?.cancel();
    if (_stdoutBuffer.length > 0) _flushStdout();
    if (_stderrBuffer.length > 0) _flushStderr();
    final archive = _archive;
    _archive = null;
    final archiveClose = archive?.close();
    _ptyOutputSubscription?.cancel();
    _ptyOutputSubscription = null;
    _pty?.kill();
    _pty = null;
    await _abortAllTransfers();
    await _fs?.close();
    _fs = null;
    _session?.close();
    _client?.close();
    if (connectionType == ConnectionType.iroh) {
      try {
        await disconnectIroh(port: port);
      } catch (_) {
        // Port may already be cleaned up
      }
    }
    if (uiAttached && onSendToUi != null) {
      onSendToUi!(
        '{"type":"disconnected","sessionId":"$sessionId",'
        '"reason":${jsonEncode(reason)}}',
      );
    }
    // Complete any pending auth with empty string to unblock
    if (_authCompleter?.isCompleted == false) _authCompleter!.complete('');
    _authCompleter = null;
    for (final pending in _pendingAuthPrompts) {
      pending.completer.complete('');
    }
    _pendingAuthPrompts.clear();
    if (archiveClose != null) await archiveClose;
    onSessionEnded?.call();
  }
}

class _PendingAuthPrompt {
  final String prompt;
  final bool echo;
  final Completer<String> completer;

  _PendingAuthPrompt({
    required this.prompt,
    required this.echo,
    required this.completer,
  });
}

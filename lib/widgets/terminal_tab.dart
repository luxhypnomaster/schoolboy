import 'package:iroh_ssh_app/services/scroll_diag.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io' show File, Platform;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dartssh2/dartssh2.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:flutter_pty/flutter_pty.dart';
import 'package:iroh_ssh_app/models/connection_type.dart';
import 'package:iroh_ssh_app/models/ssh_session_info.dart';
import 'package:iroh_ssh_app/services/key_storage.dart';
import 'package:iroh_ssh_app/scroll/ansi_palette.dart';
import 'package:iroh_ssh_app/services/identity_selection.dart';
import 'package:iroh_ssh_app/services/known_hosts.dart';
import 'package:iroh_ssh_app/widgets/host_key_dialog.dart';
import 'package:iroh_ssh_app/services/session_messages.dart';
import 'package:iroh_ssh_app/services/ssh_authentication.dart';
import 'package:iroh_ssh_app/src/rust/api/simple.dart';
import 'package:iroh_ssh_app/widgets/session_tab_controller.dart';
import 'package:iroh_ssh_app/widgets/terminal_pane.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:xterm/xterm.dart';

class TerminalTab extends StatefulWidget {
  final SshSessionInfo session;
  final VoidCallback onDisconnected;
  final double fontSize;
  final String themeName;
  final ValueChanged<bool>? onScalingChanged;
  final ValueChanged<double>? onVerticalScrollDelta;

  @visibleForTesting
  final bool connectOnInit;
  final Widget Function(BuildContext, Terminal, Widget)? scrollBuilder;
  final VoidCallback? onShellReady;
  final VoidCallback? onScrollOutput;
  final ValueChanged<String>? onConnectionError;
  final ValueChanged<String>? onConnectionClosed;


  const TerminalTab({
    super.key,
    required this.session,
    required this.onDisconnected,
    this.fontSize = 14.0,
    this.themeName = 'default',
    this.connectOnInit = true,
    this.scrollBuilder,
    this.onShellReady,
    this.onScrollOutput,
    this.onConnectionError,
    this.onConnectionClosed,
    this.onScalingChanged,
    this.onVerticalScrollDelta,
  });

  @override
  State<TerminalTab> createState() => TerminalTabState();
}

class TerminalTabState extends State<TerminalTab>
    with AutomaticKeepAliveClientMixin
    implements SessionTabController {
  static final bool _isAndroid = Platform.isAndroid;

  static Future<void> _showToast(String message) async {
    if (!_isAndroid) return;
    await Fluttertoast.showToast(msg: message);
  }

  late final _terminal = Terminal(maxLines: widget.scrollBuilder == null ? 10000 : 32768);
  final _paneKey = GlobalKey<TerminalPaneState>();
  bool _connected = false;
  bool _authFailed = false;
  bool _shellReady = false;
  late double _fontSize;

  // --- IPC mode (Android) ---
  void Function(Object)? _serviceDataCallback;
  final String _uiOwner = '${DateTime.now().microsecondsSinceEpoch}-${identityHashCode(Object())}';
  void _sendOwned(ServiceCommand command) {
    FlutterForegroundTask.sendDataToTask(jsonEncode({
      ...command.toJson(), 'uiOwner': _uiOwner,
    }));
  }
  final _ownership = Completer<void>();
  Future<void> get ownershipConfirmed => _ownership.future;
  String? _lastHostKeyRequest;
  Completer<String>? _ipcAuthCompleter;
  StringBuffer _ipcAuthBuffer = StringBuffer();
  bool _ipcAuthEcho = true;
  bool _replayReceived = false;
  // A reattached tab must not accept chunks from the previous owner.
  int _historyRequest = DateTime.now().microsecondsSinceEpoch;
  Completer<String>? _historyWaiting;
  BytesBuilder? _historyBytes;

  final _scrollPalette = ScrollAnsiPalette();
  DateTime? lastOutputAt;
  Timer? _healthTimer;
  int _healthSequence = 0;
  int _lastHealthAck = 0;

  void _reportUnhealthy() {
    if (!mounted || !_shellReady) return;
    _shellReady = false;
    setState(() => _connected = false);
    widget.onConnectionClosed?.call('Соединение прервано.');
  }

  void _checkHealth() {
    if (!mounted || !ownsShell) return;
    if (_healthSequence - _lastHealthAck >= 2) {
      _reportUnhealthy();
      return;
    }
    FlutterForegroundTask.sendDataToTask(jsonEncode({
      'type': 'scroll_health', 'sessionId': widget.session.sessionId,
      'uiOwner': _uiOwner, 'sequence': ++_healthSequence,
    }));
  }
  bool get historyBusy => _historyWaiting != null;
  bool get ownsShell => _ownership.isCompleted && _shellReady && _connected;
  bool get bracketedPasteMode => _terminal.bracketedPasteMode;
  Completer<({bool accepted, bool retryable})>? _draftAck;
  String? _draftRequest;
  int _draftPart = 0;
  List<int>? _draftMuxBytes;
  Completer<void>? _draftMuxAccepted;

  /// Prepare the exact xterm paste + Enter bytes, then stage in bounded IPC
  /// chunks. The service writes them once, only after the complete draft.
  Future<void> submitScrollDraft(String text) async {
    if (!ownsShell || _draftRequest != null || _terminal.onOutput == null) {
      throw const ScrollDraftNotSent(waitForReady: true);
    }
    final payload = StringBuffer();
    final output = _terminal.onOutput;
    _terminal.onOutput = payload.write;
    try {
      _terminal.paste(text);
      if (!_terminal.keyInput(TerminalKey.enter)) throw StateError('Enter недоступен.');
    } finally {
      _terminal.onOutput = output;
    }
    final bytes = utf8.encode(payload.toString());
    final request = _draftRequest = '$_uiOwner-${DateTime.now().microsecondsSinceEpoch}';
    try {
      // Pass through the existing ZMODEM mux gate. It suppresses terminal
      // writes during a file transfer, so a draft cannot corrupt that stream.
      _draftMuxBytes = bytes;
      final muxAccepted = _draftMuxAccepted = Completer<void>();
      _zmodemMux?.terminalWrite(payload.toString());
      await muxAccepted.future.timeout(const Duration(seconds: 2), onTimeout: () {
        throw const ScrollDraftNotSent(waitForReady: false);
      });
      for (var start = 0, part = 0; start < bytes.length; start += 32768, part++) {
        final end = (start + 32768).clamp(0, bytes.length);
        _draftPart = part;
        final ack = _draftAck = Completer<({bool accepted, bool retryable})>();
        _sendOwned(InputCommand(sessionId: widget.session.sessionId,
          dataBase64: base64Encode(bytes.sublist(start, end)),
          request: request, part: part, last: end == bytes.length));
        final receipt = await ack.future.timeout(const Duration(seconds: 10));
        if (!receipt.accepted) {
          if (receipt.retryable) throw const ScrollDraftNotSent(waitForReady: true);
          throw StateError('SSH-сервис отклонил поручение.');
        }
      }
    } finally {
      _draftAck = null;
      _draftRequest = null;
      _draftMuxBytes = null;
      _draftMuxAccepted = null;
    }
  }

  Future<String> captureHistory({bool recent = false, int? start, int? end}) async {
    if (!_isAndroid || !ownsShell || _historyWaiting != null) {
      throw StateError('История tmux недоступна.');
    }
    final result = Completer<String>();
    _historyWaiting = result;
    _historyBytes = BytesBuilder(copy: false);
    _sendOwned(HistoryCommand(
      widget.session.sessionId, ++_historyRequest, recent: recent, start: start, end: end,
    ));
    try {
      return await result.future.timeout(const Duration(seconds: 20));
    } finally {
      _historyWaiting = null;
      _historyBytes = null;
    }
  }

  // --- Direct mode (non-Android) ---
  SSHClient? _client;
  SSHSession? _session;
  Pty? _pty;
  Completer<String>? _inputCompleter;
  StringBuffer _inputBuffer = StringBuffer();
  bool _inputEcho = true;
  static const _batchDuration = Duration(milliseconds: 2);
  final _stderrBuffer = BytesBuilder(copy: false);
  Timer? _stderrFlushTimer;

  // --- ZMODEM ---
  ZModemMux? _zmodemMux;

  @visibleForTesting
  Future<String?> Function()? directoryPickerOverride;

  // --- IPC mode ZMODEM adapters ---
  StreamController<Uint8List>? _ipcStdoutController;
  StreamController<List<int>>? _ipcStdinController;

  bool get connected => _connected;

  @override
  bool get shellReady => _shellReady;

  @override
  void requestFocus() {
    _paneKey.currentState?.requestFocus();
  }

  @override
  void disableFocus() {
    _paneKey.currentState?.disableFocus();
  }

  @override
  void enableFocus() {
    _paneKey.currentState?.enableFocus();
  }

  // The terminal doesn't consume the system back button.
  @override
  bool handleBack() => false;

  Future<ui.Image?> captureImage({double pixelRatio = 1.0}) {
    return _paneKey.currentState?.captureImage(pixelRatio: pixelRatio) ??
        Future.value(null);
  }

  int get terminalViewHeight => _terminal.viewHeight;

  double get cursorVerticalFraction {
    final viewHeight = _terminal.viewHeight;
    if (viewHeight <= 0) return 0.0;
    return _terminal.buffer.cursorY / viewHeight;
  }

  double get cursorHorizontalFraction {
    final viewWidth = _terminal.viewWidth;
    if (viewWidth <= 0) return 0.0;
    return _terminal.buffer.cursorX / viewWidth;
  }

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _fontSize = widget.fontSize;
    if (widget.connectOnInit) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_isAndroid) {
          _attachToService();
        } else {
          _connectDirect();
        }
      });
    }
  }

  @override
  void didUpdateWidget(TerminalTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.fontSize != oldWidget.fontSize) {
      _fontSize = widget.fontSize;
    }
  }

  // =========================================================================
  // IPC mode (Android) — thin client that talks to the background service
  // =========================================================================

  void _attachToService() {
    _serviceDataCallback = _onServiceData;
    FlutterForegroundTask.addTaskDataCallback(_serviceDataCallback!);

    // Set up ZMODEM stream adapters for IPC mode
    _ipcStdoutController = StreamController<Uint8List>();
    _ipcStdinController = StreamController<List<int>>();
    _ipcStdinController!.stream.listen((data) {
      final draft = _draftMuxBytes;
      if (draft != null && listEquals(draft, data) && _draftMuxAccepted?.isCompleted == false) {
        _draftMuxBytes = null;
        _draftMuxAccepted!.complete();
        return;
      }
      _sendOwned(InputCommand(
        sessionId: widget.session.sessionId,
        dataBase64: base64Encode(data),
      ));
    });

    _zmodemMux = ZModemMux(
      stdin: _ipcStdinController!.sink,
      stdout: _ipcStdoutController!.stream,
    );
    _zmodemMux!.onTerminalInput = widget.scrollBuilder == null
        ? _terminal.write
        : (text) => _terminal.write(_scrollPalette.push(text));
    _zmodemMux!.onFileOffer = _handleZModemFileOffer;

    _terminal.onOutput = _handleIpcTerminalInput;
    _terminal.onResize = (width, height, pixelWidth, pixelHeight) {
      _sendOwned(ResizeCommand(
        sessionId: widget.session.sessionId,
        width: width,
        height: height,
      ));
    };

    if (widget.scrollBuilder != null) {
      _healthTimer = Timer.periodic(const Duration(seconds: 10), (_) => _checkHealth());
    }
    // Request replay + live output
    _sendOwned(AttachCommand(sessionId: widget.session.sessionId));
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted && !_ownership.isCompleted) {
        _sendOwned(AttachCommand(sessionId: widget.session.sessionId));
      }
    });
    Future<void>.delayed(const Duration(seconds: 8), () {
      if (mounted && !_ownership.isCompleted) {
        setState(() => _authFailed = true);
        widget.onConnectionError?.call('Нет подтверждения подключения к SSH-сервису');
      }
    });
  }

  void _onServiceData(Object data) {
    if (data is! String) return;
    try {
      final envelope = jsonDecode(data) as Map<String, dynamic>;
      if (envelope['type'] == 'scroll_health_ack') {
        if (envelope['sessionId'] == widget.session.sessionId &&
            envelope['uiOwner'] == _uiOwner && envelope['sequence'] == _healthSequence) {
          _lastHealthAck = _healthSequence;
          if (envelope['ready'] != true) _reportUnhealthy();
        }
        return;
      }
      if (envelope['type'] == 'draft_ack') {
        if (envelope['sessionId'] == widget.session.sessionId &&
            envelope['uiOwner'] == _uiOwner && envelope['request'] == _draftRequest &&
            envelope['part'] == _draftPart && _draftAck?.isCompleted == false) {
          _draftAck!.complete((accepted: envelope['accepted'] == true,
              retryable: envelope['retryable'] == true));
        }
        return;
      }
      if (envelope['type'] == 'ui_owner_ack') {
        if (envelope['sessionId'] == widget.session.sessionId &&
            envelope['uiOwner'] == _uiOwner && mounted) {
          final first = !_ownership.isCompleted;
          if (first) _ownership.complete();
          setState(() => _connected = true);
          if (first && _shellReady && widget.scrollBuilder != null) widget.onShellReady?.call();
        }
        return;
      }
      final event = ServiceEvent.decode(data);
      switch (event) {
        case OutputEvent() when event.sessionId == widget.session.sessionId:
          lastOutputAt = DateTime.now();
          widget.onScrollOutput?.call();
          final bytes = base64Decode(event.dataBase64);
          _ipcStdoutController?.add(Uint8List.fromList(bytes));
        case ReplayEvent() when event.sessionId == widget.session.sessionId:
          ScrollDiag.event('REPLAY_RECEIVE', event.dataBase64.length);
          if (!_replayReceived) {
            _replayReceived = true;
            lastOutputAt = DateTime.now();
            final bytes = base64Decode(event.dataBase64);
            _ipcStdoutController?.add(Uint8List.fromList(bytes));
          }
        case HistoryChunkEvent() when event.sessionId == widget.session.sessionId &&
            event.request == _historyRequest && _historyWaiting?.isCompleted == false:
          final bytes = _historyBytes!;
          if (event.data.isNotEmpty) bytes.add(base64Decode(event.data));
          if (event.done) {
            if (event.error) {
              _historyWaiting!.completeError(StateError('Ошибка чтения истории tmux.'));
            } else {
              _historyWaiting!.complete(utf8.decode(bytes.takeBytes(), allowMalformed: true));
            }
          }
        case HostKeyRequestEvent()
            when event.sessionId == widget.session.sessionId:
          _handleHostKeyRequest(event);
        case AuthPromptEvent()
            when event.sessionId == widget.session.sessionId:
          _handleIpcAuthPrompt(event.prompt, event.echo);
        case DisconnectedEvent()
            when event.sessionId == widget.session.sessionId:
          _shellReady = false;
          _connected = false;
          _terminal.write('\r\nDisconnected: ${event.reason}\r\n');
          widget.onConnectionClosed?.call(event.reason);
        // SessionsScreen owns Android disconnect events.
        case StatusEvent() when event.sessionId == widget.session.sessionId:
          _terminal.write('\x1b[33m${event.message}\x1b[0m\r\n');
        case ErrorEvent() when event.sessionId == widget.session.sessionId:
          _shellReady = false;
          _connected = false;
          _terminal.write('\r\nError: ${event.message}\r\n');
          widget.onConnectionError?.call(event.message);
          if (mounted) {
            setState(() => _authFailed = true);
          }
        case ShellReadyEvent()
            when event.sessionId == widget.session.sessionId:
          ScrollDiag.event('TERMINAL_READY');
          _shellReady = true;
          if (mounted) setState(() => _connected = true);
          if (_ownership.isCompleted || widget.scrollBuilder == null) widget.onShellReady?.call();
        default:
          break;
      }
    } catch (_) { ScrollDiag.event('TERMINAL_EVENT_ERROR'); }
  }

  void _handleIpcTerminalInput(String data) {
    // Handle auth prompt input
    if (_ipcAuthCompleter != null && !_ipcAuthCompleter!.isCompleted) {
      for (final char in data.codeUnits) {
        if (char == 13 || char == 10) {
          _terminal.write('\r\n');
          _ipcAuthCompleter!.complete(_ipcAuthBuffer.toString());
          _ipcAuthCompleter = null;
        } else if (char == 127 || char == 8) {
          if (_ipcAuthBuffer.isNotEmpty) {
            final s = _ipcAuthBuffer.toString();
            _ipcAuthBuffer = StringBuffer(s.substring(0, s.length - 1));
            if (_ipcAuthEcho) {
              _terminal.write('\b \b');
            }
          }
        } else {
          _ipcAuthBuffer.writeCharCode(char);
          if (_ipcAuthEcho) {
            _terminal.write(String.fromCharCode(char));
          }
        }
      }
      return;
    }

    // Apply modifier keys and send to service
    final paneState = _paneKey.currentState;
    String toSend = data;
    if (paneState != null &&
        (paneState.ctrlActive ||
            paneState.altActive ||
            paneState.shiftActive)) {
      toSend = paneState.applyModifiers(data);
      paneState.clearModifiers();
    }

    _zmodemMux?.terminalWrite(toSend);
  }

  void _handleIpcAuthPrompt(String prompt, bool echo) {
    _terminal.write(prompt);
    _ipcAuthCompleter = Completer<String>();
    _ipcAuthBuffer = StringBuffer();
    _ipcAuthEcho = echo;
    _ipcAuthCompleter!.future.then((response) {
      FlutterForegroundTask.sendDataToTask(AuthResponseCommand(
        sessionId: widget.session.sessionId,
        response: response,
      ).encode());
    });
  }

  void _detachFromService() {
    _zmodemMux = null;
    _ipcStdoutController?.close();
    _ipcStdoutController = null;
    _ipcStdinController?.close();
    _ipcStdinController = null;
    if (_serviceDataCallback != null) {
      FlutterForegroundTask.removeTaskDataCallback(_serviceDataCallback!);
      _serviceDataCallback = null;
    }
    _sendOwned(DetachCommand(sessionId: widget.session.sessionId));
  }

  // =========================================================================
  // Direct mode (non-Android)
  // =========================================================================

  Future<void> _handleHostKeyRequest(HostKeyRequestEvent event) async {
    if (!mounted || _lastHostKeyRequest == event.requestId) return;
    _lastHostKeyRequest = event.requestId;
    final accepted = await confirmHostKey(context, event.challenge);
    FlutterForegroundTask.sendDataToTask(
      HostKeyResponseCommand(
        sessionId: event.sessionId,
        requestId: event.requestId,
        accepted: mounted && accepted,
      ).encode(),
    );
  }

  Future<bool> _verifyHostKey(String type, List<int> fingerprint) =>
      KnownHosts.instance.verify(
        host: widget.session.host,
        port: widget.session.port,
        keyType: type,
        fingerprint: fingerprint,
        confirm: (challenge) async {
          if (!mounted) return false;
          final accepted = await confirmHostKey(context, challenge);
          return mounted && accepted;
        },
      ).catchError((Object error) {
        _terminal.write('\r\nCould not verify SSH host key: $error\r\n');
        return false;
      });

  void _connectDirect() {
    switch (widget.session.connectionType) {
      case ConnectionType.iroh:
      case ConnectionType.ssh:
        _connectSshDirect();
      case ConnectionType.local:
        _connectLocalShellDirect();
    }
  }

  Future<String> _readLineFromTerminal({bool echo = true}) {
    _inputCompleter = Completer<String>();
    _inputBuffer = StringBuffer();
    _inputEcho = echo;
    return _inputCompleter!.future;
  }

  void _handleDirectTerminalInput(String data) {
    if (_inputCompleter != null && !_inputCompleter!.isCompleted) {
      for (final char in data.codeUnits) {
        if (char == 13 || char == 10) {
          _terminal.write('\r\n');
          _inputCompleter!.complete(_inputBuffer.toString());
          _inputCompleter = null;
        } else if (char == 127 || char == 8) {
          if (_inputBuffer.isNotEmpty) {
            final s = _inputBuffer.toString();
            _inputBuffer = StringBuffer(s.substring(0, s.length - 1));
            if (_inputEcho) {
              _terminal.write('\b \b');
            }
          }
        } else {
          _inputBuffer.writeCharCode(char);
          if (_inputEcho) {
            _terminal.write(String.fromCharCode(char));
          }
        }
      }
      return;
    }

    final paneState = _paneKey.currentState;
    if (paneState != null &&
        (paneState.ctrlActive ||
            paneState.altActive ||
            paneState.shiftActive)) {
      final modified = paneState.applyModifiers(data);
      paneState.clearModifiers();
      _zmodemMux?.terminalWrite(modified);
      return;
    }

    _zmodemMux?.terminalWrite(data);
  }

  void _handleLocalShellTerminalInput(String data) {
    final paneState = _paneKey.currentState;
    String toSend = data;
    if (paneState != null &&
        (paneState.ctrlActive ||
            paneState.altActive ||
            paneState.shiftActive)) {
      toSend = paneState.applyModifiers(data);
      paneState.clearModifiers();
    }

    _zmodemMux?.terminalWrite(toSend);
  }

  void _flushStderr() {
    _stderrFlushTimer = null;
    final bytes = _stderrBuffer.takeBytes();
    _terminal.write(utf8.decode(bytes, allowMalformed: true));
  }

  // =========================================================================
  // ZMODEM file transfer
  // =========================================================================

  void _handleZModemFileOffer(ZModemOffer offer) async {
    _showToast('File offered: ${offer.info.pathname}');

    final outputDir = directoryPickerOverride != null
        ? await directoryPickerOverride!()
        : await FilePicker.getDirectoryPath(
            initialDirectory: (await getDownloadsDirectory())?.path,
          );

    if (outputDir == null) {
      offer.skip();
      return;
    }

    final file = File(path.join(outputDir, offer.info.pathname));

    _showToast('Downloading: ${offer.info.pathname}');

    void updateProgress(int received) {
      final length = offer.info.length;
      if (length != null) {
        _terminal.write('\r');
        _terminal.write('\x1b[K');
        _terminal.write('${offer.info.pathname}: ');
        _terminal.write((received / length * 100).toStringAsFixed(1));
        _terminal.write('%');
      }
    }

    await offer
        .accept(0)
        .cast<List<int>>()
        .transform(_WithProgress(onProgress: updateProgress))
        .pipe(file.openWrite());

    _terminal.write('\r\n');
    _terminal.write('Received ${offer.info.pathname}');
    _terminal.write('\r\n');

    _showToast('Received: ${offer.info.pathname}');
  }

  Future<void> _connectSshDirect() async {
    _terminal.onOutput = _handleDirectTerminalInput;

    try {
      _terminal.write(
          'Connecting to ${widget.session.host}:${widget.session.port}...\r\n');

      final keys = await KeyStorage.instance.listKeys();
      final identities = resolveIdentities(
        widget.session.keyNames.map(localIdentityId).toList(),
        keys,
        const [],
      );

      _terminal.write('Authenticating...\r\n');
      _client = await connectAuthenticatedSsh(
        host: widget.session.host,
        port: widget.session.port,
        username: widget.session.username,
        identities: identities,
        // Iroh authenticates its endpoint; direct SSH needs a pinned host key.
        onVerifyHostKey: widget.session.connectionType == ConnectionType.ssh
            ? _verifyHostKey
            : null,
        onPasswordRequest: () async {
          _terminal.write('Password: ');
          return await _readLineFromTerminal(echo: false);
        },
        onUserInfoRequest: (request) async {
          if (request.prompts.isEmpty) {
            return [];
          }
          final responses = <String>[];
          for (final prompt in request.prompts) {
            _terminal.write(prompt.promptText);
            final response =
                await _readLineFromTerminal(echo: prompt.echo);
            responses.add(response);
          }
          return responses;
        },
        onUserauthBanner: (banner) {
          _terminal.write(banner.replaceAll('\n', '\r\n'));
        },
        onClientCreated: (client) {
          if (!mounted) throw StateError('Connection cancelled');
          _client = client;
        },
      );

      _session = await _client!.shell(
        pty: SSHPtyConfig(
          width: _terminal.viewWidth,
          height: _terminal.viewHeight,
        ),
      );

      _terminal.buffer.clear();
      _terminal.buffer.setCursor(0, 0);

      _zmodemMux = ZModemMux(stdin: _session!.stdin, stdout: _session!.stdout);
      _zmodemMux!.onTerminalInput = _terminal.write;
      _zmodemMux!.onFileOffer = _handleZModemFileOffer;

      _session!.stderr.listen((data) {
        _stderrBuffer.add(data);
        _stderrFlushTimer ??= Timer(_batchDuration, _flushStderr);
      });

      _terminal.onResize = (width, height, pixelWidth, pixelHeight) {
        _session?.resizeTerminal(width, height);
      };

      _session!.done.then((_) {
        if (mounted) {
          _disconnectDirect();
        }
      });

      setState(() {
        _connected = true;
        _shellReady = true;
      });
    } catch (e) {
      _terminal.write('\r\nError: $e\r\n');
      if (mounted) {
        setState(() => _authFailed = true);
      }
    }
  }

  void _connectLocalShellDirect() {
    _terminal.onOutput = _handleLocalShellTerminalInput;

    try {
      _terminal.write('Starting local shell...\r\n');

      final shell = Platform.environment['SHELL'] ?? 'sh';
      _pty = Pty.start(
        shell,
        columns: _terminal.viewWidth,
        rows: _terminal.viewHeight,
      );

      _terminal.buffer.clear();
      _terminal.buffer.setCursor(0, 0);

      _zmodemMux = ZModemMux(
        stdin: _PtySinkAdapter(_pty!),
        stdout: _pty!.output,
      );
      _zmodemMux!.onTerminalInput = _terminal.write;
      _zmodemMux!.onFileOffer = _handleZModemFileOffer;

      _terminal.onResize = (width, height, pixelWidth, pixelHeight) {
        _pty?.resize(height, width);
      };

      _pty!.exitCode.then((_) {
        if (mounted) {
          _disconnectDirect();
        }
      });

      setState(() {
        _connected = true;
        _shellReady = true;
      });
    } catch (e) {
      _terminal.write('\r\nError: $e\r\n');
      if (mounted) {
        setState(() => _authFailed = true);
      }
    }
  }

  Future<void> retry() async {
    setState(() => _authFailed = false);
    if (_isAndroid) {
      _terminal.write('\r\n');
      FlutterForegroundTask.sendDataToTask(ReconnectCommand(
        sessionId: widget.session.sessionId,
      ).encode());
    } else {
      _cleanupDirectConnection();
      _terminal.write('\r\n');
      _connectDirect();
    }
  }

  void _cleanupDirectConnection() {
    _zmodemMux = null;
    _pty?.kill();
    _pty = null;
    _client?.close();
    _client = null;
    _session = null;
  }

  Future<void> disconnect() async {
    if (_isAndroid) {
      _detachFromService();
    } else {
      await _disconnectDirect();
    }
  }

  Future<void> _disconnectDirect() async {
    _pty?.kill();
    _pty = null;
    _session?.close();
    _client?.close();
    if (widget.session.connectionType == ConnectionType.iroh) {
      await disconnectIroh(port: widget.session.port);
    }
    if (mounted) {
      widget.onDisconnected();
    }
  }

  @override
  void dispose() {
    _zmodemMux = null;
    _healthTimer?.cancel();
    if (_isAndroid) {
      if (_draftAck?.isCompleted == false) _draftAck!.complete((accepted: false, retryable: false));
      _ipcStdoutController?.close();
      _ipcStdoutController = null;
      _ipcStdinController?.close();
      _ipcStdinController = null;
      // Detach from service (don't disconnect — session keeps running)
      if (_serviceDataCallback != null) {
        FlutterForegroundTask.removeTaskDataCallback(_serviceDataCallback!);
        _serviceDataCallback = null;
      }
      // Send detach so the service knows we're not listening
      _sendOwned(DetachCommand(sessionId: widget.session.sessionId));
    } else {
      _stderrFlushTimer?.cancel();
      _pty?.kill();
      _session?.close();
      _client?.close();
      if (widget.connectOnInit && widget.session.connectionType == ConnectionType.iroh) {
        disconnectIroh(port: widget.session.port);
      }
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final mediaQuery = MediaQuery.of(context);
    final keyboardHeight = mediaQuery.viewInsets.bottom;
    final fullScreen = Stack(
      children: [
        TerminalPane(
          key: _paneKey,
          terminal: _terminal,
          autofocus: true,
          fontSize: _fontSize,
          theme: widget.themeName == 'whiteOnBlack'
              ? TerminalThemes.whiteOnBlack
              : TerminalThemes.defaultTheme,
          onFontSizeChanged: (newSize) {
            setState(() => _fontSize = newSize);
          },
          onScalingChanged: widget.onScalingChanged,
          onVerticalScrollDelta: widget.onVerticalScrollDelta,
        ),
        if (_authFailed)
          Positioned(
            bottom: keyboardHeight + 16,
            left: 0,
            right: 0,
            child: Center(
              child: FilledButton.icon(
                icon: const Icon(Icons.refresh),
                label: const Text('Retry'),
                onPressed: retry,
              ),
            ),
          ),
      ],
    );
    return widget.scrollBuilder?.call(context, _terminal, fullScreen) ?? fullScreen;
  }
}

class _PtySinkAdapter implements StreamSink<List<int>> {
  final Pty _pty;

  _PtySinkAdapter(this._pty);

  @override
  void add(List<int> data) {
    _pty.write(Uint8List.fromList(data));
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future addStream(Stream<List<int>> stream) {
    final completer = Completer<void>();
    stream.listen(
      add,
      onError: addError,
      onDone: completer.complete,
    );
    return completer.future;
  }

  @override
  Future close() async {}

  @override
  Future get done => Future.value();
}

class _WithProgress<T> extends StreamTransformerBase<List<T>, List<T>> {
  _WithProgress({this.onProgress});

  void Function(int progress)? onProgress;

  var _progress = 0;

  @override
  Stream<List<T>> bind(Stream<List<T>> stream) {
    return stream.transform(StreamTransformer<List<T>, List<T>>.fromHandlers(
      handleData: (List<T> data, EventSink<List<T>> sink) {
        _progress += data.length;
        onProgress?.call(_progress);
        sink.add(data);
      },
    ));
  }
}

/// The service explicitly confirmed that no draft bytes reached the shell.
class ScrollDraftNotSent implements Exception {
  const ScrollDraftNotSent({required this.waitForReady});
  final bool waitForReady;
}

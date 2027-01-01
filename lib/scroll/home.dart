import 'package:iroh_ssh_app/services/scroll_diag.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';
import 'clipboard.dart';
import 'overlay_message.dart';
import 'overlay_menu_back.dart';
import 'package:path_provider/path_provider.dart';
import 'package:xterm/xterm.dart';

import '../models/connection_type.dart';
import '../models/ssh_session_info.dart';
import '../models/tab_kind.dart';
import '../screens/connect_screen.dart';
import '../screens/qr_scanner_screen.dart';
import '../screens/sessions_screen.dart';
import '../services/connection_storage.dart';
import '../services/session_messages.dart';
import '../widgets/terminal_tab.dart';
import 'android_bridge.dart';
import 'ansi_palette.dart';
import 'edge_handle.dart';
import 'history.dart';
import 'history_page.dart';
import 'live_history.dart';
import 'preferences.dart';
import 'session_archive.dart';
import 'terminal_view.dart';
import 'text_buffer.dart';

/// True when the remote SSH server explicitly rejected the client credentials.
/// Transport interruptions must never match this check.
bool isScrollAuthFailure(String reason) {
  final lower = reason.toLowerCase();
  return lower.contains('sshauthfailerror');
}

/// True when the server host key failed pinned or known-hosts verification.
bool isScrollHostKeyFailure(String reason) {
  final lower = reason.toLowerCase();
  return lower.contains('sshhostkeyerror') ||
      lower.contains('ключ ssh-хоста не совпадает');
}

/// True for transient transport, VPN, socket, or Iroh interruptions that should
/// retry without invalidating a saved pairing or key.
bool isScrollRetryableTransport(String reason, {required bool error}) {
  if (isScrollAuthFailure(reason) || isScrollHostKeyFailure(reason)) {
    return false;
  }
  final lower = reason.toLowerCase();
  return (!error && reason == 'Соединение прервано.') ||
      reason == 'Нет подтверждения подключения к SSH-сервису' ||
      lower.contains('socketexception') ||
      lower.contains('sshsocketerror') ||
      lower.contains('connection reset') ||
      lower.contains('connection refused') ||
      lower.contains('connection closed') ||
      lower.contains('broken pipe') ||
      lower.contains('network is unreachable') ||
      lower.contains('timed out') ||
      lower.contains('timeoutexception') ||
      lower.contains('no connection on port') ||
      lower.contains('connection closed before authentication') ||
      lower.contains('authentication timed out');
}

class ScrollHome extends StatefulWidget {
  const ScrollHome({super.key, this.existing = const [], this.overlay = false});

  final bool overlay;

  final List<SshSessionInfo> existing;

  @override
  State<ScrollHome> createState() => _ScrollHomeState();
}

class _ScrollHomeState extends State<ScrollHome> with WidgetsBindingObserver {
  final _headerKey = GlobalKey();
  final _connectionsControlKey = GlobalKey();
  String? _lastHeaderGeometry;
  final _viewport = GlobalKey<ScrollTerminalState>();
  var _terminalTab = GlobalKey<TerminalTabState>();
  Terminal? _history;
  final _liveHistory = ScrollLiveHistory();
  Timer? _outputPoll;
  bool _rawLive = false;
  int _historyStart = -2000;
  int? _archiveStart;
  int _archiveEnd = 0;
  int _archiveLimit = 0;
  bool _historyAtStart = false;
  bool _sendingDraft = false;
  final _pendingDraft = ScrollDraftQueue();
  Timer? _pendingDraftTimer;
  bool _draftWaitForReady = false;
  String? _draftFailure;
  bool get _draftBusy => _sendingDraft || _pendingDraft.isPending;
  String? get _draftRecipient {
    final prefs = _preferences;
    if (prefs == null) return null;
    final id = _session?.pendingProfile?.profileId ??
        prefs.profileId ?? _profile?.profileId;
    if (id != null) return 'profile:$id';
    final target = prefs.target ?? _session?.displayName;
    return target == null ? null : 'target:$target:${prefs.tmux}';
  }
  bool _readingHistory = false;
  int _historyEpoch = 0;
  bool _zooming = false;
  final _draft = TextEditingController();
  ScrollPreferences? _preferences;
  SshSessionInfo? _session;
  SavedConnection? _profile;
  String? _noticeText;
  bool _ready = false;
  bool _connecting = false;
  bool _profileRoute = false;
  SavedConnection? _backgroundProfile;
  bool _floating = false;
  bool _expanded = true;
  bool _gesturing = false;
  bool _selecting = false;
  bool _editorOpen = false;
  bool _clipboardBusy = false;
  double _width = 1;
  Offset? _swipeStart;
  int? _swipePointer;
  int _menuDepth = 0;
  Terminal? _liveTerminal;
  double _layoutScreenHeight = 600;
  StreamSubscription<dynamic>? _overlayMessages;
  Completer<void>? _overlayReleased;
  Completer<void>? _overlayActivated;
  String? _handoffId;
  bool _fileOperation = false;
  Completer<String?>? _qrWaiting;
  String? _qrRequest;
  bool _scannerRunning = false;
  Completer<void>? _qrAccepted;
  Completer<void>? _qrOpened;
  bool _scannerCancelled = false;
  String? _scannerRequest;
  Route<String>? _scannerRoute;
  String? _activationInFlight;
  String? _activationDone;
  bool _overlayOwnsPreferences = false;
  Timer? _noticeTimer;
  Timer? _retry;
  Timer? _stable;
  Timer? _resizeTimer;
  int _retries = 0;
  ScrollReport? _report;
  List<String>? _fragments;
  int _fragment = -1;

  ScrollPreferences get _prefs => _preferences!;
  String get _agentName {
    final target = _session?.displayName ?? _preferences?.target;
    final profile = _session?.pendingProfile ?? (_profile?.target == target ? _profile : null);
    final name = profile?.name;
    if (name != null && name.trim().isNotEmpty) return name;
    final user = _session?.username ?? profile?.username ?? target?.split('@').first;
    if (user == 'schoolboy') return 'Школьник';
    if (user == 'student') return 'Студент';
    return user == null || user.isEmpty ? 'Свиток' : user;
  }
  String get _status => _ready
      ? 'Подключён'
      : _connecting || _retry != null
      ? 'Переподключение'
      : 'Отключён';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ScrollAndroid.listen(_onAndroid);
    if (widget.overlay) {
      OverlayMenuBack.listen(() async {
        if (!mounted) return false;
        return OverlayMenuBack.pop(
          Navigator.maybeOf(context),
          menuActive: _menuDepth > 0 && _floating,
          activityHandoff: _qrWaiting != null,
        );
      });
    }
    _overlayMessages = FlutterOverlayWindow.overlayListener.listen(_onOverlayMessage);
    if (widget.overlay) {
      final display = WidgetsBinding.instance.platformDispatcher.views.first.display;
      _layoutScreenHeight = display.size.height / display.devicePixelRatio;
      _preferences = ScrollPreferences();
      _floating = true;
      _expanded = false;
      _width = .045;
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => _launchOverlay());
    }
  }

  bool _launchInProgress = false;
  String? _connectionStarted;

  Future<void> _launchOverlay() async {
    if (_launchInProgress || _scannerRunning) return;
    setState(() => _launchInProgress = true);
    var claimed = false;
    try {
    claimed = await ScrollAndroid.claimLaunch();
    if (!claimed) return;
    _preferences = await ScrollPreferences.load();
    if (!mounted) return;
    if (await FlutterOverlayWindow.isActive()) {
      try {
        await _awaitOverlay('showExisting');
        await _completeLaunch();
        return;
      } catch (_) {
        // A running native service is not proof that its Dart UI is alive.
        await ScrollAndroid.hide();
        await ScrollAndroid.waitUntilClosed();
      }
    }
    // A cached engine from a previously closed window must not be reused.
    setState(() => _floating = false);
    await _showFloating(request: true);
    } catch (error) {
      if (mounted) _notice('Не удалось запустить Свиток: $error');
    } finally {
      try { if (claimed) await ScrollAndroid.releaseLaunch(); }
      finally { if (mounted) setState(() => _launchInProgress = false); }
    }
  }

  Future<void> _awaitOverlay(String action) async {
    final waiting = _overlayActivated = Completer<void>();
    final transaction = _handoffId = DateTime.now().microsecondsSinceEpoch.toString();
    final message = {'scroll': action, 'transaction': transaction};
    Future<void> send() async {
      try { await _sendOverlay(message); } catch (_) {}
    }
    final retry = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!waiting.isCompleted) unawaited(send());
    });
    try {
      unawaited(send());
      await waiting.future.timeout(const Duration(seconds: 8));
    } finally {
      retry.cancel();
      _overlayActivated = null;
    }
  }

  Future<void> _completeLaunch() async {
    // Start the foreground service while Android still has a visible Activity.
    // No remote connection is requested until the Activity is in the background.
    await ScrollAndroid.showExitNotification();
    try {
      await ensureScrollServiceStarted(activityAttached: true);
    } catch (error) {
      ScrollDiag.event('SERVICE_START_FAILED');
    }
    if (!mounted) return;
    await ScrollAndroid.showExitNotification();
    await ScrollAndroid.backgroundForLaunch();
    ScrollDiag.event('OVERLAY_ACTIVITY_BACKGROUNDED');
    await _sendOverlay({'scroll': 'startConnection', 'transaction': _handoffId});
  }

  Future<void> _openMenuWindow() async {
    if (!widget.overlay) return;
    if (_menuDepth++ == 0) {
      if (mounted) setState(() {});
      try {
        await ScrollAndroid.window(width: 1, height: 1, edgeY: _prefs.edgeY, edgeAnchor: false, serviceMenu: true);
        await ScrollAndroid.focus(true);
        await OverlayMenuBack.setEnabled(true);
      } catch (_) {
        _menuDepth--;
        if (mounted) setState(() {});
        try { await _resize(); } catch (_) {}
        rethrow;
      }
    }
  }

  Future<void> _closeMenuWindow() async {
    if (!widget.overlay || _menuDepth == 0) return;
    if (--_menuDepth == 0) {
      if (mounted) setState(() {});
      try {
        await OverlayMenuBack.setEnabled(false);
        await ScrollAndroid.focus(false);
      } finally { await _resize(); }
    }
  }

  // Application-level acknowledgements arrive through the overlay listener.
  // The transport reply is not reliable in the pinned overlay plugin.
  Future<void> _sendOverlay(Map<String, dynamic> message) async {
    await sendOverlayMessage(() => FlutterOverlayWindow.shareData(message));
  }

  Future<void> _onOverlayMessage(dynamic message) async {
    if (message is! Map) return;
    final transaction = message['transaction'];
    if (widget.overlay && message['scroll'] == 'showExisting') {
      if (mounted && _floating) {
        if (_menuDepth == 0 && _qrWaiting == null) {
          await ScrollAndroid.visible(true);
          await ScrollAndroid.focus(false);
          await _setExpanded(true);
        }
        if (transaction is String) _activationDone = transaction;
        await _sendOverlay({'scroll': 'activated', 'transaction': transaction});
      }
    } else if (widget.overlay && message['scroll'] == 'release') {
      if (!mounted) return;
      _historyEpoch++;
      _liveHistory.reset();
      setState(() { _session = null; _ready = false; _history = null; _readingHistory = false; });
      await WidgetsBinding.instance.endOfFrame;
      _overlayOwnsPreferences = false;
      if (_preferences != null) await _prefs.save();
      _activationDone = null;
      await _sendOverlay({'scroll': 'released', 'transaction': transaction});
    } else if (!widget.overlay && message['scroll'] == 'released') {
      final waiting = _overlayReleased;
      if (transaction == _handoffId && waiting != null && !waiting.isCompleted) waiting.complete();
    } else if (widget.overlay && message['scroll'] == 'activate') {
      if (transaction is! String) return;
      if (_activationDone == transaction) {
        await _sendOverlay({'scroll': 'activated', 'transaction': transaction});
        return;
      }
      if (_activationInFlight != null) return;
      _activationInFlight = transaction;
      try {
      _overlayOwnsPreferences = true;
      final preferences = await ScrollPreferences.load();
      if (!mounted) return;
      setState(() {
        _preferences = preferences;
        _floating = true;
        _expanded = false;
        _width = .045;
      });
      await ScrollAndroid.visible(true);
      await ScrollAndroid.focus(false);
      await _resize();
      await WidgetsBinding.instance.endOfFrame;
      _activationDone = transaction;
      await _sendOverlay({'scroll': 'activated', 'transaction': transaction});
      } finally { _activationInFlight = null; }
    } else if (widget.overlay && message['scroll'] == 'startConnection') {
      if (transaction is! String || transaction != _activationDone || _connectionStarted == transaction) return;
      _connectionStarted = transaction;
      // Reopening an already attached overlay must not replace its session.
      if (_session != null || _backgroundProfile != null) return;
      FlutterForegroundTask.initCommunicationPort();
      await _initialize();
      if (mounted && _session != null) {
        await WidgetsBinding.instance.endOfFrame;
        final terminal = _terminalTab.currentState;
        if (terminal == null) ScrollDiag.event('ACTIVATION_TERMINAL_MISSING');
        try {
          if (terminal != null) await terminal.ownershipConfirmed.timeout(const Duration(seconds: 3));
        } on TimeoutException {
          _notice('SSH-сервис не подтвердил управление.');
        }
      }
    } else if (!widget.overlay && (message['scroll'] == 'scanQr' || message['scroll'] == 'bootstrapService')) {
      final request = message['request'];
      if (request is! String) return;
      if (_scannerRunning) {
        if (_scannerRequest != request) {
          await _sendOverlay({'scroll': 'qrResult', 'request': request,
            'error': 'Другая системная операция уже выполняется.'});
        }
        return;
      }
      _scannerRunning = true;
      _scannerRequest = request;
      _scannerCancelled = false;
      ScrollDiag.event('QR_REQUEST_RECEIVED');
      String? value;
      String? error;
      var activityReady = false;
      try {
        await _sendOverlay({'scroll': 'qrAccepted', 'request': request});
        final overlayActive = await FlutterOverlayWindow.isActive().timeout(const Duration(seconds: 3));
        if (_scannerCancelled || !mounted || !overlayActive) return;
        await ScrollAndroid.foreground().timeout(const Duration(seconds: 6));
        activityReady = true;
        final stillActive = await FlutterOverlayWindow.isActive().timeout(const Duration(seconds: 3));
        if (_scannerCancelled || !mounted || !stillActive) return;
        ScrollDiag.event('QR_ACTIVITY_READY');
        // Android may refuse a background Activity launch when no overlay
        // is visible. Hide only AFTER the Activity actually resumes.
        await ScrollAndroid.visible(false).timeout(const Duration(seconds: 5));
        if (_scannerCancelled || !mounted) return;
        if (message['scroll'] == 'bootstrapService') {
          await _sendOverlay({'scroll': 'qrOpened', 'request': request});
          if (_scannerCancelled || !mounted) return;
          await ensureScrollServiceStarted(activityAttached: true);
        } else if (mounted) {
          final route = MaterialPageRoute<String>(builder: (_) => const QrScannerScreen());
          _scannerRoute = route;
          ScrollDiag.event('QR_ROUTE_PUSH');
          final routeResult = Navigator.of(context).push<String>(route);
          await _sendOverlay({'scroll': 'qrOpened', 'request': request});
          value = await routeResult;
        }
      } catch (e) {
        error = e.toString();
        ScrollDiag.event('QR_ACTIVITY_ERROR');
      } finally {
        final route = _scannerRoute;
        _scannerRoute = null;
        if (route != null && route.isActive) route.navigator?.removeRoute(route);
        try {
          if (activityReady && !_scannerCancelled && mounted) {
            try { await ScrollAndroid.background().timeout(const Duration(seconds: 3)); } catch (_) {}
          }
          if (mounted) {
            await _sendOverlay({
              'scroll': 'qrResult', 'request': request,
              'value': _scannerCancelled ? null : value,
              'error': _scannerCancelled ? null : error,
            });
          }
        } finally {
          _scannerRunning = false;
          _scannerRequest = null;
          ScrollDiag.event('QR_ACTIVITY_FINISHED');
        }
      }
    } else if (!widget.overlay && message['scroll'] == 'qrCancel') {
      if (message['request'] == _scannerRequest) {
        _scannerCancelled = true;
        final route = _scannerRoute;
        if (route != null && route.isActive) route.navigator?.removeRoute(route);
        ScrollDiag.event('QR_CANCEL_RECEIVED');
      }
    } else if (widget.overlay && message['scroll'] == 'qrOpened') {
      final opened = _qrOpened;
      if (message['request'] == _qrRequest && opened != null && !opened.isCompleted) opened.complete();
    } else if (widget.overlay && message['scroll'] == 'qrAccepted') {
      final accepted = _qrAccepted;
      if (message['request'] == _qrRequest && accepted != null && !accepted.isCompleted) {
        accepted.complete();
      }
    } else if (widget.overlay && message['scroll'] == 'qrResult') {
      final waiting = _qrWaiting;
      if (message['request'] == _qrRequest && waiting != null && !waiting.isCompleted) {
        final accepted = _qrAccepted;
        if (accepted != null && !accepted.isCompleted) accepted.complete();
        final opened = _qrOpened;
        if (opened != null && !opened.isCompleted) opened.complete();
        final error = message['error'];
        if (error != null) {
          waiting.completeError(StateError(error.toString()));
        } else {
          waiting.complete(message['value'] as String?);
        }
      }
    } else if (!widget.overlay && message['scroll'] == 'import') {
      if (_fileOperation) return;
      _fileOperation = true;
      try {
        final file = await ScrollAndroid.importFile();
        if (file != null) {
          final value = await ScrollDraft.read(file);
          await file.delete();
          await _sendOverlay({'scroll': 'imported', 'text': value});
        }
      } catch (error) {
        await _sendOverlay({'scroll': 'fileError', 'error': error.toString()});
      }
      finally { _fileOperation = false; }
    } else if (widget.overlay && message['scroll'] == 'imported') {
      if (mounted) _appendDraft(message['text'] as String);
    } else if (!widget.overlay && message['scroll'] == 'export') {
      if (_fileOperation) return;
      _fileOperation = true;
      try {
        final file = File(message['path'] as String);
        final share = message['share'] == true;
        await ScrollAndroid.exportFile(file, share: share);
        if (!share) await file.delete();
        await _sendOverlay({'scroll': 'exported'});
      } catch (error) {
        await _sendOverlay({'scroll': 'fileError', 'error': error.toString()});
      }
      finally { _fileOperation = false; }
    } else if (widget.overlay && message['scroll'] == 'exported') {
      _notice('Экспорт выполнен.');
    } else if (widget.overlay && message['scroll'] == 'fileError') {
      _notice(message['error'].toString());
    } else if (!widget.overlay && message['scroll'] == 'activated') {
      final waiting = _overlayActivated;
      if (transaction == _handoffId && waiting != null && !waiting.isCompleted) {
        ScrollDiag.event('OVERLAY_ACTIVATED');
        waiting.complete();
      }
    }
  }

  Future<List<SshSessionInfo>> _refreshSessions() async {
    final result = Completer<List<SshSessionInfo>>();
    final requestId = DateTime.now().microsecondsSinceEpoch.toString();
    void receive(Object data) {
      if (data is! String) return;
      try {
        final event = ServiceEvent.decode(data);
        if (event is SessionListEvent && event.requestId == requestId && !result.isCompleted) {
          result.complete(event.sessions.map((s) => SshSessionInfo(
            sessionId: s.sessionId, logicalSessionId: s.logicalSessionId, host: s.host ?? 'localhost',
            port: s.port, username: s.username, displayName: s.displayName,
            kind: s.kind, connectionType: s.connectionType,
          )).toList());
        }
      } catch (_) {}
    }
    FlutterForegroundTask.addTaskDataCallback(receive);
    try {
      FlutterForegroundTask.sendDataToTask(ListSessionsCommand(requestId: requestId).encode());
      return await result.future.timeout(const Duration(seconds: 2));
    } finally {
      FlutterForegroundTask.removeTaskDataCallback(receive);
    }
  }

  Future<void> _initialize() async {
    ScrollDiag.event('HOME_INITIALIZE');
    try {
      final preferences = await ScrollPreferences.load();
      final profiles = await ConnectionStorage.instance.list();
      if (!mounted) return;
      final profile = profiles
          .where((item) => preferences.profileId != null
              ? item.profileId == preferences.profileId
              : item.target == preferences.target)
          .firstOrNull;
      // A timeout is not an empty session list (creating a second SSH
      // session here previously risked losing ownership of the live stream).
      setState(() { _preferences = preferences; _profile = profile; });
      final sessions = widget.overlay ? await _refreshSessions() : widget.existing;
      if (!mounted) return;
      final existing = sessions
          .where(
            (item) =>
                item.kind == TabKind.terminal &&
                (widget.overlay
                    ? (preferences.logicalSessionId != null ? item.logicalSessionId == preferences.logicalSessionId : (item.sessionId == preferences.overlaySessionId && item.displayName == preferences.target))
                    : item.displayName == preferences.target),
          )
          .firstOrNull;
      setState(() {
        _preferences = preferences;
        _profile = profile;
        _session = existing;
        _connecting = existing != null;
        if (widget.overlay) _floating = true;
      });
      // Apply the persisted geometry before acknowledging activation.
      if (widget.overlay) await _resize();
      // Schedule the existing reconnect flow only after activation geometry
      // and session ownership have settled.
      if (widget.overlay && existing == null && !preferences.disconnected && profile != null) {
        _scheduleRetry();
      }
      if (widget.overlay) return;
    } catch (error) {
      if (!mounted) return;
      setState(() => _preferences ??= ScrollPreferences());
      _notice('Не удалось восстановить профиль: $error');
    }
  }

  Future<dynamic> _onAndroid(MethodCall call) async {
    if (call.method == 'overlayEmergencyClosed' && !widget.overlay) {
      _scannerCancelled = true;
      final route = _scannerRoute;
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
      if (mounted) setState(() => _floating = false);
      return null;
    }
    switch (call.method) {
      case 'metricsChanged':
        if (_floating) await _resize();
      case 'showScroll':
        if (!widget.overlay) {
          await _launchOverlay();
        } else if (_floating && _qrWaiting == null) {
          await _setExpanded(true);
        }
      case 'shownActivity':
        break;
      case 'sharedFile':
        if (_preferences != null) await _receiveSharedFile();
      case 'fileError':
        _notice(call.arguments?.toString() ?? 'Ошибка импорта.');
    }
  }

  @override
  void didChangeMetrics() {
    // Overlay view metrics also change when its own window is resized.
    // Do not feed these changes back into WindowManager.
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Activity resume must not close the independent overlay.
    if (!widget.overlay && state == AppLifecycleState.detached) {
      _scannerCancelled = true;
      final route = _scannerRoute;
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scannerCancelled = true;
    final request = _qrRequest;
    final waiting = _qrWaiting;
    if (request != null && waiting != null && !waiting.isCompleted) {
      waiting.complete(null);
      final accepted = _qrAccepted;
      final opened = _qrOpened;
      if (accepted != null && !accepted.isCompleted) accepted.complete();
      if (opened != null && !opened.isCompleted) opened.complete();
      unawaited(_sendOverlay({'scroll': 'qrCancel', 'request': request}).catchError((Object _) {}));
    }
    _overlayMessages?.cancel();
    _noticeTimer?.cancel();
    _retry?.cancel();
    _stable?.cancel();
    _resizeTimer?.cancel();
    _outputPoll?.cancel();
    _liveHistory.reset();
    _pendingDraftTimer?.cancel();
    _pendingDraft.clear();
    _draft.dispose();
    ScrollAndroid.listen((_) async => null);
    if (widget.overlay) {
      OverlayMenuBack.stopListening();
      unawaited(OverlayMenuBack.setEnabled(false));
    }
    super.dispose();
  }

  void _save() {
    if (widget.overlay ? !_overlayOwnsPreferences : _floating) return;
    unawaited(
      _prefs.save().catchError((Object error) {
        _notice('Не удалось сохранить настройки: $error');
      }),
    );
  }

  void _notice(String value) {
    if (!mounted) return;
    _noticeTimer?.cancel();
    setState(() => _noticeText = value);
    _noticeTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _noticeText = null);
    });
  }

  Future<void> _showFloating({bool request = false}) async {
    if (widget.overlay || _floating || !mounted) return;
    try {
      final allowed = request
          ? await ScrollAndroid.requestFloat()
          : await ScrollAndroid.canFloat();
      if (!mounted) return;
      if (!allowed) {
        if (request) {
          _notice(
            'Откройте настройки, чтобы повторно разрешить плавающий режим.',
          );
        }
        return;
      }
      _prefs.floating = true;
      _prefs.overlaySessionId = _session?.sessionId ?? _prefs.overlaySessionId;
      await _prefs.save();
      if (!mounted) return;
      _layoutScreenHeight = MediaQuery.sizeOf(context).height;
      await ScrollAndroid.waitUntilClosed();
      await ScrollAndroid.resetInactiveOverlay();
      await ScrollAndroid.window(width: .045, height: _prefs.height, edgeY: _prefs.edgeY, edgeAnchor: true, allowCreate: true);
      if (!mounted) return;
      setState(() {
        _floating = true;
        _expanded = false;
        _width = .045;
      });
      // Dispose the Activity terminal before the overlay attaches to the session.
      await WidgetsBinding.instance.endOfFrame;
      await _awaitOverlay('activate');
      await _completeLaunch();
    } catch (error) {
      if (mounted) setState(() { _floating = false; _expanded = false; });
      FlutterForegroundTask.initCommunicationPort();
      ScrollDiag.event('ACTIVATION_FAILURE');
      try { await ScrollAndroid.hide().timeout(const Duration(seconds: 2)); } catch (_) {}
      try { await ScrollAndroid.cancelExitNotification(); } catch (_) {}
      if (!mounted) return;
      _notice('Плавающее окно недоступно: $error');
    } finally {
      _overlayActivated = null;
    }
  }

  Future<void> _hideFloating() async {
    if (!_floating) return;
    if (widget.overlay) {
      setState(() { _floating = false; _session = null; });
      final request = _qrRequest;
      if (request != null) {
        final accepted = _qrAccepted;
        final opened = _qrOpened;
        final waiting = _qrWaiting;
        if (accepted != null && !accepted.isCompleted) accepted.complete();
        if (opened != null && !opened.isCompleted) opened.complete();
        if (waiting != null && !waiting.isCompleted) waiting.complete(null);
        unawaited(_sendOverlay({'scroll': 'qrCancel', 'request': request}).catchError((Object _) {}));
      }
      await WidgetsBinding.instance.endOfFrame;
    }
    if (!widget.overlay) {
      final waiting = _overlayReleased = Completer<void>();
      try {
        _handoffId = DateTime.now().microsecondsSinceEpoch.toString();
        unawaited(_sendOverlay({'scroll': 'release', 'transaction': _handoffId}));
        await waiting.future.timeout(const Duration(seconds: 3));
      } on TimeoutException {
        _notice('Overlay не подтвердил освобождение терминала.');
        return;
      } finally {
        _overlayReleased = null;
      }
    }
    ScrollDiag.event('WINDOW_EXPLICIT_CLOSE');
    await ScrollAndroid.hide();
    if (!widget.overlay) {
      FlutterForegroundTask.initCommunicationPort();
      final preferences = await ScrollPreferences.load();
      if (mounted) setState(() => _preferences = preferences);
    }
    if (mounted) setState(() => _floating = false);
  }

  Future<void> _resize() async {
    if (!_floating || _menuDepth > 0) return;
    if (widget.overlay && !await FlutterOverlayWindow.isActive()) return;
    await ScrollAndroid.window(
      width: _width,
      height: _prefs.height,
      edgeY: _prefs.edgeY,
      edgeAnchor: !_expanded,
    );
  }

  void _scheduleResize() {
    _resizeTimer ??= Timer(const Duration(milliseconds: 16), () async {
      _resizeTimer = null;
      try {
        await _resize();
      } on PlatformException catch (error) {
        _notice(error.message ?? 'Изменение размера недоступно.');
      }
    });
  }

  Future<void> _setExpanded(bool expanded) async {
    if (!expanded) {
      FocusManager.instance.primaryFocus?.unfocus();
      try { await ScrollAndroid.focus(false); } on PlatformException catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _expanded = expanded;
      _width = expanded ? 1 : .045;
      _gesturing = false;
    });
    await _resize();
    if (expanded) unawaited(_pollCurrentOutput());
    if (expanded && widget.overlay && ScrollDiag.enabled && Platform.isAndroid) {
      unawaited(_recordConnectionsControl());
    }
  }

  /// Sample the real button after Android and Flutter agree on the expanded
  /// window size. A first post-frame sample may still see the narrow edge tab.
  Future<void> _recordConnectionsControl() async {
    for (var attempt = 0; attempt < 20; attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (!mounted || !_floating || !_expanded || _menuDepth != 0 ||
          _session != null) {
        return;
      }
      final buttonContext = _connectionsControlKey.currentContext;
      if (buttonContext == null || !buttonContext.mounted) continue;
      final render = buttonContext.findRenderObject();
      if (render is! RenderBox ||
          !render.attached || !render.hasSize) {
        continue;
      }
      final view = View.of(buttonContext);
      final size = view.physicalSize;
      final display = view.display.size;
      if (size.width < display.width * .9) continue;
      try {
        final geometry = await ScrollClipboard.channel.invokeListMethod<int>(
          'overlayGeometry',
        );
        if (!mounted || !_expanded || _menuDepth != 0 ||
            !buttonContext.mounted || !render.attached || !render.hasSize) {
          return;
        }
        // Native view and current Flutter metrics must describe the same frame.
        if (geometry == null || geometry.length != 3 ||
            (geometry[1] - size.height).abs() > 2 ||
            view.physicalSize != size || geometry[0] < 0 ||
            geometry[0] + geometry[1] > display.height + 2) {
          continue;
        }
        final center = render.localToGlobal(render.size.center(Offset.zero)) *
            view.devicePixelRatio;
        // The overlay is right-aligned and spans the display width.
        final x = (display.width - size.width + center.dx).round();
        final y = (geometry[0] + center.dy).round();
        if (x < 0 || x >= display.width || y < 0 || y >= display.height) {
          continue;
        }
        ScrollDiag.event('CONNECTIONS_CONTROL_X_PX', x);
        ScrollDiag.event('CONNECTIONS_CONTROL_Y_PX', y);
        return;
      } on PlatformException {
        // This is diagnostic only; retry if Android is still resizing.
      }
    }
    ScrollDiag.event('CONNECTIONS_GEOMETRY_UNAVAILABLE');
  }

  Future<String?> _scanInActivity() => _activityOperation('scanQr');

  Future<void> _ensureBackgroundService() async {
    if (!await FlutterForegroundTask.isRunningService) {
      throw StateError('SSH-сервис остановлен. Повторно откройте Свиток.');
    }
  }

  Future<void> _ensureServiceInActivity() async {
    if (await FlutterForegroundTask.isRunningService) return;
    await _activityOperation('bootstrapService');
    if (!await FlutterForegroundTask.isRunningService) {
      throw StateError('SSH-сервис не запущен.');
    }
  }

  Future<String?> _activityOperation(String operation) async {
    if (_qrWaiting != null) throw StateError('Системная операция уже выполняется.');
    final waiting = _qrWaiting = Completer<String?>();
    final accepted = _qrAccepted = Completer<void>();
    final opened = _qrOpened = Completer<void>();
    final request = _qrRequest = DateTime.now().microsecondsSinceEpoch.toString();
    try {
      await OverlayMenuBack.setEnabled(false);
      await ScrollAndroid.focus(false).timeout(const Duration(seconds: 5));
      if (!mounted || !_floating) return null;
      await ScrollAndroid.prepareActivity().timeout(const Duration(seconds: 9));
      if (!mounted || !_floating) return null;
      ScrollDiag.event('QR_REQUEST_SENT');
      final result = waiting.future.timeout(const Duration(minutes: 3));
      final ack = accepted.future.timeout(const Duration(seconds: 10));
      final ready = opened.future.timeout(const Duration(seconds: 20));
      final sent = _sendOverlay({'scroll': operation, 'request': request});
      final values = await Future.wait<Object?>([ack, result, ready, sent], eagerError: true);
      return values[1] as String?;
    } catch (error) {
      ScrollDiag.event('QR_REQUEST_FAILURE');
      try { await _sendOverlay({'scroll': 'qrCancel', 'request': request}).timeout(const Duration(seconds: 2)); } catch (_) {}
      if (error is TimeoutException) {
        throw StateError('Сканер не ответил. Повторите запуск.');
      }
      rethrow;
    } finally {
      try {
        if (mounted && _floating && await FlutterOverlayWindow.isActive().timeout(const Duration(seconds: 3))) {
          if (mounted && _floating) await ScrollAndroid.visible(true).timeout(const Duration(seconds: 5));
          if (mounted && _floating && _menuDepth > 0) {
            await ScrollAndroid.focus(true).timeout(const Duration(seconds: 5));
            await OverlayMenuBack.setEnabled(true);
          }
        }
      } catch (_) {
        // The overlay can disappear independently during the handoff.
      } finally {
        _qrAccepted = null;
        _qrOpened = null;
        _qrWaiting = null;
        _qrRequest = null;
      }
    }
  }

  Future<bool> _connections() async {
    if (_sendingDraft) {
      _notice('Дождитесь подтверждения передачи поручения.');
      return false;
    }
    if (_profileRoute || _backgroundProfile != null || !mounted) return false;
    _profileRoute = true;
    ScrollDiag.event('CONNECTIONS_OPEN_REQUEST');
    try {
      await _openMenuWindow();
      if (!mounted) return false;
      ScrollDiag.event('CONNECTIONS_ROUTE_PUSH');
      final result = await Navigator.of(context).push<SshSessionInfo>(
        MaterialPageRoute(
          builder: (_) => ConnectScreen(
            returnResult: true,
            scrollTmux: _prefs.tmux,
            onTmuxChanged: (value) => _prefs.tmux = value,
            scanQr: _scanInActivity,
            ensureService: _ensureServiceInActivity,
            existingSessions: [?_session],
          ),
        ),
      );
      if (!mounted) return false;
      if (result != null &&
          (result.kind == TabKind.files ||
              result.connectionType == ConnectionType.local)) {
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => SessionsScreen(existingSessions: [result]),
          ),
        );
      } else if (result != null && result.sessionId != _session?.sessionId) {
        final profiles = await ConnectionStorage.instance.list();
        if (!mounted) return false;
        if (result.pendingProfile == null) {
          _profile = profiles
              .where((item) => item.target == result.displayName)
              .firstOrNull;
          _prefs.target = result.displayName;
          _prefs.profileId = _profile?.profileId;
          _save();
        } else {
          // Keep an already-saved profile active so transient transport failures
          // still retry, while leaving brand-new unconfirmed pairings null until
          // SSH authentication succeeds in _onReady.
          _profile = profiles
              .where((item) => item.profileId == result.pendingProfile!.profileId)
              .firstOrNull;
        }
        _accept(result, switchProfile: true);
        return true;
      }
      return result != null;
    } finally {
      _profileRoute = false;
      await _closeMenuWindow();
    }
  }

  Future<void> _connectSaved() async {
    if (_prefs.disconnected || _profile == null || _profileRoute || _backgroundProfile != null ||
        _connecting || _ready || !mounted) {
      return;
    }
    setState(() {
      _connecting = true;
      _backgroundProfile = _profile;
    });
  }

  void _backgroundResult(SshSessionInfo? result) {
    if (!mounted || _backgroundProfile == null) return;
    setState(() => _backgroundProfile = null);
    if (_prefs.disconnected) {
      // An explicit power-off wins over a late successful connection.
      if (result != null) {
        FlutterForegroundTask.sendDataToTask(
          DisconnectCommand(sessionId: result.sessionId).encode(),
        );
      }
      return;
    }
    if (result != null) {
      _accept(result);
    } else {
      setState(() => _connecting = false);
      _notice('Повторное подключение не удалось. Откройте «Подключения» для диагностики.');
      _scheduleRetry();
    }
  }

  void _accept(SshSessionInfo session, {bool switchProfile = false}) {
    final old = _session;
    // A reused background session still needs a fresh attach/ownership ACK.
    _terminalTab = GlobalKey<TerminalTabState>();
    _retry?.cancel();
    _retry = null;
    if (switchProfile) {
      _cancelPendingDraft('Отправка отменена: выбран другой агент.');
      _viewport.currentState?.clearSelection();
      if (old != null || _prefs.target != null) {
        _draft.clear();
        _report = null;
        _fragments = null;
      }
      _retries = 0;
    }
    _historyEpoch++;
    _liveHistory.reset();
    setState(() {
      _rawLive = false;
      _session = session;
      _readingHistory = false;
      _history = null;
      _ready = false;
      _connecting = true;
      _selecting = false;
      _prefs.disconnected = false;
    });
  }

  Future<void> _onReady(SshSessionInfo session) async {
    ScrollDiag.event('HOME_READY_ENTER');
    final tab = _terminalTab.currentState;
    bool stillReady() => mounted && identical(_session, session) &&
        !_prefs.disconnected && identical(tab, _terminalTab.currentState) &&
        (!Platform.isAndroid || tab?.ownsShell == true);
    if (!stillReady()) return;
    _retry?.cancel();
    if (session.pendingProfile case final profile?) {
      try {
        await ConnectionStorage.instance.save(profile);
      } catch (_) {
        if (!stillReady()) return;
        _notice('SSH подключён, но профиль не удалось сохранить.');
      }
      if (!stillReady()) return;
      _prefs.tmux = profile.tmuxSession ?? '';
      _prefs.profileId = profile.profileId;
    }
    setState(() {
      _ready = true;
      _connecting = false;
      _retry = null;
      _prefs.target = session.displayName;
      _prefs.overlaySessionId = session.sessionId;
      _prefs.logicalSessionId = session.logicalSessionId;
      _prefs.disconnected = false;
    });
    _save();
    ScrollDiag.event('HOME_READY_STATE');
    _draftWaitForReady = false;
    _tryPendingDraft();
    _outputPoll ??= Timer.periodic(const Duration(seconds: 2), (_) {
      unawaited(_pollCurrentOutput());
    });
    unawaited(_pollCurrentOutput());
    _stable?.cancel();
    _stable = Timer(const Duration(seconds: 30), () => _retries = 0);
    final list = await ConnectionStorage.instance.list();
    if (!mounted || _session?.sessionId != session.sessionId) return;
    _profile = list
        .where((item) => _prefs.profileId != null
            ? item.profileId == _prefs.profileId
            : item.target == session.displayName)
        .firstOrNull;
  }

  void _onClosed(SshSessionInfo session, String reason, {bool error = false}) {
    if (!mounted ||
        session.sessionId != _session?.sessionId ||
        _prefs.disconnected) {
      return;
    }
    _historyEpoch++;
    setState(() {
      _ready = false;
      _connecting = false;
      _readingHistory = false;
    });
    _stable?.cancel();
    if (isScrollAuthFailure(reason)) {
      _notice('Ошибка SSH-аутентификации: сервер отклонил ключ. Сохранённое подключение не удалено.');
      return;
    }
    if (isScrollHostKeyFailure(reason)) {
      _notice(reason);
      return;
    }
    _notice(reason);
    if (isScrollRetryableTransport(reason, error: error)) {
      _scheduleRetry();
    }
  }

  void _scheduleRetry() {
    if (_retry != null ||
        _prefs.disconnected ||
        _profile == null ||
        _retries >= 3) {
      return;
    }
    final seconds = [2, 5, 12][_retries++];
    setState(() {
      _retry = Timer(Duration(seconds: seconds), () {
        _retry = null;
        if (mounted) unawaited(_connectSaved());
      });
    });
  }

  Future<void> _power() async {
    if (_backgroundProfile != null && _prefs.disconnected) {
      _notice('Ожидается завершение предыдущей попытки подключения.');
      return;
    }
    if (_ready || _connecting || _retry != null) {
      _cancelPendingDraft('Отправка отменена: подключение выключено.');
      _retry?.cancel();
      if (_session case final active?) {
        FlutterForegroundTask.sendDataToTask(
          DisconnectCommand(sessionId: active.sessionId).encode(),
        );
      }
      _historyEpoch++;
      setState(() {
        _readingHistory = false;
        _ready = false;
        _connecting = false;
        _retry = null;
        _prefs.disconnected = true;
      });
      _save();
    } else {
      _prefs.disconnected = false;
      _retries = 0;
      _save();
      if (_profile != null) {
        await _connectSaved();
      } else {
        await _connections();
      }
    }
  }

  Future<void> _settings() async {
    await _openMenuWindow();
    if (!mounted) return;
    try {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xff101817),
      isScrollControlled: true,
      isDismissible: true,
      enableDrag: true,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                leading: IconButton(icon: const Icon(Icons.arrow_back), tooltip: 'Назад', onPressed: () => Navigator.pop(context)),
                title: const Text('Настройки'),
              ),
              ListTile(
                leading: const Icon(Icons.hub_outlined),
                title: const Text('Подключения'),
                onTap: () async {
                  final selected = await _connections();
                  if (selected && context.mounted && ModalRoute.of(context)?.isCurrent == true) {
                    Navigator.pop(context);
                  }
                },
              ),
              ListTile(
                leading: const Icon(Icons.exit_to_app),
                title: const Text('Выход'),
                onTap: _exit,
              ),
              if (_session case final active?)
                ListTile(
                  leading: const Icon(Icons.info_outline),
                  title: const Text('Диагностика подключения'),
                  onTap: () async {
                    await showDialog<void>(
                      context: context,
                      builder: (_) => ConnectionInfoDialog(session: active),
                    );
                  },
                ),
              ListTile(
                title: const Text('Цвет терминала'),
                trailing: SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(
                      value: false,
                      icon: Icon(Icons.circle, color: scrollGreen),
                      label: Text('Зелёный'),
                    ),
                    ButtonSegment(
                      value: true,
                      icon: Icon(Icons.circle, color: scrollPink),
                      label: Text('Фуксия'),
                    ),
                  ],
                  selected: {_prefs.pink},
                  onSelectionChanged: (value) { update(() => _prefs.pink = value.single); _save(); if (mounted) setState(() {}); },
                ),
              ),
              ListTile(
                title: Text(
                  'Лимит фрагмента — ${_prefs.clipBytes ~/ 1024} КиБ',
                ),
                subtitle: Slider(
                  value: (_prefs.clipBytes ~/ 1024).toDouble(),
                  min: 16,
                  max: 384,
                  divisions: 23,
                  onChanged: (value) { update(() => _prefs.clipBytes = value.round() * 1024); _save(); },
                ),
              ),
              ListTile(
                title: Text('Размер шрифта — ${_prefs.fontSize.toStringAsFixed(0)}'),
                subtitle: Slider(
                  value: _prefs.fontSize,
                  min: 8,
                  max: 28,
                  divisions: 20,
                  onChanged: (value) { update(() => _prefs.fontSize = value); _save(); if (mounted) setState(() {}); },
                ),
              ),
              ListTile(
                title: Text('Прозрачность фона — ${((1 - _prefs.opacity) * 100).round()}%'),
                subtitle: Slider(
                  value: 1 - _prefs.opacity,
                  min: 0,
                  max: .92,
                  onChanged: (value) {
                    update(() => _prefs.opacity = 1 - value);
                    _save();
                    if (mounted) setState(() {});
                  },
                ),
              ),
              ListTile(
                title: Text('Высота окна — ${(_prefs.height * 100).round()}%'),
                subtitle: Slider(
                  value: _prefs.height,
                  min: .08,
                  max: .88,
                  onChanged: (value) { update(() => _prefs.height = value); _save(); if (mounted) setState(() {}); },
                ),
              ),

            ],
          ),
        ),
      ),
    );
    } finally {
      await _closeMenuWindow();
    }
    if (!mounted) return;
    _save();
    setState(() {});

  }

  Future<void> _exit() async {
    await _openMenuWindow();
    bool? confirmed;
    try {
      if (!mounted) return;
      confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Закрыть Свиток?'),
          content: const Text('Клиентские подключения будут закрыты.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Отмена')),
            TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Выход')),
          ],
        ),
      );
    } finally {
      await _closeMenuWindow();
    }
    if (confirmed != true || !mounted) return;
    _cancelPendingDraft('Отправка отменена: Свиток закрывается.');
    _retry?.cancel();
    _retry = null;
    _prefs.disconnected = true;
    try {
      await _prefs.save();
      if (await FlutterForegroundTask.isRunningService) {
        final stopped = await FlutterForegroundTask.stopService();
        if (stopped is ServiceRequestFailure &&
            await FlutterForegroundTask.isRunningService) {
          throw StateError('SSH-сервис продолжает работу.');
        }
      }
      await ScrollAndroid.finishActivity();
      await _hideFloating();
    } catch (error) {
      _notice('Не удалось завершить Свиток: $error');
    }
  }

  Future<T> _withClipboard<T>(Future<T> Function() operation) async {
    final temporaryFocus = _floating && _menuDepth == 0;
    try {
      if (_floating) {
        await ScrollAndroid.focus(true);
        await ScrollClipboard.awaitWindowFocus();
      }
      return await operation();
    } finally {
      if (temporaryFocus) await ScrollAndroid.focus(false);
    }
  }

  void _appendDraft(String text) {
    if (_draftBusy) {
      _notice('Уже есть поручение в отправке.');
      return;
    }
    final value = _draft.text + text;
    if (value.length > ScrollDraft.byteLimit) {
      _notice('Черновик превышает 8 МиБ.');
      return;
    }
    _draft.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
  }

  Future<void> _paste([Terminal? terminal]) async {
    try {
      final value = await _withClipboard(
        ScrollClipboard.readText,
      );
      if (!mounted) return;
      if (value case final text? when text.isNotEmpty) {
        _appendDraft(text);
        if (!_editorOpen) await _editDraft(terminal);
      } else {
        _notice('Буфер обмена пуст или недоступен. Импортируйте TXT/MD.');
      }
    } catch (_) {
      _notice('Буфер недоступен. Импортируйте TXT/MD.');
    }
  }

  Future<void> _receiveSharedFile() async {
    if (_draftBusy) {
      _notice('Дождитесь отправки или отмените её, затем повторите импорт.');
      return;
    }
    final path = await ScrollAndroid.takeSharedFile();
    if (path == null) return;
    await _appendFile(File(path));
    if (mounted && !_editorOpen && !_profileRoute) await _editDraft();
  }

  Future<void> _appendFile(File file) async {
    try {
      final text = await ScrollDraft.read(file);
      if (mounted) _appendDraft(text);
    } catch (error) {
      _notice('Не удалось импортировать UTF-8: $error');
    } finally {
      await file.delete().catchError((Object _) => file);
    }
  }

  Future<void> _import() async {
    if (widget.overlay) {
      await _sendOverlay({'scroll': 'import'});
      return;
    }
    try {
      await _hideFloating();
      final file = await ScrollAndroid.importFile();
      if (file != null) await _appendFile(file);
    } on PlatformException catch (error) {
      _notice(error.message ?? 'Не удалось открыть файл.');
    }
  }

  Future<void> _editDraft([Terminal? terminal]) async {
    if (_editorOpen || !mounted) return;
    if (_draftBusy) {
      _notice('Уже есть поручение в отправке.');
      return;
    }
    _editorOpen = true;
    await _openMenuWindow();
    if (!mounted) return;
    String? sendError = _draftFailure;
    try {
    final submitted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(builder: (context, update) => PopScope(
        canPop: !_sendingDraft,
        child: AlertDialog(
        title: const Text('Поручение'),
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        content: SizedBox(
          width: 580,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _draft,
                readOnly: _sendingDraft,
                maxLines: 4,
                minLines: 2,
                keyboardType: TextInputType.multiline,
                textInputAction: TextInputAction.newline,
                decoration: const InputDecoration(
                  hintText: 'Введите текст или добавьте фрагменты',
                ),
              ),
              if (sendError != null) Text(sendError!, style: const TextStyle(color: scrollYellow)),
              ListenableBuilder(
                listenable: _draft,
                builder: (_, _) => Text('${_draft.text.runes.length} симв.'),
              ),
              Wrap(
                children: [
                  TextButton(
                    onPressed: _sendingDraft ? null : () => _paste(terminal),
                    child: const Text('Добавить из буфера'),
                  ),
                  TextButton(
                    onPressed: _sendingDraft ? null : _import,
                    child: const Text('Импорт TXT/MD'),
                  ),
                  TextButton(
                    onPressed: _sendingDraft ? null : _draft.clear,
                    child: const Text('Очистить'),
                  ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _sendingDraft ? null : () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: _sendingDraft ? null : () {
              if (_draft.text.isEmpty) { Navigator.pop(context, true); return; }
              if (_queueDraft()) {
                Navigator.pop(context, true);
              } else {
                update(() => sendError = _noticeText ?? 'Не удалось поставить поручение в очередь.');
              }
            },
            child: Text(_sendingDraft ? 'Передача…' : 'Готово'),
          ),
        ],
      ))),
    );
    if (submitted != true) _draft.clear();
    } finally {
      // Failed receipts keep the dialog and its draft intact.
      _editorOpen = false;
      await _closeMenuWindow();
    }
  }

  bool _queueDraft() {
    if (_draftBusy) {
      _notice('Уже есть поручение в отправке.');
      return false;
    }
    final recipient = _draftRecipient;
    if (recipient == null) {
      _notice('Сначала выберите агента.');
      return false;
    }
    try {
      ScrollDraft.prepare(_draft.text, bracketed: true);
    } on FormatException catch (error) {
      _notice(error.message.toString());
      return false;
    }
    if (!_pendingDraft.enqueue(_draft.text, recipient, DateTime.now())) return false;
    _draftWaitForReady = false;
    setState(() => _draftFailure = null);
    _pendingDraftTimer = Timer.periodic(const Duration(seconds: 1), (_) => _tryPendingDraft());
    _tryPendingDraft();
    if (_pendingDraft.isPending) {
      _notice('Поручение в очереди. Ожидание связи — до 2 минут.');
      if (!_prefs.disconnected && !_ready && !_connecting && _retry == null) {
        unawaited(_connectSaved());
      }
    }
    return true;
  }

  void _cancelPendingDraft(String reason) {
    if (!_pendingDraft.isPending || _sendingDraft) return;
    _pendingDraft.clear();
    _draftWaitForReady = false;
    _pendingDraftTimer?.cancel();
    _pendingDraftTimer = null;
    setState(() => _draftFailure = reason);
    _notice(reason);
  }

  void _tryPendingDraft() {
    if (!mounted || !_pendingDraft.isPending || _sendingDraft) return;
    final now = DateTime.now();
    if (_pendingDraft.expired(now)) {
      _cancelPendingDraft('Не удалось отправить поручение за 2 минуты. Текст сохранён.');
      return;
    }
    final recipient = _draftRecipient;
    if (!_pendingDraft.matches(recipient)) {
      _cancelPendingDraft('Отправка отменена: изменился получатель.');
      return;
    }
    final tab = _terminalTab.currentState;
    if (_draftWaitForReady || !_ready || _prefs.disconnected || tab == null || !tab.ownsShell) return;
    // PI may enable bracketed paste after the shell-ready event. Wait locally;
    // never send a multiline draft as raw commands.
    if (!_pendingDraft.canPaste(bracketed: tab.bracketedPasteMode)) return;
    final original = _pendingDraft.textFor(recipient!, now);
    if (original == null) return;
    setState(() => _sendingDraft = true);
    unawaited(_sendDraft(tab, original));
  }

  Future<void> _sendDraft(TerminalTabState tab, String original) async {
    try {
      final text = ScrollDraft.prepare(original, bracketed: tab.bracketedPasteMode);
      await tab.submitScrollDraft(text);
      if (!mounted) return;
      _pendingDraft.clear();
      if (_draft.text == original) _draft.clear();
      _live();
      _notice('Поручение передано в SSH.');
    } on ScrollDraftNotSent catch (error) {
      // Only a definitive pre-write rejection permits retry. Wait for genuine
      // shell readiness again rather than repeatedly probing the remote.
      if (mounted) {
        if (_prefs.disconnected) {
          _pendingDraft.clear();
          setState(() => _draftFailure = 'Отправка отменена: подключение выключено.');
        } else {
          _draftWaitForReady = error.waitForReady;
          _notice('Поручение осталось в очереди.');
        }
      }
    } on FormatException catch (error) {
      _pendingDraft.clear();
      if (mounted) setState(() => _draftFailure = error.message.toString());
    } catch (_) {
      _pendingDraft.clear();
      // The write may already have reached the remote shell. Never replay
      // automatically after a missing receipt.
      if (mounted) {
        setState(() => _draftFailure =
            'Передача не подтверждена. Проверьте вывод перед повторной отправкой.');
      }
    } finally {
      if (mounted) {
        if (!_pendingDraft.isPending) {
          _pendingDraftTimer?.cancel();
          _pendingDraftTimer = null;
        }
        setState(() => _sendingDraft = false);
        if (_draftFailure != null) _notice(_draftFailure!);
      }
    }
  }

  void _enter(Terminal? terminal) {
    if (_draftBusy) return;
    if (_draft.text.isNotEmpty) {
      _queueDraft();
    } else if (_ready) {
      terminal?.keyInput(TerminalKey.enter);
    }
  }

  Future<void> _copySelection() async {
    final text = _viewport.currentState?.selectedText();
    if (text == null || text.isEmpty) {
      _notice('Отметьте оба конца диапазона или выберите «До конца».');
      return;
    }
    final report = ScrollReport(text);
    final fragments = report.fragments(_prefs.clipBytes);
    _viewport.currentState?.clearSelection();
    setState(() {
      _report = report;
      _fragments = fragments;
      _fragment = -1;
    });
    if (fragments.length == 1) {
      if (await _copyPart(0) && mounted) setState(() => _fragments = null);
    }
  }

  Future<bool> _copyPart(int index) async {
    if (_clipboardBusy) return false;
    final text = _fragments?[index];
    if (text == null) return false;
    _clipboardBusy = true;
    try {
      await ScrollClipboard.writeText(text);
      if (mounted) {
        setState(() => _fragment = index);
        if (index + 1 == _fragments?.length) {
          _notice('Все фрагменты скопированы.');
        }
      }
      return true;
    } catch (_) {
      _notice('Копирование не подтверждено. Повторите или воспользуйтесь TXT.');
      return false;
    } finally {
      _clipboardBusy = false;
    }
  }

  Future<void> _export({required bool share}) async {
    final report = _report;
    if (report == null) return;
    final restore = _floating;
    try {
      if (!widget.overlay) await _hideFloating();
      final cache = await getTemporaryDirectory();
      final dir = Directory('${cache.path}/scroll-exports');
      await dir.create(recursive: true);
      final file = File(
        '${dir.path}/scroll-${DateTime.now().millisecondsSinceEpoch}.txt',
      );
      await report.write(file);
      if (widget.overlay) {
        await _sendOverlay({'scroll': 'export', 'path': file.path, 'share': share});
      } else {
        await ScrollAndroid.exportFile(file, share: share);
        if (!share) await file.delete();
      }
    } catch (error) {
      _notice('Не удалось экспортировать текст: $error');
    } finally {
      if (restore && !share && mounted) await _showFloating();
    }
  }

  Future<void> _reportMenu() async {
    if (_report == null) {
      _notice('Поставьте метки начала и конца долгими нажатиями в терминале.');
      return;
    }
    await _openMenuWindow();
    if (!mounted) return;
    final action = await showMenu<String>(
      context: context,
      position: const RelativeRect.fromLTRB(12, 72, 12, 12),
      items: const [
        PopupMenuItem(value: 'parts', child: Text('Показать фрагменты')),
        PopupMenuItem(value: 'file', child: Text('Сохранить TXT')),
        PopupMenuItem(value: 'share', child: Text('Поделиться TXT')),
      ],
    );
    await _closeMenuWindow();
    switch (action) {
      case 'parts':
        setState(() {
          _fragments = _report!.fragments(_prefs.clipBytes);
          _fragment = -1;
        });
      case 'file':
        await _export(share: false);
      case 'share':
        await _export(share: true);
    }
  }

  Widget _control(
    String label,
    VoidCallback? onTap, {
    VoidCallback? onLongPress,
  }) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 1),
    child: OutlinedButton(
      onPressed: onTap,
      onLongPress: onLongPress,
      style: OutlinedButton.styleFrom(
        foregroundColor: Colors.white,
        backgroundColor: const Color(0xff293836),
        disabledBackgroundColor: const Color(0xff1a2524),
        minimumSize: const Size(16, 16),
        padding: const EdgeInsets.symmetric(horizontal: 3),
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        side: const BorderSide(color: Color(0xff4a5b59)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(3)),
        textStyle: const TextStyle(fontSize: 8, fontWeight: FontWeight.w600),
      ),
      child: label == '⌨' ? const Row(mainAxisSize: MainAxisSize.min, children: [Icon(Icons.crop_square, size: 7), Icon(Icons.crop_square, size: 7)]) : Text(label, maxLines: 1),
    ),
  );

  Widget _toolbar(Terminal? terminal) {
    final parts = _fragments;
    final List<Widget> buttons;
    if (_selecting) {
      buttons = [
        _control('Копировать', _copySelection),
        _control('До конца', () => _viewport.currentState?.selectToEnd()),
        _control('Отмена', () => _viewport.currentState?.clearSelection()),
        _control('Вниз', () => _viewport.currentState?.toLive()),
      ];
    } else if (parts != null) {
      final last = _fragment == parts.length - 1;
      buttons = [
        if (!last)
          _control(
            _fragment < 0 ? 'Копировать первый фрагмент' : 'Следующий фрагмент',
            () => _copyPart(_fragment + 1),
          ),
        _control('${_fragment + 1}/${parts.length}', null),
        if (_fragment > 0) _control('←', () => _copyPart(_fragment - 1)),
        if (_fragment >= 0) _control('Повтор', () => _copyPart(_fragment)),
        _control('TXT', _reportMenu),
        _control(
          last ? 'Готово' : 'Отмена',
          () => setState(() => _fragments = null),
        ),
      ];
    } else {
      buttons = [
        _control('Копировать', _reportMenu),
        _control('Вставить', _draftBusy ? null : () => _paste(terminal)),
        _pendingDraft.isPending && !_sendingDraft
            ? _control('Отмена', () => _cancelPendingDraft('Отправка отменена. Текст сохранён.'))
            : _control('Ввод', _sendingDraft ? null : () => _editDraft(terminal)),
        _control('Enter', !_draftBusy && (_ready || _draft.text.isNotEmpty) ? () => _enter(terminal) : null),
        _control(
          'Esc',
          _ready ? () => terminal?.keyInput(TerminalKey.escape) : null,
        ),
        _control('Ctrl+C', _ready ? () => terminal?.textInput('\x03') : null),
      ];
    }
    return SizedBox(
      height: 18,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final normal = !_selecting && parts == null;
          final buttonWidth = constraints.hasBoundedWidth
              ? max(56.0, (constraints.maxWidth - 6) / 6)
              : 56.0;
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: Row(
              children: normal
                  ? buttons.map((button) => SizedBox(width: buttonWidth, child: button)).toList()
                  : buttons,
            ),
          );
        },
      ),
    );
  }

  Widget _icon(IconData icon, String label, VoidCallback onTap) => IconButton(
    onPressed: onTap,
    tooltip: label,
    padding: EdgeInsets.zero,
    constraints: const BoxConstraints.tightFor(width: 24, height: 20),
    iconSize: 12,
    icon: Icon(icon),
  );

  Widget _strip() => Align(
    alignment: Alignment.centerRight,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _setExpanded(true),
      onVerticalDragUpdate: (event) {
        _prefs.edgeY =
            (_prefs.edgeY + event.delta.dy / max(200, _layoutScreenHeight))
                .clamp(.35, .98);
        _scheduleResize();
      },
      onVerticalDragEnd: (_) => _save(),
      onHorizontalDragUpdate: (event) {
        final next = (_width - event.delta.dx / 180).clamp(.045, 1.0);
        setState(() {
          _gesturing = true;
          _width = next;
        });
      },
      onHorizontalDragEnd: (event) =>
          _setExpanded(_width > .24 || (event.primaryVelocity ?? 0) < -250),
      onHorizontalDragCancel: () => _setExpanded(false),
      child: const ScrollEdgeHandle(),
    ),
  );

  String get _historyTmux {
    final target = _session?.displayName;
    final profile = _session?.pendingProfile ??
        (_profile?.target == target ? _profile : null);
    return (profile != null ? profile.tmuxSession ?? '' : _prefs.tmux).trim();
  }

  bool get _hasTmuxHistory => _historyTmux.isNotEmpty;

  Future<void> _openHistory() async {
    if (_readingHistory || _history != null || !_hasTmuxHistory) return;
    final tab = _terminalTab.currentState;
    if (tab == null) return;
    final epoch = ++_historyEpoch;
    setState(() => _readingHistory = true);
    try {
      final target = _session?.displayName;
      if (target != null) {
        final directory = await ScrollSessionArchive.location(target, _historyTmux);
        final page = await ScrollSessionArchive.page(directory);
        if (!mounted || epoch != _historyEpoch || tab != _terminalTab.currentState) return;
        if (page.text.isNotEmpty) {
          final history = _snapshot(page.text);
          _viewport.currentState?.clearSelection();
          setState(() {
            _archiveStart = page.start;
            _archiveEnd = _archiveLimit = page.end;
            _history = history;
            _readingHistory = false;
          });
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && identical(_history, history)) {
              _viewport.currentState?.enterHistory();
            }
          });
          return;
        }
      }
      if (!_ready) throw StateError('Архив ещё пуст.');
      // Do not race a watchdog capture on the same SSH channel.
      for (var i = 0; tab.historyBusy && i < 80; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        if (!mounted || epoch != _historyEpoch || tab != _terminalTab.currentState) return;
      }
      final text = await tab.captureHistory(start: -2000);
      if (!mounted || epoch != _historyEpoch || _terminalTab.currentState != tab) return;
      ScrollDiag.event('SCROLL_HISTORY_LINES', historyLineCount(text));
      if (text.isEmpty) throw StateError('Empty history snapshot');
      final history = _snapshot(text);
      _viewport.currentState?.clearSelection();
      setState(() {
        _history = history;
        _archiveStart = null;
        _historyStart = -2000;
        _historyAtStart = historyLineCount(text) < historyPageSize;
        _readingHistory = false;
      });
      WidgetsBinding.instance.addPostFrameCallback(
        (_) {
          if (mounted && identical(_history, history)) {
            _viewport.currentState?.enterHistory();
          }
        },
      );
    } catch (_) {
      if (!mounted || epoch != _historyEpoch) return;
      setState(() => _readingHistory = false);
      _notice('Не удалось получить историю tmux. Текущий вывод сохранён.');
    } finally {
      if (mounted && epoch == _historyEpoch && _readingHistory) setState(() => _readingHistory = false);
    }
  }

  Future<void> _olderHistory() => _pageHistory(true);
  Future<void> _newerHistory() => _pageHistory(false);

  Future<void> _pageHistory(bool older) async {
    final tab = _terminalTab.currentState;
    final previous = _history;
    if (previous == null || _readingHistory || _selecting) return;
    if (_archiveStart != null) {
      await _pageArchive(older);
      return;
    }
    if (tab == null || tab.historyBusy) return;
    if (older && _historyAtStart) return;
    if (!older && _historyStart == -2000) return;
    final epoch = ++_historyEpoch;
    setState(() => _readingHistory = true);
    try {
      final start = _historyStart + (older ? -2000 : 2000);
      final page = await tab.captureHistory(start: start, end: start + 1999);
      if (!mounted || epoch != _historyEpoch || _history != previous || tab != _terminalTab.currentState) return;
      ScrollDiag.event('SCROLL_HISTORY_LINES', historyLineCount(page));
      if (page.isEmpty) { setState(() => _historyAtStart = true); return; }
      final snapshot = _snapshot(page);
      setState(() { _historyStart = start; _historyAtStart = historyLineCount(page) < historyPageSize; _history = snapshot; });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || epoch != _historyEpoch || !identical(_history, snapshot)) return;
        if (older) { _viewport.currentState?.toHistoryEnd(); } else { _viewport.currentState?.toStart(); }
      });
    } catch (_) {
      if (mounted && epoch == _historyEpoch) _notice('Не удалось загрузить страницу истории.');
    } finally {
      if (mounted && epoch == _historyEpoch) setState(() => _readingHistory = false);
    }
  }

  Future<void> _pageArchive(bool older) async {
    final target = _session?.displayName;
    final start = _archiveStart;
    final previous = _history;
    if (target == null || start == null || previous == null) return;
    if (older ? start == 0 : _archiveEnd >= _archiveLimit) return;
    final end = older ? start : min(_archiveEnd + historyPageSize, _archiveLimit);
    final epoch = ++_historyEpoch;
    setState(() => _readingHistory = true);
    try {
      final directory = await ScrollSessionArchive.location(target, _historyTmux);
      final page = await ScrollSessionArchive.page(directory,
        end: end, size: older ? historyPageSize : end - _archiveEnd);
      if (!mounted || epoch != _historyEpoch || _history != previous) return;
      if (page.text.isEmpty) return;
      final snapshot = _snapshot(page.text);
      setState(() {
        _archiveStart = page.start;
        _archiveEnd = page.end;
        _history = snapshot;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || epoch != _historyEpoch || !identical(_history, snapshot)) return;
        if (older) {
          _viewport.currentState?.toHistoryEnd();
        } else {
          _viewport.currentState?.toStart();
        }
      });
    } catch (_) {
      if (mounted && epoch == _historyEpoch) _notice('Не удалось прочитать архив Свитка.');
    } finally {
      if (mounted && epoch == _historyEpoch) setState(() => _readingHistory = false);
    }
  }

  Terminal _snapshot(String text) {
    final snapshot = Terminal(maxLines: 32768);
    final live = _liveTerminal;
    if (live != null) snapshot.resize(live.viewWidth, live.viewHeight);
    snapshot.write(ScrollAnsiPalette().push(scrollHistoryAnsi(text)));
    return snapshot;
  }

  Future<void> _pollCurrentOutput() async {
    final tab = _terminalTab.currentState;
    final live = _liveTerminal;
    final epoch = _historyEpoch;
    bool canApply() => mounted && _ready && _expanded && _menuDepth == 0 &&
        !_rawLive && _history == null && !_readingHistory && !_selecting &&
        !_gesturing && !_zooming && epoch == _historyEpoch &&
        tab == _terminalTab.currentState && identical(live, _liveTerminal) &&
        _viewport.currentState?.canRefreshLive == true;
    if (!Platform.isAndroid || tab == null || live == null || tab.historyBusy ||
        !canApply() || !_hasTmuxHistory) {
      return;
    }
    if (await _liveHistory.refresh(
      live, () => tab.captureHistory(recent: true), canApply,
    ) && canApply()) {
      ScrollDiag.event('SCROLL_LIVE_HISTORY_LINES', _liveHistory.lineCount);
      setState(() {});
    }
  }

  void _live() => _showLive(raw: _rawLive);

  void _jumpToEnd() {
    final terminal = _liveTerminal;
    if (_ready && _hasTmuxHistory &&
        _terminalTab.currentState?.ownsShell == true && terminal != null) {
      terminal.keyInput(TerminalKey.end, ctrl: true);
    }
    _live();
  }

  void _showLive({required bool raw}) {
    _viewport.currentState?.clearSelection();
    final epoch = ++_historyEpoch;
    setState(() {
      _history = null;
      _archiveStart = null;
      _readingHistory = false;
      _rawLive = raw;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || epoch != _historyEpoch || _history != null) return;
      _viewport.currentState?.toLive();
      if (!raw) unawaited(_pollCurrentOutput());
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _recordNativeGeometry() async {
    try {
      final values = await ScrollClipboard.channel.invokeListMethod<int>('overlayGeometry');
      if (values == null || values.length != 3) return;
      ScrollDiag.event('OVERLAY_SCREEN_Y_PX', values[0]);
      ScrollDiag.event('OVERLAY_HEIGHT_PX', values[1]);
      ScrollDiag.event('STATUS_BAR_BOTTOM_PX', values[2]);
    } catch (_) {
      ScrollDiag.event('OVERLAY_GEOMETRY_UNAVAILABLE');
    }
  }

  Widget _chrome(Terminal? terminal) {
    _liveTerminal = terminal;
    final mirror = !_rawLive && _session != null && _hasTmuxHistory ? _liveHistory.terminal : null;
    final showStrip = widget.overlay && _floating && !_expanded && _menuDepth == 0;
    final hidePanel = showStrip;
    if (widget.overlay && !hidePanel && _menuDepth == 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_expanded || _menuDepth != 0) return;
        final box = _headerKey.currentContext?.findRenderObject();
        if (box is! RenderBox || !box.hasSize) return;
        final y = box.localToGlobal(Offset.zero).dy.round();
        final height = box.size.height.round();
        final inset = MediaQuery.viewPaddingOf(_headerKey.currentContext!).top.round();
        final geometry = '$y:$height:$inset';
        if (_lastHeaderGeometry == geometry) return;
        _lastHeaderGeometry = geometry;
        ScrollDiag.event('HEADER_LOCAL_Y_DP', y);
        ScrollDiag.event('HEADER_HEIGHT_DP', height);
        ScrollDiag.event('HEADER_VIEW_INSET_DP', inset);
        unawaited(_recordNativeGeometry());
      });
    }
    return Listener(
      onPointerDown: (event) { if (!hidePanel && _menuDepth == 0 && !_selecting && _swipePointer == null) { _swipePointer = event.pointer; _swipeStart = event.position; } else { _swipeStart = null; } },
      onPointerCancel: (event) { if (_swipePointer == event.pointer) { _swipePointer = null; _swipeStart = null; } },
      onPointerUp: (event) { if (_swipePointer != event.pointer) return; final start = _swipeStart; _swipePointer = null; _swipeStart = null; if (start == null || _selecting || _zooming || _menuDepth != 0) return; final delta = event.position - start; if (delta.dx > 36 && delta.dx > delta.dy.abs() * 2) unawaited(_setExpanded(false)); },
      child: Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: hidePanel,
          child: IgnorePointer(
            ignoring: hidePanel,
            child: ColoredBox(
              color: _menuDepth > 0 ? const Color(0xff101817) : Colors.transparent,
              child: DecoratedBox(
              decoration: BoxDecoration(
                color: Color.fromRGBO(
                  10,
                  17,
                  16,
                  _prefs.opacity,
                ),
              ),
              child: SafeArea(
                // WindowManager already anchors the floating panel immediately
                // below the status bar; do not apply a second top inset.
                top: !widget.overlay && !_floating,
                bottom: !widget.overlay && !_floating,
                minimum: EdgeInsets.only(
                  top: widget.overlay || _floating ? 0 : MediaQuery.viewPaddingOf(context).top,
                ),
                child: Column(
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      child: SizedBox(
                        key: _headerKey,
                        height: 24,
                        child: Row(
                        children: [
                          _icon(
                            Icons.power_settings_new,
                            'Подключение',
                            _power,
                          ),
                          Expanded(
                            child: Text(
                              _history == null
                                  ? '$_agentName · $_status${mirror != null ? (_ready ? ' · Live' : ' · tmux') : ''}'
                                      '${_sendingDraft ? ' · Передача…' : _pendingDraft.isPending ? ' · Очередь 1' : _draftFailure != null ? ' · Проверьте отправку' : ''}'
                                  : '$_agentName · ${_archiveStart != null ? 'Архив' : 'История tmux'}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: _ready ? scrollGreen : Colors.white70,
                                fontSize: 10,
                              ),
                            ),
                          ),
                          _icon(Icons.settings, 'Настройки', _settings),
                          _icon(
                            Icons.keyboard_double_arrow_right,
                            'Свернуть',
                            () => _setExpanded(false),
                          ),
                        ],
                      ),
                      ),
                    ),
                    Expanded(
                      child: Row(
                        children: [
                          Expanded(
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                if (terminal != null)
                                  ScrollTerminal(
                                    key: _viewport,
                                    terminal: _history ?? mirror ?? terminal,
                                    resize:
                                        !hidePanel && _menuDepth == 0 && !_gesturing &&
                                        (!_zooming || _history != null || mirror != null),
                                    fontSize: _prefs.fontSize,
                                    onAlternateHistory: _history == null && _hasTmuxHistory ? _openHistory : null,
                                    onOlder: _history != null ? _olderHistory : null,
                                    onNewer: _history != null ? _newerHistory : null,
                                    onZoom: (size) => setState(() {
                                      _zooming = true;
                                      _prefs.fontSize = size;
                                    }),
                                    onZoomEnd: () {
                                      setState(() => _zooming = false);
                                      _save();
                                    },
                                    color: _prefs.pink
                                        ? scrollPink
                                        : scrollGreen,
                                    onSelection: (value) {
                                      if (mounted && _selecting != value) {
                                        setState(() => _selecting = value);
                                      }
                                    },
                                    onNotice: _notice,
                                  )
                                else
                                  Center(
                                    child: TextButton(
                                      key: _connectionsControlKey,
                                      onPressed: _connections,
                                      child: const Text('Подключения'),
                                    ),
                                  ),
                                if (_noticeText != null)
                                  Align(
                                    alignment: Alignment.topCenter,
                                    child: IgnorePointer(
                                      child: Container(
                                        padding: const EdgeInsets.all(6),
                                        color: const Color(0xf024302e),
                                        child: Text(
                                          _noticeText!,
                                          style: const TextStyle(fontSize: 12),
                                        ),
                                      ),
                                    ),
                                  ),

                              ],
                            ),
                          ),
                          if (_floating)
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onVerticalDragUpdate: (event) => setState(
                                () => _prefs.opacity =
                                    (_prefs.opacity - event.delta.dy / 220)
                                        .clamp(.08, 1.0),
                              ),
                              onVerticalDragEnd: (_) => _save(),
                              child: const SizedBox(
                                width: 10,
                                child: Center(
                                  child: VerticalDivider(
                                    width: 4,
                                    color: Color(0xff68847d),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (terminal != null) SizedBox(height: 20, child: Row(children: [
                      if (_history == null && _hasTmuxHistory) _icon(_readingHistory ? Icons.hourglass_empty : Icons.history, 'Архив / история', _openHistory),
                      const Spacer(),
                      if (_ready && _hasTmuxHistory) _icon(Icons.terminal, 'Интерактивный терминал (PTY)', () => _showLive(raw: true)),
                      _icon(Icons.vertical_align_bottom, 'Вернуться к текущему выводу', _jumpToEnd),
                    ])),
                    _toolbar(terminal),
                    if (_floating)
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onVerticalDragUpdate: (event) {
                          setState(
                            () => _prefs.height =
                                (_prefs.height +
                                        event.delta.dy / _layoutScreenHeight)
                                    .clamp(.08, .88),
                          );
                          _scheduleResize();
                        },
                        onVerticalDragEnd: (_) => _save(),
                        child: const SizedBox(
                          height: 24,
                          width: double.infinity,
                          child: Center(
                            child: SizedBox(
                              width: 48,
                              child: Divider(color: Color(0xff68847d)),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        ),
        if (hidePanel) _strip(),
      ],
    ));
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.overlay) {
      // Never leave an invisible Activity intercepting taps if startup fails.
      return Scaffold(
        backgroundColor: const Color(0xff101817),
        body: Center(child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_noticeText ?? 'Запуск Свитка…'),
            TextButton(onPressed: _launchInProgress ? null : _launchOverlay, child: const Text('Повторить')),
            TextButton(onPressed: ScrollAndroid.exitApplication, child: const Text('Выход')),
          ],
        )),
      );
    }
    if (_preferences == null) {
      return Scaffold(backgroundColor: widget.overlay ? Colors.transparent : null, body: widget.overlay ? const SizedBox.shrink() : const Center(child: CircularProgressIndicator()));
    }
    final session = _session;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Stack(children: [
        if (_backgroundProfile != null)
          Offstage(child: ConnectScreen(
            returnResult: true,
            scrollTmux: _prefs.tmux,
            autoProfile: _backgroundProfile,
            ensureService: _ensureBackgroundService,
            quiet: true,
            onBackgroundResult: _backgroundResult,
          )),
        Positioned.fill(child: _floating && !widget.overlay
          ? const SizedBox.shrink()
          : session == null ? _chrome(null)
          : TerminalTab(
              key: _terminalTab,
              session: session,
              onDisconnected: () {},
              scrollBuilder: (_, terminal, _) => _chrome(terminal),
              onShellReady: () => _onReady(session),
              onConnectionClosed: (reason) => _onClosed(session, reason),
              onConnectionError: (reason) =>
                  _onClosed(session, reason, error: true),
            )),
      ]),
    );
  }
}

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:iroh_ssh_app/models/connection_target.dart';
import 'package:iroh_ssh_app/models/connection_type.dart';
import 'package:iroh_ssh_app/models/tab_kind.dart';
import 'package:iroh_ssh_app/screens/qr_scanner_screen.dart';
import '../scroll/clipboard.dart';
import '../scroll/pairing.dart';
import 'package:iroh_ssh_app/services/connection_storage.dart';
import 'package:iroh_ssh_app/services/connection_profile_selection.dart';
import 'package:iroh_ssh_app/services/key_storage.dart';
import 'package:iroh_ssh_app/services/identity_selection.dart';
import 'package:iroh_ssh_app/services/open_keychain.dart';
import 'package:iroh_ssh_app/services/scroll_diag.dart';
import 'package:iroh_ssh_app/services/session_messages.dart';
import 'package:iroh_ssh_app/services/session_service.dart';
import 'package:iroh_ssh_app/services/settings_storage.dart';
import 'package:iroh_ssh_app/src/rust/api/simple.dart';
import 'package:iroh_ssh_app/screens/settings_screen.dart';
import 'package:iroh_ssh_app/models/ssh_session_info.dart';
import 'package:iroh_ssh_app/screens/sessions_screen.dart';
import 'package:iroh_ssh_app/widgets/network_settings_editor.dart';

Future<void> ensureScrollServiceStarted({required bool activityAttached}) async {
    if (!Platform.isAndroid) return;

    final running = await FlutterForegroundTask.isRunningService;
    if (!running) {
      if (!activityAttached) throw StateError('Запустите SSH-сервис через Android Activity.');
      FlutterForegroundTask.init(
        androidNotificationOptions: AndroidNotificationOptions(
          channelId: 'iroh_ssh_foreground',
          channelName: 'SSH Session',
          channelDescription: 'Keeps SSH sessions alive in the background',
          channelImportance: NotificationChannelImportance.LOW,
          priority: NotificationPriority.LOW,
        ),
        iosNotificationOptions: const IOSNotificationOptions(),
        foregroundTaskOptions: ForegroundTaskOptions(
          eventAction: ForegroundTaskEventAction.nothing(),
          autoRunOnBoot: false,
          autoRunOnMyPackageReplaced: false,
          allowWakeLock: true,
          allowWifiLock: true,
        ),
      );

      if (activityAttached) await FlutterForegroundTask.requestNotificationPermission();
      final result = await FlutterForegroundTask.startService(
        // dataSync covers the file transfers; specialUse keeps SSH sessions alive.
        serviceTypes: const [
          ForegroundServiceTypes.dataSync,
          ForegroundServiceTypes.specialUse,
        ],
        notificationTitle: 'Свиток',
        notificationText: 'Connecting...',
        notificationButtons: [
          NotificationButton(id: 'close_overlay', text: 'Закрыть шторку'),
          NotificationButton(id: 'disconnect_all', text: 'Disconnect all'),
        ],
        callback: startCallback,
      );
      if (!await FlutterForegroundTask.isRunningService) {
        throw StateError('SSH service failed to start: $result');
      }
    }
  }


class ConnectScreen extends StatefulWidget {
  final bool returnResult;
  final Future<String?> Function()? scanQr;
  final Future<void> Function()? ensureService;
  @visibleForTesting
  final Future<bool> Function(SchoolboyQr qr, StoredKey key)? registerKey;
  @visibleForTesting
  final Future<void> Function(String target, SavedConnection profile)? connectPaired;
  final SavedConnection? autoProfile;
  final String? scrollTmux;
  final ValueChanged<String>? onTmuxChanged;
  final bool quiet;
  final ValueChanged<SshSessionInfo?>? onBackgroundResult;
  final List<SshSessionInfo> existingSessions;

  const ConnectScreen({
    super.key,
    this.returnResult = false,
    this.scanQr,
    this.ensureService,
    this.registerKey,
    this.connectPaired,
    this.autoProfile,
    this.scrollTmux,
    this.onTmuxChanged,
    this.quiet = false,
    this.onBackgroundResult,
    this.existingSessions = const [],
  });

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  VoidCallback? _cancelBackgroundWait;
  final _scannerButton = GlobalKey();
  Offset? _lastScannerPosition;
  final _targetController = TextEditingController();
  late final _tmux = TextEditingController(text: widget.scrollTmux ?? '');
  ConnectionType _connectionType = ConnectionType.iroh;
  TabKind _tabKind = TabKind.terminal;
  bool _overrideRelays = false;
  bool _useDefaultRelays = true;
  List<String> _customRelayUrls = [];
  bool _connecting = false;
  bool _scanning = false;
  bool _pairing = false;
  String? _error;
  String? _targetError;
  List<SavedConnection> _savedConnections = [];
  List<AvailableIdentity> _availableIdentities = [];
  List<String> _selectedIdentityIds = [];
  bool _identitySelectionEdited = false;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  Future<void> _initialize() async {
    try {
      await Future.wait([_loadConnections(), _loadIdentityOptions(), _initConnectionType()]);
      final profile = widget.autoProfile;
      if (mounted && profile != null) _onSavedConnectionTap(profile);
    } catch (error) {
      if (!mounted) return;
      if (widget.onBackgroundResult != null) {
        _finishBackground(null);
      } else {
        setState(() => _error = 'Не удалось загрузить параметры подключения: $error');
      }
    }
  }

  Future<void> _initConnectionType() async {
    final type = await _computeDefaultConnectionType();
    if (mounted) {
      setState(() {
        _connectionType = type;
        if (!_identitySelectionEdited) _selectIdentitiesForTarget();
      });
    }
  }

  Future<ConnectionType> _computeDefaultConnectionType() async {
    final sessions = widget.existingSessions;
    if (sessions.isNotEmpty) {
      final counts = <ConnectionType, int>{};
      for (final s in sessions) {
        counts[s.connectionType] = (counts[s.connectionType] ?? 0) + 1;
      }
      final threshold = (sessions.length * 2 / 3).ceil();
      for (final entry in counts.entries) {
        if (entry.value >= threshold) {
          return entry.key;
        }
      }
    }
    final settings = await SettingsStorage.instance.load();
    if (settings.lastConnectionType != null) {
      return ConnectionType.values
              .where((e) => e.name == settings.lastConnectionType)
              .firstOrNull ??
          ConnectionType.iroh;
    }
    return ConnectionType.iroh;
  }

  Future<void> _persistLastConnectionType(ConnectionType type) async {
    final settings = await SettingsStorage.instance.load();
    await SettingsStorage.instance.save(
      settings.copyWith(
        useDefaultRelays: settings.useDefaultRelays,
        customRelayUrls: settings.customRelayUrls,
        terminalFontSize: settings.terminalFontSize,
        terminalTheme: settings.terminalTheme,
        barPosition: settings.barPosition,
        tabViewStyle: settings.tabViewStyle,
        lastConnectionType: type.name,
      ),
    );
  }

  Future<void> _loadConnections() async {
    final connections = await ConnectionStorage.instance.list();
    if (mounted) {
      setState(() {
        _savedConnections = connections;
        if (!_identitySelectionEdited) _selectIdentitiesForTarget();
      });
    }
  }

  Future<void> _loadIdentityOptions() async {
    final keys = await KeyStorage.instance.listKeys();
    final external = Platform.isAndroid
        ? await OpenKeychainStorage.instance.listKeys()
        : const <OpenKeychainKey>[];
    if (!mounted) return;
    setState(() {
      _availableIdentities = availableIdentities(keys, external);
      if (!_identitySelectionEdited) _selectIdentitiesForTarget();
    });
  }

  void _selectIdentitiesForTarget() {
    SavedConnection? saved;
    try {
      final formatted = ConnectionTarget.parse(
        _targetController.text,
        _connectionType,
      ).formatted;
      saved = _savedConnections
          .where((connection) =>
              connection.connectionType == _connectionType &&
              connection.target == formatted)
          .firstOrNull;
    } on FormatException {
      // Target entry is incomplete.
    }
    _selectedIdentityIds = selectConnectionIdentities(
      type: _connectionType,
      target: _targetController.text,
      availableIds: _availableIdentities.map((key) => key.id),
      saved: saved,
      scroll: widget.scrollTmux != null,
    );
  }

  Future<void> _openSettings() async {
    await Navigator.of(context)
        .push<void>(MaterialPageRoute(builder: (_) => SettingsScreen(upstreamUpdates: widget.scrollTmux == null, scanQr: widget.scanQr)));
    await _loadIdentityOptions();
  }

  Future<void> _pasteTarget() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted || data == null) return;
    setState(() {
      _targetController.text = data.text?.trim() ?? '';
      _targetController.selection = TextSelection.collapsed(
        offset: _targetController.text.length,
      );
      _targetError = null;
      _identitySelectionEdited = false;
      _selectIdentitiesForTarget();
    });
  }

  Future<void> _scanTarget() async {
    if (_scanning || _pairing || _connecting) return;
    setState(() {
      _scanning = true;
      _error = null;
    });
    final String? result;
    try {
      result = widget.scanQr != null
          ? await widget.scanQr!()
          : await Navigator.of(context).push<String>(
              MaterialPageRoute(builder: (_) => const QrScannerScreen()),
            );
    } catch (e) {
      if (mounted) setState(() => _error = 'Не удалось открыть камеру: $e');
      return;
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
    // Use a non-nullable value in the closures below. In particular a
    // result assigned inside try/catch is not promoted inside setState.
    final String scanned = result ?? '';
    if (scanned.isEmpty || !mounted) return;
    if (_pairing || _connecting) return;
    if (widget.scrollTmux != null) {
      try {
        final qr = SchoolboyQr.parse(scanned);
        if (qr != null) {
          if (qr.sample) {
            setState(() {
              _connectionType = ConnectionType.iroh;
              _targetController.text = qr.target;
              _tmux.text = qr.tmux;
              _error = 'Тестовый QR. Для сопряжения откройте свежий QR в лаунчере.';
            });
            return;
          }
          await _pair(qr);
          return;
        }
      } on FormatException catch (error) {
        setState(() => _error = error.message.toString());
        return;
      }
    }
    setState(() {
      _targetController.text = scanned.trim();
      _error = null;
      _targetError = null;
      _identitySelectionEdited = false;
      _selectIdentitiesForTarget();
    });
  }

  Future<void> _pair(SchoolboyQr qr) async {
    setState(() {
      _pairing = true;
      _connectionType = ConnectionType.iroh;
      _tabKind = TabKind.terminal;
      _targetController.text = qr.target;
      _tmux.text = qr.tmux;
      _targetError = null;
      _error = null;
    });
    try {
      ScrollDiag.event(qr.username == 'student' ? 'PAIR_AGENT_STUDENT' : qr.username == 'schoolboy' ? 'PAIR_AGENT_SCHOOLBOY' : 'PAIR_AGENT_OTHER');
      final profiles = await ConnectionStorage.instance.list();
      if (profiles.any((profile) =>
          profile.connectionType == ConnectionType.iroh &&
          profile.endpointId == qr.endpoint &&
          profile.hostKey != null &&
          profile.hostKey != qr.hostKey)) {
        throw const FormatException('Ключ SSH-хоста отличается от сохранённого.');
      }
      final keys = KeyStorage.instance;
      final name = '${qr.username}-${qr.endpoint}';
      final identityId = localIdentityId(name);
      final existing = (await keys.listKeys()).where((key) => key.name == name).firstOrNull;
      final key = existing ?? await keys.generateKey(name);
      ScrollDiag.event(existing == null ? 'PAIR_KEY_CREATED' : 'PAIR_KEY_REUSED');
      final matchingSaved = profiles
          .where((saved) =>
              saved.connectionType == ConnectionType.iroh &&
              saved.endpointId == qr.endpoint &&
              saved.username == qr.username &&
              saved.tmuxSession == qr.tmux &&
              saved.hostKey == qr.hostKey &&
              (saved.identityIds == null ||
                  saved.identityIds!.contains(identityId)))
          .firstOrNull;
      final profile = SavedConnection(
        target: qr.target,
        profileId: matchingSaved?.profileId,
        name: matchingSaved?.name ?? qr.name,
        colorScheme: matchingSaved?.colorScheme,
        overrideRelays: matchingSaved?.overrideRelays ?? false,
        useDefaultRelays: matchingSaved?.useDefaultRelays ?? true,
        customRelayUrls: matchingSaved?.customRelayUrls ?? const [],
        identityIds: [identityId],
        hostKey: qr.hostKey,
        tmuxSession: qr.tmux,
        irohPort: qr.port,
      );
      Future<void> connectWithProfile(SavedConnection targetProfile) async {
        ScrollDiag.event('PAIR_SSH_BEGIN');
        final hook = widget.connectPaired;
        if (hook != null) {
          await hook(qr.target, targetProfile);
        } else {
          await _connectTo(
            qr.target,
            overrideRelays: targetProfile.overrideRelays,
            useDefaultRelays: targetProfile.useDefaultRelays,
            customRelayUrls: targetProfile.customRelayUrls,
            pairedProfile: targetProfile,
          );
        }
      }
      final bool registered;
      try {
        registered = await (widget.registerKey ?? registerSchoolboyKey)(qr, key);
      } on PairingTransportException {
        if (existing == null || matchingSaved == null) rethrow;
        // A previously paired station already has a pinned profile and local
        // key. Verify via SSH instead of failing solely because the temporary
        // pairing channel is unreachable or expired.
        ScrollDiag.event('PAIR_TRANSPORT_FALLBACK_SSH');
        if (mounted) await connectWithProfile(profile);
        return;
      }
      if (registered) {
        await ConnectionStorage.instance.save(profile);
        ScrollDiag.event('PAIR_PROFILE_SAVED');
      } else {
        // The public key may already be committed in authorized_keys even when
        // the ACK was lost, delayed, or malformed. Verify via SSH with the same
        // key and pinned host key; ScrollHome._onReady saves the profile only
        // after SSH authentication succeeds.
        ScrollDiag.event('PAIR_UNCONFIRMED_SSH_VERIFY');
      }
      if (mounted) await connectWithProfile(profile);
    } on PairingRejected {
      if (mounted) setState(() => _error = 'Сопряжение отклонено. Откройте свежий QR на ноутбуке.');
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message.toString());
    } catch (_) {
      if (mounted) setState(() => _error = 'Не удалось подготовить ключ сопряжения.');
    } finally {
      if (mounted) setState(() => _pairing = false);
    }
  }

  @override
  void dispose() {
    _cancelBackgroundWait?.call();
    _targetController.dispose();
    _tmux.dispose();
    super.dispose();
  }


  void _finishBackground(SshSessionInfo? result) {
    final callback = widget.onBackgroundResult;
    if (callback != null) {
      callback(result);
    } else {
      Navigator.of(context).pop(result);
    }
  }

  Future<void> _connectTo(
    String target, {
    ConnectionType connectionType = ConnectionType.iroh,
    TabKind kind = TabKind.terminal,
    bool overrideRelays = false,
    bool useDefaultRelays = true,
    List<String> customRelayUrls = const [],
    SavedConnection? pairedProfile,
  }) async {
    if (_connecting) return;
    final scroll = widget.scrollTmux != null;
    final tmuxName = scroll && kind == TabKind.terminal && connectionType != ConnectionType.local
        ? pairedProfile?.tmuxSession ?? _tmux.text.trim() : null;
    if (tmuxName != null && !RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(tmuxName)) {
      if (widget.quiet) {
        _finishBackground(null);
      } else {
        setState(() => _error = 'Введите имя существующей сессии tmux.');
      }
      return;
    }
    final selectedIdentityIds = connectionType == ConnectionType.local
        ? <String>[]
        : List<String>.of(pairedProfile?.identityIds ?? _selectedIdentityIds);
    final String username;
    final String? endpointId;
    final String? sshHost;
    final int? sshPort;
    final String savedTarget;

    switch (connectionType) {
      case ConnectionType.iroh || ConnectionType.ssh:
        ConnectionTarget parsed;
        try {
          parsed = ConnectionTarget.parse(target, connectionType);
        } on FormatException catch (e) {
          setState(() {
            _targetError = e.message.toString();
            _error = null;
          });
          if (widget.onBackgroundResult != null) _finishBackground(null);
          return;
        }
        username = parsed.username;
        endpointId = connectionType == ConnectionType.iroh
            ? parsed.endpointId
            : null;
        sshHost = connectionType == ConnectionType.ssh ? parsed.host : null;
        sshPort = connectionType == ConnectionType.ssh ? parsed.port : null;
        savedTarget = parsed.formatted;

      case ConnectionType.local:
        username = '';
        endpointId = null;
        sshHost = null;
        sshPort = null;
        savedTarget = '';
    }

    final pinned = pairedProfile ?? _savedConnections
        .where((item) => item.target == savedTarget && item.hostKey != null)
        .firstOrNull;
    setState(() {
      _connecting = true;
      _error = null;
      _targetError = null;
      if (connectionType != ConnectionType.local) {
        _targetController.text = savedTarget;
      }
    });

    unawaited(_persistLastConnectionType(connectionType).catchError((Object error) {
      ScrollDiag.event('CONNECT_SETTINGS_WRITE_FAILED');
    }));
    ScrollDiag.event('CONNECT_PREPARE');

    try {
      final keys = await KeyStorage.instance.listKeys();
      final openKeychainKeys = Platform.isAndroid
          ? await OpenKeychainStorage.instance.listKeys()
          : const <OpenKeychainKey>[];
      final available = availableIdentities(keys, openKeychainKeys);
      if (scroll && connectionType != ConnectionType.local && selectedIdentityIds.isEmpty) {
        throw StateError('Для подключения нужен SSH-ключ. Выберите ключ в настройках подключения или отсканируйте свежий QR.');
      }
      ScrollDiag.event('CONNECT_IDENTITIES', selectedIdentityIds.length);
      if (selectedIdentityIds.any(
        (id) => !available.any((key) => key.id == id),
      )) {
        throw StateError(
          'An SSH key is missing. Choose another key for this connection.',
        );
      }
      final selectedKeyNames = [
        for (final id in selectedIdentityIds)
          if (id.startsWith('local:')) id.substring('local:'.length),
      ];
      final selectedExternalKeys = [
        for (final id in selectedIdentityIds)
          for (final key in openKeychainKeys)
            if (externalIdentityId(key) == id) key,
      ];
      final globalSettings = await SettingsStorage.instance.load();

      final effectiveUseDefaultRelays = overrideRelays
          ? useDefaultRelays
          : globalSettings.useDefaultRelays;
      final effectiveCustomRelayUrls = overrideRelays
          ? customRelayUrls
          : globalSettings.customRelayUrls;

      final List<String> relayUrls;
      final List<String> extraRelayUrls;
      if (effectiveUseDefaultRelays) {
        relayUrls = [];
        extraRelayUrls = effectiveCustomRelayUrls;
      } else {
        relayUrls = effectiveCustomRelayUrls;
        extraRelayUrls = [];
      }

      final displayName = connectionType == ConnectionType.local
          ? 'Local'
          : savedTarget;

      if (Platform.isAndroid) {
        if (widget.ensureService case final ensure?) {
          await ensure().timeout(const Duration(seconds: 45));
        } else {
          await ensureScrollServiceStarted(activityAttached: !scroll)
              .timeout(const Duration(seconds: 45));
        }
        ScrollDiag.event('CONNECT_SERVICE_READY');

        // Send connect command via IPC and wait for connected event
        final completer = Completer<SshSessionInfo>();
        final request = DateTime.now().microsecondsSinceEpoch.toString();

        void onData(Object data) {
          if (data is! String) return;
          try {
            final event = ServiceEvent.decode(data);
            if (event is ConnectedEvent && event.connectRequest == request) {
              ScrollDiag.event('CONNECT_SESSION_ALLOCATED');
              FlutterForegroundTask.removeTaskDataCallback(onData);
              if (!completer.isCompleted) {
                completer.complete(
                  SshSessionInfo(
                    sessionId: event.sessionId,
                    logicalSessionId: event.logicalSessionId,
                    host:
                        event.host ??
                        (connectionType == ConnectionType.ssh
                            ? sshHost!
                            : 'localhost'),
                    port: event.port,
                    username: event.username,
                    displayName: event.displayName,
                    connectionType: connectionType,
                    kind: kind,
                    pendingProfile: pairedProfile,
                  ),
                );
              }
            } else if (event is ErrorEvent && event.connectRequest == request) {
              ScrollDiag.event('CONNECT_SERVICE_ERROR');
              FlutterForegroundTask.removeTaskDataCallback(onData);
              if (!completer.isCompleted) {
                completer.completeError(Exception(event.message));
              }
            }
          } catch (_) {}
        }

        if (!mounted) return;
        FlutterForegroundTask.addTaskDataCallback(onData);
        _cancelBackgroundWait = () {
          FlutterForegroundTask.removeTaskDataCallback(onData);
          if (!completer.isCompleted) {
            completer.completeError(StateError('Connection UI disposed'));
          }
        };
        // Install the bounded wait before sending, so even synchronous IPC
        // failure or a late reply cannot leave the callback registered.
        final response = completer.future.timeout(
          const Duration(seconds: 45),
          onTimeout: () {
            ScrollDiag.event('CONNECT_REPLY_TIMEOUT');
            throw StateError('SSH-сервис не ответил. Повторите подключение.');
          },
        );
        final SshSessionInfo sessionInfo;
        try {
          ScrollDiag.event('CONNECT_REQUEST_SENT');
          try {
            FlutterForegroundTask.sendDataToTask(
              ConnectCommand(
                connectionType: connectionType,
                kind: kind,
                keysOnly: scroll && connectionType != ConnectionType.local,
                tmuxSession: tmuxName,
                hostKey: pinned?.hostKey,
                connectRequest: request,
                endpointId: endpointId,
                username: username,
                displayName: displayName,
                keyNames: selectedKeyNames,
                identityIds: selectedIdentityIds,
                openKeychainKeys: selectedExternalKeys,
                relayUrls: relayUrls,
                extraRelayUrls: extraRelayUrls,
                host: sshHost,
                sshPort: sshPort,
              ).encode(),
            );
          } catch (error, stack) {
            if (!completer.isCompleted) completer.completeError(error, stack);
          }
          sessionInfo = await response;
        } finally {
          _cancelBackgroundWait = null;
          FlutterForegroundTask.removeTaskDataCallback(onData);
        }
        if (tmuxName != null && pairedProfile == null) {
          widget.onTmuxChanged?.call(tmuxName);
        }

        if (connectionType != ConnectionType.local && pairedProfile == null) {
          await ConnectionStorage.instance.save(
            SavedConnection(
              target: savedTarget,
              connectionType: connectionType,
              overrideRelays: overrideRelays,
              useDefaultRelays: useDefaultRelays,
              customRelayUrls: customRelayUrls,
              identityIds: selectedIdentityIds,
              hostKey: pinned?.hostKey,
              tmuxSession: scroll ? tmuxName : pinned?.tmuxSession,
              irohPort: pinned?.irohPort,
            ),
          );
          await _loadConnections();
        }

        if (!mounted) return;

        if (widget.returnResult) {
          _finishBackground(sessionInfo);
        } else {
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => SessionsScreen(existingSessions: [sessionInfo]),
            ),
          );
        }
      } else {
        // Non-Android: use direct connection (no foreground service)
        final int port;
        if (connectionType == ConnectionType.iroh) {
          port = await _connectDirect(
            endpointId: endpointId!,
            relayUrls: relayUrls,
            extraRelayUrls: extraRelayUrls,
          );
        } else if (connectionType == ConnectionType.ssh) {
          port = sshPort ?? 22;
        } else {
          port = 0;
        }

        if (connectionType != ConnectionType.local) {
          await ConnectionStorage.instance.save(
            SavedConnection(
              target: savedTarget,
              connectionType: connectionType,
              overrideRelays: overrideRelays,
              useDefaultRelays: useDefaultRelays,
              customRelayUrls: customRelayUrls,
              identityIds: selectedIdentityIds,
            ),
          );
          await _loadConnections();
        }

        if (!mounted) return;

        final host = connectionType == ConnectionType.ssh
            ? sshHost!
            : 'localhost';

        final sessionInfo = SshSessionInfo(
          sessionId: 'local_${DateTime.now().millisecondsSinceEpoch}',
          host: host,
          port: port,
          username: username,
          keyNames: selectedKeyNames,
          displayName: displayName,
          connectionType: connectionType,
          kind: kind,
        );

        if (widget.returnResult) {
          _finishBackground(sessionInfo);
        } else {
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => SessionsScreen(existingSessions: [sessionInfo]),
            ),
          );
        }
      }
    } catch (e) {
      if (!mounted) return;
      if (widget.quiet) {
        _finishBackground(null);
      } else {
        setState(() => _error = e.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _connecting = false);
      }
    }
  }

  Future<int> _connectDirect({
    required String endpointId,
    required List<String> relayUrls,
    required List<String> extraRelayUrls,
  }) async {
    return await connectIroh(
      endpointId: endpointId,
      relayUrls: relayUrls,
      extraRelayUrls: extraRelayUrls,
    );
  }

  Future<void> _connect() async {
    if (_scanning || _pairing || _connecting) return;
    if (_connectionType == ConnectionType.local) {
      await _connectTo(
        '',
        connectionType: ConnectionType.local,
        kind: _tabKind,
      );
      return;
    }

    await _connectTo(
      _targetController.text,
      connectionType: _connectionType,
      kind: _tabKind,
      overrideRelays: _overrideRelays,
      useDefaultRelays: _useDefaultRelays,
      customRelayUrls: _customRelayUrls,
    );
  }

  Future<void> _deleteConnection(SavedConnection connection) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove Connection'),
        content: Text('Remove "${connection.target}"?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await ConnectionStorage.instance.deleteProfile(connection.profileId);
      await _loadConnections();
    }
  }

  void _onSavedConnectionTap(SavedConnection conn) {
    setState(() {
      _targetController.text = conn.target;
      _connectionType = conn.connectionType;
      _overrideRelays = conn.overrideRelays;
      _useDefaultRelays = conn.useDefaultRelays;
      _customRelayUrls = List.of(conn.customRelayUrls);
      _tmux.text = conn.tmuxSession ?? '';
      _selectedIdentityIds = selectConnectionIdentities(
        type: conn.connectionType,
        target: conn.target,
        availableIds: _availableIdentities.map((key) => key.id),
        saved: conn,
        scroll: widget.scrollTmux != null,
      );
      _identitySelectionEdited = true;
    });
    _connectTo(
      conn.target,
      connectionType: conn.connectionType,
      kind: _tabKind,
      overrideRelays: conn.overrideRelays,
      useDefaultRelays: conn.useDefaultRelays,
      customRelayUrls: conn.customRelayUrls,
      pairedProfile: conn,
    );
  }

  IconData _iconForConnectionType(ConnectionType type) => switch (type) {
    ConnectionType.iroh => Icons.cloud,
    ConnectionType.ssh => Icons.computer,
    ConnectionType.local => Icons.terminal,
  };

  String _subtitleForConnection(SavedConnection conn) {
    switch (conn.connectionType) {
      case ConnectionType.iroh:
        return conn.endpointId;
      case ConnectionType.ssh:
        final port = conn.sshPort;
        final host = conn.sshHost.contains(':')
            ? '[${conn.sshHost}]'
            : conn.sshHost;
        return port != 22 ? '$host:$port' : host;
      case ConnectionType.local:
        return 'Local';
    }
  }

  Future<void> _recordScannerButton() async {
    final buttonContext = _scannerButton.currentContext;
    final box = buttonContext?.findRenderObject();
    if (buttonContext == null || box is! RenderBox || !box.hasSize) return;
    if (ModalRoute.of(buttonContext)?.animation?.status == AnimationStatus.forward) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_recordScannerButton());
      });
      return;
    }
    final center = box.localToGlobal(box.size.center(Offset.zero)) *
        MediaQuery.devicePixelRatioOf(buttonContext);
    try {
      final geometry = await ScrollClipboard.channel.invokeListMethod<int>(
        'overlayGeometry',
      );
      if (!mounted || geometry == null || geometry.isEmpty) return;
      final position = center + Offset(0, geometry.first.toDouble());
      if (position == _lastScannerPosition) return;
      _lastScannerPosition = position;
      ScrollDiag.event('QR_CONTROL_X_PX', position.dx.round());
      ScrollDiag.event('QR_CONTROL_Y_PX', position.dy.round());
    } on PlatformException {
      // Geometry is diagnostic only and may disappear when the overlay closes.
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onBackgroundResult != null) return const SizedBox.shrink();
    if (widget.quiet) {
      return const Scaffold(
        backgroundColor: Colors.transparent,
        body: Center(child: CircularProgressIndicator()),
      );
    }
    if (widget.scanQr != null && Platform.isAndroid) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_recordScannerButton());
      });
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('Iroh SSH'),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings),
            onPressed: _openSettings,
            tooltip: 'Settings',
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
        children: [
          SegmentedButton<ConnectionType>(
            segments: ConnectionType.values.map((type) {
              return ButtonSegment<ConnectionType>(
                value: type,
                label: Text(type.label),
                icon: Icon(_iconForConnectionType(type)),
              );
            }).toList(),
            selected: {_connectionType},
            onSelectionChanged: (selected) {
              setState(() {
                _connectionType = selected.first;
                _error = null;
                _targetError = null;
                _identitySelectionEdited = false;
                _selectIdentitiesForTarget();
              });
            },
          ),
          const SizedBox(height: 12),
          SegmentedButton<TabKind>(
            segments: TabKind.values.map((kind) {
              return ButtonSegment<TabKind>(
                value: kind,
                label: Text(kind.label),
                icon: Icon(
                  kind == TabKind.terminal
                      ? Icons.terminal
                      : Icons.folder_outlined,
                ),
              );
            }).toList(),
            selected: {_tabKind},
            onSelectionChanged: (selected) {
              setState(() => _tabKind = selected.first);
            },
          ),
          const SizedBox(height: 16),
          if (widget.scrollTmux != null &&
              _tabKind == TabKind.terminal && _connectionType != ConnectionType.local) ...[
            TextField(
              controller: _tmux,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Существующая сессия tmux',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (_connectionType != ConnectionType.local) ...[
            TextField(
              controller: _targetController,
              decoration: InputDecoration(
                labelText: 'Target',
                hintText: _connectionType == ConnectionType.iroh
                    ? 'user@64-character-endpoint-id'
                    : 'user@host:port or user@[IPv6]:port',
                errorText: _targetError,
                border: const OutlineInputBorder(),
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.content_paste_outlined),
                      tooltip: 'Paste target',
                      onPressed: _connecting ? null : _pasteTarget,
                    ),
                    if (Platform.isAndroid || widget.scanQr != null)
                      IconButton(
                        key: _scannerButton,
                        icon: const Icon(Icons.qr_code_scanner),
                        tooltip: 'Scan QR code',
                        onPressed: _connecting || _scanning || _pairing ? null : _scanTarget,
                      ),
                  ],
                ),
              ),
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.done,
              autocorrect: false,
              enableSuggestions: false,
              onChanged: (_) {
                setState(() {
                  _targetError = null;
                  _identitySelectionEdited = false;
                  _selectIdentitiesForTarget();
                });
              },
              onSubmitted: (_) => _connect(),
            ),
          ],
          if (_connectionType != ConnectionType.local) ...[
            ExpansionTile(
              title: const Text('SSH authentication'),
              subtitle: Text(
                _selectedIdentityIds.isEmpty
                    ? 'Password / no SSH key'
                    : _selectedIdentityIds
                          .map(
                            (id) =>
                                _availableIdentities
                                    .where((key) => key.id == id)
                                    .firstOrNull
                                    ?.label ??
                                'Missing key',
                          )
                          .join(', '),
              ),
              tilePadding: EdgeInsets.zero,
              children: [
                for (
                  var index = 0;
                  index < _selectedIdentityIds.length;
                  index++
                )
                  ListTile(
                    dense: true,
                    title: Text(
                      '${index + 1}. ${_availableIdentities.where((key) => key.id == _selectedIdentityIds[index]).firstOrNull?.label ?? 'Missing key'}',
                    ),
                    trailing: Wrap(
                      children: [
                        if (index > 0)
                          IconButton(
                            tooltip: 'Move key up',
                            icon: const Icon(Icons.arrow_upward),
                            onPressed: _connecting
                                ? null
                                : () => setState(() {
                                    final key = _selectedIdentityIds.removeAt(
                                      index,
                                    );
                                    _selectedIdentityIds.insert(index - 1, key);
                                    _identitySelectionEdited = true;
                                  }),
                          ),
                        IconButton(
                          tooltip: 'Remove key from connection',
                          icon: const Icon(Icons.remove_circle_outline),
                          onPressed: _connecting
                              ? null
                              : () => setState(() {
                                  _selectedIdentityIds.removeAt(index);
                                  _identitySelectionEdited = true;
                                }),
                        ),
                      ],
                    ),
                  ),
                for (final key in _availableIdentities)
                  if (!_selectedIdentityIds.contains(key.id))
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.add),
                      title: Text(key.label),
                      onTap: _connecting
                          ? null
                          : () => setState(() {
                              _selectedIdentityIds.add(key.id);
                              _identitySelectionEdited = true;
                            }),
                    ),
                if (_availableIdentities.isEmpty)
                  const ListTile(
                    title: Text(
                      'No SSH keys saved. Password authentication is available.',
                    ),
                  ),
              ],
            ),
          ],
          if (_connectionType == ConnectionType.iroh) ...[
            ExpansionTile(
              title: const Text('Advanced'),
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 8),
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Override global network settings'),
                  value: _overrideRelays,
                  onChanged: (value) => setState(() => _overrideRelays = value),
                ),
                if (_overrideRelays)
                  NetworkSettingsEditor(
                    scanQr: widget.scanQr,
                    value: NetworkSettings(
                      useDefaultRelays: _useDefaultRelays,
                      customRelayUrls: _customRelayUrls,
                    ),
                    onChanged: (settings) {
                      setState(() {
                        _useDefaultRelays = settings.useDefaultRelays;
                        _customRelayUrls = settings.customRelayUrls;
                      });
                    },
                  ),
              ],
            ),
            const SizedBox(height: 16),
          ] else ...[
            const SizedBox(height: 8),
          ],
          FilledButton(
            onPressed: _connecting || _pairing || _scanning ? null : _connect,
            child: _connecting
                ? const SizedBox(
                    height: 20,
                    width: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(
                    _tabKind == TabKind.files
                        ? 'Open Files'
                        : _connectionType == ConnectionType.local
                        ? 'Open Shell'
                        : 'Connect',
                  ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 16),
            Card(
              color: Theme.of(context).colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  _error!,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onErrorContainer,
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 28),
          Text(
            'Saved connections',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          if (_savedConnections.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Column(
                children: [
                  Icon(Icons.history, size: 32),
                  SizedBox(height: 12),
                  Text(
                    'No saved connections',
                    style: TextStyle(fontWeight: FontWeight.w500),
                  ),
                  SizedBox(height: 4),
                  Text(
                    'Successful connections are saved here.',
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          for (final conn in _savedConnections)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: Icon(_iconForConnectionType(conn.connectionType)),
                title: Text(
                  conn.connectionType == ConnectionType.local
                      ? 'Local'
                      : conn.name ?? conn.username,
                ),
                subtitle: Text(
                  _subtitleForConnection(conn),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                ),
                trailing: IconButton(
                  tooltip: 'Remove connection',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => _deleteConnection(conn),
                ),
                onTap: _connecting ? null : () => _onSavedConnectionTap(conn),
              ),
            ),
        ],
      ),
    );
  }
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:iroh_ssh_app/models/connection_target.dart';
import 'package:iroh_ssh_app/models/connection_type.dart';
import 'package:path_provider/path_provider.dart';

class SavedConnection {
  final String target;
  final String profileId;
  final String? name;
  final String? colorScheme;

  String get displayName => name ?? target;

  static String _defaultId(ConnectionType type, String target, String? tmux) =>
      base64Url.encode(utf8.encode(jsonEncode([type.name, target, tmux])));

  final ConnectionType connectionType;
  final bool overrideRelays;
  final bool useDefaultRelays;
  final List<String> customRelayUrls;
  final List<String>? identityIds;
  final String? hostKey;
  final String? tmuxSession;
  final int? irohPort;

  SavedConnection({
    required this.target,
    String? profileId,
    this.name,
    this.colorScheme,
    this.connectionType = ConnectionType.iroh,
    this.overrideRelays = false,
    this.useDefaultRelays = true,
    this.customRelayUrls = const [],
    this.identityIds,
    this.hostKey,
    this.tmuxSession,
    this.irohPort,
  }) : profileId = profileId ?? _defaultId(connectionType, target, tmuxSession);

  String get username {
    if (connectionType == ConnectionType.local) return '';
    return _parsedTarget?.username ?? target.split('@').first;
  }

  String get endpointId {
    if (connectionType != ConnectionType.iroh) return '';
    return _parsedTarget?.endpointId ?? target.split('@').skip(1).join('@');
  }

  String get sshHost {
    if (connectionType != ConnectionType.ssh) return '';
    final parsed = _parsedTarget;
    if (parsed != null) return parsed.host;
    final afterAt = target.split('@').skip(1).join('@');
    if (afterAt.contains(':')) {
      return afterAt.split(':').first;
    }
    return afterAt;
  }

  int get sshPort {
    if (connectionType != ConnectionType.ssh) return 22;
    final parsed = _parsedTarget;
    if (parsed != null) return parsed.port;
    final afterAt = target.split('@').skip(1).join('@');
    if (afterAt.contains(':')) {
      return int.tryParse(afterAt.split(':').last) ?? 22;
    }
    return 22;
  }

  ConnectionTarget? get _parsedTarget {
    try {
      return ConnectionTarget.parse(target, connectionType);
    } on FormatException {
      return null;
    }
  }

  Map<String, dynamic> toJson() => {
    'target': target,
    'profileId': profileId,
    if (name != null) 'name': name,
    if (colorScheme != null) 'colorScheme': colorScheme,
    'connectionType': connectionType.name,
    'overrideRelays': overrideRelays,
    'useDefaultRelays': useDefaultRelays,
    'customRelayUrls': customRelayUrls,
    if (hostKey != null) 'hostKey': hostKey,
    if (tmuxSession != null) 'tmuxSession': tmuxSession,
    if (irohPort != null) 'irohPort': irohPort,
    if (identityIds != null) 'identityIds': identityIds,
  };

  factory SavedConnection.fromJson(Map<String, dynamic> json) {
    final connectionType = _parseConnectionType(
      json['connectionType'] as String?,
    );

    if (json.containsKey('useDefaultRelays')) {
      return SavedConnection(
        target: json['target'] as String,
        profileId: json['profileId'] as String?,
        name: json['name'] as String?,
        colorScheme: json['colorScheme'] as String?,
        connectionType: connectionType,
        overrideRelays: json['overrideRelays'] as bool? ?? false,
        useDefaultRelays: json['useDefaultRelays'] as bool? ?? true,
        customRelayUrls:
            (json['customRelayUrls'] as List?)?.cast<String>() ?? [],
        identityIds: (json['identityIds'] as List?)?.cast<String>(),
        hostKey: json['hostKey'] as String?,
        tmuxSession: json['tmuxSession'] as String?,
        irohPort: json['irohPort'] as int?,
      );
    }
    // Backwards compat: migrate old relayUrls/extraRelayUrls
    final oldRelayUrls = (json['relayUrls'] as List?)?.cast<String>() ?? [];
    final oldExtraRelayUrls =
        (json['extraRelayUrls'] as List?)?.cast<String>() ?? [];
    if (oldRelayUrls.isNotEmpty) {
      return SavedConnection(
        target: json['target'] as String,
        profileId: json['profileId'] as String?,
        name: json['name'] as String?,
        colorScheme: json['colorScheme'] as String?,
        connectionType: connectionType,
        useDefaultRelays: false,
        customRelayUrls: oldRelayUrls,
        identityIds: (json['identityIds'] as List?)?.cast<String>(),
      );
    }
    return SavedConnection(
      target: json['target'] as String,
      connectionType: connectionType,
      useDefaultRelays: true,
      customRelayUrls: oldExtraRelayUrls,
      identityIds: (json['identityIds'] as List?)?.cast<String>(),
    );
  }

  static ConnectionType _parseConnectionType(String? value) {
    if (value == null) return ConnectionType.iroh;
    return ConnectionType.values.where((e) => e.name == value).firstOrNull ??
        ConnectionType.iroh;
  }
}

class ConnectionStorage {
  static ConnectionStorage? _instance;
  static ConnectionStorage get instance => _instance ??= ConnectionStorage._();

  ConnectionStorage._();

  List<SavedConnection>? _cache;

  Future<File> get _file async {
    final appDir = await getApplicationDocumentsDirectory();
    return File('${appDir.path}/connections.json');
  }

  Future<List<SavedConnection>> list() async {
    if (_cache != null) return _cache!;

    final f = await _file;
    if (!await f.exists()) return [];

    final json = jsonDecode(await f.readAsString()) as List;
    _cache = json.map((e) => SavedConnection.fromJson(e)).toList();
    return _cache!;
  }

  Future<void> save(SavedConnection connection) => _mutate((connections) {
    final existing = connections.indexWhere(
      (c) => c.profileId == connection.profileId,
    );
    if (existing >= 0) {
      connections[existing] = connection;
    } else {
      connections.insert(0, connection);
    }
  });

  Future<void> deleteProfile(String profileId) => _mutate((connections) {
    connections.removeWhere((c) => c.profileId == profileId);
  });

  Future<void> delete(String target) => _mutate((connections) {
    connections.removeWhere((c) => c.target == target);
  });

  Future<void> _pending = Future<void>.value();

  Future<void> _mutate(void Function(List<SavedConnection>) change) {
    final previous = _pending;
    return _pending = () async {
      try {
        await previous;
      } catch (_) {
        // A failed write must not block later changes.
      }
      final connections = List<SavedConnection>.of(await list());
      change(connections);
      await _write(connections);
    }();
  }

  @visibleForTesting
  void clearCache() => _cache = null;

  Future<void> _write(List<SavedConnection> connections) async {
    final f = await _file;
    await f.parent.create(recursive: true);
    final pending = File('${f.path}.tmp');
    await pending.writeAsString(
      jsonEncode(connections.map((c) => c.toJson()).toList()),
      flush: true,
    );
    await pending.rename(f.path);
    _cache = connections;
  }
}

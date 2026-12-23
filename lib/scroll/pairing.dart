import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../services/key_storage.dart';
import '../src/rust/api/simple.dart';

class SchoolboyQr {
  const SchoolboyQr._(
    this.username,
    this.name,
    this.endpoint,
    this.port,
    this.tmux,
    this.hostKey,
    this.pairEndpoint,
    this.token,
  );

  final String username;
  final String name;
  final String endpoint;
  final int port;
  final String tmux;
  final String hostKey;
  final String pairEndpoint;
  final String token;

  String get target => '$username@$endpoint';
  bool get sample => pairEndpoint.isEmpty;

  static final _username = RegExp(r'^[a-zA-Z_][a-zA-Z0-9_-]{0,31} = RegExp(r'^[a-fA-F0-9]{64}$');
  static final _tmux = RegExp(r'^[A-Za-z0-9_-]{1,80}$');
  static final _token = RegExp(r'^[A-Za-z0-9_-]{43}$');
  static final _pin = RegExp(r'^SHA256:[A-Za-z0-9+/]{43}$');
  static const _fields = {
    'type',
    'version',
    'name',
    'transport',
    'endpoint',
    'username',
    'port',
    'tmux',
    'host_key',
    'pair_endpoint',
    'pair_token',
  };

  /// Plain upstream targets are handled by the existing connection screen.
  static SchoolboyQr? parse(String input) {
    final text = input.trim();
    if (!text.startsWith('{') && !text.startsWith('[')) return null;
    if (text.length > 2048) throw const FormatException('QR слишком большой.');
    final Object? data;
    try {
      data = jsonDecode(text);
    } on FormatException {
      throw const FormatException('Повреждён JSON в QR сопряжения.');
    }
    if (data is! Map<String, dynamic> || !['schoolboy', 'scroll-agent'].contains(data['type'])) {
      throw const FormatException('Это не QR сопряжения.');
    }
    if (data['version'] is! int || data['version'] != 1) {
      throw const FormatException('Версия QR сопряжения не поддерживается.');
    }
    final legacy = data['type'] == 'schoolboy';
    final username = data['username'];
    final name = data['name'];
    final endpoint = data['endpoint'];
    final port = data['port'];
    final tmux = data['tmux'];
    final pin = data['host_key'];
    final pair = data['pair_endpoint'];
    final token = data['pair_token'];
    if (data.length != _fields.length ||
        !_fields.every(data.containsKey) ||
        name is! String || name.trim().isEmpty || name.length > 80 ||
        username is! String || !_username.hasMatch(username) ||
        (legacy && (name != 'Школьник' || username != 'schoolboy')) ||
        data['transport'] != 'iroh' ||
        endpoint is! String ||
        !_id.hasMatch(endpoint) ||
        port is! int ||
        port < 1 ||
        port > 65535 ||
        tmux is! String ||
        !_tmux.hasMatch(tmux) ||
        pin is! String ||
        !_pin.hasMatch(pin) ||
        pair is! String ||
        token is! String ||
        (!(pair.isEmpty && token.isEmpty) &&
            (!_id.hasMatch(pair) ||
                pair.toLowerCase() == endpoint.toLowerCase() ||
                !_token.hasMatch(token)))) {
      throw const FormatException('Недопустимые поля QR сопряжения.');
    }
    return SchoolboyQr._(
      username,
      name,
      endpoint.toLowerCase(),
      port,
      tmux,
      pin,
      pair.toLowerCase(),
      token,
    );
  }
}

class PairingRejected implements Exception {
  const PairingRejected();
}

/// Uses the existing Iroh bridge. The QR pins the temporary Iroh endpoint.
/// An unconfirmed write can be resolved by attempting SSH with the same key.
Future<bool> registerSchoolboyKey(SchoolboyQr qr, StoredKey key) async {
  if (qr.sample) throw const PairingRejected();
  var port = 0;
  Socket? socket;
  var sent = false;
  try {
    port = await connectIroh(
      endpointId: qr.pairEndpoint,
      relayUrls: [],
      extraRelayUrls: [],
    );
    final connection = await Socket.connect(
      '127.0.0.1',
      port,
      timeout: const Duration(seconds: 10),
    );
    socket = connection;
    final public = key.publicKeyString.split(' ').take(2).join(' ');
    connection.write('${qr.token}\n$public\n');
    sent = true;
    await connection.flush().timeout(const Duration(seconds: 12));
    final chunks = <int>[];
    final result = await connection
        .map((bytes) {
          chunks.addAll(bytes);
          if (chunks.length > 16) throw const PairingRejected();
          return chunks;
        })
        .firstWhere((bytes) => bytes.contains(10))
        .timeout(const Duration(seconds: 22));
    switch (utf8.decode(result)) {
      case 'OK\n':
        return true;
      case 'NO\n':
        throw const PairingRejected();
      default:
        return false;
    }
  } on PairingRejected {
    rethrow;
  } catch (_) {
    if (sent) return false;
    throw const FormatException(
      'Канал сопряжения недоступен. Проверьте свежий QR.',
    );
  } finally {
    socket?.destroy();
    if (port != 0) {
      try {
        await disconnectIroh(port: port).timeout(const Duration(seconds: 3));
      } catch (_) {}
    }
  }
}
);
  static final _id = RegExp(r'^[a-fA-F0-9]{64}$');
  static final _tmux = RegExp(r'^[A-Za-z0-9_-]{1,80}$');
  static final _token = RegExp(r'^[A-Za-z0-9_-]{43}$');
  static final _pin = RegExp(r'^SHA256:[A-Za-z0-9+/]{43}$');
  static const _fields = {
    'type',
    'version',
    'name',
    'transport',
    'endpoint',
    'username',
    'port',
    'tmux',
    'host_key',
    'pair_endpoint',
    'pair_token',
  };

  /// Plain upstream targets are handled by the existing connection screen.
  static SchoolboyQr? parse(String input) {
    final text = input.trim();
    if (!text.startsWith('{') && !text.startsWith('[')) return null;
    if (text.length > 2048) throw const FormatException('QR слишком большой.');
    final Object? data;
    try {
      data = jsonDecode(text);
    } on FormatException {
      throw const FormatException('Повреждён JSON в QR сопряжения.');
    }
    if (data is! Map<String, dynamic> || data['type'] != 'schoolboy') {
      throw const FormatException('Это не QR сопряжения.');
    }
    if (data['version'] is! int || data['version'] != 1) {
      throw const FormatException('Версия QR сопряжения не поддерживается.');
    }
    final endpoint = data['endpoint'];
    final port = data['port'];
    final tmux = data['tmux'];
    final pin = data['host_key'];
    final pair = data['pair_endpoint'];
    final token = data['pair_token'];
    if (data.length != _fields.length ||
        !_fields.every(data.containsKey) ||
        data['name'] != 'Школьник' ||
        data['transport'] != 'iroh' ||
        data['username'] != 'schoolboy' ||
        endpoint is! String ||
        !_id.hasMatch(endpoint) ||
        port is! int ||
        port < 1 ||
        port > 65535 ||
        tmux is! String ||
        !_tmux.hasMatch(tmux) ||
        pin is! String ||
        !_pin.hasMatch(pin) ||
        pair is! String ||
        token is! String ||
        (!(pair.isEmpty && token.isEmpty) &&
            (!_id.hasMatch(pair) ||
                pair.toLowerCase() == endpoint.toLowerCase() ||
                !_token.hasMatch(token)))) {
      throw const FormatException('Недопустимые поля QR сопряжения.');
    }
    return SchoolboyQr._(
      endpoint.toLowerCase(),
      port,
      tmux,
      pin,
      pair.toLowerCase(),
      token,
    );
  }
}

class PairingRejected implements Exception {
  const PairingRejected();
}

/// Uses the existing Iroh bridge. The QR pins the temporary Iroh endpoint.
/// An unconfirmed write can be resolved by attempting SSH with the same key.
Future<bool> registerSchoolboyKey(SchoolboyQr qr, StoredKey key) async {
  if (qr.sample) throw const PairingRejected();
  var port = 0;
  Socket? socket;
  var sent = false;
  try {
    port = await connectIroh(
      endpointId: qr.pairEndpoint,
      relayUrls: [],
      extraRelayUrls: [],
    );
    final connection = await Socket.connect(
      '127.0.0.1',
      port,
      timeout: const Duration(seconds: 10),
    );
    socket = connection;
    final public = key.publicKeyString.split(' ').take(2).join(' ');
    connection.write('${qr.token}\n$public\n');
    sent = true;
    await connection.flush().timeout(const Duration(seconds: 12));
    final chunks = <int>[];
    final result = await connection
        .map((bytes) {
          chunks.addAll(bytes);
          if (chunks.length > 16) throw const PairingRejected();
          return chunks;
        })
        .firstWhere((bytes) => bytes.contains(10))
        .timeout(const Duration(seconds: 22));
    switch (utf8.decode(result)) {
      case 'OK\n':
        return true;
      case 'NO\n':
        throw const PairingRejected();
      default:
        return false;
    }
  } on PairingRejected {
    rethrow;
  } catch (_) {
    if (sent) return false;
    throw const FormatException(
      'Канал сопряжения недоступен. Проверьте свежий QR.',
    );
  } finally {
    socket?.destroy();
    if (port != 0) {
      try {
        await disconnectIroh(port: port).timeout(const Duration(seconds: 3));
      } catch (_) {}
    }
  }
}

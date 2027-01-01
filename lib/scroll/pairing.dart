import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../services/key_storage.dart';
import '../src/rust/api/simple.dart';
import '../services/scroll_diag.dart';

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

  static final _username = RegExp(r'^[a-zA-Z_][a-zA-Z0-9_-]{0,31}$');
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

/// Transport-level failure while opening the temporary pairing channel before
/// the public key was transmitted. Extends [FormatException] for compatibility.
class PairingTransportException extends FormatException {
  const PairingTransportException(super.message);
}

/// Uses the existing Iroh bridge. The QR pins the temporary Iroh endpoint.
/// An unconfirmed write can be resolved by attempting SSH with the same key.
Future<bool> registerSchoolboyKey(
  SchoolboyQr qr,
  StoredKey key, {
  @visibleForTesting Future<int> Function(String endpointId)? connectBridge,
  @visibleForTesting Future<void> Function(int port)? disconnectBridge,
}) async {
  if (qr.sample) throw const PairingRejected();
  ScrollDiag.event('PAIR_BEGIN');
  var port = 0;
  Socket? socket;
  var sent = false;
  try {
    ScrollDiag.event('PAIR_BRIDGE_BEGIN');
    port = connectBridge != null
        ? await connectBridge(qr.pairEndpoint)
        : await connectIroh(
            endpointId: qr.pairEndpoint,
            relayUrls: [],
            extraRelayUrls: [],
          );
    ScrollDiag.event('PAIR_BRIDGE_READY');
    final connection = await Socket.connect(
      '127.0.0.1',
      port,
      timeout: const Duration(seconds: 10),
    );
    socket = connection;
    ScrollDiag.event('PAIR_SOCKET_READY');
    final public = key.publicKeyString.split(' ').take(2).join(' ');
    connection.write('${qr.token}\n$public\n');
    sent = true;
    ScrollDiag.event('PAIR_KEY_QUEUED');
    await connection.flush().timeout(const Duration(seconds: 12));
    ScrollDiag.event('PAIR_KEY_FLUSHED');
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
        ScrollDiag.event('PAIR_ACK_OK');
        return true;
      case 'NO\n':
        ScrollDiag.event('PAIR_ACK_NO');
        throw const PairingRejected();
      default:
        ScrollDiag.event('PAIR_ACK_INVALID');
        return false;
    }
  } on PairingRejected {
    rethrow;
  } catch (_) {
    ScrollDiag.event(sent ? 'PAIR_ACK_UNCONFIRMED' : 'PAIR_TRANSPORT_FAILED');
    if (sent) return false;
    throw const PairingTransportException(
      'Канал сопряжения временно недоступен (ошибка транспорта). Повторите попытку или проверьте свежий QR.',
    );
  } finally {
    socket?.destroy();
    if (port != 0) {
      try {
        await (disconnectBridge != null
                ? disconnectBridge(port)
                : disconnectIroh(port: port))
            .timeout(const Duration(seconds: 3));
      } catch (_) {}
    }
  }
}

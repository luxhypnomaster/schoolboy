import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/models/connection_type.dart';
import 'package:iroh_ssh_app/screens/connect_screen.dart';
import 'package:iroh_ssh_app/scroll/home.dart';
import 'package:iroh_ssh_app/scroll/pairing.dart';
import 'package:iroh_ssh_app/scroll/preferences.dart';
import 'package:iroh_ssh_app/services/background_session.dart';
import 'package:iroh_ssh_app/services/connection_storage.dart';
import 'package:iroh_ssh_app/services/identity_selection.dart';
import 'package:iroh_ssh_app/services/key_storage.dart';
import 'package:iroh_ssh_app/services/known_hosts.dart';
import 'package:iroh_ssh_app/services/session_messages.dart';
import 'package:iroh_ssh_app/services/settings_storage.dart';

const _pathsChannel = MethodChannel('plugins.flutter.io/path_provider');

SchoolboyQr _makeQr({
  String username = 'student',
  String name = 'Студент',
  String? endpoint,
  String? pairEndpoint,
  String? hostKey,
  String tmux = 'student',
  int port = 22,
  String? token,
}) {
  final ep = endpoint ?? 'a' * 64;
  final pep = pairEndpoint ?? 'b' * 64;
  final pin = hostKey ?? 'SHA256:${'A' * 43}';
  final tok = token ?? 'D' * 43;
  return SchoolboyQr.parse(jsonEncode({
    'type': 'scroll-agent',
    'version': 1,
    'name': name,
    'transport': 'iroh',
    'endpoint': ep,
    'username': username,
    'port': port,
    'tmux': tmux,
    'host_key': pin,
    'pair_endpoint': pep,
    'pair_token': tok,
  }))!;
}

String _qrJson(SchoolboyQr qr) => jsonEncode({
  'type': 'scroll-agent',
  'version': 1,
  'name': qr.name,
  'transport': 'iroh',
  'endpoint': qr.endpoint,
  'username': qr.username,
  'port': qr.port,
  'tmux': qr.tmux,
  'host_key': qr.hostKey,
  'pair_endpoint': qr.pairEndpoint,
  'pair_token': qr.token,
});

Future<String> _sshFingerprint(String pubKeyPath) async {
  final result = await Process.run('ssh-keygen', ['-lf', pubKeyPath, '-E', 'sha256']);
  expect(result.exitCode, 0, reason: '${result.stderr}');
  return result.stdout.toString().split(RegExp(r'\s+'))[1];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('registerSchoolboyKey wire contract', () {
    late Directory temp;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('pairing-wire-');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_pathsChannel, (_) async => temp.path);
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_pathsChannel, null);
      temp.deleteSync(recursive: true);
    });

    Future<bool> runAgainstServer(
      void Function(Socket client, String received) respond,
    ) async {
      final key = await KeyStorage.instance.generateKey('student-${'a' * 64}');
      final qr = _makeQr();
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final received = Completer<String>();
      final sub = server.listen((client) {
        final buffer = StringBuffer();
        client.listen((bytes) {
          buffer.write(utf8.decode(bytes));
          final text = buffer.toString();
          if (text.split('\n').length >= 3 && !received.isCompleted) {
            received.complete(text);
            respond(client, text);
          }
        });
      });
      var disconnectedPort = 0;
      try {
        final result = await registerSchoolboyKey(
          qr,
          key,
          connectBridge: (_) async => server.port,
          disconnectBridge: (port) async {
            disconnectedPort = port;
          },
        );
        expect(disconnectedPort, server.port);
        expect(await received.future, startsWith('${qr.token}\nssh-ed25519 '));
        return result;
      } finally {
        expect(disconnectedPort, server.port);
        await sub.cancel();
        await server.close();
      }
    }

    test('returns true on OK acknowledgement', () async {
      final ok = await runAgainstServer((client, _) {
        client.write('OK\n');
        client.close();
      });
      expect(ok, isTrue);
    });

    test('throws PairingRejected on NO acknowledgement', () async {
      await expectLater(
        runAgainstServer((client, _) {
          client.write('NO\n');
          client.close();
        }),
        throwsA(isA<PairingRejected>()),
      );
    });

    test('returns false when ACK is lost after key transmission (EOF)', () async {
      final ok = await runAgainstServer((client, _) {
        client.destroy();
      });
      expect(ok, isFalse);
    });

    test('returns false on malformed acknowledgement line', () async {
      final ok = await runAgainstServer((client, _) {
        client.write('MAYBE\n');
        client.close();
      });
      expect(ok, isFalse);
    });

    test('throws PairingRejected on oversized acknowledgement', () async {
      await expectLater(
        runAgainstServer((client, _) {
          client.write('X' * 32);
          client.close();
        }),
        throwsA(isA<PairingRejected>()),
      );
    });

    test('throws PairingTransportException when bridge fails before sending key', () async {
      final key = await KeyStorage.instance.generateKey('student-${'a' * 64}');
      final qr = _makeQr();
      await expectLater(
        registerSchoolboyKey(
          qr,
          key,
          connectBridge: (_) async => throw const SocketException('network unreachable'),
          disconnectBridge: (_) async {},
        ),
        throwsA(isA<PairingTransportException>()),
      );
    });
  });

  group('error classification', () {
    test('separates SSH auth/host-key failures from retryable transport errors', () {
      expect(isScrollAuthFailure('SSHAuthFailError(All authentication methods failed)'), isTrue);
      expect(isScrollRetryableTransport('SSHAuthFailError(All authentication methods failed)', error: true), isFalse);

      expect(isScrollHostKeyFailure('SSHHostkeyError(mismatch)'), isTrue);
      expect(isScrollHostKeyFailure('Ключ SSH-хоста не совпадает с QR агента.'), isTrue);
      expect(isScrollRetryableTransport('SSHHostkeyError(mismatch)', error: true), isFalse);
      expect(
        isScrollRetryableTransport(
          'SSHAuthAbortError(Connection closed before authentication, SSHHostkeyError(mismatch))',
          error: true,
        ),
        isFalse,
      );

      for (final transport in [
        'SocketException: Connection reset by peer',
        'SSHSocketError(SocketException: Network is unreachable)',
        'TimeoutException after 0:00:15.000000: Future not completed',
        'Connection refused',
        'Broken pipe',
        'AnyhowException(no connection on port 37101)',
        'SSHAuthAbortError(Connection closed before authentication)',
        'SSHAuthAbortError(Authentication timed out)',
      ]) {
        expect(isScrollAuthFailure(transport), isFalse, reason: transport);
        expect(isScrollRetryableTransport(transport, error: true), isTrue, reason: transport);
      }
      expect(isScrollRetryableTransport('Соединение прервано.', error: false), isTrue);
      expect(isScrollRetryableTransport('AnyhowException(invalid configuration)', error: true), isFalse);
      expect(isScrollRetryableTransport('SSHAuthAbortError(unknown error)', error: true), isFalse);
    });
  });

  group('ConnectScreen pairing state and persistence', () {
    late Directory temp;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('connect-pairing-state-');
      ConnectionStorage.instance.clearCache();
      SettingsStorage.instance.cache = AppSettings(lastConnectionType: 'iroh');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_pathsChannel, (_) async => temp.path);
    });

    tearDown(() {
      ConnectionStorage.instance.clearCache();
      SettingsStorage.instance.cache = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_pathsChannel, null);
      temp.deleteSync(recursive: true);
    });

    test('persistence across restart retains profile and key', () async {
      final qr = _makeQr();
      final keyName = '${qr.username}-${qr.endpoint}';
      final createdKey = await KeyStorage.instance.generateKey(keyName);
      final saved = SavedConnection(
        target: qr.target,
        name: qr.name,
        colorScheme: 'pink',
        overrideRelays: true,
        useDefaultRelays: false,
        customRelayUrls: ['https://relay.example'],
        identityIds: [localIdentityId(keyName)],
        hostKey: qr.hostKey,
        tmuxSession: qr.tmux,
        irohPort: 2222,
      );
      await ConnectionStorage.instance.save(saved);
      expect(File('${temp.path}/connections.json.tmp').existsSync(), isFalse);
      final prefs = ScrollPreferences()
        ..target = qr.target
        ..profileId = saved.profileId
        ..tmux = qr.tmux;
      await prefs.save();

      // Simulate restart / in-place APK update by dropping in-memory caches.
      ConnectionStorage.instance.clearCache();
      final reloadedProfiles = await ConnectionStorage.instance.list();
      final reloadedKeys = await KeyStorage.instance.listKeys();
      final reloadedPrefs = await ScrollPreferences.load();

      expect(reloadedProfiles, hasLength(1));
      expect(reloadedProfiles.single.profileId, saved.profileId);
      expect(reloadedProfiles.single.name, 'Студент');
      expect(reloadedProfiles.single.hostKey, qr.hostKey);
      expect(reloadedProfiles.single.tmuxSession, qr.tmux);
      expect(reloadedProfiles.single.irohPort, 2222);
      expect(reloadedProfiles.single.colorScheme, 'pink');
      expect(reloadedProfiles.single.overrideRelays, isTrue);
      expect(reloadedProfiles.single.useDefaultRelays, isFalse);
      expect(reloadedProfiles.single.customRelayUrls, ['https://relay.example']);
      expect(reloadedProfiles.single.identityIds, [localIdentityId(keyName)]);
      expect(reloadedKeys.map((k) => k.publicKeyString), [createdKey.publicKeyString]);
      expect(reloadedPrefs.profileId, saved.profileId);
      expect(reloadedPrefs.tmux, qr.tmux);

      // Legacy profile format without profileId / name also survives cleanly.
      await File('${temp.path}/connections.json').writeAsString(jsonEncode([
        {
          'target': qr.target,
          'connectionType': 'iroh',
          'useDefaultRelays': true,
          'customRelayUrls': <String>[],
          'identityIds': [localIdentityId(keyName)],
          'hostKey': qr.hostKey,
          'tmuxSession': qr.tmux,
        },
      ]));
      ConnectionStorage.instance.clearCache();
      final migrated = await ConnectionStorage.instance.list();
      expect(migrated.single.profileId, saved.profileId);
      expect(migrated.single.hostKey, qr.hostKey);
      expect(migrated.single.identityIds, [localIdentityId(keyName)]);
    });

    test('concurrent profile saves retain both profiles', () async {
      final first = SavedConnection(target: _makeQr().target, tmuxSession: 'one');
      final second = SavedConnection(target: _makeQr().target, tmuxSession: 'two');
      await Future.wait([
        ConnectionStorage.instance.save(first),
        ConnectionStorage.instance.save(second),
      ]);
      ConnectionStorage.instance.clearCache();
      expect(
        (await ConnectionStorage.instance.list()).map((c) => c.profileId),
        unorderedEquals([first.profileId, second.profileId]),
      );
    });

    testWidgets(
      'ConnectScreen _pair handles unconfirmed ACK, transport fallback, host-key mismatch, rejection, and fresh QR',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1080, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final qr = _makeQr();
        final keyName = '${qr.username}-${qr.endpoint}';
        late StoredKey existingKey;
        late SavedConnection savedProfile;
        await tester.runAsync(() async {
          existingKey = await KeyStorage.instance.generateKey(keyName);
          savedProfile = SavedConnection(
            target: qr.target,
            profileId: 'existing-profile',
            name: qr.name,
            colorScheme: 'pink',
            overrideRelays: true,
            useDefaultRelays: false,
            customRelayUrls: ['https://relay.example'],
            identityIds: [localIdentityId(keyName)],
            hostKey: qr.hostKey,
            tmuxSession: qr.tmux,
            irohPort: qr.port,
          );
          await ConnectionStorage.instance.save(savedProfile);
        });

        final connected = <(String, SavedConnection)>[];
        var registerCalls = 0;

        Future<void> pumpAndScan({
          required SchoolboyQr scanned,
          required Future<bool> Function(SchoolboyQr, StoredKey) onRegister,
        }) async {
          await tester.pumpWidget(MaterialApp(
            key: UniqueKey(),
            home: ConnectScreen(
              scrollTmux: '',
              scanQr: () async => _qrJson(scanned),
              registerKey: onRegister,
              connectPaired: (target, profile) async {
                connected.add((target, profile));
              },
            ),
          ));
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('Scan QR code'));
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
          await tester.pumpAndSettle();
        }

        // 1) Unconfirmed ACK (returns false) for already-paired station must NOT
        // show "Регистрация ключа не подтверждена" and MUST verify via SSH with
        // the reused key, pinned host key, and preserved relay settings.
        await pumpAndScan(
          scanned: qr,
          onRegister: (parsed, key) async {
            registerCalls++;
            expect(key.name, keyName);
            expect(key.publicKeyString, existingKey.publicKeyString);
            return false;
          },
        );
        expect(registerCalls, 1);
        expect(connected, hasLength(1));
        expect(connected.last.$1, qr.target);
        expect(connected.last.$2.hostKey, qr.hostKey);
        expect(connected.last.$2.identityIds, [localIdentityId(keyName)]);
        expect(connected.last.$2.overrideRelays, isTrue);
        expect(connected.last.$2.customRelayUrls, ['https://relay.example']);
        expect(connected.last.$2.colorScheme, 'pink');
        expect(connected.last.$2.profileId, savedProfile.profileId);
        expect(
          find.text('Регистрация ключа не подтверждена. Откройте свежий QR и повторите сопряжение.'),
          findsNothing,
        );

        // 2) Transport error on pairing channel for already-paired station falls
        // back to SSH with the existing key and pinned host key.
        await pumpAndScan(
          scanned: qr,
          onRegister: (parsed, key) async {
            registerCalls++;
            throw const PairingTransportException('Канал сопряжения временно недоступен.');
          },
        );
        expect(registerCalls, 2);
        expect(connected, hasLength(2));
        expect(connected.last.$1, qr.target);
        expect(connected.last.$2.identityIds, [localIdentityId(keyName)]);
        expect(connected.last.$2.hostKey, qr.hostKey);
        expect(find.text('Канал сопряжения временно недоступен.'), findsNothing);

        // 3) Host-key mismatch is strictly rejected before registerKey runs.
        final badHostQr = _makeQr(hostKey: 'SHA256:${'Z' * 43}');
        await pumpAndScan(
          scanned: badHostQr,
          onRegister: (parsed, key) async {
            registerCalls++;
            return true;
          },
        );
        expect(registerCalls, 2);
        expect(connected, hasLength(2));
        expect(find.text('Ключ SSH-хоста отличается от сохранённого.'), findsOneWidget);

        // 4) Explicit PairingRejected (NO\n) preserves saved profile & key.
        await pumpAndScan(
          scanned: qr,
          onRegister: (parsed, key) async {
            registerCalls++;
            throw const PairingRejected();
          },
        );
        expect(registerCalls, 3);
        expect(connected, hasLength(2));
        expect(find.text('Сопряжение отклонено. Откройте свежий QR на ноутбуке.'), findsOneWidget);
        await tester.runAsync(() async {
          ConnectionStorage.instance.clearCache();
          expect((await ConnectionStorage.instance.list()).single.profileId, savedProfile.profileId);
          expect((await KeyStorage.instance.listKeys()).single.name, keyName);
        });

        // 5) Fresh QR for a new station with transport failure does NOT fall back
        // and does NOT create a saved profile.
        final newQr = _makeQr(endpoint: 'c' * 64, pairEndpoint: 'd' * 64, tmux: 'fresh');
        await pumpAndScan(
          scanned: newQr,
          onRegister: (parsed, key) async =>
              throw const PairingTransportException('Канал сопряжения временно недоступен.'),
        );
        expect(connected, hasLength(2));
        expect(find.text('Канал сопряжения временно недоступен.'), findsOneWidget);
        await tester.runAsync(() async {
          expect(
            (await ConnectionStorage.instance.list()).where((c) => c.endpointId == 'c' * 64),
            isEmpty,
          );
        });

        // 6) Fresh QR with confirmed OK saves the new profile immediately and connects.
        await pumpAndScan(
          scanned: newQr,
          onRegister: (parsed, key) async => true,
        );
        expect(connected, hasLength(3));
        expect(connected.last.$1, newQr.target);
        expect(connected.last.$2.hostKey, newQr.hostKey);
        await tester.runAsync(() async {
          final profiles = await ConnectionStorage.instance.list();
          final fresh = profiles.where((c) => c.endpointId == 'c' * 64).single;
          expect(fresh.name, 'Студент');
          expect(fresh.hostKey, newQr.hostKey);
          expect(fresh.tmuxSession, 'fresh');
          expect(fresh.identityIds, [localIdentityId('student-${'c' * 64}')]);
          expect(profiles.where((c) => c.profileId == savedProfile.profileId), hasLength(1));
        });

        // 7) Fresh QR with unconfirmed ACK does NOT abort, proceeds to SSH
        // verification, and does NOT prematurely save profile before SSH auth.
        final unconfQr = _makeQr(endpoint: 'e' * 64, pairEndpoint: 'f' * 64, tmux: 'unconf');
        await pumpAndScan(
          scanned: unconfQr,
          onRegister: (parsed, key) async => false,
        );
        expect(connected, hasLength(4));
        expect(connected.last.$1, unconfQr.target);
        expect(connected.last.$2.hostKey, unconfQr.hostKey);
        expect(connected.last.$2.identityIds, [localIdentityId('student-${'e' * 64}')]);
        expect(
          find.text('Регистрация ключа не подтверждена. Откройте свежий QR и повторите сопряжение.'),
          findsNothing,
        );
        await tester.runAsync(() async {
          expect(
            (await ConnectionStorage.instance.list()).where((c) => c.endpointId == 'e' * 64),
            isEmpty,
          );
        });
      },
    );
  });

  test(
    'real sshd confirms registered key after unconfirmed ACK, recovers after disconnect, and cleanly rejects wrong key',
    () async {
      final temp = await Directory.systemTemp.createTemp('pairing-sshd-');
      addTearDown(() => temp.delete(recursive: true));
      Future<void> keygen(String name) async {
        final result = await Process.run('ssh-keygen', [
          '-q', '-t', 'ed25519', '-N', '', '-f', '${temp.path}/$name',
        ]);
        expect(result.exitCode, 0, reason: '${result.stderr}');
      }

      await keygen('host');
      await keygen('good');
      await keygen('wrong');
      final pin = await _sshFingerprint('${temp.path}/host.pub');
      final user = (await Process.run('id', ['-un'])).stdout.toString().trim();
      final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = probe.port;
      await probe.close();

      final config = await File('${temp.path}/sshd_config').writeAsString('''
Port $port
ListenAddress 127.0.0.1
HostKey ${temp.path}/host
PidFile ${temp.path}/sshd.pid
AuthorizedKeysFile ${temp.path}/good.pub
StrictModes no
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM no
LogLevel ERROR
''');
      final server = await Process.start('/usr/sbin/sshd', ['-D', '-e', '-f', config.path]);
      final serverErrors = StringBuffer();
      server.stderr.transform(utf8.decoder).listen(serverErrors.write);
      unawaited(server.stdout.drain<void>());
      addTearDown(() async {
        server.kill();
        await server.exitCode;
      });
      var listening = false;
      for (var i = 0; i < 100; i++) {
        try {
          final check = await Socket.connect('127.0.0.1', port);
          check.destroy();
          listening = true;
          break;
        } on SocketException {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }

      expect(listening, isTrue, reason: 'sshd did not start: $serverErrors');
      final hosts = KnownHosts(file: () async => File('${temp.path}/known_hosts.json'));
      final goodIdentity = SSHKeyPair.fromPem(await File('${temp.path}/good').readAsString());
      final wrongIdentity = SSHKeyPair.fromPem(await File('${temp.path}/wrong').readAsString());

      Future<({bool ready, List<String> errors, SessionState state})> attempt(
        List<SSHIdentity> identities,
        String id,
      ) async {
        final session = BackgroundSession(
          sessionId: id,
          displayName: 'student@${'a' * 64}',
          username: user,
          port: port,
          identities: identities,
          connectionType: ConnectionType.ssh,
          sshHost: '127.0.0.1',
          sshPort: port,
          keysOnly: true,
          hostKey: pin,
          knownHosts: hosts,
        )..uiAttached = true;
        final ready = Completer<void>();
        final errors = <String>[];
        session.onSendToUi = (raw) {
          final event = ServiceEvent.decode(raw);
          if (event is ShellReadyEvent && !ready.isCompleted) ready.complete();
          if (event is ErrorEvent) errors.add(event.message);
        };
        await session.connect().timeout(const Duration(seconds: 10));
        final result = (ready: ready.isCompleted, errors: errors, state: session.state);
        await session.disconnect();
        return result;
      }

      // 1) Registered key succeeds (including after unconfirmed pairing ACK).
      final first = await attempt(goodIdentity, 's1');
      expect(first.ready, isTrue, reason: first.errors.join('\n'));
      expect(first.state, SessionState.connected);

      // 2) Reconnect with the same registered key after disconnect succeeds.
      final second = await attempt(goodIdentity, 's2');
      expect(second.ready, isTrue, reason: second.errors.join('\n'));
      expect(second.state, SessionState.connected);

      // 3) Unregistered key fails cleanly as an auth error (not retryable transport).
      final rejected = await attempt(wrongIdentity, 's3');
      expect(rejected.ready, isFalse);
      expect(rejected.state, SessionState.disconnected);
      expect(rejected.errors, isNotEmpty);
      expect(isScrollAuthFailure(rejected.errors.first), isTrue, reason: rejected.errors.first);
      expect(
        isScrollRetryableTransport(rejected.errors.first, error: true),
        isFalse,
        reason: rejected.errors.first,
      );
    },
    skip: !Platform.isLinux || !File('/usr/sbin/sshd').existsSync()
        ? 'requires Linux openssh-server'
        : false,
  );
}

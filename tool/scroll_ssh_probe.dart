import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:iroh_ssh_app/services/ssh_authentication.dart';

void stdoutLine(String message) => stdout.writeln(message);

Future<void> main(List<String> args) async {
  final port = int.parse(args[0]);
  final identities = SSHKeyPair.fromPem(await File(args[1]).readAsString());
  final expectedFingerprint = args[2];
  var checkedFingerprint = false;
  Future<SSHClient> connect(bool trust) => connectAuthenticatedSsh(
    host: '127.0.0.1',
    port: port,
    username: 'compat',
    identities: identities,
    keysOnly: true,
    onPasswordRequest: () => throw StateError('Unexpected password request'),
    onUserInfoRequest: (_) =>
        throw StateError('Unexpected interactive authentication'),
    onVerifyHostKey: (_, fingerprint) {
      checkedFingerprint = utf8.decode(fingerprint) == expectedFingerprint;
      return trust && checkedFingerprint;
    },
  ).timeout(const Duration(seconds: 25));

  try {
    final rejected = await connect(false);
    rejected.close();
    throw StateError('A server with an untrusted key was accepted');
  } on SSHError {
    if (!checkedFingerprint) rethrow;
  }

  final client = await connect(true);
  try {
    final session = await client.execute(
      'scroll-compat-pty',
      pty: const SSHPtyConfig(width: 90, height: 28),
    );
    final stdout = BytesBuilder();
    await session.stdout
        .forEach(stdout.add)
        .timeout(const Duration(seconds: 20));
    await session.done.timeout(const Duration(seconds: 20));
    if (utf8.decode(stdout.takeBytes()) != 'SCROLL-PTY: Школьник\r\n' ||
        session.exitCode != 0) {
      throw StateError('Missing expected PTY output or exit status');
    }
    stdoutLine(
      'Host key refusal and approval, public-key authentication, PTY and UTF-8 PASS',
    );
  } finally {
    client.close();
  }
}

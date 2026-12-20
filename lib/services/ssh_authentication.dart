import 'package:dartssh2/dartssh2.dart';

Future<SSHClient> connectAuthenticatedSsh({
  required String host,
  required int port,
  required String username,
  required List<SSHIdentity> identities,
  required SSHPasswordRequestHandler onPasswordRequest,
  required SSHUserInfoRequestHandler onUserInfoRequest,
  bool keysOnly = false,
  SSHHostkeyVerifyHandler? onVerifyHostKey,
  SSHUserauthBannerHandler? onUserauthBanner,
  void Function(SSHClient)? onClientCreated,
}) async {
  for (var usePassword = false; ; usePassword = true) {
    final socket = await SSHSocket.connect(host, port, timeout: const Duration(seconds: 15));
    SSHClient? client;
    var interactivePrompted = false;
    try {
      client = SSHClient(
        socket,
        username: username,
        identities: identities,
        onVerifyHostKey: onVerifyHostKey,
        onPasswordRequest: usePassword && !keysOnly ? onPasswordRequest : null,
        onUserInfoRequest: keysOnly ? null : (request) {
          interactivePrompted = true;
          return onUserInfoRequest(request);
        },
        onUserauthBanner: onUserauthBanner,
      );
      onClientCreated?.call(client);
      await client.authenticated;
      return client;
    } on SSHAuthAbortError catch (error) {
      client?.close();
      if (client == null) socket.close();
      if (keysOnly && error.reason is SSHHostkeyError) throw error.reason!;
      rethrow;
    } on SSHAuthFailError {
      client?.close();
      if (client == null) socket.close();
      if (keysOnly || usePassword || interactivePrompted) rethrow;
      // dartssh2 asks for a password before learning the server's methods.
    } catch (_) {
      client?.close();
      if (client == null) socket.close();
      rethrow;
    }
  }
}

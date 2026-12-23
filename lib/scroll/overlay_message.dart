import 'dart:async';

/// The pinned transport can deliver a message without replying.
/// Bound the transport wait; application acknowledgements remain separate.
Future<void> sendOverlayMessage(
  Future<dynamic> Function() send, {
  Duration timeout = const Duration(milliseconds: 350),
}) async {
  try {
    await send().timeout(timeout);
  } on TimeoutException {
    // Delivery is unknown. The caller must use its application-level reply.
  }
}

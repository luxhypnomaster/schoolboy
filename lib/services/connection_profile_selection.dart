import '../models/connection_target.dart';
import '../models/connection_type.dart';
import 'connection_storage.dart';

/// Saved or explicitly selected identities always take precedence. For a
/// Scroll agent whose profile was removed, recover only its exact pairing key.
List<String> selectConnectionIdentities({
  required ConnectionType type,
  required String target,
  required Iterable<String> availableIds,
  SavedConnection? saved,
  bool scroll = false,
}) {
  if (type == ConnectionType.local) return [];
  final ids = availableIds.toList();
  if (saved?.identityIds != null) return List.of(saved!.identityIds!);
  if (scroll && type == ConnectionType.iroh) {
    try {
      final parsed = ConnectionTarget.parse(target, type);
      final pairingId = 'local:${parsed.username}-${parsed.endpointId}';
      if (ids.contains(pairingId)) return [pairingId];
    } on FormatException {
      // The form may not yet contain a complete target.
    }
  }
  return ids.length == 1 ? [ids.single] : [];
}

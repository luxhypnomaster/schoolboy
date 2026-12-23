import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/models/connection_type.dart';
import 'package:iroh_ssh_app/services/connection_storage.dart';
import 'package:iroh_ssh_app/services/connection_profile_selection.dart';

void main() {
  final endpoint = List.filled(64, 'a').join();
  final otherEndpoint = List.filled(64, 'b').join();
  final schoolboy = 'local:schoolboy-$endpoint';
  final student = 'local:student-$endpoint';
  final other = 'local:schoolboy-$otherEndpoint';
  final ids = [schoolboy, student, other, 'local:Scroll'];

  test('recovers only the exact agent key after deleting its profile', () {
    for (final user in ['schoolboy', 'student']) {
      expect(selectConnectionIdentities(
        type: ConnectionType.iroh,
        target: '$user@$endpoint',
        availableIds: ids,
        scroll: true,
      ), ['local:$user-$endpoint']);
    }
  });

  test('no cross-agent or cross-endpoint guess with multiple identities', () {
    expect(selectConnectionIdentities(
      type: ConnectionType.iroh,
      target: 'student@$otherEndpoint',
      availableIds: ids,
      scroll: true,
    ), isEmpty);
  });

  test('explicit saved selection, including missing or empty keys, wins', () {
    for (final chosen in [<String>[], ['local:missing'], [student]]) {
      expect(selectConnectionIdentities(
        type: ConnectionType.iroh,
        target: 'schoolboy@$endpoint',
        availableIds: ids,
        saved: SavedConnection(target: 'schoolboy@$endpoint', identityIds: chosen),
        scroll: true,
      ), chosen);
    }
  });

  test('legacy single key and ordinary manual SSH remain compatible', () {
    expect(selectConnectionIdentities(
      type: ConnectionType.iroh,
      target: 'schoolboy@$endpoint',
      availableIds: ['local:Scroll'],
      scroll: true,
    ), ['local:Scroll']);
    expect(selectConnectionIdentities(
      type: ConnectionType.ssh,
      target: 'user@example.com',
      availableIds: ids,
    ), isEmpty);
    expect(selectConnectionIdentities(
      type: ConnectionType.local,
      target: '',
      availableIds: ids,
    ), isEmpty);
  });
}

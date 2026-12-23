import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final source = File('lib/scroll/home.dart').readAsStringSync();
  final activity = source.substring(
    source.indexOf("} else if (!widget.overlay && (message['scroll'] == 'scanQr'"),
    source.indexOf("} else if (!widget.overlay && message['scroll'] == 'import')"),
  );
  final caller = source.substring(
    source.indexOf('Future<String?> _activityOperation('),
    source.indexOf('Future<void> _connections()'),
  );

  test('QR route is acknowledged after navigation starts', () {
    final push = activity.indexOf('final routeResult = Navigator');
    expect(push, greaterThanOrEqualTo(0));
    expect(activity.indexOf("'scroll': 'qrOpened'", push), greaterThan(push));
  });

  test('late responses are correlated to current request', () {
    for (final field in ['opened', 'accepted', 'waiting']) {
      expect(activity, contains("message['request'] == _qrRequest && $field != null && !$field.isCompleted"));
    }
  });

  test('cancellation prevents delayed route and removes active route', () {
    expect(activity, contains('_scannerCancelled = true'));
    expect(activity, contains('if (_scannerCancelled || !mounted) return;'));
    expect(activity, contains('route.navigator?.removeRoute(route)'));
  });

  test('failure cancels and finally clears pending operation', () {
    expect(caller, contains("'scroll': 'qrCancel'"));
    final cleanup = caller.substring(caller.indexOf('} finally {'));
    for (final field in ['_qrAccepted', '_qrOpened', '_qrWaiting', '_qrRequest']) {
      expect(cleanup, contains('$field = null;'));
    }
    expect(cleanup, contains('ScrollAndroid.visible(true)'));
    expect(cleanup, contains('ScrollAndroid.focus(true)'));
  });

  test('acknowledgement, readiness and result waits are bounded', () {
    expect(caller, contains('Duration(seconds: 10)'));
    expect(caller, contains('Duration(seconds: 20)'));
    expect(caller, contains('Duration(minutes: 3)'));
  });
  test('launcher does not background an active scanner', () {
    expect(source, contains('if (_launchInProgress || _scannerRunning) return;'));
    expect(source, contains('_menuDepth == 0 && _qrWaiting == null'));
  });

  test('QR cancellation transport and focus waits are bounded', () {
    expect(caller, contains('focus(false).timeout(const Duration(seconds: 5))'));
    expect(caller, contains("}).timeout(const Duration(seconds: 2))"));
  });
}

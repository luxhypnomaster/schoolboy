import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('automatic connection never opens a menu or changes native focus', () {
    final home = File('lib/scroll/home.dart').readAsStringSync();
    final body = home.split('Future<void> _connectSaved() async {')[1].split('void _accept')[0];
    expect(body, isNot(contains('_openMenuWindow')));
    expect(body, isNot(contains('Navigator')));
    expect(body, isNot(contains('ScrollAndroid.focus')));
    expect(home, contains('Offstage(child: ConnectScreen('));
    expect(home, contains('onBackgroundResult: _backgroundResult'));
  });
  test('startup acknowledges a visible compact overlay before starting SSH', () {
    final home = File('lib/scroll/home.dart').readAsStringSync();
    final launch = home.split('Future<void> _launchOverlay() async {')[1].split('Future<void> _awaitOverlay')[0];
    final show = home.split('Future<void> _showFloating(')[1].split('Future<void> _hideFloating')[0];
    final complete = home.split('Future<void> _completeLaunch() async {')[1].split('Future<void> _openMenuWindow')[0];
    expect(launch, contains("await _awaitOverlay('showExisting')"));
    expect(launch, contains('await ScrollAndroid.waitUntilClosed()'));
    expect(show.indexOf('resetInactiveOverlay()'), lessThan(show.indexOf('await ScrollAndroid.window')));
    expect(show.indexOf("await _awaitOverlay('activate')"), lessThan(show.indexOf('await _completeLaunch()')));
    expect(complete.indexOf('backgroundForLaunch()'), lessThan(complete.indexOf("'scroll': 'startConnection'")));
    expect(launch, isNot(contains('ensureScrollServiceStarted')));
    expect(home, contains('backgroundColor: const Color(0xff101817)'));
  });
  test('exit is native and independent of SSH replies', () {
    final native = File('android/app/src/main/kotlin/com/github/futpib/iroh_ssh_app/OverlayExitReceiver.kt').readAsStringSync();
    expect(native, contains('PendingIntent.getBroadcast'));
    expect(native, contains('stopService(Intent(context, OverlayService::class.java))'));
    expect(native, contains('stopService(Intent(context, ForegroundService::class.java))'));
    expect(native, contains('finishOverlayActivity()'));
  });
  test('emergency close does not disconnect sessions', () {
    final service = File('lib/services/session_service.dart').readAsStringSync();
    final action = service.split("if (id == 'close_overlay')")[1].split("else if (id == 'disconnect_all')")[0];
    expect(action, contains('schoolboy/emergency_overlay'));
    expect(action, isNot(contains('_disconnectAllAndStop')));
    final native = File('android/app/src/main/kotlin/com/github/futpib/iroh_ssh_app/FgtEngineListener.kt').readAsStringSync();
    expect(native, contains('OverlayService::class.java'));
  });
}

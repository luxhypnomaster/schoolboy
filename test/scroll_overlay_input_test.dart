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
  test('emergency close does not disconnect sessions', () {
    final service = File('lib/services/session_service.dart').readAsStringSync();
    final action = service.split("if (id == 'close_overlay')")[1].split("else if (id == 'disconnect_all')")[0];
    expect(action, contains('schoolboy/emergency_overlay'));
    expect(action, isNot(contains('_disconnectAllAndStop')));
    final native = File('android/app/src/main/kotlin/com/github/futpib/iroh_ssh_app/FgtEngineListener.kt').readAsStringSync();
    expect(native, contains('OverlayService::class.java'));
  });
}

import 'package:iroh_ssh_app/services/scroll_diag.dart';
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:iroh_ssh_app/models/ssh_session_info.dart';
import 'package:iroh_ssh_app/services/session_messages.dart';
import 'package:iroh_ssh_app/src/rust/frb_generated.dart';
import 'package:iroh_ssh_app/screens/connect_screen.dart';
import 'package:iroh_ssh_app/screens/sessions_screen.dart';
import 'package:iroh_ssh_app/scroll/home.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  ScrollDiag.install();
  ScrollDiag.event('APP_START');
  await RustLib.init();

  if (Platform.isAndroid && !await FlutterOverlayWindow.isActive()) {
    FlutterForegroundTask.initCommunicationPort();
  }

  runApp(const IrohSshApp());
}

// X-SLAYER starts this entry point in its own Flutter engine.
@pragma('vm:entry-point')
Future<void> overlayMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  ScrollDiag.install();
  ScrollDiag.event('OVERLAY_START');
  await RustLib.init();
  runApp(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(brightness: Brightness.dark, scaffoldBackgroundColor: const Color(0xff101817), canvasColor: const Color(0xff101817)),
    home: const ScrollHome(existing: [], overlay: true),
  ));
}

class IrohSshApp extends StatefulWidget {
  const IrohSshApp({super.key, this.overlay = false});

  final bool overlay;

  @override
  State<IrohSshApp> createState() => _IrohSshAppState();
}

class _IrohSshAppState extends State<IrohSshApp> {
  final _navigatorKey = GlobalKey<NavigatorState>();
  List<SshSessionInfo>? _existingSessions;
  bool _checked = false;

  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid) {
      _checked = true;
    } else {
      _checkExistingService();
    }
  }

  Future<void> _checkExistingService() async {
    final running = await FlutterForegroundTask.isRunningService;
    if (running) {
      // Request session list from the running service
      final completer = Completer<List<SshSessionInfo>>();

      void onData(Object data) {
        if (data is! String) return;
        try {
          final event = ServiceEvent.decode(data);
          if (event is SessionListEvent) {
            FlutterForegroundTask.removeTaskDataCallback(onData);
            final sessions = event.sessions
                .map((s) => SshSessionInfo(
                      sessionId: s.sessionId,
                      host: s.host ?? 'localhost',
                      port: s.port,
                      username: s.username,
                      displayName: s.displayName,
                      kind: s.kind,
                      connectionType: s.connectionType,
                    ))
                .toList();
            if (!completer.isCompleted) {
              completer.complete(sessions);
            }
          }
        } catch (_) {}
      }

      FlutterForegroundTask.addTaskDataCallback(onData);
      FlutterForegroundTask.sendDataToTask(
        ListSessionsCommand().encode(),
      );

      // Wait up to 2 seconds for a response
      final sessions = await completer.future
          .timeout(const Duration(seconds: 2), onTimeout: () => []);
      FlutterForegroundTask.removeTaskDataCallback(onData);

      if (sessions.isNotEmpty && mounted) {
        setState(() {
          _existingSessions = sessions;
          _checked = true;
        });
        return;
      }
    }
    if (mounted) {
      setState(() => _checked = true);
    }
  }

  Widget _home() => _existingSessions != null && _existingSessions!.isNotEmpty
      ? SessionsScreen(existingSessions: _existingSessions!)
      : const ConnectScreen();

  @override
  Widget build(BuildContext context) {
    if (!_checked) {
      return MaterialApp(
        title: Platform.isAndroid ? 'Свиток' : 'Iroh SSH',
        theme: ThemeData(
          colorSchemeSeed: const Color(0xFF6C5CE7),
          useMaterial3: true,
          brightness: Brightness.dark,
        ),
        home: Scaffold(
          backgroundColor: widget.overlay ? Colors.transparent : null,
          body: widget.overlay ? const SizedBox.shrink() : const Center(child: CircularProgressIndicator()),
        ),
      );
    }

    return MaterialApp(
      navigatorKey: _navigatorKey,
      title: Platform.isAndroid ? 'Свиток' : 'Iroh SSH',
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF6C5CE7),
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: Platform.isAndroid ? Colors.transparent : null,
        canvasColor: Platform.isAndroid ? Colors.transparent : null,
      ),
      home: Platform.isAndroid
          ? ScrollHome(existing: _existingSessions ?? const [], overlay: widget.overlay)
          : _home(),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iroh_ssh_app/scroll/overlay_menu_back.dart';

void main() {
  testWidgets('Back unwinds child, parent and keeps terminal root', (tester) async {
    final key = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: key,
      home: const Scaffold(body: Text('terminal')),
    ));
    final navigator = key.currentState!;
    Future<bool> back({bool active = true, bool handoff = false}) =>
        OverlayMenuBack.pop(navigator, menuActive: active, activityHandoff: handoff);

    navigator.push<void>(MaterialPageRoute(
      builder: (context) => const Scaffold(body: Text('settings')),
    ));
    await tester.pumpAndSettle();
    showDialog<void>(
      context: navigator.context,
      builder: (_) => const AlertDialog(title: Text('details')),
    );
    await tester.pumpAndSettle();
    expect(await back(handoff: true), isFalse);
    expect(await back(active: false), isFalse);
    expect(find.text('details'), findsOneWidget);
    expect(await back(), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('settings'), findsOneWidget);
    expect(await back(), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('terminal'), findsOneWidget);
    expect(await back(), isFalse);
  });

  testWidgets('Back obeys PopScope while a draft is being sent', (tester) async {
    final key = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: key,
      home: const Scaffold(body: Text('terminal')),
    ));
    final navigator = key.currentState!;
    navigator.push<void>(MaterialPageRoute(
      builder: (_) => const PopScope(canPop: false, child: Scaffold(body: Text('sending'))),
    ));
    await tester.pumpAndSettle();
    expect(await OverlayMenuBack.pop(navigator, menuActive: true, activityHandoff: false), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('sending'), findsOneWidget);
  });
}

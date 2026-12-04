import 'dart:async';

import 'package:augustyniak_capture/features/shortcuts/presentation/quick_capture_panel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  late Completer<bool> gate;
  late Object? result;
  late bool closed;

  setUp(() {
    result = null;
    closed = false;
  });

  Future<void> open(WidgetTester tester) async {
    gate = Completer<bool>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () async {
                result = await showDialog<Object>(
                  context: context,
                  barrierDismissible: false,
                  builder: (BuildContext _) =>
                      QuickCapturePanel(onSave: (String body) => gate.future),
                );
                closed = true;
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'a note');
    await tester.pump();
  }

  Future<void> ctrlS(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  }

  testWidgets('a slow save still returns the chosen action', (tester) async {
    await open(tester);
    await ctrlS(tester);
    // The save spans frames, so the in-flight PopScope has been built.
    await tester.pump(const Duration(milliseconds: 50));
    expect(closed, isFalse);

    gate.complete(true);
    await tester.pumpAndSettle();

    expect(closed, isTrue);
    expect(result, QuickCaptureAction.screenshot);
    expect(find.byType(QuickCapturePanel), findsNothing);
  });

  testWidgets('a failed slow save keeps the panel open and runs nothing', (
    tester,
  ) async {
    await open(tester);
    await ctrlS(tester);
    await tester.pump(const Duration(milliseconds: 50));

    gate.complete(false);
    await tester.pumpAndSettle();

    expect(closed, isFalse);
    expect(result, isNull);
    expect(find.byType(QuickCapturePanel), findsOneWidget);
  });
}

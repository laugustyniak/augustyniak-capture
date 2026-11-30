import 'package:augustyniak_capture/features/shortcuts/presentation/quick_capture_panel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  late List<String> saved;
  late bool? popped;

  setUp(() {
    saved = <String>[];
    popped = null;
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () async {
                popped = await showDialog<bool>(
                  context: context,
                  builder: (BuildContext _) => QuickCapturePanel(
                    onSave: (String body) async {
                      saved.add(body);
                      return true;
                    },
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> submit(WidgetTester tester) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
  }

  testWidgets('Enter saves the typed text once and closes', (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField).first, 'a quick thought');
    await submit(tester);

    expect(saved, <String>['a quick thought']);
    expect(popped, isTrue);
    expect(find.byType(QuickCapturePanel), findsNothing);
  });

  testWidgets('a URL shows the Name field and saves a named link', (
    tester,
  ) async {
    await open(tester);
    expect(find.text('Name'), findsNothing);

    await tester.enterText(find.byType(TextField).first, 'https://example.com');
    await tester.pump();
    expect(find.text('Name'), findsOneWidget);

    await tester.enterText(find.byType(TextField).last, 'Example');
    await submit(tester);

    expect(saved, <String>['[Example](https://example.com)']);
  });

  testWidgets('an unnamed URL saves bare', (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField).first, 'https://example.com');
    await tester.pump();
    await submit(tester);

    expect(saved, <String>['https://example.com']);
  });

  testWidgets('Shift+Enter does not save', (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField).first, 'line one');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();

    expect(saved, isEmpty);
    expect(find.byType(QuickCapturePanel), findsOneWidget);
  });

  testWidgets('Enter on whitespace-only input saves nothing', (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField).first, '   ');
    await submit(tester);

    expect(saved, isEmpty);
    expect(find.byType(QuickCapturePanel), findsOneWidget);
  });

  testWidgets('Esc closes without saving', (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField).first, 'discard me');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(saved, isEmpty);
    expect(popped, isNull);
    expect(find.byType(QuickCapturePanel), findsNothing);
  });
}

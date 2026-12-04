import 'dart:async';

import 'package:augustyniak_capture/features/shortcuts/domain/window_presenter.dart';
import 'package:augustyniak_capture/features/shortcuts/presentation/quick_capture_panel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  late List<String> saved;
  late bool? popped;
  Future<bool> Function(String body)? saveOverride;

  setUp(() {
    saveOverride = null;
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
                  barrierDismissible: false,
                  builder: (BuildContext _) => QuickCapturePanel(
                    onSave: (String body) async {
                      saved.add(body);
                      return saveOverride == null
                          ? true
                          : await saveOverride!(body);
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

  testWidgets('Enter in the Name field saves the named link', (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField).first, 'https://example.com');
    await tester.pump();
    await tester.tap(find.byType(TextField).last);
    await tester.enterText(find.byType(TextField).last, 'Example');
    await submit(tester);

    expect(saved, <String>['[Example](https://example.com)']);
  });

  testWidgets('a false save keeps the panel and the text, and says so', (
    tester,
  ) async {
    saveOverride = (_) async => false;
    await open(tester);
    await tester.enterText(find.byType(TextField).first, 'keep me');
    await submit(tester);

    expect(find.byType(QuickCapturePanel), findsOneWidget);
    expect(find.text('keep me'), findsOneWidget);
    expect(find.text('Not saved. Try again.'), findsOneWidget);

    // Editing clears the message.
    await tester.enterText(find.byType(TextField).first, 'keep me too');
    await tester.pump();
    expect(find.text('Not saved. Try again.'), findsNothing);
  });

  testWidgets('a throwing save leaves the panel usable', (tester) async {
    int calls = 0;
    saveOverride = (_) async {
      if (calls++ == 0) throw StateError('disk full');
      return true;
    };
    await open(tester);
    await tester.enterText(find.byType(TextField).first, 'retry me');
    await submit(tester);

    expect(find.byType(QuickCapturePanel), findsOneWidget);
    expect(find.text('Not saved. Try again.'), findsOneWidget);

    await submit(tester);
    expect(saved, <String>['retry me', 'retry me']);
    expect(find.byType(QuickCapturePanel), findsNothing);
  });

  testWidgets('a second Enter while a save is in flight is dropped', (
    tester,
  ) async {
    final Completer<bool> gate = Completer<bool>();
    saveOverride = (_) => gate.future;
    await open(tester);
    await tester.enterText(find.byType(TextField).first, 'once');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(saved, <String>['once']);

    gate.complete(true);
    await tester.pumpAndSettle();
    expect(saved, hasLength(1));
    expect(find.byType(QuickCapturePanel), findsNothing);
  });

  testWidgets('Esc and the barrier do not close the panel mid-save', (
    tester,
  ) async {
    final Completer<bool> gate = Completer<bool>();
    saveOverride = (_) => gate.future;
    await open(tester);
    await tester.enterText(find.byType(TextField).first, 'busy');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(QuickCapturePanel), findsOneWidget);

    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();
    expect(find.byType(QuickCapturePanel), findsOneWidget);

    gate.complete(true);
    await tester.pumpAndSettle();
    expect(find.byType(QuickCapturePanel), findsNothing);
  });

  testWidgets('the barrier never closes an idle panel', (tester) async {
    await open(tester);
    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();
    expect(find.byType(QuickCapturePanel), findsOneWidget);
  });

  testWidgets('Enter while the IME is composing does not save', (tester) async {
    await open(tester);
    final TextEditingController field = tester
        .widget<TextField>(find.byType(TextField).first)
        .controller!;
    field.value = const TextEditingValue(
      text: 'nihon',
      selection: TextSelection.collapsed(offset: 5),
      composing: TextRange(start: 0, end: 5),
    );
    await tester.pump();
    await submit(tester);

    expect(saved, isEmpty);
    expect(find.byType(QuickCapturePanel), findsOneWidget);
  });

  testWidgets('Enter while composing in the Name field does not save', (
    tester,
  ) async {
    await open(tester);
    await tester.enterText(find.byType(TextField).first, 'https://example.com');
    await tester.pump();
    await tester.tap(find.byType(TextField).last);
    final TextEditingController name = tester
        .widget<TextField>(find.byType(TextField).last)
        .controller!;
    name.value = const TextEditingValue(
      text: 'ni',
      selection: TextSelection.collapsed(offset: 2),
      composing: TextRange(start: 0, end: 2),
    );
    await tester.pump();
    await submit(tester);

    expect(saved, isEmpty);
  });

  group('action strip', () {
    late Object? result;
    late bool closed;

    Future<void> openWith(
      WidgetTester tester, {
      bool cameraAvailable = false,
    }) async {
      result = null;
      closed = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) => TextButton(
                onPressed: () async {
                  result = await showDialog<Object?>(
                    context: context,
                    barrierDismissible: false,
                    builder: (BuildContext _) => QuickCapturePanel(
                      cameraAvailable: cameraAvailable,
                      onSave: (String body) async {
                        saved.add(body);
                        return saveOverride == null
                            ? true
                            : await saveOverride!(body);
                      },
                    ),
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
    }

    Future<void> chord(
      WidgetTester tester,
      LogicalKeyboardKey key, {
      bool ctrl = true,
      bool shift = false,
      bool alt = false,
    }) async {
      if (ctrl) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      if (alt) await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(key);
      if (alt) await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      if (ctrl) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    Finder chip(QuickCaptureAction action) =>
        find.byKey(Key('quick-capture-chip-${action.name}'));

    int chipCount() => QuickCaptureAction.values
        .where((QuickCaptureAction a) => chip(a).evaluate().isNotEmpty)
        .length;

    final Map<String, (LogicalKeyboardKey, bool, QuickCaptureAction)>
    chords = <String, (LogicalKeyboardKey, bool, QuickCaptureAction)>{
      'Ctrl+R': (LogicalKeyboardKey.keyR, false, QuickCaptureAction.voice),
      'Ctrl+S': (LogicalKeyboardKey.keyS, false, QuickCaptureAction.screenshot),
      'Ctrl+Shift+S': (
        LogicalKeyboardKey.keyS,
        true,
        QuickCaptureAction.screenshotWithVoice,
      ),
      'Ctrl+U': (LogicalKeyboardKey.keyU, false, QuickCaptureAction.upload),
      'Ctrl+P': (LogicalKeyboardKey.keyP, false, QuickCaptureAction.photo),
      'Ctrl+Shift+V': (LogicalKeyboardKey.keyV, true, QuickCaptureAction.video),
    };

    for (final MapEntry<String, (LogicalKeyboardKey, bool, QuickCaptureAction)>
        e
        in chords.entries) {
      testWidgets('${e.key} pops ${e.value.$3.name} without saving', (
        tester,
      ) async {
        await openWith(tester, cameraAvailable: true);
        await chord(tester, e.value.$1, shift: e.value.$2);

        expect(result, e.value.$3);
        expect(saved, isEmpty);
        expect(find.byType(QuickCapturePanel), findsNothing);
      });
    }

    testWidgets('typed text is saved before the action is returned', (
      tester,
    ) async {
      await openWith(tester);
      await tester.enterText(find.byType(TextField).first, 'note first');
      await chord(tester, LogicalKeyboardKey.keyS);

      expect(saved, <String>['note first']);
      expect(result, QuickCaptureAction.screenshot);
    });

    testWidgets('a failed draft save keeps the panel and returns no action', (
      tester,
    ) async {
      saveOverride = (_) async => false;
      await openWith(tester);
      await tester.enterText(find.byType(TextField).first, 'keep me');
      await chord(tester, LogicalKeyboardKey.keyR);

      expect(saved, <String>['keep me']);
      expect(closed, isFalse);
      expect(find.byType(QuickCapturePanel), findsOneWidget);
      expect(find.text('Not saved. Try again.'), findsOneWidget);
    });

    testWidgets('plain Ctrl+V still pastes and the panel stays open', (
      tester,
    ) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (MethodCall call) async {
          if (call.method == 'Clipboard.getData') {
            return <String, Object?>{'text': 'pasted'};
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await openWith(tester, cameraAvailable: true);
      await chord(tester, LogicalKeyboardKey.keyV);

      expect(find.text('pasted'), findsOneWidget);
      expect(closed, isFalse);
      expect(saved, isEmpty);
    });

    testWidgets('Ctrl+Shift+R, Ctrl+Alt+S and plain s fire nothing', (
      tester,
    ) async {
      await openWith(tester, cameraAvailable: true);
      await chord(tester, LogicalKeyboardKey.keyR, shift: true);
      await chord(tester, LogicalKeyboardKey.keyS, alt: true);
      await chord(tester, LogicalKeyboardKey.keyS, ctrl: false);

      expect(closed, isFalse);
      expect(find.byType(QuickCapturePanel), findsOneWidget);
      expect(saved, isEmpty);
    });

    testWidgets('camera chords and chips are inert without a camera', (
      tester,
    ) async {
      await openWith(tester);
      expect(chipCount(), 4);
      expect(chip(QuickCaptureAction.photo), findsNothing);
      expect(chip(QuickCaptureAction.video), findsNothing);

      await chord(tester, LogicalKeyboardKey.keyP);
      await chord(tester, LogicalKeyboardKey.keyV, shift: true);
      expect(closed, isFalse);
      expect(find.byType(QuickCapturePanel), findsOneWidget);
    });

    testWidgets('six chips with a camera', (tester) async {
      await openWith(tester, cameraAvailable: true);
      expect(chipCount(), 6);
    });

    testWidgets('tapping a chip pops its action', (tester) async {
      await openWith(tester, cameraAvailable: true);
      await tester.tap(chip(QuickCaptureAction.photo));
      await tester.pumpAndSettle();

      expect(result, QuickCaptureAction.photo);
    });

    testWidgets('an action is ignored while a save is in progress', (
      tester,
    ) async {
      final Completer<bool> gate = Completer<bool>();
      saveOverride = (_) => gate.future;
      await open(tester);
      await tester.enterText(find.byType(TextField).first, 'busy');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      await chord(tester, LogicalKeyboardKey.keyR);
      expect(find.byType(QuickCapturePanel), findsOneWidget);
      expect(saved, <String>['busy']);

      gate.complete(true);
      await tester.pumpAndSettle();
      expect(popped, isTrue);
    });

    testWidgets('a chip tap is ignored while a save is in progress', (
      tester,
    ) async {
      final Completer<bool> gate = Completer<bool>();
      saveOverride = (_) => gate.future;
      await openWith(tester);
      await tester.enterText(find.byType(TextField).first, 'busy');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      await tester.tap(chip(QuickCaptureAction.voice));
      await tester.pump();
      expect(closed, isFalse);

      gate.complete(true);
      await tester.pumpAndSettle();
      expect(result, isTrue);
    });

    testWidgets('6 chips + Name field + failed-save line fit the overlay', (
      tester,
    ) async {
      tester.view.physicalSize = quickCaptureOverlaySize;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      saveOverride = (_) async => false;
      await openWith(tester, cameraAvailable: true);
      await tester.enterText(
        find.byType(TextField).first,
        'https://example.com',
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(find.text('Name'), findsOneWidget);
      expect(find.text('Not saved. Try again.'), findsOneWidget);
      expect(chipCount(), 6);
      expect(tester.takeException(), isNull);
    });
  });

  group('showQuickCaptureOverlay', () {
    late _LogPresenter presenter;
    late Future<QuickCaptureAction?>? launched;

    setUp(() => presenter = _LogPresenter());

    Future<void> launch(WidgetTester tester) async {
      launched = null;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) => TextButton(
                onPressed: () => launched = showQuickCaptureOverlay(
                  context,
                  presenter,
                  onSave: (String _) async => true,
                  cameraAvailable: true,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('enters, shows, exits in order and returns the action', (
      tester,
    ) async {
      await launch(tester);
      expect(presenter.log, <String>['enter']);
      expect(find.byType(QuickCapturePanel), findsOneWidget);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(presenter.log, <String>['enter', 'exit']);
      expect(presenter.enteredSize, quickCaptureOverlaySize);
      expect(await launched, QuickCaptureAction.voice);
    });

    testWidgets('does not complete until exitOverlay is released', (
      tester,
    ) async {
      final Completer<void> gate = Completer<void>();
      presenter.exitGate = gate;
      await launch(tester);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      bool done = false;
      unawaited(launched!.then((_) => done = true));
      await tester.pumpAndSettle();
      expect(done, isFalse);

      gate.complete();
      await tester.pumpAndSettle();
      expect(done, isTrue);
      expect(await launched, QuickCaptureAction.screenshot);
    });
  });
}

class _LogPresenter implements WindowPresenter {
  final List<String> log = <String>[];
  Size? enteredSize;
  Completer<void>? exitGate;

  @override
  Future<void> present() async => log.add('present');

  @override
  Future<void> enterOverlay(Size size) async {
    enteredSize = size;
    log.add('enter');
  }

  @override
  Future<void> exitOverlay() async {
    log.add('exit');
    await exitGate?.future;
  }
}

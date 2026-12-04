import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:augustyniak_capture/features/recordings/data/media_picker.dart';
import 'package:augustyniak_capture/features/recordings/data/recordings_repository.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/shortcuts/presentation/quick_capture_panel.dart';
import 'package:augustyniak_capture/features/transcription/data/transcription_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:record/record.dart';

/// In-memory index, source files in a temp dir. `saveAll` throws once any row
/// is `pendingTranscription` (the enqueue step), keyed on status because the
/// unawaited content-hash backfill does its own `saveAll`.
class _FailOnQueuedRepository extends RecordingsRepository {
  _FailOnQueuedRepository(this.directory);

  final Directory directory;
  List<Recording> saved = <Recording>[];

  @override
  Future<File> createSourceFile(String id, String extension) async =>
      File(p.join(directory.path, '$id.$extension'));

  @override
  Future<List<Recording>> loadAll() async => <Recording>[];

  @override
  Future<void> saveAll(List<Recording> recordings) async {
    if (recordings.any(
      (Recording r) => r.status == RecordingStatus.pendingTranscription,
    )) {
      throw const FileSystemException('disk full');
    }
    saved = List<Recording>.from(recordings);
  }
}

class _NoPicker implements MediaPicker {
  @override
  Future<List<PickedMedia>> pick(CaptureType type) async => <PickedMedia>[];
}

class _FakePlayer implements AudioPlayer {
  @override
  Stream<void> get onPlayerComplete => const Stream<void>.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) async => null;
}

class _FakeRecorder implements AudioRecorder {
  @override
  dynamic noSuchMethod(Invocation invocation) async => null;
}

void main() {
  late List<String> saved;
  late Object? popped;
  Future<bool> Function(String body)? saveOverride;

  setUp(() {
    saveOverride = null;
    saved = <String>[];
    popped = null;
  });

  Future<void> open(
    WidgetTester tester, {
    bool screenshotAvailable = true,
    bool cameraAvailable = true,
    bool voiceAvailable = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () async {
                popped = await showDialog<Object?>(
                  context: context,
                  barrierDismissible: false,
                  builder: (BuildContext _) => QuickCapturePanel(
                    screenshotAvailable: screenshotAvailable,
                    cameraAvailable: cameraAvailable,
                    voiceAvailable: voiceAvailable,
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

  // AC-2: the panel is bound to the real controller, whose enqueue step fails
  // after the note is persisted. That is a save, so the panel closes and offers
  // no retry; the index holds exactly one row.
  group('AC-2 panel bound to a real controller', () {
    late Directory dir;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('augustyniak_capture_panel_');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    testWidgets('AC-2 a failed enqueue leaves one row and no retry prompt', (
      tester,
    ) async {
      final _FailOnQueuedRepository repo = _FailOnQueuedRepository(dir);
      final RecordingsController controller = RecordingsController(
        repository: repo,
        transcriptionService: const DisabledTranscriptionService(),
        mediaPicker: _NoPicker(),
        recorder: _FakeRecorder(),
        player: _FakePlayer(),
      );
      await tester.runAsync(controller.initialize);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) => TextButton(
                onPressed: () async {
                  popped = await showDialog<bool>(
                    context: context,
                    barrierDismissible: false,
                    builder: (BuildContext _) =>
                        QuickCapturePanel(onSave: controller.addTextNote),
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
      await tester.enterText(find.byType(TextField).first, 'one thought');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);

      // The save does real file IO: alternate real-time waits with pumps so
      // the microtasks each await queues get flushed. Poll for the answer.
      for (int i = 0; i < 300 && popped == null; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(find.text('Not saved. Try again.'), findsNothing);
      expect(find.byType(QuickCapturePanel), findsNothing);
      expect(popped, isTrue);
      expect(repo.saved, hasLength(1));
      expect(controller.recordings, hasLength(1));

      // No panel is left to retry from; one row is the final state.
      for (int i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(repo.saved, hasLength(1));
      controller.dispose();
    });
  });

  // ---- #485 action strip -------------------------------------------------

  Key chip(QuickCaptureAction a) => ValueKey<String>('quick-capture-${a.name}');

  Future<void> chord(
    WidgetTester tester,
    LogicalKeyboardKey key, {
    bool shift = false,
    bool alt = false,
    LogicalKeyboardKey mod = LogicalKeyboardKey.controlLeft,
  }) async {
    await tester.sendKeyDownEvent(mod);
    if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    if (alt) await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(key);
    if (alt) await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(mod);
    await tester.pumpAndSettle();
  }

  final Map<QuickCaptureAction, (LogicalKeyboardKey, bool)> chords =
      <QuickCaptureAction, (LogicalKeyboardKey, bool)>{
        QuickCaptureAction.voice: (LogicalKeyboardKey.keyR, false),
        QuickCaptureAction.screenshot: (LogicalKeyboardKey.keyS, false),
        QuickCaptureAction.screenshotVoice: (LogicalKeyboardKey.keyS, true),
        QuickCaptureAction.upload: (LogicalKeyboardKey.keyU, false),
        QuickCaptureAction.photo: (LogicalKeyboardKey.keyP, false),
        QuickCaptureAction.video: (LogicalKeyboardKey.keyV, true),
      };

  for (final QuickCaptureAction action in QuickCaptureAction.values) {
    testWidgets('AC-1 Ctrl chord pops exactly ${action.name}', (tester) async {
      await open(tester);
      final (LogicalKeyboardKey key, bool shift) = chords[action]!;
      await chord(tester, key, shift: shift);

      expect(popped, action);
      expect(saved, isEmpty);
      expect(find.byType(QuickCapturePanel), findsNothing);
    });
  }

  testWidgets('AC-1 Meta works like Ctrl', (tester) async {
    await open(tester);
    await chord(
      tester,
      LogicalKeyboardKey.keyU,
      mod: LogicalKeyboardKey.metaLeft,
    );
    expect(popped, QuickCaptureAction.upload);
  });

  testWidgets('AC-1 Alt in the chord disables it', (tester) async {
    await open(tester);
    await chord(tester, LogicalKeyboardKey.keyR, alt: true);
    expect(popped, isNull);
    expect(find.byType(QuickCapturePanel), findsOneWidget);
  });

  testWidgets('AC-1 tapping a chip pops the same action as its key', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.byKey(chip(QuickCaptureAction.screenshotVoice)));
    await tester.pumpAndSettle();
    expect(popped, QuickCaptureAction.screenshotVoice);
  });

  testWidgets('AC-1 the strip shows a key hint on every chip', (tester) async {
    await open(tester);
    for (final String hint in <String>[
      'Ctrl+R',
      'Ctrl+S',
      'Ctrl+Shift+S',
      'Ctrl+U',
      'Ctrl+P',
      'Ctrl+Shift+V',
    ]) {
      expect(find.textContaining(hint), findsWidgets, reason: hint);
    }
    for (final QuickCaptureAction a in QuickCaptureAction.values) {
      expect(find.byKey(chip(a)), findsOneWidget, reason: a.name);
    }
  });

  testWidgets('AC-2 no camera: photo and video chips and keys are gone', (
    tester,
  ) async {
    await open(tester, cameraAvailable: false);
    expect(find.byKey(chip(QuickCaptureAction.photo)), findsNothing);
    expect(find.byKey(chip(QuickCaptureAction.video)), findsNothing);
    expect(find.byKey(chip(QuickCaptureAction.upload)), findsOneWidget);

    await chord(tester, LogicalKeyboardKey.keyP);
    await chord(tester, LogicalKeyboardKey.keyV, shift: true);
    expect(popped, isNull);
    expect(find.byType(QuickCapturePanel), findsOneWidget);
  });

  testWidgets('AC-2 no screenshot: both screenshot chips and keys are gone', (
    tester,
  ) async {
    await open(tester, screenshotAvailable: false);
    expect(find.byKey(chip(QuickCaptureAction.screenshot)), findsNothing);
    expect(find.byKey(chip(QuickCaptureAction.screenshotVoice)), findsNothing);

    await chord(tester, LogicalKeyboardKey.keyS);
    await chord(tester, LogicalKeyboardKey.keyS, shift: true);
    expect(popped, isNull);
    expect(find.byType(QuickCapturePanel), findsOneWidget);
    expect(saved, isEmpty);
  });

  testWidgets('AC-2 already recording: voice chip and key are gone', (
    tester,
  ) async {
    await open(tester, voiceAvailable: false);
    expect(find.byKey(chip(QuickCaptureAction.voice)), findsNothing);

    await chord(tester, LogicalKeyboardKey.keyR);
    expect(popped, isNull);
    expect(find.byType(QuickCapturePanel), findsOneWidget);
  });

  testWidgets('AC-1x a non-empty draft deactivates chords and chips', (
    tester,
  ) async {
    await open(tester);
    await tester.enterText(find.byType(TextField).first, 'typed');
    await tester.pump();

    await chord(tester, LogicalKeyboardKey.keyR);
    await chord(tester, LogicalKeyboardKey.keyU);
    await tester.tap(
      find.byKey(chip(QuickCaptureAction.upload)),
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();

    expect(popped, isNull);
    expect(find.byType(QuickCapturePanel), findsOneWidget);
    expect(find.text('typed'), findsOneWidget);
  });

  testWidgets('AC-1x clearing the draft re-activates the chords', (
    tester,
  ) async {
    await open(tester);
    await tester.enterText(find.byType(TextField).first, 'typed');
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, '');
    await tester.pump();
    await chord(tester, LogicalKeyboardKey.keyU);
    expect(popped, QuickCaptureAction.upload);
  });

  testWidgets('AC-1x Ctrl+S in the field keeps the draft, no type, no save', (
    tester,
  ) async {
    await open(tester);
    await tester.enterText(find.byType(TextField).first, 'keep');
    await tester.pump();
    await chord(tester, LogicalKeyboardKey.keyS);

    expect(saved, isEmpty);
    expect(popped, isNull);
    expect(find.text('keep'), findsOneWidget);
    expect(find.byType(QuickCapturePanel), findsOneWidget);
  });

  testWidgets('AC-1x chords are inert while a save is in flight', (
    tester,
  ) async {
    final Completer<bool> gate = Completer<bool>();
    saveOverride = (_) => gate.future;
    await open(tester);
    await tester.enterText(find.byType(TextField).first, 'busy');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    await chord(tester, LogicalKeyboardKey.keyU);
    expect(popped, isNull);
    expect(find.byType(QuickCapturePanel), findsOneWidget);

    gate.complete(true);
    await tester.pumpAndSettle();
    expect(popped, isTrue);
  });

  testWidgets('AC-1x save still pops true, not an action', (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField).first, 'note');
    await submit(tester);
    expect(popped, isTrue);
  });

  Future<void> tabTo(WidgetTester tester, QuickCaptureAction a) async {
    for (int i = 0; i < 12; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      bool onChip = false;
      FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
        if (e.widget.key == chip(a)) onChip = true;
        return !onChip;
      });
      if (onChip) return;
    }
    fail('Tab never reached the ${a.name} chip');
  }

  testWidgets('AC-1x a chip is reachable by Tab and Enter activates it', (
    tester,
  ) async {
    await open(tester);
    await tabTo(tester, QuickCaptureAction.upload);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(popped, QuickCaptureAction.upload);
    expect(saved, isEmpty);
  });

  testWidgets('AC-1x Space activates a focused chip', (tester) async {
    await open(tester);
    await tabTo(tester, QuickCaptureAction.screenshot);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(popped, QuickCaptureAction.screenshot);
  });

  test('AC-1x the panel constructor is not const (paints Console colours)', () {
    final String src = File(
      'lib/features/shortcuts/presentation/quick_capture_panel.dart',
    ).readAsStringSync();
    expect(src, isNot(contains('const QuickCapturePanel(')));
  });
}

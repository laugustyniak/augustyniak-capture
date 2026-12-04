import 'package:augustyniak_capture/features/shortcuts/domain/window_presenter.dart';
import 'package:augustyniak_capture/features/shortcuts/presentation/quick_capture_flow.dart';
import 'package:augustyniak_capture/features/shortcuts/presentation/quick_capture_panel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _RecordingPresenter implements WindowPresenter {
  _RecordingPresenter(this.log);
  final List<String> log;

  @override
  Future<void> present() async => log.add('present');

  @override
  Future<void> enterOverlay(Size size) async => log.add('enter');

  @override
  Future<void> exitOverlay() async => log.add('exit');
}

void main() {
  late List<String> log;
  Future<void> Function(QuickCaptureAction)? dispatchOverride;
  Object? flowError;

  setUp(() {
    log = <String>[];
    dispatchOverride = null;
    flowError = null;
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () async {
                try {
                  await showQuickCapture(
                    context: context,
                    windowPresenter: _RecordingPresenter(log),
                    onSave: (String body) async {
                      log.add('save:$body');
                      return true;
                    },
                    dispatch: (QuickCaptureAction a) async {
                      log.add('dispatch:${a.name}');
                      if (dispatchOverride != null) await dispatchOverride!(a);
                    },
                    screenshotAvailable: true,
                    cameraAvailable: true,
                    voiceAvailable: true,
                  );
                } catch (e) {
                  flowError = e;
                }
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

  testWidgets('AC-1 chord: enter, dialog, exit, then dispatch', (tester) async {
    await open(tester);
    expect(log, <String>['enter']);
    expect(find.byType(QuickCapturePanel), findsOneWidget);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyU);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(log, <String>['enter', 'exit', 'dispatch:upload']);
  });

  testWidgets('AC-1 Esc: enter and exit, no dispatch', (tester) async {
    await open(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(log, <String>['enter', 'exit']);
  });

  testWidgets('AC-1 save: enter and exit, no dispatch', (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField).first, 'hello');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(log, <String>['enter', 'save:hello', 'exit']);
  });

  testWidgets('AC-1 a throwing dispatch still ran exit first', (tester) async {
    dispatchOverride = (_) async => throw StateError('no screen');
    await open(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(log, <String>['enter', 'exit', 'dispatch:voice']);
    expect(flowError, isA<StateError>());
  });
}

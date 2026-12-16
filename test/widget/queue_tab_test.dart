import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:augustyniak_capture/app/ui_kit.dart';
import 'package:augustyniak_capture/core/database/app_database.dart';
import 'package:augustyniak_capture/core/sync/cloud_sync_coordinator.dart';
import 'package:augustyniak_capture/features/costs/data/usage_repository.dart';
import 'package:augustyniak_capture/features/costs/domain/usage_event.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_category.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_priority.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';
import 'package:augustyniak_capture/features/recordings/presentation/capture_focus_view.dart';
import 'package:augustyniak_capture/features/recordings/presentation/queue_list_row.dart';
import 'package:augustyniak_capture/features/recordings/presentation/queue_tab.dart';
import 'package:augustyniak_capture/features/recordings/presentation/queue_toolbar.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recording_card.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recording_editor.dart';
import 'package:augustyniak_capture/features/recordings/presentation/recordings_controller.dart';
import 'package:augustyniak_capture/features/projects/data/projects_repository.dart';
import 'package:augustyniak_capture/features/projects/domain/project.dart';
import 'package:augustyniak_capture/features/projects/presentation/projects_controller.dart';
import 'package:augustyniak_capture/features/auth/data/secure_auth_storage.dart';
import 'package:augustyniak_capture/features/sync/data/e2ee_service.dart';
import 'package:augustyniak_capture/features/sync/domain/e2ee_cipher.dart';
import 'package:augustyniak_capture/features/sync/presentation/e2ee_passphrase_dialog.dart';

import 'package:augustyniak_capture/features/settings/domain/app_settings.dart';
import '../support/harness.dart';
import '../sync/fake_e2ee_settings_store.dart';

class _InMemorySecureStore implements SecureValueStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<bool> containsKey(String key) async => values.containsKey(key);

  @override
  Future<void> delete(String key) async => values.remove(key);

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

/// Taken from the widget rather than retyped, so renaming the label cannot
/// leave a test asserting a string nothing renders any more.
const String openLabel = RecordingCard.openVideoLabel;

/// A 1×1 PNG. The decoder goes by content, not by the `.thumb.jpg` name, and a
/// real image is what makes the difference between "poster rendered" and
/// "poster fell back" observable.
final Uint8List _pixel = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8'
  'BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

/// A repository whose trash holds [held] `held-*` files until released.
class _HeldTrashRepository extends FakeRecordingsRepository {
  _HeldTrashRepository(super.directory, {required this.held});

  int held;

  @override
  Future<int> pruneTrash({DateTime? now}) async => 0;

  @override
  Future<int> heldTrashCount() async => held;

  @override
  Future<int> releaseHeldTrash({DateTime? now}) async {
    final int released = held;
    held = 0;
    return released;
  }
}

/// Guards the queue list: which items a filter shows, what a card renders per
/// capture type, what the search matches on, and — since the design put counts
/// on the chips — that those counts partition the queue instead of
/// double-counting it.
void main() {
  late Directory appDir;

  setUp(
    () => appDir = Directory.systemTemp.createTempSync(
      'augustyniak_capture_queue_',
    ),
  );
  tearDown(() => appDir.deleteSync(recursive: true));

  Future<void> pumpQueue(
    WidgetTester tester,
    RecordingsController controller, {
    ProjectsController? projects,
    UsageRepository? usageRepository,
    E2eeService? e2ee,
  }) async {
    await tester.pumpWidget(
      hostTab(
        () => QueueTab(
          controller: controller,
          projects: projects,
          usageRepository: usageRepository,
          e2ee: e2ee,
        ),
        listenable: projects == null
            ? controller
            : Listenable.merge(<Listenable>[controller, projects]),
      ),
    );
    await tester.pump();
  }

  testWidgets('held synced deletes show a notice that CONFIRM clears (#304)', (
    WidgetTester tester,
  ) async {
    final _HeldTrashRepository repository = _HeldTrashRepository(
      appDir,
      held: 3,
    );
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      repository: repository,
    );
    await tester.runAsync(controller.recoverOrphans);

    await pumpQueue(tester, controller);

    expect(
      find.text(
        "Another device deleted recordings · 3 files kept in the recordings "
        "folder's .trash · CONFIRM removes them after 30 days",
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('CONFIRM'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();

    expect(find.textContaining('.trash'), findsNothing);
    expect(controller.heldSyncTrashFiles, 0);
  });

  testWidgets('the send control shows on a projectless capture with text', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle semantics = tester.ensureSemantics();
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'with', transcript: 'Something to ask.'),
        makeRecording(id: 'without', title: 'Still transcribing'),
      ],
    );

    await pumpQueue(tester, controller);

    // One of the two: the capture with no text of its own has nothing to send,
    // and the card's stand-in title is not text.
    expect(find.bySemanticsLabel(RecordingCard.handoffLabel), findsOneWidget);
    semantics.dispose();
  });

  /// Lets real filesystem work finish: opening a source stats the file, and
  /// `Image.file` reads and decodes one — neither of which the fake-async zone
  /// a tap runs in will ever advance. `runAsync` hands the isolate back to the
  /// real event loop; the following `pump` renders what completion produced.
  Future<void> settleIo(WidgetTester tester) async {
    for (int i = 0; i < 4; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  /// The five status buckets moved from a chip row onto one menu button when
  /// the toolbar collapsed to a single line, so selecting one is now two taps.
  /// The button always names the active bucket and its count.
  Future<void> openStatusMenu(WidgetTester tester) async {
    await tester.tap(find.byType(QueueStatusMenu));
    await tester.pumpAndSettle();
  }

  Future<void> selectStatus(WidgetTester tester, String label) async {
    await openStatusMenu(tester);
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  Future<void> openTypeMenu(WidgetTester tester) async {
    await tester.tap(find.byType(QueueTypeMenu));
    await tester.pumpAndSettle();
  }

  Future<void> selectType(WidgetTester tester, String label) async {
    await openTypeMenu(tester);
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  testWidgets('empty index shows the empty panel, not a list', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
    );
    await pumpQueue(tester, controller);

    expect(find.text('Nothing captured yet.'), findsOneWidget);
    expect(find.text('0 captures'), findsOneWidget);
  });

  testWidgets('capture rows select notes and merge two once', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'first', title: 'First note', transcript: 'one'),
        makeRecording(id: 'second', title: 'Second note', transcript: 'two'),
      ],
    );
    final Completer<String?> mergeResult = Completer<String?>();
    List<String>? mergedIds;
    bool failMerge = false;
    await tester.pumpWidget(
      hostTab(
        () => QueueTab(
          controller: controller,
          mergeRecordings: (Iterable<String> ids, {bool closeOriginals = false}) {
            mergedIds = ids.toList();
            if (failMerge) return Future<String?>.value();
            return mergeResult.future;
          },
        ),
        listenable: controller,
      ),
    );
    await tester.pump();

    expect(find.bySemanticsLabel('Select First note to merge'), findsOneWidget);
    expect(find.bySemanticsLabel('Select Second note to merge'), findsOneWidget);
    expect(find.text('MERGE 2'), findsNothing);

    await tester.tap(find.bySemanticsLabel('Select First note to merge'));
    await tester.pump();
    expect(find.text('1 selected'), findsOneWidget);
    expect(find.text('MERGE 1'), findsOneWidget);
    expect(
      tester.widget<TextButton>(find.widgetWithText(TextButton, 'MERGE 1'))
          .onPressed,
      isNull,
    );

    await tester.tap(find.bySemanticsLabel('Select Second note to merge'));
    await tester.pump();
    await tester.tap(find.widgetWithText(TextButton, 'MERGE 2'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'MERGE').last);
    // Past the dialog's exit; `pumpAndSettle` would wait on the spinner.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(mergedIds, <String>['first', 'second']);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(
      tester.widget<TextButton>(find.widgetWithText(TextButton, 'MERGING'))
          .onPressed,
      isNull,
    );

    mergeResult.complete('first');
    await tester.pump();
    expect(find.textContaining('selected'), findsNothing);
    expect(find.textContaining('MERGE'), findsNothing);

    failMerge = true;
    await tester.tap(find.bySemanticsLabel('Select First note to merge'));
    await tester.tap(find.bySemanticsLabel('Select Second note to merge'));
    await tester.pump();
    await tester.tap(find.widgetWithText(TextButton, 'MERGE 2'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'MERGE').last);
    // Past the dialog's exit; `pumpAndSettle` would wait on the spinner.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('2 selected'), findsNothing);
    expect(
      find.text('The selected captures could not be merged.'),
      findsOneWidget,
    );
    expect(find.widgetWithText(TextButton, 'MERGE 2'), findsOneWidget);
  });

  testWidgets('merge checkboxes stay reachable in every queue layout', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'note', title: 'Visible note', transcript: 'text'),
      ],
    );

    // A phone has no checkbox at rest: selection starts with a long-press.
    tester.view.physicalSize = const Size(400, 900);
    await pumpQueue(tester, controller);
    expect(find.byType(Checkbox), findsNothing);
    await tester.longPress(find.text('Visible note'));
    await tester.pump();
    expect(find.text('1 selected'), findsOneWidget);

    for (final double width in <double>[800, 1400]) {
      tester.view.physicalSize = Size(width, 900);
      await pumpQueue(tester, controller);
      expect(
        find.byType(Checkbox),
        findsWidgets,
        reason: 'missing checkbox widget at width $width',
      );
      expect(
        find.bySemanticsLabel('Select Visible note to merge'),
        findsOneWidget,
        reason: 'missing merge selection at width $width',
      );
    }
  });

  testWidgets('sync status shows skipped stages when cloud is not configured', (
    WidgetTester tester,
  ) async {
    AppDatabase.resetForTesting();
    final Database db = sqlite3.openInMemory();
    await AppDatabase.getInstance(overrideDb: db);
    addTearDown(() {
      AppDatabase.resetForTesting();
      db.close();
    });
    final RecordingsController controller = await buildRecordingsController(appDir);
    final Future<CloudSyncReport> active = controller.syncCloud();
    final List<CloudSyncStage> joinedStages = <CloudSyncStage>[];
    final Future<CloudSyncReport> joined = controller.syncCloud(
      onProgress: (CloudSyncProgress progress) => joinedStages.add(progress.stage),
    );
    expect(identical(active, joined), isTrue);
    await joined;
    expect(joinedStages, <CloudSyncStage>[
      CloudSyncStage.checking,
      CloudSyncStage.complete,
    ]);
    await pumpQueue(tester, controller);

    await tester.tap(find.text('SYNC CLOUD'));
    await settleIo(tester);

    expect(find.text('Cloud sync is not configured'), findsOneWidget);
    expect(find.text('NOTES · not configured'), findsOneWidget);
    expect(find.text('FILES · not configured'), findsOneWidget);
    // No Supabase, no key holder: encryption is not a question here.
    expect(find.textContaining('ENCRYPTION'), findsNothing);
  });

  testWidgets('sync status says NOT ENCRYPTED without a key and follows the key when one arrives', (
    WidgetTester tester,
  ) async {
    // #297: a signed-in install synced in plaintext and nothing on screen
    // said so. With a key holder present the status line is never silent
    // about which of the two happened, and it follows the key live.
    AppDatabase.resetForTesting();
    final Database db = sqlite3.openInMemory();
    await AppDatabase.getInstance(overrideDb: db);
    addTearDown(() {
      AppDatabase.resetForTesting();
      db.close();
    });
    final E2eeService e2ee = E2eeService(
      secureStore: _InMemorySecureStore(),
      kdf: E2eeKeyDerivation(iterations: 1000),
    );
    addTearDown(e2ee.dispose);
    final RecordingsController controller = await buildRecordingsController(appDir);
    await pumpQueue(tester, controller, e2ee: e2ee);

    // Signed out: nothing syncs, so nothing is said.
    expect(find.text(QueueTab.notEncryptedBanner), findsNothing);

    // Signed in, no key: the banner is up before any run and without the
    // sync panel — the launch and edit-debounce syncs never open one.
    await e2ee.followIdentity('u');
    await tester.pump();
    expect(find.text(QueueTab.notEncryptedBanner), findsOneWidget);

    await tester.tap(find.text('SYNC CLOUD'));
    await settleIo(tester);
    expect(find.textContaining('ENCRYPTION · NOT ENCRYPTED'), findsOneWidget);
    expect(find.textContaining('end-to-end'), findsNothing);

    await e2ee.setupPassphrase(userId: 'u', passphrase: 'p');
    await tester.pump();

    expect(find.text(QueueTab.notEncryptedBanner), findsNothing);
    expect(find.textContaining('NOT ENCRYPTED'), findsNothing);
    expect(find.textContaining('end-to-end'), findsOneWidget);
  });

  /// The derivation runs as real async work; wait for the service to say
  /// it landed rather than pumping a guessed number of frames. Each pump
  /// advances the fake clock, which is fine only because the KDF and the
  /// fakes are microtask-driven pure Dart — nothing here waits on a real
  /// timer.
  Future<void> pumpUntil(WidgetTester tester, bool Function() done) async {
    for (int i = 0; i < 500 && !done(); i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue, reason: 'condition not reached');
  }

  Future<E2eeService> e2eeWith(FakeE2eeSettingsStore settings, {_InMemorySecureStore? keyring}) async {
    final E2eeService e2ee = E2eeService(
      secureStore: keyring ?? _InMemorySecureStore(),
      kdf: E2eeKeyDerivation(iterations: 1000),
      settings: settings,
    );
    addTearDown(e2ee.dispose);
    return e2ee;
  }

  testWidgets('set-up from the banner warns about loss, then seals the next run (#317)', (
    WidgetTester tester,
  ) async {
    AppDatabase.resetForTesting();
    final Database db = sqlite3.openInMemory();
    await AppDatabase.getInstance(overrideDb: db);
    addTearDown(() {
      AppDatabase.resetForTesting();
      db.close();
    });
    final FakeE2eeSettingsStore settings = FakeE2eeSettingsStore();
    final E2eeService e2ee = await e2eeWith(settings);
    final RecordingsController controller = await buildRecordingsController(appDir);
    await pumpQueue(tester, controller, e2ee: e2ee);

    await e2ee.followIdentity('u');
    await tester.pump();
    expect(find.text(QueueTab.unconfirmedBanner), findsOneWidget);
    expect(find.text(QueueTab.lockedBanner), findsNothing);

    await tester.tap(find.text('SET UP ENCRYPTION'));
    await tester.pump();
    // The Queue has its own search field; only the dialog's count here.
    final Finder fields = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    // The warning is on screen before anything can be submitted.
    expect(find.text(E2eePassphraseDialog.lossWarning), findsOneWidget);
    expect(find.text('SET UP END-TO-END ENCRYPTION'), findsOneWidget);
    expect(fields, findsNWidgets(2));

    final Finder submit = find.widgetWithText(FilledButton, 'SET UP');
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    await tester.enterText(fields.first, 'short');
    await tester.pump();
    expect(find.text(E2eePassphraseDialog.tooShort), findsOneWidget);
    await tester.enterText(fields.first, 'correct horse');
    await tester.enterText(fields.last, 'wrong horse!');
    await tester.pump();
    expect(find.text(E2eePassphraseDialog.mismatch), findsOneWidget);
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    expect(settings.rows, isEmpty);

    await tester.enterText(fields.last, 'correct horse');
    await tester.pump();
    expect(tester.widget<FilledButton>(submit).onPressed, isNotNull);
    await tester.tap(submit);
    await pumpUntil(tester, () => e2ee.isUnlocked);
    await tester.pump(const Duration(milliseconds: 300)); // dialog pop transition

    expect(settings.rows['u'], isNotNull);
    expect(find.text(E2eePassphraseDialog.lossWarning), findsNothing);
    expect(find.text(QueueTab.notEncryptedBanner), findsNothing);
    expect(find.text('SET UP ENCRYPTION'), findsNothing);

    await tester.tap(find.text('SYNC CLOUD'));
    await settleIo(tester);
    expect(find.text('ENCRYPTION · end-to-end, sealed on this device'), findsOneWidget);
  });

  testWidgets('the unconfirmed banner fits a phone-width viewport (#379)', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    AppDatabase.resetForTesting();
    final Database db = sqlite3.openInMemory();
    await AppDatabase.getInstance(overrideDb: db);
    addTearDown(() {
      AppDatabase.resetForTesting();
      db.close();
    });
    final E2eeService e2ee = await e2eeWith(FakeE2eeSettingsStore());
    final RecordingsController controller = await buildRecordingsController(appDir);
    await pumpQueue(tester, controller, e2ee: e2ee);

    await e2ee.followIdentity('u');
    await tester.pump();
    expect(find.text('SYNC WITHOUT ENCRYPTION'), findsOneWidget);
    expect(find.text('SET UP ENCRYPTION'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a fresh device pauses sync until plaintext is confirmed once (#379)', (
    WidgetTester tester,
  ) async {
    AppDatabase.resetForTesting();
    final Database db = sqlite3.openInMemory();
    await AppDatabase.getInstance(overrideDb: db);
    addTearDown(() {
      AppDatabase.resetForTesting();
      db.close();
    });
    final E2eeService e2ee = await e2eeWith(FakeE2eeSettingsStore());
    final RecordingsController controller = await buildRecordingsController(appDir);
    await pumpQueue(tester, controller, e2ee: e2ee);

    await e2ee.followIdentity('u');
    await tester.pump();
    expect(find.text(QueueTab.unconfirmedBanner), findsOneWidget);
    expect(find.text(QueueTab.notEncryptedBanner), findsNothing);
    expect(find.text('SET UP ENCRYPTION'), findsOneWidget);
    expect(find.text('SYNC WITHOUT ENCRYPTION'), findsOneWidget);

    await tester.tap(find.text('SYNC CLOUD'));
    await settleIo(tester);
    expect(find.textContaining('NOT CONFIRMED'), findsOneWidget);
    expect(find.textContaining('ENCRYPTION · NOT ENCRYPTED'), findsNothing);

    await tester.tap(find.text('SYNC WITHOUT ENCRYPTION'));
    await pumpUntil(tester, () => e2ee.isPlaintext);
    await tester.pump();
    expect(find.text(QueueTab.unconfirmedBanner), findsNothing);
    expect(find.text(QueueTab.notEncryptedBanner), findsOneWidget);
    expect(find.text('SYNC WITHOUT ENCRYPTION'), findsNothing);
    expect(find.text('SET UP ENCRYPTION'), findsOneWidget);

    await tester.tap(find.text('SYNC CLOUD'));
    await settleIo(tester);
    expect(find.textContaining('ENCRYPTION · NOT ENCRYPTED'), findsOneWidget);
    expect(find.textContaining('NOT CONFIRMED'), findsNothing);
  });

  testWidgets('a second device is locked, refuses the run, and unlocks with the passphrase (#317)', (
    WidgetTester tester,
  ) async {
    AppDatabase.resetForTesting();
    final Database db = sqlite3.openInMemory();
    await AppDatabase.getInstance(overrideDb: db);
    addTearDown(() {
      AppDatabase.resetForTesting();
      db.close();
    });
    final FakeE2eeSettingsStore settings = FakeE2eeSettingsStore();
    final E2eeService first = await e2eeWith(settings);
    await first.followIdentity('u');
    await first.enroll('correct horse');

    final E2eeService e2ee = await e2eeWith(settings);
    final RecordingsController controller = await buildRecordingsController(appDir);
    await pumpQueue(tester, controller, e2ee: e2ee);
    await e2ee.followIdentity('u');
    await tester.pump();

    expect(find.text(QueueTab.lockedBanner), findsOneWidget);
    expect(find.text(QueueTab.notEncryptedBanner), findsNothing);

    // The run that opens the panel is refused, and the panel says why.
    await tester.tap(find.text('SYNC CLOUD'));
    await settleIo(tester);
    expect(find.textContaining('ENCRYPTION · LOCKED'), findsOneWidget);
    expect(find.textContaining('plaintext'), findsNothing);

    await tester.tap(find.text('UNLOCK'));
    await tester.pump();
    final Finder fields = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    expect(find.text('UNLOCK END-TO-END ENCRYPTION'), findsOneWidget);
    expect(find.text(E2eePassphraseDialog.lossWarning), findsNothing);
    expect(fields, findsOneWidget);

    await tester.enterText(fields, 'wrong horse!');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'UNLOCK'));
    await pumpUntil(tester, () => find.text('Invalid E2EE passphrase').evaluate().isNotEmpty);
    expect(e2ee.isUnlocked, isFalse);

    await tester.enterText(fields, 'correct horse');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'UNLOCK'));
    await pumpUntil(tester, () => e2ee.isUnlocked);
    await tester.pump(const Duration(milliseconds: 300)); // dialog pop transition
    expect(find.text('UNLOCK END-TO-END ENCRYPTION'), findsNothing);
    expect(find.text(QueueTab.lockedBanner), findsNothing);
    expect(find.text('ENCRYPTION · end-to-end, sealed on this device'), findsOneWidget);
  });

  testWidgets('a set-up that loses the race becomes an unlock with the winning passphrase (#317)', (
    WidgetTester tester,
  ) async {
    AppDatabase.resetForTesting();
    final Database db = sqlite3.openInMemory();
    await AppDatabase.getInstance(overrideDb: db);
    addTearDown(() {
      AppDatabase.resetForTesting();
      db.close();
    });
    final FakeE2eeSettingsStore settings = FakeE2eeSettingsStore();
    final E2eeService e2ee = await e2eeWith(settings);
    final RecordingsController controller = await buildRecordingsController(appDir);
    await pumpQueue(tester, controller, e2ee: e2ee);
    await e2ee.followIdentity('u');
    await tester.pump();

    await tester.tap(find.text('SET UP ENCRYPTION'));
    await tester.pump();
    final Finder fields = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(fields.first, 'my own horse');
    await tester.enterText(fields.last, 'my own horse');
    await tester.pump();

    // Another device publishes first, while this dialog is open.
    final E2eeService other = await e2eeWith(settings);
    await other.followIdentity('u');
    await other.enroll('their horse!');

    await tester.tap(find.widgetWithText(FilledButton, 'SET UP'));
    await pumpUntil(tester, () => find.text(E2eePassphraseDialog.alreadySetUp).evaluate().isNotEmpty);
    expect(e2ee.isUnlocked, isFalse);
    expect(find.text('UNLOCK END-TO-END ENCRYPTION'), findsOneWidget);
    expect(find.text(E2eePassphraseDialog.lossWarning), findsNothing);
    expect(fields, findsOneWidget);
    expect(settings.rows['u']!.keyCheckHash, isNotNull);

    await tester.enterText(fields, 'their horse!');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'UNLOCK'));
    await pumpUntil(tester, () => e2ee.isUnlocked);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(QueueTab.lockedBanner), findsNothing);
    expect(find.text(QueueTab.notEncryptedBanner), findsNothing);
  });

  testWidgets('an unanswered lookup reads as locked; UNLOCK then finds no row and offers set-up (#317)', (
    WidgetTester tester,
  ) async {
    AppDatabase.resetForTesting();
    final Database db = sqlite3.openInMemory();
    await AppDatabase.getInstance(overrideDb: db);
    addTearDown(() {
      AppDatabase.resetForTesting();
      db.close();
    });
    final FakeE2eeSettingsStore settings = FakeE2eeSettingsStore()
      ..readError = StateError('offline');
    final E2eeService e2ee = await e2eeWith(settings);
    final RecordingsController controller = await buildRecordingsController(appDir);
    await pumpQueue(tester, controller, e2ee: e2ee);
    await e2ee.followIdentity('u');
    await tester.pump();

    // Unknown is shown as locked: the one answer that permits plaintext
    // has to come from the server, and it did not.
    expect(e2ee.keyOnServer, isNull);
    expect(find.text(QueueTab.lockedBanner), findsOneWidget);
    expect(find.text(QueueTab.notEncryptedBanner), findsNothing);

    await tester.tap(find.text('UNLOCK'));
    await tester.pump();
    // The dialog matches the banner's word, not a set-up with the warning.
    expect(find.text('UNLOCK END-TO-END ENCRYPTION'), findsOneWidget);
    expect(find.text(E2eePassphraseDialog.lossWarning), findsNothing);
    final Finder fields = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    expect(fields, findsOneWidget);

    // The server is back and says there is no row: the form becomes a set-up.
    settings.readError = null;
    await tester.enterText(fields, 'correct horse');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'UNLOCK'));
    await pumpUntil(tester, () => find.text(E2eePassphraseDialog.notSetUpYet).evaluate().isNotEmpty);
    expect(find.text('SET UP END-TO-END ENCRYPTION'), findsOneWidget);
    expect(find.text(E2eePassphraseDialog.lossWarning), findsOneWidget);
    expect(fields, findsNWidgets(2));
    expect(e2ee.keyOnServer, isFalse);
    await tester.tap(find.text('CANCEL'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(QueueTab.unconfirmedBanner), findsOneWidget);
    expect(find.text(QueueTab.lockedBanner), findsNothing);
  });

  testWidgets('the default All filter lists every item', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        // Titled, because the row is located by name below and an untitled
        // capture no longer prints its uuid filename there.
        makeRecording(
          id: 'done',
          title: 'done',
          status: RecordingStatus.completed,
        ),
        makeRecording(
          id: 'waiting',
          title: 'waiting',
          status: RecordingStatus.saved,
        ),
      ],
    );
    await pumpQueue(tester, controller);

    expect(find.textContaining('done'), findsOneWidget);
    expect(find.textContaining('waiting'), findsOneWidget);
    expect(find.text('2 captures'), findsOneWidget);
  });

  testWidgets('an untitled capture names itself by type and time, not by id', (
    WidgetTester tester,
  ) async {
    // Without an enrichment profile nothing ever writes a title, so this is
    // what the whole queue looks like on an unconfigured install. It used to
    // be a column of uuids: not merely uninformative but mutually
    // indistinguishable, which is what stops a list being scannable at all.
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: '416cd0e0-9930-4b90-8dd9-74155343cd47',
          transcript: 'zobaczmy czy nadal działa ładowanie',
        ),
      ],
    );
    await pumpQueue(tester, controller);

    expect(find.textContaining('416cd0e0'), findsNothing);
    // Not asserting the clock itself: it is rendered in local time, so a fixed
    // string here would pass only in the timezone it was written in.
    expect(find.textContaining('Voice note · '), findsOneWidget);
    // The name does not repeat the excerpt: the transcript is rendered once,
    // in the body, which is why the fallback is not derived from it.
    expect(find.text('zobaczmy czy nadal działa ładowanie'), findsOneWidget);
  });

  testWidgets('arrow keys move a selection without letter actions', (
    WidgetTester tester,
  ) async {
    // The app ships system-wide global hotkeys, and until this existed the
    // window itself had one key binding in it. Reaching the third card meant
    // roughly fifteen presses of Tab.
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'first', title: 'first'),
        makeRecording(id: 'second', title: 'second'),
      ],
    );
    await pumpQueue(tester, controller);

    // Nothing is selected until the user asks: a selection they did not make
    // would put the first keystroke on an arbitrary capture.
    RecordingCard cardFor(String title) => tester.widget<RecordingCard>(
      find.ancestor(of: find.text(title), matching: find.byType(RecordingCard)),
    );
    expect(cardFor('first').focused, isFalse);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(cardFor('first').focused, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(cardFor('second').focused, isTrue);
    expect(cardFor('first').focused, isFalse);

    // Clamped, not wrapped: arrowing past the end should stop, not jump back
    // to the top of a list the user has just walked down.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(cardFor('second').focused, isTrue);

    for (final LogicalKeyboardKey key in <LogicalKeyboardKey>[
      LogicalKeyboardKey.keyJ,
      LogicalKeyboardKey.keyK,
      LogicalKeyboardKey.keyE,
      LogicalKeyboardKey.keyD,
      LogicalKeyboardKey.keyX,
      LogicalKeyboardKey.keyR,
      LogicalKeyboardKey.keyA,
      LogicalKeyboardKey.space,
      LogicalKeyboardKey.slash,
    ]) {
      await tester.sendKeyEvent(key);
      await tester.pump();
    }
    expect(cardFor('second').focused, isTrue);
    expect(find.byType(RecordingEditor), findsNothing);
    expect(
      controller.recordings
          .firstWhere((Recording item) => item.id == 'second')
          .isProcessedByUser,
      isFalse,
    );
  });

  testWidgets('the chip counts partition the queue, and All is their sum', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      // Only statuses `initialize()` leaves alone: it resumes anything
      // non-terminal, so a seeded `pendingTranscription` would be drained out
      // of the queue bucket before the first frame. `saved` joined that list
      // when the sweep widened to cover recovered captures — a `saved` row
      // survives it only by already holding its text, which is what `raw`
      // carries here.
      seed: <Recording>[
        makeRecording(id: 'done', status: RecordingStatus.completed),
        makeRecording(
          id: 'raw',
          status: RecordingStatus.saved,
          transcript: 'read out already',
        ),
        makeRecording(id: 'bad', status: RecordingStatus.failed),
      ],
    );
    await pumpQueue(tester, controller);

    // The bar names the active bucket; the other four keep their counts inside
    // the menu, which is what the single-line toolbar traded a chip row for.
    expect(find.text('ALL 3'), findsOneWidget);

    await openStatusMenu(tester);
    expect(find.text('ALL 3'), findsNWidgets(2));
    // pendingTranscription + transcribing — one bucket, as the pipeline sees it.
    expect(find.text('QUEUE 0'), findsOneWidget);
    expect(find.text('READY 1'), findsOneWidget);
    expect(find.text('FAILED 1'), findsOneWidget);
    // `raw` is "persisted but not queued yet", not "everything".
    expect(find.text('RAW 1'), findsOneWidget);
  });

  testWidgets('switching to Ready swaps which items are listed', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        // Titled, because the row is located by name below and an untitled
        // capture no longer prints its uuid filename there.
        makeRecording(
          id: 'done',
          title: 'done',
          status: RecordingStatus.completed,
        ),
        makeRecording(
          id: 'waiting',
          title: 'waiting',
          status: RecordingStatus.saved,
        ),
      ],
    );
    await pumpQueue(tester, controller);

    await selectStatus(tester, 'READY 1');

    expect(find.textContaining('done'), findsOneWidget);
    expect(find.textContaining('waiting'), findsNothing);
  });

  testWidgets('the chip counts ignore the search box', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'a', transcript: 'buy milk and bread'),
        makeRecording(id: 'b', transcript: 'call the dentist'),
      ],
    );
    await pumpQueue(tester, controller);

    await tester.enterText(find.byType(TextField).first, 'dentist');
    await tester.pumpAndSettle();

    expect(find.textContaining('call the dentist'), findsOneWidget);
    expect(find.textContaining('buy milk'), findsNothing);
    // The chip still describes the queue, not the query.
    expect(find.text('ALL 2'), findsOneWidget);
  });

  testWidgets('search matches tags', (WidgetTester tester) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'acme',
          title: 'acme capture',
          tags: <String>['project:acme'],
        ),
        makeRecording(
          id: 'other',
          title: 'other capture',
          tags: <String>['project:other'],
        ),
      ],
    );
    await pumpQueue(tester, controller);

    await tester.enterText(find.byType(TextField).first, 'project:acme');
    await tester.pumpAndSettle();

    // The filename is still searchable — it just no longer poses as the title.
    expect(find.textContaining('acme capture'), findsOneWidget);
    expect(find.textContaining('other capture'), findsNothing);
  });

  testWidgets('every tag is one kind: removable, whoever proposed it', (
    WidgetTester tester,
  ) async {
    // The provenance model is gone, so a tag enrichment suggested and a tag
    // typed by hand are the same object — same colour on the card, and both
    // removable in the editor. Under the old model the suggested one rendered
    // violet and had no remove control at all.
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'tagged', tags: <String>['manual', 'suggested']),
      ],
    );
    await pumpQueue(tester, controller);

    expect(
      tester.widget<Text>(find.text('#manual')).style?.color,
      Console.accent,
    );
    expect(
      tester.widget<Text>(find.text('#suggested')).style?.color,
      Console.accent,
    );

    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pump();
    tester
        .widget<InkResponse>(
          find.descendant(
            of: find.bySemanticsLabel('Remove tag suggested'),
            matching: find.byType(InkResponse),
          ),
        )
        .onTap!();
    await settleIo(tester);

    expect(controller.recordings.single.tags, <String>['manual']);
  });

  testWidgets('filters and assigns captures by project', (
    WidgetTester tester,
  ) async {
    final ProjectsController projects = ProjectsController(
      repository: ProjectsRepository(directoryProvider: () async => appDir),
    );
    addTearDown(projects.dispose);
    final List<Project> projectFixtures = (await tester.runAsync(() async {
      await projects.initialize();
      return <Project>[
        await projects.create(name: 'Acme', repoPath: '/work/acme'),
        await projects.create(name: 'Other', repoPath: '/work/other'),
      ];
    }))!;
    final Project acme = projectFixtures[0];
    final Project other = projectFixtures[1];
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'acme-recording',
          title: 'acme-recording',
          projectId: acme.id,
        ),
        makeRecording(
          id: 'other-recording',
          title: 'other-recording',
          projectId: other.id,
        ),
        makeRecording(id: 'unassigned', title: 'unassigned'),
      ],
    );
    await pumpQueue(tester, controller, projects: projects);

    await tester.tap(find.byType(DropdownButtonFormField<String?>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Acme').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('acme-recording'), findsOneWidget);
    expect(find.textContaining('other-recording'), findsNothing);

    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pump();
    final Finder otherProjectChip = find.text('Other').last;
    tester
        .widget<InkWell>(
          find.ancestor(of: otherProjectChip, matching: find.byType(InkWell)),
        )
        .onTap!();
    await settleIo(tester);
    expect(controller.recordings.first.projectId, other.id);
  });

  testWidgets('a wide window puts search, project and filters on one line', (
    WidgetTester tester,
  ) async {
    // The stacked layout is what the rest of this suite exercises, since the
    // default 800 px test window is below the strip's single-line threshold.
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final ProjectsController projects = ProjectsController(
      repository: ProjectsRepository(directoryProvider: () async => appDir),
    );
    addTearDown(projects.dispose);
    await tester.runAsync(() async {
      await projects.initialize();
      await projects.create(name: 'Acme', repoPath: '/work/acme');
    });
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[makeRecording(id: 'only')],
    );
    await pumpQueue(tester, controller, projects: projects);

    // An overflowing Row reports as a rendering exception rather than a failed
    // assertion, so it has to be claimed explicitly.
    expect(tester.takeException(), isNull);

    final double searchY = tester.getCenter(find.byType(TextField)).dy;
    final double projectY = tester
        .getCenter(find.byType(DropdownButtonFormField<String?>))
        .dy;
    final double chipsY = tester.getCenter(find.text('ALL 1')).dy;
    expect((projectY - searchY).abs(), lessThan(4));
    expect((chipsY - searchY).abs(), lessThan(4));

    // The compact selector drops the floating label for a hint; the value it
    // shows must still be the one the stacked layout shows.
    expect(find.text('All projects'), findsOneWidget);
    expect(find.text('Project'), findsNothing);
  });

  testWidgets('deleting the selected project resets the Queue filter', (
    WidgetTester tester,
  ) async {
    final ProjectsController projects = ProjectsController(
      repository: ProjectsRepository(directoryProvider: () async => appDir),
    );
    addTearDown(projects.dispose);
    final Project project = (await tester.runAsync(() async {
      await projects.initialize();
      return projects.create(name: 'Temporary', repoPath: '/work/temporary');
    }))!;
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'assigned', title: 'assigned', projectId: project.id),
        makeRecording(id: 'unassigned', title: 'unassigned'),
      ],
    );
    await pumpQueue(tester, controller, projects: projects);

    await tester.tap(find.byType(DropdownButtonFormField<String?>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Temporary').last);
    await tester.pumpAndSettle();
    expect(find.text('unassigned'), findsNothing);

    await tester.runAsync(() => projects.delete(project.id));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('assigned'), findsOneWidget);
    expect(find.text('unassigned'), findsOneWidget);
  });

  testWidgets('a failed item offers retry and shows its error', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'bad',
          status: RecordingStatus.failed,
          error: 'endpoint is not responding',
        ),
      ],
    );
    await pumpQueue(tester, controller);

    expect(find.text('RETRY'), findsOneWidget);
    expect(find.text('FAILED'), findsOneWidget);
    expect(find.textContaining('endpoint is not responding'), findsOneWidget);
  });

  testWidgets('a capture with a source and no text offers retry', (
    WidgetTester tester,
  ) async {
    // What an orphan recovery or a salvaged timeout leaves on screen: a row
    // holding real audio, no transcript, and — while RETRY was gated on
    // `failed` alone — no control anywhere that would process it. The capture
    // survived and was unreachable, which reads to a user exactly like losing
    // it.
    //
    // Pumped straight at the card rather than through `buildRecordingsController`,
    // because that harness runs `initialize()`, whose sweep now claims exactly
    // this row: by the first frame it would be `failed`, and the test would be
    // asserting the old gate all over again.
    await tester.pumpWidget(
      hostTab(
        () => RecordingCard(
          recording: makeRecording(
            id: 'recovered',
            status: RecordingStatus.saved,
          ),
          isPlaying: false,
          onTogglePlay: () {},
          onOpen: () {},
          onRetry: () {},
          onEnrich: () {},
          onEdit: () {},
          onToggleProcessed: () {},
          onRoute: () {},
          onHandoff: () {},
        ),
      ),
    );

    expect(find.text('RETRY'), findsOneWidget);
    // A capture that has not been processed has not failed at anything.
    expect(find.text('FAILED'), findsNothing);
    expect(find.text('RAW'), findsOneWidget);
  });

  testWidgets('a completed item offers LLM enrichment, not processing retry', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'ok', transcript: 'persisted note text'),
      ],
    );
    await pumpQueue(tester, controller);

    expect(find.text('RETRY'), findsNothing);
    expect(find.text('ENRICH'), findsOneWidget);
    // The resting state draws no badge at all: a pill is a claim that something
    // is different, and READY was on almost every row.
    expect(find.text('READY'), findsNothing);
  });

  testWidgets('every card states the durability guarantee', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'sized', sizeBytes: 2 * 1024 * 1024),
        // A legacy row that never recorded a size omits the segment rather
        // than printing `0 B`.
        makeRecording(id: 'legacy'),
      ],
    );
    await pumpQueue(tester, controller);

    // No usage repository is passed here, so `_costTotals` stays empty and
    // every card reads `cost —` rather than a fabricated `$0.0000`.
    expect(
      find.text('file verified · 2.0 MB · cost — · persisted'),
      findsOneWidget,
    );
    expect(find.text('file verified · cost — · persisted'), findsOneWidget);
  });

  testWidgets(
    'a card shows the real total for a priced capture and cost — for one '
    'with none',
    (WidgetTester tester) async {
      final Database db = sqlite3.openInMemory();
      addTearDown(db.close);
      UsageRepository.createTable(db);
      final UsageRepository usageRepository = UsageRepository(db);
      // Two events on the same capture — a chunked transcription plus an
      // enrichment pass — so the card has to show their *sum*, not just
      // whichever one it saw first.
      usageRepository.insert(
        UsageEvent(
          id: 'e1',
          captureId: 'priced',
          stage: UsageStage.transcription,
          provider: 'api.openai.com',
          model: 'gpt-transcribe',
          at: DateTime.utc(2026, 8, 9),
          audioSeconds: 90,
          costUsd: 0.0045,
        ),
      );
      usageRepository.insert(
        UsageEvent(
          id: 'e2',
          captureId: 'priced',
          stage: UsageStage.enrichment,
          provider: 'api.openai.com',
          model: 'gpt-5.6-luna',
          at: DateTime.utc(2026, 8, 9),
          inputTokens: 500,
          outputTokens: 50,
          costUsd: 0.00021,
        ),
      );

      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(id: 'priced'),
          // Never handed to a processor that reports usage — a text note, or
          // simply a capture predating this feature.
          makeRecording(id: 'unpriced'),
        ],
      );
      await pumpQueue(tester, controller, usageRepository: usageRepository);

      expect(find.textContaining('\$0.0047'), findsOneWidget);
      expect(find.textContaining('cost —'), findsOneWidget);
      expect(find.textContaining('\$0.0000'), findsNothing);
    },
  );

  testWidgets('text and image items get neither play nor open', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'note', type: CaptureType.text, durationMs: 0),
        makeRecording(id: 'scan', type: CaptureType.image, durationMs: 0),
      ],
    );
    await pumpQueue(tester, controller);

    // Neither has a media track: no in-app playback, and nothing the system
    // player would be handed either.
    expect(find.bySemanticsLabel('Play recording'), findsNothing);
    expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);
    expect(find.bySemanticsLabel(openLabel), findsNothing);
  });

  testWidgets('an audio item does get a play button', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[makeRecording(id: 'clip')],
    );
    await pumpQueue(tester, controller);

    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    // Audio plays *in* the app, so it is the stateful control, not the
    // external-launch one.
    expect(find.bySemanticsLabel('Play recording'), findsOneWidget);
    expect(find.bySemanticsLabel(openLabel), findsNothing);
  });

  testWidgets('a video item offers the external open control', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[makeRecording(id: 'clip', type: CaptureType.video)],
    );
    await pumpQueue(tester, controller);

    // Same glyph as audio, different affordance: there is nothing to stop
    // afterwards, so it never becomes the in-app stop button.
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    expect(find.bySemanticsLabel('Play recording'), findsNothing);
    // Two targets, one action: the leading tile is tappable for a video even
    // before a poster has been extracted for it.
    expect(find.bySemanticsLabel(openLabel), findsNWidgets(2));
  });

  testWidgets('tapping open hands the video source to the platform', (
    WidgetTester tester,
  ) async {
    final File source = File(p.join(appDir.path, 'clip.mp4'))
      ..writeAsBytesSync(<int>[0, 1, 2]);
    final FakeMediaOpener opener = FakeMediaOpener();
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      mediaOpener: opener,
      seed: <Recording>[
        makeRecording(
          id: 'clip',
          type: CaptureType.video,
          filePath: source.path,
        ),
      ],
    );
    await pumpQueue(tester, controller);

    // `.last` is the row's play control; `.first` is the leading tile, covered
    // by the poster test below.
    await tester.tap(find.bySemanticsLabel(openLabel).last);
    await settleIo(tester);

    expect(opener.opened, <String>[source.path]);
    // Nothing failed on the way out, so no banner.
    expect(controller.error, isNull);
  });

  testWidgets('a poster replaces the type icon, and is itself a play target', (
    WidgetTester tester,
  ) async {
    final File source = File(p.join(appDir.path, 'clip.mp4'))
      ..writeAsBytesSync(<int>[0, 1, 2]);
    final File poster = File(p.join(appDir.path, 'clip.thumb.jpg'))
      ..writeAsBytesSync(_pixel);
    final FakeMediaOpener opener = FakeMediaOpener();
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      mediaOpener: opener,
      seed: <Recording>[
        makeRecording(
          id: 'clip',
          type: CaptureType.video,
          filePath: source.path,
          thumbPath: poster.path,
        ),
      ],
    );
    await pumpQueue(tester, controller);
    await settleIo(tester);

    expect(find.byType(ConsolePosterTile), findsOneWidget);
    // The fallback is only built when the decode fails, so a live poster means
    // no movie glyph anywhere on the card.
    expect(find.byIcon(Icons.movie_outlined), findsNothing);

    // Poster and button are the same action, so both carry the same label.
    expect(find.bySemanticsLabel(openLabel), findsNWidgets(2));
    await tester.tap(find.bySemanticsLabel(openLabel).first);
    await settleIo(tester);

    expect(opener.opened, <String>[source.path]);
  });

  testWidgets('a missing poster file degrades to the type icon', (
    WidgetTester tester,
  ) async {
    // The path is a *claim*: the poster is derived, so it can be cleaned up,
    // truncated or never written while the row still names it.
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'clip',
          type: CaptureType.video,
          thumbPath: p.join(appDir.path, 'gone.thumb.jpg'),
        ),
      ],
    );
    await pumpQueue(tester, controller);
    await settleIo(tester);

    expect(find.byIcon(Icons.movie_outlined), findsOneWidget);
    // A dead poster costs a thumbnail, never the card or the action on it.
    expect(find.bySemanticsLabel(openLabel), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('the reviewed toggle closes the row out of the default view', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[makeRecording(id: 'x')],
    );
    await pumpQueue(tester, controller);

    await tester.tap(find.byIcon(Icons.radio_button_unchecked_rounded));
    await tester.pump();
    await settleIo(tester);
    expect(controller.recordings.single.isProcessedByUser, isTrue);
    expect(find.text('MOVED TO DONE'), findsOneWidget);

    // The acknowledgement deliberately outlives the card, then leaves without
    // requiring a dismissal.
    await tester.pump(const Duration(milliseconds: 1200));
    await tester.pumpAndSettle();

    // The point of the review axis: closing an item *removes* it from the
    // default view. Before, the queue held every capture ever taken and the
    // toggle only restyled a row, so the list could never shrink.
    expect(find.byIcon(Icons.check_circle_rounded), findsNothing);
    expect(find.text("Desk clear — it's all with someone."), findsOneWidget);

    // And it is not lost — it moved to the other side of the same axis.
    await tester.tap(find.text('OFF DESK 1'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
  });

  testWidgets('Done shows a busy state and ignores a second tap while saving', (
    WidgetTester tester,
  ) async {
    final Completer<void> saveGate = Completer<void>();
    final FakeRecordingsRepository repository = FakeRecordingsRepository(
      appDir,
      seed: <Recording>[makeRecording(id: 'x')],
      saveGate: saveGate.future,
    );
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      repository: repository,
    );
    await pumpQueue(tester, controller);

    final Finder doneControl = find.bySemanticsLabel('Mark as done');
    final Offset doneButton = tester.getCenter(doneControl);
    await tester.tap(doneControl);
    await tester.pump(const Duration(milliseconds: 100));
    expect(repository.saveCalls, 1);
    expect(find.byKey(const ValueKey<String>('marking-done')), findsOneWidget);
    expect(find.text('MOVING TO DONE…'), findsOneWidget);

    await tester.tapAt(doneButton);
    await tester.pump();
    expect(repository.saveCalls, 1);

    saveGate.complete();
    await tester.pump();
    await settleIo(tester);
    expect(find.text('MOVED TO DONE'), findsOneWidget);
  });

  testWidgets('a failed Done write rolls back and offers a retry', (
    WidgetTester tester,
  ) async {
    final FakeRecordingsRepository repository = FakeRecordingsRepository(
      appDir,
      seed: <Recording>[makeRecording(id: 'x')],
      saveError: FileSystemException('disk full'),
    );
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      repository: repository,
    );
    await pumpQueue(tester, controller);

    await tester.tap(find.byIcon(Icons.radio_button_unchecked_rounded));
    await tester.pump();
    await settleIo(tester);

    expect(controller.recordings.single.isProcessedByUser, isFalse);
    expect(find.text('COULD NOT MOVE · TRY AGAIN'), findsOneWidget);
    expect(find.byIcon(Icons.radio_button_unchecked_rounded), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the reviewed strip counts reviewed against the whole queue', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: '1', isProcessedByUser: true),
        makeRecording(id: '2', status: RecordingStatus.failed),
        makeRecording(id: '3'),
      ],
    );
    await pumpQueue(tester, controller);

    // The three review segments split the queue, and the hairline under the bar
    // reads against the whole of it rather than against whatever the segments
    // currently show. There is no `1 / 3` caption: it would be the numerator and
    // the denominator beside it restated as a fraction.
    expect(find.text('DESK 2'), findsOneWidget);
    expect(find.text('OFF DESK 1'), findsOneWidget);
    expect(find.text('ANY 3'), findsOneWidget);
    expect(find.text('1 / 3'), findsNothing);

    await tester.pumpAndSettle();
    expect(
      tester
          .widget<LinearProgressIndicator>(
            find.descendant(
              of: find.byType(QueueToolbar),
              matching: find.byType(LinearProgressIndicator),
            ),
          )
          .value,
      closeTo(1 / 3, 0.001),
    );
    // The sentence the caption used to print is still reachable — on the line
    // itself, by pointer and by screen reader.
    expect(find.byTooltip('Handed off 1 of 3'), findsOneWidget);
  });

  testWidgets('a scheduled capture waits off the desk until its date (#383)', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'open', title: 'Open one'),
        makeRecording(
          id: 'later',
          title: 'Later one',
        ).copyWith(resurfaceAt: DateTime.now().add(const Duration(days: 3))),
        makeRecording(id: 'back', title: 'Back one').copyWith(
          resurfaceAt: DateTime.now().subtract(const Duration(hours: 1)),
        ),
        makeRecording(id: 'done', isProcessedByUser: true),
      ],
    );
    await pumpQueue(tester, controller);

    // A future date is off the desk; a passed one is back on it.
    expect(find.text('DESK 2'), findsOneWidget);
    expect(find.text('OFF DESK 2'), findsOneWidget);
    expect(find.text('ANY 4'), findsOneWidget);
    expect(find.text('Later one'), findsNothing);
    expect(find.text('Back one'), findsOneWidget);

    await tester.tap(find.text('OFF DESK 2'));
    await tester.pumpAndSettle();
    expect(find.text('Later one'), findsOneWidget);
    expect(find.textContaining('Returns '), findsWidgets);
  });

  testWidgets('Schedule in the detail panel takes the capture off the desk', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1800, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 's1',
          title: 'Read again',
          transcript: 'repetitio mater studiorum est',
          type: CaptureType.text,
        ),
      ],
    );
    await pumpQueue(tester, controller);

    await tester.tap(find.bySemanticsLabel('Schedule capture'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Every week'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tomorrow'));
    await tester.pumpAndSettle();

    final Recording item = controller.recordings.single;
    expect(item.resurfaceAt, isNotNull);
    expect(item.resurfaceAt!.isAfter(DateTime.now()), isTrue);
    expect(item.repeatEveryDays, 7);
    expect(find.text('DESK 0'), findsOneWidget);
    expect(find.text('OFF DESK 1'), findsOneWidget);
  });

  testWidgets('empty panel names combined status and review filters', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[makeRecording(id: 'ready')],
    );
    await pumpQueue(tester, controller);

    await tester.tap(find.text('OFF DESK 0'));
    await tester.pumpAndSettle();
    await selectStatus(tester, 'FAILED 0');

    expect(
      find.text('Nothing matches the selected status and review filters.'),
      findsOneWidget,
    );
  });

  testWidgets('a card shows its category and summary', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'enriched',
          status: RecordingStatus.completed,
          transcript: 'zadzwonić do klienta w piątek',
          category: CaptureCategory.task,
          summary: 'Call the client on Friday.',
          tags: <String>['client', 'call'],
        ),
      ],
    );
    await pumpQueue(tester, controller);

    expect(find.text('TASK'), findsOneWidget);
    expect(find.text('Call the client on Friday.'), findsOneWidget);
    expect(find.text('#client'), findsOneWidget);
    expect(find.text('#call'), findsOneWidget);
    // …and the resting pipeline state adds no pill beside it, so the category
    // is the only badge on a finished row.
    expect(find.text('READY'), findsNothing);
  });

  testWidgets('an un-enriched card shows no category and no summary', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'plain',
          status: RecordingStatus.completed,
          transcript: 'jakiś tekst',
        ),
      ],
    );
    await pumpQueue(tester, controller);

    // An install with no enrichment profile renders the card it always did.
    for (final CaptureCategory value in CaptureCategory.values) {
      expect(find.text(value.label), findsNothing);
    }
  });

  /// Renders one card on its own. The enrichment stage has no persisted status
  /// — it is a flag the controller only holds while an HTTP call is open — so
  /// driving the card directly is what makes that window observable without
  /// standing up a gated fake service behind the whole queue.
  Future<void> pumpCard(
    WidgetTester tester, {
    required bool isEnriching,
  }) async {
    await tester.pumpWidget(
      hostTab(
        () => RecordingCard(
          recording: makeRecording(
            id: 'fresh',
            status: RecordingStatus.completed,
            transcript: 'zadzwonić do klienta w piątek',
          ),
          isPlaying: false,
          isEnriching: isEnriching,
          onTogglePlay: () {},
          onOpen: () {},
          onRetry: () {},
          onEnrich: () {},
          onEdit: () {},
          onToggleProcessed: () {},
          onRoute: () {},
          onHandoff: () {},
        ),
      ),
    );
    // Never `pumpAndSettle` here: both `ScanLine` and the pill's `PulseDot`
    // repeat forever, so "no frames scheduled" is a state this card never
    // reaches.
    await tester.pump();
  }

  testWidgets('a card being enriched says so and runs the scan line', (
    WidgetTester tester,
  ) async {
    await pumpCard(tester, isEnriching: true);

    expect(find.text('ANALYZING'), findsOneWidget);
    expect(find.byType(ScanLine), findsOneWidget);
    expect(find.text(RecordingCard.analyzingLabel), findsOneWidget);
    // The resting label is gone while the model is working, so the two states
    // are never on screen at once.
    expect(find.text('READY'), findsNothing);
    // The item is already durable, and the card still says so.
    expect(find.textContaining('file verified'), findsOneWidget);
    expect(find.text('RETRY'), findsNothing);
    expect(find.text('ENRICH'), findsOneWidget);

    // A few frames of the animation, to prove it drives without throwing.
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a card that is not being enriched shows the resting state', (
    WidgetTester tester,
  ) async {
    await pumpCard(tester, isEnriching: false);

    // Resting means silent: no ANALYZING, and no READY either.
    expect(find.text('READY'), findsNothing);
    expect(find.byType(ScanLine), findsNothing);
    expect(find.text(RecordingCard.analyzingLabel), findsNothing);
    expect(find.text('ENRICH'), findsOneWidget);
  });

  testWidgets('the inline editor corrects a wrong category', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'wrong',
          status: RecordingStatus.completed,
          transcript: 'pomysł na nową funkcję',
          category: CaptureCategory.task,
          tags: <String>['idea'],
        ),
      ],
    );
    await pumpQueue(tester, controller);

    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pump();
    expect(find.text('CATEGORY'), findsOneWidget);
    await tester.tap(find.text('IDEA').last);
    await settleIo(tester);

    expect(controller.recordings.single.category, CaptureCategory.idea);
  });

  testWidgets('the inline editor creates and clears tags', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'taggable', tags: <String>['old']),
      ],
    );
    await pumpQueue(tester, controller);

    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pump();
    final Finder oldTag = find.bySemanticsLabel('Remove tag old');
    tester
        .widget<InkResponse>(
          find.descendant(of: oldTag, matching: find.byType(InkResponse)),
        )
        .onTap!();
    await settleIo(tester);
    await tester.enterText(
      find.widgetWithText(TextField, '+ add tag'),
      ' Project:Acme, client, CLIENT,  ',
    );
    await settleIo(tester);

    expect(controller.recordings.single.tags, <String>[
      'project:acme',
      'client',
    ]);
    expect(find.text('#project:acme'), findsOneWidget);
    expect(find.text('#client'), findsOneWidget);

    final Finder projectTag = find.bySemanticsLabel('Remove tag project:acme');
    tester
        .widget<InkResponse>(
          find.descendant(of: projectTag, matching: find.byType(InkResponse)),
        )
        .onTap!();
    await settleIo(tester);
    final Finder clientTag = find.bySemanticsLabel('Remove tag client');
    tester
        .widget<InkResponse>(
          find.descendant(of: clientTag, matching: find.byType(InkResponse)),
        )
        .onTap!();
    await settleIo(tester);

    expect(controller.recordings.single.tags, isEmpty);
  });

  /// The editor holds a dirty field in its own state and does not write on
  /// disposal, so anything that drops its row from the list destroys the edit.
  /// These two cover the ways that can happen without the user asking for it.
  testWidgets('a search that excludes the edited row does not close it', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'keepme',
          status: RecordingStatus.completed,
          transcript: 'zachowaj mnie',
        ),
      ],
    );
    await pumpQueue(tester, controller);

    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pump();
    final Finder title = find
        .descendant(
          of: find.byType(RecordingEditor),
          matching: find.byType(TextField),
        )
        .first;
    // Typed, not committed: the value exists only inside the editor.
    await tester.enterText(title, 'Nazwa w trakcie pisania');
    await tester.pump();

    await tester.enterText(
      find.widgetWithText(TextField, 'Search captures'),
      'nic-takiego-nie-ma',
    );
    await tester.pump();

    expect(
      find.byType(RecordingEditor),
      findsOneWidget,
      reason: 'the row being edited is exempt from the search',
    );
    expect(find.text('Nazwa w trakcie pisania'), findsOneWidget);

    // And the edit is still committable — the exemption is worthless if the
    // widget survives without its pending value. Scoped to the editor: the
    // review toggle on a card carries a `DONE` label of its own.
    //
    // The footer sits below the fold on a 600 px viewport and the row grows
    // into the editor over 220 ms, so it has to be waited out and scrolled to
    // before the tap has anything to land on. Without this the tap misses
    // silently and the assertion below passes on a title that was never
    // committed through this button.
    final Finder done = find.descendant(
      of: find.byType(RecordingEditor),
      matching: find.text('DONE'),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.ensureVisible(done);
    await tester.pump();
    await tester.tap(done);
    await settleIo(tester);

    expect(controller.recordings.single.title, 'Nazwa w trakcie pisania');
    // The button did what it says: edit mode is gone, not merely un-tapped.
    expect(find.byType(RecordingEditor), findsNothing);
  });

  testWidgets('a status chip that excludes the edited row does not close it', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'ready',
          status: RecordingStatus.completed,
          transcript: 'gotowe',
        ),
        makeRecording(
          id: 'broken',
          status: RecordingStatus.failed,
          transcript: 'padło',
          error: 'boom',
        ),
      ],
    );
    await pumpQueue(tester, controller);

    // The completed row is the first card, so its edit control is the first
    // one in the list.
    await tester.tap(find.byIcon(Icons.edit_outlined).first);
    await tester.pump();
    expect(find.byType(RecordingEditor), findsOneWidget);

    await selectStatus(tester, 'FAILED 1');

    expect(
      find.byType(RecordingEditor),
      findsOneWidget,
      reason: 'a bucket the item no longer belongs to must not end the mode',
    );
  });

  testWidgets('the inline editor clears a category back to unclassified', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'clearable',
          status: RecordingStatus.completed,
          transcript: 'cokolwiek',
          category: CaptureCategory.note,
        ),
      ],
    );
    await pumpQueue(tester, controller);

    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pump();
    // The category row's own `—`: the PRIORITY row below carries one too.
    final Finder categoryRow = find
        .ancestor(of: find.text('AGENT TASK'), matching: find.byType(Wrap))
        .first;
    await tester.tap(
      find.descendant(of: categoryRow, matching: find.text('—')),
    );
    await settleIo(tester);

    expect(controller.recordings.single.category, isNull);
  });

  testWidgets('the inline editor sets and clears a priority by hand', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'rankable',
          status: RecordingStatus.completed,
          transcript: 'cokolwiek',
        ),
      ],
    );
    await pumpQueue(tester, controller);

    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pump();
    expect(find.text('PRIORITY'), findsOneWidget);

    // The editor fades in over 220 ms behind an IgnorePointer, and the row
    // sits below the fold: wait it out and scroll, or the tap misses silently.
    await tester.pump(const Duration(milliseconds: 300));
    await tester.ensureVisible(find.text('P0'));
    await tester.pump();
    await tester.tap(find.text('P0'));
    await settleIo(tester);
    expect(controller.recordings.single.priority, CapturePriority.p0);

    final Finder priorityRow = find
        .ancestor(of: find.text('P3'), matching: find.byType(Wrap))
        .first;
    await tester.tap(
      find.descendant(of: priorityRow, matching: find.text('—')),
    );
    await settleIo(tester);
    expect(controller.recordings.single.priority, isNull);
  });

  group('priority filter and sort', () {
    List<Recording> rankedSeed() => <Recording>[
      // Controller order, newest first: low, unranked, urgent.
      makeRecording(
        id: 'low',
        title: 'Low item',
      ).copyWith(priority: CapturePriority.p3),
      makeRecording(id: 'none', title: 'Unranked item'),
      makeRecording(
        id: 'urgent',
        title: 'Urgent item',
      ).copyWith(priority: CapturePriority.p0),
    ];

    Future<void> openPriorityMenu(WidgetTester tester) async {
      await tester.tap(find.byType(QueuePriorityMenu));
      await tester.pumpAndSettle();
    }

    double top(WidgetTester tester, String title) =>
        tester.getTopLeft(find.text(title)).dy;

    testWidgets('a rank narrows the list, and unranked is its own bucket', (
      WidgetTester tester,
    ) async {
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: rankedSeed(),
      );
      await pumpQueue(tester, controller);

      await openPriorityMenu(tester);
      // Counts describe the queue: one item per bucket here.
      expect(find.text('P0 1'), findsOneWidget);
      expect(find.text('P3 1'), findsOneWidget);
      expect(find.text('UNRANKED 1'), findsOneWidget);
      await tester.tap(find.text('P0 1'));
      await tester.pumpAndSettle();

      expect(find.text('Urgent item'), findsOneWidget);
      expect(find.text('Low item'), findsNothing);
      expect(find.text('Unranked item'), findsNothing);

      await openPriorityMenu(tester);
      await tester.tap(find.text('UNRANKED 1'));
      await tester.pumpAndSettle();

      expect(find.text('Unranked item'), findsOneWidget);
      expect(find.text('Low item'), findsNothing);
    });

    testWidgets('the list opens in priority order, and the toggle turns it off', (
      WidgetTester tester,
    ) async {
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: rankedSeed(),
      );
      await pumpQueue(tester, controller);

      // Default: focus order (#384).
      expect(top(tester, 'Urgent item'), lessThan(top(tester, 'Low item')));
      expect(top(tester, 'Low item'), lessThan(top(tester, 'Unranked item')));

      await openPriorityMenu(tester);
      await tester.tap(find.text(QueuePriorityMenu.sortLabel));
      await tester.pumpAndSettle();

      // Off: the controller's order.
      expect(top(tester, 'Low item'), lessThan(top(tester, 'Urgent item')));
    });

    testWidgets('the single-line bar carries the icon-only form', (
      WidgetTester tester,
    ) async {
      // Wide enough for the single line, below the master–detail breakpoint.
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: rankedSeed(),
      );
      await pumpQueue(tester, controller);

      expect(tester.takeException(), isNull);
      // The sort is on by default, and the glyph says so.
      expect(
        find.descendant(
          of: find.byType(QueuePriorityMenu),
          matching: find.byIcon(Icons.sort_rounded),
        ),
        findsOneWidget,
      );

      await openPriorityMenu(tester);
      await tester.tap(find.text('P0 1'));
      await tester.pumpAndSettle();
      expect(find.text('Urgent item'), findsOneWidget);
      expect(find.text('Low item'), findsNothing);
    });

    testWidgets('the menu sits on the master-detail toolbar too', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: rankedSeed(),
      );
      await pumpQueue(tester, controller);

      expect(find.byType(QueuePriorityMenu), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('deletion is only reachable from the editor', (
    WidgetTester tester,
  ) async {
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[makeRecording(id: 'keep', transcript: 'text')],
    );
    await pumpQueue(tester, controller);

    // The card's action strip is play/edit/done — all cheap, all reversible.
    expect(find.byIcon(Icons.delete_outline_rounded), findsNothing);

    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pump();

    // The editor's footer sits below the fold on a 600 px viewport, so it has
    // to be scrolled into view before the semantics tree describes it — which
    // is also the only state in which a user could reach it.
    // The row grows into the editor over 220 ms; scrolling to the footer before
    // that lands would aim at a box that is still card-sized.
    await tester.pump(const Duration(milliseconds: 300));
    await tester.ensureVisible(find.byIcon(Icons.delete_outline_rounded));
    await tester.pump();
    expect(find.bySemanticsLabel(RecordingEditor.deleteLabel), findsOneWidget);
  });

  testWidgets('DELETE asks first, and cancelling keeps the capture', (
    WidgetTester tester,
  ) async {
    final File source = File(p.join(appDir.path, 'doomed.m4a'))
      ..writeAsBytesSync(<int>[1, 2, 3]);
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'doomed',
          title: 'A bad take',
          transcript: 'text',
          filePath: source.path,
        ),
      ],
    );
    await pumpQueue(tester, controller);

    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pump();
    // The row grows into the editor over 220 ms; scrolling to the footer before
    // that lands would aim at a box that is still card-sized.
    await tester.pump(const Duration(milliseconds: 300));
    await tester.ensureVisible(find.byIcon(Icons.delete_outline_rounded));
    await tester.pump();
    await tester.tap(find.bySemanticsLabel(RecordingEditor.deleteLabel));
    // Long enough for the dialog's entrance to finish. With a single pump its
    // buttons are still being laid out, and a tap aimed at CANCEL lands off
    // screen — which this test cannot see, because "cancelled" and "missed"
    // leave the identical state behind.
    await tester.pump(const Duration(milliseconds: 300));

    // The dialog names the item, because the queue rows all look alike.
    expect(find.text('Delete this capture?'), findsOneWidget);
    // Scoped to the dialog — the editor's title field holds the same words.
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('A bad take'),
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('CANCEL'));
    await settleIo(tester);

    // Asserted first: it is the only thing that distinguishes a real cancel
    // from a tap that never landed on the button.
    expect(find.text('Delete this capture?'), findsNothing);
    expect(controller.recordings, hasLength(1));
    expect(source.existsSync(), isTrue);
    // Still in edit mode: backing out of the dialog decided nothing.
    expect(find.byIcon(Icons.delete_outline_rounded), findsOneWidget);
  });

  testWidgets('confirming DELETE removes the row, the file and the mode', (
    WidgetTester tester,
  ) async {
    final File source = File(p.join(appDir.path, 'doomed.m4a'))
      ..writeAsBytesSync(<int>[1, 2, 3]);
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(id: 'doomed', transcript: 'text', filePath: source.path),
        makeRecording(id: 'kept', transcript: 'other'),
      ],
    );
    await pumpQueue(tester, controller);

    await tester.tap(find.byIcon(Icons.edit_outlined).first);
    await tester.pump();
    // The row grows into the editor over 220 ms; scrolling to the footer before
    // that lands would aim at a box that is still card-sized.
    await tester.pump(const Duration(milliseconds: 300));
    await tester.ensureVisible(find.byIcon(Icons.delete_outline_rounded));
    await tester.pump();
    await tester.tap(find.bySemanticsLabel(RecordingEditor.deleteLabel));
    await tester.pump(const Duration(milliseconds: 300));
    // Scoped to the dialog: the editor's own button carries the same word, and
    // tapping that one again would only reopen what is already open.
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('DELETE'),
      ),
    );
    await settleIo(tester);

    expect(controller.recordings.map((Recording item) => item.id), <String>[
      'kept',
    ]);
    expect(source.existsSync(), isFalse);
    // Edit mode left with the row it belonged to, rather than lingering on an
    // id nothing in the queue answers to any more.
    expect(find.byIcon(Icons.delete_outline_rounded), findsNothing);
  });

  testWidgets('filtering by capture type isolates audio, images, notes, and video', (
    WidgetTester tester,
  ) async {
    // Taller than the default surface: the larger done icon makes each row
    // taller, and the fourth no longer fits at 600 px.
    tester.view.physicalSize = const Size(800, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'audio-1',
          title: 'Voice capture',
          type: CaptureType.audioRecording,
          status: RecordingStatus.completed,
        ),
        makeRecording(
          id: 'img-1',
          title: 'Screenshot OCR',
          type: CaptureType.image,
          status: RecordingStatus.completed,
        ),
        makeRecording(
          id: 'note-1',
          title: 'Quick thought',
          type: CaptureType.text,
          status: RecordingStatus.completed,
        ),
        makeRecording(
          id: 'vid-1',
          title: 'Screen clip',
          type: CaptureType.video,
          status: RecordingStatus.completed,
        ),
      ],
    );
    await pumpQueue(tester, controller);

    // Initial state: ALL TYPES shows everything
    expect(find.text('Voice capture'), findsOneWidget);
    expect(find.text('Screenshot OCR'), findsOneWidget);
    expect(find.text('Quick thought'), findsOneWidget);
    expect(find.text('Screen clip'), findsOneWidget);

    // Filter to IMAGES
    await selectType(tester, 'IMAGES 1');
    expect(find.text('Screenshot OCR'), findsOneWidget);
    expect(find.text('Voice capture'), findsNothing);
    expect(find.text('Quick thought'), findsNothing);
    expect(find.text('Screen clip'), findsNothing);

    // Filter to NOTES
    await selectType(tester, 'NOTES 1');
    expect(find.text('Quick thought'), findsOneWidget);
    expect(find.text('Screenshot OCR'), findsNothing);
    expect(find.text('Voice capture'), findsNothing);
    expect(find.text('Screen clip'), findsNothing);

    // Filter to AUDIO
    await selectType(tester, 'AUDIO 1');
    expect(find.text('Voice capture'), findsOneWidget);
    expect(find.text('Quick thought'), findsNothing);
    expect(find.text('Screenshot OCR'), findsNothing);

    // Filter back to TYPE (all)
    await selectType(tester, 'TYPE 4');
    expect(find.text('Voice capture'), findsOneWidget);
    expect(find.text('Screenshot OCR'), findsOneWidget);
    expect(find.text('Quick thought'), findsOneWidget);
    expect(find.text('Screen clip'), findsOneWidget);
  });

  testWidgets('compact mobile header renders QueueTypeChips and filters by type', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'audio-1',
          title: 'Meeting audio',
          type: CaptureType.audioRecording,
          status: RecordingStatus.completed,
        ),
        makeRecording(
          id: 'img-1',
          title: 'Diagram photo',
          type: CaptureType.image,
          status: RecordingStatus.completed,
        ),
      ],
    );
    await pumpQueue(tester, controller);

    // Open filter panel on mobile
    await tester.tap(find.bySemanticsLabel('Toggle filters'));
    await tester.pumpAndSettle();

    expect(find.byType(QueueTypeChips), findsOneWidget);
    expect(find.text('IMAGES 1'), findsOneWidget);

    // Tap IMAGES chip
    await tester.tap(find.text('IMAGES 1'));
    await tester.pumpAndSettle();

    expect(find.text('Diagram photo'), findsOneWidget);
    expect(find.text('Meeting audio'), findsNothing);
  });

  testWidgets('QueueTab cards expand to full available width below the master–detail breakpoint', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'wide-card-1',
          title: 'Full width capture',
          transcript: 'This card should span full width instead of being capped to 880px.',
          type: CaptureType.text,
          status: RecordingStatus.completed,
        ),
      ],
    );
    await pumpQueue(tester, controller);

    final Finder cardFinder = find.byType(RecordingCard);
    expect(cardFinder, findsOneWidget);

    final Size cardSize = tester.getSize(cardFinder);
    // Below the master–detail breakpoint the card keeps the full width:
    // 1200 - (16*2 + 4*2) = 1160px (> 880px).
    expect(cardSize.width, greaterThan(1100));
  });

  testWidgets('wide viewports show rows beside the selected capture', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1800, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'wide-1',
          title: 'First capture',
          transcript: 'First transcript',
          type: CaptureType.text,
        ),
        makeRecording(
          id: 'wide-2',
          title: 'Second capture',
          transcript: 'Second transcript',
          type: CaptureType.text,
        ),
      ],
    );
    await pumpQueue(tester, controller);

    // Rows, not cards, and no selection asked for: the first row is shown.
    expect(find.byType(RecordingCard), findsNothing);
    expect(find.byType(QueueListRow), findsNWidgets(2));
    final Finder panel = find.byType(CaptureDetailPanel);
    expect(panel, findsOneWidget);
    expect(
      find.descendant(of: panel, matching: find.text('First transcript')),
      findsOneWidget,
    );

    // The panel sits beside the list, not under it.
    expect(
      tester.getTopLeft(panel).dx,
      greaterThanOrEqualTo(Console.masterListMinWidth),
    );

    // A click selects.
    await tester.tap(find.byType(QueueListRow).at(1));
    await tester.pump();
    expect(
      find.descendant(of: panel, matching: find.text('Second transcript')),
      findsOneWidget,
    );

    // Up moves off the selection — the implied first row counts as one.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(
      find.descendant(of: panel, matching: find.text('First transcript')),
      findsOneWidget,
    );
  });

  testWidgets('swiping a row left to right marks it done, right to left does not', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1800, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'c-1',
          title: 'First capture',
          transcript: 'First transcript',
          type: CaptureType.text,
        ),
        makeRecording(
          id: 'c-2',
          title: 'Second capture',
          transcript: 'Second transcript',
          type: CaptureType.text,
        ),
      ],
    );
    await pumpQueue(tester, controller);
    bool done(String id) => controller.recordings
        .firstWhere((Recording r) => r.id == id)
        .isProcessedByUser;

    await tester.drag(find.byType(QueueListRow).at(0), const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(done('c-1'), isFalse);

    await tester.drag(find.byType(QueueListRow).at(1), const Offset(600, 0));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));

    expect(done('c-2'), isTrue);
    expect(done('c-1'), isFalse);
    expect(find.byType(QueueListRow), findsOneWidget);
  });

  testWidgets("a row's check marks it done without selecting it", (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1800, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'c-1',
          title: 'First capture',
          transcript: 'First transcript',
          type: CaptureType.text,
        ),
        makeRecording(
          id: 'c-2',
          title: 'Second capture',
          transcript: 'Second transcript',
          type: CaptureType.text,
        ),
        makeRecording(
          id: 'c-3',
          title: 'Third capture',
          transcript: 'Third transcript',
          type: CaptureType.text,
        ),
      ],
    );
    await pumpQueue(tester, controller);

    // One check per row.
    expect(find.bySemanticsLabel('Mark capture done'), findsNWidgets(3));
    await tester.tap(find.bySemanticsLabel('Mark capture done').at(1));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();

    expect(
      controller.recordings
          .firstWhere((Recording r) => r.id == 'c-2')
          .isProcessedByUser,
      isTrue,
    );
    // The Desk filter dropped it; the panel never moved off the first row,
    // because the check is not a click on the row.
    expect(find.byType(QueueListRow), findsNWidgets(2));
    expect(
      find.descendant(
        of: find.byType(CaptureDetailPanel),
        matching: find.text('First transcript'),
      ),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('row check marks the selected capture done and the panel moves on', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1800, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final RecordingsController controller = await buildRecordingsController(
      appDir,
      seed: <Recording>[
        makeRecording(
          id: 'x-1',
          title: 'First capture',
          transcript: 'First transcript',
          type: CaptureType.text,
        ),
        makeRecording(
          id: 'x-2',
          title: 'Second capture',
          transcript: 'Second transcript',
          type: CaptureType.text,
        ),
        makeRecording(
          id: 'x-3',
          title: 'Third capture',
          transcript: 'Third transcript',
          type: CaptureType.text,
        ),
      ],
    );
    await pumpQueue(tester, controller);
    // The middle row: falling back to the top would show the first, so only
    // stepping to the neighbour shows the third.
    await tester.tap(find.byType(QueueListRow).at(1));
    await tester.pump();

    await tester.tap(find.byTooltip('Mark done').at(1));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();

    expect(
      controller.recordings
          .firstWhere((Recording r) => r.id == 'x-2')
          .isProcessedByUser,
      isTrue,
    );
    // The Desk filter dropped it, and the panel took the next row rather
    // than leaving the selection on a capture that is no longer listed.
    expect(find.byType(QueueListRow), findsNWidgets(2));
    expect(
      find.descendant(
        of: find.byType(CaptureDetailPanel),
        matching: find.text('Third transcript'),
      ),
      findsOneWidget,
    );
    // Let the done-feedback timer run out before the test ends.
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets(
    'master-detail capture list and detail reading pane can be resized',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1800, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(
            id: 'item-1',
            title: 'First item',
            transcript: 'First transcript',
            type: CaptureType.text,
          ),
        ],
      );

      double? reportedSplitRatio;
      double? reportedReadingWidth;

      await tester.pumpWidget(
        hostTab(
          () => QueueTab(
            controller: controller,
            splitRatio: AppSettings.defaultQueueSplitRatio,
            onSplitRatioChanged: (double r) => reportedSplitRatio = r,
            detailReadingWidth: AppSettings.defaultDetailReadingWidth,
            onDetailReadingWidthChanged: (double w) => reportedReadingWidth = w,
          ),
          listenable: controller,
        ),
      );
      await tester.pump();

      // Verify handle is present
      final Finder listResizeHandle = find.byWidgetPredicate(
        (Widget w) =>
            w is PaneResizeHandle && w.semanticLabel == 'Resize capture list',
      );
      expect(listResizeHandle, findsOneWidget);

      // Drag the handle to the right (accounting for 20px touch slop)
      await tester.drag(listResizeHandle, const Offset(60, 0));
      await tester.pump();

      expect(reportedSplitRatio, isNotNull);
      expect(reportedSplitRatio, greaterThan(AppSettings.defaultQueueSplitRatio));

      // Double tap the handle to reset
      await tester.tap(listResizeHandle);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(listResizeHandle);
      await tester.pumpAndSettle();

      expect(reportedSplitRatio, AppSettings.defaultQueueSplitRatio);

      // Now test detail reading pane handle
      final Finder detailResizeHandle = find.byWidgetPredicate(
        (Widget w) =>
            w is PaneResizeHandle &&
            w.semanticLabel == 'Resize detail reading pane',
      );
      expect(detailResizeHandle, findsOneWidget);

      await tester.drag(detailResizeHandle, const Offset(60, 0));
      await tester.pump();

      expect(reportedReadingWidth, isNotNull);
      expect(
        reportedReadingWidth,
        greaterThan(AppSettings.defaultDetailReadingWidth),
      );

      // Double tap detail resize handle to reset
      await tester.tap(detailResizeHandle);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(detailResizeHandle);
      await tester.pumpAndSettle();

      expect(reportedReadingWidth, AppSettings.defaultDetailReadingWidth);
    },
  );

  testWidgets(
    'ultra-wide detail metadata column can be resized and reset',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(2400, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final RecordingsController controller = await buildRecordingsController(
        appDir,
        seed: <Recording>[
          makeRecording(
            id: 'item-1',
            title: 'First item',
            transcript: 'First transcript',
            type: CaptureType.text,
          ),
        ],
      );

      double? reportedMetaWidth;

      await tester.pumpWidget(
        hostTab(
          () => QueueTab(
            controller: controller,
            detailMetaWidth: AppSettings.defaultDetailMetaWidth,
            onDetailMetaWidthChanged: (double w) => reportedMetaWidth = w,
          ),
          listenable: controller,
        ),
      );
      await tester.pump();

      final Finder metaResizeHandle = find.byWidgetPredicate(
        (Widget w) =>
            w is PaneResizeHandle &&
            w.semanticLabel == 'Resize metadata column',
      );
      expect(metaResizeHandle, findsOneWidget);

      // Drag to the left (negative delta widens the metadata column)
      await tester.drag(metaResizeHandle, const Offset(-60, 0));
      await tester.pump();

      expect(reportedMetaWidth, isNotNull);
      expect(
        reportedMetaWidth,
        greaterThan(AppSettings.defaultDetailMetaWidth),
      );

      // Double tap to reset
      await tester.tap(metaResizeHandle);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(metaResizeHandle);
      await tester.pumpAndSettle();

      expect(reportedMetaWidth, AppSettings.defaultDetailMetaWidth);
    },
  );
}


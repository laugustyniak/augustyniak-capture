import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:augustyniak_capture/features/backup/data/file_picker_archive_location.dart';
import 'package:augustyniak_capture/features/backup/data/zip_capture_archive.dart';
import 'package:augustyniak_capture/features/backup/domain/capture_archive.dart';
import 'package:augustyniak_capture/features/connections/data/file_triage_log.dart';
import 'package:augustyniak_capture/features/connections/domain/daily_triage.dart';
import 'package:augustyniak_capture/features/projects/data/projects_repository.dart';
import 'package:augustyniak_capture/features/projects/domain/project.dart';
import 'package:augustyniak_capture/features/recordings/data/recordings_repository.dart';
import 'package:augustyniak_capture/features/recordings/domain/agent_artifact.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_segment.dart';
import 'package:augustyniak_capture/features/recordings/domain/capture_type.dart';
import 'package:augustyniak_capture/features/recordings/domain/proposed_action.dart';
import 'package:augustyniak_capture/features/recordings/domain/suggested_route.dart';
import 'package:augustyniak_capture/features/recordings/domain/recording.dart';

/// The archive is the only answer this app has to a mobile reinstall, which
/// deletes the container the recordings live in. What is asserted here is
/// mostly what it *refuses* to do: overwrite a row, overwrite a file, or carry
/// a bearer token off the device.
void main() {
  late Directory source;
  late Directory target;
  late Directory scratch;

  RecordingsRepository repositoryFor(Directory directory) =>
      RecordingsRepository(directoryProvider: () async => directory);

  ProjectsRepository projectsFor(Directory directory) =>
      ProjectsRepository(directoryProvider: () async => directory);

  ZipCaptureArchive archiveFor(
    Directory directory, {
    Future<int?> Function(Directory directory)? freeBytes,
  }) => ZipCaptureArchive(
    directoryProvider: () async => directory,
    recordings: repositoryFor(directory),
    projects: projectsFor(directory),
    freeBytes: freeBytes,
  );

  Recording capture(
    String id, {
    String extension = 'm4a',
    String? contentHash,
    // Capture facts rather than edits — `Recording.copyWith` deliberately
    // cannot change them, so the round-trip test builds them here.
    CaptureType type = CaptureType.audioRecording,
    String? sourceMimeType,
    int durationMs = 1000,
  }) => Recording(
    id: id,
    filePath: p.join(source.path, '$id.$extension'),
    createdAt: DateTime(2026, 8, 5, 12),
    durationMs: durationMs,
    sizeBytes: 12,
    contentHash: contentHash,
    type: type,
    sourceMimeType: sourceMimeType,
    status: RecordingStatus.completed,
    transcript: 'body of $id',
    title: 'Title $id',
  );

  /// Writes an index plus the source files it points at, the way the capture
  /// pipeline would have left them.
  Future<void> seed(Directory directory, List<Recording> recordings) async {
    for (final Recording item in recordings) {
      await File(
        p.join(directory.path, p.basename(item.filePath)),
      ).writeAsString('audio-${item.id}');
    }
    await repositoryFor(directory).saveAll(recordings);
  }

  /// A capture holding two source artifacts, the way an appended fragment
  /// leaves it: `<id>.m4a` plus `<id>-1.txt`.
  Recording twoSegmentCapture(String id, {String? contentHash}) => Recording(
    id: id,
    filePath: p.join(source.path, '$id.m4a'),
    createdAt: DateTime(2026, 8, 28, 12),
    durationMs: 1000,
    sizeBytes: 12,
    contentHash: contentHash,
    type: CaptureType.audioRecording,
    status: RecordingStatus.completed,
    transcript: 'first fragment\n\nsecond fragment',
    title: 'Title $id',
    segments: <CaptureSegment>[
      CaptureSegment(
        index: 0,
        filePath: p.join(source.path, '$id.m4a'),
        type: CaptureType.audioRecording,
        createdAt: DateTime(2026, 8, 28, 12),
        durationMs: 1000,
        sizeBytes: 12,
        contentHash: contentHash,
        text: 'first fragment',
      ),
      CaptureSegment(
        index: 1,
        filePath: p.join(source.path, '$id-1.txt'),
        type: CaptureType.text,
        createdAt: DateTime(2026, 8, 28, 12, 5),
        sizeBytes: 12,
        text: 'second fragment',
      ),
    ],
  );

  /// Rewrite a zip without one member, dropping it from the manifest too.
  ///
  /// The manifest has to go with it: `_validateManifest` refuses the whole
  /// archive when a listed member is missing, which is the right answer to a
  /// truncated download but not the case under test here. What this builds is
  /// an internally consistent archive whose *index row* names a segment the
  /// archive does not carry — an archive written before segments existed, or
  /// one edited by hand.
  Future<void> stripMember(File zip, String name) async {
    final Archive original = ZipDecoder().decodeBytes(await zip.readAsBytes());
    final Archive stripped = Archive();
    for (final ArchiveFile member in original) {
      if (member.name == name) continue;
      if (member.name == 'capture-archive.json') {
        final Map<String, dynamic> manifest =
            jsonDecode(utf8.decode(member.readBytes()!))
                as Map<String, dynamic>;
        manifest['files'] = (manifest['files'] as List<dynamic>)
            .where((dynamic each) => (each as Map<String, dynamic>)['name'] != name)
            .toList();
        final List<int> bytes = utf8.encode(jsonEncode(manifest));
        stripped.addFile(ArchiveFile('capture-archive.json', bytes.length, bytes));
        continue;
      }
      stripped.addFile(member);
    }
    await zip.writeAsBytes(ZipEncoder().encode(stripped));
  }

  /// Rewrite a zip so one member *declares* [declared] bytes, in the central
  /// directory, the local header and the manifest, while still carrying its
  /// real payload. The archive then agrees with itself everywhere a size is
  /// checked up front, and only the bytes the member inflates to give it away.
  Future<void> understateMember(File zip, String name, int declared) async {
    final Archive original = ZipDecoder().decodeBytes(await zip.readAsBytes());
    final Archive rebuilt = Archive();
    int real = 0;
    for (final ArchiveFile member in original) {
      if (member.name == name) real = member.size;
      if (member.name == 'capture-archive.json') {
        final Map<String, dynamic> manifest =
            jsonDecode(utf8.decode(member.readBytes()!))
                as Map<String, dynamic>;
        for (final dynamic each in manifest['files'] as List<dynamic>) {
          final Map<String, dynamic> row = each as Map<String, dynamic>;
          if (row['name'] == name) row['size'] = declared;
        }
        final List<int> bytes = utf8.encode(jsonEncode(manifest));
        rebuilt.addFile(ArchiveFile('capture-archive.json', bytes.length, bytes));
        continue;
      }
      rebuilt.addFile(member);
    }
    final List<int> encoded = ZipEncoder().encode(rebuilt);
    final Uint8List bytes = Uint8List.fromList(encoded);
    final ByteData view = ByteData.sublistView(bytes);
    final List<int> needle = utf8.encode(name);
    int patched = 0;
    for (int i = 0; i + 4 < bytes.length; i++) {
      final bool local = bytes[i] == 0x50 &&
          bytes[i + 1] == 0x4b &&
          bytes[i + 2] == 3 &&
          bytes[i + 3] == 4;
      final bool central = bytes[i] == 0x50 &&
          bytes[i + 1] == 0x4b &&
          bytes[i + 2] == 1 &&
          bytes[i + 3] == 2;
      if (!local && !central) continue;
      final int sizeAt = i + (local ? 22 : 24);
      final int nameAt = i + (local ? 30 : 46);
      final int nameLength = view.getUint16(i + (local ? 26 : 28), Endian.little);
      if (nameLength != needle.length) continue;
      bool same = true;
      for (int k = 0; k < nameLength; k++) {
        if (bytes[nameAt + k] != needle[k]) same = false;
      }
      if (!same || view.getUint32(sizeAt, Endian.little) != real) continue;
      view.setUint32(sizeAt, declared, Endian.little);
      patched++;
    }
    expect(patched, 2, reason: 'one local header and one directory entry');
    await zip.writeAsBytes(bytes);
  }

  /// Replace (or add) whole members of a zip and keep the manifest inventory
  /// in step, so `_validateManifest` accepts the result and only the content
  /// under test is odd.
  Future<void> replaceMembers(File zip, Map<String, List<int>> members) async {
    final Archive original = ZipDecoder().decodeBytes(await zip.readAsBytes());
    final Archive rebuilt = Archive();
    for (final ArchiveFile member in original) {
      if (member.name == 'capture-archive.json') {
        final Map<String, dynamic> manifest =
            jsonDecode(utf8.decode(member.readBytes()!))
                as Map<String, dynamic>;
        final List<dynamic> files = manifest['files'] as List<dynamic>;
        for (final MapEntry<String, List<int>> entry in members.entries) {
          files.removeWhere(
            (dynamic each) => (each as Map<String, dynamic>)['name'] == entry.key,
          );
          files.add(<String, dynamic>{
            'name': entry.key,
            'size': entry.value.length,
          });
        }
        final List<int> bytes = utf8.encode(jsonEncode(manifest));
        rebuilt.addFile(ArchiveFile('capture-archive.json', bytes.length, bytes));
        continue;
      }
      if (members.containsKey(member.name)) continue;
      rebuilt.addFile(member);
    }
    for (final MapEntry<String, List<int>> entry in members.entries) {
      rebuilt.addFile(ArchiveFile(entry.key, entry.value.length, entry.value));
    }
    await zip.writeAsBytes(ZipEncoder().encode(rebuilt));
  }

  setUp(() {
    source = Directory.systemTemp.createTempSync('capture_archive_src_');
    target = Directory.systemTemp.createTempSync('capture_archive_dst_');
    scratch = Directory.systemTemp.createTempSync('capture_archive_zip_');
  });
  tearDown(() {
    for (final Directory directory in <Directory>[source, target, scratch]) {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    }
  });

  File zipPath() => File(p.join(scratch.path, 'capture.zip'));

  test('a round trip restores the rows, the files and the text', () async {
    await seed(source, <Recording>[capture('a'), capture('b')]);

    final BackupSummary exported = await archiveFor(source).exportTo(zipPath());
    expect(exported.captures, 2);
    expect(exported.bytes, greaterThan(0));

    final RestoreSummary restored = await archiveFor(
      target,
    ).importFrom(zipPath());
    expect(restored.added, 2);
    expect(restored.alreadyPresent, 0);
    expect(restored.unreadable, 0);
    expect(restored.filesRestored, 2);

    final List<Recording> rows = await repositoryFor(target).loadAll();
    expect(rows.map((Recording item) => item.id).toSet(), <String>{'a', 'b'});
    // The transcript is the part no orphan sweep could ever bring back — it
    // only ever lived in the index.
    expect(rows.first.transcript, isNotNull);
    expect(rows.first.title, startsWith('Title '));
  });

  test('rows whose id is not a safe path segment are dropped, the rest restored (#292)', () async {
    await seed(source, <Recording>[capture('good')]);
    await archiveFor(source).exportTo(zipPath());

    Map<String, dynamic> row(String id, String fileName) =>
        capture('good').toJson()
          ..['id'] = id
          ..['filePath'] = p.join(source.path, fileName)
          ..remove('contentHash');
    // `..` and the oversize id are the two that can still name a flat member
    // (`...m4a` has the stem `..`), so they get past the conventional-name
    // check and only the id guard stops them. `a/b`, `/abs` and the empty id
    // are refused by that check already, which makes them a vacuous probe.
    final String oversize = 'a' * 65;
    final Archive exported = ZipDecoder().decodeBytes(await zipPath().readAsBytes());
    final List<dynamic> rows = jsonDecode(
      utf8.decode(exported.findFile('recordings.json')!.readBytes()!),
    ) as List<dynamic>;
    rows.addAll(<Map<String, dynamic>>[
      row('..', '...m4a'),
      row('a/b', 'a-b.m4a'),
      row('/abs', 'abs.m4a'),
      row('', '.m4a'),
      row(oversize, '$oversize.m4a'),
    ]);
    await replaceMembers(zipPath(), <String, List<int>>{
      'recordings.json': utf8.encode(jsonEncode(rows)),
      '...m4a': utf8.encode('audio-dots!'),
      '$oversize.m4a': utf8.encode('audio-long!'),
    });

    final RestoreSummary restored = await archiveFor(target).importFrom(zipPath());

    expect(restored.added, 1);
    expect(restored.unreadable, 5);
    expect(
      target.listSync().map((FileSystemEntity e) => p.basename(e.path)).where(
        (String name) => name.endsWith('.m4a') || name.endsWith('.importing'),
      ),
      <String>['good.m4a'],
    );
    expect((await repositoryFor(target).loadAll()).map((Recording r) => r.id), <String>['good']);
  });

  test('a project whose id is not a safe path segment is not merged (#292)', () async {
    await seed(source, <Recording>[capture('a')]);
    await projectsFor(source).saveAll(<Project>[
      const Project(id: 'good-project', name: 'Acme', repoPath: '/tmp/acme'),
    ], activeProjectId: null);
    await archiveFor(source).exportTo(zipPath());

    final Archive exported = ZipDecoder().decodeBytes(await zipPath().readAsBytes());
    final dynamic decoded = jsonDecode(
      utf8.decode(exported.findFile('projects.json')!.readBytes()!),
    );
    final List<dynamic> projects = decoded is Map<String, dynamic>
        ? decoded['projects'] as List<dynamic>
        : decoded as List<dynamic>;
    projects.add(<String, dynamic>{
      ...(projects.first as Map<String, dynamic>),
      'id': '../etc',
      'name': 'Evil',
    });
    await replaceMembers(zipPath(), <String, List<int>>{
      'projects.json': utf8.encode(jsonEncode(decoded)),
    });

    await archiveFor(target).importFrom(zipPath());

    expect(
      (await projectsFor(target).loadAll()).map((Project item) => item.id),
      <String>['good-project'],
    );
  });

  test('a member that inflates past its declared size is refused', () async {
    await seed(source, <Recording>[capture('a')]);
    await archiveFor(source).exportTo(zipPath());
    await understateMember(zipPath(), 'a.m4a', 6);

    await expectLater(
      archiveFor(target).importFrom(zipPath()),
      throwsA(
        isA<ArchiveUnreadableException>().having(
          (ArchiveUnreadableException e) => e.reason,
          'reason',
          contains('declared'),
        ),
      ),
    );

    expect(File(p.join(target.path, 'a.m4a')).existsSync(), isFalse);
    expect(File(p.join(target.path, 'a.m4a.importing')).existsSync(), isFalse);
    expect(await repositoryFor(target).loadAll(), isEmpty);
  });

  test('an archive that would not fit is refused before any file is staged', () async {
    await seed(source, <Recording>[capture('a')]);
    await archiveFor(source).exportTo(zipPath());

    await expectLater(
      archiveFor(
        target,
        freeBytes: (_) async => ZipCaptureArchive.importFreeSpaceMarginBytes + 5,
      ).importFrom(zipPath()),
      throwsA(isA<ArchiveWontFitException>()),
    );

    expect(
      target.listSync().map((FileSystemEntity e) => p.basename(e.path)),
      isNot(contains(startsWith('a.m4a'))),
    );
    expect(await repositoryFor(target).loadAll(), isEmpty);
  });

  test('files already here do not count against the free space', () async {
    await seed(source, <Recording>[capture('a')]);
    await archiveFor(source).exportTo(zipPath());
    await archiveFor(target).importFrom(zipPath());
    // The state a failed import leaves: the file landed, the row did not.
    await repositoryFor(target).saveAll(<Recording>[]);

    final RestoreSummary again = await archiveFor(
      target,
      freeBytes: (_) async => 0,
    ).importFrom(zipPath());
    expect(again.added, 1);
    expect(again.filesRestored, 0);
  });

  test('unknown free space does not refuse an import', () async {
    await seed(source, <Recording>[capture('a')]);
    await archiveFor(source).exportTo(zipPath());

    final RestoreSummary restored = await archiveFor(
      target,
      freeBytes: (_) async => null,
    ).importFrom(zipPath());
    expect(restored.added, 1);
  });

  test(
    'the default probe answers on this platform',
    () async {
      expect(
        await ZipCaptureArchive.probeFreeBytes(Directory.systemTemp),
        greaterThan(0),
      );
    },
    skip: Platform.isWindows,
  );

  /// Replace the bytes of one member with others of the same length, so every
  /// size check passes and only the content gives it away.
  Future<void> swapMemberBytes(File zip, String name, List<int> bytes) async {
    final Archive original = ZipDecoder().decodeBytes(await zip.readAsBytes());
    final Archive rebuilt = Archive();
    for (final ArchiveFile member in original) {
      rebuilt.addFile(
        member.name == name ? ArchiveFile(name, bytes.length, bytes) : member,
      );
    }
    await zip.writeAsBytes(ZipEncoder().encode(rebuilt));
  }

  test('a member that does not hash to its row is refused and leaves no file', () async {
    await seed(source, <Recording>[
      capture(
        'a',
        contentHash: sha256.convert(utf8.encode('audio-a')).toString(),
      ),
    ]);
    await archiveFor(source).exportTo(zipPath());
    await swapMemberBytes(zipPath(), 'a.m4a', utf8.encode('audio-X'));

    await expectLater(
      archiveFor(target).importFrom(zipPath()),
      throwsA(
        isA<ArchiveUnreadableException>().having(
          (ArchiveUnreadableException e) => e.reason,
          'reason',
          contains('hash'),
        ),
      ),
    );

    expect(File(p.join(target.path, 'a.m4a')).existsSync(), isFalse);
    expect(File(p.join(target.path, 'a.m4a.importing')).existsSync(), isFalse);
    expect(await repositoryFor(target).loadAll(), isEmpty);
  });

  test('a member that hashes to its row is restored and not counted unverified', () async {
    await seed(source, <Recording>[
      capture(
        'a',
        contentHash: sha256.convert(utf8.encode('audio-a')).toString(),
      ),
    ]);
    await archiveFor(source).exportTo(zipPath());

    final RestoreSummary restored = await archiveFor(
      target,
    ).importFrom(zipPath());
    expect(restored.added, 1);
    expect(restored.unverifiedFiles, 0);
  });

  test('a legacy row with no hash is restored and reported as unverified', () async {
    await seed(source, <Recording>[capture('a')]);
    await archiveFor(source).exportTo(zipPath());

    final RestoreSummary restored = await archiveFor(
      target,
    ).importFrom(zipPath());
    expect(restored.added, 1);
    expect(restored.unverifiedFiles, 1);
  });

  test(
    'restored paths point into the importing install, not the exporting one',
    () async {
      await seed(source, <Recording>[capture('a')]);
      await archiveFor(source).exportTo(zipPath());
      await archiveFor(target).importFrom(zipPath());

      final Recording restored = (await repositoryFor(target).loadAll()).single;
      expect(p.dirname(restored.filePath), target.path);
      expect(File(restored.filePath).existsSync(), isTrue);
      expect(
        File(restored.filePath).readAsStringSync(),
        'audio-a',
        reason: 'the row must point at the bytes that came with it',
      );
    },
  );

  test('an id already present is left exactly as it is', () async {
    await seed(source, <Recording>[capture('a')]);
    await archiveFor(source).exportTo(zipPath());

    // The local copy has moved on since the archive was taken — enriched,
    // retitled, ticked off. A restore must not be able to undo that.
    await seed(target, <Recording>[]);
    final Recording local = capture(
      'a',
    ).copyWith(title: 'Edited since the backup', isProcessedByUser: true);
    await File(p.join(target.path, 'a.m4a')).writeAsString('local audio');
    await repositoryFor(target).saveAll(<Recording>[local]);

    final RestoreSummary restored = await archiveFor(
      target,
    ).importFrom(zipPath());
    expect(restored.added, 0);
    expect(restored.alreadyPresent, 1);
    expect(restored.filesRestored, 0, reason: 'the file was already there');

    final Recording after = (await repositoryFor(target).loadAll()).single;
    expect(after.title, 'Edited since the backup');
    expect(after.isProcessedByUser, isTrue);
    expect(
      File(p.join(target.path, 'a.m4a')).readAsStringSync(),
      'local audio',
    );
  });

  test(
    'an import adds to an existing queue rather than replacing it',
    () async {
      await seed(source, <Recording>[capture('fromBackup')]);
      await archiveFor(source).exportTo(zipPath());

      await seed(target, <Recording>[capture('alreadyHere')]);
      final RestoreSummary restored = await archiveFor(
        target,
      ).importFrom(zipPath());

      expect(restored.added, 1);
      final List<Recording> rows = await repositoryFor(target).loadAll();
      expect(
        rows.map((Recording item) => item.id).toSet(),
        <String>{'alreadyHere', 'fromBackup'},
        reason: 'the local queue must survive a restore intact',
      );
    },
  );

  test('a matching local content hash skips a differently-named row', () async {
    const String hash =
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    await seed(source, <Recording>[capture('fromBackup', contentHash: hash)]);
    await archiveFor(source).exportTo(zipPath());

    final Recording local = capture('alreadyHere', contentHash: hash);
    await seed(target, <Recording>[local]);

    final RestoreSummary restored = await archiveFor(
      target,
    ).importFrom(zipPath());

    expect(restored.added, 0);
    expect(restored.alreadyPresent, 1);
    expect(restored.filesRestored, 0);
    expect(await repositoryFor(target).loadAll(), hasLength(1));
    expect(
      File(p.join(target.path, 'fromBackup.m4a')).existsSync(),
      isFalse,
      reason: 'a skipped row must not leave an orphan source behind',
    );
  });

  test('restore keeps the link from an original to its merged capture', () async {
    final String hash = sha256.convert(utf8.encode('audio-orig')).toString();
    await seed(source, <Recording>[capture('orig', contentHash: hash).copyWith(mergedInto: 'new')]);
    await File(p.join(source.path, 'orig.m4a')).writeAsString('audio-orig');
    await archiveFor(source).exportTo(zipPath());

    await archiveFor(target).importFrom(zipPath());

    final List<Recording> restored = await repositoryFor(target).loadAll();
    expect(restored.singleWhere((item) => item.id == 'orig').mergedInto, 'new');
  });

  test('restore keeps a merged capture when its first source already exists', () async {
    final String hash = sha256.convert(utf8.encode('audio-merged')).toString();
    await seed(source, <Recording>[twoSegmentCapture('merged', contentHash: hash).copyWith(isMerged: true)]);
    await File(p.join(source.path, 'merged-1.txt')).writeAsString('second note');
    await archiveFor(source).exportTo(zipPath());
    await seed(target, <Recording>[capture('original', contentHash: hash)]);
    await File(p.join(target.path, 'original.m4a')).writeAsString('audio-merged');

    await archiveFor(target).importFrom(zipPath());

    final List<Recording> restored = await repositoryFor(target).loadAll();
    expect(restored.map((item) => item.id), containsAll(<String>['original', 'merged']));
    expect(restored.singleWhere((item) => item.id == 'merged').isMerged, isTrue);
    expect(await File(p.join(target.path, 'merged-1.txt')).readAsString(), 'second note');
  });

  test('matching hashes inside one archive remain two captures', () async {
    // The same bytes under two ids, so the hash is the real one for both.
    final String hash = sha256.convert(utf8.encode('same bytes')).toString();
    await seed(source, <Recording>[
      capture('first', contentHash: hash),
      capture('second', contentHash: hash),
    ]);
    for (final String id in <String>['first', 'second']) {
      await File(p.join(source.path, '$id.m4a')).writeAsString('same bytes');
    }
    await archiveFor(source).exportTo(zipPath());

    final RestoreSummary restored = await archiveFor(
      target,
    ).importFrom(zipPath());

    expect(restored.added, 2);
    expect(await repositoryFor(target).loadAll(), hasLength(2));
  });

  test('credentials and debug state never enter the archive', () async {
    await seed(source, <Recording>[capture('a')]);
    await File(p.join(source.path, 'settings.json')).writeAsString(
      jsonEncode(<String, dynamic>{
        'profiles': <dynamic>[
          <String, dynamic>{'bearerToken': 'enc:v1:super-secret'},
        ],
      }),
    );
    await File(p.join(source.path, 'logs.json')).writeAsString('[]');
    await File(
      p.join(source.path, 'gamification.json'),
    ).writeAsString('{"streak":4}');
    // A diagnostic copy of a failure, which must not be re-imported anywhere.
    await File(
      p.join(source.path, 'recordings.corrupt-2026-08-05.json'),
    ).writeAsString('garbage');

    await archiveFor(source).exportTo(zipPath());
    final String raw = String.fromCharCodes(zipPath().readAsBytesSync());
    expect(raw.contains('super-secret'), isFalse);
    expect(raw.contains('settings.json'), isFalse);
    expect(raw.contains('logs.json'), isFalse);
    expect(raw.contains('gamification.json'), isFalse);
    expect(raw.contains('recordings.corrupt-'), isFalse);

    await archiveFor(target).importFrom(zipPath());
    expect(File(p.join(target.path, 'settings.json')).existsSync(), isFalse);
  });

  test('derived video posters never enter the archive', () async {
    await seed(source, <Recording>[capture('video', extension: 'mp4')]);
    await File(
      p.join(source.path, 'video.thumb.jpg'),
    ).writeAsBytes(<int>[0xff, 0xd8, 0xff]);

    await archiveFor(source).exportTo(zipPath());
    final Archive archive = ZipDecoder().decodeStream(
      InputFileStream(zipPath().path),
    );

    expect(archive.findFile('video.thumb.jpg'), isNull);
  });

  test('manifest inventories every payload file with its size', () async {
    await seed(source, <Recording>[capture('a')]);
    await archiveFor(source).exportTo(zipPath());
    final Archive archive = ZipDecoder().decodeStream(
      InputFileStream(zipPath().path),
    );
    final ArchiveFile manifest = archive.findFile(
      ZipCaptureArchive.manifestName,
    )!;
    final Map<String, dynamic> decoded =
        jsonDecode(utf8.decode(manifest.readBytes()!)) as Map<String, dynamic>;
    final List<dynamic> files = decoded['files'] as List<dynamic>;

    expect(decoded['format'], ZipCaptureArchive.formatVersion);
    expect(
      files,
      anyElement(
        isA<Map<String, dynamic>>()
            .having((Map<String, dynamic> row) => row['name'], 'name', 'a.m4a')
            .having((Map<String, dynamic> row) => row['size'], 'size', 7),
      ),
    );
    expect(
      files.where(
        (dynamic row) =>
            row is Map<String, dynamic> && row['name'] == 'recordings.json',
      ),
      hasLength(1),
    );
  });

  test('append-only journals merge without duplicating a line', () async {
    await seed(source, <Recording>[capture('a')]);
    const String shared = '{"recordingId":"a","field":"title"}';
    const String only = '{"recordingId":"a","field":"summary"}';
    await File(
      p.join(source.path, 'revisions.jsonl'),
    ).writeAsString('$shared\n$only\n');
    await archiveFor(source).exportTo(zipPath());

    await File(
      p.join(target.path, 'revisions.jsonl'),
    ).writeAsString('$shared\n');
    await archiveFor(target).importFrom(zipPath());

    final List<String> lines = const LineSplitter()
        .convert(
          File(p.join(target.path, 'revisions.jsonl')).readAsStringSync(),
        )
        .where((String line) => line.trim().isNotEmpty)
        .toList();
    expect(lines.length, 2);
    expect(lines.where((String line) => line == shared).length, 1);
    expect(lines, contains(only));
  });

  test('projects come across, and the active selection stays local', () async {
    await seed(source, <Recording>[capture('a')]);
    await projectsFor(source).saveAll(<Project>[
      const Project(id: 'p1', name: 'Backed up', repoPath: '/tmp/one'),
    ], activeProjectId: 'p1');
    await archiveFor(source).exportTo(zipPath());

    await projectsFor(target).saveAll(<Project>[
      const Project(id: 'p2', name: 'Local', repoPath: '/tmp/two'),
    ], activeProjectId: 'p2');
    await archiveFor(target).importFrom(zipPath());

    final ProjectsRepository projects = projectsFor(target);
    final List<Project> after = await projects.loadAll();
    expect(after.map((Project item) => item.id).toSet(), <String>{'p1', 'p2'});
    expect(
      projects.loadedActiveProjectId,
      'p2',
      reason:
          'importing a backup must not repoint which project new captures '
          'inherit',
    );
  });

  test('an archived project is imported without its launch settings', () async {
    await seed(source, <Recording>[capture('a')]);
    await projectsFor(source).saveAll(<Project>[
      const Project(
        id: 'p1',
        name: 'Backed up',
        repoPath: '/tmp/one',
        agentSettings: <AgentKind, AgentSettings>{
          AgentKind.claudeCode: AgentSettings(
            additionalArgs: <String>['--x'],
            skipPermissions: true,
          ),
        },
      ),
    ], activeProjectId: null);
    await archiveFor(source).exportTo(zipPath());

    await archiveFor(target).importFrom(zipPath());

    final Project imported = (await projectsFor(target).loadAll()).single;
    expect(imported.id, 'p1');
    expect(imported.name, 'Backed up');
    expect(imported.agentSettings, isEmpty);
  });

  test('an archived project is imported without its Hermes profile', () async {
    await seed(source, <Recording>[capture('a')]);
    await projectsFor(source).saveAll(<Project>[
      const Project(
        id: 'p1',
        name: 'Backed up',
        repoPath: '/tmp/one',
        hermesProfile: 'research',
      ),
    ], activeProjectId: null);
    await archiveFor(source).exportTo(zipPath());

    await archiveFor(target).importFrom(zipPath());

    final Project imported = (await projectsFor(target).loadAll()).single;
    expect(imported.id, 'p1');
    expect(imported.name, 'Backed up');
    expect(imported.hermesProfile, isNull);
    expect(imported.isBoundToHermes, isFalse);
  });

  test('a file that is not a capture archive is refused by name', () async {
    final File notAnArchive = File(p.join(scratch.path, 'holiday.zip'))
      ..writeAsStringSync('this is not a zip at all');
    expect(
      () => archiveFor(target).importFrom(notAnArchive),
      throwsA(isA<ArchiveUnreadableException>()),
    );
  });

  test('a future archive format is refused before writing anything', () async {
    final ZipFileEncoder encoder = ZipFileEncoder()..create(zipPath().path);
    try {
      encoder.addArchiveFile(
        ArchiveFile.string(
          ZipCaptureArchive.manifestName,
          jsonEncode(<String, dynamic>{
            'format': ZipCaptureArchive.formatVersion + 1,
            'files': <dynamic>[],
          }),
        ),
      );
    } finally {
      await encoder.close();
    }

    await expectLater(
      archiveFor(target).importFrom(zipPath()),
      throwsA(isA<ArchiveUnreadableException>()),
    );
    expect(target.listSync(), isEmpty);
  });

  test('an empty install exports an archive that imports cleanly', () async {
    final BackupSummary exported = await archiveFor(source).exportTo(zipPath());
    expect(exported.captures, 0);

    final RestoreSummary restored = await archiveFor(
      target,
    ).importFrom(zipPath());
    expect(restored.added, 0);
    expect(restored.unreadable, 0);
  });

  test(
    'a malformed row is dropped without costing the rest of the archive',
    () async {
      await seed(source, <Recording>[capture('a'), capture('b')]);
      // Hand-edit the archived index the way a truncated sync would.
      final File index = File(p.join(source.path, 'recordings.json'));
      final List<dynamic> rows =
          jsonDecode(index.readAsStringSync()) as List<dynamic>;
      rows.add(<String, dynamic>{'id': null});
      index.writeAsStringSync(jsonEncode(rows));

      await archiveFor(source).exportTo(zipPath());
      final RestoreSummary restored = await archiveFor(
        target,
      ).importFrom(zipPath());

      expect(restored.added, 2);
      expect(restored.unreadable, 1);
    },
  );

  test('a schedule and its repeat survive a round trip (#383)', () async {
    final Recording scheduled = capture(
      'a',
    ).copyWith(resurfaceAt: DateTime.utc(2026, 11, 7, 9), repeatEveryDays: 7);
    final Recording plain = capture('b');
    await seed(source, <Recording>[scheduled, plain]);

    await archiveFor(source).exportTo(zipPath());
    await archiveFor(target).importFrom(zipPath());

    final List<Recording> rows = await repositoryFor(target).loadAll();
    Recording row(String id) => rows.firstWhere((Recording r) => r.id == id);
    expect(row('a').resurfaceAt, DateTime.utc(2026, 11, 7, 9));
    expect(row('a').repeatEveryDays, 7);
    expect(row('b').resurfaceAt, isNull);
    expect(row('b').repeatEveryDays, isNull);
  });

  test('the closure history survives a restore', () async {
    await seed(source, <Recording>[capture('a')]);
    // One closure, written the way `FileClosureLog` appends them.
    await File(p.join(source.path, 'closures.jsonl')).writeAsString(
      '${jsonEncode(<String, dynamic>{'recordingId': 'a', 'at': DateTime(2026, 8, 5, 13).toIso8601String(), 'kind': 'review', 'type': 'audioRecording'})}\n',
    );

    await archiveFor(source).exportTo(zipPath());
    await archiveFor(target).importFrom(zipPath());

    // It was already being *carried* in the archive; what was missing was the
    // merge, so a restore shipped the bytes and then discarded them. Momentum
    // is the one history nothing else can reconstruct.
    final File merged = File(p.join(target.path, 'closures.jsonl'));
    expect(merged.existsSync(), isTrue);
    expect(merged.readAsStringSync(), contains('"recordingId":"a"'));
  });

  test(
    'the switchboard decision log merges on restore without duplicates',
    () async {
      await seed(source, <Recording>[capture('a')]);
      // Two decisions, written the way `FileDecisionLog` appends them. The
      // target already holds the first: a restore onto a device that made it.
      final String shared =
          '${jsonEncode(<String, dynamic>{'at': DateTime(2026, 11, 20, 9).toIso8601String(), 'captureId': 'a', 'ruleId': 'R10', 'kind': 'file'})}\n';
      final String fresh =
          '${jsonEncode(<String, dynamic>{'at': DateTime(2026, 11, 21, 9).toIso8601String(), 'captureId': 'a', 'ruleId': 'R90', 'kind': 'file'})}\n';
      await File(
        p.join(source.path, 'decisions.jsonl'),
      ).writeAsString('$shared$fresh');
      await File(p.join(target.path, 'decisions.jsonl')).writeAsString(shared);

      await archiveFor(source).exportTo(zipPath());
      await archiveFor(target).importFrom(zipPath());

      // Carried in every archive, so it must be merged back, not discarded:
      // it is the audit trail of what the switchboard suggested and why.
      final List<String> lines = File(
        p.join(target.path, 'decisions.jsonl'),
      ).readAsLinesSync().where((String l) => l.isNotEmpty).toList();
      expect(lines, <String>[shared.trim(), fresh.trim()]);
    },
  );

  test('a triage rejection survives a restore', () async {
    await seed(source, <Recording>[capture('a')]);
    await FileTriageLog(directory: () async => source).appendDecision(
      TriageDecision(
        key: 'close:a',
        outcome: TriageOutcome.rejected,
        at: DateTime(2026, 8, 5, 13),
      ),
    );

    await archiveFor(source).exportTo(zipPath());
    await archiveFor(target).importFrom(zipPath());

    // Carried and never merged back would bring every rejected proposal
    // back after a reinstall — the one thing a rejection exists to prevent.
    final TriageHistory history = await FileTriageLog(
      directory: () async => target,
    ).load();
    expect(history.rejected, contains('close:a'));
  });

  test('a triage rejection is merged into an existing local log', () async {
    await seed(source, <Recording>[capture('a')]);
    await FileTriageLog(directory: () async => source).appendDecision(
      TriageDecision(
        key: 'close:a',
        outcome: TriageOutcome.rejected,
        at: DateTime(2026, 8, 5, 13),
      ),
    );
    await FileTriageLog(directory: () async => target).appendDecision(
      TriageDecision(
        key: 'stale:b',
        outcome: TriageOutcome.rejected,
        at: DateTime(2026, 8, 6, 9),
      ),
    );

    await archiveFor(source).exportTo(zipPath());
    await archiveFor(target).importFrom(zipPath());

    final TriageHistory history = await FileTriageLog(
      directory: () async => target,
    ).load();
    expect(history.rejected, containsAll(<String>['close:a', 'stale:b']));
  });

  test('an agent artifact path is not carried across an import', () async {
    final Recording withArtifact = capture('a').copyWith(
      artifacts: <AgentArtifact>[
        AgentArtifact(
          id: 'artifact-1',
          captureId: 'a',
          title: 'Brief for a',
          path: p.join(source.path, '.agent-tasks', 'a.md'),
          updatedAt: DateTime(2026, 8, 5, 12, 30),
        ),
      ],
    );
    await seed(source, <Recording>[withArtifact]);

    await archiveFor(source).exportTo(zipPath());
    await archiveFor(target).importFrom(zipPath());

    // An artifact path names a file on the machine that made the archive, and
    // the viewer reads whatever it names — so an archive never supplies one.
    final Recording restored = (await repositoryFor(target).loadAll()).single;
    expect(restored.id, 'a');
    expect(restored.artifacts, isEmpty);
  });

  test('projectAuto survives a round trip, and a legacy row reads false', () async {
    final Recording stamped = capture('a').copyWith(
      projectId: 'p1',
      projectAuto: true,
    );
    final Recording legacy = capture('b').copyWith(projectId: 'p1');
    await seed(source, <Recording>[stamped, legacy]);

    await archiveFor(source).exportTo(zipPath());
    await archiveFor(target).importFrom(zipPath());

    final List<Recording> rows = await repositoryFor(target).loadAll();
    expect(rows.firstWhere((Recording r) => r.id == 'a').projectAuto, isTrue);
    expect(rows.firstWhere((Recording r) => r.id == 'b').projectAuto, isFalse);
  });

  test('suggestedRoute survives a round trip, dismissal included', () async {
    final Recording proposed = capture('a').copyWith(
      suggestedRoute: const SuggestedRoute(
        kind: SuggestedRouteKind.command,
        reason: 'plan it',
      ),
    );
    final Recording dismissed = capture('b').copyWith(
      suggestedRoute: const SuggestedRoute(
        kind: SuggestedRouteKind.agent,
        auto: false,
      ),
    );
    final Recording plain = capture('c');
    await seed(source, <Recording>[proposed, dismissed, plain]);

    await archiveFor(source).exportTo(zipPath());
    await archiveFor(target).importFrom(zipPath());

    final List<Recording> rows = await repositoryFor(target).loadAll();
    Recording row(String id) => rows.firstWhere((Recording r) => r.id == id);
    expect(row('a').suggestedRoute, proposed.suggestedRoute);
    expect(row('b').suggestedRoute, dismissed.suggestedRoute);
    expect(row('b').suggestedRoute!.auto, isFalse);
    expect(row('c').suggestedRoute, isNull);
  });

  group('proposedAction', () {
    test('the three fields survive an export and an import', () async {
      // The hash is of the real bytes `seed` writes, so the import verifies
      // the member instead of reporting it unverified.
      final String hash = sha256.convert(utf8.encode('audio-a')).toString();
      final Recording proposed = Recording.fromJson(<String, dynamic>{
        ...capture('a', contentHash: hash).toJson(),
        'proposedAction': 'agent',
        'proposedActionReason': 'Needs a coding agent',
        'proposedActionConfidence': 'high',
      });
      final Recording plain = capture(
        'b',
        contentHash: sha256.convert(utf8.encode('audio-b')).toString(),
      );
      await seed(source, <Recording>[proposed, plain]);
      // Guard the fixture itself: the source row must carry the fields.
      final List<Recording> sourceRows = await repositoryFor(source).loadAll();
      expect(
        sourceRows.firstWhere((Recording r) => r.id == 'a').proposedAction,
        ProposedAction.agent,
      );

      await archiveFor(source).exportTo(zipPath());
      final RestoreSummary restored = await archiveFor(
        target,
      ).importFrom(zipPath());
      expect(restored.added, 2);
      expect(restored.unverifiedFiles, 0);

      final List<Recording> rows = await repositoryFor(target).loadAll();
      final Recording a = rows.firstWhere((Recording r) => r.id == 'a');
      expect(a.proposedAction, ProposedAction.agent);
      expect(a.proposedActionReason, 'Needs a coding agent');
      expect(a.proposedActionConfidence, ProposedConfidence.high);
      final Recording b = rows.firstWhere((Recording r) => r.id == 'b');
      expect(b.proposedAction, isNull);
    });
  });

  test('ruleId and route decision survive an archive round trip', () async {
    final Recording base = capture('a');
    final Recording decided = Recording.fromJson(<String, dynamic>{
      ...base.toJson(),
      'suggestedRoute': <String, dynamic>{
        'kind': 'command',
        'auto': true,
        'ruleId': 'R10',
      },
      'routes': <Map<String, dynamic>>[
        <String, dynamic>{
          'at': '2026-09-21T08:00:00.000Z',
          'kind': 'command',
          'target': 'host',
          'decision': <String, dynamic>{'ruleId': 'R10', 'reason': 'bound'},
        },
      ],
    });
    await seed(source, <Recording>[decided]);

    await archiveFor(source).exportTo(zipPath());
    await archiveFor(target).importFrom(zipPath());

    final Map<String, dynamic> row = (await repositoryFor(
      target,
    ).loadAll()).single.toJson();
    expect(row['suggestedRoute'], containsPair('ruleId', 'R10'));
    expect(((row['routes'] as List).single as Map)['decision'], <String, dynamic>{
      'ruleId': 'R10',
      'reason': 'bound',
    });
  });

  test('a mid-export index rewrite cannot invalidate the archive', () async {
    await seed(source, <Recording>[capture('a'), capture('b')]);

    final ZipCaptureArchive archive = archiveFor(source);
    final File index = File(p.join(source.path, 'recordings.json'));
    // What the live app does on any pipeline tick, at the one moment that used
    // to matter: the manifest is sealed, the members are not written yet. The
    // sizes were read off the file, so the archive carried bytes the manifest
    // did not describe and `_validateManifest` refused the whole thing — at
    // import time, on the far end, when the user has nothing else.
    archive.onManifestSealed = () async {
      await index.writeAsString('${index.readAsStringSync()}   ');
    };
    await archive.exportTo(zipPath());

    // The proof is that it still imports: validation is what the drift broke.
    final RestoreSummary restored = await archiveFor(
      target,
    ).importFrom(zipPath());
    expect(restored.added, 2);
  });

  test('the closure history survives a restore', () async {
    await seed(source, <Recording>[capture('a')]);
    // One closure, written the way `FileClosureLog` appends them.
    await File(p.join(source.path, 'closures.jsonl')).writeAsString(
      '${jsonEncode(<String, dynamic>{'recordingId': 'a', 'at': DateTime(2026, 8, 5, 13).toIso8601String(), 'kind': 'review', 'type': 'audioRecording'})}\n',
    );

    await archiveFor(source).exportTo(zipPath());
    await archiveFor(target).importFrom(zipPath());

    // It was already being *carried* in the archive; what was missing was the
    // merge, so a restore shipped the bytes and then discarded them. Momentum
    // is the one history nothing else can reconstruct.
    final File merged = File(p.join(target.path, 'closures.jsonl'));
    expect(merged.existsSync(), isTrue);
    expect(merged.readAsStringSync(), contains('"recordingId":"a"'));
  });

  test('an agent artifact path is not carried across an import', () async {
    final Recording withArtifact = capture('a').copyWith(
      artifacts: <AgentArtifact>[
        AgentArtifact(
          id: 'artifact-1',
          captureId: 'a',
          title: 'Brief for a',
          path: p.join(source.path, '.agent-tasks', 'a.md'),
          updatedAt: DateTime(2026, 8, 5, 12, 30),
        ),
      ],
    );
    await seed(source, <Recording>[withArtifact]);

    await archiveFor(source).exportTo(zipPath());
    await archiveFor(target).importFrom(zipPath());

    // An artifact path names a file on the machine that made the archive, and
    // the viewer reads whatever it names — so an archive never supplies one.
    final Recording restored = (await repositoryFor(target).loadAll()).single;
    expect(restored.id, 'a');
    expect(restored.artifacts, isEmpty);
  });

  // **This does not reproduce the race it was written for**, and saying so is
  // the point: with nothing mutating the index mid-export the sizes agree
  // whether they are measured before compression or taken from the archived
  // snapshot, so it passes against the broken version too. Reproducing the real
  // failure needs either a production seam fired between the manifest and the
  // members, or a wall-clock wait, and this repo has been bitten by the second
  // already. What it does pin is the invariant `_validateManifest` enforces on
  // the far end, which is what any future change to how members are added would
  // have to keep.
  test('every manifest size matches the member actually archived', () async {
    await seed(source, <Recording>[capture('a'), capture('b')]);
    await archiveFor(source).exportTo(zipPath());

    final Archive archive = ZipDecoder().decodeStream(
      InputFileStream(zipPath().path),
    );
    final Map<String, dynamic> manifest =
        jsonDecode(
              utf8.decode(
                archive.findFile(ZipCaptureArchive.manifestName)!.readBytes()!,
              ),
            )
            as Map<String, dynamic>;

    // The manifest is written before the members are, and `_validateManifest`
    // refuses the whole archive on a mismatch. This pins the agreement rather
    // than the race that broke it: the durable indexes are rewritten on every
    // pipeline tick, so a size read before compression could describe bytes
    // that no longer exist by the time they are written.
    for (final dynamic entry in manifest['files'] as List<dynamic>) {
      final Map<String, dynamic> row = entry as Map<String, dynamic>;
      final ArchiveFile? member = archive.findFile(row['name'] as String);
      expect(member, isNotNull, reason: '${row['name']} is missing');
      expect(
        member!.size,
        row['size'],
        reason: '${row['name']} disagrees with the manifest',
      );
    }
    archive.clearSync();
  });

  test('a retry keeps rows whose files a failed attempt already wrote', () async {
    await seed(source, <Recording>[capture('a'), capture('b')]);
    await archiveFor(source).exportTo(zipPath());

    // The state a part-way import leaves behind: `a.m4a` extracted, no rows
    // committed. Refusing every pre-existing file on the retry dropped those
    // rows for good — the source survives as an orphan, the transcript does not.
    await File(p.join(target.path, 'a.m4a')).writeAsString('audio-a');

    final RestoreSummary restored = await archiveFor(
      target,
    ).importFrom(zipPath());

    expect(restored.added, 2, reason: 'the half-extracted row must still land');
    expect(restored.unreadable, 0);
    expect(restored.filesRestored, 1, reason: 'only b needed writing');
    final List<Recording> rows = await repositoryFor(target).loadAll();
    expect(rows.map((Recording item) => item.id).toSet(), <String>{'a', 'b'});
    expect(
      rows.firstWhere((Recording item) => item.id == 'a').transcript,
      'body of a',
    );
  });

  test('a foreign file of the same name is still refused', () async {
    await seed(source, <Recording>[capture('a')]);
    await archiveFor(source).exportTo(zipPath());

    // Same name, different bytes and a different length: not the archive's.
    await File(p.join(target.path, 'a.m4a')).writeAsString('something else');

    final RestoreSummary restored = await archiveFor(
      target,
    ).importFrom(zipPath());

    expect(restored.added, 0);
    expect(restored.unreadable, 1);
    expect(
      File(p.join(target.path, 'a.m4a')).readAsStringSync(),
      'something else',
      reason: 'a source with no row may be the user\'s own',
    );
  });

  test('an unreadable local projects file does not cost the captures', () async {
    await seed(source, <Recording>[capture('a')]);
    // The archive has to carry a projects list, or `_mergeProjects` returns at
    // its `entry == null` guard and never reaches the local read at all.
    await projectsFor(source).saveAll(<Project>[
      const Project(id: 'p1', name: 'Acme', repoPath: '/tmp/acme'),
    ], activeProjectId: null);
    await archiveFor(source).exportTo(zipPath());

    // `ProjectsRepository.loadAll` throws on this. The merge used to run before
    // the recordings were committed, so the whole restore aborted after every
    // source file had been written and before a single row was.
    await File(
      p.join(target.path, 'projects.json'),
    ).writeAsString('{"not":"a project list"}');

    final RestoreSummary restored = await archiveFor(
      target,
    ).importFrom(zipPath());

    expect(restored.added, 1);
    expect((await repositoryFor(target).loadAll()).single.id, 'a');
  });

  test(
    'a torn final journal line does not swallow the first fresh one',
    () async {
      await seed(source, <Recording>[capture('a')]);
      final String archived = jsonEncode(<String, dynamic>{
        'recordingId': 'a',
        'at': DateTime(2026, 8, 5, 13).toIso8601String(),
        'field': 'title',
        'from': 'old',
        'to': 'new',
        'source': 'user',
      });
      await File(
        p.join(source.path, 'revisions.jsonl'),
      ).writeAsString('$archived\n');
      await archiveFor(source).exportTo(zipPath());

      // Killed mid-append: the local file ends without its newline, which `load`
      // absorbs by dropping that one row. Appending straight onto it fused the
      // fresh record to the partial one and cost both.
      await File(
        p.join(target.path, 'revisions.jsonl'),
      ).writeAsString('{"recordingId":"local","fie');
      await archiveFor(target).importFrom(zipPath());

      final List<String> lines = await File(
        p.join(target.path, 'revisions.jsonl'),
      ).readAsLines();
      expect(lines.last, archived, reason: 'the fresh row must stand alone');
    },
  );

  test('a staging file is never shipped as a payload member', () {
    // A failed extraction used to leave `<id>.<ext>.importing` behind, and the
    // next export carried it as if it were a capture.
    expect(ZipCaptureArchive.isDiagnosticCopy('abc.m4a.importing'), isTrue);
  });

  test('every capture type round-trips: rows, bytes and history', () async {
    // The acceptance this issue was written around, and the one case the suite
    // was inferring from an audio-shaped stand-in. The archive copies
    // `<id>.<ext>` verbatim, so a per-type failure would be about extension
    // policy rather than bytes — which is exactly the assumption worth pinning
    // rather than trusting.
    final List<Recording> library = <Recording>[
      capture('mic'),
      capture(
        'upload',
        extension: 'wav',
        type: CaptureType.audioUpload,
        sourceMimeType: 'audio/wav',
      ),
      capture(
        'photo',
        extension: 'png',
        type: CaptureType.image,
        sourceMimeType: 'image/png',
        durationMs: 0,
      ),
      capture('note', extension: 'txt', type: CaptureType.text, durationMs: 0),
      capture(
        'clip',
        extension: 'mp4',
        type: CaptureType.video,
        sourceMimeType: 'video/mp4',
      ),
      capture('document', extension: 'pdf', type: CaptureType.file, durationMs: 0),
    ];
    await seed(source, library);

    // The change history holds the only copy of overwritten text, so an export
    // without it drops data nothing else can recover.
    final File revisions = File(p.join(source.path, 'revisions.jsonl'))
      ..writeAsStringSync(
        '{"recordingId":"mic","at":"2026-08-05T12:00:00.000Z",'
        '"field":"transcript","from":"first pass","to":"body of mic",'
        '"source":"user"}\n',
      );

    await archiveFor(source).exportTo(zipPath());
    final RestoreSummary restored = await archiveFor(
      target,
    ).importFrom(zipPath());

    expect(restored.added, 6);
    expect(restored.unreadable, 0);
    expect(restored.filesRestored, 6);

    final List<Recording> rows = await repositoryFor(target).loadAll();
    expect(
      <CaptureType>{for (final Recording row in rows) row.type},
      CaptureType.values.toSet(),
      reason: 'every type must survive, not only the audio-shaped ones',
    );

    for (final Recording original in library) {
      final Recording row = rows.firstWhere(
        (Recording item) => item.id == original.id,
      );
      expect(row.type, original.type);
      expect(row.transcript, original.transcript);
      expect(row.sourceMimeType, original.sourceMimeType);
      // The extension travels with the file, so a restored row still resolves
      // to a source the processors can read.
      expect(
        p.extension(row.filePath),
        p.extension(original.filePath),
        reason: 'the source extension is policy, and it must round-trip',
      );
      final File source_ = File(row.filePath);
      expect(source_.existsSync(), isTrue);
      expect(source_.readAsStringSync(), 'audio-${original.id}');
    }

    expect(
      File(p.join(target.path, 'revisions.jsonl')).readAsStringSync(),
      revisions.readAsStringSync(),
      reason: 'the change history is the only copy of overwritten text',
    );
  });

  test(
    'an archive that predates content hashing says it matched by id',
    () async {
      // Both sides carry the same id and neither carries a hash: the rows are
      // recognised, but nothing about their *bytes* was compared, and a report
      // that did not say so would claim a deduplication it never performed.
      await seed(source, <Recording>[capture('a')]);
      await archiveFor(source).exportTo(zipPath());
      await seed(target, <Recording>[capture('a')]);

      final RestoreSummary restored = await archiveFor(
        target,
      ).importFrom(zipPath());

      expect(restored.added, 0);
      expect(restored.alreadyPresent, 1);
      expect(restored.matchedByIdAlone, 1);
    },
  );

  test('a hash match is not reported as an id match', () async {
    // Built rather than written out: a 64-character hex literal is exactly the
    // shape of an R2 secret key, and the pre-commit credential rule cannot tell
    // the two apart. Composing it keeps that rule armed for the real case.
    final String hash = 'c' * 64;
    await seed(source, <Recording>[capture('a', contentHash: hash)]);
    await archiveFor(source).exportTo(zipPath());
    await seed(target, <Recording>[capture('local', contentHash: hash)]);

    final RestoreSummary restored = await archiveFor(
      target,
    ).importFrom(zipPath());

    expect(restored.alreadyPresent, 1);
    expect(
      restored.matchedByIdAlone,
      0,
      reason: 'the bytes were compared, so the weaker rule was never used',
    );
  });

  test('the buffering platform refuses an archive it cannot hold', () async {
    final File staged = File(p.join(scratch.path, 'big.zip'))
      ..writeAsStringSync('x' * 100);

    // Android and iOS hand the *bytes* to the storage-access framework, so
    // there is no streaming option and no ceiling meant an OOM kill with
    // nothing on screen — on the platform this whole feature exists for.
    const FilePickerArchiveLocation picker = FilePickerArchiveLocation(
      bufferingPlatform: true,
      limitBytes: 10,
    );

    await expectLater(
      picker.deliver(staged, 'capture.zip'),
      throwsA(
        isA<ArchiveTooLargeException>()
            .having((ArchiveTooLargeException e) => e.bytes, 'bytes', 100)
            .having(
              (ArchiveTooLargeException e) => e.limitBytes,
              'limitBytes',
              10,
            ),
      ),
    );
  });

  test('a two-segment capture survives an export and an import', () async {
    await seed(source, <Recording>[twoSegmentCapture('abc')]);
    // `seed` writes one file per row; the fragment needs writing too.
    await File(p.join(source.path, 'abc-1.txt')).writeAsString('fragment-abc');

    await archiveFor(source).exportTo(zipPath());
    final RestoreSummary summary = await archiveFor(
      target,
    ).importFrom(zipPath());

    expect(
      await File(p.join(target.path, 'abc.m4a')).readAsString(),
      'audio-abc',
    );
    expect(
      await File(p.join(target.path, 'abc-1.txt')).readAsString(),
      'fragment-abc',
    );

    final Recording restored = (await repositoryFor(target).loadAll()).single;
    expect(restored.segments, hasLength(2));
    for (final CaptureSegment segment in restored.segments) {
      expect(
        segment.filePath,
        startsWith(target.path),
        reason: 'an absolute path from another container points nowhere here',
      );
    }
    expect(restored.transcript, 'first fragment\n\nsecond fragment');
    expect(summary.filesRestored, 2);
  });

  test(
    'a missing segment member refuses the row rather than half-importing it',
    () async {
      await seed(source, <Recording>[twoSegmentCapture('abc')]);
      await File(
        p.join(source.path, 'abc-1.txt'),
      ).writeAsString('fragment-abc');

      await archiveFor(source).exportTo(zipPath());
      // Rebuild the archive without the fragment, leaving the manifest and the
      // index describing a capture whose second source is not there.
      await stripMember(zipPath(), 'abc-1.txt');

      final RestoreSummary summary = await archiveFor(
        target,
      ).importFrom(zipPath());

      expect(summary.unreadable, 1);
      expect(
        await File(p.join(target.path, 'abc.m4a')).exists(),
        isFalse,
        reason: 'a row with a missing source must not be half-applied',
      );
    },
  );

  test('re-importing the same archive counts it alreadyPresent', () async {
    await seed(source, <Recording>[
      twoSegmentCapture(
        'abc',
        contentHash: sha256.convert(utf8.encode('audio-abc')).toString(),
      ),
    ]);
    await File(p.join(source.path, 'abc-1.txt')).writeAsString('fragment-abc');

    await archiveFor(source).exportTo(zipPath());
    await archiveFor(target).importFrom(zipPath());
    final RestoreSummary second = await archiveFor(
      target,
    ).importFrom(zipPath());

    expect(second.alreadyPresent, 1);
    expect(
      second.matchedByIdAlone,
      0,
      reason: 'the row hash describes segment 0 and is stable across appends',
    );
  });
}

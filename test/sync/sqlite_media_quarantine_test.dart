import 'package:augustyniak_capture/core/database/app_database.dart';
import 'package:augustyniak_capture/features/sync/data/sqlite_media_quarantine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Database db;
  late SqliteMediaQuarantine quarantine;

  setUp(() async {
    db = sqlite3.openInMemory();
    AppDatabase.resetForTesting();
    await AppDatabase.getInstance(overrideDb: db);
    quarantine = SqliteMediaQuarantine(db);
  });

  tearDown(() {
    db.close();
    AppDatabase.resetForTesting();
  });

  test('holds an object only under the hash and key it failed with', () {
    quarantine.add('captures/a/a.m4a', contentHash: 'h1', keyFingerprint: 'k1');

    expect(
      quarantine.contains(
        'captures/a/a.m4a',
        contentHash: 'h1',
        keyFingerprint: 'k1',
      ),
      isTrue,
    );
    expect(
      quarantine.contains(
        'captures/a/a.m4a',
        contentHash: 'h2',
        keyFingerprint: 'k1',
      ),
      isFalse,
    );
    expect(
      quarantine.contains(
        'captures/a/a.m4a',
        contentHash: 'h1',
        keyFingerprint: 'k2',
      ),
      isFalse,
    );
    expect(
      quarantine.contains(
        'captures/b/b.m4a',
        contentHash: 'h1',
        keyFingerprint: 'k1',
      ),
      isFalse,
    );
  });

  test('a second failure replaces the entry, remove and clear forget', () {
    quarantine.add('captures/a/a.m4a', contentHash: 'h1', keyFingerprint: 'k1');
    quarantine.add('captures/a/a.m4a', contentHash: 'h2', keyFingerprint: 'k1');
    quarantine.add('captures/b/b.m4a', contentHash: 'h1', keyFingerprint: 'k1');

    expect(
      quarantine.contains(
        'captures/a/a.m4a',
        contentHash: 'h2',
        keyFingerprint: 'k1',
      ),
      isTrue,
    );
    quarantine.remove('captures/a/a.m4a');
    expect(
      quarantine.contains(
        'captures/a/a.m4a',
        contentHash: 'h2',
        keyFingerprint: 'k1',
      ),
      isFalse,
    );
    expect(quarantine.clear(), 1);
    expect(quarantine.clear(), 0);
  });

  test('a database from before the table gains it', () async {
    final Database old = sqlite3.openInMemory();
    addTearDown(old.close);
    old.execute(
      'CREATE TABLE settings (key TEXT PRIMARY KEY, value_json TEXT NOT NULL)',
    );
    AppDatabase.resetForTesting();
    await AppDatabase.getInstance(overrideDb: old);

    final SqliteMediaQuarantine migrated = SqliteMediaQuarantine(old);
    migrated.add('captures/a/a.m4a', contentHash: 'h', keyFingerprint: 'k');
    expect(
      migrated.contains(
        'captures/a/a.m4a',
        contentHash: 'h',
        keyFingerprint: 'k',
      ),
      isTrue,
    );
  });
}

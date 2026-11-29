import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_brain_foundation.dart';
import 'package:idrici_ai/backup/backup_brain_restore.dart';
import 'package:idrici_ai/backup/backup_format.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_deletion_tombstones.dart';
import 'package:idrici_ai/brain/brain_item_disabler.dart' show BrainDisableKind;
import 'package:sqlite3/sqlite3.dart';

// B129 — مكتوبة ولم تُنفَّذ (لا Dart/Flutter SDK). السلوك على مستوى SQL
// ومنطق الخطة يتحقق منه tools/check_brain_restore_foundation.py على SQLite
// حقيقي. التشغيل الفعلي: flutter test test/backup/backup_brain_restore_test.dart

const _ts = '2026-03-04T05:06:07.089Z';

String _foundation({String format = 'idrici-brain-foundation', int version = 1}) =>
    '{"format":"$format","formatVersion":$version,"createdAt":"$_ts",'
    '"complete":true,"items":[],"relations":[],"versions":[],'
    '"tombstones":[]}';

void main() {
  late Directory root;
  late BrainDatabase db;

  setUp(() {
    root = Directory.systemTemp.createTempSync('idrici_b129_');
    db = BrainDatabase.openFile('${root.path}/brain.db');
    final raw = db.raw;
    raw.execute("INSERT INTO memories(id,content,created_at,updated_at) VALUES('m0','a',?,?)", [_ts, _ts]);
    raw.execute("INSERT INTO memories(id,content,created_at,updated_at,metadata) VALUES('m1','a',?,?,'{\"identity\":{\"sharedId\":\"sh-1\",\"links\":[{\"store\":\"server\",\"id\":\"11\"}]}}')", [_ts, _ts]);
    raw.execute("INSERT INTO knowledge(id,title,content,created_at,updated_at) VALUES('k0','K','c',?,?)", [_ts, _ts]);
    raw.execute("INSERT INTO knowledge_memories(knowledge_id,memory_id,created_at) VALUES('k0','m0',?)", [_ts]);
    raw.execute(
        "INSERT INTO brain_meta(key,value) VALUES('unified_backup_foundation', ?)",
        [_foundation()]);
  });
  tearDown(() {
    db.close();
    root.deleteSync(recursive: true);
  });

  BrainDeletionTombstone tomb(String id, BrainDisableKind kind,
          List<BrainStoreRef> refs, {List<String> shared = const []}) =>
      BrainDeletionTombstone(
          tombstoneId: id,
          kind: kind,
          refs: refs,
          sharedIds: shared,
          requestId: 'req-$id',
          deletedAt: DateTime.utc(2026, 1, 1));

  test('المخطط: الحذف بالمرجع وبالهوية المشتركة وبالنسخة المربوطة فقط', () {
    final live = [
      tomb('t1', BrainDisableKind.memory, [BrainStoreRef.phone(BrainDisableKind.memory, 'm0')]),
      tomb('t2', BrainDisableKind.memory, [BrainStoreRef.server(BrainDisableKind.memory, 11)]),
    ];
    final plan = const BrainRestoreDeletionPlanner()
        .build(databasePath: '${root.path}/brain.db', live: live);
    expect(plan.removedIds['memories'], ['m0', 'm1']);
    expect(plan.removedIds.containsKey('knowledge'), isFalse);
  });

  test('بلا علامات: لا أثر', () {
    final plan = const BrainRestoreDeletionPlanner()
        .build(databasePath: '${root.path}/brain.db', live: const []);
    expect(plan.hasEffect, isFalse);
    expect(plan.removedCount, 0);
  });

  test('التطبيق: الحذف مع cascade وسلامة القاعدة', () {
    final plan = const BrainRestoreDeletionPlanner().build(
        databasePath: '${root.path}/brain.db',
        live: [tomb('t1', BrainDisableKind.memory, [BrainStoreRef.phone(BrainDisableKind.memory, 'm0')])]);
    plan.applyTo(db.raw);
    expect(db.raw.select("SELECT id FROM memories").map((r) => r['id']), ['m1']);
    expect(db.raw.select('SELECT * FROM knowledge_memories'), isEmpty);
    expect(db.raw.select('PRAGMA foreign_key_check'), isEmpty);
    expect(db.raw.select('PRAGMA integrity_check').first.values.first, 'ok');
  });

  test('idempotence: إعادة البناء بعد التطبيق لا تجد شيئاً', () {
    final live = [tomb('t1', BrainDisableKind.memory, [BrainStoreRef.phone(BrainDisableKind.memory, 'm0')])];
    final p = const BrainRestoreDeletionPlanner()
        .build(databasePath: '${root.path}/brain.db', live: live);
    p.applyTo(db.raw);
    final again = const BrainRestoreDeletionPlanner()
        .build(databasePath: '${root.path}/brain.db', live: live);
    expect(again.removedCount, 0);
    expect(again.hasEffect, isFalse);
  });

  test('كل أو لا شيء: فشل في المنتصف يتراجع', () {
    db.raw.execute("CREATE TRIGGER boom BEFORE DELETE ON memories WHEN old.id = 'm1' BEGIN SELECT RAISE(ABORT,'boom'); END");
    final plan = const BrainRestoreDeletionPlanner().build(
        databasePath: '${root.path}/brain.db',
        live: [
          tomb('t1', BrainDisableKind.memory, [BrainStoreRef.phone(BrainDisableKind.memory, 'm0')]),
          tomb('t2', BrainDisableKind.memory, [BrainStoreRef.phone(BrainDisableKind.memory, 'm1')]),
        ]);
    expect(() => plan.applyTo(db.raw), throwsA(isA<SqliteException>()));
    expect(db.raw.select('SELECT COUNT(*) AS n FROM memories').first['n'], 2);
  });

  test('لقطة بتنسيق غير معروف ترفض', () {
    expect(() => BrainFoundationRecord.parse(_foundation(format: 'x')),
        throwsA(isA<BrainFoundationFormatException>()));
  });

  test('لقطة بإصدار أحدث ترفض', () {
    expect(() => BrainFoundationRecord.parse(_foundation(version: 99)),
        throwsA(isA<BrainFoundationFormatException>()));
  });

  test('بصمة لا تطابق المانيفست ترفض', () {
    expect(
        () => BrainFoundationRecord.parse(_foundation(), expectedSha256: '0' * 64),
        throwsA(isA<BrainFoundationFormatException>()));
  });

  test('المانيفست: ملخص اللقطة اختياري ويُقرأ بصرامة', () {
    final info = BackupBrainFoundationInfo.parse({
      'format': 'idrici-brain-foundation',
      'formatVersion': 1,
      'sha256': 'a' * 64,
      'sizeBytes': 10,
      'complete': true,
      'itemCount': 1,
      'tombstoneCount': 0,
      'counts': {'memory': 1},
    });
    expect(info.toJson()['sha256'], 'a' * 64);
    expect(() => BackupBrainFoundationInfo.parse({'format': 'x'}),
        throwsA(anything));
  });

  test('الحقل غائب في حزمة قديمة: brainFoundation = null', () {
    const m = BackupManifest(
        backupId: 'b',
        createdAt: _ts,
        appVersion: '1',
        database: BackupDatabaseInfo(
            entry: 'brain.sqlite',
            schemaVersion: 1,
            brainId: 'x',
            brainCreatedAt: _ts,
            tableCounts: {},
            sha256: '',
            sizeBytes: 0));
    expect(m.toJson().containsKey('brainFoundation'), isFalse);
  });

  test('القراءة من ملف القاعدة: اللقطة موجودة وبصمتها تطابق', () {
    final rec = const BrainFoundationReader().read('${root.path}/brain.db');
    expect(rec, isNotNull);
    expect(const BrainFoundationReader().read('${root.path}/brain.db',
        expectedSha256: rec!.sha256Hex), isNotNull);
  });
}

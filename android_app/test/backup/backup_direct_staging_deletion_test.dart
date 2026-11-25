import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_brain_foundation.dart';
import 'package:idrici_ai/backup/backup_brain_restore.dart';
import 'package:idrici_ai/backup/backup_destination.dart';
import 'package:idrici_ai/backup/backup_engine.dart';
import 'package:idrici_ai/backup/backup_staged_relationships.dart';
import 'package:idrici_ai/backup/backup_staged_verifier.dart';
import 'package:idrici_ai/backup/backup_staging.dart';
import 'package:idrici_ai/backup/backup_staging_workflow.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_deletion_tombstones.dart';
import 'package:idrici_ai/brain/brain_item_disabler.dart' show BrainDisableKind;
import 'package:idrici_ai/brain/brain_item_identity.dart';
import 'package:sqlite3/sqlite3.dart';

// B129C — مكتوبة ولم تُنفَّذ (لا Dart/Flutter SDK هنا). السلوك نفسه مجرَّب على
// ملفات وSQLite حقيقيين في tools/check_direct_staging_deletion.py (نسخ مكافئ
// لمنطق RestoreStagingWorkflow الجديد فوق SQL الحقيقي المستخرج من
// backup_brain_restore.dart). التشغيل الفعلي على جهازك:
//   cd android_app && flutter test test/backup/backup_direct_staging_deletion_test.dart
//
// يثبت: في المسار المباشر RestoreStagingWorkflow لا تُعدّ جلسة staged جاهزة
// للاستعادة إلا بعد تطبيق علامات الحذف (علامات الحزمة ∪ السجل الحيّ) وإعادة
// التحقق منها؛ تعذّر قراءة السجل أو تطبيقه ← رفض بلا جلسة؛ وأن المسار الآخر
// (MigrationRestoreWorkflow) يستعمل المطبِّق نفسه بلا تكرار ولا حذف مزدوج.

const _ts = '2026-03-04T05:06:07.089Z';
const _mem = BrainDisableKind.memory;

String _digest(File f) => sha256.convert(f.readAsBytesSync()).toString();

void _seed(BrainDatabase b) {
  final db = b.raw;
  db.execute("INSERT INTO projects(id,name,created_at,updated_at) VALUES('p1','P',?,?)", [_ts, _ts]);
  db.execute("INSERT INTO memories(id,project_id,content,created_at,updated_at) VALUES('m1','p1','SECRET-ONE',?,?)", [_ts, _ts]);
  db.execute(
      "INSERT INTO memories(id,content,created_at,updated_at,metadata) VALUES('m2','SECRET-TWO',?,?,"
      "'{\"identity\":{\"sharedId\":\"sh-2\",\"links\":[{\"store\":\"server\",\"id\":\"22\"}]}}')",
      [_ts, _ts]);
  db.execute("INSERT INTO memories(id,content,created_at,updated_at) VALUES('m3','SECRET-THREE',?,?)", [_ts, _ts]);
  db.execute("INSERT INTO knowledge(id,title,content,created_at,updated_at) VALUES('k1','T','SECRET-K',?,?)", [_ts, _ts]);
  db.execute("INSERT INTO knowledge_memories(knowledge_id,memory_id,created_at) VALUES('k1','m1',?)", [_ts]);
  db.execute("INSERT INTO knowledge_memories(knowledge_id,memory_id,created_at) VALUES('k1','m3',?)", [_ts]);
}

String _foundation(List<Map<String, Object?>> tombstones) => jsonEncode({
      'format': 'idrici-brain-foundation',
      'formatVersion': 1,
      'createdAt': _ts,
      'complete': true,
      'items': <Object?>[],
      'relations': <Object?>[],
      'versions': <Object?>[],
      'tombstones': tombstones,
    });

BrainDeletionTombstone _tomb(String id, List<BrainStoreRef> refs,
        {List<String> shared = const []}) =>
    BrainDeletionTombstone(
        tombstoneId: id,
        kind: _mem,
        refs: refs,
        sharedIds: shared,
        requestId: 'req-$id',
        deletedAt: DateTime.utc(2026, 1, 1));

/// Live tombstone store whose reads can be made to fail.
class _FlakyStore implements BrainDeletionTombstoneStore {
  _FlakyStore([List<BrainDeletionTombstone>? initial])
      : inner = InMemoryBrainDeletionTombstoneStore(initial);
  final InMemoryBrainDeletionTombstoneStore inner;
  bool failReads = false;
  @override
  Future<List<BrainDeletionTombstone>> readAll() async {
    if (failReads) throw BrainDeletionStoreException('unreadable');
    return inner.readAll();
  }

  @override
  Future<void> writeAll(List<BrainDeletionTombstone> items) =>
      inner.writeAll(items);
}

/// First call: the real verifier. Later calls (the re-verification after the
/// deletions): [later] when given.
class _SequenceVerifier implements StagedRelationshipVerifier {
  _SequenceVerifier({this.later});
  final StagedRelationshipResult Function(StagedBackup)? later;
  final List<StagedBackup> seen = [];
  final List<StagedRelationshipBaseline?> baselines = [];
  @override
  StagedDatabaseVerifier get basicVerifier => const StagedDatabaseVerifier();
  @override
  Future<StagedRelationshipResult> verify(StagedBackup session,
      {StagedRelationshipBaseline? baseline}) {
    seen.add(session);
    baselines.add(baseline);
    if (seen.length > 1 && later != null) return Future.value(later!(session));
    return const StagedRelationshipVerifier()
        .verify(session, baseline: baseline);
  }
}

/// An applier whose application step throws (it never should; a throw must
/// still be a refusal).
class _ThrowingApplier implements BrainRestoreDeletionApplier {
  @override
  Future<BrainRestoreDeletionResult> applyStaged(StagedBackup staged,
          {String? expectedFoundationSha256}) =>
      throw StateError('boom');
  @override
  Future<BrainRestoreDeletionCheck> checkStaged(StagedBackup staged) =>
      throw StateError('boom');
}

int _count(String dbPath, String table) {
  final db = sqlite3.open(dbPath, mode: OpenMode.readOnly);
  try {
    return db.select('SELECT COUNT(*) AS n FROM "$table"').first['n'] as int;
  } finally {
    db.dispose();
  }
}

List<String> _ids(String dbPath, String table) {
  final db = sqlite3.open(dbPath, mode: OpenMode.readOnly);
  try {
    return [for (final r in db.select('SELECT id FROM "$table" ORDER BY id')) r['id'] as String];
  } finally {
    db.dispose();
  }
}

void main() {
  late Directory root;
  late Directory liveDir;
  late Directory stagingRoot;
  late BrainDatabase live;
  late _FlakyStore store;

  Future<File> makeBackup(String sub) async {
    final r = await BackupEngine(
            database: live,
            destination: LocalDirectoryBackupDestination(
                Directory('${root.path}/$sub')))
        .createBackup();
    return File(r.location);
  }

  BackupStagingEngine newEngine() => BackupStagingEngine(
      stagingRoot: stagingRoot, liveDatabaseDirectory: liveDir);

  BrainRestoreDeletionApplier newApplier() =>
      BrainRestoreDeletionApplier(liveTombstones: BrainDeletionTombstoneLog(store: store));

  RestoreStagingWorkflow newWorkflow(
          {BrainRestoreDeletionApplier? applier,
          StagedRelationshipVerifier? verifier,
          bool keepFailed = false}) =>
      RestoreStagingWorkflow(
          engine: newEngine(),
          deletionApplier: applier ?? newApplier(),
          relationshipVerifier: verifier ?? const StagedRelationshipVerifier(),
          keepFailedSessions: keepFailed);

  List<Directory> stagedDirs() => stagingRoot.existsSync()
      ? stagingRoot
          .listSync()
          .whereType<Directory>()
          .where((d) => d.path.split(Platform.pathSeparator).last.startsWith(kStagedPrefix))
          .toList()
      : [];

  setUp(() {
    root = Directory.systemTemp.createTempSync('idrici_b129c_');
    liveDir = Directory('${root.path}/brain')..createSync();
    stagingRoot = Directory('${root.path}/brain_restore_staging');
    live = BrainDatabase.openFile('${liveDir.path}/idrici_brain.db');
    _seed(live);
    store = _FlakyStore();
  });
  tearDown(() {
    live.close();
    root.deleteSync(recursive: true);
  });

  // ------------------------------------------------------------ المسار المباشر

  test('بلا علامات: السلوك كما كان (تحقق مرة واحدة، لا حذف)', () async {
    final archive = await makeBackup('b');
    final verifier = _SequenceVerifier();
    final r = await newWorkflow(verifier: verifier).stage(archive);
    expect(r.isSuccess, isTrue, reason: r.failureMessage);
    expect(r.deletions, StagingStepStatus.passed);
    expect(r.deletionsRemovedCount, 0);
    expect(verifier.seen.length, 1);
    expect(_ids(r.stagedDatabasePath!, 'memories'), ['m1', 'm2', 'm3']);
  });

  test('علامة حيّة بمرجع الهاتف: الحذف قبل الجاهزية + cascade + إعادة تحقق بقاعدة أعداد معدّلة', () async {
    final archive = await makeBackup('b');
    await BrainDeletionTombstoneLog(store: store)
        .register(kind: _mem, refs: [BrainStoreRef.phone(_mem, 'm1')]);
    final verifier = _SequenceVerifier();
    final before = _digest(File(archive.path));
    final r = await newWorkflow(verifier: verifier).stage(archive);

    expect(r.isSuccess, isTrue, reason: r.failureMessage);
    expect(r.deletions, StagingStepStatus.passed);
    expect(r.deletionsRemovedCount, 1);
    expect(r.activated, isFalse);
    final path = r.stagedDatabasePath!;
    expect(_ids(path, 'memories'), ['m2', 'm3']);
    expect(_count(path, 'knowledge_memories'), 1); // cascade
    // الحزمة الأصلية لم تُلمس.
    expect(_digest(File(archive.path)), before);

    // تحقق قبل ثم إعادة تحقق بعد التطبيق، الأخير على القاعدة الجديدة.
    expect(verifier.seen.length, 2);
    expect(verifier.baselines.first!.tableCounts['memories'], 3);
    final after = verifier.baselines.last!;
    expect(after.tableCounts['memories'], 2);
    expect(after.tableCounts.containsKey('knowledge_memories'), isFalse);
    expect(after.tableCounts['knowledge'], 1);
    expect(verifier.seen.last.databaseSha256, _digest(File(path)));

    // الجلسة المُعادة هي الجديدة: بصمتها = الملف، وسجلها مُحدَّث.
    expect(r.staged!.databaseSha256, _digest(File(path)));
    final meta = jsonDecode(File('${r.staged!.sessionDirectory}/$kStagingSessionFileName').readAsStringSync())
        as Map<String, dynamic>;
    expect(meta['databaseSha256'], _digest(File(path)));
    final rec = jsonDecode(File('${r.staged!.sessionDirectory}/$kStagingResultFileName').readAsStringSync())
        as Map<String, dynamic>;
    expect(rec['success'], isTrue);
    expect(rec['deletions'], 'passed');
    expect(rec['deletionsRemovedCount'], 1);
  });

  test('النسخة المربوطة بالخادم صراحةً تُحذف بمرجعها', () async {
    final archive = await makeBackup('b');
    final log = BrainDeletionTombstoneLog(store: store);
    await log.register(kind: _mem, refs: [BrainStoreRef.server(_mem, 22)]);
    final r = await newWorkflow().stage(archive);
    expect(r.isSuccess, isTrue, reason: r.failureMessage);
    expect(_ids(r.stagedDatabasePath!, 'memories'), ['m1', 'm3']);
  });

  test('علامات الحزمة المضمَّنة تُطبَّق وتُدمج في السجل الحيّ', () async {
    live.raw.execute(
        "INSERT INTO brain_meta(key,value) VALUES(?,?)",
        [
          kBrainFoundationMetaKey,
          _foundation([
            {
              'origin': 'phone',
              'tombstoneId': 'tb-archive-1',
              'kind': 'memory',
              'refs': [
                {'store': 'phone', 'id': 'm3'}
              ],
              'sharedIds': <String>[],
              'requestId': 'req-archive-1',
              'deletedAt': _ts,
            }
          ])
        ]);
    final archive = await makeBackup('b');
    final r = await newWorkflow().stage(archive);
    expect(r.isSuccess, isTrue, reason: r.failureMessage);
    expect(_ids(r.stagedDatabasePath!, 'memories'), ['m1', 'm2']);
    expect(r.deletionResult!.mergedTombstones, 1);
    expect((await BrainDeletionTombstoneLog(store: store).all()).map((t) => t.tombstoneId),
        contains('tb-archive-1'));
  });

  test('سجل الحذف الحيّ غير مقروء: رفض الاستعادة، لا جلسة جاهزة، والملفات تُزال', () async {
    final archive = await makeBackup('b');
    store.failReads = true;
    final r = await newWorkflow().stage(archive);
    expect(r.isSuccess, isFalse);
    expect(r.staged, isNull);
    expect(r.stagedDatabasePath, isNull);
    expect(r.verified, isFalse);
    expect(r.failedStep, RestoreStagingStep.deletionApplication);
    expect(r.failureCode, BrainRestoreDeletionCode.liveTombstonesUnreadable.name);
    expect(r.deletions, StagingStepStatus.failed);
    expect(r.relationships, StagingStepStatus.passed);
    expect(r.cleanup, StagingCleanupStatus.removed);
    expect(stagedDirs(), isEmpty);
  });

  test('لقطة مضمَّنة بتنسيق غير معروف: رفض (تعذّر التطبيق)', () async {
    live.raw.execute("INSERT INTO brain_meta(key,value) VALUES(?,?)", [
      kBrainFoundationMetaKey,
      jsonEncode({'format': 'other', 'formatVersion': 1})
    ]);
    final archive = await makeBackup('b');
    final r = await newWorkflow().stage(archive);
    expect(r.isSuccess, isFalse);
    expect(r.failedStep, RestoreStagingStep.deletionApplication);
    expect(r.failureCode, BrainRestoreDeletionCode.foundationRejected.name);
    expect(r.staged, isNull);
    expect(stagedDirs(), isEmpty);
  });

  test('مطبِّق يرمي: رفض لا نجاح', () async {
    final archive = await makeBackup('b');
    final r = await newWorkflow(applier: _ThrowingApplier()).stage(archive);
    expect(r.isSuccess, isFalse);
    expect(r.failedStep, RestoreStagingStep.deletionApplication);
    expect(r.failureCode, 'internalError');
    expect(r.staged, isNull);
    expect(stagedDirs(), isEmpty);
  });

  test('فشل إعادة التحقق بعد التطبيق: رفض وإزالة الجلسة', () async {
    final archive = await makeBackup('b');
    await BrainDeletionTombstoneLog(store: store)
        .register(kind: _mem, refs: [BrainStoreRef.phone(_mem, 'm1')]);
    final verifier = _SequenceVerifier(
        later: (_) => const StagedRelationshipResult.failed(report: null, failures: [
              StagedRelationshipFailure(StagedRelationshipCode.countsChanged, 'x'),
            ]));
    final r = await newWorkflow(verifier: verifier).stage(archive);
    expect(r.isSuccess, isFalse);
    expect(r.staged, isNull);
    expect(r.failedStep, RestoreStagingStep.postDeletionVerification);
    expect(r.failureCode, 'countsChanged');
    expect(r.deletions, StagingStepStatus.failed);
    expect(r.cleanup, StagingCleanupStatus.removed);
    expect(stagedDirs(), isEmpty);
  });

  test('keepFailedSessions: الملفات تبقى لكن بلا سجل نجاح ولا جلسة مُسلَّمة ولا تمرّ بالفحص', () async {
    final archive = await makeBackup('b');
    store.failReads = true;
    final wf = newWorkflow(keepFailed: true);
    final r = await wf.stage(archive);
    expect(r.isSuccess, isFalse);
    expect(r.staged, isNull);
    expect(r.cleanup, StagingCleanupStatus.kept);
    final dirs = stagedDirs();
    expect(dirs.length, 1);
    expect(File('${dirs.single.path}/$kStagingResultFileName').existsSync(), isFalse);
    final inspection = await wf.inspectSession(r.sessionId!);
    expect(inspection!.recordedSuccess, isNull);
    expect(inspection.isVerified, isFalse);
  });

  test('جلسة محتفَظ بها: حذف مسجَّل بعد التجهيز يمنع اعتبارها نظيفة (قراءة فقط)', () async {
    final archive = await makeBackup('b');
    final wf = newWorkflow();
    final r = await wf.stage(archive);
    expect(r.isSuccess, isTrue);
    expect((await wf.inspectSession(r.sessionId!))!.isVerified, isTrue);

    final fileBefore = _digest(File(r.stagedDatabasePath!));
    await BrainDeletionTombstoneLog(store: store)
        .register(kind: _mem, refs: [BrainStoreRef.phone(_mem, 'm2')]);
    final i = await wf.inspectSession(r.sessionId!);
    expect(i!.verification.isRelationshipVerified, isTrue);
    expect(i.deletionCheck.code, BrainRestoreDeletionCheckCode.pendingDeletions);
    expect(i.deletionCheck.pendingCount, 1);
    expect(i.isVerified, isFalse);
    // الفحص لم يعدّل شيئاً.
    expect(_digest(File(r.stagedDatabasePath!)), fileBefore);
    expect(_ids(r.stagedDatabasePath!, 'memories'), ['m1', 'm2', 'm3']);

    store.failReads = true;
    final j = await wf.inspectSession(r.sessionId!);
    expect(j!.deletionCheck.code, BrainRestoreDeletionCheckCode.liveTombstonesUnreadable);
    expect(j.isVerified, isFalse);
  });

  test('الملخص وسجل النتيجة بلا محتوى سجلات', () async {
    final archive = await makeBackup('b');
    await BrainDeletionTombstoneLog(store: store)
        .register(kind: _mem, refs: [BrainStoreRef.phone(_mem, 'm1')]);
    final r = await newWorkflow().stage(archive);
    final text = File('${r.staged!.sessionDirectory}/$kStagingResultFileName').readAsStringSync() +
        jsonEncode(r.toJson());
    expect(text.contains('SECRET'), isFalse);
    expect(text.contains('m1'), isFalse);
  });

  // ------------------------------- المسارين: لا تكرار ولا حذف مزدوج ولا عودة

  test('المطبِّق نفسه مرة ثانية (كما في مسار الترحيل) على جلسة مطبَّقة: لا حذف مزدوج', () async {
    final archive = await makeBackup('b');
    await BrainDeletionTombstoneLog(store: store)
        .register(kind: _mem, refs: [BrainStoreRef.phone(_mem, 'm1')]);
    final wf = newWorkflow();
    final r = await wf.stage(archive);
    expect(r.isSuccess, isTrue, reason: r.failureMessage);
    expect(r.deletionsRemovedCount, 1);
    final path = r.stagedDatabasePath!;
    final memories = _ids(path, 'memories');
    final joins = _count(path, 'knowledge_memories');

    final again = await newApplier().applyStaged(r.staged!);
    expect(again.isSuccess, isTrue);
    expect(again.removedCount, 0);
    expect(_ids(r.staged!.databasePath, 'memories'), memories);
    expect(_count(r.staged!.databasePath, 'knowledge_memories'), joins);
    expect((await newApplier().checkStaged(r.staged!)).isClean, isTrue);
  });

  test('مسار الترحيل: المطبِّق الموجود على جلسة غير مطبَّقة يحذف مرة واحدة، والسجل غير المقروء يرفض', () async {
    // جلسة مجهَّزة بلا حذف (سجل فارغ وقت التجهيز) ثم يُسجَّل حذف: هذا ما تراه
    // الخطوة 1b في MigrationRestoreWorkflow على جلستها (جلسة غير مطبَّقة).
    final archive = await makeBackup('b');
    final emptyLog = BrainRestoreDeletionApplier(
        liveTombstones: BrainDeletionTombstoneLog(store: _FlakyStore()));
    final plain = await newWorkflow(applier: emptyLog, keepFailed: true).stage(archive);
    expect(plain.isSuccess, isTrue, reason: plain.failureMessage);
    expect(plain.deletionsRemovedCount, 0);

    await BrainDeletionTombstoneLog(store: store)
        .register(kind: _mem, refs: [BrainStoreRef.phone(_mem, 'm3')]);
    final migrationStep = newApplier();
    // قبل التطبيق: الفحص القرائي يراها معلّقة (لا يعدّل شيئاً).
    expect((await migrationStep.checkStaged(plain.staged!)).code,
        BrainRestoreDeletionCheckCode.pendingDeletions);
    expect(_ids(plain.staged!.databasePath, 'memories'), ['m1', 'm2', 'm3']);

    final applied = await migrationStep.applyStaged(plain.staged!);
    expect(applied.status, BrainRestoreDeletionStatus.applied);
    expect(applied.removedCount, 1);
    expect(_ids(applied.staged!.databasePath, 'memories'), ['m1', 'm2']);
    expect((await migrationStep.checkStaged(applied.staged!)).isClean, isTrue);

    // السجل غير المقروء: رفض، والجلسة كما هي.
    store.failReads = true;
    final refused = await migrationStep.applyStaged(applied.staged!);
    expect(refused.isSuccess, isFalse);
    expect(refused.code, BrainRestoreDeletionCode.liveTombstonesUnreadable);
    expect(_ids(applied.staged!.databasePath, 'memories'), ['m1', 'm2']);
  });

  test('المنع لا يتجاوز الهوية: عنصر بمحتوى مطابق ومعرّف مختلف يبقى', () async {
    live.raw.execute(
        "INSERT INTO memories(id,content,created_at,updated_at) VALUES('m9','SECRET-ONE',?,?)", [_ts, _ts]);
    final archive = await makeBackup('b');
    await BrainDeletionTombstoneLog(store: store)
        .register(kind: _mem, refs: [BrainStoreRef.phone(_mem, 'm1')]);
    final r = await newWorkflow().stage(archive);
    expect(r.isSuccess, isTrue, reason: r.failureMessage);
    expect(_ids(r.stagedDatabasePath!, 'memories'), ['m2', 'm3', 'm9']);
  });
}

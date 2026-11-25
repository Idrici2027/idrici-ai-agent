import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:sqlite3/sqlite3.dart';

import '../brain/brain_deletion_tombstones.dart';
import '../brain/brain_item_disabler.dart' show BrainDisableKind;
import '../brain/brain_item_identity.dart';
import 'backup_brain_foundation.dart';
import 'backup_sql.dart';
import 'backup_staged_verifier.dart'
    show StagedDatabaseBasicReport, StagedDatabaseVerifier;
import 'backup_staging.dart'
    show
        StagedBackup,
        kStagedDatabaseFileName,
        kStagedPrefix,
        kStagingSessionFileName;

// B129 — تطبيق علامات الحذف النهائي على قاعدة الاستعادة المجهَّزة (staged)
// **قبل** أي تفعيل، بالمسار الموجود نفسه.
//
// **لا محرك جديد.** هذا الملف خطوة واحدة في سلسلة الاستعادة الموجودة
// (`MigrationRestoreWorkflow`): تأتي بعد الترقية (B57) وقبل المعاملة (B60)
// والخطة والتفعيل والتحقق والتراجع (كلها كما هي). وهي تتبع نمط
// `MigrationSchemaUpgrader` حرفياً: نسخة عمل داخل جلسة التجهيز ← تعديل ←
// تبديل ← إعادة كتابة سجل الجلسة ← تحقق بـ`StagedDatabaseVerifier` الموجود ←
// تراجع كامل عند أي فشل. ولا تفتح قاعدة Live ولا تمسّها أبداً، ولا الحزمة
// المستوردة.
//
// **ما الذي يُحذف:** كل صف في الجداول الأربعة (الذكريات والمعرفة والتجارب
// والمهارات) تغطيه علامة حذف نهائي من اتحاد: (علامات الحزمة المضمَّنة في
// `brain_meta`) ∪ (سجل الآثار الحيّ على الهاتف، `BrainDeletionTombstoneLog`).
// التغطية بالهوية فقط (المرجع، أو معرّف الهوية المشتركة، أو نسخة الخادم
// المربوطة صراحةً في `metadata.identity`) وليست بالنص أبداً. الحذف
// بـ`DELETE` فوق مفاتيح خارجية مفعّلة فتُزال صفوف الربط تلقائياً
// (`ON DELETE CASCADE`)، مع `secure_delete` و`VACUUM` كي لا يبقى المحتوى في
// صفحات الملف.
//
// **الحذف النهائي يربح:** سجل الآثار الحيّ جزء من الاتحاد دائماً (حذف جرى
// بعد أخذ النسخة يُطبَّق أيضاً)، وعلامات الحزمة تُدمج في السجل الحيّ
// (`mergeImported`، الأقدم يحكم) قبل التبديل كي لا تعود العناصر عبر مزامنة
// لاحقة. دمج العلامات إضافة آمنة لا تُلغى، فلا يتراجع عنها الـRollback.
//
// **الفشل مغلق:** سجل حيّ غير مقروء، لقطة مضمَّنة بتنسيق غير معروف أو علامة
// غير مقروءة أو بصمة لا تطابق المانيفست ← لا يُغيَّر شيء ولا يُكمَل.
//
// **التحقق المستقل بعد التطبيق:** (أ) القاعدة الجديدة تمر بـ
// `StagedDatabaseVerifier`، (ب) إعادة بناء الخطة عليها تعطي **صفر** صفوف
// مغطاة (لم يبقَ محذوف)، (ج) عدد صفوف كل جدول = قبل − المحذوف بالضبط.
//
// **لا تغيير لمحركات التعلم ولا لسلوك المحادثة.**

/// جمل SQL ثابتة (يستخرجها tools/check_brain_restore_foundation.py ويشغّلها
/// على SQLite حقيقي). أسماء الجداول ثابتة من [brainTableOf]، لا من مدخل.
class BrainRestoreSql {
  static const String deleteMemory = 'DELETE FROM memories WHERE id = ?';
  static const String deleteKnowledge = 'DELETE FROM knowledge WHERE id = ?';
  static const String deleteExperience = 'DELETE FROM experiences WHERE id = ?';
  static const String deleteSkill = 'DELETE FROM skills WHERE id = ?';
  static const String enableForeignKeys = 'PRAGMA foreign_keys = ON';
  static const String enableSecureDelete = 'PRAGMA secure_delete = ON';
  static const String replaceFoundation =
      'UPDATE brain_meta SET value = ? WHERE key = ?';
  static const String tableExists =
      "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?";
  static const String compact = 'VACUUM';

  static const Map<String, String> deleteByTable = {
    'memories': deleteMemory,
    'knowledge': deleteKnowledge,
    'experiences': deleteExperience,
    'skills': deleteSkill,
  };
}

/// الجداول الأربعة بترتيب ثابت.
const List<String> kRestoreEntityTables = [
  'memories',
  'knowledge',
  'experiences',
  'skills',
];

/// خطة حذف الاستعادة: ما سيُحذف وكيف تُعاد كتابة اللقطة المضمَّنة. قيمة
/// ثابتة وحتمية: التطبيق على نسخة المرحلة ونسخة «الأصل المتوقَّع» في
/// تحقق الحفظ (B59) يعطي النتيجة نفسها.
class BrainRestoreDeletionPlan {
  BrainRestoreDeletionPlan._({
    required this.union,
    required this.archiveTombstones,
    required this.removedIds,
    required this.foundationBefore,
    required this.foundationAfter,
    required this.tableCounts,
  });

  /// عدد صفوف كل جدول من الأربعة **وقت بناء الخطة** (قبل الحذف).
  final Map<String, int> tableCounts;

  /// علامات الحزمة ∪ علامات السجل الحيّ.
  final List<BrainDeletionTombstone> union;

  /// علامات الحزمة وحدها (هي ما يُدمج في السجل الحيّ).
  final List<BrainDeletionTombstone> archiveTombstones;

  /// جدول ← معرّفات الصفوف المغطاة (مرتّبة).
  final Map<String, List<String>> removedIds;

  /// نص اللقطة المضمَّنة كما هو، أو null (حزمة قبل B129).
  final String? foundationBefore;

  /// نصها بعد الإعادة الكتابة (عناصر مستبعدة/علامات حيّة مضافة)، أو null.
  final String? foundationAfter;

  int get removedCount =>
      removedIds.values.fold(0, (a, l) => a + l.length);

  Map<String, int> get removedCounts =>
      {for (final e in removedIds.entries) e.key: e.value.length};

  bool get foundationPresent => foundationBefore != null;
  bool get foundationChanges =>
      foundationBefore != null && foundationAfter != foundationBefore;

  /// هل في الخطة ما يغيّر القاعدة؟
  bool get hasEffect => removedCount > 0 || foundationChanges;

  /// ينفّذ الخطة على [db] بمعاملة واحدة (كلها أو لا شيء). الجداول غير
  /// الموجودة تُتخطّى (قاعدة بإصدار أقدم). [compact]: `VACUUM` بعد الإتمام.
  void applyTo(Database db, {bool compact = false}) {
    db.execute(BrainRestoreSql.enableForeignKeys);
    db.execute(BrainRestoreSql.enableSecureDelete);
    db.execute('BEGIN IMMEDIATE');
    try {
      for (final e in removedIds.entries) {
        if (db.select(BrainRestoreSql.tableExists, [e.key]).isEmpty) continue;
        final stmt = db.prepare(BrainRestoreSql.deleteByTable[e.key]!);
        try {
          for (final id in e.value) {
            stmt.execute([id]);
          }
        } finally {
          stmt.dispose();
        }
      }
      if (foundationChanges) {
        db.execute(BrainRestoreSql.replaceFoundation,
            [foundationAfter, kBrainFoundationMetaKey]);
      }
      db.execute('COMMIT');
    } catch (_) {
      try {
        db.execute('ROLLBACK');
      } catch (_) {}
      rethrow;
    }
    if (compact) db.execute(BrainRestoreSql.compact);
  }
}

/// يبني [BrainRestoreDeletionPlan] من قاعدة (قراءة فقط).
class BrainRestoreDeletionPlanner {
  const BrainRestoreDeletionPlanner(
      {this.reader = const BrainFoundationReader()});
  final BrainFoundationReader reader;

  /// [databasePath]: القاعدة المجهَّزة. [live]: السجل الحيّ. [expectedSha256]:
  /// بصمة اللقطة في المانيفست إن عُرفت. يرمي [BrainFoundationFormatException]
  /// إن كانت اللقطة المضمَّنة غير مقبولة.
  BrainRestoreDeletionPlan build({
    required String databasePath,
    required List<BrainDeletionTombstone> live,
    String? expectedSha256,
  }) {
    final record =
        reader.read(databasePath, expectedSha256: expectedSha256);
    final archive = record?.tombstones ?? const <BrainDeletionTombstone>[];
    final union = List<BrainDeletionTombstone>.unmodifiable([...archive, ...live]);

    final removed = <String, List<String>>{};
    final counts = <String, int>{};
    final removedKeys = <String>{};
    final Database db = sqlite3.open(databasePath, mode: OpenMode.readOnly);
    try {
      db.execute('PRAGMA query_only = ON');
      for (final kind in BrainDisableKind.values) {
        final table = brainTableOf(kind);
        if (db.select(BrainRestoreSql.tableExists, [table]).isEmpty) continue;
        final ids = <String>[];
        counts[table] =
            db.select('SELECT COUNT(*) AS n FROM "$table"').first['n'] as int;
        for (final row in db.select('SELECT id, metadata FROM "$table"')) {
          final id = row['id'] as String;
          final link = _linkOf(row['metadata']);
          final key = 'phone:$id';
          if (covers(union, kind,
              key: key,
              sharedId: link?.sharedId,
              claimedServerKeys: [
                for (final n in link?.serverIds ?? const <int>[]) 'server:$n'
              ])) {
            ids.add(id);
            removedKeys.add(key);
          }
        }
        if (ids.isNotEmpty) removed[table] = (ids..sort());
      }
    } finally {
      db.dispose();
    }

    String? after;
    if (record != null) {
      after = _rewrite(record, union, live, removedKeys);
    }
    return BrainRestoreDeletionPlan._(
      union: union,
      archiveTombstones: List.unmodifiable(archive),
      removedIds: Map.unmodifiable(removed),
      foundationBefore: record?.text,
      foundationAfter: after,
      tableCounts: Map.unmodifiable(counts),
    );
  }

  /// هل تغطي علامات [union] هذه النسخة؟ بالهوية فقط (لا نص ولا عنوان).
  static bool covers(
    List<BrainDeletionTombstone> union,
    BrainItemKind kind, {
    required String key,
    String? sharedId,
    List<String> claimedServerKeys = const [],
  }) {
    for (final t in union) {
      if (t.kind != kind) continue;
      if (t.refs.any((r) => r.key == key)) return true;
      if (sharedId != null && t.coversSharedId(sharedId)) return true;
      if (claimedServerKeys.any((c) => t.refs.any((r) => r.key == c))) {
        return true;
      }
    }
    return false;
  }

  static BrainIdentityLink? _linkOf(Object? rawMetadata) {
    if (rawMetadata is! String) return null;
    try {
      final decoded = jsonDecode(rawMetadata);
      if (decoded is! Map<String, dynamic>) return null;
      return BrainIdentityLink.fromMetadata(decoded);
    } on FormatException {
      return null;
    }
  }

  /// يعيد كتابة اللقطة: العناصر المغطاة (بالفهرس نفسه) تنتقل إلى `excluded`
  /// ويُحذف ما يمسّها من علاقات وإصدارات، وتُضاف علامات السجل الحيّ غير
  /// الموجودة. بلا تغيير يعيد النص كما هو (حتمي وidempotent).
  static String _rewrite(
    BrainFoundationRecord record,
    List<BrainDeletionTombstone> union,
    List<BrainDeletionTombstone> live,
    Set<String> removedPhoneKeys,
  ) {
    final removedKeys = <String>{...removedPhoneKeys};
    for (final item in record.items) {
      final kindName = item['kind'];
      final key = item['key'];
      if (kindName is! String || key is! String) continue;
      BrainItemKind? kind;
      for (final k in BrainDisableKind.values) {
        if (k.name == kindName) kind = k;
      }
      if (kind == null) continue;
      final shared = item['sharedId'];
      final paired = item['pairedKey'];
      if (covers(union, kind,
          key: key,
          sharedId: shared is String ? shared : null,
          claimedServerKeys: [if (paired is String) paired])) {
        removedKeys.add(key);
      }
    }

    final knownIds = <String>{
      for (final raw in record.raw['tombstones'] as List)
        if (raw is Map && raw['tombstoneId'] is String)
          raw['tombstoneId'] as String,
    };
    final extra = [
      for (final t in live)
        if (!knownIds.contains(t.tombstoneId))
          <String, dynamic>{'origin': 'phone-live', ...t.toJson()},
    ];

    final keptItems = <Map<String, dynamic>>[];
    final excluded = <Object?>[
      if (record.raw['excluded'] is List) ...(record.raw['excluded'] as List),
    ];
    var itemsMoved = 0;
    for (final item in record.items) {
      if (removedKeys.contains(item['key'])) {
        itemsMoved++;
        excluded.add(<String, dynamic>{
          'key': item['key'],
          'kind': item['kind'],
          'reason': 'restore:tombstone',
        });
      } else {
        keptItems.add(item);
      }
    }
    if (itemsMoved == 0 && extra.isEmpty) return record.text;

    final raw = Map<String, dynamic>.from(record.raw);
    bool keepRelation(Map<String, dynamic> r) {
      final from = r['from'];
      final to = r['to'];
      return !(from is Map && removedKeys.contains(from['key'])) &&
          !(to is Map && removedKeys.contains(to['key']));
    }

    raw['items'] = keptItems;
    raw['excluded'] = excluded;
    raw['relations'] = [
      for (final r in record.relations)
        if (keepRelation(r)) r,
    ];
    raw['versions'] = [
      for (final v in record.versions)
        if (!removedKeys.contains(v['skillKey'])) v,
    ];
    raw['tombstones'] = [...(record.raw['tombstones'] as List), ...extra];
    raw['counts'] = <String, int>{
      for (final k in BrainDisableKind.values)
        k.name: keptItems.where((i) => i['kind'] == k.name).length,
    };
    raw['restoreAdjusted'] = true;
    return jsonEncode(raw);
  }
}

enum BrainRestoreDeletionStatus {
  /// طُبّق الحذف أو أُعيدت كتابة اللقطة وتحقق ذلك.
  applied,

  /// لا شيء لتغييره (علاماتها كلها لا تمسّ صفوفاً ولا تغيّر اللقطة).
  notNeeded,

  /// فشل؛ جلسة المرحلة كما كانت (انظر [BrainRestoreDeletionResult.stagedIntact]).
  failed,
}

enum BrainRestoreDeletionCode {
  none,
  stagedSessionInvalid,
  stagedNotEligible,
  liveTombstonesUnreadable,
  foundationRejected,
  staleWorkFiles,
  copyFailed,
  applyFailed,
  integrityFailed,
  tombstoneMergeFailed,
  swapFailed,
  verificationFailed,
  residualDeletedItems,
  countMismatch,
  internalError,
}

class BrainRestoreDeletionResult {
  const BrainRestoreDeletionResult._(this.status, this.code,
      {this.staged,
      this.verification,
      this.plan,
      this.mergedTombstones = 0,
      this.foundationProblem,
      this.stagedIntact});

  final BrainRestoreDeletionStatus status;
  final BrainRestoreDeletionCode code;

  /// جلسة المرحلة التي تُستعمل من الآن (الجديدة بعد `applied`، وإلا الأصلية).
  final StagedBackup? staged;

  /// تحقق قراءة فقط جديد من [staged].
  final StagedDatabaseBasicReport? verification;

  /// الخطة (تُمرَّر إلى تحقق الحفظ B59 ليعرف ما حُذف عمداً).
  final BrainRestoreDeletionPlan? plan;

  /// عدد علامات الحزمة التي أُضيفت أو تغيّرت في السجل الحيّ.
  final int mergedTombstones;
  final BrainFoundationProblem? foundationProblem;

  /// بعد فشل: الجلسة الأصلية ما زالت تمر بالتحقق كما سُجّلت.
  final bool? stagedIntact;

  bool get isSuccess =>
      status == BrainRestoreDeletionStatus.applied ||
      status == BrainRestoreDeletionStatus.notNeeded;

  /// عدد الصفوف المحذوفة بالاستعادة.
  int get removedCount => status == BrainRestoreDeletionStatus.applied
      ? (plan?.removedCount ?? 0)
      : 0;

  /// هذه الخطوة لا تفتح قاعدة Live ولا تمسّها، ولا تفعّل شيئاً.
  bool get liveDatabaseModified => false;
  bool get activated => false;
}

/// نتيجة الفحص **القرائي** [BrainRestoreDeletionApplier.checkStaged] (B129C).
enum BrainRestoreDeletionCheckCode {
  /// لا صف في الجلسة تغطيه علامة (من اللقطة المضمَّنة أو السجل الحيّ).
  clean,

  /// ما زال في الجلسة صف تغطيه علامة (حذف سُجّل بعد التطبيق، أو لم يُطبَّق).
  pendingDeletions,

  /// سجل الآثار الحيّ غير مقروء: لا يمكن الجزم، فيُعامل كغير نظيف.
  liveTombstonesUnreadable,

  /// الجلسة أو لقطتها المضمَّنة غير مقروءة.
  unreadable,
}

class BrainRestoreDeletionCheck {
  const BrainRestoreDeletionCheck._(this.code, [this.pendingCount = 0]);

  final BrainRestoreDeletionCheckCode code;

  /// عدد الصفوف المغطاة التي ما زالت في الجلسة (للعرض فقط؛ بلا محتوى).
  final int pendingCount;

  /// لا يصدق إلا عند فحص كامل ناجح بلا صف مغطى. أي شك ← false.
  bool get isClean => code == BrainRestoreDeletionCheckCode.clean;
}

/// خطوة تطبيق الحذف على جلسة المرحلة. انظر تعليق أعلى الملف.
class BrainRestoreDeletionApplier {
  BrainRestoreDeletionApplier({
    required BrainDeletionTombstoneLog liveTombstones,
    StagedDatabaseVerifier verifier = const StagedDatabaseVerifier(),
    BrainRestoreDeletionPlanner planner = const BrainRestoreDeletionPlanner(),
  })  : _live = liveTombstones,
        _verifier = verifier,
        _planner = planner;

  final BrainDeletionTombstoneLog _live;
  final StagedDatabaseVerifier _verifier;
  final BrainRestoreDeletionPlanner _planner;

  String get _sep => Platform.pathSeparator;

  /// اسم نسخة العمل وملحق النسخة الجانبية داخل جلسة المرحلة.
  static const String workFileName = 'brain-restore-purge.sqlite';
  static const String asideSuffix = '.pre-restore-purge';

  /// يطبّق الحذف على [staged]. لا يرمي أبداً. [expectedFoundationSha256]:
  /// بصمة اللقطة في المانيفست إن كانت متاحة للمستدعي.
  Future<BrainRestoreDeletionResult> applyStaged(StagedBackup staged,
      {String? expectedFoundationSha256}) async {
    BrainRestoreDeletionResult fail(BrainRestoreDeletionCode c,
            {bool? intact,
            BrainRestoreDeletionPlan? plan,
            BrainFoundationProblem? problem}) =>
        BrainRestoreDeletionResult._(BrainRestoreDeletionStatus.failed, c,
            staged: staged,
            plan: plan,
            foundationProblem: problem,
            stagedIntact: intact);

    final dir = staged.sessionDirectory;
    final stagedPath = '$dir$_sep$kStagedDatabaseFileName';
    final workPath = '$dir$_sep$workFileName';
    final asidePath = '$stagedPath$asideSuffix';
    final jsonPath = '$dir$_sep$kStagingSessionFileName';
    var workTouched = false;
    var phase = 0; // 1 الأصل جانباً، 2 العمل في مكانه، 3 السجل مكتوب
    String? originalJson;
    BrainRestoreDeletionPlan? plan;

    try {
      // 0. شكل الجلسة (كما في المرقّي B57).
      final dirName =
          dir.split(_sep).where((e) => e.isNotEmpty).lastOrNull ?? '';
      if (!dirName.startsWith(kStagedPrefix) ||
          staged.databasePath != stagedPath ||
          await FileSystemEntity.type(dir, followLinks: false) !=
              FileSystemEntityType.directory) {
        return fail(BrainRestoreDeletionCode.stagedSessionInvalid);
      }

      // 1. الجلسة تمر بالتحقق كما سُجّلت.
      final before = await _verifier.verify(staged);
      if (!before.isBasicVerified) {
        return fail(BrainRestoreDeletionCode.stagedNotEligible);
      }

      // 2. السجل الحيّ (فشل مغلق) ثم الخطة.
      final List<BrainDeletionTombstone> live;
      try {
        live = await _live.all();
      } on BrainDeletionStoreException {
        return fail(BrainRestoreDeletionCode.liveTombstonesUnreadable,
            intact: true);
      }
      try {
        plan = _planner.build(
            databasePath: stagedPath,
            live: live,
            expectedSha256: expectedFoundationSha256);
      } on BrainFoundationFormatException catch (e) {
        return fail(BrainRestoreDeletionCode.foundationRejected,
            intact: true, problem: e.code);
      }

      // 3. لا شيء لتغييره: تُدمج علامات الحزمة فقط ويبقى الباقي كما هو.
      if (!plan.hasEffect) {
        final merged = await _merge(plan);
        if (merged == null) {
          return fail(BrainRestoreDeletionCode.tombstoneMergeFailed,
              intact: true, plan: plan);
        }
        return BrainRestoreDeletionResult._(
            BrainRestoreDeletionStatus.notNeeded, BrainRestoreDeletionCode.none,
            staged: staged,
            verification: before.report,
            plan: plan,
            mergedTombstones: merged);
      }

      // 4. لا بقايا عمل قديمة.
      for (final p in [
        workPath,
        asidePath,
        '$workPath-journal',
        '$workPath-wal',
        '$workPath-shm',
      ]) {
        if (await FileSystemEntity.type(p, followLinks: false) !=
            FileSystemEntityType.notFound) {
          return fail(BrainRestoreDeletionCode.staleWorkFiles, intact: true);
        }
      }
      originalJson = await File(jsonPath).readAsString();

      // 5. نسخة عمل (الملف المجهَّز يُقرأ فقط).
      workTouched = true;
      try {
        await File(stagedPath).copy(workPath);
      } catch (_) {
        await _removeWork(workPath);
        return fail(BrainRestoreDeletionCode.copyFailed,
            intact: await _intact(staged), plan: plan);
      }

      // 6. تطبيق الخطة على نسخة العمل فقط، ثم فحصها.
      final int schemaVersion = before.report!.schemaVersion;
      try {
        final db = sqlite3.open(workPath);
        try {
          plan.applyTo(db, compact: true);
          final integrity = db.select(BackupSql.integrityCheck);
          final ok = integrity.length == 1 &&
              integrity.first.values.first == 'ok';
          final fk = db.select(BackupSql.foreignKeyCheck);
          if (!ok || fk.isNotEmpty || db.userVersion != schemaVersion) {
            db.dispose();
            await _removeWork(workPath);
            return fail(BrainRestoreDeletionCode.integrityFailed,
                intact: await _intact(staged), plan: plan);
          }
        } finally {
          try {
            db.dispose();
          } catch (_) {}
        }
      } catch (_) {
        await _removeWork(workPath);
        return fail(BrainRestoreDeletionCode.applyFailed,
            intact: await _intact(staged), plan: plan);
      }
      for (final p in ['$workPath-journal', '$workPath-wal', '$workPath-shm']) {
        if (await FileSystemEntity.type(p, followLinks: false) !=
            FileSystemEntityType.notFound) {
          await _removeWork(workPath);
          return fail(BrainRestoreDeletionCode.integrityFailed,
              intact: await _intact(staged), plan: plan);
        }
      }

      // 7. العلامات تُدمج في السجل الحيّ قبل التبديل: إضافة آمنة لا تُلغى.
      final merged = await _merge(plan);
      if (merged == null) {
        await _removeWork(workPath);
        return fail(BrainRestoreDeletionCode.tombstoneMergeFailed,
            intact: await _intact(staged), plan: plan);
      }

      final f = File(workPath);
      final size = await f.length();
      final digest = (await sha256.bind(f.openRead()).first).toString();
      final updated = StagedBackup(
        sessionId: staged.sessionId,
        sessionDirectory: staged.sessionDirectory,
        databasePath: stagedPath,
        backupId: staged.backupId,
        brainId: staged.brainId,
        sourceSchemaVersion: staged.sourceSchemaVersion,
        formatVersion: staged.formatVersion,
        databaseSha256: digest,
        databaseSizeBytes: size,
        stagedAt: staged.stagedAt,
      );

      // 8. تبديل داخل جلسة المرحلة، ثم إعادة كتابة سجلها.
      try {
        await File(stagedPath).rename(asidePath);
        phase = 1;
        await File(workPath).rename(stagedPath);
        phase = 2;
        workTouched = false;
        if (!await _writeText(jsonPath, jsonEncode(updated.toJson()))) {
          throw const FormatException();
        }
        phase = 3;
      } catch (_) {
        await _undo(stagedPath, asidePath, jsonPath, originalJson, phase);
        await _removeWork(workPath);
        return fail(BrainRestoreDeletionCode.swapFailed,
            intact: await _intact(staged),
            plan: plan);
      }

      // 9. تحقق مستقل؛ أي فشل يتراجع عن التبديل كله.
      final after = await _verifier.verify(updated);
      if (!after.isBasicVerified) {
        await _undo(stagedPath, asidePath, jsonPath, originalJson, phase);
        return fail(BrainRestoreDeletionCode.verificationFailed,
            intact: await _intact(staged), plan: plan);
      }
      final residual = _residualCheck(updated, live, plan);
      if (residual != null) {
        await _undo(stagedPath, asidePath, jsonPath, originalJson, phase);
        return fail(residual, intact: await _intact(staged), plan: plan);
      }
      // نجاح: الآن فقط تُحذف النسخة الجانبية للملف القديم.
      try {
        await File(asidePath).delete();
      } catch (_) {}
      return BrainRestoreDeletionResult._(
          BrainRestoreDeletionStatus.applied, BrainRestoreDeletionCode.none,
          staged: updated,
          verification: after.report,
          plan: plan,
          mergedTombstones: merged);
    } catch (_) {
      if (workTouched) await _removeWork(workPath);
      if (phase > 0 && originalJson != null) {
        await _undo(stagedPath, asidePath, jsonPath, originalJson, phase);
      }
      return fail(BrainRestoreDeletionCode.internalError, plan: plan);
    }
  }

  /// فحص **قرائي فقط** (B129C): هل في جلسة المرحلة صف تغطيه علامة حذف نهائي
  /// الآن (علامات اللقطة المضمَّنة ∪ السجل الحيّ)؟ لا يكتب شيئاً ولا يدمج ولا
  /// يفتح Live، ولا يرمي أبداً. يستعمله مسار الفحص المسبق لرفض جلسة لم يُطبَّق
  /// عليها الحذف، أو سُجّل بعد تطبيقه حذف جديد؛ فالنتيجة تصدق من القاعدة
  /// الحالية على القرص لا من سجل مسجَّل سابقاً. فشل قراءة السجل ← ليست نظيفة.
  Future<BrainRestoreDeletionCheck> checkStaged(StagedBackup staged) async {
    try {
      final List<BrainDeletionTombstone> live;
      try {
        live = await _live.all();
      } on BrainDeletionStoreException {
        return const BrainRestoreDeletionCheck._(
            BrainRestoreDeletionCheckCode.liveTombstonesUnreadable);
      }
      final plan = _planner.build(databasePath: staged.databasePath, live: live);
      return plan.removedCount == 0
          ? const BrainRestoreDeletionCheck._(
              BrainRestoreDeletionCheckCode.clean)
          : BrainRestoreDeletionCheck._(
              BrainRestoreDeletionCheckCode.pendingDeletions,
              plan.removedCount);
    } catch (_) {
      return const BrainRestoreDeletionCheck._(
          BrainRestoreDeletionCheckCode.unreadable);
    }
  }

  /// (ب) و(ج): لا صف مغطى بقي، والأعداد = قبل − المحذوف.
  BrainRestoreDeletionCode? _residualCheck(StagedBackup updated,
      List<BrainDeletionTombstone> live, BrainRestoreDeletionPlan plan) {
    try {
      // اللقطة المضمَّنة أُعيدت كتابتها: بصمة المانيفست لم تعد تنطبق عليها.
      final again = _planner.build(
          databasePath: updated.databasePath, live: live);
      if (again.removedCount != 0) {
        return BrainRestoreDeletionCode.residualDeletedItems;
      }
      // (ج) عدد كل جدول بعد = قبل − المحذوف بالضبط.
      for (final e in plan.tableCounts.entries) {
        final expected = e.value - (plan.removedIds[e.key]?.length ?? 0);
        if (again.tableCounts[e.key] != expected) {
          return BrainRestoreDeletionCode.countMismatch;
        }
      }
      final db = sqlite3.open(updated.databasePath, mode: OpenMode.readOnly);
      try {
        // لا صف محذوف بقي بمعرّفه (الأعداد تُقارَن لاحقاً في تحقق الحفظ B59
        // بالأصل المتوقَّع = الأصل ناقص المحذوف).
        for (final e in plan.removedIds.entries) {
          if (db.select(BrainRestoreSql.tableExists, [e.key]).isEmpty) continue;
          for (final id in e.value) {
            final r = db.select('SELECT 1 FROM "${e.key}" WHERE id = ?', [id]);
            if (r.isNotEmpty) return BrainRestoreDeletionCode.residualDeletedItems;
          }
        }
      } finally {
        db.dispose();
      }
      return null;
    } on BrainFoundationFormatException {
      return BrainRestoreDeletionCode.foundationRejected;
    } catch (_) {
      return BrainRestoreDeletionCode.countMismatch;
    }
  }

  /// يدمج علامات الحزمة؛ null عند فشل السجل (لا كتابة جزئية).
  Future<int?> _merge(BrainRestoreDeletionPlan plan) async {
    try {
      return await _live.mergeImported(plan.archiveTombstones);
    } on BrainDeletionStoreException {
      return null;
    }
  }

  Future<void> _undo(String stagedPath, String asidePath, String jsonPath,
      String? originalJson, int phase) async {
    try {
      if (phase >= 2) {
        try {
          if (await FileSystemEntity.type(stagedPath, followLinks: false) ==
              FileSystemEntityType.file) {
            await File(stagedPath).delete();
          }
        } catch (_) {}
      }
      if (phase >= 1 &&
          await FileSystemEntity.type(asidePath, followLinks: false) ==
              FileSystemEntityType.file) {
        await File(asidePath).rename(stagedPath);
      }
      if (phase >= 3 && originalJson != null) {
        await _writeText(jsonPath, originalJson);
      }
    } catch (_) {}
  }

  Future<bool> _intact(StagedBackup original) async {
    try {
      return (await _verifier.verify(original)).isBasicVerified;
    } catch (_) {
      return false;
    }
  }

  Future<void> _removeWork(String workPath) async {
    for (final p in [
      workPath,
      '$workPath-journal',
      '$workPath-wal',
      '$workPath-shm'
    ]) {
      try {
        if (await FileSystemEntity.type(p, followLinks: false) ==
            FileSystemEntityType.file) {
          await File(p).delete();
        }
      } catch (_) {}
    }
  }

  Future<bool> _writeText(String path, String text) async {
    final tmp = File('$path.tmp');
    try {
      if (await FileSystemEntity.type(tmp.path, followLinks: false) ==
          FileSystemEntityType.file) {
        await tmp.delete();
      }
      await tmp.writeAsString(text, flush: true);
      await tmp.rename(path);
      return true;
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      return false;
    }
  }
}

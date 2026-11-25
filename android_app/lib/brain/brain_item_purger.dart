import 'brain_database.dart';
import 'brain_experience.dart';
import 'brain_knowledge.dart';
import 'brain_memory.dart';
import 'brain_migration.dart';
import 'brain_skill.dart';
import 'brain_storage.dart';
import 'experience_exceptions.dart';
import 'experience_repository.dart';
import 'knowledge_exceptions.dart';
import 'knowledge_repository.dart';
import 'memory_exceptions.dart';
import 'memory_repository.dart';
import 'skill_exceptions.dart';
import 'skill_repository.dart';

/// الحذف النهائي لمعلومات العقل (B121).
///
/// المبدأ: لا يوجد هنا نظام حذف أو تخزين جديد. الحذف الفعلي يتم دائماً عبر
/// `delete(confirm: true, detachLinks: true)` في المستودعات الأربعة الموجودة
/// (التي تحذف الصف من قاعدة العقل نفسها وتتحقق من اختفائه)، فوق الاتصال
/// المشترك في [BrainStorage]. هذه الخدمة تضيف فقط ما كان ناقصاً حول ذلك:
///  * خطة معاينة قبل التأكيد (الروابط والمشتقات والمانع إن وُجد)،
///  * رفض الحذف عند ارتباط المعلومة بمهمة قيد التنفيذ (سلامة العملية أولاً)،
///  * تهيئة الحالة التي تشترطها المستودعات (أرشفة أو خفض حالة محمية)
///    مع التراجع عنها إن فشل الحذف نفسه،
///  * معالجة المشتقات والمراجع المعلّقة في المعلومات الأخرى،
///  * مسح بقايا المحتوى من ملف القاعدة (`secure_delete` ثم checkpoint للـWAL)
///    حتى لا تحمله نسخة احتياطية مستقبلية،
///  * إبلاغ كاشفي الذاكرة المؤقتة (مثل `BrainSearchService.clearCache`).
///
/// الأنواع المدعومة هي الأنواع الأربعة التي لها مستودع في قاعدة العقل المحلية.
/// أي نوع آخر (ذكريات الخادم عبر مساره الخاص، سجل التعلم، الإعدادات) لا
/// يمرّ من هنا ولا يُعرض له زر «حذف نهائي» من هذه الخدمة.

/// أنواع المعلومات التي تدعم الحذف النهائي الآمن.
enum BrainPurgeKind {
  memory,
  knowledge,
  experience,
  skill,
}

/// سبب رفض عملية الحذف النهائي.
enum BrainPurgeRefusal {
  /// لم يُؤكَّد الحذف.
  notConfirmed,

  /// المعلومة غير موجودة.
  notFound,

  /// مرتبطة بعملية تنفيذ نشطة.
  activeExecution,
}

/// رُفض الحذف قبل أي كتابة؛ لم يُحذف شيء. [message] نص عربي للمستخدم.
class BrainPurgeRefusedException extends BrainStorageException {
  BrainPurgeRefusedException(this.refusal, String message) : super(message);
  final BrainPurgeRefusal refusal;
}

/// حُذف جزء من العناصر ثم فشل عنصر لاحق. المحذوف لا يُسترجع، والعنصر الفاشل
/// أُعيدت حالته السابقة. [purged] بصيغة `النوع:المعرّف`.
class BrainPurgeIncompleteException extends BrainStorageException {
  BrainPurgeIncompleteException(this.purged, this.failed, this.cause)
      : super('اكتمل حذف ${purged.length} عنصراً ثم تعذّر حذف $failed: $cause. '
            'ما حُذف لا يمكن التراجع عنه.');
  final List<String> purged;
  final String failed;
  final Object cause;
}

/// معاينة ما سيحدث قبل تأكيد المستخدم. لا تكتب شيئاً.
class BrainPurgePlan {
  const BrainPurgePlan({
    required this.kind,
    required this.id,
    required this.title,
    required this.linkCount,
    required this.derivedKnowledgeIds,
    required this.derivedSkillIds,
    required this.blockedReason,
    required this.derivedBlockedReason,
    required this.needsStatusChange,
  });

  final BrainPurgeKind kind;
  final String id;

  /// عنوان قصير للعرض في نافذة التأكيد.
  final String title;

  /// عدد صفوف الربط التي ستُزال (الصفوف فقط، لا المعلومات المرتبطة).
  final int linkCount;

  /// معرفة ومهارات اشتُقّت من هذه التجربة (تجارب فقط).
  final List<String> derivedKnowledgeIds;
  final List<String> derivedSkillIds;

  /// إن لم تكن null فالحذف ممنوع الآن وهذا سببه بالعربية.
  final String? blockedReason;

  /// إن لم تكن null فحذف المشتقات معها ممنوع الآن وهذا سببه.
  final String? derivedBlockedReason;

  /// هل ستُؤرشف المعلومة أو تُخفض حالتها مؤقتاً ليقبلها المستودع؟
  final bool needsStatusChange;

  bool get isBlocked => blockedReason != null;
  bool get hasDerived =>
      derivedKnowledgeIds.isNotEmpty || derivedSkillIds.isNotEmpty;
  int get derivedCount => derivedKnowledgeIds.length + derivedSkillIds.length;
}

/// نتيجة حذف نهائي ناجح.
class BrainPurgeResult {
  const BrainPurgeResult({
    required this.kind,
    required this.id,
    required this.removedLinks,
    required this.purgedItems,
    required this.cleanedReferences,
    required this.referenceCleanupError,
  });

  final BrainPurgeKind kind;
  final String id;

  /// صفوف الربط المزالة (للعناصر المحذوفة كلها).
  final int removedLinks;

  /// كل العناصر المحذوفة بصيغة `النوع:المعرّف` (تشمل المشتقات إن طُلبت).
  final List<String> purgedItems;

  /// عدد المراجع المعلّقة التي نُظّفت في معلومات أخرى باقية.
  final int cleanedReferences;

  /// إن تعذّر تنظيف المراجع بعد نجاح الحذف: نص الخطأ، وإلا null.
  final String? referenceCleanupError;
}

/// فحص خارجي اختياري لتنفيذ نشط لا تعرفه قاعدة العقل (مثل تنفيذ مهارة على
/// الخادم أو عملية نسخ/استعادة جارية). تعيد سبباً بالعربية إن كان الحذف
/// ممنوعاً، أو null إن لم يوجد مانع.
typedef BrainActiveExecutionProbe = Future<String?> Function(
    BrainPurgeKind kind, String id);

/// ينفّذ الحذف النهائي فوق المستودعات الحالية. لا ينشئ قاعدة أو جدولاً أو
/// مستودعاً، والأخطاء الفعلية تُرمى للواجهة ولا تُبتلع.
class BrainItemPurger {
  BrainItemPurger({
    required BrainStorage storage,
    BrainActiveExecutionProbe? executionProbe,
    List<void Function()> onDataChanged = const [],
  })  : _storage = storage,
        _probe = executionProbe,
        _onDataChanged = onDataChanged;

  final BrainStorage _storage;
  final BrainActiveExecutionProbe? _probe;

  /// مستمعون يُستدعون بعد أي حذف ناجح لمسح الذاكرة المؤقتة المتأثرة
  /// (مثل `searchService.clearCache`).
  final List<void Function()> _onDataChanged;

  /// الأنواع المدعومة؛ الواجهة لا تعرض زر «حذف نهائي» إلا لها.
  static const Set<BrainPurgeKind> supportedKinds = {
    BrainPurgeKind.memory,
    BrainPurgeKind.knowledge,
    BrainPurgeKind.experience,
    BrainPurgeKind.skill,
  };

  /// حالة المهمة التي تعني تنفيذاً نشطاً (قيد من مخطط `tasks`).
  static const String activeTaskStatus = 'in_progress';

  Future<BrainDatabase> _ready() async {
    final status = await _storage.initialize();
    if (!status.isInitialized) {
      throw status.error ?? BrainStorageNotReadyException(status.state);
    }
    return _storage.database;
  }

  // =======================================================================
  // المعاينة
  // =======================================================================

  /// يبني خطة الحذف دون أي كتابة. ترمي [BrainPurgeRefusedException] بسبب
  /// [BrainPurgeRefusal.notFound] إن لم توجد المعلومة.
  Future<BrainPurgePlan> plan(BrainPurgeKind kind, String id) async {
    final db = await _ready();
    return _plan(db, kind, id.trim());
  }

  Future<BrainPurgePlan> _plan(
      BrainDatabase db, BrainPurgeKind kind, String id) async {
    final title = _titleOf(db, kind, id);
    final raw = db.raw;
    final derivedKnowledge = kind == BrainPurgeKind.experience
        ? _ids(raw.select(_sqlDerivedKnowledge, [id]))
        : const <String>[];
    final derivedSkills = kind == BrainPurgeKind.experience
        ? _ids(raw.select(_sqlDerivedSkills, [id]))
        : const <String>[];

    final blocked = await _blockedReason(db, kind, id);

    String? derivedBlocked;
    for (final k in derivedKnowledge) {
      derivedBlocked ??= await _blockedReason(db, BrainPurgeKind.knowledge, k);
    }
    for (final s in derivedSkills) {
      derivedBlocked ??= await _blockedReason(db, BrainPurgeKind.skill, s);
    }

    return BrainPurgePlan(
      kind: kind,
      id: id,
      title: title,
      linkCount: _linkCount(db, kind, id),
      derivedKnowledgeIds: derivedKnowledge,
      derivedSkillIds: derivedSkills,
      blockedReason: blocked,
      derivedBlockedReason: derivedBlocked,
      needsStatusChange: _needsStatusChange(db, kind, id),
    );
  }

  // =======================================================================
  // التنفيذ
  // =======================================================================

  /// يحذف المعلومة نهائياً من قاعدة العقل. [confirm] يجب أن تكون true بعد
  /// تأكيد المستخدم. إن كانت [includeDerived] صحيحة تُحذف معها المعرفة
  /// والمهارات المشتقة من التجربة؛ وإلا تبقى ويُنظَّف مرجعها المعلّق فقط.
  ///
  /// يُرفض كل شيء قبل أي كتابة إن كانت المعلومة (أو مشتقاتها المطلوبة)
  /// مرتبطة بمهمة قيد التنفيذ.
  Future<BrainPurgeResult> purge(
    BrainPurgeKind kind,
    String id, {
    required bool confirm,
    bool includeDerived = false,
  }) async {
    if (!confirm) {
      throw BrainPurgeRefusedException(BrainPurgeRefusal.notConfirmed,
          'لم يُؤكَّد الحذف النهائي؛ لم يُحذف شيء.');
    }
    final db = await _ready();
    final cleanId = id.trim();
    final plan = await _plan(db, kind, cleanId);
    if (plan.blockedReason != null) {
      throw BrainPurgeRefusedException(
          BrainPurgeRefusal.activeExecution, plan.blockedReason!);
    }
    if (includeDerived && plan.derivedBlockedReason != null) {
      throw BrainPurgeRefusedException(
          BrainPurgeRefusal.activeExecution, plan.derivedBlockedReason!);
    }

    // مسح محتوى المحذوف من صفحات الملف نفسها (إعداد على مستوى الاتصال، خارج
    // أي معاملة).
    final raw = db.raw;
    raw.execute('PRAGMA secure_delete = ON');

    // المشتقات أولاً ثم المعلومة الأصلية.
    final targets = <_PurgeTarget>[
      if (includeDerived)
        for (final k in plan.derivedKnowledgeIds)
          _PurgeTarget(BrainPurgeKind.knowledge, k),
      if (includeDerived)
        for (final s in plan.derivedSkillIds)
          _PurgeTarget(BrainPurgeKind.skill, s),
      _PurgeTarget(kind, cleanId),
    ];

    final purged = <String>[];
    var removedLinks = 0;
    for (final t in targets) {
      final undo = _prepare(db, t);
      try {
        removedLinks += _hardDelete(db, t);
        purged.add('${t.kind.name}:${t.id}');
      } catch (e) {
        undo();
        if (purged.isEmpty) rethrow;
        _notify();
        throw BrainPurgeIncompleteException(
            List<String>.unmodifiable(purged), '${t.kind.name}:${t.id}', e);
      }
    }

    // معالجة المراجع المعلّقة في المعلومات الباقية (تحتوي معرّفات فقط).
    var cleaned = 0;
    String? cleanupError;
    try {
      cleaned = _cleanDanglingReferences(db, kind, cleanId, purged);
    } catch (e) {
      cleanupError = '$e';
    }

    // نقل ما في WAL إلى الملف الرئيسي وتقصيره، فلا يبقى محتوى محذوف في أي
    // ملف يُنسخ لاحقاً. الخطأ هنا يُبلَّغ ولا يُخفى.
    raw.execute('PRAGMA wal_checkpoint(TRUNCATE)');

    _notify();
    return BrainPurgeResult(
      kind: kind,
      id: cleanId,
      removedLinks: removedLinks,
      purgedItems: List<String>.unmodifiable(purged),
      cleanedReferences: cleaned,
      referenceCleanupError: cleanupError,
    );
  }

  void _notify() {
    for (final f in _onDataChanged) {
      f();
    }
  }

  // =======================================================================
  // الحذف عبر المستودعات الحالية
  // =======================================================================

  /// هل تحتاج الحالة تهيئة ليقبل المستودع الحذف؟
  bool _needsStatusChange(BrainDatabase db, BrainPurgeKind kind, String id) {
    switch (kind) {
      case BrainPurgeKind.memory:
        return MemoryRepository(db).getRequired(id).status !=
            MemoryStatus.archived;
      case BrainPurgeKind.knowledge:
        return KnowledgeRepository(db).getRequired(id).status !=
            KnowledgeStatus.archived;
      case BrainPurgeKind.experience:
        return ExperienceRepository(db).getRequired(id).status.isProtected;
      case BrainPurgeKind.skill:
        return SkillRepository(db).getRequired(id).status !=
            SkillStatus.archived;
    }
  }

  /// يهيّئ الحالة التي تشترطها قواعد الحذف في المستودع (أرشفة أو خفض حالة
  /// محمية) ويعيد دالة تراجع تعيد الحالة السابقة إن فشل الحذف.
  void Function() _prepare(BrainDatabase db, _PurgeTarget t) {
    switch (t.kind) {
      case BrainPurgeKind.memory:
        {
          final repo = MemoryRepository(db);
          if (repo.getRequired(t.id).status == MemoryStatus.archived) {
            return () {};
          }
          repo.archive(t.id);
          return () => _tryUndo(() => repo.restore(t.id));
        }
      case BrainPurgeKind.knowledge:
        {
          final repo = KnowledgeRepository(db);
          if (repo.getRequired(t.id).status == KnowledgeStatus.archived) {
            return () {};
          }
          repo.archive(t.id);
          return () => _tryUndo(() => repo.restore(t.id));
        }
      case BrainPurgeKind.experience:
        {
          final repo = ExperienceRepository(db);
          final previous = repo.getRequired(t.id).status;
          if (!previous.isProtected) return () {};
          repo.update(t.id, status: ExperienceStatus.proposed);
          return () => _tryUndo(() => repo.update(t.id, status: previous));
        }
      case BrainPurgeKind.skill:
        {
          final repo = SkillRepository(db);
          if (repo.getRequired(t.id).status == SkillStatus.archived) {
            return () {};
          }
          repo.update(t.id, status: SkillStatus.archived);
          return () => _tryUndo(
              () => repo.update(t.id, status: SkillStatus.active));
        }
    }
  }

  /// التراجع عن التهيئة محاولة أفضل جهد؛ الخطأ الأصلي هو ما يُبلَّغ.
  void _tryUndo(void Function() action) {
    try {
      action();
    } catch (_) {
      // الخطأ الأصلي للحذف هو المهم للمستخدم.
    }
  }

  /// الحذف الفعلي عبر المستودع الحالي (يحذف صفوف الربط فقط دون المعلومات
  /// المرتبطة، ويتحقق من اختفاء الصف). يعيد عدد الروابط المزالة.
  int _hardDelete(BrainDatabase db, _PurgeTarget t) {
    switch (t.kind) {
      case BrainPurgeKind.memory:
        return MemoryRepository(db)
            .delete(t.id, confirm: true, detachLinks: true);
      case BrainPurgeKind.knowledge:
        return KnowledgeRepository(db)
            .delete(t.id, confirm: true, detachLinks: true);
      case BrainPurgeKind.experience:
        return ExperienceRepository(db)
            .delete(t.id, confirm: true, detachLinks: true);
      case BrainPurgeKind.skill:
        return SkillRepository(db)
            .delete(t.id, confirm: true, detachLinks: true);
    }
  }

  // =======================================================================
  // المشتقات والمراجع المعلّقة
  // =======================================================================

  /// ينظّف المراجع إلى المحذوف داخل metadata معلومات أخرى باقية:
  ///  * بعد حذف تجربة: يُزال `origin.experienceId` من معرفتها ومهاراتها
  ///    الباقية ويُكتب `origin.removed = true` بدلاً منه؛
  ///  * بعد حذف معرفة: يُزال معرّفها من `learning.lessonKnowledgeIds` في
  ///    التجارب الباقية.
  /// الذكريات والمهارات لا يشير إليها أحد في metadata. تعيد عدد الصفوف المعدّلة.
  int _cleanDanglingReferences(
    BrainDatabase db,
    BrainPurgeKind kind,
    String id,
    List<String> purged,
  ) {
    final raw = db.raw;
    var cleaned = 0;
    final gone = purged.toSet();

    // مرجع أي معرفة/مهارة/تجربة حُذفت (بما فيها المشتقات المحذوفة معها).
    final goneExperienceIds = <String>{
      for (final p in gone)
        if (p.startsWith('experience:')) p.substring('experience:'.length),
    };
    final goneKnowledgeIds = <String>{
      for (final p in gone)
        if (p.startsWith('knowledge:')) p.substring('knowledge:'.length),
    };

    for (final expId in goneExperienceIds) {
      final knowledge = KnowledgeRepository(db);
      for (final kid in _ids(raw.select(_sqlDerivedKnowledge, [expId]))) {
        final k = knowledge.getRequired(kid);
        knowledge.update(kid,
            metadata: _originWithoutExperience(k.metadata),
            expectedUpdatedAt: k.updatedAt);
        cleaned++;
      }
      final skills = SkillRepository(db);
      for (final sid in _ids(raw.select(_sqlDerivedSkills, [expId]))) {
        final s = skills.getRequired(sid);
        skills.update(sid,
            metadata: _originWithoutExperience(s.metadata),
            expectedUpdatedAt: s.updatedAt);
        cleaned++;
      }
    }

    for (final kid in goneKnowledgeIds) {
      final experiences = ExperienceRepository(db);
      for (final eid in _ids(raw.select(_sqlExperiencesListing, [kid]))) {
        final e = experiences.getRequired(eid);
        final learning = e.metadata['learning'];
        if (learning is! Map) continue;
        final list = learning['lessonKnowledgeIds'];
        if (list is! List) continue;
        final kept = <dynamic>[
          for (final v in list)
            if (v.toString() != kid) v,
        ];
        final newLearning = Map<String, dynamic>.from(learning);
        newLearning['lessonKnowledgeIds'] = kept;
        final meta = Map<String, dynamic>.from(e.metadata);
        meta['learning'] = newLearning;
        experiences.update(eid, metadata: meta, expectedUpdatedAt: e.updatedAt);
        cleaned++;
      }
    }
    return cleaned;
  }

  Map<String, dynamic> _originWithoutExperience(Map<String, dynamic> metadata) {
    final meta = Map<String, dynamic>.from(metadata);
    final origin = meta['origin'];
    if (origin is Map) {
      final o = Map<String, dynamic>.from(origin);
      o.remove('experienceId');
      o.remove('taskId');
      o['removed'] = true;
      meta['origin'] = o;
    }
    return meta;
  }

  // =======================================================================
  // سلامة العمليات النشطة
  // =======================================================================

  /// سبب المنع (بالعربية) إن كانت المعلومة مرتبطة بمهمة قيد التنفيذ، أو
  /// إن أبلغ الفحص الخارجي بتنفيذ نشط؛ وإلا null.
  Future<String?> _blockedReason(
      BrainDatabase db, BrainPurgeKind kind, String id) async {
    final titles = _activeTaskTitles(db, kind, id);
    if (titles.isNotEmpty) {
      return 'هذه المعلومة مرتبطة بمهمة قيد التنفيذ الآن '
          '(${titles.join('، ')}). أنهِ المهمة أو ألغِها أولاً ثم أعد '
          'المحاولة؛ لم يُحذف شيء.';
    }
    final probe = _probe;
    if (probe != null) {
      final external = await probe(kind, id);
      if (external != null && external.trim().isNotEmpty) return external;
    }
    return null;
  }

  /// عناوين المهام قيد التنفيذ المرتبطة بالمعلومة عبر التجارب (مباشرة أو عبر
  /// المهارات والمعرفة المشتقة). الذكرى لا ترتبط بمهمة في المخطط، فلا مانع
  /// لها من القاعدة (يبقى الفحص الخارجي الاختياري).
  List<String> _activeTaskTitles(
      BrainDatabase db, BrainPurgeKind kind, String id) {
    final experienceIds = _relatedExperienceIds(db, kind, id);
    if (experienceIds.isEmpty) return const [];
    final marks = List.filled(experienceIds.length, '?').join(', ');
    final rows = db.raw.select(
      'SELECT DISTINCT t.title AS v FROM experiences e '
      'JOIN tasks t ON t.id = e.task_id '
      "WHERE t.status = '$activeTaskStatus' AND e.id IN ($marks)",
      experienceIds.toList(growable: false),
    );
    return [for (final r in rows) r['v'] as String];
  }

  /// معرّفات التجارب التي تستند إليها المعلومة أو تشتقّ منها.
  Set<String> _relatedExperienceIds(
      BrainDatabase db, BrainPurgeKind kind, String id) {
    final raw = db.raw;
    final out = <String>{};

    void addColumn(String sql, List<Object?> args) {
      for (final r in raw.select(sql, args)) {
        final v = r['v'];
        if (v is String && v.isNotEmpty) out.add(v);
      }
    }

    void addSkill(String skillId) {
      addColumn(
          'SELECT experience_id AS v FROM skill_experiences WHERE skill_id = ?',
          [skillId]);
      addColumn(_sqlSkillOrigin, [skillId]);
    }

    switch (kind) {
      case BrainPurgeKind.memory:
        break;
      case BrainPurgeKind.experience:
        out.add(id);
        break;
      case BrainPurgeKind.skill:
        addSkill(id);
        break;
      case BrainPurgeKind.knowledge:
        addColumn(_sqlExperiencesListing, [id]);
        addColumn(_sqlKnowledgeOrigin, [id]);
        final skillIds = <String>[];
        for (final r in raw.select(
            'SELECT skill_id AS v FROM skill_knowledge WHERE knowledge_id = ?',
            [id])) {
          final v = r['v'];
          if (v is String) skillIds.add(v);
        }
        skillIds.forEach(addSkill);
        break;
    }
    return out;
  }

  // =======================================================================
  // استعلامات القراءة المساعدة
  // =======================================================================

  /// معرفة اشتُقّت من تجربة (علامة `origin.experienceId` التي يكتبها محرك التعلم).
  static const String _sqlDerivedKnowledge = r'''
SELECT id AS v FROM knowledge
WHERE json_extract(metadata, '$.origin.experienceId') = ?''';

  /// مهارات اشتُقّت من تجربة (العلامة نفسها التي يكتبها SkillsEngine).
  static const String _sqlDerivedSkills = r'''
SELECT id AS v FROM skills
WHERE json_extract(metadata, '$.origin.experienceId') = ?''';

  /// التجارب التي تسرد المعرفة في `learning.lessonKnowledgeIds`.
  static const String _sqlExperiencesListing = r'''
SELECT e.id AS v FROM experiences e,
     json_each(json_extract(e.metadata, '$.learning.lessonKnowledgeIds')) j
WHERE j.value = ?''';

  static const String _sqlSkillOrigin = r'''
SELECT json_extract(metadata, '$.origin.experienceId') AS v
FROM skills WHERE id = ?''';

  static const String _sqlKnowledgeOrigin = r'''
SELECT json_extract(metadata, '$.origin.experienceId') AS v
FROM knowledge WHERE id = ?''';

  List<String> _ids(Iterable<dynamic> rows) => [
        for (final r in rows)
          if (r['v'] is String) r['v'] as String,
      ];

  /// عدد صفوف الربط التي سيزيلها الحذف (الصفوف فقط).
  int _linkCount(BrainDatabase db, BrainPurgeKind kind, String id) {
    int count(String sql) => db.raw.select(sql, [id]).first['c'] as int;
    switch (kind) {
      case BrainPurgeKind.memory:
        return count(
            'SELECT COUNT(*) AS c FROM knowledge_memories WHERE memory_id = ?');
      case BrainPurgeKind.knowledge:
        return count('SELECT COUNT(*) AS c FROM knowledge_memories '
                'WHERE knowledge_id = ?') +
            count('SELECT COUNT(*) AS c FROM skill_knowledge '
                'WHERE knowledge_id = ?');
      case BrainPurgeKind.experience:
        return count('SELECT COUNT(*) AS c FROM skill_experiences '
            'WHERE experience_id = ?');
      case BrainPurgeKind.skill:
        return count(
                'SELECT COUNT(*) AS c FROM skill_knowledge WHERE skill_id = ?') +
            count('SELECT COUNT(*) AS c FROM skill_experiences '
                'WHERE skill_id = ?');
    }
  }

  /// عنوان قصير للعرض؛ يرمي [BrainPurgeRefusal.notFound] إن لم توجد المعلومة.
  String _titleOf(BrainDatabase db, BrainPurgeKind kind, String id) {
    try {
      switch (kind) {
        case BrainPurgeKind.memory:
          return _short(MemoryRepository(db).getRequired(id).content);
        case BrainPurgeKind.knowledge:
          return _short(KnowledgeRepository(db).getRequired(id).title);
        case BrainPurgeKind.experience:
          return _short(ExperienceRepository(db).getRequired(id).title);
        case BrainPurgeKind.skill:
          return _short(SkillRepository(db).getRequired(id).name);
      }
    } on MemoryNotFoundException {
      throw _notFound();
    } on KnowledgeNotFoundException {
      throw _notFound();
    } on ExperienceNotFoundException {
      throw _notFound();
    } on SkillNotFoundException {
      throw _notFound();
    }
  }

  BrainPurgeRefusedException _notFound() => BrainPurgeRefusedException(
      BrainPurgeRefusal.notFound, 'المعلومة غير موجودة (ربما حُذفت من قبل).');

  static String _short(String text) {
    final t = text.trim().replaceAll(RegExp(r'\s+'), ' ');
    final runes = t.runes.toList();
    if (runes.length <= 60) return t;
    return '${String.fromCharCodes(runes.take(60))}…';
  }
}

class _PurgeTarget {
  const _PurgeTarget(this.kind, this.id);
  final BrainPurgeKind kind;
  final String id;
}

import 'brain_experience.dart';
import 'brain_knowledge.dart';
import 'brain_skill.dart';
import 'brain_storage.dart';
import 'experience_learning.dart' show ExperienceLearningEngine;
import 'experience_repository.dart';
import 'extraction_conflicts.dart';
import 'knowledge_repository.dart';
import 'skill_repository.dart';

/// أنواع أحداث التعلم التي يميّز بينها «سجل التعلم».
enum LearningEventKind {
  /// معلومة جديدة: صف معرفة أُنشئ.
  newInfo,

  /// تصحيح معرفة: تعارض سجّله الاستخلاص مع معرفة محفوظة وقبله المستخدم.
  correction,

  /// تجربة: صف تجارب أُنشئ.
  experience,

  /// مهارة جديدة: صف مهارات أُنشئ.
  newSkill,

  /// تحديث مهارة: تغيّر صف المهارة بعد إنشائه.
  skillUpdate,
}

/// حدث تعلّم واحد مشتق من صف حقيقي موجود في قاعدة العقل.
///
/// لا يوجد جدول أو سجل أحداث مستقل: كل حدث يُبنى من أعمدة
/// `created_at` / `updated_at` أو من سجل تعارضات الاستخلاص المخزّن أصلاً في
/// `metadata`، وتاريخه هو التاريخ المخزّن كما هو دون توليد أو تقدير.
class LearningEvent {
  const LearningEvent({
    required this.id,
    required this.kind,
    required this.title,
    required this.type,
    required this.sourceKey,
    required this.at,
    this.detail,
    this.resultKey,
  });

  /// معرّف ثابت للعرض: النوع + معرّف الصف (+ معرّف التعارض).
  final String id;
  final LearningEventKind kind;

  /// ما تعلّمه الوكيل: عنوان المعلومة أو التجربة أو المهارة.
  final String title;

  /// نوع الصف كما هو مخزّن (مثل note أو lesson أو task_run أو procedure).
  final String type;

  /// مصدر الصف كما هو مخزّن: user / extracted / import / system.
  final String sourceKey;

  /// تاريخ التعلّم (UTC) كما هو مخزّن.
  final DateTime at;

  /// تفصيل نصي اختياري (نص المعلومة أو نص المعلومة المتعارضة المقبولة).
  final String? detail;

  /// النتيجة إن توفرت: success / partial / failure للتجارب،
  /// و accepted لتصحيح معرفة قبله المستخدم.
  final String? resultKey;
}

/// نتيجة قراءة واحدة: الأحداث (الأحدث أولاً) وهل قُصّت بسبب حدّ القراءة.
class LearningLogSnapshot {
  const LearningLogSnapshot({required this.events, required this.truncated});

  final List<LearningEvent> events;

  /// صحيح إن وُجد في أحد المصادر صفوف أكثر مما قُرئ (الأقدم غير معروض).
  final bool truncated;
}

/// يقرأ سجل التعلم من المستودعات الموجودة فقط ([KnowledgeRepository] و
/// [ExperienceRepository] و[SkillRepository]) فوق قاعدة العقل المشتركة.
/// للقراءة فقط: لا كتابة ولا جدول جديد ولا نظام تعلم جديد.
class LearningLogReader {
  LearningLogReader({required BrainStorage storage}) : _storage = storage;

  final BrainStorage _storage;

  /// أقصى عدد صفوف يُقرأ من كل مصدر (أحدثها تعديلاً).
  static const int perSourceLimit = 500;

  /// يجمع الأحداث من المصادر الثلاثة مرتبةً من الأحدث إلى الأقدم.
  ///
  /// ترمي الخطأ الفعلي إن تعذّر فتح قاعدة العقل.
  Future<LearningLogSnapshot> load() async {
    final status = await _storage.initialize();
    if (!status.isInitialized) {
      throw status.error ?? BrainStorageNotReadyException(status.state);
    }
    final db = _storage.database;
    final knowledge = KnowledgeRepository(db);
    final experiences = ExperienceRepository(db);
    final skills = SkillRepository(db);

    final knowledgeRows = knowledge.list(limit: perSourceLimit);
    final experienceRows = experiences.list(limit: perSourceLimit);
    final skillRows = skills.list(limit: perSourceLimit);

    final truncated = knowledge.count() > knowledgeRows.length ||
        experiences.count() > experienceRows.length ||
        skills.count() > skillRows.length;

    return LearningLogSnapshot(
      events: buildEvents(
        knowledge: knowledgeRows,
        experiences: experienceRows,
        skills: skillRows,
      ),
      truncated: truncated,
    );
  }

  /// يبني الأحداث من صفوف مقروءة (دالة نقية قابلة للاختبار).
  static List<LearningEvent> buildEvents({
    required List<BrainKnowledge> knowledge,
    required List<BrainExperience> experiences,
    required List<BrainSkill> skills,
  }) {
    final events = <LearningEvent>[];

    for (final k in knowledge) {
      events.add(LearningEvent(
        id: 'newInfo:${k.id}',
        kind: LearningEventKind.newInfo,
        title: k.title,
        type: k.type,
        sourceKey: k.source.dbValue,
        at: k.createdAt,
        detail: k.content,
      ));

      // تصحيح معرفة: تعارض قبله المستخدم. يُستخدم تاريخ القبول المخزّن؛
      // وإن لم يكن صالحاً يُهمل الحدث بدل اختلاق تاريخ.
      for (final r in readExtractionConflicts(k.metadata)) {
        if (r.status != ExtractionConflictStatus.acceptedByUser) continue;
        final at = DateTime.tryParse(r.resolvedAt ?? '');
        if (at == null) continue;
        events.add(LearningEvent(
          id: 'correction:${k.id}:${r.id}',
          kind: LearningEventKind.correction,
          title: k.title,
          type: k.type,
          sourceKey: KnowledgeSource.extracted.dbValue,
          at: at.toUtc(),
          detail: r.candidateText,
          resultKey: 'accepted',
        ));
      }
    }

    for (final e in experiences) {
      final raw = e.metadata[ExperienceLearningEngine.metadataKey];
      final outcome = raw is Map ? raw['outcome'] : null;
      events.add(LearningEvent(
        id: 'experience:${e.id}',
        kind: LearningEventKind.experience,
        title: e.title,
        type: e.type,
        sourceKey: e.source.dbValue,
        at: e.createdAt,
        detail: e.outcome.isEmpty ? null : e.outcome,
        resultKey: outcome is String ? outcome : null,
      ));
    }

    for (final s in skills) {
      events.add(LearningEvent(
        id: 'newSkill:${s.id}',
        kind: LearningEventKind.newSkill,
        title: s.name,
        type: s.type,
        sourceKey: s.source.dbValue,
        at: s.createdAt,
        detail: s.description.isEmpty ? null : s.description,
      ));
      if (s.updatedAt != s.createdAt) {
        events.add(LearningEvent(
          id: 'skillUpdate:${s.id}',
          kind: LearningEventKind.skillUpdate,
          title: s.name,
          type: s.type,
          sourceKey: s.source.dbValue,
          at: s.updatedAt,
          detail: s.description.isEmpty ? null : s.description,
        ));
      }
    }

    // من الأحدث إلى الأقدم؛ عند تساوي الوقت يُحسم بالمعرّف لثبات الترتيب.
    events.sort((a, b) {
      final c = b.at.compareTo(a.at);
      return c != 0 ? c : a.id.compareTo(b.id);
    });
    return events;
  }

  /// يطبّق البحث والتصفية على أحداث مقروءة.
  ///
  /// [kind] نوع التعلم، [query] نص يُبحث عنه في العنوان والتفصيل، و[from] /
  /// [to] حدّا التاريخ (شاملان، بتوقيت الجهاز، على مستوى اليوم).
  static List<LearningEvent> filter(
    List<LearningEvent> events, {
    LearningEventKind? kind,
    String query = '',
    DateTime? from,
    DateTime? to,
  }) {
    final q = query.trim().toLowerCase();
    final start = from == null ? null : DateTime(from.year, from.month, from.day);
    final end =
        to == null ? null : DateTime(to.year, to.month, to.day + 1);

    return [
      for (final e in events)
        if ((kind == null || e.kind == kind) &&
            (q.isEmpty ||
                e.title.toLowerCase().contains(q) ||
                (e.detail ?? '').toLowerCase().contains(q)) &&
            (start == null || !e.at.toLocal().isBefore(start)) &&
            (end == null || e.at.toLocal().isBefore(end)))
          e
    ];
  }
}

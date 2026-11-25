import 'brain_experience.dart';
import 'brain_knowledge.dart';
import 'brain_storage.dart';
import 'experience_learning.dart';
import 'experience_repository.dart';
import 'knowledge_repository.dart';

/// واجهة قراءة بسيطة لقسم «التجارب» في لوحة «مخ الوكيل».
///
/// تقرأ فقط عبر [ExperienceRepository] و[KnowledgeRepository] الموجودين فوق
/// قاعدة العقل الحالية ([BrainStorage] المشتركة)، وتفسّر بيانات
/// [ExperienceLearningEngine] (`metadata.learning`) دون تعديلها. لا تنشئ
/// جداولاً ولا تخزيناً ولا محرك تعلم جديداً، ولا تكتب أو تحذف أي شيء.
class ExperienceReader {
  ExperienceReader({required BrainStorage storage}) : _storage = storage;

  final BrainStorage _storage;

  /// أقصى عدد تجارب تُعرض دفعة واحدة في اللوحة.
  static const int pageLimit = 100;

  /// أحدث التجارب بكل حالاتها (مقترحة، موثّقة، مفيدة، فاشلة).
  ///
  /// ترمي الخطأ الفعلي إن تعذّر فتح قاعدة العقل، فتفرّق الواجهة بين
  /// «لا توجد تجارب» و«تعذّر التحميل».
  Future<ExperienceSnapshot> loadRecent({int limit = pageLimit}) async {
    final status = await _storage.initialize();
    if (!status.isInitialized) {
      throw status.error ?? BrainStorageNotReadyException(status.state);
    }
    final db = _storage.database;
    final experiences = ExperienceRepository(db);
    final knowledge = KnowledgeRepository(db);

    final rows = experiences.list(limit: limit);
    final total = experiences.count();
    return ExperienceSnapshot(
      items: [for (final e in rows) _view(e, knowledge)],
      total: total,
    );
  }

  ExperienceView _view(BrainExperience e, KnowledgeRepository knowledge) {
    final raw = e.metadata[ExperienceLearningEngine.metadataKey];
    final learning = raw is Map ? Map<String, dynamic>.from(raw) : null;

    final steps = <ExperienceStep>[];
    final rawSteps = learning?['steps'];
    if (rawSteps is List) {
      for (final item in rawSteps) {
        if (item is! Map) continue;
        steps.add(ExperienceStep(
          (item['action'] ?? '').toString(),
          result: StepResult.fromDb(item['result']) ?? StepResult.skipped,
          note: (item['note'] ?? '').toString(),
        ));
      }
    }

    // الدروس المحفوظة في Knowledge لهذه التجربة (النشطة فقط).
    final lessons = <BrainKnowledge>[];
    final ids = learning?['lessonKnowledgeIds'];
    if (ids is List) {
      for (final id in ids) {
        try {
          final k = knowledge.getById(id.toString());
          if (k != null && !k.isArchived) lessons.add(k);
        } on Object {
          // درس تالف أو معرّفه غير صالح لا يمنع عرض بقية التجربة.
        }
      }
    }

    final outcome = learning?['outcome'];
    final confidence = _confidenceOf(e);
    final sourceRef = learning?['sourceRef'];

    return ExperienceView(
      experience: e,
      goal: (learning?['goal'] ?? '').toString(),
      steps: steps,
      lessons: lessons,
      runOutcome: outcome is String ? outcome : null,
      completed: learning?['completed'] == true,
      sourceRef: sourceRef is String && sourceRef.isNotEmpty ? sourceRef : null,
      confidence: confidence,
    );
  }

  /// درجة الثقة (0..1) إن سجّلها محرك الاستخلاص في `metadata.extraction`.
  static double? _confidenceOf(BrainExperience e) {
    final extraction = e.metadata['extraction'];
    if (extraction is Map) {
      final c = extraction['confidence'];
      if (c is num) return c.toDouble().clamp(0.0, 1.0);
    }
    return null;
  }
}

/// تجربة واحدة مع ما استُخرج من بيانات التعلم المسجّلة فيها.
class ExperienceView {
  const ExperienceView({
    required this.experience,
    required this.goal,
    required this.steps,
    required this.lessons,
    required this.runOutcome,
    required this.completed,
    required this.sourceRef,
    required this.confidence,
  });

  final BrainExperience experience;

  /// هدف التشغيل كما سجّله محرك التعلم، أو نص فارغ إن لم يُسجَّل.
  final String goal;
  final List<ExperienceStep> steps;
  final List<BrainKnowledge> lessons;

  /// نتيجة التشغيل (success / partial / failure) إن اكتملت التجربة.
  final String? runOutcome;
  final bool completed;

  /// مرجع المصدر الاختياري الذي سجّله المحرك.
  final String? sourceRef;
  final double? confidence;
}

/// نتيجة قراءة واحدة: التجارب المعروضة والعدد الكلي.
class ExperienceSnapshot {
  const ExperienceSnapshot({required this.items, required this.total});

  final List<ExperienceView> items;
  final int total;
}

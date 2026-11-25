import 'brain_skill.dart';
import 'brain_storage.dart';
import 'experience_repository.dart';
import 'skill_repository.dart';
import 'skills_engine.dart';

/// واجهة قراءة بسيطة لقسم «المهارات» في لوحة «مخ الوكيل».
///
/// تقرأ فقط عبر [SkillsEngine] و[SkillRepository] الموجودين فوق قاعدة العقل
/// الحالية ([BrainStorage] المشتركة). لا تنشئ مستودعاً ولا محركاً ولا تخزيناً،
/// ولا تفعّل مهارة ولا ترشّحها ولا تعدّل حالتها أو سياسة الموافقة، ولا تنفّذ
/// أي خطوة: المهارة نص وصفي فقط.
class SkillReader {
  SkillReader({required BrainStorage storage}) : _storage = storage;

  final BrainStorage _storage;

  /// أقصى عدد مهارات تُعرض دفعة واحدة في اللوحة.
  static const int pageLimit = 100;

  /// المهارات المخزّنة فعلياً بحالتيها الموجودتين (نشطة ومؤرشفة)،
  /// الأحدث تعديلاً أولاً.
  ///
  /// ترمي الخطأ الفعلي إن تعذّر فتح قاعدة العقل، فتفرّق الواجهة بين
  /// «لا توجد مهارات» و«تعذّر التحميل».
  Future<SkillSnapshot> loadAll({int limit = pageLimit}) async {
    final status = await _storage.initialize();
    if (!status.isInitialized) {
      throw status.error ?? BrainStorageNotReadyException(status.state);
    }
    final db = _storage.database;
    final experiences = ExperienceRepository(db);
    final engine = SkillsEngine(
      skills: SkillRepository(db),
      experiences: experiences,
    );

    // المهارات المعطلة (B120) تُعرض هنا بوسم «معطلة» ليتاح إعادة تفعيلها؛
    // الاسترجاع للوكيل يستبعدها في SkillsEngine.retrieveForTask.
    final views =
        engine.browse(includeArchived: true, includeDisabled: true, limit: limit);
    final total = engine.count(includeArchived: true, includeDisabled: true);

    final items = <SkillItem>[];
    for (final v in views) {
      // عنوان التجربة التي اكتُسبت منها المهارة، إن وُجدت وتعذّر عرضها لا
      // يمنع عرض المهارة نفسها.
      String? originTitle;
      final expId = v.experienceId;
      if (expId != null) {
        try {
          originTitle = experiences.getById(expId)?.title;
        } on Object {
          originTitle = null;
        }
      }
      items.add(SkillItem(
        view: v,
        originTitle: originTitle,
        templateVersion: _templateVersionOf(v.skill),
      ));
    }
    return SkillSnapshot(items: items, total: total);
  }

  /// إصدار «قالب» المهارة كما كتبه SkillsEngine في `metadata.skillTemplate`.
  /// ليس سجل إصدارات للمهارة؛ فالمشروع لا يسجّل إصدارات متعاقبة لها.
  static int? _templateVersionOf(BrainSkill skill) {
    final raw = skill.metadata[SkillsEngine.templateKey];
    if (raw is Map) {
      final v = raw['version'];
      if (v is num) return v.toInt();
    }
    return null;
  }
}

/// مهارة واحدة مع بيانات العرض المشتقة من المحرك الحالي.
class SkillItem {
  const SkillItem({
    required this.view,
    required this.originTitle,
    required this.templateVersion,
  });

  final SkillView view;

  /// عنوان التجربة المصدر، أو null إن لم تُكتسب من تجربة.
  final String? originTitle;
  final int? templateVersion;
}

/// نتيجة قراءة واحدة: المهارات المعروضة والعدد الكلي.
class SkillSnapshot {
  const SkillSnapshot({required this.items, required this.total});

  final List<SkillItem> items;
  final int total;
}

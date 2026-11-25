import 'brain_disable.dart';
import 'brain_storage.dart';
import 'experience_repository.dart';
import 'knowledge_repository.dart';
import 'memory_repository.dart';
import 'skill_repository.dart';

/// أنواع معلومات العقل التي تدعم التعطيل بأمان (B120).
///
/// كل نوع هنا يملك مستودعاً في قاعدة العقل المحلية الحالية وعمود `metadata`
/// يحمل علامة التعطيل. أي نوع آخر (مثل ذكريات الخادم أو سجل التعلم أو
/// الإعدادات) لا يُدرج هنا، فلا يُعرض له زر تعطيل شكلي.
enum BrainDisableKind {
  memory,
  knowledge,
  experience,
  skill,
}

/// يعطّل المعلومة أو يعيد تفعيلها عبر المستودعات الحالية فوق [BrainStorage]
/// المشتركة. لا ينشئ قاعدة بيانات أو جدولاً أو مستودعاً جديداً، ولا يحذف
/// شيئاً، ولا يغيّر `status`، ولا يمسّ الحذف النهائي.
///
/// الخطأ الفعلي يُرمى للواجهة (لا يُبتلع)، فلا تعرض الواجهة حالة غير محفوظة.
class BrainItemDisabler {
  BrainItemDisabler({required BrainStorage storage}) : _storage = storage;

  final BrainStorage _storage;

  /// الأنواع المدعومة؛ الواجهة لا تعرض الزر إلا لها.
  static const Set<BrainDisableKind> supportedKinds = {
    BrainDisableKind.memory,
    BrainDisableKind.knowledge,
    BrainDisableKind.experience,
    BrainDisableKind.skill,
  };

  /// تعطيل المعلومة [id] من النوع [kind]. تعيد حالتها المخزّنة بعد الحفظ.
  /// إن كانت معطلة أصلاً لا يُكتب شيء وتعيد [BrainItemActivity.disabled].
  Future<BrainItemActivity> disable(BrainDisableKind kind, String id) =>
      _apply(kind, id, disable: true);

  /// إعادة تفعيل معلومة معطلة (إزالة الوسم فقط). المحتوى لم يُحذف أصلاً.
  Future<BrainItemActivity> enable(BrainDisableKind kind, String id) =>
      _apply(kind, id, disable: false);

  /// هل ما زال العنصر موجوداً في قاعدة الهاتف؟ (B127B2) يمنع إعادة تفعيل
  /// عنصر حُذف نهائياً. قراءة فقط.
  Future<bool> exists(BrainDisableKind kind, String id) async {
    final status = await _storage.initialize();
    if (!status.isInitialized) {
      throw status.error ?? BrainStorageNotReadyException(status.state);
    }
    final db = _storage.database;
    switch (kind) {
      case BrainDisableKind.memory:
        return MemoryRepository(db).getById(id) != null;
      case BrainDisableKind.knowledge:
        return KnowledgeRepository(db).getById(id) != null;
      case BrainDisableKind.experience:
        return ExperienceRepository(db).getById(id) != null;
      case BrainDisableKind.skill:
        return SkillRepository(db).getById(id) != null;
    }
  }

  Future<BrainItemActivity> _apply(
    BrainDisableKind kind,
    String id, {
    required bool disable,
  }) async {
    final status = await _storage.initialize();
    if (!status.isInitialized) {
      throw status.error ?? BrainStorageNotReadyException(status.state);
    }
    final db = _storage.database;
    switch (kind) {
      case BrainDisableKind.memory:
        {
          final repo = MemoryRepository(db);
          return (disable ? repo.disable(id) : repo.enable(id)).activity;
        }
      case BrainDisableKind.knowledge:
        {
          final repo = KnowledgeRepository(db);
          return (disable ? repo.disable(id) : repo.enable(id)).activity;
        }
      case BrainDisableKind.experience:
        {
          final repo = ExperienceRepository(db);
          return (disable ? repo.disable(id) : repo.enable(id)).activity;
        }
      case BrainDisableKind.skill:
        {
          final repo = SkillRepository(db);
          return (disable ? repo.disable(id) : repo.enable(id)).activity;
        }
    }
  }
}

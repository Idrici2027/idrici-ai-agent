import 'brain_memory.dart';
import 'brain_storage.dart';
import 'memory_repository.dart';

/// قراءة ذكريات قاعدة العقل المحلية لقسم «الذكريات» في لوحة «مخ الوكيل» (B122).
///
/// تقرأ فقط عبر [MemoryRepository] الموجود فوق [BrainStorage] المشتركة. لا تنشئ
/// قاعدة بيانات ولا جدولاً ولا مستودعاً جديداً، ولا تكتب أو تعدّل أو تحذف أو
/// تنسخ شيئاً (ذكريات الخادم لا تُنسخ إلى القاعدة المحلية إطلاقاً).
///
/// تجلب الذكريات **النشطة والمعطلة معاً** (المرشّح `BrainDisabledFilter.any`
/// الافتراضي في المستودع) كي لا تُسقط المعطلة من شاشة الإدارة؛ أما الذكريات
/// المؤرشفة (`status = archived`) فمستثناة كما في أقسام المعرفة والتجارب.
class MemoryReader {
  MemoryReader({required BrainStorage storage}) : _storage = storage;

  final BrainStorage _storage;

  /// أقصى عدد ذكريات تُعرض دفعة واحدة في اللوحة.
  static const int pageLimit = 100;

  /// الذكريات المحلية غير المؤرشفة (نشطة ومعطلة)، الأحدث تعديلاً أولاً.
  ///
  /// ترمي الخطأ الفعلي إن تعذّر فتح القاعدة أو قراءتها، ولا تعيد قائمة فارغة
  /// لإخفاء الفشل؛ فالواجهة تفرّق بين «لا توجد ذكريات» و«تعذّر التحميل».
  Future<MemorySnapshot> loadManageable({int limit = pageLimit}) async {
    final status = await _storage.initialize();
    if (!status.isInitialized) {
      throw status.error ?? BrainStorageNotReadyException(status.state);
    }
    final repo = MemoryRepository(_storage.database);
    final items = repo.list(status: MemoryStatus.active, limit: limit);
    final total = repo.count(status: MemoryStatus.active);
    return MemorySnapshot(items: items, total: total);
  }
}

/// نتيجة قراءة واحدة: العناصر المعروضة والعدد الكلي (نشطة ومعطلة).
class MemorySnapshot {
  const MemorySnapshot({required this.items, required this.total});

  final List<BrainMemory> items;
  final int total;
}

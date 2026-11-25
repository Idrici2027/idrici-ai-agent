import 'brain_knowledge.dart';
import 'brain_storage.dart';
import 'knowledge_repository.dart';

/// واجهة قراءة بسيطة لقسم «المعرفة» في لوحة «مخ الوكيل».
///
/// تقرأ فقط عبر [KnowledgeRepository] الموجود فوق قاعدة العقل الحالية
/// ([BrainStorage]). لا تنشئ جداول ولا تخزيناً جديداً ولا تكتب أو تعدّل
/// أو تحذف أي بيانات، ولا تكرر منطق البحث أو الترتيب الموجود في المستودع.
class KnowledgeReader {
  KnowledgeReader({BrainStorage? storage})
      : _storage = storage ?? BrainStorage();

  final BrainStorage _storage;

  /// أقصى عدد عناصر تُعرض دفعة واحدة في اللوحة.
  static const int pageLimit = 100;

  /// المعرفة النشطة (المؤرشفة مستثناة)، الأحدث تعديلاً أولاً.
  ///
  /// ترمي الخطأ الفعلي إن تعذّر فتح قاعدة العقل، ولا تُرجع قائمة فارغة
  /// لإخفاء الفشل؛ فالواجهة تفرّق بين «لا توجد معرفة» و«تعذّر التحميل».
  Future<KnowledgeSnapshot> loadActive({int limit = pageLimit}) async {
    final status = await _storage.initialize();
    if (!status.isInitialized) {
      throw status.error ?? BrainStorageNotReadyException(status.state);
    }
    final repo = KnowledgeRepository(_storage.database);
    final items = repo.list(status: KnowledgeStatus.active, limit: limit);
    final total = repo.count(status: KnowledgeStatus.active);
    return KnowledgeSnapshot(items: items, total: total);
  }

  /// درجة الثقة (0..1) إن سجّلها محرك الاستخلاص في `metadata.extraction`،
  /// وإلا null (مثل العناصر التي أضافها المستخدم يدوياً).
  static double? confidenceOf(BrainKnowledge k) {
    final extraction = k.metadata['extraction'];
    if (extraction is Map) {
      final c = extraction['confidence'];
      if (c is num) return c.toDouble().clamp(0.0, 1.0);
    }
    return null;
  }

  /// تاريخ المصدر (كما سجّله الاستخلاص) إن وُجد.
  static String? sourceDateOf(BrainKnowledge k) {
    final extraction = k.metadata['extraction'];
    if (extraction is Map) {
      final d = extraction['sourceDate'];
      if (d is String && d.trim().isNotEmpty) return d.trim();
    }
    return null;
  }

  /// يغلق الاتصال الذي فتحه هذا القارئ.
  void close() => _storage.close();
}

/// نتيجة قراءة واحدة: العناصر المعروضة والعدد الكلي النشط.
class KnowledgeSnapshot {
  const KnowledgeSnapshot({required this.items, required this.total});

  final List<BrainKnowledge> items;
  final int total;
}

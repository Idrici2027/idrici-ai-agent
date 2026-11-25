import '../chat_api.dart' show SavedMemory;
import 'brain_disable.dart';
import 'brain_memory.dart';

/// مصدر الذكرى المعروضة في قسم «الذكريات»: خادم أم قاعدة العقل على الهاتف.
enum PanelMemoryOrigin {
  server('الخادم'),
  phone('الهاتف');

  const PanelMemoryOrigin(this.arabicLabel);
  final String arabicLabel;
}

/// ذكرى واحدة جاهزة للعرض في اللوحة (B122). لا تُخزَّن ولا تُكتب في أي مكان؛
/// هي عرض فقط فوق بيانات المصدرين.
///
/// فصل المعرّفات: معرّف الخادم عدد صحيح ([serverId]) ومعرّف الهاتف نص
/// ([localId])، ولا يوجد أبداً كلاهما معاً. [key] يبدأ بالمصدر فلا يتصادم
/// معرّف خادمي مع معرّف محلي حتى لو تطابق نصّاهما.
class PanelMemory {
  const PanelMemory._({
    required this.origin,
    required this.serverId,
    required this.localId,
    required this.content,
    required this.typeLabel,
    required this.provenanceLabel,
    required this.createdAt,
    required this.updatedAt,
    required this.activity,
    required this.metadata,
    required this.server,
    required this.local,
  });

  /// من ذكرى الخادم (`SavedMemory`). لا يدعم الخادم التعطيل ولا يحمل حالة.
  factory PanelMemory.fromServer(SavedMemory m) => PanelMemory._(
        origin: PanelMemoryOrigin.server,
        serverId: m.id,
        localId: null,
        content: m.content,
        typeLabel: m.isLearned ? 'متعلَّمة' : 'ملاحظة',
        provenanceLabel: m.isLearned ? 'تعلّمه الوكيل تلقائيًا' : 'طلبتَ حفظه',
        createdAt: m.createdAt,
        updatedAt: null,
        activity: null,
        metadata: const <String, dynamic>{},
        server: m,
        local: null,
      );

  /// من ذكرى قاعدة العقل المحلية. الحالة (نشطة/معطلة) من `metadata.disabled`.
  factory PanelMemory.fromLocal(BrainMemory m) => PanelMemory._(
        origin: PanelMemoryOrigin.phone,
        serverId: null,
        localId: m.id,
        content: m.content,
        typeLabel: localTypeLabel(m.type),
        provenanceLabel: localSourceLabel(m.source),
        createdAt: m.createdAt,
        updatedAt: m.updatedAt,
        activity: m.activity,
        metadata: m.metadata,
        server: null,
        local: m,
      );

  final PanelMemoryOrigin origin;

  /// معرّف الخادم (عدد صحيح) لذكريات الخادم فقط، وإلا null.
  final int? serverId;

  /// معرّف قاعدة العقل (نص) لذكريات الهاتف فقط، وإلا null.
  final String? localId;

  final String content;

  /// نوع الذكرى بالعربية.
  final String typeLabel;

  /// أصل الذكرى داخل مصدرها (مثلاً «أضفتَها أنت» أو «استُخلصت تلقائيًا»).
  final String provenanceLabel;

  /// تاريخ الإنشاء إن توفّر (UTC)، وإلا null.
  final DateTime? createdAt;

  /// تاريخ آخر تعديل إن توفّر (للهاتف فقط حالياً).
  final DateTime? updatedAt;

  /// نشطة/معطلة لذكريات الهاتف؛ null للخادم لأنه لا يملك حالة تعطيل.
  final BrainItemActivity? activity;

  /// `metadata` الذكرى المحلية (فارغة للخادم)، تُمرَّر لأزرار التعطيل.
  final Map<String, dynamic> metadata;

  final SavedMemory? server;
  final BrainMemory? local;

  bool get isServer => origin == PanelMemoryOrigin.server;
  bool get isPhone => origin == PanelMemoryOrigin.phone;

  /// مفتاح فريد عبر المصدرين: `server:<رقم>` أو `phone:<معرّف>`.
  String get key => isServer ? 'server:$serverId' : 'phone:$localId';

  /// أحدث تاريخ متوفر للترتيب (تعديل ثم إنشاء).
  DateTime? get sortDate => updatedAt ?? createdAt;

  /// نص عربي لنوع الذكرى المحلية (الأنواع غير المعروفة تُعرض كما هي).
  static String localTypeLabel(String type) {
    switch (type) {
      case 'note':
        return 'ملاحظة';
      case 'preference':
        return 'تفضيل';
      case 'fact':
        return 'معلومة';
      default:
        return type;
    }
  }

  /// نص عربي لمصدر الذكرى المحلية (قيم [MemorySource]).
  static String localSourceLabel(MemorySource source) {
    switch (source) {
      case MemorySource.user:
        return 'أضفتَها أنت';
      case MemorySource.extracted:
        return 'استُخلصت تلقائيًا من المحادثات';
      case MemorySource.importedData:
        return 'مستوردة';
      case MemorySource.system:
        return 'من النظام';
    }
  }

  /// يدمج ذكريات المصدرين في قائمة واحدة للعرض، دون نسخ أو تحويل بين
  /// المصدرين: كل ذكرى تبقى بمصدرها ومعرّفها. التكرار بالمفتاح نفسه (مثل
  /// تحميل متداخل) يُسقط؛ أما نصان متطابقان في مصدرين مختلفين فيبقيان
  /// عنصرين مستقلين لأن لكلٍّ منهما حياته وإدارته.
  ///
  /// الترتيب: الأحدث تاريخاً أولاً، وما بلا تاريخ في الآخر، والتعادل بالمفتاح
  /// ليكون الترتيب ثابتاً بين التحديثات.
  static List<PanelMemory> merge({
    required Iterable<SavedMemory> server,
    required Iterable<BrainMemory> local,
  }) {
    final byKey = <String, PanelMemory>{};
    for (final m in server) {
      final e = PanelMemory.fromServer(m);
      byKey.putIfAbsent(e.key, () => e);
    }
    for (final m in local) {
      final e = PanelMemory.fromLocal(m);
      byKey.putIfAbsent(e.key, () => e);
    }
    final out = byKey.values.toList();
    out.sort((a, b) {
      final da = a.sortDate;
      final db = b.sortDate;
      if (da != null && db != null) {
        final c = db.compareTo(da);
        if (c != 0) return c;
      } else if (da != null) {
        return -1;
      } else if (db != null) {
        return 1;
      }
      return a.key.compareTo(b.key);
    });
    return List<PanelMemory>.unmodifiable(out);
  }
}

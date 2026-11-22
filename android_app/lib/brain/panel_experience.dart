import '../chat_api.dart' show SavedExperience;
import 'brain_disable.dart';
import 'brain_experience.dart';
import 'experience_reader.dart';

/// مكان تخزين التجربة المعروضة في قسم «التجارب»: الخادم أم قاعدة العقل بالهاتف.
enum PanelExperienceOrigin {
  server('الخادم'),
  phone('الهاتف');

  const PanelExperienceOrigin(this.arabicLabel);
  final String arabicLabel;
}

/// تجربة واحدة جاهزة للعرض (B123). عرض فقط: لا تُخزَّن ولا تُكتب ولا تُنسخ
/// بين المصدرين، وتحمل مرجعاً لسجلها الأصلي كما هو بكل حقوله وعلاقاته.
///
/// فصل المعرّفات: معرّف الخادم عدد صحيح ([serverId]) ومعرّف الهاتف نص
/// ([localId])، ولا يوجد كلاهما معاً. [key] يبدأ بالمصدر فلا يتصادم معرّف
/// خادمي مع محلي حتى لو تطابق نصّاهما.
class PanelExperience {
  const PanelExperience._({
    required this.origin,
    required this.serverId,
    required this.localId,
    required this.title,
    required this.content,
    required this.status,
    required this.outcomeText,
    required this.createdAt,
    required this.updatedAt,
    required this.activity,
    required this.metadata,
    required this.server,
    required this.phone,
  });

  /// من تجربة الخادم. لا يدعم الخادم التعطيل، ولا يسجّل مصدر التعلم.
  factory PanelExperience.fromServer(SavedExperience e) => PanelExperience._(
        origin: PanelExperienceOrigin.server,
        serverId: e.id,
        localId: null,
        title: e.title,
        content: e.content,
        status: ExperienceStatus.fromDb(e.category),
        outcomeText: e.outcome,
        createdAt: e.createdAt,
        updatedAt: e.updatedAt,
        activity: null,
        metadata: const <String, dynamic>{},
        server: e,
        phone: null,
      );

  /// من تجربة الهاتف (عرض [ExperienceView] الحالي كما هو). الحالة نشطة/معطلة
  /// من `metadata.disabled`.
  factory PanelExperience.fromPhone(ExperienceView v) => PanelExperience._(
        origin: PanelExperienceOrigin.phone,
        serverId: null,
        localId: v.experience.id,
        title: v.experience.title,
        content: v.experience.content,
        status: v.experience.status,
        outcomeText: v.experience.outcome,
        createdAt: v.experience.createdAt,
        updatedAt: v.experience.updatedAt,
        activity: v.experience.activity,
        metadata: v.experience.metadata,
        server: null,
        phone: v,
      );

  final PanelExperienceOrigin origin;

  /// معرّف الخادم لتجارب الخادم فقط، وإلا null.
  final int? serverId;

  /// معرّف قاعدة العقل لتجارب الهاتف فقط، وإلا null.
  final String? localId;

  final String title;
  final String content;

  /// حالة التجربة (مقترحة/موثّقة/مفيدة/فاشلة)؛ null إن كانت قيمة الخادم
  /// غير معروفة فتُعرض كما وردت بدل تخمين حالة.
  final ExperienceStatus? status;

  /// نص النتيجة المسجَّل في السجل (قد يكون فارغاً).
  final String outcomeText;

  final DateTime? createdAt;
  final DateTime? updatedAt;

  /// نشطة/معطلة لتجارب الهاتف؛ null للخادم لأنه لا يملك حالة تعطيل.
  final BrainItemActivity? activity;

  /// `metadata` تجربة الهاتف (فارغة للخادم)، تُمرَّر لأزرار التعطيل.
  final Map<String, dynamic> metadata;

  final SavedExperience? server;
  final ExperienceView? phone;

  bool get isServer => origin == PanelExperienceOrigin.server;
  bool get isPhone => origin == PanelExperienceOrigin.phone;

  /// مفتاح فريد عبر المصدرين: `server:<رقم>` أو `phone:<معرّف>`.
  String get key => isServer ? 'server:$serverId' : 'phone:$localId';

  /// أحدث تاريخ متوفر للترتيب (تعديل ثم إنشاء).
  DateTime? get sortDate => updatedAt ?? createdAt;

  /// المصدر الأصلي للتعلم (مستخدم/استخراج/استيراد/نظام) لتجارب الهاتف.
  /// الخادم لا يسجّل هذا الحقل، فيكون null ولا يُخمَّن.
  ExperienceSource? get learningSource => phone?.experience.source;

  /// يدمج تجارب المصدرين في قائمة واحدة للعرض دون نسخ أو تحويل بين
  /// المصدرين: كل تجربة تبقى بمصدرها ومعرّفها. التكرار بالمفتاح نفسه (مثل
  /// تحميل متداخل) يُسقط؛ أما سجلان متطابقا النص في مصدرين مختلفين فيبقيان
  /// عنصرين مستقلين لأن لكلٍّ منهما حياته وعلاقاته.
  ///
  /// الترتيب: الأحدث تاريخاً أولاً، وما بلا تاريخ في الآخر، والتعادل بالمفتاح
  /// ليكون الترتيب ثابتاً بين التحديثات.
  static List<PanelExperience> merge({
    required Iterable<SavedExperience> server,
    required Iterable<ExperienceView> phone,
  }) {
    final byKey = <String, PanelExperience>{};
    for (final e in server) {
      final item = PanelExperience.fromServer(e);
      byKey.putIfAbsent(item.key, () => item);
    }
    for (final v in phone) {
      final item = PanelExperience.fromPhone(v);
      byKey.putIfAbsent(item.key, () => item);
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
    return List<PanelExperience>.unmodifiable(out);
  }
}

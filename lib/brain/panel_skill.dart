import '../chat_api.dart' show SavedSkill;
import 'brain_disable.dart';
import 'brain_skill.dart';
import 'skill_reader.dart';

/// مكان تخزين المهارة المعروضة في قسم «المهارات»: الخادم أم قاعدة العقل بالهاتف.
enum PanelSkillOrigin {
  server('الخادم'),
  phone('الهاتف');

  const PanelSkillOrigin(this.arabicLabel);
  final String arabicLabel;
}

/// مهارة واحدة جاهزة للعرض (B124). عرض فقط: لا تُخزَّن ولا تُكتب ولا تُنسخ
/// بين المصدرين، وتحمل مرجعاً لسجلها الأصلي كما هو بكل حقوله.
///
/// فصل المعرّفات: معرّف الخادم عدد صحيح ([serverId]) ومعرّف الهاتف نص
/// ([localId])، ولا يوجد كلاهما معاً. [key] يبدأ بالمصدر فلا يتصادم معرّف
/// خادمي مع محلي حتى لو تطابق نصّاهما، ولا تُدمج مهارتان متشابهتا الاسم.
class PanelSkill {
  const PanelSkill._({
    required this.origin,
    required this.serverId,
    required this.localId,
    required this.name,
    required this.description,
    required this.createdAt,
    required this.updatedAt,
    required this.activity,
    required this.server,
    required this.phone,
  });

  /// من مهارة الخادم. لا يسجّل الخادم مصدر التعلم ولا يدعم التعطيل.
  factory PanelSkill.fromServer(SavedSkill s) => PanelSkill._(
        origin: PanelSkillOrigin.server,
        serverId: s.id,
        localId: null,
        name: s.name,
        description: s.description,
        createdAt: s.createdAt,
        updatedAt: s.updatedAt,
        activity: null,
        server: s,
        phone: null,
      );

  /// من مهارة الهاتف (عنصر [SkillItem] الحالي كما هو). الحالة نشطة/معطلة
  /// من `metadata.disabled`، والأرشفة من `status`.
  factory PanelSkill.fromPhone(SkillItem item) => PanelSkill._(
        origin: PanelSkillOrigin.phone,
        serverId: null,
        localId: item.view.skill.id,
        name: item.view.skill.name,
        description: item.view.skill.description,
        createdAt: item.view.skill.createdAt,
        updatedAt: item.view.skill.updatedAt,
        activity: item.view.skill.activity,
        server: null,
        phone: item,
      );

  final PanelSkillOrigin origin;

  /// معرّف الخادم لمهارات الخادم فقط، وإلا null.
  final int? serverId;

  /// معرّف قاعدة العقل لمهارات الهاتف فقط، وإلا null.
  final String? localId;

  final String name;
  final String description;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  /// نشطة/معطلة لمهارات الهاتف؛ null للخادم لأنه لا يملك حالة تعطيل.
  final BrainItemActivity? activity;

  final SavedSkill? server;
  final SkillItem? phone;

  bool get isServer => origin == PanelSkillOrigin.server;
  bool get isPhone => origin == PanelSkillOrigin.phone;

  /// مفتاح فريد عبر المصدرين: `server:<رقم>` أو `phone:<معرّف>`.
  String get key => isServer ? 'server:$serverId' : 'phone:$localId';

  /// أحدث تاريخ متوفر للترتيب (تعديل ثم إنشاء).
  DateTime? get sortDate => updatedAt ?? createdAt;

  /// المصدر الأصلي للتعلم (مستخدم/استخراج/استيراد/نظام) لمهارات الهاتف.
  /// الخادم لا يسجّل هذا الحقل، فيكون null ولا يُخمَّن.
  SkillSource? get learningSource => phone?.view.skill.source;

  /// يدمج مهارات المصدرين في قائمة واحدة للعرض دون نسخ أو تحويل بينهما:
  /// كل مهارة تبقى بمصدرها ومعرّفها وإصداراتها. التكرار بالمفتاح نفسه (تحميل
  /// متداخل) يُسقط؛ أما مهارتان بالاسم نفسه في مصدرين فتبقيان عنصرين
  /// مستقلين لأن لكلٍّ منهما تاريخها وإصداراتها.
  ///
  /// الترتيب: الأحدث تاريخاً أولاً، وما بلا تاريخ في الآخر، والتعادل بالمفتاح
  /// ليكون الترتيب ثابتاً بين التحديثات.
  static List<PanelSkill> merge({
    required Iterable<SavedSkill> server,
    required Iterable<SkillItem> phone,
  }) {
    final byKey = <String, PanelSkill>{};
    for (final s in server) {
      final item = PanelSkill.fromServer(s);
      byKey.putIfAbsent(item.key, () => item);
    }
    for (final p in phone) {
      final item = PanelSkill.fromPhone(p);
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
    return List<PanelSkill>.unmodifiable(out);
  }
}

import 'brain_experience.dart';
import 'brain_knowledge.dart';
import 'brain_memory.dart';
import 'brain_skill.dart';

/// تعطيل المعلومات (B120): حالة «معطلة» مقابل «نشطة» دون حذف أي شيء.
///
/// التصميم:
///  * لا جداول ولا قواعد بيانات جديدة ولا ترحيل مخطط (schema migration): علامة
///    التعطيل تُحفظ داخل عمود `metadata` الموجود أصلاً في جداول
///    `memories` و`knowledge` و`experiences` و`skills`، فتبقى بعد إعادة
///    تشغيل التطبيق وتدخل في النسخ الاحتياطي كباقي الأعمدة.
///  * التعطيل مستقل عن `status` (الأرشفة وحالات التجربة)؛ لا يُستبدل به ولا
///    يغيّر قيوده (CHECK). المعلومة المعطلة تبقى كاملة قابلة للاستعادة.
///  * الشكل المخزَّن: `metadata.disabled = {"at": "<وقت UTC>"}`. أي قيمة أخرى
///    (مثل `true` أو نص) لا تُعدّ تعطيلاً، في Dart وفي SQL بالقاعدة نفسها.
///  * الحذف النهائي لم يتغير إطلاقاً.

/// مفتاح علامة التعطيل داخل `metadata`.
const String brainDisabledKey = 'disabled';

/// مرشّح حالة التعطيل في القوائم والعدّ والبحث بالمستودعات.
///
/// القيمة الافتراضية في المستودعات هي [any] (إدارة كاملة، وللحفاظ على
/// السلوك السابق)، أما طبقات الاسترجاع (البحث والمهارات والتجارب) فتستبعد
/// المعطّل افتراضياً.
enum BrainDisabledFilter {
  /// الكل: النشطة والمعطلة.
  any,

  /// المعلومات النشطة فقط (غير المعطلة).
  enabledOnly,

  /// المعطلة فقط.
  disabledOnly,
}

/// شظايا SQL ثابتة للتصفية (تُستخرج حرفياً في tools/check_brain_disable.py).
///
/// تعتمد على `json_type` حتى يطابق SQL قاعدة Dart (`metadata['disabled']
/// is Map`): الكائن وحده يُعدّ تعطيلاً. الحرف الثابت يسبق العمود كي لا
/// ينتهي النص الخام بعلامة اقتباس.
class BrainDisableSql {
  const BrainDisableSql._();

  /// غير معطلة (العمود غير مؤهَّل: جدول واحد في الاستعلام).
  static const String whereEnabled = r'''('object' IS NOT json_type(metadata, '$.disabled'))''';

  /// معطلة.
  static const String whereDisabled = r'''('object' IS json_type(metadata, '$.disabled'))''';

  /// الشرط نفسه لعمود مؤهَّل بالاسم المستعار (مثل `t.metadata` في استعلامات
  /// الروابط). [metadataColumn] اسم عمود ثابت من الكود، وليس نصاً من المستخدم.
  static String enabledFor(String metadataColumn) =>
      "('object' IS NOT json_type($metadataColumn, '\$.disabled'))";
}

/// هل في [metadata] علامة تعطيل صالحة؟
bool isBrainDisabled(Map<String, dynamic> metadata) =>
    metadata[brainDisabledKey] is Map;

/// وقت التعطيل (UTC) إن سُجّل وكان صالحاً، وإلا null.
DateTime? brainDisabledAt(Map<String, dynamic> metadata) {
  final raw = metadata[brainDisabledKey];
  if (raw is! Map) return null;
  final at = raw['at'];
  if (at is! String) return null;
  try {
    return parseBrainTimestamp(at);
  } on FormatException {
    return null;
  }
}

/// نسخة من [metadata] مع علامة التعطيل بوقت [at]؛ كل المفاتيح الأخرى
/// محفوظة كما هي.
Map<String, dynamic> metadataWithDisabled(
    Map<String, dynamic> metadata, DateTime at) {
  final out = Map<String, dynamic>.from(metadata);
  out[brainDisabledKey] = <String, dynamic>{'at': formatBrainTimestamp(at)};
  return out;
}

/// نسخة من [metadata] بلا علامة التعطيل (إعادة التفعيل)؛ كل المفاتيح الأخرى
/// محفوظة كما هي.
Map<String, dynamic> metadataWithoutDisabled(Map<String, dynamic> metadata) {
  final out = Map<String, dynamic>.from(metadata);
  out.remove(brainDisabledKey);
  return out;
}

/// حالة العرض للمعلومة: «نشطة» أو «معطلة».
enum BrainItemActivity {
  active('نشطة'),
  disabled('معطلة');

  const BrainItemActivity(this.arabicLabel);
  final String arabicLabel;

  static BrainItemActivity of(Map<String, dynamic> metadata) =>
      isBrainDisabled(metadata) ? disabled : active;
}

extension BrainMemoryDisable on BrainMemory {
  bool get isDisabled => isBrainDisabled(metadata);
  BrainItemActivity get activity => BrainItemActivity.of(metadata);
}

extension BrainKnowledgeDisable on BrainKnowledge {
  bool get isDisabled => isBrainDisabled(metadata);
  BrainItemActivity get activity => BrainItemActivity.of(metadata);
}

extension BrainExperienceDisable on BrainExperience {
  bool get isDisabled => isBrainDisabled(metadata);
  BrainItemActivity get activity => BrainItemActivity.of(metadata);
}

extension BrainSkillDisable on BrainSkill {
  bool get isDisabled => isBrainDisabled(metadata);
  BrainItemActivity get activity => BrainItemActivity.of(metadata);
}

/// C22 — المدخل الوحيد للأساليب في التطبيق.
///
/// يعيد تصدير الأصول الموجودة كما هي (لا نسخ ولا نقل ولا إعادة تسمية):
///  * `brain/method_library.dart` — مكتبة الأساليب (C3): السجل والبحث والشرح
///    والامتحان والحذف؛
///  * `nasiyah/nasiyah_method_suggester.dart` — الأساليب المنفَّذة وكتالوج
///    الاقتراحات (C21)؛
///  * `method_directory.dart` / `method_entry.dart` — طبقة القراءة الموحَّدة
///    فوق الأصلين (C22).
///
/// C24: `method_selector.dart` يضيف اختيار الأسلوب الأنسب لمهمة (بلا تنفيذ).
///
/// أي كود جديد يحتاج أسلوباً يستورد هذا الملف لا الأصول مباشرة.
library;

export '../brain/method_library.dart';
export '../nasiyah/nasiyah_method_suggester.dart';
export 'method_directory.dart';
export 'method_entry.dart';
export 'method_evaluator.dart';
export 'method_selector.dart';
export 'method_skill_bridge.dart';
export 'method_discovery.dart';

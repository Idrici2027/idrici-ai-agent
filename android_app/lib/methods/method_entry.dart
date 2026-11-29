import '../brain/method_library.dart';
import '../nasiyah/nasiyah_method_suggester.dart';

/// C22 — مدخل موحَّد يصف أسلوباً موجوداً في المشروع **ويشير إلى أصله**.
///
/// المدخل ليس نسخة: [source] هو الكائن الأصلي نفسه (`MethodRecord` أو
/// `RegisteredMethod` أو `MethodSuggestion`) دون تحويل أو إعادة تعريف، و[origin]
/// يذكر أين يعيش الأصل. لا يُخزَّن شيء ولا يُضاف أسلوب هنا.

/// مصدر الأسلوب الأصلي.
enum MethodKind {
  /// أسلوب أضافه المستخدم إلى مكتبة الأساليب (C3) على الجهاز.
  userLibrary,

  /// أسلوب منفَّذ فعلاً في الكود (سجل C21: [builtInRegisteredMethods]).
  builtIn,

  /// اقتراح استشاري من كتالوج C21 ([methodSuggestionCatalog])؛ لم يُنفَّذ.
  suggested,
}

/// موضع أساليب المستخدم في المشروع (مصدرها `MethodLibrary`).
const String userMethodsOrigin =
    'android_app/lib/brain/method_library.dart (MethodLibrary, idrici_methods.json)';

/// موضع كتالوج الاقتراحات في المشروع.
const String suggestedMethodsOrigin =
    'android_app/lib/nasiyah/nasiyah_method_suggester.dart (methodSuggestionCatalog)';

class MethodEntry {
  const MethodEntry._({
    required this.id,
    required this.name,
    required this.kind,
    required this.origin,
    required this.source,
  });

  /// أسلوب من مكتبة المستخدم: المعرّف والاسم من [MethodRecord] نفسه.
  factory MethodEntry.fromRecord(MethodRecord record) => MethodEntry._(
        id: record.id,
        name: record.name,
        kind: MethodKind.userLibrary,
        origin: userMethodsOrigin,
        source: record,
      );

  /// أسلوب منفَّذ: [origin] هو حقل `where` الأصلي حرفياً. المعرّف مشتق من
  /// الاسم بدالة التوحيد الموجودة ([normalizeMethodName]) ولا يُخزَّن.
  factory MethodEntry.fromRegistered(RegisteredMethod method) => MethodEntry._(
        id: 'builtin:${normalizeMethodName(method.name)}',
        name: method.name,
        kind: MethodKind.builtIn,
        origin: method.where,
        source: method,
      );

  /// اقتراح من الكتالوج: المعرّف والاسم من [MethodSuggestion] نفسه.
  factory MethodEntry.fromSuggestion(MethodSuggestion suggestion) =>
      MethodEntry._(
        id: suggestion.id,
        name: suggestion.methodName,
        kind: MethodKind.suggested,
        origin: suggestedMethodsOrigin,
        source: suggestion,
      );

  final String id;
  final String name;
  final MethodKind kind;

  /// أين يوجد الأصل في المشروع.
  final String origin;

  /// الكائن الأصلي بلا نسخ.
  final Object source;

  MethodRecord? get userRecord {
    final s = source;
    return s is MethodRecord ? s : null;
  }

  RegisteredMethod? get registered {
    final s = source;
    return s is RegisteredMethod ? s : null;
  }

  MethodSuggestion? get suggestion {
    final s = source;
    return s is MethodSuggestion ? s : null;
  }
}

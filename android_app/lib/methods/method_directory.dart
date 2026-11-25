import '../brain/method_library.dart';
import '../nasiyah/nasiyah_capability_gap_detector.dart';
import '../nasiyah/nasiyah_method_suggester.dart';
import 'method_entry.dart';

/// C22 — نقطة الوصول الموحَّدة إلى الأساليب الموجودة في المشروع.
///
/// **ليست مكتبة جديدة**: لا تخزّن ولا تكتب ولا تنفّذ ولا تضيف أسلوباً أو
/// خوارزمية. كل دالة تقرأ من الأصل مباشرة وتغلّفه بـ[MethodEntry]:
///  * أساليب المستخدم ← [MethodLibrary.load] (السجل `idrici_methods.json`)؛
///  * الأساليب المنفَّذة ← [builtInRegisteredMethods] (C21)؛
///  * الاقتراحات الاستشارية ← [methodSuggestionCatalog] (C21).
///
/// الإضافة والبحث والشرح والامتحان والحذف تبقى كلها على [MethodLibrary]
/// ([library]) كما هي؛ هذا الصنف لا يكرّرها.
class MethodDirectory {
  const MethodDirectory({
    this.library,
    this.builtInMethods = builtInRegisteredMethods,
    this.catalog = methodSuggestionCatalog,
    this.suggester = const NasiyahMethodSuggester(),
  });

  /// مكتبة المستخدم الحقيقية (اختيارية: بدونها لا أساليب مستخدم).
  final MethodLibrary? library;

  /// تُستبدل في الاختبارات فقط؛ الافتراضي هو السجل الأصلي نفسه.
  final List<RegisteredMethod> builtInMethods;
  final Map<String, List<MethodSuggestion>> catalog;
  final NasiyahMethodSuggester suggester;

  /// الأساليب المنفَّذة فعلاً في الكود.
  List<MethodEntry> builtIn() => [
        for (final method in builtInMethods) MethodEntry.fromRegistered(method),
      ];

  /// اقتراحات الكتالوج (استشارية، لم تُنفَّذ).
  List<MethodEntry> suggested() => [
        for (final list in catalog.values)
          for (final item in list) MethodEntry.fromSuggestion(item),
      ];

  /// أساليب المستخدم من [MethodLibrary.load]. قد يرمي [MethodLibraryException]
  /// كما يفعل الأصل إن كان الملف تالفاً.
  Future<List<MethodEntry>> userMethods({bool force = false}) async {
    final lib = library;
    if (lib == null) return const <MethodEntry>[];
    final records = await lib.load(force: force);
    return [for (final record in records) MethodEntry.fromRecord(record)];
  }

  /// الأساليب الموجودة فعلاً: أساليب المستخدم ثم المنفَّذة. لا تشمل الاقتراحات.
  Future<List<MethodEntry>> existing({bool force = false}) async => [
        ...await userMethods(force: force),
        ...builtIn(),
      ];

  /// يجد مدخلاً بمعرّفه بين الموجودة والاقتراحات، أو `null`.
  Future<MethodEntry?> findById(String id) async {
    for (final entry in [...await existing(), ...suggested()]) {
      if (entry.id == id) return entry;
    }
    return null;
  }

  /// أسماء مكتبة المستخدم كما يطلبها [NasiyahMethodSuggester.suggest]
  /// (`libraryMethodNames`).
  Future<List<String>> libraryNames({bool force = false}) async {
    final lib = library;
    if (lib == null) return const <String>[];
    final records = await lib.load(force: force);
    return [for (final record in records) record.name];
  }

  /// يستدعي مقترِح C21 بالأسماء والسجلات والكتالوج الأصلية نفسها، فلا يحتاج
  /// المُنادي إلى تمرير الأسماء بيده. استشاري فقط.
  Future<MethodSuggestionReport> suggest(CapabilityGapReport gapReport) async =>
      suggester.suggest(
        gapReport: gapReport,
        libraryMethodNames: await libraryNames(),
        builtInMethods: builtInMethods,
        catalog: catalog,
      );
}

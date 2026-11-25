import 'nasiyah_capability_gap_detector.dart';

/// C21 — يقترح أساليب وخوارزميات لمعالجة القدرات الناقصة التي اكتشفها C20.
///
/// الوحدة **استشارية فقط** ونقية بلا قرص ولا شبكة: لا تنزّل ولا تشغّل كوداً
/// خارجياً، ولا تثبّت خوارزمية، ولا تعدّل قدرة في المشروع، ولا تكتب في سجل
/// المحاولات أو الدروس. تقرأ تقرير C20 ([CapabilityGapReport]) وكتالوجاً ثابتاً
/// مكتوباً بيد المطوّر في هذا الملف، وتُرجع اقتراحات لا تُنفَّذ.
///
/// تجنّب التكرار (مطابقة حرفية فقط، بلا تقريب):
///  * أسماء مكتبة الأساليب (C3) التي يمررها المُنادي من `MethodLibrary.load()`؛
///  * الأساليب المنفَّذة فعلاً في المشروع ([builtInRegisteredMethods])؛
///  * ما اقتُرح سلفاً في التقرير نفسه.
/// الاقتراح الذي يطابق اسمه أو اسم خوارزميته أو أحد أسمائه البديلة اسماً مسجَّلاً
/// (بعد توحيد الحروف والمسافات فقط) يُستبعد ويُسجَّل سبب استبعاده.
///
/// قدرة لها أسلوب مسجَّل يعالجها صراحةً (مثل `zip-extract-deflate` بعد C12)
/// تُعرض «مغطّاة» بلا أي اقتراح جديد. وقدرة بلا مدخل في الكتالوج تُعرض
/// «بلا مدخل» ولا يُخترع لها شيء.

/// نوع المصدر.
enum MethodSourceKind { officialDoc, standard, peerReviewed, vendorBlog }

/// مصدر موثوق يسند اقتراحاً. [supports] يصف ما أُخذ منه فعلاً (بصياغتنا لا نقلاً).
class MethodSource {
  const MethodSource({
    required this.title,
    required this.publisher,
    required this.url,
    required this.kind,
    required this.supports,
    required this.checkedOn,
  });

  final String title;
  final String publisher;
  final String url;
  final MethodSourceKind kind;
  final String supports;

  /// تاريخ مراجعة الصفحة (YYYY-MM-DD).
  final String checkedOn;

  Map<String, Object?> toJson() => {
        'title': title,
        'publisher': publisher,
        'url': url,
        'kind': kind.name,
        'supports': supports,
        'checked_on': checkedOn,
      };
}

/// بديل نُظر فيه وسبب عدم اختياره.
class MethodAlternative {
  const MethodAlternative({required this.name, required this.whyNotChosen});

  final String name;
  final String whyNotChosen;

  Map<String, Object?> toJson() => {
        'name': name,
        'why_not_chosen': whyNotChosen,
      };
}

/// اقتراح واحد: أسلوب + خوارزمية لقدرة ناقصة واحدة.
class MethodSuggestion {
  const MethodSuggestion({
    required this.id,
    required this.gapId,
    required this.methodName,
    required this.algorithmName,
    required this.problem,
    required this.howItWorks,
    required this.benefit,
    required this.whyChosen,
    required this.alternatives,
    required this.sources,
    required this.howToVerify,
    this.aliases = const [],
    this.caveats = const [],
    this.notVerified = const [],
    this.requiresNewDependency = false,
    this.requiresNativeCode = false,
  });

  final String id;

  /// معرّف القدرة الناقصة في C9/C20 الذي يعالجه الاقتراح.
  final String gapId;

  /// اسم الأسلوب.
  final String methodName;

  /// اسم الخوارزمية أو الإجراء المحدد.
  final String algorithmName;

  /// أسماء بديلة تُطابَق عند فحص التكرار.
  final List<String> aliases;

  /// المشكلة التي يعالجها.
  final String problem;

  /// طريقة عمله باختصار.
  final String howItWorks;

  /// فائدته لإدريسي.
  final String benefit;

  /// سبب اختياره مقارنة بالبدائل.
  final String whyChosen;
  final List<MethodAlternative> alternatives;

  /// مصادر موثوقة؛ الأول هو الأساس.
  final List<MethodSource> sources;

  /// حدود التصميم المعروفة.
  final List<String> caveats;

  /// ادعاءات في النص **لم** يُتحقق منها من المصدر المذكور (معرفة عامة أو تقدير).
  final List<String> notVerified;

  /// كيف يُتحقق من الاقتراح لاحقاً (عند تنفيذه، لا الآن).
  final String howToVerify;
  final bool requiresNewDependency;
  final bool requiresNativeCode;

  /// كل الحقول الستة المطلوبة غير فارغة ولدى الاقتراح مصدر وبديل.
  bool get hasAllRequiredFields =>
      methodName.trim().isNotEmpty &&
      algorithmName.trim().isNotEmpty &&
      problem.trim().isNotEmpty &&
      howItWorks.trim().isNotEmpty &&
      benefit.trim().isNotEmpty &&
      whyChosen.trim().isNotEmpty &&
      alternatives.isNotEmpty &&
      sources.isNotEmpty &&
      sources.every((s) => s.url.startsWith('https://'));

  Set<String> get nameKeys => {
        normalizeMethodName(methodName),
        normalizeMethodName(algorithmName),
        for (final alias in aliases) normalizeMethodName(alias),
      }..remove('');

  Map<String, Object?> toJson() => {
        'id': id,
        'gap_id': gapId,
        'method_name': methodName,
        'algorithm_name': algorithmName,
        'problem': problem,
        'how_it_works': howItWorks,
        'benefit_for_idrisi': benefit,
        'why_chosen': whyChosen,
        'alternatives': alternatives.map((a) => a.toJson()).toList(),
        'sources': sources.map((s) => s.toJson()).toList(),
        'caveats': caveats,
        'not_verified': notVerified,
        'how_to_verify': howToVerify,
        'requires_new_dependency': requiresNewDependency,
        'requires_native_code': requiresNativeCode,
        'applied': false,
      };
}

/// أسلوب مسجَّل فعلاً (لا يُقترح ثانيةً).
class RegisteredMethod {
  const RegisteredMethod({
    required this.name,
    required this.where,
    this.aliases = const [],
    this.solvesGapIds = const [],
  });

  final String name;

  /// أين يوجد في المشروع.
  final String where;
  final List<String> aliases;

  /// قدرات ناقصة يعالجها هذا الأسلوب صراحةً.
  final List<String> solvesGapIds;

  Set<String> get keys => {
        normalizeMethodName(name),
        for (final alias in aliases) normalizeMethodName(alias),
      }..remove('');
}

/// توحيد اسم للمطابقة: قصّ الأطراف وأحرف صغيرة وطيّ المسافات. لا شيء غير ذلك.
String normalizeMethodName(String value) =>
    value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

enum SuggestionSkipReason {
  /// الاسم موجود في مكتبة الأساليب (C3) على الجهاز.
  libraryRegistered,

  /// الأسلوب منفَّذ فعلاً في المشروع.
  builtInRegistered,

  /// اقتُرح سلفاً لقدرة أخرى في التقرير نفسه.
  alreadySuggestedInReport,
}

class SkippedSuggestion {
  const SkippedSuggestion({
    required this.suggestionId,
    required this.methodName,
    required this.reason,
    required this.matchedName,
  });

  final String suggestionId;
  final String methodName;
  final SuggestionSkipReason reason;
  final String matchedName;

  Map<String, Object?> toJson() => {
        'suggestion_id': suggestionId,
        'method_name': methodName,
        'reason': reason.name,
        'matched_name': matchedName,
      };
}

enum GapSuggestionStatus {
  /// يوجد اقتراح واحد على الأقل.
  suggested,

  /// أسلوب مسجَّل يعالج القدرة؛ لا اقتراح جديد.
  coveredByExisting,

  /// كل ما في الكتالوج مسجَّل أو مقترَح سلفاً.
  allAlreadyRegistered,

  /// لا مدخل للقدرة في الكتالوج؛ لم يُخترع شيء.
  noCatalogEntry,
}

class GapSuggestions {
  GapSuggestions({
    required this.gap,
    required Iterable<MethodSuggestion> suggestions,
    required Iterable<SkippedSuggestion> skipped,
    required this.catalogHasEntry,
    this.coveredBy,
  })  : suggestions = List.unmodifiable(suggestions),
        skipped = List.unmodifiable(skipped);

  final CapabilityGap gap;
  final List<MethodSuggestion> suggestions;
  final List<SkippedSuggestion> skipped;
  final bool catalogHasEntry;
  final RegisteredMethod? coveredBy;

  GapSuggestionStatus get status {
    if (coveredBy != null) return GapSuggestionStatus.coveredByExisting;
    if (suggestions.isNotEmpty) return GapSuggestionStatus.suggested;
    if (!catalogHasEntry) return GapSuggestionStatus.noCatalogEntry;
    return GapSuggestionStatus.allAlreadyRegistered;
  }

  Map<String, Object?> toJson() => {
        'gap_id': gap.id,
        'gap_title': gap.title,
        'gap_status': gap.status,
        'status': status.name,
        'covered_by': coveredBy == null
            ? null
            : {'name': coveredBy!.name, 'where': coveredBy!.where},
        'suggestions': suggestions.map((s) => s.toJson()).toList(),
        'skipped': skipped.map((s) => s.toJson()).toList(),
      };
}

class MethodSuggestionReport {
  MethodSuggestionReport(
    Iterable<GapSuggestions> items, {
    required this.libraryNamesConsulted,
    required this.builtInConsulted,
  }) : items = List.unmodifiable(items);

  final List<GapSuggestions> items;
  final int libraryNamesConsulted;
  final int builtInConsulted;

  /// الوحدة استشارية: لا تطبّق شيئاً ولا تثبّت ولا تجلب كوداً خارجياً.
  bool get appliesChanges => false;
  bool get installsAnything => false;
  bool get fetchesExternalCode => false;

  int get suggestionCount =>
      items.fold(0, (sum, item) => sum + item.suggestions.length);

  int get skippedCount =>
      items.fold(0, (sum, item) => sum + item.skipped.length);

  int _count(GapSuggestionStatus status) =>
      items.where((item) => item.status == status).length;

  Map<String, Object?> toJson() => {
        'format': 1,
        'source': 'C20 capability gaps + curated catalog (sources checked 2026-11-24)',
        'advisory_only': true,
        'applies_changes': appliesChanges,
        'installs_anything': installsAnything,
        'fetches_external_code': fetchesExternalCode,
        'registered_consulted': {
          'library_names': libraryNamesConsulted,
          'built_in': builtInConsulted,
        },
        'summary': {
          'gaps': items.length,
          'suggestions': suggestionCount,
          'skipped_as_registered': skippedCount,
          'covered_by_existing': _count(GapSuggestionStatus.coveredByExisting),
          'no_catalog_entry': _count(GapSuggestionStatus.noCatalogEntry),
        },
        'gaps': items.map((item) => item.toJson()).toList(),
      };

  /// عرض عربي مختصر لكل اقتراح بحقوله الستة.
  String summaryAr() {
    final out = StringBuffer('اقتراحات الأساليب للقدرات الناقصة (استشارية، لم يُنفَّذ شيء)');
    for (final item in items) {
      out.writeln();
      out.writeln('— ${item.gap.id}: ${item.gap.title}');
      switch (item.status) {
        case GapSuggestionStatus.coveredByExisting:
          out.writeln('  مغطّاة بأسلوب مسجَّل: ${item.coveredBy!.name} (${item.coveredBy!.where}).');
        case GapSuggestionStatus.noCatalogEntry:
          out.writeln('  لا مدخل في الكتالوج؛ لم يُقترح شيء.');
        case GapSuggestionStatus.allAlreadyRegistered:
          out.writeln('  كل أساليب الكتالوج مسجَّلة سلفاً؛ لا جديد.');
        case GapSuggestionStatus.suggested:
          for (final s in item.suggestions) {
            out.writeln('  • الأسلوب: ${s.methodName} | الخوارزمية: ${s.algorithmName}');
            out.writeln('    المشكلة: ${s.problem}');
            out.writeln('    طريقة العمل: ${s.howItWorks}');
            out.writeln('    الفائدة لإدريسي: ${s.benefit}');
            out.writeln('    سبب الاختيار: ${s.whyChosen}');
            out.writeln('    المصدر: ${s.sources.first.title} — ${s.sources.first.url}');
          }
      }
    }
    return out.toString();
  }
}

class NasiyahMethodSuggester {
  const NasiyahMethodSuggester();

  MethodSuggestionReport suggest({
    required CapabilityGapReport gapReport,
    Iterable<String> libraryMethodNames = const [],
    Iterable<RegisteredMethod> builtInMethods = builtInRegisteredMethods,
    Map<String, List<MethodSuggestion>> catalog = methodSuggestionCatalog,
  }) {
    final libraryKeys = <String, String>{};
    for (final name in libraryMethodNames) {
      final key = normalizeMethodName(name);
      if (key.isNotEmpty) libraryKeys.putIfAbsent(key, () => name);
    }
    final builtInList = builtInMethods.toList(growable: false);
    final builtInKeys = <String, RegisteredMethod>{};
    for (final method in builtInList) {
      for (final key in method.keys) {
        builtInKeys.putIfAbsent(key, () => method);
      }
    }

    final proposedKeys = <String, String>{};
    final items = <GapSuggestions>[];

    for (final gap in gapReport.gaps) {
      RegisteredMethod? covering;
      for (final method in builtInList) {
        if (method.solvesGapIds.contains(gap.id)) {
          covering = method;
          break;
        }
      }
      final entries = catalog[gap.id];
      if (covering != null) {
        items.add(GapSuggestions(
          gap: gap,
          suggestions: const [],
          skipped: const [],
          catalogHasEntry: entries != null,
          coveredBy: covering,
        ));
        continue;
      }
      if (entries == null) {
        items.add(GapSuggestions(
          gap: gap,
          suggestions: const [],
          skipped: const [],
          catalogHasEntry: false,
        ));
        continue;
      }

      final kept = <MethodSuggestion>[];
      final skipped = <SkippedSuggestion>[];
      for (final suggestion in entries) {
        final skip = _registeredHit(
          suggestion,
          libraryKeys,
          builtInKeys,
          proposedKeys,
        );
        if (skip != null) {
          skipped.add(skip);
          continue;
        }
        kept.add(suggestion);
        for (final key in suggestion.nameKeys) {
          proposedKeys.putIfAbsent(key, () => suggestion.methodName);
        }
      }
      items.add(GapSuggestions(
        gap: gap,
        suggestions: kept,
        skipped: skipped,
        catalogHasEntry: true,
      ));
    }

    return MethodSuggestionReport(
      items,
      libraryNamesConsulted: libraryKeys.length,
      builtInConsulted: builtInList.length,
    );
  }

  static SkippedSuggestion? _registeredHit(
    MethodSuggestion suggestion,
    Map<String, String> libraryKeys,
    Map<String, RegisteredMethod> builtInKeys,
    Map<String, String> proposedKeys,
  ) {
    for (final key in suggestion.nameKeys) {
      final libraryName = libraryKeys[key];
      if (libraryName != null) {
        return SkippedSuggestion(
          suggestionId: suggestion.id,
          methodName: suggestion.methodName,
          reason: SuggestionSkipReason.libraryRegistered,
          matchedName: libraryName,
        );
      }
    }
    for (final key in suggestion.nameKeys) {
      final builtIn = builtInKeys[key];
      if (builtIn != null) {
        return SkippedSuggestion(
          suggestionId: suggestion.id,
          methodName: suggestion.methodName,
          reason: SuggestionSkipReason.builtInRegistered,
          matchedName: builtIn.name,
        );
      }
    }
    for (final key in suggestion.nameKeys) {
      final earlier = proposedKeys[key];
      if (earlier != null) {
        return SkippedSuggestion(
          suggestionId: suggestion.id,
          methodName: suggestion.methodName,
          reason: SuggestionSkipReason.alreadySuggestedInReport,
          matchedName: earlier,
        );
      }
    }
    return null;
  }
}

/// أساليب منفَّذة فعلاً في المشروع (تُراجَع آلياً أمام الملفات في فحص النموذج).
const List<RegisteredMethod> builtInRegisteredMethods = [
  RegisteredMethod(
    name: 'SHA-256 checksum',
    where: 'android_app/pubspec.yaml (crypto) + android_app/lib/backup',
    aliases: ['sha-256', 'sha256', 'sha-256 checksum (package:crypto)'],
  ),
  RegisteredMethod(
    name: 'CRC-32 integrity check',
    where: 'android_app/lib/backup/backup_zip.dart (crc32Update)',
    aliases: ['crc-32', 'crc32', 'crc-32 checksum'],
  ),
  RegisteredMethod(
    name: 'Raw DEFLATE inflate via dart:io ZLibDecoder',
    where: 'android_app/lib/nasiyah/release_zip_reader.dart',
    aliases: ['raw deflate inflate', 'zlibdecoder', 'deflate inflate'],
    solvesGapIds: ['zip-extract-deflate'],
  ),
  RegisteredMethod(
    name: 'Atomic file write (temp file then rename)',
    where: 'android_app/lib/brain/method_library.dart (FileMethodRegistryStore)',
    aliases: ['atomic write', 'temp file then rename'],
  ),
];

const String _checked = '2026-11-24';

/// الكتالوج: معرّف القدرة الناقصة ← اقتراحاتها. لا يُنتَج شيء لمعرّف غير موجود هنا.
const Map<String, List<MethodSuggestion>> methodSuggestionCatalog = {
  'release-publishing': [
    MethodSuggestion(
      id: 'c21-release-tag-draft-publish',
      gapId: 'release-publishing',
      methodName: 'نشر الإصدار عند دفع وسم (Tag-triggered release workflow)',
      algorithmName:
          'مشغّل push على وسم v*.*.* ثم إنشاء الإصدار مسودة وإرفاق الأصول ثم نشره',
      aliases: ['tag-triggered release workflow'],
      problem:
          'لا شيء في المستودع ينشئ إصدارات GitHub، فيجد «حمّل كودي السابق» قائمة إصدارات '
          'فارغة ويعلن أنه لا يوجد إصدار مستقر (أثر الجرد C9).',
      howItWorks:
          'ملف workflow جديد يعمل عند دفع وسم يطابق نمط الإصدار؛ يبني APK الإصدار بخطوات '
          'build-android.yml الموجودة، ثم ينشئ الإصدار بأمر gh release create في حالة '
          'مسودة، يرفع إليه APK وملف المجموع الاختباري، وبعد اكتمال الأصول ينشره غير '
          'مسودة. وسوم الإصدارات التجريبية تُنشر «تجريبية» فتتجاهلها pickStableRelease.',
      benefit:
          'يحصل إدريسي على إصدار مستقر بأصول محددة، فيعمل «حمّل كودي السابق» ويجد '
          '«حدّثني لهذا الكود» ما يقارن به؛ وكل إصدار يُنتَج بالخطوات نفسها بلا تدخل يدوي.',
      whyChosen:
          'الربط بوسم يميّز الإصدار المستقر عن أي دفع عادي، وأمر gh أداة GitHub الرسمية '
          'فلا يُضاف اعتماد على إجراء طرف ثالث يعمل بصلاحيات المستودع. المسودة أولاً '
          'تمنع أن يراه التطبيق قبل اكتمال أصوله.',
      alternatives: [
        MethodAlternative(
          name: 'نشر يدوي من واجهة GitHub',
          whyNotChosen:
              'خطوة بشرية قابلة للنسيان ولا تضمن تطابق الأصول مع الكود المبني.',
        ),
        MethodAlternative(
          name: 'إجراء طرف ثالث من السوق (مثل softprops/action-gh-release)',
          whyNotChosen:
              'يضيف شيفرة خارجية تعمل بصلاحيات المستودع، وتنزيلها محظور الآن، ولا حاجة '
              'إليها ما دام gh يكفي.',
        ),
        MethodAlternative(
          name: 'إصدار عند كل دفع إلى الفرع الرئيسي',
          whyNotChosen: 'يملأ القائمة بإصدارات غير مقصودة ولا يميّز المستقر منها.',
        ),
      ],
      sources: [
        MethodSource(
          title: 'Managing releases in a repository',
          publisher: 'GitHub Docs',
          url:
              'https://docs.github.com/en/repositories/releasing-projects-on-github/managing-releases-in-a-repository',
          kind: MethodSourceKind.officialDoc,
          supports:
              'إنشاء إصدار بأمر gh release create، وخيار التجريبي، والبدء بمسودة ثم النشر بعد إرفاق الأصول.',
          checkedOn: _checked,
        ),
        MethodSource(
          title: 'Triggering a workflow',
          publisher: 'GitHub Docs',
          url:
              'https://docs.github.com/en/actions/using-workflows/triggering-a-workflow',
          kind: MethodSourceKind.officialDoc,
          supports:
              'مرشّحات الفروع والوسوم لحدث push، وأن أحداث GITHUB_TOKEN لا تنشئ تشغيلات جديدة.',
          checkedOn: _checked,
        ),
      ],
      caveats: [
        'نمط الوسم سؤال مفتوح في خطة C10 ولم يُحسم.',
        'أحداث ينتجها GITHUB_TOKEN لا تشغّل workflows أخرى، فلا يُسلسَل مشغّل على حدث النشر.',
      ],
      notVerified: [
        'أن أمر gh متوفر على مشغّلات GitHub المستخدمة (لم يُفحص: لا شبكة).',
      ],
      howToVerify:
          'عند التنفيذ لاحقاً: دفع وسم على مستودع تجريبي، ثم التأكد أن GET /releases يعيد '
          'إصداراً draft=false وprerelease=false بأصوله.',
    ),
  ],
  'installed-version': [
    MethodSuggestion(
      id: 'c21-build-time-version-define',
      gapId: 'installed-version',
      methodName: 'حقن الإصدار وقت البناء (Build-time version injection)',
      algorithmName: 'ثابت وقت الترجمة عبر String.fromEnvironment مع --dart-define',
      aliases: ['build-time version injection', 'dart-define version'],
      problem:
          'التطبيق لا يعرف إصداره المثبَّت (الإصدار مكتوب يدوياً في backup_engine)، فلا '
          'مقارنة ممكنة مع إصدار منشور (أثر الجرد C9).',
      howItWorks:
          'خطوة البناء في CI تمرّر --dart-define=IDRICI_VERSION=وسم_الإصدار بجانب '
          'IDRICI_API_KEY الموجود أصلاً، وتقرأ الشيفرة القيمة بـ const String.fromEnvironment '
          'مع قيمة افتراضية فارغة. القيمة الفارغة تعني «مجهول» لا «مساوٍ» ولا «أقدم». '
          'يجب أن يكون الاستدعاء const وإلا فُقدت القيمة.',
      benefit:
          'هوية الإصدار تنتقل مع الملف المبني نفسه بلا اعتماد جديد في pubspec، وبهذا يُجاب '
          'سؤال C10 المفتوح (الحقن أم حزمة).',
      whyChosen:
          'يطابق نمط CI الحالي (تمرير --dart-define)، ولا يضيف اعتماداً لم يُتحقق منه.',
      alternatives: [
        MethodAlternative(
          name: 'حزمة package_info_plus',
          whyNotChosen:
              'تقرأ هوية الحزمة المثبَّتة فعلاً وهي أصدق، لكنها اعتماد جديد لم يُتحقق من '
              'رقم نسخته على pub.dev؛ تبقى البديل إن ظهر اختلاف بين الوسم والـ APK.',
        ),
        MethodAlternative(
          name: 'ثابت مكتوب يدوياً (الحالة الحالية)',
          whyNotChosen: 'ينحرف عن الإصدار الفعلي ويحتاج تعديلاً مع كل إصدار.',
        ),
        MethodAlternative(
          name: 'قراءة pubspec.yaml وقت التشغيل',
          whyNotChosen:
              'الملف ليس مما يُشحن في التطبيق: أصول pubspec الحالية assets/avatar فقط.',
        ),
      ],
      sources: [
        MethodSource(
          title: 'String.fromEnvironment constructor',
          publisher: 'Dart API reference (api.dart.dev)',
          url: 'https://api.dart.dev/dev/dart-core/String/String.fromEnvironment.html',
          kind: MethodSourceKind.officialDoc,
          supports:
              'القيمة تأتي من بيئة الترجمة، والقيمة الافتراضية فارغة، والاستدعاء مضمون فقط حين يكون const.',
          checkedOn: _checked,
        ),
      ],
      caveats: [
        'من يبني بلا التعريف يحصل على «مجهول».',
        'القيمة المحقونة لا تُقارَن تلقائياً برقم النسخة داخل manifest الـ APK.',
      ],
      notVerified: [
        'أن flutter build apk يمرّر --dart-define إلى const String.fromEnvironment كما وُصف (لم يُشغَّل بناء).',
      ],
      howToVerify:
          'عند التنفيذ لاحقاً: اختبار وحدة بمزوّد إصدار مُحقَن، وبناء APK بقيمة معروفة '
          'والتأكد أن التطبيق يعرضها.',
    ),
    MethodSuggestion(
      id: 'c21-semver-precedence',
      gapId: 'installed-version',
      methodName: 'مقارنة الإصدارات الدلالية (SemVer precedence)',
      algorithmName:
          'تفكيك MAJOR.MINOR.PATCH[-pre][+build] ومقارنة عددية بالترتيب مع تجاهل بيانات البناء',
      aliases: ['semver precedence', 'semantic version comparison'],
      problem:
          'حتى مع معرفة الإصدار المثبَّت لا توجد طريقة تحدد هل الوسم المنشور أحدث أم مساوٍ '
          'أم أقدم؛ واختبار نجاح خطوة installed-version في C10 يطلب الحالات: مساوٍ وأقدم '
          'وأحدث ومشوَّه.',
      howItWorks:
          'يُفكَّك كل إصدار إلى ثلاثة أعداد صحيحة وسلسلة تجريبية اختيارية. تُقارَن الأعداد '
          'عددياً من اليسار؛ عند تساويها يكون الإصدار التجريبي أدنى من العادي، وتُقارَن '
          'الحقول التجريبية حقلاً حقلاً (العددي أدنى من النصي). تُهمَل بيانات البناء بعد '
          'علامة +. أي نص لا يطابق الصيغة يُرفض «مشوَّهاً» ولا يُخمَّن.',
      benefit:
          'قرار «هل يوجد تحديث» يصير حتمياً وقابلاً للاختبار بلا جهاز، ويمنع عرض تحديث '
          'إلى إصدار أقدم.',
      whyChosen:
          'مواصفة منشورة محددة القواعد، تُنفَّذ بدالة نقية صغيرة بلا اعتماد، وتعطي الحالات '
          'الأربع التي يطلبها اختبار C10.',
      alternatives: [
        MethodAlternative(
          name: 'مقارنة النصوص حرفياً',
          whyNotChosen: 'تخطئ: ترى 0.10.0 أقدم من 0.9.0.',
        ),
        MethodAlternative(
          name: 'المقارنة برقم البناء (versionCode) وحده',
          whyNotChosen:
              'لا يظهر في وسم الإصدار ما لم يُدرَج فيه، ويفقد معنى التوافق بين الإصدارات.',
        ),
        MethodAlternative(
          name: 'المقارنة بتاريخ النشر',
          whyNotChosen: 'إعادة نشر إصدار قديم تجعله يبدو أحدث.',
        ),
      ],
      sources: [
        MethodSource(
          title: 'Semantic Versioning 2.0.0',
          publisher: 'semver.org',
          url: 'https://semver.org/',
          kind: MethodSourceKind.standard,
          supports:
              'قواعد الأسبقية: مقارنة عددية للأجزاء الثلاثة، والتجريبي أدنى من العادي، وتجاهل بيانات البناء.',
          checkedOn: _checked,
        ),
      ],
      caveats: [
        'الوسم v1.2.3 ليس إصداراً دلالياً بحرفه؛ تُزال البادئة v صراحةً قبل التفكيك، وهذا قرار تصميم خارج المواصفة.',
        'بيانات البناء بعد + تُهمَل وفق المواصفة، فنسخة pubspec الحالية 0.3.0+3 لا تُميَّز عن 0.3.0+4 بهذه المقارنة.',
      ],
      howToVerify:
          'عند التنفيذ لاحقاً: اختبارات وحدة على أمثلة المواصفة (مثل 1.0.0-alpha < 1.0.0 '
          'و0.9.0 < 0.10.0) وعلى نصوص مشوَّهة.',
    ),
  ],
  'apply-update': [
    MethodSuggestion(
      id: 'c21-package-installer-session',
      gapId: 'apply-update',
      methodName: 'تثبيت عبر جلسة PackageInstaller (Session-based APK install)',
      algorithmName:
          'إنشاء جلسة MODE_FULL_INSTALL ثم كتابة APK ثم commit مع مستقبل حالة وتأكيد المستخدم',
      aliases: ['packageinstaller session', 'session-based apk install'],
      problem:
          'تغيير كود التطبيق المثبَّت يحتاج مساراً لتثبيت APK؛ الموجود الآن ذكر .apk فقط '
          'بلا إذن ولا مثبِّت (حالة partial في C9).',
      howItWorks:
          'كود Kotlin أصلي على نمط SafFileWriter ينشئ جلسة عبر PackageInstaller، ويكتب '
          'إليها ملف APK المنزَّل والمتحقَّق منه، ثم يعمل commit مع IntentSender. يعرض '
          'النظام نافذة تأكيد للمستخدم، ويصل المستقبلَ رمز حالة النتيجة، فتمرره قناة '
          'النظام الأصلي إلى Dart.',
      benefit:
          'تتحول «حدّثني لهذا الكود» من إشعار إلى تثبيت فعلي بنتيجة معروفة، ويبقى القرار '
          'النهائي بيد المستخدم.',
      whyChosen:
          'واجهة الجلسات هي واجهة التثبيت البرمجي المعتمدة في Android وتوفر مستقبل حالة، '
          'وبنية القناة الأصلية موجودة أصلاً في المشروع (حزمة saf).',
      alternatives: [
        MethodAlternative(
          name: 'نية ACTION_VIEW أو ACTION_INSTALL_PACKAGE مع FileProvider',
          whyNotChosen:
              'أبسط لكن نتيجتها أقل تفصيلاً (تقدير لم يُتحقق منه)؛ تصلح بديلاً إن تعذّر مسار الجلسات.',
        ),
        MethodAlternative(
          name: 'حفظ APK وترك التثبيت اليدوي للمستخدم',
          whyNotChosen:
              'بلا شيفرة أصلية ولا إذن، لكنه يُبقي نصف غاية الناصية إشعاراً؛ يصلح احتياطاً.',
        ),
        MethodAlternative(
          name: 'تثبيت صامت',
          whyNotChosen:
              'يتطلب صلاحيات نظام أو مالك جهاز لا يملكها تطبيق عادي (تقدير لم يُتحقق منه).',
        ),
      ],
      sources: [
        MethodSource(
          title: 'PackageInstaller',
          publisher: 'Android Developers (API reference)',
          url: 'https://developer.android.com/reference/android/content/pm/PackageInstaller',
          kind: MethodSourceKind.officialDoc,
          supports:
              'إنشاء الجلسات وفتحها، وأوضاع MODE_FULL_INSTALL، وتمرير مستقبل حالة عند الالتزام.',
          checkedOn: _checked,
        ),
      ],
      caveats: [
        'شيفرة Kotlin الجديدة تحتاج تمديد خطوة نسخ الحزم الأصلية (tools/patch_android_saf.py أو نظيرتها)، وهو سؤال مفتوح في C10.',
      ],
      notVerified: [
        'أن تحديث التطبيق المثبَّت يشترط توقيع APK بالمفتاح نفسه (معرفة عامة بأندرويد لم تُراجَع هنا).',
        'مقارنة نتيجة مسار النية بمسار الجلسات، وعدم إمكان التثبيت الصامت (تقديران).',
      ],
      howToVerify:
          'عند التنفيذ لاحقاً: اختبار JVM للمغلِّف الأصلي على نمط C-sg-native-writer-test، '
          'ثم تجربة على جهاز حقيقي بـ APK موقَّع بالمفتاح نفسه.',
      requiresNativeCode: true,
    ),
    MethodSuggestion(
      id: 'c21-install-permission-gate',
      gapId: 'apply-update',
      methodName: 'بوابة إذن تثبيت التطبيقات غير المعروفة (Install-permission gate)',
      algorithmName:
          'فحص canRequestPackageInstalls ثم توجيه المستخدم إلى ACTION_MANAGE_UNKNOWN_APP_SOURCES ثم إعادة الفحص',
      aliases: ['install-permission gate', 'unknown app sources gate'],
      problem:
          'لا إعلان لإذن REQUEST_INSTALL_PACKAGES ولا فحص له، وهو الجزء المفقود في حالة '
          'partial للقدرة apply-update.',
      howItWorks:
          'يُعلَن الإذن في manifest، وقبل أي تثبيت يُستدعى canRequestPackageInstalls. إن أعاد '
          'false يُعرض شرح عربي قصير وزر يفتح شاشة الإذن لهذا التطبيق، وعند عودة المستخدم '
          'يُعاد الفحص، ولا يُحاوَل التثبيت قبل أن يصير الجواب true.',
      benefit:
          'لا تُرفض المحاولة بعد تنزيل ملف كبير؛ يعرف المستخدم لماذا يُطلب منه الإذن، '
          'والإذن بيده ويستطيع سحبه في أي وقت.',
      whyChosen:
          'هو المسار الذي تصفه مدونة مطوري Android لهذا الإذن، ويمنع الفشل المتأخر، ولا '
          'يفعل شيئاً بلا موافقة المستخدم.',
      alternatives: [
        MethodAlternative(
          name: 'ترك النظام يحجب الطلب ويعرض نافذته',
          whyNotChosen:
              'يعمل (يُحجب الطلب وتظهر نافذة بخيار فتح الإعدادات) لكن بعد التنزيل وبلا شرح من التطبيق.',
        ),
        MethodAlternative(
          name: 'عدم طلب الإذن والاكتفاء بحفظ APK',
          whyNotChosen: 'يلغي غاية التحديث من داخل التطبيق.',
        ),
      ],
      sources: [
        MethodSource(
          title: 'Making it safer to get apps on Android O',
          publisher: 'Android Developers Blog',
          url:
              'https://android-developers.googleblog.com/2017/08/making-it-safer-to-get-apps-on-android-o.html',
          kind: MethodSourceKind.vendorBlog,
          supports:
              'إعلان REQUEST_INSTALL_PACKAGES، وفحص canRequestPackageInstalls، وتوجيه المستخدم بـ ACTION_MANAGE_UNKNOWN_APP_SOURCES، وتنبيه سياسات Google Play.',
          checkedOn: _checked,
        ),
      ],
      caveats: [
        'لو وُزّع التطبيق عبر Google Play فسياساته تعدّ تحديث التطبيق نفسه غير مناسب في الغالب؛ التوزيع الحالي عبر GitHub.',
        'يُضاف الإذن إلى قائمة الأذونات التي تحقنها خطوة «Add Android permissions» في build-android.yml (خارج مجلد nasiyah).',
      ],
      howToVerify:
          'عند التنفيذ لاحقاً: اختبار وحدة بمزوّد إذن مُحقَن (مسموح/ممنوع/عاد بعد الإعدادات)، '
          'وتجربة على جهاز.',
      requiresNativeCode: true,
    ),
  ],
  'update-action': [
    MethodSuggestion(
      id: 'c21-update-flow-state-machine',
      gapId: 'update-action',
      methodName: 'آلة حالات محدودة لمسار التحديث (Finite-state machine)',
      algorithmName:
          'جدول انتقالات صريح: فحص ثم مقارنة ثم تنزيل ثم تحقق ثم إذن ثم تأكيد ثم تثبيت',
      aliases: ['finite-state machine', 'update flow state machine'],
      problem:
          'زر «حدّثني لهذا الكود» مجرد إشعار؛ ومساره الكامل يمر بالشبكة والملفات والإذن '
          'ونافذة النظام، وكل خطوة قد تفشل أو تُلغى.',
      howItWorks:
          'تُعرَّف حالات (خامل، فحص، لا تحديث، تحديث متاح، تنزيل، تحقق، بانتظار الإذن، '
          'بانتظار التأكيد، تثبيت، تم، فشل، أُلغي) وجدول يحدد الانتقال المسموح لكل حدث؛ أي '
          'حدث غير مسموح من حالة ما يُرفض ولا يغيّر الحالة. تعرض الواجهة الحالة الحالية '
          'فقط، ولا يبدأ التثبيت إلا من «بانتظار التأكيد» بعد ضغط المستخدم.',
      benefit:
          'كل انتقال يُختبر بدالة نقية بلا جهاز ولا شبكة، ويُحدَّد سلوك الفشل والإلغاء '
          'مسبقاً فلا يبقى مربع التقدم عالقاً.',
      whyChosen:
          'المسار خطي لكن فروع فشله كثيرة؛ جدول انتقالات صغير يكفيه، ويماثل أسلوب '
          'التعدادات الصريحة المستخدم في المشروع (مثل NasiyahLoadStatus).',
      alternatives: [
        MethodAlternative(
          name: 'دالة async واحدة داخل القائمة',
          whyNotChosen:
              'تُخفي الحالات الوسيطة ويصعب اختبار الفشل والإلغاء فيها بلا جهاز.',
        ),
        MethodAlternative(
          name: 'مخططات حالات هرمية كاملة أو حزمة إدارة حالة',
          whyNotChosen:
              'التداخل والتزامن لا يحتاجهما مسار خطي، وأي حزمة اعتماد جديد.',
        ),
      ],
      sources: [
        MethodSource(
          title: 'Statecharts: a visual formalism for complex systems',
          publisher: 'D. Harel, Science of Computer Programming 8(3), 1987',
          url: 'https://doi.org/10.1016/0167-6423(87)90035-9',
          kind: MethodSourceKind.peerReviewed,
          supports:
              'أساس مخططات الحالات والانتقالات؛ يُستعمل هنا المجموعة الجزئية المسطحة (حالات وأحداث وانتقالات) فقط.',
          checkedOn: _checked,
        ),
      ],
      caveats: [
        'المصدر ورقة نظرية؛ أسماء الحالات والجدول قراري تصميمي غير معايَر.',
        'يُبنى بعد توفر مدخلاته (المقارنة والتنزيل المتحقَّق والمثبِّت) وإلا بقيت حالات بلا منفِّذ.',
      ],
      howToVerify:
          'عند التنفيذ لاحقاً: اختبار وحدة لكل انتقال مسموح ولكل حدث ممنوع، واختبار أن '
          'التثبيت لا يبدأ إلا من حالة التأكيد.',
    ),
  ],
};

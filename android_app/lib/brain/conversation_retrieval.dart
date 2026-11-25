import 'brain_disable.dart';
import 'brain_search.dart';
import 'brain_storage.dart';
import 'experience_repository.dart';
import 'extraction_deduplicator.dart';
import 'knowledge_repository.dart';
import 'memory_repository.dart';
import 'skill_repository.dart';

/// استرجاع العقل المحلي داخل المحادثة (B126).
///
/// طبقة ربط رقيقة فوق ما هو موجود؛ لا محرك بحث ولا قاعدة ولا جدول ولا
/// ترحيلة جديدة، ولا تغيير في واجهة «مخ الوكيل» ولا في محركات التعلم:
///
///   * البحث بـ[BrainSearchService] نفسه على اتصال [BrainStorage] المشترك
///     (SQLite محلي بالكامل: يعمل دون إنترنت)، وقراءة الصف الكامل بالمستودعات
///     الأربعة الموجودة؛
///   * **الصلة**: يُبنى الاستعلام من كلمات الرسالة المفيدة فقط (بلا كلمات
///     الوظيفة، بحد أقصى [BrainSearchService.maxTerms] كلمات)، ولا يُقبل
///     إلا من طابق عدداً كافياً منها (كقاعدة استرجاع الخادم: كلمتان فأكثر إن
///     كانت الرسالة أربع كلمات فأكثر، وثلث الكلمات على الأقل)؛
///   * **الحالة**: لا يدخل عنصر معطّل ولا مؤرشف ولا محذوف. البحث يستبعدها
///     أصلاً، ثم يُعاد فحص الحالة الحالية من الصف الكامل قبل الاستعمال، فلا
///     يمرّ عنصر عُطّل أو حُذف بين البحث والقراءة؛
///   * **عدم التكرار**: داخل الحزمة (التطابق والتشابه النصي بـ
///     [ExtractionDeduplicator.textSimilar] نفسها)، ومع ما في المحادثة أصلاً
///     ([recentTexts])، ومع ما أُرسل في آخر [repeatWindowTurns] أدوار من
///     المحادثة نفسها. ومع ما يسترجعه الخادم من مخزنه يُسقط الخادم نفسه
///     المشابه عند الاستقبال؛
///   * **الحجم**: [BrainContextLimits] (عدد العناصر والنوع الواحد وطول العنصر
///     والمجموع)، وما يفيض يُحصى بسببه ولا يُرسل؛
///   * **الفصل**: كل عنصر يحمل نوعه (ذكرى/معرفة/تجربة/مهارة) ومصدر تعلّمه
///     ومكان تخزينه (`phone`) وحالته؛ ولا يُدمج مع ما عند الخادم؛
///   * **الخصوصية**: الاسترجاع محلي دائماً، أما **خروج** أي عنصر من الهاتف
///     فتحكمه [BrainContextSharingPolicy] وحدها. المنفَّذة الآن
///     [DenyAllBrainContextSharing]: لا يوجد في المشروع إعداد خصوصية معتمد ولا
///     نافذة موافقة لإرسال العقل المحلي إلى مزوّد ذكاء اصطناعي، فلا يُرسل شيء.
///
/// لا شيء هنا يرمي: كل عطل يُسجَّل في [BrainContextPack.failure] باسم صنفه فقط.

/// حدود حجم الحزمة.
class BrainContextLimits {
  const BrainContextLimits({
    this.maxItems = 6,
    this.maxPerKind = 3,
    this.maxItemChars = 320,
    this.maxTotalChars = 1500,
    this.minTermRatio = 0.34,
    this.candidatePool = 30,
  });

  /// أقصى عدد عناصر في الحزمة.
  final int maxItems;

  /// أقصى عدد من نوع واحد (ذكريات، معرفة...).
  final int maxPerKind;

  /// أقصى طول لنص العنصر الواحد (يُقصّ بعلامة «…»).
  final int maxItemChars;

  /// أقصى مجموع أحرف نصوص العناصر.
  final int maxTotalChars;

  /// أدنى نسبة من كلمات الاستعلام يجب أن يطابقها العنصر.
  final double minTermRatio;

  /// كم مرشحاً يُجلب من البحث قبل التصفية.
  final int candidatePool;
}

/// لماذا لم يُدخَل عنصر في الحزمة.
enum BrainContextOmit {
  /// تطابق ضعيف مع الرسالة.
  weakMatch,

  /// معطّل أو مؤرشف أو محذوف عند إعادة الفحص.
  inactive,

  /// يشبه سراً (كلمة مرور، مفتاح، رمز): يُستبعد كله.
  sensitive,

  /// يكرر عنصراً أفضل منه في الحزمة.
  duplicate,

  /// نصه موجود أصلاً في المحادثة.
  alreadyInConversation,

  /// أُرسل في أدوار المحادثة الأخيرة.
  recentlyShared,

  /// تجاوز حدّ النوع الواحد.
  kindCap,

  /// تجاوز حدّ عدد العناصر.
  itemCap,

  /// تجاوز حدّ المجموع.
  budget,
}

/// لماذا لم يُجرَ استرجاع أصلاً.
enum BrainContextSkip {
  emptyMessage,
  noSearchableTerms,
  storageUnavailable,
  searchFailed,
}

/// عنصر مسترجع جاهز للمحادثة. النوع والمصدر ومكان التخزين حقول منفصلة.
class BrainContextItem {
  const BrainContextItem({
    required this.ref,
    required this.text,
    required this.source,
    required this.status,
    required this.score,
  });

  /// النوع والمعرّف (`memory:<id>` ...).
  final BrainItemRef ref;

  /// نص العنصر المقصوص بحد الطول.
  final String text;

  /// مصدر التعلم كما سُجّل: user / extracted / import / system.
  final String source;

  /// حالة الصف (active، أو proposed/verified/useful/failed للتجارب).
  final String status;

  /// درجة البحث (0..1].
  final double score;

  /// مكان التخزين: الهاتف دائماً هنا.
  String get storage => 'phone';

  /// الشكل المرسَل للخادم (حقول منفصلة، بلا تواريخ ولا بيانات وصفية).
  Map<String, Object?> toWire() => <String, Object?>{
        'kind': ref.kind.label,
        'id': ref.id,
        'storage': storage,
        'source': source,
        'status': status,
        'text': text,
      };
}

/// نتيجة استرجاع رسالة واحدة. غير قابلة للتعديل.
class BrainContextPack {
  const BrainContextPack({
    required this.items,
    required this.omitted,
    required this.terms,
    this.skip,
    this.failure,
  });

  const BrainContextPack.skipped(this.skip, {this.failure})
      : items = const <BrainContextItem>[],
        omitted = const <BrainContextOmit, int>{},
        terms = const <String>[];

  final List<BrainContextItem> items;

  /// أعداد ما أُسقط بسببه (بلا نصوص).
  final Map<BrainContextOmit, int> omitted;

  /// كلمات الاستعلام المستعملة.
  final List<String> terms;

  /// سبب عدم إجراء الاسترجاع إن لم يُجرَ.
  final BrainContextSkip? skip;

  /// اسم صنف الخطأ فقط (بلا رسالة ولا محتوى).
  final String? failure;

  bool get isEmpty => items.isEmpty;

  int get totalChars => items.fold<int>(0, (sum, i) => sum + i.text.length);

  List<String> get refs => [for (final i in items) i.ref.key];
}

/// قرار بوابة الخصوصية.
class BrainContextSharingDecision {
  const BrainContextSharingDecision({
    required this.allowed,
    required this.reason,
    this.kinds,
  });

  /// هل يجوز إرسال عناصر من العقل المحلي مع هذه الرسالة؟
  final bool allowed;

  /// سبب القرار (للتشخيص؛ بلا محتوى).
  final String reason;

  /// إن وُجد: الأنواع المسموح إرسالها فقط (null = كل الأنواع المسموح بها).
  final Set<BrainSearchKind>? kinds;

  static const BrainContextSharingDecision denied =
      BrainContextSharingDecision(allowed: false, reason: 'denied');
}

/// بوابة خروج العقل المحلي إلى مزوّد ذكاء اصطناعي خارجي (عبر الخادم).
///
/// هي المرجع الوحيد: لا يخرج عنصر إلا إذا أجازته. تنفيذ حقيقي يجب أن يقرأ
/// **إعداد الخصوصية المعتمد وموافقة المستخدم** المحفوظين في المشروع، ولا
/// يتجاوزهما. وأي استثناء أثناء القرار يُعامل منعاً.
abstract class BrainContextSharingPolicy {
  const BrainContextSharingPolicy();

  Future<BrainContextSharingDecision> decide();
}

/// المنفَّذ الآن: يمنع دائماً. لا يوجد في المشروع إعداد خصوصية ولا موافقة
/// معتمدة لإرسال محتوى العقل المحلي خارج الجهاز، فلا يُفترض أي منهما.
class DenyAllBrainContextSharing extends BrainContextSharingPolicy {
  const DenyAllBrainContextSharing();

  @override
  Future<BrainContextSharingDecision> decide() async =>
      const BrainContextSharingDecision(
          allowed: false, reason: 'no_approved_consent_setting');
}

/// يسترجع من العقل المحلي ما يخص رسالة واحدة. لا يرسل شيئاً ولا يلمس الشبكة.
class ConversationBrainRetriever {
  ConversationBrainRetriever({
    required BrainStorage storage,
    this.limits = const BrainContextLimits(),
    this.deduplicator = const ExtractionDeduplicator(),
    this.repeatWindowTurns = 3,
    this.maxTrackedConversations = 16,
  }) : _storage = storage;

  final BrainStorage _storage;
  final BrainContextLimits limits;
  final ExtractionDeduplicator deduplicator;

  /// عدد الأدوار الأخيرة التي لا يُعاد فيها إرسال العنصر نفسه.
  final int repeatWindowTurns;
  final int maxTrackedConversations;

  // ما أُرسل فعلاً لكل محادثة: قائمة بمراجع كل دور (الأحدث أخيراً). في الذاكرة
  // فقط؛ لا تُكتب في أي قاعدة.
  final Map<String, List<Set<String>>> _shown = <String, List<Set<String>>>{};

  /// يسجّل أن [refs] أُرسلت فعلاً في هذه المحادثة (يُستدعى بعد القرار بالسماح
  /// فقط؛ فما لم يُرسل لا يُحتسب مُرسَلاً).
  void markShared(String conversationId, Iterable<String> refs) {
    final id = conversationId.trim();
    if (id.isEmpty) return;
    final turns = _shown.remove(id) ?? <Set<String>>[];
    turns.add(refs.toSet());
    while (turns.length > repeatWindowTurns) {
      turns.removeAt(0);
    }
    _shown[id] = turns; // آخر محادثة استُعملت تُعاد إلى النهاية
    while (_shown.length > maxTrackedConversations) {
      _shown.remove(_shown.keys.first);
    }
  }

  Set<String> _recentlyShared(String conversationId) {
    final turns = _shown[conversationId.trim()];
    if (turns == null) return const <String>{};
    return {for (final t in turns) ...t};
  }

  /// يسترجع العناصر ذات الصلة بـ[message].
  ///
  /// [recentTexts]: نصوص المحادثة السابقة (دون الرسالة الحالية) لإسقاط ما هو
  /// فيها أصلاً. لا يرمي أبداً.
  Future<BrainContextPack> retrieve({
    required String conversationId,
    required String message,
    Iterable<String> recentTexts = const <String>[],
  }) async {
    try {
      if (message.trim().isEmpty) {
        return const BrainContextPack.skipped(BrainContextSkip.emptyMessage);
      }
      final terms = queryTermsFor(message);
      if (terms.isEmpty) {
        return const BrainContextPack.skipped(
            BrainContextSkip.noSearchableTerms);
      }

      try {
        final status = await _storage.initialize();
        if (!status.isInitialized) {
          return BrainContextPack.skipped(BrainContextSkip.storageUnavailable,
              failure: status.error?.runtimeType.toString());
        }
      } catch (e) {
        return BrainContextPack.skipped(BrainContextSkip.storageUnavailable,
            failure: e.runtimeType.toString());
      }

      final db = _storage.database;
      final List<BrainSearchResult> hits;
      try {
        // الإعدادات الافتراضية للخدمة: بلا مؤرشف وبلا معطّل.
        hits = BrainSearchService(db)
            .search(terms.join(' '), limit: limits.candidatePool);
      } catch (e) {
        return BrainContextPack.skipped(BrainContextSkip.searchFailed,
            failure: e.runtimeType.toString());
      }

      final omitted = <BrainContextOmit, int>{};
      void omit(BrainContextOmit why) =>
          omitted[why] = (omitted[why] ?? 0) + 1;

      final needed = terms.length >= 4 ? 2 : 1;
      final recent = [
        for (final t in recentTexts)
          if (t.trim().isNotEmpty) t,
      ];
      final shownBefore = _recentlyShared(conversationId);
      final memories = MemoryRepository(db);
      final knowledge = KnowledgeRepository(db);
      final experiences = ExperienceRepository(db);
      final skills = SkillRepository(db);

      final kept = <BrainContextItem>[];
      final perKind = <BrainSearchKind, int>{};
      var used = 0;

      for (final hit in hits) {
        // (1) الصلة بالرسالة.
        final ratio =
            hit.totalTerms == 0 ? 0.0 : hit.matchedTerms / hit.totalTerms;
        if (hit.matchedTerms < needed || ratio < limits.minTermRatio) {
          omit(BrainContextOmit.weakMatch);
          continue;
        }
        if (kept.length >= limits.maxItems) {
          omit(BrainContextOmit.itemCap);
          continue;
        }

        final ref = BrainItemRef(hit.kind, hit.id);
        if (shownBefore.contains(ref.key)) {
          omit(BrainContextOmit.recentlyShared);
          continue;
        }

        // (2) إعادة فحص الحالة الحالية وقراءة الصف الكامل.
        final loaded = _load(hit, memories, knowledge, experiences, skills);
        if (loaded == null) {
          omit(BrainContextOmit.inactive);
          continue;
        }

        // (3) الأسرار: يُستبعد العنصر كله.
        if (_sensitive.hasMatch(loaded.text)) {
          omit(BrainContextOmit.sensitive);
          continue;
        }

        final text = _clip(loaded.text, limits.maxItemChars);
        if (text.isEmpty) {
          omit(BrainContextOmit.inactive);
          continue;
        }

        // (4) التكرار: مع المحادثة ومع الحزمة.
        if (recent.any((r) => deduplicator.textSimilar(text, r))) {
          omit(BrainContextOmit.alreadyInConversation);
          continue;
        }
        if (kept.any((k) => deduplicator.textSimilar(text, k.text))) {
          omit(BrainContextOmit.duplicate);
          continue;
        }

        // (5) الحجم.
        if ((perKind[hit.kind] ?? 0) >= limits.maxPerKind) {
          omit(BrainContextOmit.kindCap);
          continue;
        }
        if (used + text.length > limits.maxTotalChars) {
          omit(BrainContextOmit.budget);
          continue;
        }

        kept.add(BrainContextItem(
          ref: ref,
          text: text,
          source: loaded.source,
          status: loaded.status,
          score: hit.score,
        ));
        perKind[hit.kind] = (perKind[hit.kind] ?? 0) + 1;
        used += text.length;
      }

      return BrainContextPack(
        items: List.unmodifiable(kept),
        omitted: Map.unmodifiable(omitted),
        terms: List.unmodifiable(terms),
      );
    } catch (e) {
      return BrainContextPack.skipped(BrainContextSkip.searchFailed,
          failure: e.runtimeType.toString());
    }
  }

  /// الصف الكامل بحالته الحالية، أو null إن لم يعد صالحاً (محذوف/معطّل/مؤرشف).
  _Loaded? _load(
    BrainSearchResult hit,
    MemoryRepository memories,
    KnowledgeRepository knowledge,
    ExperienceRepository experiences,
    SkillRepository skills,
  ) {
    try {
      switch (hit.kind) {
        case BrainSearchKind.memory:
          final m = memories.getById(hit.id);
          if (m == null || m.isDisabled || m.status.dbValue == 'archived') {
            return null;
          }
          return _Loaded(m.content, m.source.dbValue, m.status.dbValue);
        case BrainSearchKind.knowledge:
          final k = knowledge.getById(hit.id);
          if (k == null || k.isDisabled || k.status.dbValue == 'archived') {
            return null;
          }
          return _Loaded(
              '${k.title}: ${k.content}', k.source.dbValue, k.status.dbValue);
        case BrainSearchKind.experience:
          final e = experiences.getById(hit.id);
          if (e == null || e.isDisabled) return null;
          final outcome = e.outcome.trim().isEmpty ? '' : ' (${e.outcome})';
          return _Loaded('${e.title}: ${e.content}$outcome', e.source.dbValue,
              e.status.dbValue);
        case BrainSearchKind.skill:
          final s = skills.getById(hit.id);
          if (s == null || s.isDisabled || s.status.dbValue == 'archived') {
            return null;
          }
          final desc = s.description.trim().isEmpty ? '' : ' ${s.description}.';
          return _Loaded('${s.name}:$desc ${s.content}', s.source.dbValue,
              s.status.dbValue);
      }
    } catch (_) {
      return null;
    }
  }

  // ---- بناء الاستعلام ----------------------------------------------------

  /// أقصى طول للرسالة يُنظر إليه عند استخراج الكلمات.
  static const int maxMessageRunes = 600;

  /// أقصى طول للكلمة الواحدة: 8 كلمات × 24 + 7 فواصل = 199 ≤ 200.
  static const int maxTermRunes = 24;

  /// كلمات الاستعلام من الرسالة: تطبيع المحرك نفسه، ثم حذف كلمات الوظيفة
  /// والقصير جداً، وإزالة «ال» التعريف من الطويل (كي تطابق «الاعدادات»
  /// «اعدادات»)، وإبقاء أطول [BrainSearchService.maxTerms] كلمات بترتيبها.
  /// عامة وثابتة ليراها الاختبار.
  static List<String> queryTermsFor(String message) {
    final clipped = String.fromCharCodes(message.runes.take(maxMessageRunes));
    final out = <String>[];
    for (final raw in BrainSearchService.normalizeQueryTerms(clipped)) {
      var t = _edge.hasMatch(raw) ? raw.replaceAll(_edge, '') : raw;
      if (t.runes.length < 2) continue;
      if (t.runes.length >= 5 && t.startsWith('\u0627\u0644')) {
        t = t.substring(2);
      }
      if (_stopWords.contains(t) || t.runes.length < 2) continue;
      // طول الكلمة محدود كي يبقى الاستعلام كله دون حدّ المحرك (200 حرف).
      if (t.runes.length > maxTermRunes) {
        t = String.fromCharCodes(t.runes.take(maxTermRunes));
      }
      if (!out.contains(t)) out.add(t);
    }
    if (out.length <= BrainSearchService.maxTerms) return out;
    final order = List<int>.generate(out.length, (i) => i)
      ..sort((a, b) {
        final byLen = out[b].runes.length.compareTo(out[a].runes.length);
        return byLen != 0 ? byLen : a.compareTo(b);
      });
    final keep = order.take(BrainSearchService.maxTerms).toList()..sort();
    return [for (final i in keep) out[i]];
  }

  /// هل يشبه النص سراً (كلمة مرور، مفتاح، رمز، رقم بطاقة)؟ يستعمله الاسترجاع
  /// نفسه لاستبعاد العناصر، وتستعمله قائمة التعلم المؤجلة (C5A) كي لا تحفظ
  /// سؤالاً يشبه سراً. النمط واحد فلا يتباعد المعياران.
  static bool looksSensitive(String text) => _sensitive.hasMatch(text);

  static String _clip(String text, int max) {
    final flat = text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).join(' ');
    final runes = flat.runes.toList();
    if (runes.length <= max) return flat;
    return '${String.fromCharCodes(runes.take(max - 1))}\u2026';
  }

  // علامات على أطراف الكلمة تُحذف (النقطة والشرطة وغيرها مما لا يزيله المحرك).
  static final RegExp _edge =
      RegExp(r'^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$', unicode: true);

  // كلمات وظيفية عربية وإنجليزية شائعة. تُكتب بالصورة الأصلية ثم تُطبَّع
  // بتطبيع المحرك نفسه (توحيد الألف والياء والتاء المربوطة) فتطابق الاستعلام.
  static final Set<String> _stopWords = <String>{
    for (final w in _stopWordsRaw)
      ...BrainSearchService.normalizeQueryTerms(w),
  };

  static const List<String> _stopWordsRaw = [
    // عربية
    '\u0645\u0627', '\u0645\u0627\u0630\u0627', '\u0645\u0646',
    '\u0645\u0646\u0630', '\u0627\u0646', '\u0625\u0646',
    '\u0623\u0646', '\u0647\u0644', '\u0644\u0645\u0627\u0630\u0627',
    '\u0643\u064A\u0641', '\u0627\u064A\u0646', '\u0623\u064A\u0646',
    '\u0645\u062A\u0649', '\u0647\u0630\u0627', '\u0647\u0630\u0647',
    '\u0630\u0644\u0643', '\u062A\u0644\u0643', '\u0647\u0648',
    '\u0647\u064A', '\u0647\u0645', '\u0627\u0646\u0627', '\u0623\u0646\u0627',
    '\u0627\u0646\u062A', '\u0623\u0646\u062A', '\u0646\u062D\u0646',
    '\u0641\u064A', '\u0639\u0644\u0649', '\u0639\u0646', '\u0645\u0639',
    '\u0627\u0644\u0649', '\u0625\u0644\u0649', '\u0644\u0643\u0646',
    '\u0644\u0627', '\u0644\u0645', '\u0644\u0646', '\u0642\u062F',
    '\u0643\u0627\u0646', '\u0643\u0627\u0646\u062A', '\u064A\u0643\u0648\u0646',
    '\u0643\u0644', '\u0628\u0639\u0636', '\u0627\u0630\u0627', '\u0625\u0630\u0627',
    '\u062B\u0645', '\u0623\u0648', '\u0627\u0648', '\u0628\u0644',
    '\u062D\u062A\u0649', '\u0639\u0646\u062F', '\u0647\u0646\u0627',
    '\u0647\u0646\u0627\u0643', '\u0627\u0644\u0630\u064A', '\u0627\u0644\u062A\u064A',
    '\u0645\u0627\u0632\u0627\u0644', '\u0628\u0639\u062F', '\u0642\u0628\u0644',
    '\u0627\u0631\u064A\u062F', '\u0623\u0631\u064A\u062F', '\u0627\u0628\u063A\u0649',
    '\u0645\u0645\u0643\u0646', '\u0627\u0644\u0645\u0645\u0643\u0646',
    '\u064A\u0645\u0643\u0646\u0643', '\u0627\u0631\u062C\u0648', '\u0645\u0646\u0643',
    '\u0644\u064A', '\u0644\u0646\u0627', '\u0644\u0647', '\u0644\u0647\u0627',
    // إنجليزية
    'the', 'a', 'an', 'is', 'are', 'was', 'were', 'be', 'been', 'am',
    'do', 'does', 'did', 'have', 'has', 'had', 'what', 'which', 'who',
    'whom', 'how', 'why', 'when', 'where', 'this', 'that', 'these',
    'those', 'and', 'or', 'but', 'if', 'then', 'so', 'of', 'to', 'in',
    'on', 'at', 'for', 'with', 'about', 'from', 'by', 'as', 'it', 'its',
    'i', 'me', 'my', 'we', 'our', 'you', 'your', 'he', 'she', 'they',
    'them', 'can', 'could', 'would', 'should', 'will', 'shall', 'may',
    'might', 'please', 'tell', 'give', 'show', 'want', 'need',
  ];

  // أسرار وبيانات اعتماد: العنصر الذي يشبه سراً لا يدخل الحزمة. نسخة محلية
  // محافظة من نمط محرك الاستخلاص (الأصلي خاص بملفه ولا يجوز تعديل محركات
  // التعلم في هذه المهمة).
  static final RegExp _sensitive = RegExp(
      r'(password|passwd|passphrase|api[_ \-]?key|secret|bearer\s+\S+|'
      r'private key|access[_ \-]?token|\bsk-[A-Za-z0-9]{16,}|'
      r'\b(?:\d[ \-]?){13,19}\b|'
      '\u0643\u0644\u0645\u0629 (\u0627\u0644\u0645\u0631\u0648\u0631|\u0627\u0644\u0633\u0631)|'
      '\u0631\u0645\u0632 \u0627\u0644\u062F\u062E\u0648\u0644|'
      '\u0645\u0641\u062A\u0627\u062D(\\s+\u0627\u0644)?\\s*api)',
      caseSensitive: false);
}

class _Loaded {
  const _Loaded(this.text, this.source, this.status);
  final String text;
  final String source;
  final String status;
}

/// ما يُجهَّز لدور واحد: الحزمة المحلية، وقرار الخصوصية، وما يخرج فعلاً.
class BrainContextTurn {
  const BrainContextTurn({
    required this.pack,
    required this.decision,
    required this.wire,
  });

  /// ما استُرجع محلياً (متاح دائماً، ولو بلا إنترنت).
  final BrainContextPack pack;

  /// قرار البوابة، أو null إن لم يكن في الحزمة ما يُسأل عنه.
  final BrainContextSharingDecision? decision;

  /// العناصر التي يجوز إرسالها (فارغة ما لم تسمح البوابة).
  final List<Map<String, Object?>> wire;

  bool get sharedWithProvider => wire.isNotEmpty;

  static const BrainContextTurn none = BrainContextTurn(
    pack: BrainContextPack.skipped(BrainContextSkip.searchFailed),
    decision: null,
    wire: <Map<String, Object?>>[],
  );
}

/// واجهة المحادثة: يسترجع محلياً ثم تقرر البوابة ما يخرج.
class ConversationBrainContext {
  ConversationBrainContext({
    required this.retriever,
    this.policy = const DenyAllBrainContextSharing(),
  });

  final ConversationBrainRetriever retriever;
  final BrainContextSharingPolicy policy;

  /// يجهّز دور المحادثة. لا يرمي أبداً. الاسترجاع المحلي لا يعتمد على الشبكة
  /// ولا على البوابة؛ البوابة تحدد وحدها هل يخرج شيء من الجهاز.
  Future<BrainContextTurn> prepare({
    required String conversationId,
    required String message,
    Iterable<String> recentTexts = const <String>[],
  }) async {
    try {
      final pack = await retriever.retrieve(
        conversationId: conversationId,
        message: message,
        recentTexts: recentTexts,
      );
      if (pack.isEmpty) {
        return BrainContextTurn(
            pack: pack, decision: null, wire: const <Map<String, Object?>>[]);
      }

      BrainContextSharingDecision decision;
      try {
        decision = await policy.decide();
      } catch (_) {
        decision = BrainContextSharingDecision.denied; // العطل منع
      }
      if (!decision.allowed) {
        return BrainContextTurn(
            pack: pack,
            decision: decision,
            wire: const <Map<String, Object?>>[]);
      }

      final allowedKinds = decision.kinds;
      final out = <BrainContextItem>[
        for (final i in pack.items)
          if (allowedKinds == null || allowedKinds.contains(i.ref.kind)) i,
      ];
      if (out.isEmpty) {
        return BrainContextTurn(
            pack: pack,
            decision: decision,
            wire: const <Map<String, Object?>>[]);
      }
      retriever.markShared(conversationId, [for (final i in out) i.ref.key]);
      return BrainContextTurn(
        pack: pack,
        decision: decision,
        wire: List.unmodifiable([for (final i in out) i.toWire()]),
      );
    } catch (_) {
      return BrainContextTurn.none;
    }
  }
}

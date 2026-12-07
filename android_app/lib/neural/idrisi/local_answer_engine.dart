import '../math_logic_adapter.dart';
import 'answer_composer.dart';
import 'arabic_text.dart';
import 'evidence_graph.dart';
import 'idrisi_model.dart';
import 'idrisi_prompt.dart';
import 'subword_tokenizer.dart';

/// كيف وُلّد الجواب المحلي.
enum LocalAnswerMode {
  /// وُلّد بالنموذج العصبي واجتاز فحص التأسيس على الأدلة.
  neural,

  /// وُلّد للنموذج من دون دليل مسترجع؛ يجب التعامل معه كجواب غير متحقق.
  neuralUnverified,

  /// صيغ حتمياً من الأدلة المربوطة (النموذج غير متاح أو لم يجتز الفحص).
  composed,

  /// عملية حسابية حتمية.
  calculated,

  /// لا دليل كافٍ: اعتراف صريح بعدم المعرفة.
  unknown,
}

class LocalAnswer {
  const LocalAnswer({
    required this.text,
    required this.mode,
    required this.intent,
    required this.evidence,
    required this.linkCount,
    this.notes = const [],
  });

  final String text;
  final LocalAnswerMode mode;
  final String intent;
  final List<PlannedEvidence> evidence;
  final int linkCount;
  final List<String> notes;
}

/// محرك الجواب المحلي: أدلة → خطة وربط → مدخل → توليد عصبي → فحص تأسيس → (بديل مُركَّب).
/// لا يتصل بأي شبكة ولا يكتب شيئاً في العقل.
class LocalAnswerEngine {
  const LocalAnswerEngine({
    this.model,
    this.tokenizer,
    this.planner = const EvidencePlanner(),
    this.composer = const AnswerComposer(),
    this.math = const MathLogicAdapter(),
    this.decoder = const IdrisiDecoder(),
    this.templateWords,
    this.acceptAllGeneratedText = true,
  });

  /// كلمات القوالب التي قد يولّدها النموذج دون نسخ (تأتي مع النموذج). عند توفرها
  /// يُرفض أي جواب فيه كلمة ليست منسوخة من الأدلة/السؤال/المحادثة ولا من هذه القائمة
  /// (يكشف النسخ الناقص لكلمات نادرة).
  final Set<String>? templateWords;

  /// وضع تشخيص مؤقت: يعرض أي نص غير فارغ ولّده النموذج دون فحوص الرفض.
  /// اجعله false لإعادة تفعيل فحوص التأسيس والجودة بعد انتهاء الاختبار.
  final bool acceptAllGeneratedText;

  final IdrisiLm? model;
  final SubwordTokenizer? tokenizer;
  final EvidencePlanner planner;
  final AnswerComposer composer;
  final MathLogicAdapter math;
  final IdrisiDecoder decoder;

  bool get neuralAvailable => model != null && tokenizer != null;

  static final RegExp _arith = RegExp(r'[0-9٠-٩][0-9٠-٩\s+\-*/().×÷,٫]*[+\-*/×÷][0-9٠-٩\s+\-*/().×÷,٫]*[0-9٠-٩)]');

  LocalAnswer answer({
    required String question,
    required List<EvidenceItem> candidates,
    List<PromptTurn> history = const [],
  }) {
    final q = question.trim();
    if (q.isEmpty) throw ArgumentError('السؤال فارغ.');

    final calc = _tryArithmetic(q);
    if (calc != null) {
      return LocalAnswer(
          text: calc, mode: LocalAnswerMode.calculated, intent: 'fact',
          evidence: const [], linkCount: 0);
    }

    final recent = history.length > 4 ? history.sublist(history.length - 4) : history;
    final plan = planner.plan(q, candidates, recent);
    final notes = <String>[];

    // Unknown means "no retrieved evidence", not "do not run the model".
    // General factual questions may still use the model's trained parameters;
    // private, time-sensitive and user-specific questions must abstain.
    final generalWithoutEvidence = plan.intent == 'unknown' &&
        _isGeneralKnowledgeQuestion(q);
    if (plan.intent == 'unknown' && !generalWithoutEvidence) {
      return LocalAnswer(
          text: AnswerComposer.unknownText, mode: LocalAnswerMode.unknown,
          intent: plan.intent, evidence: const [], linkCount: 0);
    }

    final m = model;
    final tok = tokenizer;
    if (m != null && tok != null) {
      try {
        final generationIntent = generalWithoutEvidence ? 'fact' : plan.intent;
        final prompt = IdrisiPromptBuilder(tok).build(
            intent: generationIntent, items: plan.toPromptItems(), history: recent, question: q);
        final ids = decoder.generate(m, prompt);
        final text = tok.decode(ids).trim();

        // وضع التشخيص: لا نرفض النص بسبب التأسيس أو الصلة أو الطول أو التكرار.
        // الغرض مشاهدة ما ينتجه النموذج فعلياً قبل أي مرشح. لا يعني ذلك أن الناتج صحيح.
        if (acceptAllGeneratedText && text.isNotEmpty) {
          return LocalAnswer(
              text: text,
              mode: LocalAnswerMode.neuralUnverified,
              intent: generationIntent, evidence: plan.evidence,
              linkCount: plan.linkCount,
              notes: const ['وضع تشخيص: قُبل النص العصبي كما وُلّد دون فحوص رفض؛ صحة الناتج غير متحققة.']);
        }

        final problem = _groundingProblem(text, plan, q, recent,
            allowUnverifiedGeneral: generalWithoutEvidence);
        if (problem == null) {
          return LocalAnswer(
              text: text,
              mode: generalWithoutEvidence ? LocalAnswerMode.neuralUnverified : LocalAnswerMode.neural,
              intent: generationIntent, evidence: plan.evidence,
              linkCount: plan.linkCount,
              notes: generalWithoutEvidence
                  ? const ['توليد من الأوزان دون دليل مسترجع؛ صحة المعلومة غير متحققة محلياً.']
                  : notes);
        }
        notes.add('رُفض الناتج العصبي: $problem');
      } on Object catch (e) {
        notes.add('تعذر التوليد العصبي: $e');
      }
    } else {
      notes.add('النموذج العصبي غير محمّل؛ استُخدم المُركِّب الحتمي.');
    }

    return LocalAnswer(
        text: composer.compose(plan, q, recent), mode: LocalAnswerMode.composed,
        intent: plan.intent, evidence: plan.evidence, linkCount: plan.linkCount, notes: notes);
  }

  static final RegExp _privateOrDynamicQuestion = RegExp(
      r'(رصيد|حسابي|رقم هاتفي|هاتف صديقي|اسم جاري|جاري|سيارتي|ركنت|أكلت|البارحة|أمس|غدا|غداً|اليوم|سعر الذهب|حالة الطقس|نتيجة الامتحان|موعد رحلتي|رحلتي القادمة)',
      caseSensitive: false);

  static final RegExp _generalKnowledgeQuestion = RegExp(
      r'(ما عاصمة|عاصمة|ما الفرق|الفرق بين|ما هو|ما هي|ما معنى|معنى|اشرح|عرّف|عرف|من هو|من هي|كيف يعمل|كيف تعمل|لماذا)',
      caseSensitive: false);

  bool _isGeneralKnowledgeQuestion(String q) =>
      !_privateOrDynamicQuestion.hasMatch(q) &&
      _generalKnowledgeQuestion.hasMatch(q);

  String? _tryArithmetic(String q) {
    final m = _arith.firstMatch(q);
    if (m == null) return null;
    // لا نحسب تواريخ وأرقام هواتف: يلزم سؤال حسابي صريح أو تعبير وحده.
    final rest = q.replaceFirst(m.group(0)!, '').replaceAll(RegExp(r'[\s=؟?]+'), '');
    final cue = RegExp(r'(احسب|كم|ناتج|حاصل|يساوي|ما هو|ما هي)').hasMatch(q);
    if (!cue && rest.length > 2) return null;
    var expr = m.group(0)!.trim();
    const eastern = '٠١٢٣٤٥٦٧٨٩';
    for (var i = 0; i < 10; i++) {
      expr = expr.replaceAll(eastern[i], '$i');
    }
    expr = expr.replaceAll('×', '*').replaceAll('÷', '/').replaceAll('٫', '.').replaceAll(',', '');
    try {
      final v = math.calculate(expr).value;
      if (!v.isFinite) return null;
      final s = v == v.roundToDouble() && v.abs() < 1e15 ? v.toInt().toString() : v.toString();
      return 'الناتج: $s';
    } on Object {
      return null;
    }
  }

  static final RegExp _letterStart = RegExp(r'^[\p{L}\p{N}]', unicode: true);

  /// أول كلمة في الجواب ليست منسوخة من (الأدلة + السؤال + المحادثة) ولا من كلمات القوالب.
  String? _novelWord(String text, AnswerPlan plan, String question, List<PromptTurn> history) {
    final known = templateWords;
    if (known == null) return null;
    final allowed = <String>{};
    for (final p in plan.evidence) {
      allowed.addAll(SubwordTokenizer.splitWords(p.item.text));
    }
    allowed.addAll(SubwordTokenizer.splitWords(question));
    for (final h in history) {
      allowed.addAll(SubwordTokenizer.splitWords(h.text));
    }
    for (final w in SubwordTokenizer.splitWords(text)) {
      if (w.length < 2 || !_letterStart.hasMatch(w)) continue;
      if (!allowed.contains(w) && !known.contains(w)) return w;
    }
    return null;
  }

  static const List<String> _honest = ['لا أملك', 'لم أجد', 'لا أعرف', 'لا أريد أن أخمّن', 'لا أريد أن أخمن'];

  /// يعيد سبب الرفض أو null إن كان الجواب مقبولاً.
  String? _groundingProblem(String text, AnswerPlan plan, String question, List<PromptTurn> history,
      {bool allowUnverifiedGeneral = false}) {
    if (text.length < 2) return 'جواب فارغ';
    if (text.length > 600) return 'جواب طويل جداً';
    final words = text.split(RegExp(r'\s+'));
    // تكرار مرضي: متتالية من ثلاث كلمات تتكرر ثلاث مرات أو أكثر.
    final grams = <String, int>{};
    for (var i = 0; i + 2 < words.length; i++) {
      final g = '${words[i]} ${words[i + 1]} ${words[i + 2]}';
      grams[g] = (grams[g] ?? 0) + 1;
      if (grams[g]! >= 3) return 'تكرار مرضي';
    }
    if (text.contains(RegExp(r'<[^>]*>'))) return 'رموز خاصة في الناتج';

    // Novel-word and evidence-overlap checks are appropriate for retrieval-grounded
    // answers, but would reject almost every useful free-generation answer.
    if (!allowUnverifiedGeneral) {
      final novel = _novelWord(text, plan, question, history);
      if (novel != null) return 'كلمة غير مدعومة بالأدلة: $novel';
    }

    if (plan.intent == 'chat') return null;
    if (plan.evidence.isEmpty) {
      // No evidence: permit only a minimally relevant generated answer, and mark
      // it neuralUnverified at the call site. Do not present it as verified fact.
      if (allowUnverifiedGeneral) {
        final qTerms = ArabicText.terms(question);
        final answerTerms = ArabicText.terms(text);
        final overlap = qTerms.intersection(answerTerms);
        return overlap.isEmpty ? 'الناتج لا يرتبط بمصطلحات السؤال' : null;
      }
      final h = plan.historySupport;
      if (h == null) return _honest.any(text.contains) ? null : 'جواب بلا دليل';
      final overlap = ArabicText.terms(text).intersection(ArabicText.terms(h));
      return overlap.isEmpty ? 'لا يستند إلى سياق المحادثة' : null;
    }
    final evTerms = <String>{};
    for (final p in plan.evidence) {
      evTerms.addAll(p.item.terms);
    }
    final ansTerms = ArabicText.terms(text);
    if (ansTerms.isEmpty) return 'لا كلمات مفتاحية';
    final grounded = ansTerms.intersection(evTerms).length;
    if (grounded == 0) return 'لا يستند إلى الأدلة';
    if (grounded / ansTerms.length < 0.3) return 'نسبة التأسيس ضعيفة';
    // الأرقام في الجواب يجب أن تكون في الأدلة أو السؤال.
    final allowed = '${plan.evidence.map((e) => e.item.text).join(' ')} $question';
    for (final d in RegExp(r'[0-9٠-٩]+').allMatches(text)) {
      if (!allowed.contains(d.group(0)!)) return 'رقم غير مدعوم بالأدلة';
    }
    return null;
  }
}

import 'dart:math' as math;

import 'arabic_text.dart';
import 'idrisi_prompt.dart';

/// نوع الدليل المحلي الذي يربطه العقل الموحد.
enum EvidenceKind {
  memory('mem', 'ذكرى'),
  knowledge('know', 'معرفة'),
  experience('exp', 'تجربة'),
  skill('skill', 'مهارة'),
  method('method', 'أسلوب');

  const EvidenceKind(this.tag, this.label);
  final String tag;
  final String label;
}

/// دليل واحد من العقل المحلي (ذكرى/معرفة/تجربة/مهارة/أسلوب).
class EvidenceItem {
  EvidenceItem(this.kind, this.text, {this.retrievalScore = 0})
      : terms = ArabicText.terms(text);

  final EvidenceKind kind;
  final String text;

  /// درجة البحث الأصلية من Brain إن وُجدت (0..1)، وإلا 0.
  final double retrievalScore;
  final Set<String> terms;
  double score = 0;

  String get dedupeKey => ArabicText.key(text).replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// عنصر في خطة الجواب: الدليل وهل هو مرتبط بالعنصر السابق.
class PlannedEvidence {
  const PlannedEvidence(this.item, {this.related = false, this.linkedTerms = const <String>[]});
  final EvidenceItem item;
  final bool related;
  final List<String> linkedTerms;
}

/// خطة الجواب: النية + الأدلة مرتبة ومربوطة.
class AnswerPlan {
  const AnswerPlan({
    required this.intent,
    required this.evidence,
    required this.confidence,
    this.historySupport,
    this.chatKind,
  });

  final String intent;
  final List<PlannedEvidence> evidence;
  final double confidence;

  /// نص رسالة سابقة من المستخدم تدعم السؤال (عندما لا يوجد دليل مخزّن).
  final String? historySupport;
  final String? chatKind;

  List<PromptItem> toPromptItems() => [
        for (var i = 0; i < evidence.length; i++)
          PromptItem(evidence[i].item.kind.tag, evidence[i].item.text,
              related: i > 0 && evidence[i].related)
      ];

  int get linkCount => evidence.where((e) => e.related).length;
}

/// قواعد النية (مطابقة لـ derive_intent في datagen.py).
class IdrisiIntent {
  const IdrisiIntent._();

  static const List<String> howtoWords = ['كيف', 'خطوات', 'طريقة', 'لماذا', 'الحل'];

  static final Map<String, RegExp> _chat = {
    'greet': RegExp(r'^(مرحبا|السلام|اهلا|هلا|سلام|صباح|مساء|حياك|اهلين)'),
    'how': RegExp(r'(كيف حالك|كيف الحال|اخبارك|شلونك|كيف حالكم)'),
    'who': RegExp(r'(من انت|ما اسمك|ما هو اسمك|عرفني بنفسك|من تكون|اسمك ايه)'),
    'cap': RegExp(r'(ماذا تستطيع|ما هي قدراتك|بماذا تساعد|ما الذي تجيد|ماذا تفعل)'),
    'offline': RegExp(r'(بدون انترنت|دون انترنت|دون اتصال|بدون اتصال|تحتاج انترنت|انقطع الانترنت|انقطاع الانترنت)'),
    'thanks': RegExp(r'(شكرا|اشكرك|جزاك الله|بارك الله فيك|يعطيك العافيه)'),
    'bye': RegExp(r'(مع السلامه|الى اللقاء|وداعا|تصبح على خير|اراك لاحقا)'),
    'repeat': RegExp(r'(ماذا قلت لك|اعد ما قلته|ماذا قلت قبل|كرر ما قلت)'),
  };

  /// صنف المحادثة العامة إن وُجد (greet/how/...)، وإلا null.
  static String? chatKind(String question) {
    final k = ArabicText.key(question).trim();
    // الأسئلة الطويلة جداً ليست دردشة؛ ولا نعتبر دردشةً ما فيه كلمات استفهام عن بيانات.
    if (k.length > 60) return null;
    for (final e in _chat.entries) {
      if (e.value.hasMatch(k)) return e.key;
    }
    return null;
  }

  static String derive(String question, List<String> kinds, {bool historySupport = false}) {
    if (kinds.isEmpty) return historySupport ? 'recall' : 'unknown';
    if (howtoWords.any((w) => question.contains(w)) || kinds.contains('skill')) return 'howto';
    if (!kinds.contains('mem') && !kinds.contains('exp') && kinds.first == 'know') return 'fact';
    return 'recall';
  }
}

/// يبني خطة الجواب: ترتيب الأدلة بالصلة بالسؤال، ثم توسيعها بأدلة مرتبطة من أنواع أخرى
/// (يتشاركان مصطلحات مميزة)، ثم اشتقاق النية. الربط هنا استدلال معجمي مرجّح بـIDF.
class EvidencePlanner {
  const EvidencePlanner({
    this.seedThreshold = 0.28,
    this.retrievalThreshold = 0.15,
    this.linkThreshold = 0.15,
    this.maxSeeds = 3,
    this.maxItems = 4,
    this.maxCandidates = 80,
  });

  final double seedThreshold;
  final double retrievalThreshold;
  final double linkThreshold;
  final int maxSeeds;
  final int maxItems;
  final int maxCandidates;

  AnswerPlan plan(String question, List<EvidenceItem> candidates, List<PromptTurn> history) {
    final qTerms = ArabicText.terms(question);
    final chat = IdrisiIntent.chatKind(question);
    final histSupport = _historySupport(qTerms, history);

    // إزالة التكرار وتحديد الحجم.
    final seen = <String>{};
    final pool = <EvidenceItem>[];
    for (final c in candidates) {
      if (c.text.trim().isEmpty || !seen.add(c.dedupeKey)) continue;
      pool.add(c);
      if (pool.length >= maxCandidates) break;
    }

    if (chat != null) {
      return AnswerPlan(intent: 'chat', evidence: const [], confidence: 1, chatKind: chat);
    }

    // IDF على مجموعة المرشحين.
    final df = <String, int>{};
    for (final c in pool) {
      for (final t in c.terms) {
        df[t] = (df[t] ?? 0) + 1;
      }
    }
    // مصطلح السؤال غير الموجود في أي دليل يُعامل كأنه ظهر مرة واحدة (لا يتضخم وزنه).
    double idf(String t) => math.log(1 + (pool.length + 1) / (1 + math.max(df[t] ?? 0, 1)));

    var qWeight = 0.0;
    for (final t in qTerms) {
      qWeight += idf(t);
    }
    for (final c in pool) {
      var hit = 0.0;
      for (final t in qTerms) {
        if (c.terms.contains(t)) hit += idf(t);
      }
      c.score = qWeight > 0 ? hit / qWeight : 0;
    }

    final seeds = pool
        .where((c) => c.score >= seedThreshold ||
            (c.retrievalScore >= retrievalThreshold && c.score > 0))
        .toList()
      ..sort((a, b) {
        final byScore = b.score.compareTo(a.score);
        return byScore != 0 ? byScore : b.retrievalScore.compareTo(a.retrievalScore);
      });
    final chosen = seeds.take(maxSeeds).toList();

    final ordered = <PlannedEvidence>[];
    final used = <EvidenceItem>{};
    for (final s in chosen) {
      if (ordered.length >= maxItems) break;
      ordered.add(PlannedEvidence(s));
      used.add(s);
      // دليل مرتبط من نوع مختلف يتشارك مصطلحات مميزة مع هذا الدليل.
      EvidenceItem? best;
      var bestStrength = 0.0;
      List<String> bestShared = const [];
      for (final c in pool) {
        if (used.contains(c) || c.kind == s.kind) continue;
        final shared = s.terms.intersection(c.terms).where((t) => t.length >= 3).toList();
        if (shared.isEmpty) continue;
        var sharedW = 0.0;
        for (final t in shared) {
          sharedW += idf(t);
        }
        var sW = 0.0;
        for (final t in s.terms) {
          sW += idf(t);
        }
        var cW = 0.0;
        for (final t in c.terms) {
          cW += idf(t);
        }
        final denom = math.min(sW, cW);
        final strength = denom > 0 ? sharedW / denom : 0.0;
        if (strength >= linkThreshold && strength > bestStrength) {
          best = c;
          bestStrength = strength;
          bestShared = shared;
        }
      }
      if (best != null && ordered.length < maxItems) {
        ordered.add(PlannedEvidence(best, related: true, linkedTerms: bestShared));
        used.add(best);
      }
    }

    final kinds = [for (final p in ordered) p.item.kind.tag];
    // النية تُشتق من الأدلة الأساسية (الجذور) لا من الأدلة المربوطة.
    final seedKinds = [for (final p in ordered) if (!p.related) p.item.kind.tag];
    final intent = IdrisiIntent.derive(question, seedKinds.isEmpty ? kinds : seedKinds,
        historySupport: histSupport != null);
    return AnswerPlan(
      intent: intent,
      evidence: ordered,
      confidence: chosen.isEmpty ? (histSupport != null ? 0.4 : 0.0) : chosen.first.score.clamp(0.0, 1.0).toDouble(),
      historySupport: histSupport,
    );
  }

  String? _historySupport(Set<String> qTerms, List<PromptTurn> history) {
    if (qTerms.isEmpty) return null;
    // A single shared token among a multi-term question is too weak: it caused
    // unrelated old turns to be injected as if they answered the current query.
    final minimumShared = qTerms.length >= 2 ? 2 : 1;
    for (var i = history.length - 1; i >= 0; i--) {
      final t = history[i];
      if (t.role != 'u') continue;
      final previousTerms = ArabicText.terms(t.text);
      final shared = previousTerms.intersection(qTerms);
      if (shared.length < minimumShared) continue;
      if (shared.length / qTerms.length < 0.5) continue;
      return t.text;
    }
    return null;
  }
}

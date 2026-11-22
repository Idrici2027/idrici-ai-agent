import 'extraction_classifier.dart';
import 'extraction_conflicts.dart';
import 'extraction_deduplicator.dart';
import 'extraction_models.dart';
import 'extraction_relations.dart';

// Extraction engine (step 2): decides what in a conversation is important and
// reusable later, and returns only that.
//
// PIPELINE (one pass, in memory, nothing persisted here)
//   1 segment   each non-system message is split into sentences; a run of
//               3+ list lines (numbered / bulleted) becomes one step-list
//               block (with its "...:" header line).
//   2 filter    too short, questions, greetings/thanks, and anything that
//               looks like a secret (password, API key, token, card number)
//               are rejected FIRST; rejected text is never kept.
//   3 score     pattern signals (English + Arabic) give an importance 0..1:
//               "remember", personal facts and preferences (user messages
//               only), lessons, outcomes, procedures, definitions. Below
//               `minImportance` the piece is rejected (not approved).
//   4 classify  `ExtractionClassifier` -> memory / knowledge / experience /
//               skill, with the repositories' limits applied.
//   5 relate    items from the same message are related: knowledge ->
//               memory, skill -> knowledge, skill -> experience.
//   6 merge     `ExtractionDeduplicator.mergeBatch` folds similar items,
//               keeping sources and re-pointing relations.
// EXTRACT ONLY: the result carries items and source references, never the
// messages. Deterministic and offline: no network, no model call.
//
// B69 (same pipeline, no second engine)
//   * step 3 also recognises user GOALS, DECISIONS and PROJECT facts (memory
//     types `goal`, `decision`, `project`) besides preferences and facts.
//   * hedged wording ("maybe", "I think", Arabic equivalents) and items whose
//     confidence is below `minConfidence` are rejected as `uncertain`.
//   * two items of ONE batch that contradict each other (same category,
//     memory/knowledge only): the stronger one (importance, then confidence,
//     then earlier) is kept, the other is rejected as `contradiction` and
//     listed in `result.conflicts`. This runs BEFORE merging, so opposite
//     statements are never folded together.
//   * step 5 also relates items from DIFFERENT messages by shared topic
//     (`ExtractionRelationFinder`), besides same-message relations.
//   * each source reference carries the message date when the input gave one
//     (`ConversationMessage.timestamp`).

class ExtractionConfig {
  const ExtractionConfig({
    this.minImportance = 0.5,
    this.minChars = 12,
    this.maxChars = 1500,
    this.maxItems = 50,
    this.minConfidence = 0.5,
  });
  final double minImportance;

  /// Items classified with less confidence than this are rejected as
  /// `uncertain` (0 turns the check off).
  final double minConfidence;
  final int minChars;

  /// Longer sentences are cut for scoring/storage at this length.
  final int maxChars;
  final int maxItems;
}

final RegExp _questionEnd = RegExp('[?\u061F]\\s*\$');
final RegExp _listLine =
    RegExp('^\\s*(?:[0-9\u0660-\u0669]+[\\.\\)\\-:]|[-*\u2022])\\s+\\S');
final RegExp _sentenceSplit = RegExp('(?<=[.!?\u061F\u2026])\\s+|\\n+');

final RegExp _trivial = RegExp(
    '^(hi|hello|hey|thanks|thank you|ok|okay|sure|yes|no|got it|'
    '\u0645\u0631\u062D\u0628\u0627|\u0623\u0647\u0644\u0627|\u0627\u0647\u0644\u0627|'
    '\u0634\u0643\u0631\u0627|\u0634\u0643\u0631\u0627\u064B|\u062D\u0633\u0646\u0627|'
    '\u062D\u0633\u0646\u0627\u064B|\u062A\u0645\u0627\u0645|\u0646\u0639\u0645|\u0644\u0627)'
    '(\\s|[,.!\u060C]|\$)');

// Secrets and credentials: never extracted, never kept.
final RegExp _sensitive = RegExp(
    r'(password|passwd|passphrase|api[_ \-]?key|secret|bearer\s+\S+|private key|'
    r'access[_ \-]?token|\bsk-[A-Za-z0-9]{16,}|\b(?:\d[ \-]?){13,19}\b|'
    '\u0643\u0644\u0645\u0629 (\u0627\u0644\u0645\u0631\u0648\u0631|\u0627\u0644\u0633\u0631)|'
    '\u0631\u0645\u0632 \u0627\u0644\u062F\u062E\u0648\u0644|'
    '\u0645\u0641\u062A\u0627\u062D(\\s+\u0627\u0644)?\\s*api)',
    caseSensitive: false);

// Hedged / unconfirmed wording: never extracted as a fact (B69).
final RegExp _uncertain = RegExp(
    r"\b(maybe|perhaps|probably|possibly|i think|i guess|i suppose|i believe|not sure|not certain|unsure|might be|i heard|someone said|they say|supposedly|apparently|if i remember|if i recall|i doubt|roughly)\b"
    '|\u0631\u0628\u0645\u0627|\u0623\u0638\u0646|\u0627\u0638\u0646|\u0623\u0639\u062A\u0642\u062F|\u0627\u0639\u062A\u0642\u062F|'
    '\u0644\u0633\u062A \u0645\u062A\u0623\u0643\u062F|\u0644\u0633\u062A \u0645\u062A\u0627\u0643\u062F|\u063A\u064A\u0631 \u0645\u062A\u0623\u0643\u062F|\u063A\u064A\u0631 \u0645\u062A\u0627\u0643\u062F|'
    '\u0642\u062F \u064A\u0643\u0648\u0646|\u0639\u0644\u0649 \u0645\u0627 \u0623\u0630\u0643\u0631|\u0639\u0644\u0649 \u0645\u0627 \u0627\u0630\u0643\u0631|\u0627\u062D\u062A\u0645\u0627\u0644|'
    '\u064A\u0628\u062F\u0648 \u0623\u0646|\u064A\u0628\u062F\u0648 \u0627\u0646|\u0633\u0645\u0639\u062A \u0623\u0646|\u0633\u0645\u0639\u062A \u0627\u0646|\u064A\u0642\u0648\u0644\u0648\u0646',
    caseSensitive: false);

class _Pattern {
  const _Pattern(this.signal, this.weight, this.userOnly, this.re);
  final ExtractionSignal signal;
  final double weight;
  final bool userOnly;
  final RegExp re;
}

final List<_Pattern> _patterns = [
  _Pattern(
      ExtractionSignal.instruction,
      0.5,
      true,
      RegExp(
          r"\b(remember that|remember|don't forget|do not forget|always|never|from now on)\b"
          '|\u062A\u0630\u0643\u0631|\u0644\u0627 \u062A\u0646\u0633|\u062F\u0627\u0626\u0645\u0627|'
          '\u062F\u0627\u0626\u0645\u0627\u064B|\u0623\u0628\u062F\u0627|\u0627\u0628\u062F\u0627|'
          '\u0645\u0646 \u0627\u0644\u0622\u0646|\u0645\u0646 \u0627\u0644\u0627\u0646',
          caseSensitive: false)),
  _Pattern(
      ExtractionSignal.personalFact,
      0.4,
      true,
      RegExp(
          r"\b(my name is|i am a|i'm a|i work|i live|i am from|i'm from)\b"
          '|\u0627\u0633\u0645\u064A|\u0623\u0639\u0645\u0644|\u0627\u0639\u0645\u0644|'
          '\u0623\u0639\u064A\u0634|\u0623\u0633\u0643\u0646|\u0639\u0645\u0631\u064A|'
          '\u0623\u0646\u0627 \u0645\u0646',
          caseSensitive: false)),
  _Pattern(
      ExtractionSignal.preference,
      0.35,
      true,
      RegExp(
          r"\b(i (?:really |definitely |strongly )?(?:prefer|like|love|hate)|i don't like|i want you to|i usually)\b"
          '|\u0623\u0641\u0636\u0644|\u0627\u0641\u0636\u0644|\u0623\u062D\u0628|\u0627\u062D\u0628|'
          '\u0644\u0627 \u0623\u062D\u0628|\u0623\u0643\u0631\u0647|\u0623\u0631\u064A\u062F\u0643 \u0623\u0646',
          caseSensitive: false)),
  _Pattern(
      ExtractionSignal.lesson,
      0.4,
      false,
      RegExp(
          r"\b(lesson|learned|mistake|the problem was|the issue was|root cause|turned out|should have|next time)\b"
          '|\u062A\u0639\u0644\u0645\u062A|\u0627\u0644\u062F\u0631\u0633|\u0627\u0644\u062E\u0637\u0623 \u0643\u0627\u0646|'
          '\u0627\u0644\u0645\u0634\u0643\u0644\u0629 \u0643\u0627\u0646\u062A|\u0627\u0644\u0633\u0628\u0628|'
          '\u062A\u0628\u064A\u0646 \u0623\u0646|\u0627\u0644\u0645\u0631\u0629 \u0627\u0644\u0642\u0627\u062F\u0645\u0629|'
          '\u0643\u0627\u0646 \u064A\u062C\u0628',
          caseSensitive: false)),
  _Pattern(
      ExtractionSignal.outcomeSuccess,
      0.15,
      false,
      RegExp(
          r"\b(worked|fixed|solved|resolved|succeeded|success)\b"
          '|\u0646\u062C\u062D|\u0646\u062C\u062D\u062A|\u062A\u0645 \u062D\u0644|\u062D\u0644\u062A|'
          '\u062D\u0644\u0644\u062A|\u0635\u0644\u062D\u062A|\u0627\u0634\u062A\u063A\u0644',
          caseSensitive: false)),
  _Pattern(
      ExtractionSignal.outcomeFailure,
      0.15,
      false,
      RegExp(
          r"\b(failed|didn't work|did not work|doesn't work|error|crashed|crash)\b"
          '|\u0641\u0634\u0644|\u0641\u0634\u0644\u062A|\u0644\u0645 \u064A\u0646\u062C\u062D|'
          '\u0644\u0627 \u064A\u0639\u0645\u0644|\u062E\u0637\u0623|\u0627\u0646\u0647\u0627\u0631',
          caseSensitive: false)),
  _Pattern(
      ExtractionSignal.procedure,
      0.45,
      false,
      RegExp(
          r"\b(how to|steps? to|first,? .{3,80} then)\b"
          '|\u0637\u0631\u064A\u0642\u0629|\u062E\u0637\u0648\u0627\u062A|\u0623\u0648\u0644\u0627.{3,80}\u062B\u0645',
          caseSensitive: false)),
  _Pattern(
      ExtractionSignal.definition,
      0.3,
      false,
      RegExp(
          r"\b(is a|is an|are a|means|refers to|stands for|is defined as)\b"
          '|\u064A\u0639\u0646\u064A|\u0647\u0648 \u0639\u0628\u0627\u0631\u0629 \u0639\u0646|'
          '\u0647\u064A \u0639\u0628\u0627\u0631\u0629 \u0639\u0646|\u064A\u064F\u0642\u0635\u062F|'
          '\u0627\u0644\u0645\u0642\u0635\u0648\u062F \u0628|\u062A\u0639\u0631\u064A\u0641',
          caseSensitive: false)),
  _Pattern(
      ExtractionSignal.decision,
      0.5,
      true,
      RegExp(
          r"\b(i decided|we decided|i've decided|we've decided|i have decided|i chose|we chose|i'll go with|we'll go with|i will go with|we will go with|let's go with|we're going with|i'm going with|final decision|we agreed)\b"
          '|\u0642\u0631\u0631\u062A|\u0642\u0631\u0631\u0646\u0627|\u0627\u062E\u062A\u0631\u062A|\u0627\u062E\u062A\u0631\u0646\u0627|\u0627\u062A\u0641\u0642\u0646\u0627|'
          '\u0627\u0644\u0642\u0631\u0627\u0631 \u0627\u0644\u0646\u0647\u0627\u0626\u064A|\u0633\u0623\u0639\u062A\u0645\u062F|\u0633\u0646\u0639\u062A\u0645\u062F',
          caseSensitive: false)),
  _Pattern(
      ExtractionSignal.goal,
      0.45,
      true,
      RegExp(
          r"\b(my goal|our goal|my aim|my objective|i plan to|i'm planning to|i am planning to|i intend to|i aim to|i hope to)\b"
          '|\u0647\u062F\u0641\u064A|\u0647\u062F\u0641\u0646\u0627|\u0623\u062E\u0637\u0637|\u0627\u062E\u0637\u0637|\u0623\u0646\u0648\u064A|\u0627\u0646\u0648\u064A|'
          '\u0623\u0633\u0639\u0649|\u0627\u0633\u0639\u0649|\u0623\u0637\u0645\u062D|\u0627\u0637\u0645\u062D|\u062E\u0637\u062A\u064A',
          caseSensitive: false)),
  _Pattern(
      ExtractionSignal.project,
      0.4,
      true,
      RegExp(
          r"\b(my project|our project|the project|i'm building|i am building|we're building|we are building|i'm working on|i am working on|we're working on|my app|our app|my startup|my product|our product)\b"
          '|\u0645\u0634\u0631\u0648\u0639\u064A|\u0645\u0634\u0631\u0648\u0639\u0646\u0627|\u062A\u0637\u0628\u064A\u0642\u064A|\u062A\u0637\u0628\u064A\u0642\u0646\u0627|'
          '\u0623\u0639\u0645\u0644 \u0639\u0644\u0649|\u0627\u0639\u0645\u0644 \u0639\u0644\u0649|\u0623\u0637\u0648\u0631|\u0627\u0637\u0648\u0631',
          caseSensitive: false)),
];

class _Scored {
  const _Scored(this.signals, this.importance);
  final Set<ExtractionSignal> signals;
  final double importance;
}

class KnowledgeExtractionEngine {
  KnowledgeExtractionEngine({
    this.config = const ExtractionConfig(),
    this.classifier = const ExtractionClassifier(),
    this.deduplicator = const ExtractionDeduplicator(),
    this.conflictDetector = const ExtractionConflictDetector(),
    this.relationFinder = const ExtractionRelationFinder(),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final ExtractionConfig config;
  final ExtractionClassifier classifier;
  final ExtractionDeduplicator deduplicator;
  final ExtractionConflictDetector conflictDetector;
  final ExtractionRelationFinder relationFinder;
  final DateTime Function() _clock;

  /// Extracts the important, reusable items of [input]. Never throws for
  /// odd text; the input is not retained.
  ExtractionResult extract(ConversationInput input) {
    final rejected = <ExtractionRejection, int>{};
    void reject(ExtractionRejection r) => rejected[r] = (rejected[r] ?? 0) + 1;

    final at = _clock().toUtc().toIso8601String();
    final scored = <(ExtractionCandidate, ExtractedItem)>[];

    for (var idx = 0; idx < input.messages.length; idx++) {
      final m = input.messages[idx];
      if (m.role == ConversationRole.system) continue;
      final messageId = (m.id != null && m.id!.trim().isNotEmpty)
          ? m.id!.trim()
          : idx.toString();
      for (final seg in _segment(m.text)) {
        final cand = _evaluate(seg.text, seg.isBlock, m.role, messageId, reject);
        if (cand == null) continue;
        final k = classifier.classify(cand);
        if (k.confidence < config.minConfidence) {
          reject(ExtractionRejection.uncertain);
          continue;
        }
        final item = classifier.build(cand, k,
            conversationId: input.conversationId,
            extractedAt: at,
            sourceDate: m.timestamp?.toUtc().toIso8601String());
        scored.add((cand, item));
      }
    }

    // Keep the most important when over the limit.
    if (scored.length > config.maxItems) {
      scored.sort((a, b) => b.$1.importance.compareTo(a.$1.importance));
      for (var i = config.maxItems; i < scored.length; i++) {
        reject(ExtractionRejection.limitReached);
      }
      scored.removeRange(config.maxItems, scored.length);
    }

    // Contradictions are settled BEFORE merging (see header).
    final conflicts = _resolveConflicts(scored, reject);

    final relations = _relate(scored);
    final merged = deduplicator.mergeBatch(
        [for (final e in scored) e.$2], relations);

    // Topic relations between (merged) items, added to the same-message ones.
    final all = [...merged.relations];
    final seen = {for (final r in all) r.identity};
    for (final r in relationFinder.findAmong(merged.items)) {
      if (seen.add(r.identity)) all.add(r);
    }
    return ExtractionResult(
      conversationId: input.conversationId,
      items: merged.items,
      relations: List.unmodifiable(all),
      rejected: Map.unmodifiable(rejected),
      mergedDuplicates: merged.merged,
      conflicts: List.unmodifiable(conflicts),
    );
  }

  /// Removes, from [scored], the weaker item of every contradicting pair
  /// (memory/knowledge only) and returns the conflicts for review.
  List<ExtractionConflict> _resolveConflicts(
      List<(ExtractionCandidate, ExtractedItem)> scored,
      void Function(ExtractionRejection) reject) {
    bool checked(ExtractionCategory c) =>
        c == ExtractionCategory.memory || c == ExtractionCategory.knowledge;
    final dropped = <int>{};
    final out = <ExtractionConflict>[];
    for (var i = 0; i < scored.length; i++) {
      if (dropped.contains(i)) continue;
      for (var j = i + 1; j < scored.length; j++) {
        if (dropped.contains(i)) break;
        if (dropped.contains(j)) continue;
        final a = scored[i].$2;
        final b = scored[j].$2;
        if (a.category != b.category || !checked(a.category)) continue;
        final reason = conflictDetector.check(a.content, b.content);
        if (reason == null) continue;
        // Keep the stronger; on a tie the earlier statement stays.
        final keepB = b.importance > a.importance ||
            (b.importance == a.importance && b.confidence > a.confidence);
        final loser = keepB ? i : j;
        final kept = keepB ? b : a;
        final lost = keepB ? a : b;
        dropped.add(loser);
        reject(ExtractionRejection.contradiction);
        out.add(ExtractionConflict(
            reason: reason, keptKey: kept.key, rejected: lost));
      }
    }
    final keep = <(ExtractionCandidate, ExtractedItem)>[
      for (var i = 0; i < scored.length; i++)
        if (!dropped.contains(i)) scored[i]
    ];
    scored
      ..clear()
      ..addAll(keep);
    return out;
  }

  // ------------------------------------------------------------------ steps

  List<({String text, bool isBlock})> _segment(String raw) {
    final lines = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
    final out = <({String text, bool isBlock})>[];
    final plain = <String>[];
    var i = 0;
    while (i < lines.length) {
      if (_listLine.hasMatch(lines[i])) {
        var j = i;
        while (j < lines.length && _listLine.hasMatch(lines[j])) {
          j++;
        }
        if (j - i >= 3) {
          final header = i > 0 ? lines[i - 1].trim() : '';
          final hasHeader = header.endsWith(':') &&
              plain.isNotEmpty &&
              plain.last.trim() == header;
          if (hasHeader) plain.removeLast();
          final body = lines.sublist(i, j).map((l) => l.trim()).join('\n');
          out.add((text: hasHeader ? '$header\n$body' : body, isBlock: true));
        } else {
          plain.addAll(lines.sublist(i, j));
        }
        i = j;
      } else {
        plain.add(lines[i]);
        i++;
      }
    }
    for (final s in plain.join('\n').split(_sentenceSplit)) {
      final t = s.trim();
      if (t.isNotEmpty) out.add((text: t, isBlock: false));
    }
    return out;
  }

  ExtractionCandidate? _evaluate(String text, bool isBlock, ConversationRole role,
      String messageId, void Function(ExtractionRejection) reject) {
    var t = text.trim();
    if (t.length < config.minChars) {
      reject(ExtractionRejection.tooShort);
      return null;
    }
    if (_sensitive.hasMatch(t)) {
      reject(ExtractionRejection.sensitive);
      return null;
    }
    if (!isBlock) {
      if (_questionEnd.hasMatch(t)) {
        reject(ExtractionRejection.question);
        return null;
      }
      if (t.length < 25 && _trivial.hasMatch(t.toLowerCase())) {
        reject(ExtractionRejection.trivial);
        return null;
      }
      if (_uncertain.hasMatch(t)) {
        reject(ExtractionRejection.uncertain);
        return null;
      }
    }
    if (t.length > config.maxChars) t = t.substring(0, config.maxChars);

    final scored = _score(t, isBlock, role);
    if (scored.importance < config.minImportance) {
      reject(ExtractionRejection.lowImportance);
      return null;
    }
    return ExtractionCandidate(
      text: t,
      role: role,
      messageId: messageId,
      signals: scored.signals,
      importance: scored.importance,
      isBlock: isBlock,
    );
  }

  _Scored _score(String text, bool isBlock, ConversationRole role) {
    final signals = <ExtractionSignal>{};
    var score = 0.2;
    if (isBlock) {
      signals.add(ExtractionSignal.procedure);
      score += 0.45;
    }
    final plain = text.replaceAll('\u2019', "'");
    for (final p in _patterns) {
      if (p.userOnly && role != ConversationRole.user) continue;
      if (signals.contains(p.signal)) continue;
      if (p.re.hasMatch(plain)) {
        signals.add(p.signal);
        score += p.weight;
      }
    }
    if (signals.isEmpty && role == ConversationRole.assistant) {
      signals.add(ExtractionSignal.factual);
      score += 0.1;
    }
    if (text.length >= 40 && text.length <= 400) score += 0.1;
    return _Scored(signals, score > 1 ? 1.0 : score);
  }

  List<ExtractionRelation> _relate(
      List<(ExtractionCandidate, ExtractedItem)> scored) {
    final byMessage = <String, List<ExtractedItem>>{};
    for (final e in scored) {
      byMessage.putIfAbsent(e.$1.messageId, () => []).add(e.$2);
    }
    final out = <ExtractionRelation>[];
    for (final group in byMessage.values) {
      Iterable<ExtractedItem> of(ExtractionCategory c) =>
          group.where((i) => i.category == c);
      for (final k in of(ExtractionCategory.knowledge)) {
        for (final m in of(ExtractionCategory.memory)) {
          out.add(ExtractionRelation(
              ExtractionRelationKind.knowledgeFromMemory, k.key, m.key));
        }
      }
      for (final s in of(ExtractionCategory.skill)) {
        for (final k in of(ExtractionCategory.knowledge)) {
          out.add(ExtractionRelation(
              ExtractionRelationKind.skillUsesKnowledge, s.key, k.key));
        }
        for (final x in of(ExtractionCategory.experience)) {
          out.add(ExtractionRelation(
              ExtractionRelationKind.skillUsesExperience, s.key, x.key));
        }
      }
    }
    return out;
  }
}

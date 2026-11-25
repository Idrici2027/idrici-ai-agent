import 'extraction_deduplicator.dart' show normalizeExtractionText;
import 'extraction_models.dart';

// Classification of extracted candidates into the four Brain categories
// (step 3): Memories, Knowledge, Experiences, Skills.
//
//   procedure / step list            -> skill       (type `procedure`)
//   lesson or outcome (worked/failed)-> experience  (type `lesson`)
//   user fact / preference / "remember" -> memory   (`fact` / `preference`
//                                                    / `instruction`)
//   user goal / decision / project   -> memory      (`goal` / `decision` /
//                                                    `project`; B69)
//   definition / factual statement   -> knowledge   (`definition` / `fact`)
//
// Limits match the existing repositories (title 120, skill name 80, skill
// description 300, memory content 2000, other content 4000, outcome 1000), so
// an item built here is accepted by its repository. Types match the
// repositories' type pattern. Extracted experiences are never "verified".

String _cut(String s, int max) {
  final t = s.trim();
  if (t.length <= max) return t;
  final head = t.substring(0, max);
  final sp = head.lastIndexOf(' ');
  return (sp > max ~/ 2 ? head.substring(0, sp) : head).trim();
}

final RegExp _listMarker =
    RegExp('^\\s*(?:[0-9\u0660-\u0669]+[\\.\\)\\-:]|[-*\u2022])\\s*');

String _titleOf(String text, int max) {
  var first = text.trim().split('\n').first.trim();
  first = first.replaceFirst(_listMarker, '');
  final stop = RegExp('[.!?\u061F:\u2026]').firstMatch(first);
  if (stop != null && stop.start >= 8) first = first.substring(0, stop.start);
  final t = _cut(first, max < 60 ? max : 60);
  return t.isEmpty ? _cut(text, max) : t;
}

class ExtractionClassification {
  const ExtractionClassification(this.category, this.type, this.confidence);
  final ExtractionCategory category;
  final String type;
  final double confidence;
}

class ExtractionClassifier {
  const ExtractionClassifier();

  ExtractionClassification classify(ExtractionCandidate c) {
    final s = c.signals;
    double conf(int matches, [double base = 0.5]) {
      final v = base + 0.15 * matches;
      return v > 0.95 ? 0.95 : v;
    }

    // B69: what the USER states about their goals, decisions and projects is
    // a memory, even when the sentence also contains "how to" or a lesson cue
    // ("My goal is to learn how to swim" is a goal, not a skill).
    if (c.role == ConversationRole.user && !c.isBlock) {
      if (s.contains(ExtractionSignal.decision)) {
        return ExtractionClassification(
            ExtractionCategory.memory, 'decision', conf(2));
      }
      if (s.contains(ExtractionSignal.goal)) {
        return ExtractionClassification(
            ExtractionCategory.memory, 'goal', conf(1));
      }
      if (s.contains(ExtractionSignal.project)) {
        return ExtractionClassification(
            ExtractionCategory.memory, 'project', conf(1));
      }
    }
    if (c.isBlock || s.contains(ExtractionSignal.procedure)) {
      return ExtractionClassification(ExtractionCategory.skill, 'procedure',
          c.isBlock ? 0.8 : conf(1));
    }
    if (s.contains(ExtractionSignal.lesson)) {
      final n = 1 +
          (s.contains(ExtractionSignal.outcomeSuccess) ? 1 : 0) +
          (s.contains(ExtractionSignal.outcomeFailure) ? 1 : 0);
      return ExtractionClassification(
          ExtractionCategory.experience, 'lesson', conf(n));
    }
    if (c.role == ConversationRole.user) {
      if (s.contains(ExtractionSignal.instruction)) {
        return ExtractionClassification(
            ExtractionCategory.memory, 'instruction', conf(1));
      }
      if (s.contains(ExtractionSignal.preference)) {
        return ExtractionClassification(
            ExtractionCategory.memory, 'preference', conf(1));
      }
      if (s.contains(ExtractionSignal.personalFact)) {
        return ExtractionClassification(
            ExtractionCategory.memory, 'fact', conf(1));
      }
    }
    if (s.contains(ExtractionSignal.outcomeSuccess) ||
        s.contains(ExtractionSignal.outcomeFailure)) {
      return ExtractionClassification(
          ExtractionCategory.experience, 'lesson', conf(1, 0.4));
    }
    if (s.contains(ExtractionSignal.definition)) {
      return ExtractionClassification(
          ExtractionCategory.knowledge, 'definition', conf(1));
    }
    return ExtractionClassification(
        ExtractionCategory.knowledge, 'fact', conf(s.length, 0.4));
  }

  /// Builds the typed item for a classified candidate.
  ExtractedItem build(ExtractionCandidate c, ExtractionClassification k,
      {required String conversationId,
      required String extractedAt,
      String? sourceDate}) {
    final text = c.text.trim();
    late final String title;
    late final String content;
    var outcome = '';
    var description = '';
    switch (k.category) {
      case ExtractionCategory.memory:
        content = _cut(text, 2000);
        title = _titleOf(text, 120);
      case ExtractionCategory.knowledge:
        content = _cut(text, 4000);
        title = _titleOf(text, 120);
      case ExtractionCategory.experience:
        content = _cut(text, 4000);
        title = _titleOf(text, 120);
        if (c.signals.contains(ExtractionSignal.outcomeFailure) &&
            !c.signals.contains(ExtractionSignal.outcomeSuccess)) {
          outcome = 'failure';
        } else if (c.signals.contains(ExtractionSignal.outcomeSuccess)) {
          outcome = 'success';
        }
      case ExtractionCategory.skill:
        content = _cut(text, 4000);
        title = _titleOf(text, 80);
        description = _cut(
            text.split('\n').first.replaceFirst(_listMarker, ''), 300);
    }
    final identity = k.category == ExtractionCategory.memory
        ? content
        : '$title $content';
    final digest = extractionDigest(normalizeExtractionText(identity));
    return ExtractedItem(
      key: '${k.category.name}:${digest.substring(0, 12)}',
      category: k.category,
      title: title,
      content: content,
      type: k.type,
      outcome: outcome,
      description: description,
      importance: c.importance,
      confidence: k.confidence,
      sources: [
        ExtractionSourceRef(
          conversationId: conversationId,
          messageIds: [c.messageId],
          contentHash: extractionDigest(normalizeExtractionText(text)),
          extractedAt: extractedAt,
          sourceDate: sourceDate,
        )
      ],
    );
  }
}

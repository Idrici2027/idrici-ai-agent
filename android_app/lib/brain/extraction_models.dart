import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;

// Unified model for knowledge EXTRACTED from conversations.
//
// POLICY: EXTRACT ONLY. A conversation is read once, transiently; only the
// small items extracted from it (a sentence or a short step list each) are
// kept, with a provenance reference (conversation id, message ids, SHA-256 of
// the normalised source text). No message, transcript or conversation is ever
// part of a result or stored. [ConversationInput] exists only as the input of
// one extraction call and has no serialisation.
//
// The four categories map one-to-one onto the EXISTING repositories
// (memories, knowledge, experiences, skills); nothing here is a new store.
//
// B69 additions (same models, nothing parallel): user preferences, goals,
// decisions and project facts are `memory` items with the types `preference`,
// `goal`, `decision`, `project`; every source reference can carry the date of
// the source message (`sourceDate`); relations carry their basis and strength;
// uncertain items are rejected (`uncertain`); an item that CONTRADICTS another
// is rejected (`contradiction`) and recorded as an [ExtractionConflict] for
// review. The one deliberate exception to "no text of rejected pieces is kept":
// a conflict keeps the single extracted sentence that was refused, so a person
// can review it. Nothing already stored is ever deleted or overwritten.

/// What this feature keeps. There is deliberately a single value.
enum ExtractionPolicy { extractOnly }

const ExtractionPolicy kExtractionPolicy = ExtractionPolicy.extractOnly;

enum ExtractionCategory { memory, knowledge, experience, skill }

enum ConversationRole { user, assistant, system }

/// One message of the input conversation (transient, never stored).
class ConversationMessage {
  const ConversationMessage(
      {required this.role, required this.text, this.id, this.timestamp});
  final ConversationRole role;
  final String text;

  /// Optional stable id; the message index is used when absent.
  final String? id;

  /// Optional time the message was written (becomes the item's source date).
  final DateTime? timestamp;
}

/// Input of one extraction call (transient, never stored or serialised).
class ConversationInput {
  const ConversationInput(
      {required this.conversationId, required this.messages});
  final String conversationId;
  final List<ConversationMessage> messages;
}

/// What a sentence looks like; produced by the engine, read by the classifier.
enum ExtractionSignal {
  instruction,
  personalFact,
  preference,
  lesson,
  outcomeSuccess,
  outcomeFailure,
  procedure,
  definition,
  factual,
  goal,
  decision,
  project,
}

/// A scored piece of a conversation (transient; text is dropped after
/// classification except as the extracted item's own content).
class ExtractionCandidate {
  const ExtractionCandidate({
    required this.text,
    required this.role,
    required this.messageId,
    required this.signals,
    required this.importance,
    this.isBlock = false,
  });
  final String text;
  final ConversationRole role;
  final String messageId;
  final Set<ExtractionSignal> signals;
  final double importance;

  /// A multi-line step list (procedure).
  final bool isBlock;
}

/// Where an item came from. No text: only ids and a digest.
class ExtractionSourceRef {
  const ExtractionSourceRef({
    required this.conversationId,
    required this.messageIds,
    required this.contentHash,
    required this.extractedAt,
    this.sourceDate,
  });

  final String conversationId;
  final List<String> messageIds;

  /// SHA-256 (hex) of the normalised source text.
  final String contentHash;

  /// ISO-8601 UTC.
  final String extractedAt;

  /// ISO-8601 UTC time of the source message, when the input gave one.
  final String? sourceDate;

  String get identity => '$conversationId|$contentHash';

  Map<String, Object?> toJson() => {
        'conversationId': conversationId,
        'messageIds': messageIds,
        'contentHash': contentHash,
        'extractedAt': extractedAt,
        if (sourceDate != null) 'sourceDate': sourceDate,
      };

  /// Strict-ish decode; null when [raw] is not a source reference.
  static ExtractionSourceRef? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final c = raw['conversationId'];
    final h = raw['contentHash'];
    final a = raw['extractedAt'];
    final m = raw['messageIds'];
    if (c is! String || h is! String || a is! String || m is! List) {
      return null;
    }
    return ExtractionSourceRef(
      conversationId: c,
      messageIds: [for (final x in m) x.toString()],
      contentHash: h,
      extractedAt: a,
      sourceDate: raw['sourceDate'] is String ? raw['sourceDate'] as String : null,
    );
  }
}

enum ExtractionRelationKind {
  /// knowledge item (from) is based on memory (to).
  knowledgeFromMemory,

  /// skill (from) uses knowledge item (to).
  skillUsesKnowledge,

  /// skill (from) is supported by experience (to).
  skillUsesExperience,
}

/// Why two items were related.
enum ExtractionRelationBasis {
  /// Both came from the same message.
  sameMessage,

  /// They share enough topic words (possibly from different messages).
  sharedTopic,
}

/// A relation between two extracted items, by item key.
class ExtractionRelation {
  const ExtractionRelation(this.kind, this.fromKey, this.toKey,
      {this.basis = ExtractionRelationBasis.sameMessage, this.strength = 1.0});
  final ExtractionRelationKind kind;
  final String fromKey;
  final String toKey;
  final ExtractionRelationBasis basis;

  /// 0..1; 1 for the same message, the topic overlap otherwise.
  final double strength;

  String get identity => '${kind.name}|$fromKey|$toKey';
}

/// One extracted, classified item, ready for the matching repository.
class ExtractedItem {
  const ExtractedItem({
    required this.key,
    required this.category,
    required this.title,
    required this.content,
    required this.type,
    required this.importance,
    required this.confidence,
    required this.sources,
    this.outcome = '',
    this.description = '',
    this.mergedCount = 1,
  });

  /// Stable id inside a result (category + digest of the normalised text).
  final String key;
  final ExtractionCategory category;

  /// Knowledge/experience title, skill name; short label for a memory.
  final String title;
  final String content;
  final String type;

  /// Experience only.
  final String outcome;

  /// Skill only.
  final String description;

  /// 0..1: how worth keeping for the future.
  final double importance;

  /// 0..1: how sure the classification is.
  final double confidence;
  final List<ExtractionSourceRef> sources;

  /// How many extracted pieces were merged into this item.
  final int mergedCount;

  /// Latest known date of the item's sources: the source message date when
  /// there is one, else the extraction time (ISO-8601 UTC, sortable).
  String get sourceDate {
    var best = '';
    for (final s in sources) {
      final d = s.sourceDate ?? s.extractedAt;
      if (d.compareTo(best) > 0) best = d;
    }
    return best;
  }

  ExtractedItem copyWith({
    String? content,
    String? outcome,
    String? description,
    double? importance,
    double? confidence,
    List<ExtractionSourceRef>? sources,
    int? mergedCount,
  }) =>
      ExtractedItem(
        key: key,
        category: category,
        title: title,
        content: content ?? this.content,
        type: type,
        importance: importance ?? this.importance,
        confidence: confidence ?? this.confidence,
        sources: sources ?? this.sources,
        outcome: outcome ?? this.outcome,
        description: description ?? this.description,
        mergedCount: mergedCount ?? this.mergedCount,
      );

  Map<String, Object?> toJson() => {
        'key': key,
        'category': category.name,
        'title': title,
        'content': content,
        'type': type,
        if (outcome.isNotEmpty) 'outcome': outcome,
        if (description.isNotEmpty) 'description': description,
        'importance': importance,
        'confidence': confidence,
        'sourceDate': sourceDate,
        'mergedCount': mergedCount,
        'sources': [for (final s in sources) s.toJson()],
      };
}

enum ExtractionRejection {
  tooShort,
  question,
  trivial,
  sensitive,
  lowImportance,
  limitReached,

  /// Hedged / unconfirmed wording ("maybe", "I think"...) or low confidence.
  uncertain,

  /// Contradicts another item (same batch, or one already stored).
  contradiction,
}

/// How two statements disagree.
enum ExtractionConflictReason {
  /// Same content, one of them negated ("I like X" / "I don't like X").
  negation,

  /// Same content with opposite words ("dark mode" / "light mode").
  opposite,

  /// Same single-valued fact, different value ("I live in A" / "I live in B").
  valueChange,
}

/// A refused item that contradicts one that is kept (same batch). The kept
/// item stays untouched; [rejected] is only recorded for review.
class ExtractionConflict {
  const ExtractionConflict(
      {required this.reason, required this.keptKey, required this.rejected});
  final ExtractionConflictReason reason;
  final String keptKey;
  final ExtractedItem rejected;

  Map<String, Object?> toJson() => {
        'reason': reason.name,
        'keptKey': keptKey,
        'rejected': rejected.toJson(),
      };
}

/// Outcome of one extraction. Holds only extracted items, never messages.
class ExtractionResult {
  const ExtractionResult({
    required this.conversationId,
    required this.items,
    required this.relations,
    required this.rejected,
    this.mergedDuplicates = 0,
    this.conflicts = const [],
  });

  final String conversationId;

  /// Approved items (importance >= the engine's threshold), de-duplicated.
  final List<ExtractedItem> items;
  final List<ExtractionRelation> relations;

  /// Rejection counts only (no text of rejected pieces is kept).
  final Map<ExtractionRejection, int> rejected;
  final int mergedDuplicates;

  /// Items refused because they contradict another item of this batch.
  final List<ExtractionConflict> conflicts;

  ExtractionPolicy get policy => kExtractionPolicy;

  /// A result never contains the conversation.
  bool get storesFullConversation => false;

  Iterable<ExtractedItem> of(ExtractionCategory c) =>
      items.where((i) => i.category == c);

  Map<String, Object?> toJson() => {
        'policy': policy.name,
        'conversationId': conversationId,
        'items': [for (final i in items) i.toJson()],
        'relations': [
          for (final r in relations)
            {
              'kind': r.kind.name,
              'from': r.fromKey,
              'to': r.toKey,
              'basis': r.basis.name,
              'strength': r.strength,
            }
        ],
        'rejected': {for (final e in rejected.entries) e.key.name: e.value},
        'mergedDuplicates': mergedDuplicates,
        'conflicts': [for (final c in conflicts) c.toJson()],
      };

  @override
  String toString() => jsonEncode(toJson());
}

/// SHA-256 hex of [text].
String extractionDigest(String text) =>
    sha256.convert(utf8.encode(text)).toString();

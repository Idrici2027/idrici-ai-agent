/// C29: Tokenizer متعدد اللغات على مستوى الكلمات/الرموز مع حفظ Unicode.
/// يبني المفردات من corpus محلي؛ لا يحتاج نموذجاً أو أوزاناً مدربة مسبقاً.
class MultilingualTokenizer {
  MultilingualTokenizer({List<String> vocabulary = const [], this.lowercaseLatin = true}) {
    for (final token in ['<pad>', '<unk>', '<bos>', '<eos>']) { _add(token); }
    for (final token in vocabulary) { _add(token); }
  }
  final bool lowercaseLatin;
  final List<String> _tokens = [];
  final Map<String, int> _ids = {};
  List<String> get vocabulary => List.unmodifiable(_tokens);
  int get vocabSize => _tokens.length;

  String _normalize(String value) => lowercaseLatin ? value.toLowerCase() : value;
  void _add(String token) { final t = _normalize(token); if (t.isNotEmpty && !_ids.containsKey(t)) { _ids[t] = _tokens.length; _tokens.add(t); } }

  /// تقسيم Unicode يحافظ على الكلمات العربية واللاتينية والأرقام وعلامات الترقيم.
  List<String> tokenize(String text) {
    final normalized = _normalize(text.trim());
    if (normalized.isEmpty) return const [];
    return RegExp(r"[\p{L}\p{M}\p{N}_]+|[^\s]", unicode: true)
        .allMatches(normalized).map((m) => m.group(0)!).toList(growable: false);
  }

  void buildVocabulary(Iterable<String> corpus, {int minFrequency = 1, int? maxTokens}) {
    if (minFrequency < 1 || (maxTokens != null && maxTokens < 4)) throw ArgumentError('حدود المفردات غير صالحة.');
    final counts = <String, int>{};
    for (final text in corpus) { for (final token in tokenize(text)) { counts[token] = (counts[token] ?? 0) + 1; } }
    final ranked = counts.entries.where((e) => e.value >= minFrequency).toList()
      ..sort((a, b) { final byCount = b.value.compareTo(a.value); return byCount != 0 ? byCount : a.key.compareTo(b.key); });
    for (final entry in ranked) { if (maxTokens != null && _tokens.length >= maxTokens) break; _add(entry.key); }
  }

  List<int> encode(String text, {bool addBoundaryTokens = false}) {
    final ids = tokenize(text).map((t) => _ids[_normalize(t)] ?? 1).toList();
    return List.unmodifiable(addBoundaryTokens ? [2, ...ids, 3] : ids);
  }

  String decode(Iterable<int> ids, {bool skipSpecialTokens = true}) {
    final out = <String>[];
    for (final id in ids) {
      if (id < 0 || id >= _tokens.length) throw RangeError.index(id, _tokens, 'id');
      final token = _tokens[id];
      if (skipSpecialTokens && id < 4) continue;
      out.add(token);
    }
    return out.join(' ');
  }
}

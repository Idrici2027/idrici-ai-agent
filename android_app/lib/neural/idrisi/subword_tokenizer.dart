import 'dart:convert';

import 'idrisi_spec.dart';

/// Tokenizer فرعي (أطول مطابقة أولاً) مطابق حرفياً لـ tokenizer.py.
/// أي حرف غير موجود في المفردات يصبح `<unk>` لهذا الحرف وحده.
class SubwordTokenizer {
  SubwordTokenizer(List<String> pieces)
      : pieces = List<String>.unmodifiable(pieces),
        _index = <String, int>{} {
    if (pieces.length < IdrisiSpec.numSpecials) {
      throw ArgumentError('المفردات أقصر من الرموز الخاصة.');
    }
    for (var i = 0; i < IdrisiSpec.numSpecials; i++) {
      if (pieces[i] != IdrisiSpec.specials[i]) {
        throw ArgumentError('المفردات يجب أن تبدأ بالرموز الخاصة.');
      }
    }
    for (var i = 0; i < pieces.length; i++) {
      _index[pieces[i]] = i;
    }
  }

  factory SubwordTokenizer.fromJson(String json) {
    final decoded = jsonDecode(json);
    if (decoded is! Map || decoded['pieces'] is! List) {
      throw const FormatException('ملف المفردات غير صالح.');
    }
    return SubwordTokenizer(
        (decoded['pieces'] as List).map((e) => e as String).toList());
  }

  final List<String> pieces;
  final Map<String, int> _index;

  int get vocabSize => pieces.length;

  static final RegExp _stripChars = RegExp('[ـً-ْٰ]');
  static final RegExp _wordPattern =
      RegExp(r'[\p{L}\p{M}\p{N}_]+|[^\s]', unicode: true);

  /// تصغير اللاتينية + حذف التطويل والتشكيل (يطابق spec.normalize).
  static String normalize(String text) =>
      text.toLowerCase().replaceAll(_stripChars, '');

  static List<String> splitWords(String text) {
    final t = normalize(text).trim();
    if (t.isEmpty) return const <String>[];
    return _wordPattern
        .allMatches(t)
        .map((m) => m.group(0)!)
        .toList(growable: false);
  }

  List<int> encodeWord(String word) {
    final chars = word.runes.map(String.fromCharCode).toList(growable: false);
    final ids = <int>[];
    var start = 0;
    final n = chars.length;
    while (start < n) {
      var end = n < start + IdrisiSpec.maxPieceChars
          ? n
          : start + IdrisiSpec.maxPieceChars;
      int? found;
      var foundEnd = start;
      while (end > start) {
        final cand = (start == 0 ? '' : '##') + chars.sublist(start, end).join();
        final id = _index[cand];
        if (id != null) {
          found = id;
          foundEnd = end;
          break;
        }
        end--;
      }
      if (found == null) {
        ids.add(IdrisiSpec.unk);
        start += 1;
      } else {
        ids.add(found);
        start = foundEnd;
      }
    }
    return ids;
  }

  List<int> encode(String text) {
    final ids = <int>[];
    for (final w in splitWords(text)) {
      ids.addAll(encodeWord(w));
    }
    return ids;
  }

  static const String _noSpaceBefore = '.،,؛;:!؟?)]}';
  static const String _noSpaceAfter = '([{';

  /// يعيد تجميع القطع كنص (يطابق spec.detokenize). يتجاهل الرموز الخاصة.
  String decode(Iterable<int> ids) {
    final buf = StringBuffer();
    var empty = true;
    var prevOpen = true;
    for (final id in ids) {
      if (id < IdrisiSpec.numSpecials || id >= pieces.length) continue;
      final p = pieces[id];
      if (p.startsWith('##')) {
        buf.write(p.substring(2));
        empty = false;
        prevOpen = false;
        continue;
      }
      final single = p.runes.length == 1;
      if (!empty && !(single && _noSpaceBefore.contains(p)) && !prevOpen) {
        buf.write(' ');
      }
      buf.write(p);
      empty = false;
      prevOpen = single && _noSpaceAfter.contains(p);
    }
    return buf.toString();
  }
}

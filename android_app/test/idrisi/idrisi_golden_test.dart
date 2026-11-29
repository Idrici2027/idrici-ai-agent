import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/neural/idrisi/idrisi_model.dart';
import 'package:idrici_ai/neural/idrisi/idrisi_prompt.dart';
import 'package:idrici_ai/neural/idrisi/subword_tokenizer.dart';

/// يتحقق أن Dart يطابق مرجع Python (tools/idrisi_lm/make_golden.py) في:
/// الـtokenizer وبناء المدخل وlogits المحوّل والتوليد الجشع.
void main() {
  final modelBytes = File('assets/model/idrisi_lm.idrisi').readAsBytesSync();
  final vocabText = File('assets/model/idrisi_vocab.json').readAsStringSync();
  final golden = jsonDecode(File('test/idrisi/golden.json').readAsStringSync()) as Map;
  final tok = SubwordTokenizer.fromJson(vocabText);
  final file = IdrisiModelFile.parse(modelBytes);
  final lm = IdrisiLm.fromFile(file);

  test('بصمة المفردات تطابق الأوزان وحجمها يطابق الإعداد', () {
    expect(file.vocabSha256, IdrisiModelFile.vocabDigest(vocabText));
    expect(tok.vocabSize, file.config.vocab);
  });

  test('tokenizer يطابق Python', () {
    for (final raw in golden['tokenizer'] as List) {
      final c = raw as Map;
      final ids = tok.encode(c['text'] as String);
      expect(ids, (c['ids'] as List).cast<int>(), reason: 'نص: ${c['text']}');
      expect(tok.decode(ids), c['decoded'], reason: 'فك: ${c['text']}');
    }
  });

  test('بناء المدخل يطابق Python', () {
    final builder = IdrisiPromptBuilder(tok);
    for (final raw in golden['prompts'] as List) {
      final p = raw as Map;
      final ids = builder.build(
        intent: p['intent'] as String,
        items: [
          for (final i in p['items'] as List)
            PromptItem((i as List)[0] as String, i[1] as String, related: i[2] as bool)
        ],
        history: [
          for (final h in p['hist'] as List)
            PromptTurn((h as List)[0] as String, h[1] as String)
        ],
        question: p['question'] as String,
      );
      expect(ids, (p['ids'] as List).cast<int>(), reason: p['question'] as String);
    }
  });

  test('logits المحوّل تطابق Python ضمن هامش عددي', () {
    final prompts = golden['prompts'] as List;
    final logits = golden['logits'] as List;
    for (var i = 0; i < prompts.length; i++) {
      final ids = ((prompts[i] as Map)['ids'] as List).cast<int>();
      final out = lm.newSession().feed(ids);
      for (final t in (logits[i] as Map)['top'] as List) {
        final id = (t as List)[0] as int;
        final want = (t[1] as num).toDouble();
        expect((out[id] - want).abs(), lessThan(0.02), reason: 'prompt $i token $id');
      }
    }
  });

  test('التوليد الجشع يطابق Python حيث الهامش آمن', () {
    final prompts = golden['prompts'] as List;
    for (final raw in golden['generation'] as List) {
      final g = raw as Map;
      if ((g['min_margin'] as num) < 0.05) continue; // تعادل شبه تام: لا يصلح للمقارنة
      final ids = ((prompts[g['prompt_index'] as int] as Map)['ids'] as List).cast<int>();
      final out = const IdrisiDecoder().generate(lm, ids);
      expect(out, (g['ids'] as List).cast<int>());
      expect(tok.decode(out), g['text']);
    }
  });

  test('ملف تالف يُرفض', () {
    final bad = Uint8List.fromList(modelBytes)..[modelBytes.length - 3] ^= 0xFF;
    expect(() => IdrisiModelFile.parse(bad), throwsFormatException);
    expect(() => IdrisiModelFile.parse(Uint8List(4)), throwsFormatException);
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/neural/idrisi/answer_composer.dart';
import 'package:idrici_ai/neural/idrisi/arabic_text.dart';
import 'package:idrici_ai/neural/idrisi/evidence_graph.dart';
import 'package:idrici_ai/neural/idrisi/idrisi_model.dart';
import 'package:idrici_ai/neural/idrisi/idrisi_prompt.dart';
import 'package:idrici_ai/neural/idrisi/local_answer_engine.dart';
import 'package:idrici_ai/neural/idrisi/subword_tokenizer.dart';

EvidenceItem mem(String t) => EvidenceItem(EvidenceKind.memory, t);

LocalAnswerEngine realEngine() {
  final vocab = File('assets/model/idrisi_vocab.json').readAsStringSync();
  final lm = IdrisiLm.fromFile(
      IdrisiModelFile.parse(File('assets/model/idrisi_lm.idrisi').readAsBytesSync()));
  final words = (jsonDecode(File('assets/model/idrisi_template_words.json').readAsStringSync())
          as Map)['words'] as List;
  return LocalAnswerEngine(
      model: lm,
      tokenizer: SubwordTokenizer.fromJson(vocab),
      templateWords: words.map((e) => e as String).toSet());
}

void main() {
  group('ArabicText', () {
    test('تطبيع وجذر خفيف ومفاهيم', () {
      expect(ArabicText.terms('ما اسمي؟'), contains('اسم'));
      expect(ArabicText.terms('أين أسكن').intersection(ArabicText.terms('يسكن المستخدم في وهران')), isNotEmpty);
      expect(ArabicText.terms('ما مشروبي المفضل'), contains('#شراب'));
      expect(ArabicText.terms('يفضل المستخدم الشاي'), contains('#شراب'));
    });
  });

  group('EvidencePlanner', () {
    const planner = EvidencePlanner();

    test('سؤال عن ذكرى: النية recall والدليل الصحيح أولاً', () {
      final plan = planner.plan('ما اسمي', [
        EvidenceItem(EvidenceKind.knowledge, 'الخادم: حاسوب يقدم الخدمات'),
        mem('اسم المستخدم كريم'),
      ], const []);
      expect(plan.intent, 'recall');
      expect(plan.evidence.first.item.text, 'اسم المستخدم كريم');
      expect(plan.evidence.length, 1);
    });

    test('يربط تجربة فاشلة بمهارة الإصلاح (مصطلح مشترك) من نوع مختلف', () {
      final plan = planner.plan('لماذا فشل رفع الملف وكيف أصلحه', [
        EvidenceItem(EvidenceKind.experience, 'فشل رفع الملف بسبب ضعف الاتصال'),
        EvidenceItem(EvidenceKind.skill, 'تحسين الاتصال: أولا اقترب من الموجه، ثم أعد تشغيل الواي فاي، وأخيرا جرب مرة أخرى'),
        EvidenceItem(EvidenceKind.skill, 'ضبط المنبه: أولا افتح تطبيق الساعة، ثم اختر الوقت، وأخيرا فعل المنبه'),
      ], const []);
      expect(plan.intent, 'howto');
      expect(plan.evidence.length, 2);
      expect(plan.evidence[0].item.kind, EvidenceKind.experience);
      expect(plan.evidence[1].related, isTrue);
      expect(plan.evidence[1].item.text, contains('تحسين الاتصال'));
      expect(plan.linkCount, 1);
    });

    test('لا دليل ذو صلة => unknown، والدردشة لا تحتاج دليلاً', () {
      expect(planner.plan('كم رصيدي في البنك', [mem('اسم المستخدم كريم')], const []).intent, 'unknown');
      final chat = planner.plan('مرحبا', const [], const []);
      expect(chat.intent, 'chat');
      expect(chat.chatKind, 'greet');
    });

    test('سياق المحادثة يسند السؤال عند غياب الذكريات', () {
      final plan = planner.plan('أين أسكن', const [],
          const [PromptTurn('u', 'أنا أسكن في بجاية'), PromptTurn('b', 'حسنا')]);
      expect(plan.intent, 'recall');
      expect(plan.historySupport, contains('بجاية'));
    });

    test('كلمة مشتركة واحدة لا تربط سؤالاً عاماً برسالة قديمة', () {
      final plan = planner.plan('ما الفرق بين الخادم والحاسوب الشخصي', const [],
          const [PromptTurn('u', 'الخادم')]);
      expect(plan.historySupport, isNull);
      expect(plan.intent, 'unknown');
    });

    test('التكرار يُحذف ولا يتجاوز العدد الأقصى', () {
      final plan = planner.plan('ما اسمي', [
        mem('اسم المستخدم كريم'), mem('اسم المستخدم  كريم'),
      ], const []);
      expect(plan.evidence.length, 1);
    });
  });

  group('AnswerComposer', () {
    const composer = AnswerComposer();
    const planner = EvidencePlanner();

    test('يصوغ من الأدلة فقط ويربط بموصل', () {
      final q = 'لماذا فشل رفع الملف وكيف أصلحه';
      final plan = planner.plan(q, [
        EvidenceItem(EvidenceKind.experience, 'فشل رفع الملف بسبب ضعف الاتصال'),
        EvidenceItem(EvidenceKind.skill, 'تحسين الاتصال: أولا اقترب من الموجه'),
      ], const []);
      final text = composer.compose(plan, q, const []);
      expect(text, contains('ضعف الاتصال'));
      expect(text, contains('اقترب من الموجه'));
      expect(AnswerComposer.connectors.any(text.contains), isTrue);
    });

    test('غير معروف يعترف ولا يخترع', () {
      final plan = planner.plan('كم رصيدي', const [], const []);
      expect(composer.compose(plan, 'كم رصيدي', const []), AnswerComposer.unknownText);
    });
  });

  group('LocalAnswerEngine بلا نموذج (مُركِّب فقط)', () {
    const engine = LocalAnswerEngine();
    test('جواب مؤسس على ذكرى', () {
      final a = engine.answer(question: 'ما اسمي', candidates: [mem('اسم المستخدم كريم')]);
      expect(a.mode, LocalAnswerMode.composed);
      expect(a.text, contains('كريم'));
    });
    test('حساب حتمي', () {
      final a = engine.answer(question: 'احسب 12 × 7', candidates: const []);
      expect(a.mode, LocalAnswerMode.calculated);
      expect(a.text, 'الناتج: 84');
    });
    test('تاريخ لا يُحسب كعملية', () {
      final a = engine.answer(question: 'موعدي يوم 10/12 الساعة الخامسة', candidates: const []);
      expect(a.mode, isNot(LocalAnswerMode.calculated));
    });
    test('سؤال فارغ يرمي', () {
      expect(() => engine.answer(question: '  ', candidates: const []), throwsArgumentError);
    });
  });

  group('LocalAnswerEngine مع النموذج العصبي الفعلي', () {
    final engine = realEngine();
    test('النموذج متاح', () => expect(engine.neuralAvailable, isTrue));

    test('ذكرى: الجواب يحوي القيمة المخزنة (عصبي أو مُركَّب بعد فحص التأسيس)', () {
      final a = engine.answer(question: 'ما اسمي', candidates: [mem('اسم المستخدم كريم')]);
      expect(a.text, contains('كريم'));
      expect(a.mode, anyOf(LocalAnswerMode.neural, LocalAnswerMode.composed));
    });

    test('ربط تجربة ومهارة في جواب واحد', () {
      final a = engine.answer(question: 'لماذا فشل رفع الملف وكيف أصلحه', candidates: [
        EvidenceItem(EvidenceKind.experience, 'فشل رفع الملف بسبب ضعف الاتصال'),
        EvidenceItem(EvidenceKind.skill, 'تحسين الاتصال: أولا اقترب من الموجه، ثم أعد تشغيل الواي فاي، وأخيرا جرب مرة أخرى'),
      ]);
      expect(a.linkCount, 1);
      expect(a.text, contains('ضعف الاتصال'));
      expect(a.text, contains('الموجه'));
    });

    test('سياق المحادثة وحده يكفي', () {
      final a = engine.answer(question: 'أين أسكن', candidates: const [],
          history: const [PromptTurn('u', 'أنا أسكن في بجاية'), PromptTurn('b', 'حسنا، فهمت.')]);
      expect(a.text, contains('بجاية'));
    });

    test('السؤال الشخصي غير المدعوم يظل مجهولاً ولا يخمّن', () {
      final a = engine.answer(question: 'كم رصيدي في البنك', candidates: [mem('اسم المستخدم كريم')]);
      expect(a.mode, LocalAnswerMode.unknown);
      expect(a.text, contains('لا أملك'));
    });

    test('سؤال معرفة عامة يمر إلى نية fact بدلاً من إيقاف التوليد عند unknown', () {
      final a = engine.answer(
          question: 'ما الفرق بين الذكاء الاصطناعي والتعلم الآلي؟', candidates: const []);
      expect(a.mode, LocalAnswerMode.neuralUnverified);
      expect(a.intent, 'fact');
      expect(a.text, isNotEmpty);
      expect(a.notes.join(' '), contains('غير متحققة'));
    });

    test('وضع التشخيص يقبل النص المولّد حتى إن لم يتقاطع مع السؤال', () {
      final a = engine.answer(question: 'ما عاصمة الجزائر؟', candidates: const []);
      expect(a.mode, LocalAnswerMode.neuralUnverified);
      expect(a.text, isNotEmpty);
      expect(a.notes.join(' '), contains('وضع تشخيص'));
    });

    test('دردشة', () {
      final a = engine.answer(question: 'مرحبا', candidates: const []);
      expect(a.intent, 'chat');
      expect(a.text.trim(), isNotEmpty);
    });
  });
}

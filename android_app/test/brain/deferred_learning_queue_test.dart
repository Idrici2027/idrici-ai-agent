import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_search.dart';
import 'package:idrici_ai/brain/conversation_retrieval.dart';
import 'package:idrici_ai/brain/deferred_learning_queue.dart';

// اختبارات C5A: قائمة التعلم المؤجلة.
// الحالة: مكتوبة ولم تُشغَّل في بيئة الإعداد (لا Dart ولا Flutter SDK).
// شغّلها على جهاز فيه Flutter: flutter test test/brain/deferred_learning_queue_test.dart

const _emptyPack = BrainContextPack(
  items: <BrainContextItem>[],
  omitted: <BrainContextOmit, int>{},
  terms: <String>['عاصمه', 'فرنسا'],
);

BrainContextPack _packWithOmit(Map<BrainContextOmit, int> omitted) =>
    BrainContextPack(
        items: const <BrainContextItem>[],
        omitted: omitted,
        terms: const <String>['عاصمه', 'فرنسا']);

BrainContextPack _packWithItem() => BrainContextPack(
      items: [
        BrainContextItem(
          ref: BrainItemRef(BrainSearchKind.knowledge, 'k1'),
          text: 'عاصمة فرنسا: باريس',
          source: 'user',
          status: 'active',
          score: 0.9,
        ),
      ],
      omitted: const <BrainContextOmit, int>{},
      terms: const <String>['عاصمه', 'فرنسا'],
    );

void main() {
  late Directory dir;
  late DeferredLearningQueue queue;
  late DeferredLearningRecorder recorder;
  var learningOn = true;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('deferred_c5a_');
    learningOn = true;
    queue = DeferredLearningQueue(
        file: () async => File('${dir.path}/${DeferredLearningQueue.fileName}'));
    recorder = DeferredLearningRecorder(
        queue: queue, isAutoLearnEnabled: () async => learningOn);
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  Future<DeferredNoteResult> note(String q,
          {BrainContextPack pack = _emptyPack,
          DeferredServerOutcome outcome = DeferredServerOutcome.unreachable,
          List<DeferredContextTurn> recent = const []}) =>
      recorder.noteTurn(
          conversationId: 'c1',
          message: q,
          pack: pack,
          recent: recent,
          serverOutcome: outcome);

  group('الكشف', () {
    test('سؤال بلا عنصر محلي ذي صلة يُسجَّل بسببه وسياقه', () async {
      final r = await note('ما عاصمة فرنسا؟', recent: const [
        DeferredContextTurn('user', 'مرحبا'),
        DeferredContextTurn('assistant', 'أهلاً'),
      ]);
      expect(r, DeferredNoteResult.recorded);
      final items = await queue.readAll();
      expect(items, hasLength(1));
      final i = items.single;
      expect(i.reasonCode, 'noLocalMatch');
      expect(i.reasonText, isNotEmpty);
      expect(i.conversationId, 'c1');
      expect(i.recent, hasLength(2));
      expect(i.serverOutcome, 'unreachable');
      expect(i.status, 'deferred');
      expect(i.isKnowledge, isFalse);
    });

    test('مطابقة ضعيفة فقط = weakMatchOnly', () async {
      await note('ما عاصمة فرنسا؟',
          pack: _packWithOmit({BrainContextOmit.weakMatch: 3}));
      expect((await queue.readAll()).single.reasonCode, 'weakMatchOnly');
    });

    test('تعذّر العقل = brainUnavailable لا فجوة معرفة', () async {
      await note('ما عاصمة فرنسا؟',
          pack: const BrainContextPack.skipped(
              BrainContextSkip.storageUnavailable));
      final i = (await queue.readAll()).single;
      expect(i.reasonCode, 'brainUnavailable');
      expect(i.retrievalSkip, 'storageUnavailable');
    });

    test('لا يُسجَّل إن وُجد في العقل عنصر ذو صلة', () async {
      expect(await note('ما عاصمة فرنسا؟', pack: _packWithItem()),
          DeferredNoteResult.skippedLocalHasContext);
      expect(
          await note('ما عاصمة فرنسا؟',
              pack: _packWithOmit({BrainContextOmit.alreadyInConversation: 1})),
          DeferredNoteResult.skippedLocalHasContext);
      expect(await queue.count(), 0);
    });

    test('ما ليس سؤالاً لا يُسجَّل', () async {
      expect(await note('افتح الإعدادات'), DeferredNoteResult.skippedNotAQuestion);
      expect(await queue.count(), 0);
    });

    test('كلمة استفهام بلا علامة، ومع «و»', () async {
      expect(await note('كيف أصلح الصنبور'), DeferredNoteResult.recorded);
      expect(await note('وماذا عن الكهرباء المنزلية'), DeferredNoteResult.recorded);
      expect(await queue.count(), 2);
    });

    test('سؤال بلا كلمات مفيدة لا يُسجَّل', () async {
      expect(await note('ما هذا؟'), DeferredNoteResult.skippedNothingSearchable);
    });

    test('سؤال يشبه سراً لا يُسجَّل، ولا يدخل السياقَ سرٌّ', () async {
      expect(await note('ما كلمة المرور password الخاصة بي؟'),
          DeferredNoteResult.skippedSensitive);
      await note('ما عاصمة فرنسا؟', recent: const [
        DeferredContextTurn('user', 'my api key sk-abcdefghijklmnopqrstuv'),
        DeferredContextTurn('user', 'مرحبا'),
      ]);
      final i = (await queue.readAll()).single;
      expect(i.recent.map((r) => r.text), ['مرحبا']);
    });

    test('التعلم موقوف أو إعداده تالف = لا تسجيل', () async {
      learningOn = false;
      expect(await note('ما عاصمة فرنسا؟'), DeferredNoteResult.skippedLearningOff);
      final broken = DeferredLearningRecorder(
          queue: queue, isAutoLearnEnabled: () async => throw StateError('x'));
      expect(
          await broken.noteTurn(
              conversationId: 'c1',
              message: 'ما عاصمة فرنسا؟',
              pack: _emptyPack,
              serverOutcome: DeferredServerOutcome.failed),
          DeferredNoteResult.skippedLearningOff);
      expect(await queue.count(), 0);
    });
  });

  group('القائمة', () {
    test('السؤال نفسه يُدمج: عدّاد ووقت، بلا عنصر ثان', () async {
      await note('ما عاصمة فرنسا؟');
      final first = (await queue.readAll()).single;
      final r = await note('ما هي عاصمة فرنسا؟',
          outcome: DeferredServerOutcome.replied);
      expect(r, DeferredNoteResult.merged);
      final items = await queue.readAll();
      expect(items, hasLength(1));
      expect(items.single.id, first.id);
      expect(items.single.seenCount, 2);
      expect(items.single.question, first.question);
      expect(items.single.serverOutcome, 'replied');
    });

    test('تبقى بعد إعادة الفتح، وتُحذف بالمعرّف أو كلها', () async {
      await note('ما عاصمة فرنسا؟');
      await note('كيف أصلح الصنبور');
      final reopened = DeferredLearningQueue(
          file: () async =>
              File('${dir.path}/${DeferredLearningQueue.fileName}'));
      final items = await reopened.readAll();
      expect(items, hasLength(2));
      expect(await reopened.remove(items.first.id), isTrue);
      expect(await reopened.remove('nope'), isFalse);
      expect(await reopened.count(), 1);
      expect(await reopened.clear(), isTrue);
      expect(await reopened.count(), 0);
    });

    test('سقف القائمة يُسقط الأقدم', () async {
      for (var n = 0; n < DeferredLearningQueue.maxItems + 5; n++) {
        await note('ما معنى المصطلح${_letters(n)} التقني؟');
      }
      final items = await queue.readAll();
      expect(items, hasLength(DeferredLearningQueue.maxItems));
      expect(items.last.question, contains(_letters(DeferredLearningQueue.maxItems + 4)));
    });

    test('ليست معرفة: لا حقل إجابة، ولا يُقبل إن وُجد في الملف', () async {
      await note('ما عاصمة فرنسا؟');
      final file = File('${dir.path}/${DeferredLearningQueue.fileName}');
      final doc = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final item = (doc['items'] as List).single as Map<String, dynamic>;
      expect(item.containsKey('answer'), isFalse);
      expect(item['isKnowledge'], false);
      expect(item['status'], 'deferred');
      // ملف عُبث به بإضافة «answer»: لا يظهر في العنصر المقروء.
      item['answer'] = 'باريس';
      await file.writeAsString(jsonEncode(doc));
      final read = (await queue.readAll()).single;
      expect(jsonEncode(read.toJson()), isNot(contains('باريس')));
    });

    test('ملف تالف يُنقل جانباً وتبدأ قائمة فارغة دون رمي', () async {
      final file = File('${dir.path}/${DeferredLearningQueue.fileName}');
      await file.writeAsString('{not json');
      expect(await queue.readAll(), isEmpty);
      expect(await File('${file.path}.bad').exists(), isTrue);
      expect(await note('ما عاصمة فرنسا؟'), DeferredNoteResult.recorded);
    });
  });
}

// حروف عربية فريدة لكل رقم كي تختلف كلمات الاستعلام (فلا تُدمج).
String _letters(int n) {
  const base = 'ابتثجحخدذرزسشصضطظعغفقكلمنهوي';
  var out = '';
  var v = n;
  do {
    out += base[v % base.length];
    v ~/= base.length;
  } while (v > 0);
  return 'م$out';
}

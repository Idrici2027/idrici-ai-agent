import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_item_purger.dart';
import 'package:idrici_ai/brain/brain_storage.dart';
import 'package:idrici_ai/brain/brain_storage_location.dart';
import 'package:idrici_ai/brain/experience_repository.dart';
import 'package:idrici_ai/brain/knowledge_repository.dart';
import 'package:idrici_ai/brain/method_library.dart';
import 'package:idrici_ai/chat_api.dart';

// اختبارات مكتبة الأساليب (C3).
// الحالة: كُتبت ولم تُشغَّل (لا Dart ولا Flutter SDK في بيئة الإعداد).
// للتشغيل: cd android_app && flutter test test/brain/method_library_test.dart

/// خادم مزيّف: يعيد ما تضبطه الاختبارات أو يرمي انقطاعاً.
class FakeRemote implements MethodRemote {
  Object? researchResult;
  bool offline = false;
  int researchCalls = 0;
  int explainCalls = 0;
  Map<String, dynamic> examResult = {};
  Map<String, dynamic> gradeResult = {};

  void _maybeOffline() {
    if (offline) throw ChatApiException('تعذر الاتصال', offline: true);
  }

  @override
  Future<Map<String, dynamic>> research(
    String name, {
    Map<String, dynamic>? known,
    List<Map<String, dynamic>> history = const [],
    Map<String, dynamic>? clarification,
    bool havePack = false,
    bool refresh = false,
  }) async {
    researchCalls++;
    _maybeOffline();
    return researchResult! as Map<String, dynamic>;
  }

  @override
  Future<Map<String, dynamic>> explain({
    required String name,
    required String lang,
    required Map<String, dynamic> pack,
    String? focus,
  }) async {
    explainCalls++;
    _maybeOffline();
    return {
      'sections': [
        {'key': 'definition_history', 'title': 'T', 'body': 'نص $lang ${focus ?? ''}'},
      ],
    };
  }

  @override
  Future<Map<String, dynamic>> exam({
    required String name,
    required String lang,
    required int level,
    required Map<String, dynamic> pack,
    required List<String> avoid,
  }) async {
    _maybeOffline();
    return {...examResult, 'avoidSeen': avoid};
  }

  @override
  Future<Map<String, dynamic>> grade({
    required Map<String, dynamic> exam,
    required Map<String, String> answers,
    required String lang,
  }) async {
    _maybeOffline();
    return gradeResult;
  }
}

Map<String, dynamic> _ok({String status = 'ready'}) => {
      'status': status,
      'retrieved_at': '2026-11-23T10:00:00Z',
      'verification': {'level': status == 'ready' ? 'strong' : 'single'},
      'sources': [
        {'id': 'S1', 'provider': 'wikipedia', 'title': 'K-means', 'url': 'https://en.wikipedia.org/wiki/K-means'},
      ],
      'references': [],
      'pack': {
        'summary_ar': 'ملخص',
        'sections': [
          {'key': 'definition', 'text': 'تقسيم البيانات', 'cites': ['S1']},
          {'key': 'steps', 'items': ['اختر المراكز', 'أسند النقاط'], 'cites': ['S1']},
          {'key': 'advantages', 'items': ['بسيط'], 'cites': ['S1']},
        ],
      },
    };

void main() {
  late Directory tmp;
  late BrainStorage storage;
  late MemoryMethodRegistryStore registry;
  late FakeRemote remote;
  late MethodLibrary lib;
  late List<String> purged;

  MethodLibrary make0() => MethodLibrary(
        registry: registry,
        storage: storage,
        remote: remote,
        purge: (kind, id) async {
          purged.add('${kind.name}:$id');
          if (kind == BrainPurgeKind.knowledge) {
            final repo = KnowledgeRepository(storage.database);
            final k = repo.getById(id);
            if (k != null) {
              repo.archive(id);
              repo.delete(id, confirm: true, detachLinks: true);
            }
          } else if (kind == BrainPurgeKind.experience) {
            final repo = ExperienceRepository(storage.database);
            if (repo.getById(id) != null) {
              repo.delete(id, confirm: true, detachLinks: true);
            }
          }
        },
      );

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('idrici_c3_');
    storage = BrainStorage(
      provider: InternalBrainLocationProvider(baseDirectory: () async => tmp),
    );
    await storage.initialize();
    registry = MemoryMethodRegistryStore();
    remote = FakeRemote();
    purged = [];
    lib = make0();
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('الاسم وحده ليس تعلماً ولا صف معرفة', () async {
    final rec = await lib.addName('  K-means ');
    expect(rec.name, 'K-means');
    expect(rec.status, MethodStatus.added);
    expect(rec.hasKnowledge, isFalse);
    expect(KnowledgeRepository(storage.database).count(), 0);
    expect(() => lib.explain(rec.id, 'ar'), throwsA(isA<MethodLibraryException>()));
  });

  test('رفض الاسم المكرر والفارغ', () async {
    await lib.addName('K-means');
    expect(() => lib.addName('k means'), throwsA(isA<MethodLibraryException>()));
    expect(() => lib.addName('--'), throwsA(isA<MethodLibraryException>()));
  });

  test('انقطاع الاتصال يؤجّل دون فقد الاسم ثم يكتمل عند عودته', () async {
    final rec = await lib.addName('CNN');
    remote.offline = true;
    final waiting = await lib.research(rec.id);
    expect(waiting.status, MethodStatus.added);
    expect(waiting.waiting, isTrue);
    expect(KnowledgeRepository(storage.database).count(), 0);

    remote
      ..offline = false
      ..researchResult = _ok();
    expect(await lib.syncWhenOnline(), 1);
    final done = (await lib.load()).single;
    expect(done.status, MethodStatus.ready);
    expect(done.waiting, isFalse);
    expect(KnowledgeRepository(storage.database).count(), 3);
  });

  test('فشل البحث بلا مصادر يسجَّل فشلاً ولا يحفظ معرفة', () async {
    final rec = await lib.addName('Foo');
    remote.researchResult = {'status': 'failed', 'error': 'no_sources', 'pack': null};
    final r = await lib.research(rec.id);
    expect(r.status, MethodStatus.failed);
    expect(r.error, isNotEmpty);
    expect(KnowledgeRepository(storage.database).count(), 0);
  });

  test('مصدر واحد = تم التعلم، ومصدران = جاهز، والمعرفة مخزنة محلياً', () async {
    final rec = await lib.addName('K-means');
    remote.researchResult = _ok(status: 'learned');
    expect((await lib.research(rec.id)).status, MethodStatus.learned);
    final items = KnowledgeRepository(storage.database).list(type: methodSectionType);
    expect(items.length, 3);
    expect(items.first.metadata[methodMetaKey]['methodId'], rec.id);
  });

  test('الشرح يُحفظ ويُعاد دون شبكة', () async {
    final rec = await lib.addName('K-means');
    remote.researchResult = _ok();
    await lib.research(rec.id);
    await lib.explain(rec.id, 'fr');
    remote.offline = true;
    final again = await lib.explain(rec.id, 'fr');
    expect(again.first['body'], contains('fr'));
    expect(remote.explainCalls, 1);
    expect(() => lib.explain(rec.id, 'en'), throwsA(isA<MethodLibraryException>()));
  });

  test('تعمّق أكثر يُحفظ ويُعاد للنقطة نفسها', () async {
    final rec = await lib.addName('K-means');
    remote.researchResult = _ok();
    await lib.research(rec.id);
    final a = await lib.deepen(rec.id, 'ar', 'اختيار k');
    final calls = remote.explainCalls;
    final b = await lib.deepen(rec.id, 'ar', 'اختيار K');
    expect(b['at'], a['at']);
    expect(remote.explainCalls, calls);
  });

  test('امتحان ثم تصحيح يسجّلان تجربة في سجل التعلم', () async {
    final rec = await lib.addName('K-means');
    remote.researchResult = _ok();
    await lib.research(rec.id);
    remote.examResult = {
      'level': 5,
      'questions': [
        {'id': 'q1', 'prompt': 'س1', 'type': 'theory', 'points': 100.0, 'model_answer': 'ج'},
      ],
    };
    final exam = await lib.newExam(rec.id, 'ar', 5);
    remote.gradeResult = {
      'percent': 55.0,
      'outcome': 'partial',
      'weaknesses': ['التقارب'],
      'grades': [
        {'id': 'q1', 'score': 55.0, 'max': 100.0, 'reasoning': 3, 'skipped': false},
      ],
    };
    final res = await lib.gradeExam(
        id: rec.id, exam: exam, answers: {'q1': 'إجابة'}, lang: 'ar');
    expect(res.warning, isNull);
    final exps = ExperienceRepository(storage.database).list(type: methodExamType);
    expect(exps.single.outcome, '55.0%');
    expect(exps.single.metadata['learning']['outcome'], 'partial');
    final progress = MethodLibrary.progressOf((await lib.load()).single);
    expect(progress['count'], 1);
    expect(progress['weaknesses'], ['التقارب']);

    // الامتحان التالي يتجنّب أسئلة السابق
    final next = await lib.newExam(rec.id, 'ar', 5);
    expect(next['avoidSeen'], ['س1']);
  });

  test('الحذف يزيل معارف الأسلوب فقط ولا يمس المعرفة المستقلة', () async {
    final independent = KnowledgeRepository(storage.database)
        .create(title: 'معرفة مستقلة', content: 'لا علاقة لها');
    final rec = await lib.addName('K-means');
    remote.researchResult = _ok();
    await lib.research(rec.id);
    expect(KnowledgeRepository(storage.database).count(), 4);

    await lib.deleteMethod(rec.id);
    final left = KnowledgeRepository(storage.database).list();
    expect(left.map((k) => k.id), [independent.id]);
    expect(await lib.load(), isEmpty);
    expect(purged.where((p) => p.startsWith('knowledge:')).length, 3);
  });

  test('ملف السجل التالف يرمي خطأً ولا يُكتب فوقه', () async {
    registry.content = '{not json';
    expect(() => lib.load(), throwsA(isA<MethodLibraryException>()));
    expect(registry.content, '{not json');
  });

  test('السجل يُحفظ ويُقرأ كاملاً', () async {
    final rec = await lib.addName('K-means');
    remote.researchResult = _ok();
    await lib.research(rec.id);
    final fresh = make0();
    final loaded = (await fresh.load()).single;
    expect(loaded.status, MethodStatus.ready);
    expect(loaded.knowledgeIds.length, 3);
    expect(jsonDecode(registry.content!)['version'], 1);
  });
}

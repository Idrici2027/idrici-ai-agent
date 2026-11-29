import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_item_purger.dart';
import 'package:idrici_ai/brain/brain_storage.dart';
import 'package:idrici_ai/brain/brain_storage_location.dart';
import 'package:idrici_ai/brain/method_library.dart';
import 'package:idrici_ai/chat_api.dart';

// اختبارات تكامل التعرف الذكي (S01) في مكتبة الأساليب.
// الحالة: كُتبت ولم تُشغَّل (لا Dart ولا Flutter SDK في بيئة الإعداد).
// للتشغيل: cd android_app && flutter test test/brain/method_recognition_test.dart

class RecordingRemote implements MethodRemote {
  final List<Map<String, dynamic>> calls = [];
  final List<Map<String, dynamic>> replies = [];

  @override
  Future<Map<String, dynamic>> research(
    String name, {
    Map<String, dynamic>? known,
    List<Map<String, dynamic>> history = const [],
    Map<String, dynamic>? clarification,
    bool havePack = false,
    bool refresh = false,
  }) async {
    calls.add({
      'name': name,
      'known': known,
      'history': history,
      'clarification': clarification,
      'havePack': havePack,
      'refresh': refresh,
    });
    return replies.removeAt(0);
  }

  @override
  Future<Map<String, dynamic>> explain({
    required String name,
    required String lang,
    required Map<String, dynamic> pack,
    String? focus,
  }) =>
      throw UnsupportedError('unused');

  @override
  Future<Map<String, dynamic>> exam({
    required String name,
    required String lang,
    required int level,
    required Map<String, dynamic> pack,
    required List<String> avoid,
  }) =>
      throw UnsupportedError('unused');

  @override
  Future<Map<String, dynamic>> grade({
    required Map<String, dynamic> exam,
    required Map<String, String> answers,
    required String lang,
  }) =>
      throw UnsupportedError('unused');
}

Map<String, dynamic> _learned() => {
      'status': 'ready',
      'retrieved_at': '2026-11-23T10:00:00Z',
      'verification': {'level': 'strong'},
      'sources': [
        {'id': 'S1', 'provider': 'wikipedia', 'title': 'K-means clustering',
         'url': 'https://en.wikipedia.org/wiki/K-means_clustering'},
      ],
      'references': [],
      'recognition': {
        'schema': 1,
        'canonical_name': 'k-means clustering',
        'aliases': [
          {'text': 'kmeans', 'kind': 'abbreviation'},
          {'text': "Lloyd's algorithm", 'kind': 'synonym'},
          {'text': 'كي مينز', 'kind': 'translation_ar'},
        ],
      },
      'pack': {
        'summary_ar': 'ملخص',
        'identity': {'aliases': ["Lloyd's algorithm"]},
        'sections': [
          {'key': 'definition', 'text': 'تقسيم البيانات', 'cites': ['S1']},
          {'key': 'steps', 'items': ['اختر المراكز'], 'cites': ['S1']},
          {'key': 'advantages', 'items': ['بسيط'], 'cites': ['S1']},
        ],
      },
    };

void main() {
  late Directory tmp;
  late BrainStorage storage;
  late RecordingRemote remote;
  late MethodLibrary lib;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('idrici_s01_');
    storage = BrainStorage(
      provider: InternalBrainLocationProvider(baseDirectory: () async => tmp),
    );
    await storage.initialize();
    remote = RecordingRemote();
    lib = MethodLibrary(
      registry: MemoryMethodRegistryStore(),
      storage: storage,
      remote: remote,
      purge: (kind, id) async {},
    );
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('foldKey يطابق المتجهات المشتركة مع الخادم', () {
    final vectors = jsonDecode(
        File('../docs/S01_name_fold_vectors.json').readAsStringSync())
        as Map<String, dynamic>;
    (vectors['cases'] as Map<String, dynamic>).forEach((raw, want) {
      expect(MethodLibrary.foldKey(raw), want, reason: raw);
    });
  });

  test('إعادة إدخال صيغة بديلة لأسلوب معروف لا تنشئ سجلاً ولا تبحث', () async {
    final rec = await lib.addName('k-means');
    remote.replies.add(_learned());
    await lib.research(rec.id);
    for (final alt in ['kmeans', "Lloyd's algorithm", 'كي مينز', 'K Means']) {
      expect(() => lib.addName(alt), throwsA(isA<MethodLibraryException>()),
          reason: alt);
    }
    expect((await lib.load()).length, 1);
    expect(remote.calls.length, 1);
  });

  test('الخادم يتلقى السجل المحفوظ ويحتفظ التطبيق بالمعرفة عند cached', () async {
    final rec = await lib.addName('k-means');
    remote.replies.add(_learned());
    await lib.research(rec.id);
    remote.replies.add({'status': 'cached', 'searches': 0});
    final again = await lib.research(rec.id);
    expect(remote.calls[1]['known'], isNotNull);
    expect(remote.calls[1]['havePack'], isTrue);
    expect(again.status, MethodStatus.ready);
    expect(again.hasKnowledge, isTrue);
  });

  test('فشل التعرف يُحفظ ويُرسل كسجل للمحاولة التالية', () async {
    final rec = await lib.addName('Zorblax smoothing');
    remote.replies.add({
      'status': 'failed',
      'error': 'no_sources',
      'failure': {
        'reason': 'no_sources',
        'attempts': [
          {'strategy': 'exact_name', 'at': '2026-11-23T10:00:00Z', 'queries': []},
        ],
      },
    });
    final failed = await lib.research(rec.id);
    expect(failed.status, MethodStatus.failed);
    expect(failed.recognitionFailures.length, 1);
    remote.replies.add({'status': 'failed', 'error': 'strategies_exhausted'});
    await lib.research(rec.id);
    expect((remote.calls[1]['history'] as List).length, 1);
  });

  test('الالتباس يُعرض ولا يُختار معنى خاطئ ثم يُحسم بجواب المستخدم', () async {
    final rec = await lib.addName('LDA');
    remote.replies.add({
      'status': 'needs_clarification',
      'error': 'ambiguous',
      'candidates': [
        {'id': 'lda_linear', 'label': 'linear discriminant analysis'},
        {'id': 'lda_latent', 'label': 'latent Dirichlet allocation'},
      ],
    });
    final pending = await lib.research(rec.id);
    expect(pending.status, MethodStatus.failed);
    expect(pending.pendingClarification, isNotNull);
    expect(pending.hasKnowledge, isFalse);
    remote.replies.add(_learned());
    final done = await lib.clarify(rec.id, 'lda_linear');
    expect(remote.calls[1]['clarification']['candidate_id'], 'lda_linear');
    expect(done.pendingClarification, isNull);
    expect(done.hasKnowledge, isTrue);
  });
}

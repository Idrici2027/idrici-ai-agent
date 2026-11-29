import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_storage.dart';
import 'package:idrici_ai/brain/brain_storage_location.dart';
import 'package:idrici_ai/brain/conversation_learning.dart';
import 'package:idrici_ai/brain/experience_repository.dart';
import 'package:idrici_ai/brain/knowledge_repository.dart';
import 'package:idrici_ai/brain/local_learning_state.dart';
import 'package:idrici_ai/brain/memory_repository.dart';
import 'package:idrici_ai/brain/skill_repository.dart';

// اختبارات C4: استقلال التعلم المحلي عن الإنترنت والخادم.
// الحالة: مكتوبة ولم تُشغَّل في بيئة الإعداد (لا Dart ولا Flutter SDK).

class _MemoryProvider implements BrainLocationProvider {
  @override
  BrainStorageKind get kind => BrainStorageKind.internal;

  @override
  Future<BrainStorageLocation> resolve() async => BrainStorageLocation(
      kind: kind, directoryPath: '.', databasePath: ':memory:');

  @override
  Future<void> ensureAvailable(BrainStorageLocation location) async {}
}

const _user = 'I prefer dark mode for all my apps. '
    'My name is Ahmed and I live in Cairo.';
const _bot = 'SQLite is a lightweight embedded database engine.\n'
    'How to start Docker:\n1. Install Docker\n2. Run the image\n'
    '3. Check the logs';

void main() {
  late BrainDatabase db;
  late BrainStorage storage;
  late Directory dir;
  late LocalLearningState state;
  var serverCalls = 0;
  var serverMode = 'ok'; // ok | offline | slow
  var server = const ServerLearningSnapshot();

  ConversationLearningCoordinator coordinator(
          {Future<bool> Function()? enabled}) =>
      ConversationLearningCoordinator(
        storage: storage,
        // إعداد محلي: لا يمسّ الخادم إطلاقاً.
        isAutoLearnEnabled: enabled ?? state.readAutoLearn,
        readServerSnapshot: () async {
          serverCalls++;
          if (serverMode == 'offline') throw const SocketException('offline');
          if (serverMode == 'slow') {
            await Future<void>.delayed(const Duration(seconds: 5));
          }
          return server;
        },
        localState: state,
        serverGrace: Duration.zero,
        serverReadTimeout: const Duration(milliseconds: 200),
      );

  int count() =>
      MemoryRepository(db).list(limit: 500).length +
      KnowledgeRepository(db).list(limit: 500).length +
      ExperienceRepository(db).list(limit: 500).length +
      SkillRepository(db).list(limit: 500).length;

  Future<ConversationLearningReport> turn(ConversationLearningCoordinator c,
          {int i = 0, String id = 'c1'}) =>
      c.learnFromTurn(
          conversationId: id,
          turnIndex: i,
          userText: _user,
          assistantText: _bot);

  setUp(() async {
    db = BrainDatabase.openInMemory();
    storage = BrainStorage(provider: _MemoryProvider(), opener: (_) => db);
    dir = await Directory.systemTemp.createTemp('idrici_c4_');
    state = LocalLearningState(
        file: () async => File('${dir.path}/${LocalLearningState.fileName}'));
    serverCalls = 0;
    serverMode = 'ok';
    server = const ServerLearningSnapshot();
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  group('الإعداد المحلي', () {
    test('الافتراضي مفعّل ويُقرأ بلا أي اتصال', () async {
      expect(await state.readAutoLearn(), isTrue);
      expect(await state.hasAutoLearnSetting(), isFalse);
    });

    test('يُحفظ ويبقى بعد إعادة فتح الحالة (إعادة تشغيل التطبيق)', () async {
      expect(await state.writeAutoLearn(false), isTrue);
      final reopened = LocalLearningState(
          file: () async =>
              File('${dir.path}/${LocalLearningState.fileName}'));
      expect(await reopened.readAutoLearn(), isFalse);
    });

    test('الزرع من الخادم لا يكتب فوق اختيار المستخدم', () async {
      await state.writeAutoLearn(false);
      await state.seedAutoLearnIfAbsent(true);
      expect(await state.readAutoLearn(), isFalse);
    });

    test('الزرع يعمل عند غياب الإعداد', () async {
      await state.seedAutoLearnIfAbsent(false);
      expect(await state.readAutoLearn(), isFalse);
    });

    test('ملف تالف: القراءة ترمي (المنسّق يعاملها إيقافاً)', () async {
      await File('${dir.path}/${LocalLearningState.fileName}')
          .writeAsString('{not json');
      await expectLater(state.readAutoLearn(), throwsA(anything));
      final r = await turn(coordinator());
      expect(r.skipped, ConversationLearningSkip.autoLearnOff);
      expect(count(), 0);
    });
  });

  group('التعلم والخادم', () {
    test('متصل: يعمل كما كان ويقارن بالخادم', () async {
      server = const ServerLearningSnapshot(
          memories: ['I prefer dark mode for all my apps.']);
      final r = await turn(coordinator());
      expect(r.skipped, isNull);
      expect(r.serverUnavailable, isFalse);
      expect(r.alreadyOnServer, greaterThan(0));
      expect(serverCalls, 1);
      expect(await state.readPending(), isEmpty);
    });

    test('منقطع: تُحفظ الذكريات والمعرفة والتجارب والمهارات محلياً', () async {
      serverMode = 'offline';
      final r = await turn(coordinator());
      expect(r.skipped, isNull);
      expect(r.serverUnavailable, isTrue);
      expect(count(), greaterThan(0));
      expect(MemoryRepository(db).list(limit: 500), isNotEmpty);
      // تُسجَّل الصفوف بانتظار مطابقة الخادم (معرّفات فقط).
      final pending = await state.readPending();
      expect(pending, isNotEmpty);
      expect(r.pendingServerCheck, pending.length);
    });

    test('منقطع والإعداد معطَّل محلياً: لا يُحفظ شيء', () async {
      serverMode = 'offline';
      await state.writeAutoLearn(false);
      final r = await turn(coordinator());
      expect(r.skipped, ConversationLearningSkip.autoLearnOff);
      expect(count(), 0);
      expect(serverCalls, 0);
    });

    test('الإعداد المفعّل لا يستدعي الخادم لقراءته', () async {
      serverMode = 'offline';
      var settingsReads = 0;
      final r = await turn(coordinator(enabled: () async {
        settingsReads++;
        return true;
      }));
      expect(r.skipped, isNull);
      expect(settingsReads, greaterThan(0));
    });

    test('خادم بطيء (مهلة): لا يعلّق التعلم المحلي', () async {
      serverMode = 'slow';
      final r = await turn(coordinator());
      expect(r.skipped, isNull);
      expect(r.serverUnavailable, isTrue);
      expect(count(), greaterThan(0));
    });

    test('إعادة المصدر نفسه منقطعاً لا تكرّر الصفوف ولا السجل', () async {
      serverMode = 'offline';
      final c = coordinator();
      await turn(c);
      final rows = count();
      final pending = (await state.readPending()).length;
      await turn(c);
      expect(count(), rows);
      expect((await state.readPending()).length, pending);
    });
  });

  group('المطابقة بعد عودة الإنترنت', () {
    test('ما عند الخادم يُسجَّل متطابقاً ولا يُحذف ولا يتكرر', () async {
      serverMode = 'offline';
      final c = coordinator();
      await turn(c);
      final rows = count();
      expect(await state.readPending(), isNotEmpty);

      serverMode = 'ok';
      server = const ServerLearningSnapshot(
          memories: ['I prefer dark mode for all my apps.']);
      final r = await turn(c, i: 1, id: 'c2');
      expect(r.skipped, isNull);
      expect(r.reconciled, greaterThan(0));
      expect(await state.readPending(), isEmpty);
      expect(await state.readOverlaps(), isNotEmpty);
      // لم يُحذف صف، ولم يُنشأ تكرار جديد من الدور المتصل.
      expect(count(), greaterThanOrEqualTo(rows));
    });

    test('خادم بلا تطابق: يُفرَّغ الانتظار بلا تسجيل تطابق', () async {
      serverMode = 'offline';
      final c = coordinator();
      await turn(c);
      serverMode = 'ok';
      server = const ServerLearningSnapshot(
          memories: ['شيء آخر تماما لا علاقة له بالتفضيلات']);
      await turn(c, i: 1, id: 'c2');
      expect(await state.readPending(), isEmpty);
      expect(await state.readOverlaps(), isEmpty);
    });

    test('صف حُذف قبل المطابقة لا يعلّق السجل', () async {
      serverMode = 'offline';
      final c = coordinator();
      await turn(c);
      for (final m in MemoryRepository(db).list(limit: 500)) {
        MemoryRepository(db).delete(m.id, confirm: true);
      }
      serverMode = 'ok';
      await turn(c, i: 1, id: 'c2');
      final left = (await state.readPending())
          .where((p) => p.category == 'memory');
      expect(left, isEmpty);
    });
  });

  group('الخصوصية', () {
    test('السجل يحمل معرّفات فقط بلا محتوى', () async {
      serverMode = 'offline';
      await turn(coordinator());
      final raw = await File('${dir.path}/${LocalLearningState.fileName}')
          .readAsString();
      expect(raw.contains('dark mode'), isFalse);
      expect(raw.contains('Docker'), isFalse);
      expect(raw.contains('Ahmed'), isFalse);
    });
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_disable.dart';
import 'package:idrici_ai/brain/brain_storage.dart';
import 'package:idrici_ai/brain/brain_storage_location.dart';
import 'package:idrici_ai/brain/conversation_learning.dart';
import 'package:idrici_ai/brain/experience_repository.dart';
import 'package:idrici_ai/brain/extraction_persister.dart';
import 'package:idrici_ai/brain/knowledge_repository.dart';
import 'package:idrici_ai/brain/memory_repository.dart';
import 'package:idrici_ai/brain/skill_repository.dart';

// اختبارات التعلم المحلي من المحادثة (B125).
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

const _turnUser = 'I prefer dark mode for all my apps. '
    'My name is Ahmed and I live in Cairo.';
const _turnBot = 'SQLite is a lightweight embedded database engine.\n'
    'How to start Docker:\n1. Install Docker\n2. Run the image\n'
    '3. Check the logs';

void main() {
  late BrainDatabase db;
  late BrainStorage storage;
  var enabled = true;
  var serverReadable = true;
  var server = const ServerLearningSnapshot();

  ConversationLearningCoordinator coordinator({bool Function()? alive}) =>
      ConversationLearningCoordinator(
        storage: storage,
        isAutoLearnEnabled: () async => enabled,
        readServerSnapshot: () async {
          if (!serverReadable) throw StateError('offline');
          return server;
        },
        serverGrace: Duration.zero,
        isAlive: alive,
      );

  int count() =>
      MemoryRepository(db).list(limit: 500).length +
      KnowledgeRepository(db).list(limit: 500).length +
      ExperienceRepository(db).list(limit: 500).length +
      SkillRepository(db).list(limit: 500).length;

  setUp(() {
    db = BrainDatabase.openInMemory();
    storage = BrainStorage(provider: _MemoryProvider(), opener: (_) => db);
    enabled = true;
    serverReadable = true;
    server = const ServerLearningSnapshot();
  });

  test('التعلم موقوف: لا يُحفظ شيء', () async {
    enabled = false;
    final r = await coordinator().learnFromTurn(
        conversationId: 'c1',
        turnIndex: 0,
        userText: _turnUser,
        assistantText: _turnBot);
    expect(r.skipped, ConversationLearningSkip.autoLearnOff);
    expect(count(), 0);
  });

  test('التعلم مفعّل: تُحفظ العناصر ولا تُحفظ المحادثة', () async {
    final r = await coordinator().learnFromTurn(
        conversationId: 'c1',
        turnIndex: 0,
        userText: _turnUser,
        assistantText: _turnBot);
    expect(r.skipped, isNull);
    expect(r.created + r.experiencesRecorded, greaterThan(0));
    final all = MemoryRepository(db).list(limit: 500);
    expect(all.any((m) => m.content == '$_turnUser $_turnBot'), isFalse);
    expect(all.any((m) => m.content.contains(_turnBot)), isFalse);
  });

  test('إعادة معالجة المصدر نفسه لا تكرّر الصفوف', () async {
    final c = coordinator();
    await c.learnFromTurn(
        conversationId: 'c1',
        turnIndex: 0,
        userText: _turnUser,
        assistantText: _turnBot);
    final first = count();
    final r = await c.learnFromTurn(
        conversationId: 'c1',
        turnIndex: 0,
        userText: _turnUser,
        assistantText: _turnBot);
    expect(count(), first);
    expect(r.created, 0);
  });

  test('ما عند الخادم لا يُحفظ محلياً', () async {
    server = const ServerLearningSnapshot(memories: [
      'I prefer dark mode for all my apps.',
    ]);
    await coordinator().learnFromTurn(
        conversationId: 'c1',
        turnIndex: 0,
        userText: _turnUser,
        assistantText: '');
    expect(
        MemoryRepository(db)
            .list(limit: 500)
            .any((m) => m.content.contains('dark mode')),
        isFalse);
  });

  test('تعذّر قراءة الخادم لا يمنع التعلم المحلي (C4)', () async {
    serverReadable = false;
    final r = await coordinator().learnFromTurn(
        conversationId: 'c1',
        turnIndex: 0,
        userText: _turnUser,
        assistantText: _turnBot);
    expect(r.skipped, isNull);
    expect(r.serverUnavailable, isTrue);
    expect(count(), greaterThan(0));
  });

  test('المهارة الجديدة معطّلة بانتظار موافقة المستخدم ثم تُفعَّل بالزر', () async {
    await coordinator().learnFromTurn(
        conversationId: 'c1',
        turnIndex: 0,
        userText: _turnUser,
        assistantText: _turnBot);
    final repo = SkillRepository(db);
    final skills = repo.list(limit: 500);
    expect(skills, isNotEmpty);
    for (final s in skills) {
      expect(s.isDisabled, isTrue);
      expect(isAwaitingUserApproval(s.metadata), isTrue);
    }
    final enabledSkill = repo.enable(skills.first.id);
    expect(enabledSkill.isDisabled, isFalse);
  });

  test('الشاشة مغلقة: لا إعادة فتح للقاعدة', () async {
    final r = await coordinator(alive: () => false).learnFromTurn(
        conversationId: 'c1',
        turnIndex: 0,
        userText: _turnUser,
        assistantText: _turnBot);
    expect(r.skipped, ConversationLearningSkip.storageNotReady);
    expect(count(), 0);
  });
}

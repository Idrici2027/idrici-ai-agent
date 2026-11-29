import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_search.dart';
import 'package:idrici_ai/brain/brain_storage.dart';
import 'package:idrici_ai/brain/brain_storage_location.dart';
import 'package:idrici_ai/brain/conversation_retrieval.dart';

// اختبارات استرجاع العقل المحلي في المحادثة (B126).
// الحالة: مكتوبة ولم تُشغَّل في بيئة الإعداد (لا Dart ولا Flutter SDK). منطقها
// نفسه أُعيد تمثيله على SQLite حقيقي في tools/check_conversation_retrieval.py.

class _MemoryProvider implements BrainLocationProvider {
  @override
  BrainStorageKind get kind => BrainStorageKind.internal;

  @override
  Future<BrainStorageLocation> resolve() async => BrainStorageLocation(
      kind: kind, directoryPath: '.', databasePath: ':memory:');

  @override
  Future<void> ensureAvailable(BrainStorageLocation location) async {}
}

class _Allow extends BrainContextSharingPolicy {
  const _Allow({this.kinds});
  final Set<BrainSearchKind>? kinds;
  @override
  Future<BrainContextSharingDecision> decide() async =>
      BrainContextSharingDecision(allowed: true, reason: 'test', kinds: kinds);
}

class _Throws extends BrainContextSharingPolicy {
  const _Throws();
  @override
  Future<BrainContextSharingDecision> decide() async =>
      throw StateError('boom');
}

const _disabledJson = '{"disabled":{"at":"2026-11-21T10:00:00Z"}}';

void main() {
  late BrainDatabase db;
  late BrainStorage storage;
  late ConversationBrainRetriever retriever;

  void sql(String s, [List<Object?> args = const []]) => db.raw.execute(s, args);

  setUp(() {
    db = BrainDatabase.openInMemory();
    storage = BrainStorage(provider: _MemoryProvider(), opener: (_) => db);
    retriever = ConversationBrainRetriever(storage: storage);
  });

  tearDown(() => db.close());

  Future<BrainContextPack> run(String message,
          {String conv = 'c1', List<String> recent = const []}) =>
      retriever.retrieve(
          conversationId: conv, message: message, recentTexts: recent);

  group('بناء الاستعلام', () {
    test('كلمات الوظيفة والقصير تُحذف و«ال» التعريف تُزال من الطويل', () {
      expect(ConversationBrainRetriever.queryTermsFor('ما هي الاعدادات؟'),
          ['اعدادات']);
      expect(ConversationBrainRetriever.queryTermsFor('What is the docker?'),
          ['docker']);
      expect(ConversationBrainRetriever.queryTermsFor('هل ما في'), isEmpty);
    });

    test('لا يتجاوز عدد الكلمات حدّ المحرك ويُبقي الأطول بترتيبها', () {
      final t = ConversationBrainRetriever.queryTermsFor(
          'alpha bravo charlie delta echo foxtrot golfing hotelier indigo juliet');
      expect(t.length, BrainSearchService.maxTerms);
      expect(t.contains('hotelier'), isTrue);
    });
  });

  group('الاسترجاع المحلي', () {
    test('رسالة فارغة أو بلا كلمات مفيدة: لا استرجاع ولا استثناء', () async {
      expect((await run('   ')).skip, BrainContextSkip.emptyMessage);
      expect((await run('هل ما في')).skip, BrainContextSkip.noSearchableTerms);
    });

    test('يسترجع ذا الصلة فقط ويحمل النوع والمصدر ومكان التخزين', () async {
      sql("INSERT INTO memories (content, source) VALUES "
          "('I use docker for deployment', 'user')");
      sql("INSERT INTO memories (content) VALUES ('unrelated gardening note')");
      final p = await run('how do I use docker');
      expect(p.items.length, 1);
      final i = p.items.single;
      expect(i.ref.kind, BrainSearchKind.memory);
      expect(i.source, 'user');
      expect(i.storage, 'phone');
      expect(i.toWire()['storage'], 'phone');
    });

    test('المعطّل والمؤرشف والمحذوف لا يدخلون', () async {
      sql("INSERT INTO memories (id, content) VALUES ('m1', 'docker disabled note')");
      sql("UPDATE memories SET metadata = ? WHERE id = 'm1'", [_disabledJson]);
      sql("INSERT INTO memories (content, status) VALUES ('docker archived note', 'archived')");
      sql("INSERT INTO memories (id, content) VALUES ('m3', 'docker deleted note')");
      sql("DELETE FROM memories WHERE id = 'm3'");
      sql("INSERT INTO memories (content) VALUES ('docker active note')");
      final p = await run('docker note');
      expect(p.items.map((e) => e.text), ['docker active note']);
    });

    test('المهارة المعطلة بانتظار الموافقة لا تدخل', () async {
      sql("INSERT INTO skills (id, name, description, content) VALUES "
          "('s1', 'Docker deploy', 'ship containers', 'steps')");
      sql("UPDATE skills SET metadata = ? WHERE id = 's1'", [_disabledJson]);
      expect((await run('docker deploy')).items, isEmpty);
    });

    test('أسرار: يُستبعد العنصر كله', () async {
      sql("INSERT INTO memories (content) VALUES ('docker password is hunter2')");
      final p = await run('docker password');
      expect(p.items, isEmpty);
      expect(p.omitted[BrainContextOmit.sensitive], 1);
    });

    test('تكرار داخل الحزمة يُسقط', () async {
      sql("INSERT INTO memories (content) VALUES ('the user deploys docker containers to production daily')");
      sql("INSERT INTO knowledge (title, content) VALUES ('Deploys', 'the user deploys docker containers to production daily')");
      final p = await run('docker containers production');
      expect(p.items.length, 1);
      expect(p.omitted[BrainContextOmit.duplicate], 1);
    });

    test('ما هو في المحادثة أصلاً يُسقط', () async {
      sql("INSERT INTO memories (content) VALUES ('the user deploys docker containers to production daily')");
      final p = await run('docker containers production', recent: [
        'the user deploys docker containers to production daily',
      ]);
      expect(p.items, isEmpty);
      expect(p.omitted[BrainContextOmit.alreadyInConversation], 1);
    });

    test('حدود العدد والنوع والمجموع', () async {
      final small = ConversationBrainRetriever(
        storage: storage,
        limits: const BrainContextLimits(
            maxItems: 2, maxPerKind: 1, maxItemChars: 40, maxTotalChars: 60),
      );
      const topics = [
        'alpine images', 'bridge networking', 'compose files',
        'volume mounts', 'registry mirrors',
      ];
      for (final t in topics) {
        sql("INSERT INTO memories (content) VALUES (?)",
            ['docker memory about $t']);
      }
      sql("INSERT INTO knowledge (title, content) VALUES ('docker', 'knowledge covering rootless mode')");
      final p = await small.retrieve(conversationId: 'c', message: 'docker');
      expect(p.items.length <= 2, isTrue);
      expect(p.totalChars <= 60, isTrue);
      for (final i in p.items) {
        expect(i.text.runes.length <= 40, isTrue);
      }
      final perKind = <BrainSearchKind, int>{};
      for (final i in p.items) {
        perKind[i.ref.kind] = (perKind[i.ref.kind] ?? 0) + 1;
      }
      expect(perKind.values.every((n) => n <= 1), isTrue);
    });

    test('قاعدة غير جاهزة: تخطٍّ آمن بلا استثناء', () async {
      final bad = BrainStorage(
          provider: _MemoryProvider(),
          opener: (_) => throw StateError('cannot open'));
      final p = await ConversationBrainRetriever(storage: bad)
          .retrieve(conversationId: 'c', message: 'docker');
      expect(p.skip, BrainContextSkip.storageUnavailable);
      expect(p.items, isEmpty);
    });
  });

  group('بوابة الخصوصية', () {
    setUp(() {
      sql("INSERT INTO memories (content) VALUES ('docker deploys run nightly')");
      sql("INSERT INTO knowledge (title, content) VALUES ('Docker', 'docker deploy notes')");
    });

    test('الافتراضي يمنع: يُسترجع محلياً ولا يخرج شيء', () async {
      final ctx = ConversationBrainContext(retriever: retriever);
      final t = await ctx.prepare(conversationId: 'c', message: 'docker deploys');
      expect(t.pack.items, isNotEmpty);
      expect(t.wire, isEmpty);
      expect(t.sharedWithProvider, isFalse);
      expect(t.decision!.allowed, isFalse);
    });

    test('عطل البوابة يُعامل منعاً', () async {
      final ctx = ConversationBrainContext(
          retriever: retriever, policy: const _Throws());
      final t = await ctx.prepare(conversationId: 'c', message: 'docker deploys');
      expect(t.wire, isEmpty);
    });

    test('السماح يُخرج العناصر، ويُحترم تقييد الأنواع', () async {
      final ctx = ConversationBrainContext(
          retriever: retriever,
          policy: const _Allow(kinds: {BrainSearchKind.knowledge}));
      final t = await ctx.prepare(conversationId: 'c', message: 'docker deploys');
      expect(t.wire.isNotEmpty, isTrue);
      expect(t.wire.every((w) => w['kind'] == 'knowledge'), isTrue);
    });

    test('ما أُرسل لا يُعاد في أدوار المحادثة الأخيرة، وغيرها لا تتأثر', () async {
      final ctx =
          ConversationBrainContext(retriever: retriever, policy: const _Allow());
      final first =
          await ctx.prepare(conversationId: 'c', message: 'docker deploys');
      expect(first.wire, isNotEmpty);
      final again =
          await ctx.prepare(conversationId: 'c', message: 'docker deploys');
      expect(again.wire, isEmpty);
      expect(again.pack.omitted[BrainContextOmit.recentlyShared], isNotNull);
      final other =
          await ctx.prepare(conversationId: 'other', message: 'docker deploys');
      expect(other.wire, isNotEmpty);
    });

    test('المنع لا يُحتسب إرسالاً', () async {
      final deny = ConversationBrainContext(retriever: retriever);
      await deny.prepare(conversationId: 'c', message: 'docker deploys');
      final allow =
          ConversationBrainContext(retriever: retriever, policy: const _Allow());
      final t = await allow.prepare(conversationId: 'c', message: 'docker deploys');
      expect(t.wire, isNotEmpty);
    });
  });
}

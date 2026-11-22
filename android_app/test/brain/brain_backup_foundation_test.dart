import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_backup_foundation.dart';
import 'package:idrici_ai/brain/brain_deletion_tombstones.dart';
import 'package:idrici_ai/brain/brain_item_disabler.dart';
import 'package:idrici_ai/brain/brain_item_identity.dart';
import 'package:idrici_ai/brain/brain_memory.dart';
import 'package:idrici_ai/brain/brain_storage.dart';
import 'package:idrici_ai/brain/brain_storage_location.dart';
import 'package:idrici_ai/brain/experience_repository.dart';
import 'package:idrici_ai/brain/knowledge_repository.dart';
import 'package:idrici_ai/brain/memory_repository.dart';
import 'package:idrici_ai/brain/skill_repository.dart';

// اختبارات B129A: أساس النسخ الاحتياطي الموحد للعقل (جمع فقط، بلا استعادة).
// الحالة: كُتبت ولم تُشغَّل (لا Dart ولا Flutter SDK في بيئة الإعداد).
// للتشغيل: cd android_app && flutter test test/brain/brain_backup_foundation_test.dart

const _mem = BrainDisableKind.memory;

/// فهرس خادم مصغّر بالشكل الذي يبنيه `brain_backup_index.py`.
Map<String, dynamic> _serverIndex({
  List<Map<String, dynamic>> items = const [],
  List<Map<String, dynamic>> tombstones = const [],
  List<Map<String, dynamic>> versions = const [],
  List<Map<String, dynamic>> relations = const [],
  Map<String, dynamic>? counts,
  bool available = true,
}) =>
    <String, dynamic>{
      'format': 'idrici-brain-index',
      'formatVersion': 1,
      'store': 'server',
      'available': available,
      'generatedAt': 1700000000.0,
      'items': items,
      'counts': counts ??
          {
            'memory': {'listed': 0, 'total': 0},
            'experience': {'listed': 0, 'total': 0},
            'skill': {'listed': 0, 'total': 0},
          },
      'versions': versions,
      'relations': relations,
      'tombstones': tombstones,
    };

Map<String, dynamic> _serverItem(String kind, int id,
        {int? version, String hash = 'a' * 64}) =>
    <String, dynamic>{
      'kind': kind,
      'store': 'server',
      'id': id,
      'key': 'server:$id',
      'category': 'note',
      'source': null,
      'origin': null,
      'status': 'active',
      'created': 1700000000.0,
      'updated': 1700000100.0,
      'contentSha256': hash,
      if (version != null) 'version': version,
    };

class _ThrowingStore implements BrainDeletionTombstoneStore {
  @override
  Future<List<BrainDeletionTombstone>> readAll() async =>
      throw BrainDeletionStoreException('corrupt');

  @override
  Future<void> writeAll(List<BrainDeletionTombstone> items) async {}
}

void main() {
  late Directory tmp;
  late BrainStorage storage;
  late MemoryRepository memories;
  late KnowledgeRepository knowledge;
  late ExperienceRepository experiences;
  late SkillRepository skills;
  late InMemoryBrainDeletionTombstoneStore tombstoneStore;
  late BrainBackupFoundation foundation;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('idrici_b129a_');
    storage = BrainStorage(
      provider: InternalBrainLocationProvider(baseDirectory: () async => tmp),
    );
    await storage.initialize();
    memories = MemoryRepository(storage.database);
    knowledge = KnowledgeRepository(storage.database);
    experiences = ExperienceRepository(storage.database);
    skills = SkillRepository(storage.database);
    tombstoneStore = InMemoryBrainDeletionTombstoneStore();
    foundation = BrainBackupFoundation(
      storage: storage,
      tombstoneStore: tombstoneStore,
      clock: () => DateTime.utc(2026, 11, 22),
    );
  });

  tearDown(() {
    storage.close();
    tmp.deleteSync(recursive: true);
  });

  test('يجمع الأنواع الأربعة بمعرّفاتها الأصلية ومصدرها وحالتها', () async {
    final m = memories.create(content: 'ذكرى', source: MemorySource.extracted);
    final k = knowledge.create(title: 'معرفة', content: 'نص', memoryIds: [m.id]);
    final e = experiences.create(title: 'تجربة', content: 'نص');
    final s = skills.create(name: 'مهارة', content: 'خطوات');

    final snap = await foundation.collect();
    expect(snap.countsByKind,
        {'memory': 1, 'knowledge': 1, 'experience': 1, 'skill': 1});
    final item = snap.itemByKey('phone:${m.id}')!;
    expect(item.location, BrainStoreLocation.phone);
    expect(item.originalId, m.id);
    expect(item.source, 'extracted');
    expect(item.lifecycle, 'active');
    expect(item.activity, 'active');
    expect(item.contentSha256.length, 64);
    expect(snap.itemByKey('phone:${k.id}')!.kind, BrainDisableKind.knowledge);
    expect(snap.itemByKey('phone:${e.id}')!.kind, BrainDisableKind.experience);
    expect(snap.itemByKey('phone:${s.id}')!.kind, BrainDisableKind.skill);
  });

  test('المعطّل والمؤرشف يبقيان في النسخة بحالتيهما', () async {
    final a = memories.create(content: 'أ');
    final b = memories.create(content: 'ب');
    memories.update(b.id, status: MemoryStatus.archived);
    final snap = await foundation.collect();
    expect(snap.itemByKey('phone:${a.id}'), isNotNull);
    expect(snap.itemByKey('phone:${b.id}')!.lifecycle, 'archived');
  });

  test('علاقات الهاتف تُحمل وتُحذف عند استبعاد طرفها', () async {
    final m = memories.create(content: 'ذكرى');
    final k = knowledge.create(title: 'معرفة', content: 'نص', memoryIds: [m.id]);
    var snap = await foundation.collect();
    expect(
        snap.relations
            .where((r) => r['type'] == 'knowledge_memory')
            .map((r) => '${r['from']['key']}>${r['to']['key']}'),
        ['phone:${k.id}>phone:${m.id}']);

    await BrainDeletionTombstoneLog(store: tombstoneStore).register(
      kind: _mem,
      refs: [BrainStoreRef.phone(_mem, m.id)],
    );
    snap = await foundation.collect();
    expect(snap.relations, isEmpty);
    expect(snap.itemByKey('phone:${m.id}'), isNull);
  });

  test('علامة الحذف تُستبعد بها العناصر وتُحمل كما هي بلا محتوى', () async {
    final m = memories.create(content: 'نص-سري-فريد-4471');
    await BrainDeletionTombstoneLog(store: tombstoneStore).register(
      kind: _mem,
      refs: [BrainStoreRef.phone(_mem, m.id)],
      requestId: 'req-1',
    );
    final snap = await foundation.collect();
    expect(snap.items, isEmpty);
    expect(snap.excluded.single['key'], 'phone:${m.id}');
    expect(snap.tombstones.single['origin'], 'phone');
    expect(snap.tombstones.single['requestId'], 'req-1');
    expect(utf8.decode(snap.encode()).contains('نص-سري-فريد-4471'), isFalse);
  });

  test('سجل علامات تالف: لا لقطة (فشل مغلق)', () async {
    memories.create(content: 'ذكرى');
    final broken = BrainBackupFoundation(
        storage: storage, tombstoneStore: _ThrowingStore());
    expect(broken.collect(), throwsA(isA<BrainDeletionStoreException>()));
  });

  test('فهرس الخادم: عناصر ومراجع إصدار وعلامات حذف تُحمل وتُستبعد', () async {
    final snap = await foundation.collect(
      serverIndex: _serverIndex(
        items: [
          _serverItem('memory', 1),
          _serverItem('memory', 2),
          _serverItem('skill', 5, version: 3),
        ],
        tombstones: [
          {
            'kind': 'memory',
            'store': 'server',
            'id': 2,
            'sharedId': 'sh-2',
            'requestId': 'rq',
            'deleted': 1700000200.0,
            'permanent': true,
          }
        ],
        versions: [
          {
            'skillId': 5,
            'version': 3,
            'created': 1700000050.0,
            'reason': 'Initial version',
            'contentSha256': 'b' * 64,
          }
        ],
        counts: {
          'memory': {'listed': 2, 'total': 2},
          'experience': {'listed': 0, 'total': 0},
          'skill': {'listed': 1, 'total': 1},
        },
      ),
    );
    expect(snap.itemByKey('server:1'), isNotNull);
    expect(snap.itemByKey('server:2'), isNull);
    expect(snap.excluded.map((x) => x['key']), ['server:2']);
    final skill = snap.itemByKey('server:5')!;
    expect(skill.version, 3);
    expect(skill.versionKind, 'history');
    expect(snap.versions.single['skillKey'], 'server:5');
    expect(snap.tombstones.single['origin'], 'server');
    expect(snap.sources['server']!['state'], 'included');
    expect(snap.isComplete, isTrue);
  });

  test('بلا فهرس خادم: الخادم غير مشمول ولا تُدّعى جاهزية كاملة', () async {
    memories.create(content: 'ذكرى');
    final snap = await foundation.collect();
    expect(snap.sources['server']!['state'], 'unavailable');
    expect(snap.isComplete, isFalse);
    expect(snap.notes, isNotEmpty);
  });

  test('تنسيق غير معروف أو قوائم مقصوصة: لا اكتمال', () async {
    var snap = await foundation.collect(serverIndex: {'format': 'x'});
    expect(snap.sources['server']!['state'], 'unavailable');

    snap = await foundation.collect(
      serverIndex: _serverIndex(counts: {
        'memory': {'listed': 1, 'total': 9},
      }),
    );
    expect(snap.sources['server']!['state'], 'partial');
    expect(snap.isComplete, isFalse);
  });

  test('الرابط الصريح يربط النسخة بنظيرتها، والحذف على أحدهما يستبعدهما', () async {
    final m = memories.create(content: 'ذكرى');
    final linker = BrainIdentityLinker(storage: storage);
    await linker.linkToServer(_mem, m.id, 7, sharedId: 'shared-7');

    var snap = await foundation.collect(
      serverIndex: _serverIndex(items: [_serverItem('memory', 7)]),
    );
    final phone = snap.itemByKey('phone:${m.id}')!;
    final server = snap.itemByKey('server:7')!;
    expect(phone.linkState, BrainIdentityLinkState.verified);
    expect(phone.pairedKey, 'server:7');
    expect(server.pairedKey, 'phone:${m.id}');
    expect(phone.identityId, 'shared-7');

    // حذف نهائي مسجَّل لنسخة الخادم فقط: نسخة الهاتف المرتبطة تُستبعد أيضاً.
    await BrainDeletionTombstoneLog(store: tombstoneStore).register(
      kind: _mem,
      refs: [BrainStoreRef.server(_mem, 7)],
    );
    snap = await foundation.collect(
      serverIndex: _serverIndex(items: [_serverItem('memory', 7)]),
    );
    expect(snap.items, isEmpty);
    expect(snap.excluded.map((x) => x['key']).toSet(),
        {'phone:${m.id}', 'server:7'});
  });

  test('التشابه النصي ليس هوية: نسختان بالنص نفسه تبقيان مستقلتين', () async {
    final m = memories.create(content: 'نص واحد');
    final snap = await foundation.collect(
      serverIndex: _serverIndex(items: [
        _serverItem('memory', 9,
            hash: BrainBackupFoundation.contentSha256(['نص واحد']))
      ]),
    );
    expect(snap.itemByKey('phone:${m.id}')!.pairedKey, isNull);
    expect(snap.itemByKey('server:9')!.pairedKey, isNull);
  });

  test('الجمع لا يكتب شيئاً في قاعدة العقل ولا في سجل الحذف', () async {
    final m = memories.create(content: 'ذكرى');
    final before = memories.getById(m.id)!.updatedAt;
    await foundation.collect();
    expect(memories.getById(m.id)!.updatedAt, before);
    expect(await tombstoneStore.readAll(), isEmpty);
  });

  test('اللقطة JSON حتمي وتحمل الصيغة والاكتمال', () async {
    memories.create(content: 'ذكرى');
    final a = await foundation.collect();
    final b = await foundation.collect();
    expect(a.encode(), b.encode());
    final json = jsonDecode(utf8.decode(a.encode())) as Map<String, dynamic>;
    expect(json['format'], 'idrici-brain-foundation');
    expect(json['formatVersion'], 1);
    expect(json['complete'], false);
  });
}

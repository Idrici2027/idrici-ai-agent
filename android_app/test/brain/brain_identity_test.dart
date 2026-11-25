import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_item_disabler.dart';
import 'package:idrici_ai/brain/brain_item_identity.dart';
import 'package:idrici_ai/brain/brain_pending_state.dart';
import 'package:idrici_ai/brain/brain_storage.dart';
import 'package:idrici_ai/brain/brain_storage_location.dart';
import 'package:idrici_ai/brain/memory_repository.dart';

// اختبارات B127A: هوية العنصر وربط النسخ وسجل التغييرات المعلقة.
// الحالة: كُتبت ولم تُشغَّل (لا Dart ولا Flutter SDK في بيئة الإعداد). الفحوص
// نفسها على مستوى SQL والمنطق شُغّلت بنسخة بايثون في tools/check_brain_identity.py.
// للتشغيل: cd android_app && flutter test test/brain/brain_identity_test.dart

const _mem = BrainDisableKind.memory;

BrainIdentityCandidate _phone(String id, {BrainIdentityLink? link}) =>
    BrainIdentityCandidate(ref: BrainStoreRef.phone(_mem, id), link: link);
BrainIdentityCandidate _server(int id) =>
    BrainIdentityCandidate(ref: BrainStoreRef.server(_mem, id));
BrainIdentityLink _link(String sid, List<int> ids) =>
    BrainIdentityLink(sharedId: sid, serverIds: ids);

List<BrainItemIdentity> _resolve(List<BrainIdentityCandidate> c,
        {bool serverAvailable = true}) =>
    BrainIdentityResolver.resolve(
        kind: _mem, candidates: c, serverAvailable: serverAvailable);

void main() {
  group('BrainStoreRef', () {
    test('يحتفظ بالمعرّف الأصلي ولا يتصادم الخادم مع الهاتف', () {
      final s = BrainStoreRef.server(_mem, 7);
      final p = BrainStoreRef.phone(_mem, '7');
      expect(s.serverId, 7);
      expect(p.serverId, isNull);
      expect(s.key, 'server:7');
      expect(p.key, 'phone:7');
      expect(s == p, isFalse);
    });
    test('يرفض معرّفاً غير صالح', () {
      expect(() => BrainStoreRef.server(_mem, 0), throwsArgumentError);
      expect(() => BrainStoreRef.phone(_mem, '  '), throwsArgumentError);
    });
  });

  group('BrainIdentityLink.fromMetadata', () {
    test('يقرأ الشكل السليم ويُسقط تكرار المعرّف', () {
      final l = BrainIdentityLink.fromMetadata({
        'identity': {
          'sharedId': 'ok',
          'links': [
            {'store': 'server', 'id': '7'},
            {'store': 'server', 'id': '7'},
          ],
        },
      });
      expect(l!.sharedId, 'ok');
      expect(l.serverIds, [7]);
    });
    test('الأشكال الشاذة = لا رابط', () {
      final bad = <Map<String, dynamic>>[
        {'identity': 'x'},
        {'identity': {'sharedId': '', 'links': []}},
        {'identity': {'sharedId': 'a' * 129, 'links': []}},
        {'identity': {'sharedId': 'a', 'links': 'x'}},
        {'identity': {'sharedId': 'a', 'links': [{'store': 'phone', 'id': '1'}]}},
        {'identity': {'sharedId': 'a', 'links': [{'store': 'server', 'id': 5}]}},
        {'identity': {'sharedId': 'a', 'links': [{'store': 'server', 'id': '05'}]}},
        {'identity': {'sharedId': 'a', 'links': [{'store': 'server', 'id': '-1'}]}},
      ];
      for (final m in bad) {
        expect(BrainIdentityLink.fromMetadata(m), isNull, reason: '$m');
      }
    });
    test('الكتابة تحفظ بقية المفاتيح والإزالة لا تمس غير العلامة', () {
      final meta = metadataWithIdentityLink(
          {'keep': 1}, _link('s', [3]));
      expect(meta['keep'], 1);
      expect(BrainIdentityLink.fromMetadata(meta)!.serverIds, [3]);
      expect(metadataWithoutIdentityLink(meta), {'keep': 1});
    });
  });

  group('BrainIdentityResolver', () {
    test('بلا رابط لا دمج: نسختان متطابقتا النص تبقيان عنصرين', () {
      final r = _resolve([_phone('p1'), _server(7)]);
      expect(r.length, 2);
      expect(r.every((i) => i.linkState == BrainIdentityLinkState.unlinked), isTrue);
      expect(r.every((i) => !i.isMerged), isTrue);
    });
    test('رابط صريح ونسخة موجودة: هوية واحدة بمعرّفين أصليين', () {
      final r = _resolve([_phone('p1', link: _link('s1', [7])), _server(7)]);
      expect(r.length, 1);
      expect(r.single.linkState, BrainIdentityLinkState.verified);
      expect(r.single.id, 's1');
      expect(r.single.copyAt(BrainStoreLocation.phone)!.ref.originalId, 'p1');
      expect(r.single.copyAt(BrainStoreLocation.server)!.ref.serverId, 7);
    });
    test('نسخة خادم يدّعيها عنصران: تعارض ولا دمج', () {
      final r = _resolve([
        _phone('p1', link: _link('s1', [7])),
        _phone('p2', link: _link('s2', [7])),
        _server(7),
      ]);
      expect(r.length, 3);
      expect(r.every((i) => i.linkState == BrainIdentityLinkState.conflict), isTrue);
    });
    test('عنصر يدّعي نسختين: تعارض', () {
      final r = _resolve([
        _phone('p1', link: _link('s1', [7, 8])),
        _server(7),
        _server(8),
      ]);
      expect(r.where((i) => i.linkState == BrainIdentityLinkState.conflict).length, 1);
      expect(r.any((i) => i.isMerged), isFalse);
    });
    test('معرّف مشترك مكرر لنسختي هاتف: تعارض', () {
      final r = _resolve([
        _phone('p1', link: _link('dup', [7])),
        _phone('p2', link: _link('dup', [8])),
        _server(7),
        _server(8),
      ]);
      expect(r.any((i) => i.linkState == BrainIdentityLinkState.verified), isFalse);
    });
    test('انقطاع الخادم unverified وغياب النسخة مع خادم متاح broken', () {
      final off = _resolve([_phone('p1', link: _link('s1', [7]))], serverAvailable: false);
      final on = _resolve([_phone('p1', link: _link('s1', [7]))]);
      expect(off.single.linkState, BrainIdentityLinkState.unverified);
      expect(on.single.linkState, BrainIdentityLinkState.broken);
    });
    test('معرّف هاتف نصه «7» لا يتصادم مع معرّف خادم 7', () {
      expect(_resolve([_phone('7'), _server(7)]).length, 2);
    });
  });

  group('BrainIdentityLinker على قاعدة حقيقية', () {
    late Directory tmp;
    late BrainStorage storage;
    late MemoryRepository memories;
    late BrainIdentityLinker linker;

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('idrici_identity_');
      storage = BrainStorage(
        provider: InternalBrainLocationProvider(baseDirectory: () async => tmp),
      );
      await storage.initialize();
      memories = MemoryRepository(storage.database);
      linker = BrainIdentityLinker(storage: storage);
    });
    tearDown(() {
      storage.close();
      tmp.deleteSync(recursive: true);
    });

    test('يربط ويقرأ الرابط ويحفظ بقية metadata والمحتوى كما هو', () async {
      final m = memories.create(content: 'ذكرى', metadata: {'k': 1});
      final link = await linker.linkToServer(_mem, m.id, 7, sharedId: 'shared-1');
      final back = memories.getRequired(m.id);
      expect(back.content, 'ذكرى');
      expect(back.metadata['k'], 1);
      expect(BrainIdentityLink.fromMetadata(back.metadata)!.sharedId, link.sharedId);
      expect(back.status, m.status);
    });
    test('إعادة الربط بالنسخة نفسها لا تكتب، وبنسخة أخرى تُرفض', () async {
      final m = memories.create(content: 'ذكرى');
      await linker.linkToServer(_mem, m.id, 7, sharedId: 's');
      final before = memories.getRequired(m.id).updatedAt;
      await linker.linkToServer(_mem, m.id, 7, sharedId: 's');
      expect(memories.getRequired(m.id).updatedAt, before);
      expect(() => linker.linkToServer(_mem, m.id, 8),
          throwsA(isA<BrainIdentityLinkException>()));
    });
    test('نسخة الخادم المدَّعاة من عنصر آخر تُرفض', () async {
      final a = memories.create(content: 'أ');
      final b = memories.create(content: 'ب');
      await linker.linkToServer(_mem, a.id, 7);
      expect(
          () => linker.linkToServer(_mem, b.id, 7),
          throwsA(isA<BrainIdentityLinkException>().having(
              (e) => e.refusal, 'refusal', BrainIdentityLinkRefusal.serverCopyClaimed)));
    });
    test('عنصر غير موجود يُرفض، وفك الربط يزيل العلامة فقط', () async {
      expect(() => linker.linkToServer(_mem, 'nope', 7),
          throwsA(isA<BrainIdentityLinkException>()));
      final m = memories.create(content: 'ذكرى', metadata: {'k': 1});
      await linker.linkToServer(_mem, m.id, 7);
      await linker.unlink(_mem, m.id);
      final back = memories.getRequired(m.id);
      expect(back.metadata, {'k': 1});
      expect(back.content, 'ذكرى');
    });
  });

  group('BrainPendingStateLog', () {
    final phoneRef = BrainStoreRef.phone(_mem, 'p1');

    test('يرفض تغيير حالة نسخة خادم افتراضياً', () async {
      final log = BrainPendingStateLog(store: InMemoryBrainPendingStore());
      expect(
          () => log.record(BrainStoreRef.server(_mem, 7), BrainPendingTarget.disabled),
          throwsA(isA<BrainPendingRefusedException>()));
    });
    test('يسجّل ويستبدل المعلّق للنسخة نفسها دون حذف القديم', () async {
      final store = InMemoryBrainPendingStore();
      final log = BrainPendingStateLog(store: store);
      await log.record(phoneRef, BrainPendingTarget.disabled);
      final second = await log.record(phoneRef, BrainPendingTarget.active);
      final pending = await log.pending();
      expect(pending.length, 1);
      expect(pending.single.changeId, second.changeId);
      final all = await store.readAll();
      expect(all.where((c) => c.status == BrainPendingStatus.superseded).length, 1);
    });
    test('الطلب بالمعرّف نفسه لا ينتج سجلاً ثانياً', () async {
      final log = BrainPendingStateLog(store: InMemoryBrainPendingStore());
      await log.record(phoneRef, BrainPendingTarget.disabled, changeId: 'x');
      await log.record(phoneRef, BrainPendingTarget.disabled, changeId: 'x');
      expect((await log.pending()).length, 1);
    });
    test('markApplied/markFailed تغيّر حالة السجل فقط', () async {
      final log = BrainPendingStateLog(store: InMemoryBrainPendingStore());
      final c = await log.record(phoneRef, BrainPendingTarget.disabled);
      await log.markFailed(c.changeId, 'x' * 500);
      expect(await log.pending(), isEmpty);
    });
    test('ملف JSON يدوم بعد «إعادة التشغيل» ويرفض التالف دون استبداله', () async {
      final dir = Directory.systemTemp.createTempSync('idrici_pending_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final log1 = BrainPendingStateLog(
          store: FileBrainPendingStore(baseDirectory: () async => dir));
      await log1.record(phoneRef, BrainPendingTarget.disabled);
      final log2 = BrainPendingStateLog(
          store: FileBrainPendingStore(baseDirectory: () async => dir));
      final p = await log2.pending();
      expect(p.single.ref, phoneRef);
      expect(p.single.target, BrainPendingTarget.disabled);

      File('${dir.path}/${FileBrainPendingStore.fileName}').writeAsStringSync('{ليس json');
      expect(() => log2.pending(), throwsA(isA<BrainPendingStoreException>()));
    });
  });
}

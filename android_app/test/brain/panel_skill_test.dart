import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_disable.dart';
import 'package:idrici_ai/brain/brain_skill.dart';
import 'package:idrici_ai/brain/brain_storage.dart';
import 'package:idrici_ai/brain/brain_storage_location.dart';
import 'package:idrici_ai/brain/panel_skill.dart';
import 'package:idrici_ai/brain/server_skill_detail.dart';
import 'package:idrici_ai/brain/skill_reader.dart';
import 'package:idrici_ai/brain/skill_repository.dart';
import 'package:idrici_ai/chat_api.dart';

// اختبارات B124: توحيد عرض مهارات الخادم والهاتف في قسم «المهارات».
// الحالة: كُتبت ولم تُشغَّل في بيئة الإعداد (لا Dart ولا Flutter SDK). الفحوص
// نفسها على مستوى الاستجابات الحقيقية وSQL شُغّلت فعلياً بـ
// tools/check_panel_skills.py.
// للتشغيل: cd android_app && flutter test test/brain/panel_skill_test.dart

SavedSkill server(int id, {double updated = 1790000000}) =>
    SavedSkill.fromJson({
      'id': id,
      'name': 'خادم $id',
      'description': 'وصف',
      'content': 'نص',
      'created': updated,
      'updated': updated,
    });

void main() {
  late Directory tmp;
  late BrainStorage storage;
  late SkillRepository skills;
  late SkillReader reader;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('idrici_panel_skill_');
    storage = BrainStorage(
      provider: InternalBrainLocationProvider(baseDirectory: () async => tmp),
    );
    await storage.initialize();
    skills = SkillRepository(storage.database);
    reader = SkillReader(storage: storage);
  });

  tearDown(() {
    storage.close();
    tmp.deleteSync(recursive: true);
  });

  group('SavedSkill.fromJson', () {
    test('يقرأ حقول الخادم كما هي ولا يخترع مصدراً', () {
      final s = SavedSkill.fromJson({
        'id': 4,
        'name': 'م',
        'description': 'و',
        'content': 'ن',
        'created': 1790000000.5,
        'updated': 1790000100.0,
      });
      expect(s.id, 4);
      expect(s.createdAt!.isUtc, isTrue);
      expect(s.updatedAt!.isAfter(s.createdAt!), isTrue);
    });
  });

  group('ServerSkillDetail.fromResponses', () {
    final history = {
      'current_version': 2,
      'versions': [
        {
          'version': 1,
          'current': false,
          'created': 1790000000.0,
          'reason': 'Initial version',
          'summary': '',
          'origin': 'initial',
          'same_text_as': null,
          'activation': null,
          'results': {
            'runs': 3,
            'done': 1,
            'failed': 2,
            'stopped_by_user': 0,
            'success_rate': 0.333,
            'reliability': 'unreliable',
            'hotspots': [
              {'step': 2, 'tool': 'fetch', 'kind': 'error', 'count': 2}
            ],
          },
        },
        {
          'version': 2,
          'current': true,
          'created': 1790001000.0,
          'reason': 'تحسين',
          'summary': 'ملخص',
          'origin': 'proposal',
          'proposal_id': 9,
          'activation': {
            'id': 1,
            'kind': 'accept',
            'from_version': 1,
            'approval_note': 'موافق',
            'status': 'active',
          },
          'results': {'runs': 2, 'done': 2, 'failed': 0, 'hotspots': []},
        },
      ],
      'proposals': [
        {
          'id': 9,
          'status': 'accepted',
          'base_version': 1,
          'resulting_version': 2,
          'summary': 'ملخص',
          'reason': 'سبب',
          'decision_note': 'موافق',
        }
      ],
    };

    test('إصدارات المهارة لا تختلط: لكل إصدار نتائجه وتفعيله', () {
      final d = ServerSkillDetail.fromResponses(history: history);
      expect(d.currentVersion, 2);
      final v1 = d.versions!.firstWhere((v) => v.version == 1);
      final v2 = d.versions!.firstWhere((v) => v.version == 2);
      expect(v1.results!.failed, 2);
      expect(v2.results!.failed, 0);
      expect(v1.activation, isNull);
      expect(v2.activation!.approvalNote, 'موافق');
      expect(v2.proposalId, 9);
      expect(v1.hotspots.single.count, 2);
      expect(d.proposals!.single.resultingVersion, 2);
    });

    test('فشل قسم لا يخفي الأقسام الأخرى ولا يُعدّ «لا بيانات»', () {
      final d = ServerSkillDetail.fromResponses(
        history: history,
        errors: {'runs': 'تعذّر الاتصال'},
      );
      expect(d.hasError, isTrue);
      expect(d.runs, isNull);
      expect(d.runsError, 'تعذّر الاتصال');
      expect(d.versions, isNotEmpty);
    });

    test('تشغيلات وإخفاقاتها وتفعيلات', () {
      final d = ServerSkillDetail.fromResponses(
        runs: {
          'runs': [
            {
              'run_id': 'r1',
              'skill_version': 1,
              'status': 'failed',
              'ok_steps': 1,
              'total_steps': 2,
              'first_failed_step': 2,
              'failures': [
                {'step': 2, 'tool': 'fetch', 'kind': 'error', 'reason': 'boom'}
              ],
              'created': 1790000000.0,
            }
          ]
        },
        activations: {
          'activations': [
            {
              'id': 1,
              'kind': 'rollback',
              'from_version': 2,
              'to_version': 3,
              'restored_version': 1,
              'status': 'active',
            }
          ]
        },
      );
      expect(d.runs!.single.version, 1);
      expect(d.runs!.single.failures.single.reason, 'boom');
      expect(d.activations!.single.restoredVersion, 1);
      expect(d.hasError, isFalse);
    });

    test('بيانات ناقصة أو تالفة لا تنهار', () {
      final d = ServerSkillDetail.fromResponses(
        history: {'versions': 'ليست قائمة', 'proposals': [1, 'x']},
      );
      expect(d.versions, isEmpty);
      expect(d.proposals, isEmpty);
      expect(d.currentVersion, isNull);
    });
  });

  group('PanelSkill.merge', () {
    test('مهارة الخادم والهاتف عنصران مستقلان بمعرّفين منفصلين', () async {
      skills.create(name: 'هاتف', content: 'محتوى');
      final item = (await reader.loadAll()).items.single;
      final merged = PanelSkill.merge(server: [server(1)], phone: [item]);
      expect(merged.length, 2);
      final s = merged.firstWhere((x) => x.isServer);
      final p = merged.firstWhere((x) => x.isPhone);
      expect(s.serverId, 1);
      expect(s.localId, isNull);
      expect(p.localId, item.view.skill.id);
      expect(p.serverId, isNull);
      expect(s.key, 'server:1');
      expect(p.key, 'phone:${item.view.skill.id}');
    });

    test('معرّف هاتف نصّه «1» لا يتصادم مع معرّف خادم 1', () async {
      skills.create(id: '1', name: 'هاتف', content: 'محتوى');
      final item = (await reader.loadAll()).items.single;
      final merged = PanelSkill.merge(server: [server(1)], phone: [item]);
      expect(merged.map((x) => x.key).toSet(), {'server:1', 'phone:1'});
    });

    test('تكرار القراءة نفسها لا يكرر العرض', () async {
      skills.create(name: 'هاتف', content: 'محتوى');
      final item = (await reader.loadAll()).items.single;
      final merged = PanelSkill.merge(
        server: [server(1), server(1)],
        phone: [item, item],
      );
      expect(merged.length, 2);
    });

    test('مهارتان بالاسم نفسه في مصدرين تبقيان عنصرين', () async {
      skills.create(name: 'خادم 1', content: 'محتوى');
      final item = (await reader.loadAll()).items.single;
      final merged = PanelSkill.merge(server: [server(1)], phone: [item]);
      expect(merged.length, 2);
    });

    test('يحتفظ بمصدر التعلم الأصلي للهاتف دون تخمين للخادم', () async {
      skills.create(
          name: 'مستخلصة', content: 'محتوى', source: SkillSource.extracted);
      final item = (await reader.loadAll()).items.single;
      final merged = PanelSkill.merge(server: [server(1)], phone: [item]);
      expect(merged.firstWhere((x) => x.isPhone).learningSource,
          SkillSource.extracted);
      expect(merged.firstWhere((x) => x.isServer).learningSource, isNull);
    });

    test('النشطة والمعطلة: الهاتف يحمل الحالة والخادم بلا تعطيل', () async {
      final a = skills.create(name: 'نشطة', content: 'محتوى أ');
      final b = skills.create(name: 'معطلة', content: 'محتوى ب');
      skills.disable(b.id);
      final snap = await reader.loadAll();
      final merged = PanelSkill.merge(server: [server(1)], phone: snap.items);
      expect(merged.firstWhere((x) => x.localId == a.id).activity,
          BrainItemActivity.active);
      expect(merged.firstWhere((x) => x.localId == b.id).activity,
          BrainItemActivity.disabled);
      expect(merged.firstWhere((x) => x.isServer).activity, isNull);
    });

    test('انقطاع أحد المصدرين يُبقي الآخر كاملاً', () async {
      skills.create(name: 'هاتف', content: 'محتوى');
      final item = (await reader.loadAll()).items.single;
      expect(PanelSkill.merge(server: const [], phone: [item]).length, 1);
      expect(PanelSkill.merge(server: [server(1)], phone: const []).length, 1);
    });

    test('الدمج لا يكتب في مستودع الهاتف', () async {
      skills.create(name: 'هاتف', content: 'محتوى');
      final item = (await reader.loadAll()).items.single;
      PanelSkill.merge(server: [server(1)], phone: [item]);
      expect(skills.count(), 1);
    });
  });
}

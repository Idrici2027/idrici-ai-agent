import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;

import 'brain_deletion_tombstones.dart';
import 'brain_disable.dart';
import 'brain_experience.dart';
import 'brain_item_disabler.dart' show BrainDisableKind;
import 'brain_item_identity.dart';
import 'brain_knowledge.dart';
import 'brain_memory.dart';
import 'brain_pending_state.dart' show BrainPendingTarget;
import 'brain_skill.dart';
import 'brain_state_coordinator.dart' show BrainServerItemState;
import 'brain_storage.dart';
import 'experience_repository.dart';
import 'knowledge_repository.dart';
import 'memory_repository.dart';
import 'skill_repository.dart';

/// أساس النسخ الاحتياطي الموحد للعقل (B129A).
///
/// **الغرض:** تجميع بيانات العقل الأربعة (الذكريات، المعرفة، التجارب،
/// المهارات) من أماكن تخزينها الحالية في **لقطة فهرس واحدة** تحفظ لكل عنصر:
/// هويته، ومصدر تعلّمه، ومكان تخزينه، وحالته، ومرجع إصداره، وعلاقاته، وعلامات
/// الحذف النهائي التي تمنع عودته. هذه اللقطة هي ما سيقرؤه B129 لاستعادة
/// العناصر استعادة صحيحة؛ وهي لا تستعيد شيئاً بنفسها.
///
/// **قرارات التصميم (بلا قاعدة ولا محرك نسخ جديد):**
///  * لا جدول ولا ترحيلة ولا ملف تخزين جديد. المصادر هي الأنظمة الموجودة
///    فقط: مستودعات قاعدة العقل ([BrainStorage])، وفهرس الخادم الذي يحمله ردّ
///    `/backup` الموجود (`brain_index`)، وسجل آثار الحذف الدائم
///    ([BrainDeletionTombstoneStore]). حزمة `.idrici` ونسخة `LocalBackup`
///    تبقيان المخزنين الفعليين للمحتوى؛ اللقطة **فهرس** لهما.
///  * **لا نسخ للمحتوى:** يُربط كل عنصر بمحتواه ببصمة `contentSha256`.
///  * **الهوية والمصدر والمكان والحالة حقول منفصلة** كما في B127A:
///    مفتاح العنصر `<المكان>:<المعرّف الأصلي>` بلا إعادة ترقيم، والهوية
///    المشتركة تأتي من [BrainIdentityResolver] وحده (رابط صريح، لا تشابه نصي).
///  * **الحذف النهائي يربح دائماً:** كل علامة حذف (هاتف + خادم) تُحمل كما هي
///    ولا تُقصّ، وكل عنصر تغطيه علامة (بمرجعه أو هويته المشتركة أو بنسخته
///    المرتبطة) **يُستبعد من العناصر** ويُسجَّل مفتاحه في `excluded`؛ فلا
///    يمكن لاستعادة لاحقة أن تعيده من هذه اللقطة.
///  * **الفشل مغلق:** سجل آثار تالف أو قاعدة عقل غير جاهزة ← يُرمى الخطأ ولا
///    تُبنى لقطة (لقطة بلا علامات حذف قد تعيد محذوفاً).
///  * **لا ادّعاء اكتمال:** إن غاب فهرس الخادم أو قُصّت قوائمه أو وُجد فيه ما
///    لا يُقرأ، تُعلن اللقطة ذلك في `completeness` ولا تُظهر الخادم فارغاً.
///
/// **ما لا يفعله:** لا يكتب في أي مخزن، ولا يستعيد، ولا يعدّل محركات التعلم
/// أو سلوك المحادثة، ولا يرسل شيئاً إلى أي مزوّد خارجي.

const String kBrainBackupFoundationFormat = 'idrici-brain-foundation';
const int kBrainBackupFoundationVersion = 1;

/// تنسيق فهرس الخادم المقبول (يطابق `brain_backup_index.py`).
const String kServerBrainIndexFormat = 'idrici-brain-index';
const int kServerBrainIndexVersion = 1;

/// حالة كل مصدر داخل اللقطة.
enum BrainBackupSourceState {
  /// قُرئ المصدر كاملاً.
  included('included'),

  /// لم يتوفر المصدر (لا فهرس خادم، انقطاع، تنسيق غير معروف).
  unavailable('unavailable'),

  /// قُرئ لكن بنقص معلن (قائمة مقصوصة بالحدّ أو عناصر غير مقروءة).
  partial('partial');

  const BrainBackupSourceState(this.value);
  final String value;
}

/// عنصر عقل واحد في اللقطة: نسخة واحدة في مكان واحد.
class BrainBackupItem {
  const BrainBackupItem({
    required this.kind,
    required this.location,
    required this.originalId,
    required this.identityId,
    required this.linkState,
    required this.contentSha256,
    required this.lifecycle,
    this.sharedId,
    this.pairedKey,
    this.source,
    this.origin,
    this.activity,
    this.type,
    this.createdAt,
    this.updatedAt,
    this.version,
    this.versionKind,
  });

  final BrainItemKind kind;
  final BrainStoreLocation location;

  /// المعرّف الأصلي كما هو (نص للهاتف، وعدد مكتوب نصاً للخادم).
  final String originalId;

  /// معرّف الهوية المحلولة (المشترك إن تحقق الرابط وإلا مفتاح النسخة).
  final String identityId;
  final BrainIdentityLinkState linkState;
  final String? sharedId;

  /// مفتاح النسخة المناظرة في المكان الآخر إن تحقق الرابط.
  final String? pairedKey;

  /// مصدر التعلم كما سُجّل (`user`/`extracted`/`import`/`system`) أو null إن
  /// لم يُسجَّل (الخادم لا يسجّله ولا يُخمَّن).
  final String? source;

  /// مراجع الأصل المعروفة (مشروع/مهمة/محادثة) بلا نصوص.
  final Map<String, dynamic>? origin;

  /// دورة حياة النسخة كما في مكانها (`active`/`archived`/حالة التجربة).
  final String lifecycle;

  /// `active`/`disabled`؛ null إن لم يُعرف (الخادم لا يملك حالة تعطيل).
  final String? activity;
  final String? type;
  final String? createdAt;
  final String? updatedAt;

  /// بصمة المحتوى (JSON حتمي لحقول العنصر ثم sha256) داخل المخزن نفسه.
  final String contentSha256;

  /// مرجع الإصدار: للخادم رقم من `skill_versions` (`history`)، وللهاتف رقم
  /// قالب المهارة (`template`) كما كتبه `SkillsEngine`. null لغير المهارات.
  final int? version;
  final String? versionKind;

  BrainStoreRef get ref => location == BrainStoreLocation.server
      ? BrainStoreRef.server(kind, int.parse(originalId))
      : BrainStoreRef.phone(kind, originalId);

  String get key => '${location.name}:$originalId';

  Map<String, dynamic> toJson() => <String, dynamic>{
        'kind': kind.name,
        'store': location.name,
        'id': originalId,
        'key': key,
        'identityId': identityId,
        'linkState': linkState.name,
        'sharedId': sharedId,
        'pairedKey': pairedKey,
        'source': source,
        'origin': origin,
        'lifecycle': lifecycle,
        'activity': activity,
        'type': type,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
        'contentSha256': contentSha256,
        'version': version,
        'versionKind': versionKind,
      };
}

/// لقطة فهرس العقل الموحدة (ما سيقرؤه B129).
class BrainBackupSnapshot {
  const BrainBackupSnapshot({
    required this.createdAt,
    required this.items,
    required this.relations,
    required this.versions,
    required this.tombstones,
    required this.excluded,
    required this.sources,
    required this.notes,
  });

  final DateTime createdAt;
  final List<BrainBackupItem> items;

  /// علاقات بين عناصر محتفَظ بها: `{type, from, to, ...}`؛ مفاتيح الأطراف
  /// مفاتيح العناصر نفسها.
  final List<Map<String, dynamic>> relations;

  /// مراجع إصدارات المهارات (بلا نص): `{skillKey, version, contentSha256, ...}`.
  final List<Map<String, dynamic>> versions;

  /// علامات الحذف النهائي كلها (هاتف وخادم)، بلا محتوى، غير مقصوصة.
  final List<Map<String, dynamic>> tombstones;

  /// عناصر وُجدت في مصدر لكن غطّتها علامة حذف فاستُبعدت: `{key, kind, reason}`.
  final List<Map<String, dynamic>> excluded;

  /// حالة كل مصدر: `phone` و`server` (`state` و`counts` و`reason`).
  final Map<String, Map<String, dynamic>> sources;

  /// ملاحظات الاكتمال بنصوص عربية قصيرة (فارغة عند الاكتمال).
  final List<String> notes;

  /// مكتملة فقط إن كان كل مصدر `included` بلا نقص.
  bool get isComplete => sources.values
      .every((s) => s['state'] == BrainBackupSourceState.included.value);

  /// عدد العناصر المحتفَظ بها لكل نوع.
  Map<String, int> get countsByKind {
    final out = <String, int>{for (final k in BrainDisableKind.values) k.name: 0};
    for (final i in items) {
      out[i.kind.name] = (out[i.kind.name] ?? 0) + 1;
    }
    return out;
  }

  BrainBackupItem? itemByKey(String key) {
    for (final i in items) {
      if (i.key == key) return i;
    }
    return null;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'format': kBrainBackupFoundationFormat,
        'formatVersion': kBrainBackupFoundationVersion,
        'createdAt': formatBrainTimestamp(createdAt),
        'complete': isComplete,
        'sources': sources,
        'counts': countsByKind,
        'items': [for (final i in items) i.toJson()],
        'relations': relations,
        'versions': versions,
        'tombstones': tombstones,
        'excluded': excluded,
        'notes': notes,
      };

  /// JSON حتمي مقروء (UTF-8).
  List<int> encode() =>
      utf8.encode('${const JsonEncoder.withIndent('  ').convert(toJson())}\n');
}

/// يجمع اللقطة من الأنظمة الموجودة. قراءة فقط.
class BrainBackupFoundation {
  BrainBackupFoundation({
    required BrainStorage storage,
    required BrainDeletionTombstoneStore tombstoneStore,
    DateTime Function()? clock,
  })  : _storage = storage,
        _tombstones = tombstoneStore,
        _clock = clock ?? (() => DateTime.now().toUtc());

  final BrainStorage _storage;
  final BrainDeletionTombstoneStore _tombstones;
  final DateTime Function() _clock;

  /// حجم الصفحة عند قراءة المستودعات (أقصى حدّ مسموح فيها).
  static const int pageSize = 500;

  /// يبني اللقطة.
  ///
  /// [serverIndex]: قيمة `brain_index` من ردّ `/backup` الموجود (أو null إن
  /// لم يُجلب الخادم). [serverStates]: آخر حالة معروفة لنسخ الخادم من
  /// `BrainStateCoordinator.serverStates()` (اختياري؛ يملأ `activity`).
  ///
  /// يرمي [BrainDeletionStoreException] إن تعذّر قراءة سجل الحذف، والخطأ
  /// الفعلي إن لم تكن قاعدة العقل جاهزة؛ ولا يعيد لقطة جزئية في الحالتين.
  Future<BrainBackupSnapshot> collect({
    Map<String, dynamic>? serverIndex,
    Map<String, BrainServerItemState> serverStates = const {},
  }) async {
    // 1) علامات الحذف أولاً: لا لقطة بدونها.
    final phoneTombs = await _tombstones.readAll();

    // 2) الهاتف.
    final status = await _storage.initialize();
    if (!status.isInitialized) {
      throw status.error ?? BrainStorageNotReadyException(status.state);
    }
    final phone = _readPhone();

    // 3) الخادم (قد يغيب).
    final server = _ServerIndex.parse(serverIndex, serverStates);

    // 4) الهوية: عبر المحلِّل الموجود فقط.
    final identities = <String, BrainItemIdentity>{};
    for (final kind in BrainDisableKind.values) {
      final candidates = <BrainIdentityCandidate>[
        ...phone.candidates.where((c) => c.ref.kind == kind),
        ...server.candidates.where((c) => c.ref.kind == kind),
      ];
      final resolved = BrainIdentityResolver.resolve(
        kind: kind,
        candidates: candidates,
        serverAvailable: server.available,
      );
      for (final identity in resolved) {
        for (final copy in identity.copies) {
          identities[copy.ref.key] = identity;
        }
      }
    }

    // 5) كل العلامات في قائمة واحدة، وكل عنصر تغطيه علامة يُستبعد.
    final tombstoneJson = <Map<String, dynamic>>[
      for (final t in phoneTombs) <String, dynamic>{'origin': 'phone', ...t.toJson()},
      ...server.tombstones,
    ];
    final cover = _TombstoneCover(phoneTombs, server.tombstoneRefs);

    final kept = <BrainBackupItem>[];
    final excluded = <Map<String, dynamic>>[];
    void consider(_Draft d) {
      final identity = identities[d.key];
      final sharedId = identity?.sharedId ?? d.claimedSharedId;
      final claimedServer = d.claimedServerKeys;
      final reason = cover.reasonFor(
        kind: d.kind,
        key: d.key,
        sharedId: sharedId,
        claimedServerKeys: claimedServer,
      );
      if (reason != null) {
        excluded.add(<String, dynamic>{
          'key': d.key,
          'kind': d.kind.name,
          'reason': reason,
        });
        return;
      }
      String? paired;
      if (identity != null && identity.isMerged) {
        for (final c in identity.copies) {
          if (c.ref.key != d.key) paired = c.ref.key;
        }
      }
      kept.add(d.toItem(
        identityId: identity?.id ?? d.key,
        linkState: identity?.linkState ?? BrainIdentityLinkState.unlinked,
        sharedId: identity?.linkState == BrainIdentityLinkState.verified
            ? identity?.sharedId
            : d.claimedSharedId,
        pairedKey: paired,
      ));
    }

    for (final d in phone.drafts) {
      consider(d);
    }
    for (final d in server.drafts) {
      consider(d);
    }
    kept.sort(_compareItems);
    excluded.sort((a, b) => '${a['key']}'.compareTo('${b['key']}'));

    final keptKeys = {for (final i in kept) i.key};

    // 6) العلاقات والإصدارات: تُحذف كل علاقة أو مرجع يمس عنصراً غير محتفَظ به.
    final relations = <Map<String, dynamic>>[
      ...phone.relations,
      ...server.relations,
    ].where((r) {
      final from = r['from'];
      final to = r['to'];
      return from is Map &&
          to is Map &&
          keptKeys.contains(from['key']) &&
          keptKeys.contains(to['key']);
    }).toList(growable: false);
    final versions = server.versions
        .where((v) => keptKeys.contains(v['skillKey']))
        .toList(growable: false);

    // 7) حالة المصادر والاكتمال.
    final notes = <String>[...server.notes];
    final sources = <String, Map<String, dynamic>>{
      'phone': <String, dynamic>{
        'state': BrainBackupSourceState.included.value,
        'counts': phone.counts,
      },
      'server': server.sourceStatus(),
    };

    return BrainBackupSnapshot(
      createdAt: _clock(),
      items: List.unmodifiable(kept),
      relations: List.unmodifiable(relations),
      versions: List.unmodifiable(versions),
      tombstones: List.unmodifiable(tombstoneJson),
      excluded: List.unmodifiable(excluded),
      sources: Map.unmodifiable(sources),
      notes: List.unmodifiable(notes),
    );
  }

  static int _compareItems(BrainBackupItem a, BrainBackupItem b) {
    final k = a.kind.index.compareTo(b.kind.index);
    if (k != 0) return k;
    final l = a.location.index.compareTo(b.location.index);
    if (l != 0) return l;
    return a.key.compareTo(b.key);
  }

  // ------------------------------------------------ الهاتف

  _PhoneRead _readPhone() {
    final db = _storage.database;
    final memoryRepo = MemoryRepository(db);
    final knowledgeRepo = KnowledgeRepository(db);
    final experienceRepo = ExperienceRepository(db);
    final skillRepo = SkillRepository(db);

    final drafts = <_Draft>[];
    final candidates = <BrainIdentityCandidate>[];
    final relations = <Map<String, dynamic>>[];

    void add(_Draft d, {required String? source, required bool archived}) {
      drafts.add(d);
      candidates.add(BrainIdentityCandidate(
        ref: BrainStoreRef.phone(d.kind, d.originalId),
        link: BrainIdentityLink.fromMetadata(d.metadata),
        provenance: BrainLearningProvenance(source),
        status: BrainItemStatus(
          activity: d.activity == null
              ? null
              : (d.activity == 'disabled'
                  ? BrainItemActivity.disabled
                  : BrainItemActivity.active),
          archived: archived,
        ),
      ));
    }

    // الحالة null = كل الحالات (المؤرشف أيضاً)، والمرشّح الافتراضي = النشط
    // والمعطّل معاً: النسخة الاحتياطية لا تُسقط شيئاً.
    final memories = _all<BrainMemory>((limit, offset) => memoryRepo.list(
          sort: MemorySort.createdAsc,
          limit: limit,
          offset: offset,
        ));
    for (final m in memories) {
      add(
        _Draft(
          kind: BrainDisableKind.memory,
          location: BrainStoreLocation.phone,
          originalId: m.id,
          source: m.source.dbValue,
          lifecycle: m.status.dbValue,
          activity: m.activity.name,
          type: m.type,
          createdAt: formatBrainTimestamp(m.createdAt),
          updatedAt: formatBrainTimestamp(m.updatedAt),
          contentSha256: contentSha256([m.content]),
          origin: m.projectId == null ? null : {'projectId': m.projectId},
          metadata: m.metadata,
        ),
        source: m.source.dbValue,
        archived: m.isArchived,
      );
    }

    final knowledge = _all<BrainKnowledge>((limit, offset) => knowledgeRepo.list(
          sort: KnowledgeSort.createdAsc,
          limit: limit,
          offset: offset,
        ));
    for (final k in knowledge) {
      add(
        _Draft(
          kind: BrainDisableKind.knowledge,
          location: BrainStoreLocation.phone,
          originalId: k.id,
          source: k.source.dbValue,
          lifecycle: k.status.dbValue,
          activity: k.activity.name,
          type: k.type,
          createdAt: formatBrainTimestamp(k.createdAt),
          updatedAt: formatBrainTimestamp(k.updatedAt),
          contentSha256: contentSha256([k.title, k.content]),
          metadata: k.metadata,
        ),
        source: k.source.dbValue,
        archived: k.isArchived,
      );
      for (final memoryId in knowledgeRepo.linkedMemoryIds(k.id)) {
        relations.add(_relation('knowledge_memory', BrainDisableKind.knowledge,
            k.id, BrainDisableKind.memory, memoryId));
      }
    }

    final experiences = _all<BrainExperience>((limit, offset) =>
        experienceRepo.list(
          sort: ExperienceSort.createdAsc,
          limit: limit,
          offset: offset,
        ));
    for (final e in experiences) {
      add(
        _Draft(
          kind: BrainDisableKind.experience,
          location: BrainStoreLocation.phone,
          originalId: e.id,
          source: e.source.dbValue,
          lifecycle: e.status.dbValue,
          activity: e.activity.name,
          type: e.type,
          createdAt: formatBrainTimestamp(e.createdAt),
          updatedAt: formatBrainTimestamp(e.updatedAt),
          contentSha256: contentSha256([e.title, e.content, e.outcome]),
          origin: (e.projectId == null && e.taskId == null)
              ? null
              : <String, dynamic>{
                  if (e.projectId != null) 'projectId': e.projectId,
                  if (e.taskId != null) 'taskId': e.taskId,
                },
          metadata: e.metadata,
        ),
        source: e.source.dbValue,
        archived: false,
      );
    }

    final skills = _all<BrainSkill>((limit, offset) => skillRepo.list(
          sort: SkillSort.createdAsc,
          limit: limit,
          offset: offset,
        ));
    for (final s in skills) {
      final template = _templateVersion(s);
      add(
        _Draft(
          kind: BrainDisableKind.skill,
          location: BrainStoreLocation.phone,
          originalId: s.id,
          source: s.source.dbValue,
          lifecycle: s.status.dbValue,
          activity: s.activity.name,
          type: s.type,
          createdAt: formatBrainTimestamp(s.createdAt),
          updatedAt: formatBrainTimestamp(s.updatedAt),
          contentSha256: contentSha256([s.name, s.description, s.content]),
          version: template,
          versionKind: template == null ? null : 'template',
          metadata: s.metadata,
        ),
        source: s.source.dbValue,
        archived: s.status == SkillStatus.archived,
      );
      for (final id in skillRepo.linkedKnowledgeIds(s.id)) {
        relations.add(_relation('skill_knowledge', BrainDisableKind.skill, s.id,
            BrainDisableKind.knowledge, id));
      }
      for (final id in skillRepo.linkedExperienceIds(s.id)) {
        relations.add(_relation('skill_experience', BrainDisableKind.skill,
            s.id, BrainDisableKind.experience, id));
      }
    }

    return _PhoneRead(
      drafts: drafts,
      candidates: candidates,
      relations: relations,
      counts: <String, int>{
        'memory': memories.length,
        'knowledge': knowledge.length,
        'experience': experiences.length,
        'skill': skills.length,
      },
    );
  }

  static List<T> _all<T>(List<T> Function(int limit, int offset) page) {
    final out = <T>[];
    var offset = 0;
    while (true) {
      final batch = page(pageSize, offset);
      out.addAll(batch);
      if (batch.length < pageSize) return out;
      offset += batch.length;
    }
  }

  /// رقم قالب المهارة كما كتبه `SkillsEngine` في `metadata.skillTemplate`.
  /// ليس سجل إصدارات متعاقبة؛ يُسمّى `template` صراحة كي لا يُخلط بالخادم.
  static int? _templateVersion(BrainSkill skill) {
    final raw = skill.metadata['skillTemplate'];
    if (raw is Map) {
      final v = raw['version'];
      if (v is num) return v.toInt();
    }
    return null;
  }

  static Map<String, dynamic> _relation(String type, BrainItemKind fromKind,
      String fromId, BrainItemKind toKind, String toId) {
    return <String, dynamic>{
      'type': type,
      'from': <String, dynamic>{
        'kind': fromKind.name,
        'key': 'phone:$fromId',
      },
      'to': <String, dynamic>{
        'kind': toKind.name,
        'key': 'phone:$toId',
      },
    };
  }

  /// بصمة المحتوى: JSON مضغوط لقائمة الحقول ثم sha256 (UTF-8).
  static String contentSha256(List<String?> fields) {
    final payload = jsonEncode([for (final f in fields) f ?? '']);
    return sha256.convert(utf8.encode(payload)).toString();
  }
}

// ---------------------------------------------------------------------------
// تفاصيل داخلية
// ---------------------------------------------------------------------------

/// عنصر قيد الفحص قبل أن يتقرر الاحتفاظ به أو استبعاده.
class _Draft {
  _Draft({
    required this.kind,
    required this.location,
    required this.originalId,
    required this.lifecycle,
    required this.contentSha256,
    this.source,
    this.activity,
    this.type,
    this.createdAt,
    this.updatedAt,
    this.origin,
    this.version,
    this.versionKind,
    this.metadata = const <String, dynamic>{},
  });

  final BrainItemKind kind;
  final BrainStoreLocation location;
  final String originalId;
  final String? source;
  final String lifecycle;
  final String? activity;
  final String? type;
  final String? createdAt;
  final String? updatedAt;
  final String contentSha256;
  final Map<String, dynamic>? origin;
  final int? version;
  final String? versionKind;
  final Map<String, dynamic> metadata;

  String get key => '${location.name}:$originalId';

  /// الرابط المدَّعى على نسخة الهاتف (للخادم لا رابط).
  BrainIdentityLink? get _link => location == BrainStoreLocation.phone
      ? BrainIdentityLink.fromMetadata(metadata)
      : null;

  String? get claimedSharedId => _link?.sharedId;

  /// مفاتيح نسخ الخادم التي تدّعيها نسخة الهاتف.
  List<String> get claimedServerKeys =>
      [for (final id in _link?.serverIds ?? const <int>[]) 'server:$id'];

  BrainBackupItem toItem({
    required String identityId,
    required BrainIdentityLinkState linkState,
    required String? sharedId,
    required String? pairedKey,
  }) =>
      BrainBackupItem(
        kind: kind,
        location: location,
        originalId: originalId,
        identityId: identityId,
        linkState: linkState,
        sharedId: sharedId,
        pairedKey: pairedKey,
        source: source,
        origin: origin,
        lifecycle: lifecycle,
        activity: activity,
        type: type,
        createdAt: createdAt,
        updatedAt: updatedAt,
        contentSha256: contentSha256,
        version: version,
        versionKind: versionKind,
      );
}

class _PhoneRead {
  const _PhoneRead({
    required this.drafts,
    required this.candidates,
    required this.relations,
    required this.counts,
  });

  final List<_Draft> drafts;
  final List<BrainIdentityCandidate> candidates;
  final List<Map<String, dynamic>> relations;
  final Map<String, int> counts;
}

/// هل تغطي علامات الحذف (هاتف + خادم) عنصراً؟ بالهوية فقط، لا بالنص.
class _TombstoneCover {
  _TombstoneCover(this._phone, this._serverKeys);

  final List<BrainDeletionTombstone> _phone;

  /// علامات الخادم: `kind -> {مفاتيح، معرّفات مشتركة}`.
  final _ServerTombstoneRefs _serverKeys;

  /// سبب الاستبعاد أو null إن لم تغطه علامة.
  String? reasonFor({
    required BrainItemKind kind,
    required String key,
    required String? sharedId,
    required List<String> claimedServerKeys,
  }) {
    for (final t in _phone) {
      if (t.kind != kind) continue;
      if (t.refs.any((r) => r.key == key)) return 'tombstone:phone';
      if (sharedId != null && t.coversSharedId(sharedId)) {
        return 'tombstone:phone:sharedId';
      }
      if (claimedServerKeys.any((c) => t.refs.any((r) => r.key == c))) {
        return 'tombstone:phone:pairedCopy';
      }
    }
    if (_serverKeys.keys[kind]?.contains(key) ?? false) {
      return 'tombstone:server';
    }
    if (sharedId != null && (_serverKeys.sharedIds[kind]?.contains(sharedId) ?? false)) {
      return 'tombstone:server:sharedId';
    }
    if (claimedServerKeys
        .any((c) => _serverKeys.keys[kind]?.contains(c) ?? false)) {
      return 'tombstone:server:pairedCopy';
    }
    return null;
  }
}

class _ServerTombstoneRefs {
  _ServerTombstoneRefs();
  final Map<BrainItemKind, Set<String>> keys = {};
  final Map<BrainItemKind, Set<String>> sharedIds = {};
}

/// فهرس الخادم بعد التحقق من شكله. أي نقص يُعلَن ولا يُصحَّح بصمت.
class _ServerIndex {
  _ServerIndex._({
    required this.available,
    required this.state,
    required this.reason,
    required this.drafts,
    required this.candidates,
    required this.versions,
    required this.relations,
    required this.tombstones,
    required this.tombstoneRefs,
    required this.notes,
    required this.counts,
    required this.generatedAt,
  });

  final bool available;
  final BrainBackupSourceState state;
  final String? reason;
  final List<_Draft> drafts;
  final List<BrainIdentityCandidate> candidates;
  final List<Map<String, dynamic>> versions;
  final List<Map<String, dynamic>> relations;
  final List<Map<String, dynamic>> tombstones;
  final _ServerTombstoneRefs tombstoneRefs;
  final List<String> notes;
  final Map<String, dynamic> counts;
  final num? generatedAt;

  Map<String, dynamic> sourceStatus() => <String, dynamic>{
        'state': state.value,
        if (reason != null) 'reason': reason,
        if (generatedAt != null) 'generatedAt': generatedAt,
        'counts': counts,
      };

  static _ServerIndex _unavailable(String reason, String note) => _ServerIndex._(
        available: false,
        state: BrainBackupSourceState.unavailable,
        reason: reason,
        drafts: const [],
        candidates: const [],
        versions: const [],
        relations: const [],
        tombstones: const [],
        tombstoneRefs: _ServerTombstoneRefs(),
        notes: [note],
        counts: const <String, dynamic>{},
        generatedAt: null,
      );

  static BrainItemKind? _kindOf(Object? raw) {
    for (final k in BrainDisableKind.values) {
      if (k.name == raw && k != BrainDisableKind.knowledge) return k;
    }
    return null;
  }

  static int? _positiveInt(Object? raw) =>
      (raw is int && raw > 0) ? raw : null;

  static String? _iso(Object? epoch) {
    if (epoch is! num) return null;
    return formatBrainTimestamp(
        DateTime.fromMillisecondsSinceEpoch((epoch * 1000).round(), isUtc: true));
  }

  static _ServerIndex parse(
    Map<String, dynamic>? raw,
    Map<String, BrainServerItemState> serverStates,
  ) {
    if (raw == null) {
      return _unavailable(
          'not_fetched', 'لم يُجلب فهرس الخادم؛ بيانات الخادم غير مشمولة.');
    }
    if (raw['format'] != kServerBrainIndexFormat ||
        raw['formatVersion'] != kServerBrainIndexVersion) {
      return _unavailable('unsupported_format',
          'تنسيق فهرس الخادم غير معروف؛ بيانات الخادم غير مشمولة.');
    }
    if (raw['available'] != true) {
      return _unavailable('server_unavailable',
          'الخادم أعلن أن الفهرس غير متاح؛ بيانات الخادم غير مشمولة.');
    }

    final notes = <String>[];
    var malformed = 0;
    var truncated = false;

    // العناصر.
    final drafts = <_Draft>[];
    final candidates = <BrainIdentityCandidate>[];
    final rawItems = raw['items'];
    if (rawItems is List) {
      for (final it in rawItems) {
        if (it is! Map) {
          malformed++;
          continue;
        }
        final kind = _kindOf(it['kind']);
        final id = _positiveInt(it['id']);
        final hash = it['contentSha256'];
        if (kind == null || id == null || hash is! String || hash.isEmpty) {
          malformed++;
          continue;
        }
        final key = 'server:$id';
        final state = serverStates[key];
        final String? activity = state == null
            ? null
            : (state.target == BrainPendingTarget.disabled ? 'disabled' : 'active');
        final rawOrigin = it['origin'];
        final origin = rawOrigin is Map
            ? Map<String, dynamic>.from(rawOrigin)
            : null;
        final version = _positiveInt(it['version']);
        final category = it['category'];
        drafts.add(_Draft(
          kind: kind,
          location: BrainStoreLocation.server,
          originalId: '$id',
          source: it['source'] is String ? it['source'] as String : null,
          lifecycle: it['status'] is String ? it['status'] as String : 'active',
          activity: activity,
          type: category is String ? category : null,
          createdAt: _iso(it['created']),
          updatedAt: _iso(it['updated']),
          contentSha256: hash,
          origin: origin,
          version: version,
          versionKind: version == null ? null : 'history',
        ));
        candidates.add(BrainIdentityCandidate(
          ref: BrainStoreRef.server(kind, id),
          provenance: BrainLearningProvenance(
              it['source'] is String ? it['source'] as String : null),
          status: const BrainItemStatus(),
        ));
      }
    } else {
      malformed++;
    }

    // العدّادات: القائمة المقصوصة بالحدّ لا تُعدّ كاملة.
    final counts = <String, dynamic>{};
    final rawCounts = raw['counts'];
    if (rawCounts is Map) {
      for (final e in rawCounts.entries) {
        final v = e.value;
        if (v is Map && v['listed'] is int && v['total'] is int) {
          counts['${e.key}'] = <String, dynamic>{
            'listed': v['listed'],
            'total': v['total'],
          };
          if ((v['listed'] as int) < (v['total'] as int)) truncated = true;
        }
      }
    }

    // مراجع الإصدارات.
    final versions = <Map<String, dynamic>>[];
    final rawVersions = raw['versions'];
    if (rawVersions is List) {
      for (final v in rawVersions) {
        final skillId = v is Map ? _positiveInt(v['skillId']) : null;
        final version = v is Map ? _positiveInt(v['version']) : null;
        final hash = v is Map ? v['contentSha256'] : null;
        if (skillId == null || version == null || hash is! String) {
          malformed++;
          continue;
        }
        versions.add(<String, dynamic>{
          'store': 'server',
          'skillKey': 'server:$skillId',
          'version': version,
          'contentSha256': hash,
          'created': _iso(v['created']),
          'reason': v['reason'] is String ? v['reason'] : '',
        });
      }
    }

    // العلاقات (إصدار مهارة ← تجربة).
    final relations = <Map<String, dynamic>>[];
    final rawRelations = raw['relations'];
    if (rawRelations is List) {
      for (final r in rawRelations) {
        final from = r is Map ? r['from'] : null;
        final to = r is Map ? r['to'] : null;
        final fromKey = from is Map ? from['key'] : null;
        final toKey = to is Map ? to['key'] : null;
        if (r is! Map ||
            r['type'] != 'skill_version_experience' ||
            fromKey is! String ||
            toKey is! String) {
          malformed++;
          continue;
        }
        relations.add(<String, dynamic>{
          'type': 'skill_version_experience',
          'from': <String, dynamic>{
            'kind': 'skill',
            'key': fromKey,
            if (from is Map && from['version'] is int) 'version': from['version'],
          },
          'to': <String, dynamic>{'kind': 'experience', 'key': toKey},
          'outcome': r['outcome'],
        });
      }
    }

    // علامات الحذف: غير المقروءة تُعلن، ولا تُهمل بصمت.
    final tombstones = <Map<String, dynamic>>[];
    final refs = _ServerTombstoneRefs();
    final rawTombs = raw['tombstones'];
    if (rawTombs is List) {
      for (final t in rawTombs) {
        final kind = t is Map ? _kindOf(t['kind']) : null;
        final id = t is Map ? _positiveInt(t['id']) : null;
        if (t is! Map || kind == null || id == null) {
          malformed++;
          continue;
        }
        final shared = t['sharedId'];
        (refs.keys[kind] ??= <String>{}).add('server:$id');
        if (shared is String && shared.isNotEmpty) {
          (refs.sharedIds[kind] ??= <String>{}).add(shared);
        }
        tombstones.add(<String, dynamic>{
          'origin': 'server',
          'kind': kind.name,
          'refs': [
            <String, dynamic>{'store': 'server', 'id': '$id'}
          ],
          'sharedIds': [if (shared is String && shared.isNotEmpty) shared],
          'requestId': t['requestId'],
          'deletedAt': _iso(t['deleted']),
        });
      }
    } else {
      malformed++;
    }

    if (malformed > 0) {
      notes.add('عناصر غير مقروءة في فهرس الخادم: $malformed.');
    }
    if (truncated) {
      notes.add('قوائم الخادم قُصّت بالحدّ؛ لا يُدّعى اكتمال بيانات الخادم.');
    }
    final partial = malformed > 0 || truncated;

    return _ServerIndex._(
      available: true,
      state: partial
          ? BrainBackupSourceState.partial
          : BrainBackupSourceState.included,
      reason: null,
      drafts: drafts,
      candidates: candidates,
      versions: versions,
      relations: relations,
      tombstones: tombstones,
      tombstoneRefs: refs,
      notes: notes,
      counts: counts,
      generatedAt: raw['generatedAt'] is num ? raw['generatedAt'] as num : null,
    );
  }
}

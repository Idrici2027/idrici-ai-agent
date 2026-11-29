import 'dart:math';

import 'brain_disable.dart';
import 'brain_item_disabler.dart' show BrainDisableKind;
import 'brain_memory.dart' show formatBrainTimestamp;
import 'brain_storage.dart';
import 'experience_repository.dart';
import 'knowledge_repository.dart';
import 'memory_repository.dart';
import 'skill_repository.dart';

/// هوية عنصر العقل (B127A): ربط النسخ المتناظرة بين الهاتف والخادم.
///
/// التصميم (بلا قاعدة بيانات ولا جدول ولا ترحيلة ولا محرك مزامنة):
///  * **هوية العنصر** ([BrainItemIdentity]) مفهوم منفصل عن ثلاثة أشياء كانت
///    مختلطة في اللوحات: **مكان التخزين** ([BrainStoreLocation])، و**مصدر
///    التعلم** ([BrainLearningProvenance])، و**الحالة** ([BrainItemStatus]).
///    كل نسخة تحتفظ بمعرّفها الأصلي كما هو ([BrainStoreRef.originalId]):
///    عدد صحيح عند الخادم ونص عند الهاتف، ولا يُعاد ترقيم أيٍّ منهما.
///  * **الرابط صريح فقط.** تُسجَّل علامة `metadata.identity` على نسخة
///    **الهاتف** (العمود الموجود أصلاً، كعلامة التعطيل B120) وفيها معرّف
///    الهوية المشتركة ومعرّف نسخة الخادم. الخادم لا يُعدَّل.
///  * **التشابه النصي ليس هوية.** لا يقرأ [BrainIdentityResolver] محتوى أي
///    عنصر ولا عنوانه ولا اسمه إطلاقاً؛ نصان متطابقان بلا رابط صريح يبقيان
///    عنصرين مستقلين، كما في اللوحات (B122–B124).
///  * الرابط الملتبس (أكثر من مطالِب بالنسخة نفسها، أو نسختان بالهوية
///    نفسها) **لا يُدمج**؛ يُعلَّم `conflict` وتبقى النسخ منفصلة.
///  * لا حذف ولا تعطيل شامل هنا؛ الربط يكتب `metadata` فقط ولا يغيّر `status`.

/// نوع المعلومة. هو نفسه [BrainDisableKind] (الأنواع الأربعة التي لها
/// مستودع محلي) كي لا يتكرر تعريفها.
typedef BrainItemKind = BrainDisableKind;

/// مكان تخزين النسخة.
enum BrainStoreLocation {
  server('الخادم'),
  phone('الهاتف');

  const BrainStoreLocation(this.arabicLabel);
  final String arabicLabel;
}

/// مفتاح علامة الهوية داخل `metadata` نسخة الهاتف.
const String brainIdentityKey = 'identity';

/// أقصى طول لمعرّف الهوية المشتركة.
const int brainIdentityMaxIdLength = 128;

/// مرجع نسخة واحدة في مكانها الأصلي، بمعرّفها الأصلي دون تحويل.
class BrainStoreRef {
  const BrainStoreRef._(this.kind, this.location, this.originalId);

  /// نسخة الخادم: المعرّف عدد صحيح موجب كما يعيده الخادم.
  factory BrainStoreRef.server(BrainItemKind kind, int serverId) {
    if (serverId <= 0) {
      throw ArgumentError.value(serverId, 'serverId', 'must be positive');
    }
    return BrainStoreRef._(kind, BrainStoreLocation.server, '$serverId');
  }

  /// نسخة الهاتف: المعرّف نص قاعدة العقل كما هو.
  factory BrainStoreRef.phone(BrainItemKind kind, String localId) {
    if (localId.trim().isEmpty) {
      throw ArgumentError.value(localId, 'localId', 'must not be empty');
    }
    return BrainStoreRef._(kind, BrainStoreLocation.phone, localId);
  }

  final BrainItemKind kind;
  final BrainStoreLocation location;

  /// المعرّف الأصلي نصاً (للخادم يُحوَّل إلى نص للتخزين فقط؛ القيمة العددية
  /// [serverId] متاحة).
  final String originalId;

  bool get isServer => location == BrainStoreLocation.server;
  bool get isPhone => location == BrainStoreLocation.phone;

  /// المعرّف العددي لنسخة الخادم، وnull للهاتف.
  int? get serverId => isServer ? int.tryParse(originalId) : null;

  /// المفتاح نفسه الذي تستعمله اللوحات: `server:<رقم>` أو `phone:<معرّف>`.
  String get key => '${location.name}:$originalId';

  @override
  bool operator ==(Object other) =>
      other is BrainStoreRef &&
      other.kind == kind &&
      other.location == location &&
      other.originalId == originalId;

  @override
  int get hashCode => Object.hash(kind, location, originalId);

  @override
  String toString() => 'BrainStoreRef(${kind.name}/$key)';
}

/// مصدر التعلم (من أين نشأت المعلومة) كما سُجّل في مكانها. منفصل عن المكان:
/// معلومة على الخادم قد يكون مصدرها «استخراج»، وأخرى على الهاتف كذلك.
/// null = غير مسجَّل (الخادم لا يسجّل هذا الحقل، ولا يُخمَّن).
class BrainLearningProvenance {
  const BrainLearningProvenance(this.source);

  /// قيمة المصدر الأصلية (`user`/`extracted`/`import`/`system`) أو null.
  final String? source;

  bool get isKnown => source != null && source!.isNotEmpty;
}

/// حالة النسخة في مكانها. منفصلة عن الهوية والمصدر.
class BrainItemStatus {
  const BrainItemStatus({this.activity, this.archived = false});

  /// نشطة/معطلة لنسخ الهاتف؛ null للخادم (لا يملك حالة تعطيل).
  final BrainItemActivity? activity;

  /// مؤرشفة محلياً (`status = archived`).
  final bool archived;
}

/// علامة الرابط المخزَّنة في `metadata.identity` لنسخة هاتف.
///
/// الشكل: `{"sharedId": "<نص>", "links": [{"store": "server", "id": "<رقم>"}]}`.
/// هي **ادّعاء** من الهاتف؛ لا تصبح هوية مؤكدة إلا بعد أن يتحقق
/// [BrainIdentityResolver] من وجود نسخة الخادم فعلاً ومن عدم التعارض.
class BrainIdentityLink {
  const BrainIdentityLink({required this.sharedId, required this.serverIds});

  final String sharedId;

  /// معرّفات نسخ الخادم المدَّعاة (عادةً واحد؛ أكثر يعني التباساً).
  final List<int> serverIds;

  /// يقرأ العلامة من [metadata]. أي شكل غير سليم (نوع خاطئ، معرّف فارغ أو
  /// طويل، رابط غير خادمي أو غير عددي) يُعدّ **لا رابط** (null)، لا تخميناً.
  static BrainIdentityLink? fromMetadata(Map<String, dynamic> metadata) {
    final raw = metadata[brainIdentityKey];
    if (raw is! Map) return null;
    final sid = raw['sharedId'];
    if (sid is! String) return null;
    final cleanId = sid.trim();
    if (cleanId.isEmpty || cleanId.length > brainIdentityMaxIdLength) {
      return null;
    }
    final links = raw['links'];
    if (links is! List) return null;
    final ids = <int>[];
    for (final l in links) {
      if (l is! Map) return null;
      if (l['store'] != 'server') return null;
      final id = l['id'];
      if (id is! String) return null;
      final n = int.tryParse(id);
      if (n == null || n <= 0 || '$n' != id) return null;
      if (!ids.contains(n)) ids.add(n);
    }
    return BrainIdentityLink(sharedId: cleanId, serverIds: List.unmodifiable(ids));
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'sharedId': sharedId,
        'links': <Map<String, dynamic>>[
          for (final id in serverIds) <String, dynamic>{'store': 'server', 'id': '$id'},
        ],
      };
}

/// نسخة من [metadata] مع علامة الرابط؛ كل المفاتيح الأخرى محفوظة.
Map<String, dynamic> metadataWithIdentityLink(
    Map<String, dynamic> metadata, BrainIdentityLink link) {
  final out = Map<String, dynamic>.from(metadata);
  out[brainIdentityKey] = link.toJson();
  return out;
}

/// نسخة من [metadata] بلا علامة الرابط (فك الربط دون حذف أي شيء آخر).
Map<String, dynamic> metadataWithoutIdentityLink(Map<String, dynamic> metadata) {
  final out = Map<String, dynamic>.from(metadata);
  out.remove(brainIdentityKey);
  return out;
}

/// حالة ربط الهوية بعد التحقق.
enum BrainIdentityLinkState {
  /// لا رابط: نسخة وحيدة (الوضع الافتراضي، ويشمل كل ما قبل B127A).
  unlinked,

  /// نسخة الهاتف تدّعي رابطاً ونسخة الخادم موجودة وبلا تعارض: هوية واحدة.
  verified,

  /// الادّعاء قائم لكن نسخة الخادم لم تُحمَّل (انقطاع/خطأ): لا دمج، ولا
  /// حكم بأنه مكسور.
  unverified,

  /// الخادم حُمِّل بنجاح ولا توجد فيه النسخة المدَّعاة (حُذفت مثلاً): لا دمج.
  broken,

  /// التباس: لا دمج ولا اختيار تلقائي.
  conflict,
}

/// مرشّح للحل: نسخة واحدة بمرجعها وحالتها ومصدر تعلّمها وعلامة رابطها.
/// **لا يحمل نصاً ولا اسماً** عمداً، فلا يمكن للحل أن يعتمد عليهما.
class BrainIdentityCandidate {
  const BrainIdentityCandidate({
    required this.ref,
    this.link,
    this.provenance = const BrainLearningProvenance(null),
    this.status = const BrainItemStatus(),
  });

  final BrainStoreRef ref;

  /// علامة الرابط (لنسخ الهاتف فقط؛ تُهمل للخادم).
  final BrainIdentityLink? link;
  final BrainLearningProvenance provenance;
  final BrainItemStatus status;
}

/// هوية عنصر واحد بعد الحل: نسخة أو نسختان متحقَّق منهما.
class BrainItemIdentity {
  const BrainItemIdentity._({
    required this.id,
    required this.kind,
    required this.copies,
    required this.linkState,
    required this.sharedId,
  });

  /// معرّف الهوية: المشترك إن كان الرابط متحقَّقاً، وإلا مفتاح النسخة الوحيدة.
  final String id;
  final BrainItemKind kind;

  /// نسخة واحدة أو نسختان (هاتف + خادم) كل منهما بمعرّفها ومكانها وحالتها.
  final List<BrainIdentityCandidate> copies;
  final BrainIdentityLinkState linkState;

  /// المعرّف المشترك المدَّعى (قد يكون غير متحقَّق منه)، أو null.
  final String? sharedId;

  bool get isMerged => copies.length > 1;

  BrainIdentityCandidate? copyAt(BrainStoreLocation location) {
    for (final c in copies) {
      if (c.ref.location == location) return c;
    }
    return null;
  }
}

/// يحلّ هوية العناصر من المراجع وعلامات الروابط **فقط**.
///
/// القواعد:
///  1. الدمج لا يحدث إلا برابط صريح من الهاتف إلى معرّف خادم **موجود** في
///     القائمة المحمَّلة وبالنوع نفسه.
///  2. نسخة هاتف تدّعي أكثر من نسخة خادم ← `conflict` لها.
///  3. نسخة خادم يدّعيها أكثر من نسخة هاتف ← `conflict` للجميع (وتبقى
///     نسخة الخادم مستقلة).
///  4. نسختا هاتف بالمعرّف المشترك نفسه ← `conflict` لهما.
///  5. الادّعاء بنسخة غير محمَّلة: `unverified` إن لم يتوفر الخادم، و`broken`
///     إن توفر وغابت النسخة.
///  6. كل ما عدا ذلك `unlinked`.
class BrainIdentityResolver {
  const BrainIdentityResolver._();

  /// [serverAvailable]: هل حُمِّلت قائمة الخادم لهذا النوع بنجاح؟ (القائمة
  /// الفارغة الناجحة تختلف عن الفشل).
  static List<BrainItemIdentity> resolve({
    required BrainItemKind kind,
    required Iterable<BrainIdentityCandidate> candidates,
    required bool serverAvailable,
  }) {
    final phone = <BrainIdentityCandidate>[];
    final server = <int, BrainIdentityCandidate>{};
    final seen = <String>{};
    for (final c in candidates) {
      if (c.ref.kind != kind) continue;
      if (!seen.add(c.ref.key)) continue; // تحميل متداخل: المفتاح نفسه مرة
      if (c.ref.isServer) {
        final n = c.ref.serverId;
        if (n != null) server[n] = c;
      } else {
        phone.add(c);
      }
    }

    // من يدّعي كل معرّف خادم، ومن يشترك في المعرّف المشترك.
    final claimants = <int, List<BrainIdentityCandidate>>{};
    final bySharedId = <String, List<BrainIdentityCandidate>>{};
    for (final p in phone) {
      final l = p.link;
      if (l == null) continue;
      bySharedId.putIfAbsent(l.sharedId, () => []).add(p);
      for (final sid in l.serverIds) {
        claimants.putIfAbsent(sid, () => []).add(p);
      }
    }

    final out = <BrainItemIdentity>[];
    final consumedServer = <int>{};

    for (final p in phone) {
      final l = p.link;
      if (l == null) {
        out.add(_single(kind, p, BrainIdentityLinkState.unlinked, null));
        continue;
      }
      final ambiguous = l.serverIds.length != 1 ||
          (bySharedId[l.sharedId]?.length ?? 0) > 1 ||
          (claimants[l.serverIds.first]?.length ?? 0) > 1;
      if (ambiguous) {
        out.add(_single(kind, p, BrainIdentityLinkState.conflict, l.sharedId));
        continue;
      }
      final target = server[l.serverIds.first];
      if (target != null) {
        consumedServer.add(l.serverIds.first);
        out.add(BrainItemIdentity._(
          id: l.sharedId,
          kind: kind,
          copies: List.unmodifiable([p, target]),
          linkState: BrainIdentityLinkState.verified,
          sharedId: l.sharedId,
        ));
      } else {
        out.add(_single(
            kind,
            p,
            serverAvailable
                ? BrainIdentityLinkState.broken
                : BrainIdentityLinkState.unverified,
            l.sharedId));
      }
    }

    for (final entry in server.entries) {
      if (consumedServer.contains(entry.key)) continue;
      final disputed = (claimants[entry.key]?.length ?? 0) > 1;
      out.add(_single(
          kind,
          entry.value,
          disputed
              ? BrainIdentityLinkState.conflict
              : BrainIdentityLinkState.unlinked,
          null));
    }
    return List.unmodifiable(out);
  }

  static BrainItemIdentity _single(BrainItemKind kind, BrainIdentityCandidate c,
          BrainIdentityLinkState state, String? sharedId) =>
      BrainItemIdentity._(
        id: c.ref.key,
        kind: kind,
        copies: List.unmodifiable([c]),
        linkState: state,
        sharedId: sharedId,
      );
}

/// يولّد معرّف هوية مشتركة جديداً (غير مرتبط بأي نص أو مكان).
String generateBrainSharedId({DateTime? now, Random? random}) {
  final r = random ?? Random.secure();
  final t = formatBrainTimestamp(now ?? DateTime.now().toUtc());
  final stamp = t.replaceAll(RegExp(r'[^0-9]'), '');
  final salt = r.nextInt(0x7fffffff).toRadixString(36);
  return 'idn-$stamp-$salt';
}

/// سبب رفض الربط.
enum BrainIdentityLinkRefusal {
  /// نسخة الهاتف غير موجودة.
  notFound,

  /// نسخة الهاتف مربوطة أصلاً بنسخة خادم أخرى (لا استبدال صامت).
  alreadyLinkedElsewhere,

  /// نسخة الخادم مدَّعاة من عنصر هاتف آخر.
  serverCopyClaimed,

  /// معرّف غير صالح.
  invalidId,

  /// العنصر أو هويته المشتركة حُذف نهائياً (B128A): لا ربط بنسخة بديلة.
  itemDeleted,
}

class BrainIdentityLinkException implements Exception {
  BrainIdentityLinkException(this.refusal, this.message);
  final BrainIdentityLinkRefusal refusal;
  final String message;
  @override
  String toString() => 'BrainIdentityLinkException(${refusal.name}): $message';
}

/// فحص «هل هذا العنصر محذوف نهائياً؟» (B128A). يُحقن بدل استيراد سجل الآثار
/// مباشرة؛ يعيد true إن كانت أي نسخة من [refs] أو [sharedId] محذوفة.
typedef BrainDeletedCheck = Future<bool> Function(
    BrainItemKind kind, List<BrainStoreRef> refs, String? sharedId);

/// يسجّل رابط الهوية على نسخة الهاتف عبر المستودعات الحالية (`metadata` فقط).
///
/// لا يقارن محتوى، ولا يتصل بالخادم، ولا يتحقق من وجود نسخة الخادم (هذا
/// عمل [BrainIdentityResolver] عند العرض)، ولا يحذف ولا يعطّل ولا يغيّر
/// `status`. القرار بأن نسختين متناظرتان **يأتي من المستدعي** (مصدر موثوق
/// كاستيراد أو إنشاء مقصود)، لا من تشابه النص.
class BrainIdentityLinker {
  BrainIdentityLinker({
    required BrainStorage storage,
    BrainDeletedCheck? deletedCheck,
  })  : _storage = storage,
        _deletedCheck = deletedCheck;

  final BrainStorage _storage;

  /// فحص المحذوف نهائياً (B128A)؛ null = لا فحص (السلوك السابق).
  final BrainDeletedCheck? _deletedCheck;

  static const Map<BrainItemKind, String> _tables = {
    BrainDisableKind.memory: 'memories',
    BrainDisableKind.knowledge: 'knowledge',
    BrainDisableKind.experience: 'experiences',
    BrainDisableKind.skill: 'skills',
  };

  /// نسخ الهاتف الأخرى التي تدّعي معرّف الخادم نفسه (اسم الجدول ثابت من
  /// [_tables] وليس نصاً من المستخدم).
  static String claimQuery(String table) =>
      'SELECT id FROM $table WHERE id != ? AND EXISTS ('
      "SELECT 1 FROM json_each(json_extract(metadata, '\$.identity.links')) j "
      "WHERE json_extract(j.value, '\$.store') = 'server' "
      "AND json_extract(j.value, '\$.id') = ?)";

  /// يربط نسخة الهاتف [localId] بنسخة الخادم [serverId]. إن كانت مربوطة
  /// بالنسخة نفسها أصلاً لا يُكتب شيء. تعيد علامة الرابط المخزَّنة.
  Future<BrainIdentityLink> linkToServer(
    BrainItemKind kind,
    String localId,
    int serverId, {
    String? sharedId,
  }) async {
    if (serverId <= 0) {
      throw BrainIdentityLinkException(
          BrainIdentityLinkRefusal.invalidId, 'serverId must be positive');
    }
    final cleanShared = sharedId?.trim();
    if (cleanShared != null &&
        (cleanShared.isEmpty || cleanShared.length > brainIdentityMaxIdLength)) {
      throw BrainIdentityLinkException(
          BrainIdentityLinkRefusal.invalidId, 'invalid sharedId');
    }
    final status = await _storage.initialize();
    if (!status.isInitialized) {
      throw status.error ?? BrainStorageNotReadyException(status.state);
    }
    final db = _storage.database;
    final metadata = _readMetadata(kind, localId);
    if (metadata == null) {
      throw BrainIdentityLinkException(
          BrainIdentityLinkRefusal.notFound, 'item "$localId" does not exist');
    }
    final isDeleted = _deletedCheck;
    if (isDeleted != null &&
        await isDeleted(
            kind,
            [
              BrainStoreRef.server(kind, serverId),
              BrainStoreRef.phone(kind, localId),
            ],
            cleanShared)) {
      throw BrainIdentityLinkException(BrainIdentityLinkRefusal.itemDeleted,
          'the item or its shared identity was permanently deleted');
    }
    final existing = BrainIdentityLink.fromMetadata(metadata.value);
    if (existing != null) {
      if (existing.serverIds.length == 1 &&
          existing.serverIds.first == serverId &&
          (cleanShared == null || cleanShared == existing.sharedId)) {
        return existing; // الرابط نفسه: لا كتابة
      }
      throw BrainIdentityLinkException(
          BrainIdentityLinkRefusal.alreadyLinkedElsewhere,
          'item "$localId" is already linked; unlink it first');
    }
    final others = db.raw.select(claimQuery(_tables[kind]!), [localId, '$serverId']);
    if (others.isNotEmpty) {
      throw BrainIdentityLinkException(BrainIdentityLinkRefusal.serverCopyClaimed,
          'server copy $serverId is already claimed by another phone item');
    }
    final link = BrainIdentityLink(
      sharedId: cleanShared ?? generateBrainSharedId(),
      serverIds: [serverId],
    );
    _writeMetadata(kind, localId, metadataWithIdentityLink(metadata.value, link),
        metadata.updatedAt);
    return link;
  }

  /// يقرأ علامة الرابط لنسخة هاتف (قراءة فقط)؛ null إن لم توجد النسخة أو لا
  /// رابط سليم (B128A).
  Future<BrainIdentityLink?> readLink(BrainItemKind kind, String localId) async {
    final status = await _storage.initialize();
    if (!status.isInitialized) {
      throw status.error ?? BrainStorageNotReadyException(status.state);
    }
    final m = _readMetadata(kind, localId);
    return m == null ? null : BrainIdentityLink.fromMetadata(m.value);
  }

  /// معرّفات نسخ الهاتف التي تدّعي نسخة الخادم [serverId] (قراءة فقط، B128A).
  Future<List<String>> phoneCopiesClaiming(
      BrainItemKind kind, int serverId) async {
    final status = await _storage.initialize();
    if (!status.isInitialized) {
      throw status.error ?? BrainStorageNotReadyException(status.state);
    }
    final rows = _storage.database.raw
        .select(claimQuery(_tables[kind]!), ['', '$serverId']);
    return [
      for (final r in rows)
        if (r['id'] is String) r['id'] as String,
    ];
  }

  /// يزيل علامة الرابط فقط (يبقى العنصر وكل بياناته). إن لم يكن مربوطاً لا
  /// يُكتب شيء.
  Future<void> unlink(BrainItemKind kind, String localId) async {
    final status = await _storage.initialize();
    if (!status.isInitialized) {
      throw status.error ?? BrainStorageNotReadyException(status.state);
    }
    final metadata = _readMetadata(kind, localId);
    if (metadata == null) {
      throw BrainIdentityLinkException(
          BrainIdentityLinkRefusal.notFound, 'item "$localId" does not exist');
    }
    if (!metadata.value.containsKey(brainIdentityKey)) return;
    _writeMetadata(kind, localId, metadataWithoutIdentityLink(metadata.value),
        metadata.updatedAt);
  }

  _MetaRead? _readMetadata(BrainItemKind kind, String id) {
    final db = _storage.database;
    switch (kind) {
      case BrainDisableKind.memory:
        final m = MemoryRepository(db).getById(id);
        return m == null ? null : _MetaRead(m.metadata, m.updatedAt);
      case BrainDisableKind.knowledge:
        final k = KnowledgeRepository(db).getById(id);
        return k == null ? null : _MetaRead(k.metadata, k.updatedAt);
      case BrainDisableKind.experience:
        final e = ExperienceRepository(db).getById(id);
        return e == null ? null : _MetaRead(e.metadata, e.updatedAt);
      case BrainDisableKind.skill:
        final s = SkillRepository(db).getById(id);
        return s == null ? null : _MetaRead(s.metadata, s.updatedAt);
    }
  }

  void _writeMetadata(BrainItemKind kind, String id,
      Map<String, dynamic> metadata, DateTime expectedUpdatedAt) {
    final db = _storage.database;
    switch (kind) {
      case BrainDisableKind.memory:
        MemoryRepository(db)
            .update(id, metadata: metadata, expectedUpdatedAt: expectedUpdatedAt);
      case BrainDisableKind.knowledge:
        KnowledgeRepository(db)
            .update(id, metadata: metadata, expectedUpdatedAt: expectedUpdatedAt);
      case BrainDisableKind.experience:
        ExperienceRepository(db)
            .update(id, metadata: metadata, expectedUpdatedAt: expectedUpdatedAt);
      case BrainDisableKind.skill:
        SkillRepository(db)
            .update(id, metadata: metadata, expectedUpdatedAt: expectedUpdatedAt);
    }
  }
}

class _MetaRead {
  const _MetaRead(this.value, this.updatedAt);
  final Map<String, dynamic> value;
  final DateTime updatedAt;
}

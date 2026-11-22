import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'brain_item_disabler.dart' show BrainDisableKind;
import 'brain_item_identity.dart';
import 'brain_memory.dart' show formatBrainTimestamp, parseBrainTimestamp;

/// سجل منع عودة العناصر المحذوفة نهائياً على الهاتف (B128A).
///
/// **الغرض:** أن يبقى أثر «حُذف هذا العنصر نهائياً» بعد حذف صفّه، مرتبطاً
/// بهويته المشتركة (B127A) وبمعرّف كل نسخة كما هو (نص للهاتف وعدد للخادم)،
/// فيمكن لأي مسار لاحق (تفعيل، ربط، عرض) أن يسأل «هل هذا محذوف؟» بدل أن
/// يُنشئ نسخة نشطة بديلة.
///
/// **قرارات التصميم:**
///  * **لا قاعدة ولا جدول ولا ترحيلة.** المخطط v1+v2 لم يتغير؛ اعتُمد النمط
///    القائم لسجل الحالة المعلّقة ([FileBrainPendingStore]): ملف JSON صغير
///    خارج قاعدة العقل بكتابة ذرية. والمنفصل عنه عمداً: سجل الحالة المعلّقة
///    يُقصّ بالعدد، أما الأثر فلا يُقصّ ولا يُحذف أبداً (دائم).
///  * **لا محتوى.** لا يُخزَّن نص العنصر ولا عنوانه ولا اسمه؛ فالحذف النهائي
///    يبقى نهائياً. يُخزَّن: النوع، والمراجع (المكان+المعرّف الأصلي)،
///    ومعرّفات الهوية المشتركة، ومعرّف الطلب، ووقت الحذف.
///  * **تكرار الطلب لا ينشئ أثراً ثانياً.** كل طلب يتقاطع مع أثر موجود (بمرجع
///    أو معرّف هوية مشتركة أو معرّف طلب) يُدمج فيه ويستكمل مراجعه/معرّفاته؛
///    والأقدم يحكم (يبقى `tombstoneId` و`requestId` و`deletedAt`).
///  * **الفشل مغلق.** ملف تالف أو سجل غير مقروء يرمي
///    [BrainDeletionStoreException]، ولا يُعدّ «غير محذوف» بصمت.
///
/// **ما لا يفعله (مهمة B128):** لا يحذف مشتقات ولا سجلات ولا مراجع معلّقة،
/// ولا يمنع إنشاء عنصر **جديد** بالمحتوى نفسه (معرّف جديد = عنصر جديد؛ والتشابه
/// النصي ليس هوية).

/// أقصى طول لمعرّف الطلب.
const int brainDeletionMaxRequestIdLength = 128;

/// أثر حذف نهائي واحد.
class BrainDeletionTombstone {
  const BrainDeletionTombstone({
    required this.tombstoneId,
    required this.kind,
    required this.refs,
    required this.sharedIds,
    required this.requestId,
    required this.deletedAt,
  });

  final String tombstoneId;
  final BrainItemKind kind;

  /// نسخ المحذوف بمعرّفها الأصلي (هاتف و/أو خادم).
  final List<BrainStoreRef> refs;

  /// معرّفات الهوية المشتركة المرتبطة بالمحذوف (عادةً واحد أو لا شيء).
  final List<String> sharedIds;

  /// معرّف الطلب الأول (يُرسل للخادم ليُسجَّل معه).
  final String requestId;
  final DateTime deletedAt;

  /// هل يغطّي الأثر هذه النسخة؟
  bool coversRef(BrainStoreRef ref) =>
      ref.kind == kind && refs.any((r) => r == ref);

  bool coversSharedId(String sharedId) => sharedIds.contains(sharedId);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'tombstoneId': tombstoneId,
        'kind': kind.name,
        'refs': [
          for (final r in refs)
            <String, dynamic>{'store': r.location.name, 'id': r.originalId},
        ],
        'sharedIds': sharedIds,
        'requestId': requestId,
        'deletedAt': formatBrainTimestamp(deletedAt),
      };

  /// يقرأ أثراً مخزَّناً؛ أي حقل غير سليم يعيد null (والمخزن يعدّ ذلك تلفاً).
  static BrainDeletionTombstone? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['tombstoneId'];
    final request = raw['requestId'];
    final at = raw['deletedAt'];
    if (id is! String || id.isEmpty) return null;
    if (request is! String || request.isEmpty) return null;
    if (at is! String) return null;
    BrainDisableKind? kind;
    for (final k in BrainDisableKind.values) {
      if (k.name == raw['kind']) kind = k;
    }
    if (kind == null) return null;
    final rawRefs = raw['refs'];
    final rawShared = raw['sharedIds'];
    if (rawRefs is! List || rawRefs.isEmpty || rawShared is! List) return null;
    try {
      final refs = <BrainStoreRef>[];
      for (final r in rawRefs) {
        if (r is! Map) return null;
        final itemId = r['id'];
        if (itemId is! String || itemId.isEmpty) return null;
        if (r['store'] == BrainStoreLocation.server.name) {
          final n = int.tryParse(itemId);
          if (n == null) return null;
          refs.add(BrainStoreRef.server(kind, n));
        } else if (r['store'] == BrainStoreLocation.phone.name) {
          refs.add(BrainStoreRef.phone(kind, itemId));
        } else {
          return null;
        }
      }
      final shared = <String>[];
      for (final s in rawShared) {
        if (s is! String || s.isEmpty) return null;
        shared.add(s);
      }
      return BrainDeletionTombstone(
        tombstoneId: id,
        kind: kind,
        refs: List.unmodifiable(refs),
        sharedIds: List.unmodifiable(shared),
        requestId: request,
        deletedAt: parseBrainTimestamp(at),
      );
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }
}

/// فشل في قراءة/كتابة ملف الأثر (لا يُبتلع).
class BrainDeletionStoreException implements Exception {
  BrainDeletionStoreException(this.message);
  final String message;
  @override
  String toString() => 'BrainDeletionStoreException: $message';
}

/// العنصر محذوف نهائياً؛ رُفضت العملية قبل أي كتابة. [message] بالعربية.
class BrainItemDeletedException implements Exception {
  BrainItemDeletedException(this.tombstone)
      : message = 'هذا العنصر حُذف نهائياً ولا يمكن إعادته أو إعادة ربطه.';
  final BrainDeletionTombstone tombstone;
  final String message;
  @override
  String toString() => 'BrainItemDeletedException(${tombstone.tombstoneId})';
}

/// تخزين قائمة الآثار. واجهة صغيرة عمداً كواجهة [BrainPendingStore].
abstract class BrainDeletionTombstoneStore {
  /// كل الآثار. الملف غير الموجود = قائمة فارغة، والتالف يرمي
  /// [BrainDeletionStoreException] ولا يُستبدل صامتاً.
  Future<List<BrainDeletionTombstone>> readAll();

  /// يستبدل المحتوى كاملاً.
  Future<void> writeAll(List<BrainDeletionTombstone> items);
}

class InMemoryBrainDeletionTombstoneStore
    implements BrainDeletionTombstoneStore {
  InMemoryBrainDeletionTombstoneStore([List<BrainDeletionTombstone>? initial])
      : _items = List<BrainDeletionTombstone>.of(initial ?? const []);
  List<BrainDeletionTombstone> _items;

  @override
  Future<List<BrainDeletionTombstone>> readAll() async =>
      List<BrainDeletionTombstone>.unmodifiable(_items);

  @override
  Future<void> writeAll(List<BrainDeletionTombstone> items) async {
    _items = List<BrainDeletionTombstone>.of(items);
  }
}

/// `<application support dir>/brain_deletion_tombstones.json` (خارج قاعدة
/// العقل). كتابة عبر ملف مؤقت ثم إعادة تسمية كي لا يبقى ملف نصف مكتوب.
class FileBrainDeletionTombstoneStore implements BrainDeletionTombstoneStore {
  FileBrainDeletionTombstoneStore({Future<Directory> Function()? baseDirectory})
      : _baseDirectory = baseDirectory ?? getApplicationSupportDirectory;

  static const String fileName = 'brain_deletion_tombstones.json';
  static const int formatVersion = 1;
  final Future<Directory> Function() _baseDirectory;

  Future<File> _file() async =>
      File('${(await _baseDirectory()).path}${Platform.pathSeparator}$fileName');

  @override
  Future<List<BrainDeletionTombstone>> readAll() async {
    final f = await _file();
    if (!await f.exists()) return const [];
    final Object? decoded;
    try {
      decoded = jsonDecode(await f.readAsString());
    } on FormatException catch (e) {
      throw BrainDeletionStoreException('corrupt tombstone file: ${e.message}');
    }
    if (decoded is! Map ||
        decoded['version'] != formatVersion ||
        decoded['items'] is! List) {
      throw BrainDeletionStoreException('unrecognized tombstone file format');
    }
    final out = <BrainDeletionTombstone>[];
    for (final raw in decoded['items'] as List) {
      final t = BrainDeletionTombstone.fromJson(raw);
      // سجل غير مقروء لا يُتجاهل: فقدانه يعني السماح بعودة عنصر محذوف.
      if (t == null) {
        throw BrainDeletionStoreException('unreadable tombstone record');
      }
      out.add(t);
    }
    return out;
  }

  @override
  Future<void> writeAll(List<BrainDeletionTombstone> items) async {
    final f = await _file();
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    final body = jsonEncode(<String, dynamic>{
      'version': formatVersion,
      'items': [for (final t in items) t.toJson()],
    });
    try {
      await tmp.writeAsString(body, flush: true);
      await tmp.rename(f.path);
    } on FileSystemException catch (e) {
      throw BrainDeletionStoreException(
          'cannot write tombstone file: ${e.message}');
    }
  }
}

/// نتيجة تسجيل طلب حذف.
class BrainTombstoneRegistration {
  const BrainTombstoneRegistration(this.tombstone, {required this.created});
  final BrainDeletionTombstone tombstone;

  /// true: أثر جديد؛ false: الطلب مكرّر (دُمج في أثر موجود).
  final bool created;
}

/// يسجّل الآثار ويجيب «هل هذا محذوف؟». لا يوجد فيه حذف لأثر ولا تعديل لما
/// سُجّل (الدمج يضيف مراجع ومعرّفات فقط).
class BrainDeletionTombstoneLog {
  BrainDeletionTombstoneLog({
    required BrainDeletionTombstoneStore store,
    DateTime Function()? clock,
  })  : _store = store,
        _clock = clock ?? (() => DateTime.now().toUtc());

  final BrainDeletionTombstoneStore _store;
  final DateTime Function() _clock;

  Future<void> _tail = Future<void>.value();

  /// قراءة-تعديل-كتابة متسلسلة: طلبان متزامنان لا يُنتجان أثرين.
  Future<T> _locked<T>(Future<T> Function() body) {
    final prev = _tail;
    final done = Completer<void>();
    _tail = done.future;
    return prev.then((_) => body()).whenComplete(done.complete);
  }

  /// يسجّل حذفاً نهائياً. [refs] نسخ العنصر (واحدة على الأقل، كلها من [kind])،
  /// و[sharedId] هويته المشتركة إن كان مربوطاً، و[requestId] معرّف الطلب (إن
  /// أُعيد الطلب بالمعرّف نفسه فهو المكرّر نفسه).
  ///
  /// أي أثر من النوع نفسه يتقاطع مع [refs] أو [sharedId] أو [requestId] يُدمج
  /// الطلب فيه. وإن جسّر الطلب أثرين (مرجع من الأول ومعرّف هوية من الثاني)
  /// صارا أثراً واحداً: الأقدم.
  Future<BrainTombstoneRegistration> register({
    required BrainItemKind kind,
    required List<BrainStoreRef> refs,
    String? sharedId,
    String? requestId,
  }) {
    if (refs.isEmpty) {
      throw ArgumentError.value(refs, 'refs', 'at least one ref is required');
    }
    for (final r in refs) {
      if (r.kind != kind) {
        throw ArgumentError.value(r, 'refs', 'ref kind must equal kind');
      }
    }
    final cleanShared = sharedId?.trim();
    if (cleanShared != null &&
        (cleanShared.isEmpty || cleanShared.length > brainIdentityMaxIdLength)) {
      throw ArgumentError.value(sharedId, 'sharedId', 'invalid');
    }
    final cleanRequest = requestId?.trim();
    if (cleanRequest != null &&
        (cleanRequest.isEmpty ||
            cleanRequest.length > brainDeletionMaxRequestIdLength)) {
      throw ArgumentError.value(requestId, 'requestId', 'invalid');
    }
    return _locked(() async {
      final all = await _store.readAll();
      final keys = {for (final r in refs) r.key};
      bool overlaps(BrainDeletionTombstone t) =>
          t.kind == kind &&
          (t.refs.any((r) => keys.contains(r.key)) ||
              (cleanShared != null && t.sharedIds.contains(cleanShared)) ||
              (cleanRequest != null && t.requestId == cleanRequest));
      final hits = all.where(overlaps).toList();

      if (hits.isEmpty) {
        final now = _clock();
        final id = 'tb-${now.microsecondsSinceEpoch}-${all.length}';
        final created = BrainDeletionTombstone(
          tombstoneId: id,
          kind: kind,
          refs: List.unmodifiable(_dedupe(refs)),
          sharedIds: List.unmodifiable([if (cleanShared != null) cleanShared]),
          requestId: cleanRequest ?? id,
          deletedAt: now,
        );
        await _store.writeAll([...all, created]);
        return BrainTombstoneRegistration(created, created: true);
      }

      final base = hits.first;
      final mergedRefs = _dedupe([
        ...base.refs,
        for (final h in hits.skip(1)) ...h.refs,
        ...refs,
      ]);
      final mergedShared = <String>{
        ...base.sharedIds,
        for (final h in hits.skip(1)) ...h.sharedIds,
        if (cleanShared != null) cleanShared,
      }.toList();
      final merged = BrainDeletionTombstone(
        tombstoneId: base.tombstoneId,
        kind: kind,
        refs: List.unmodifiable(mergedRefs),
        sharedIds: List.unmodifiable(mergedShared),
        requestId: base.requestId,
        deletedAt: base.deletedAt,
      );
      final changed = hits.length > 1 ||
          mergedRefs.length != base.refs.length ||
          mergedShared.length != base.sharedIds.length;
      if (changed) {
        final dropped = {for (final h in hits.skip(1)) h.tombstoneId};
        await _store.writeAll([
          for (final t in all)
            if (t.tombstoneId == base.tombstoneId)
              merged
            else if (!dropped.contains(t.tombstoneId))
              t,
        ]);
      }
      return BrainTombstoneRegistration(merged, created: false);
    });
  }

  /// يدمج علامات **مستوردة** من نسخة احتياطية (B129) في السجل الدائم، دفعة
  /// واحدة بقراءة-تعديل-كتابة واحدة. القاعدة نفسها قاعدة [register]:
  ///  * علامة تتقاطع مع موجودة (بمرجع أو معرّف هوية مشتركة أو معرّف طلب أو
  ///    معرّف أثر) تُدمج فيها: تُضاف المراجع والمعرّفات، **والأقدم يحكم**
  ///    (`tombstoneId` و`requestId` و`deletedAt` للأقدم)؛
  ///  * علامة تجسّر أثرين تجعلهما أثراً واحداً؛
  ///  * غير ذلك تُضاف كما هي بوقت حذفها الأصلي (لا يُستبدل بوقت الاستعادة).
  /// لا حذف لأي أثر ولا تقليل لمراجعه؛ والتكرار لا يغيّر شيئاً (تعيد 0).
  ///
  /// تعيد عدد الآثار التي أُضيفت أو تغيّرت. تكتب الملف فقط إن تغيّر شيء، وإن
  /// فشلت القراءة/الكتابة ترمي [BrainDeletionStoreException] بلا كتابة جزئية.
  Future<int> mergeImported(Iterable<BrainDeletionTombstone> imported) {
    final incoming = imported.toList(growable: false);
    if (incoming.isEmpty) return Future<int>.value(0);
    return _locked(() async {
      var all = List<BrainDeletionTombstone>.of(await _store.readAll());
      var touched = 0;
      for (final inc in incoming) {
        final keys = {for (final r in inc.refs) r.key};
        bool overlaps(BrainDeletionTombstone t) =>
            t.kind == inc.kind &&
            (t.tombstoneId == inc.tombstoneId ||
                t.requestId == inc.requestId ||
                t.refs.any((r) => keys.contains(r.key)) ||
                t.sharedIds.any(inc.sharedIds.contains));
        final hits = all.where(overlaps).toList();
        if (hits.isEmpty) {
          all = [...all, inc];
          touched++;
          continue;
        }
        // الأقدم يحكم عند التعارض.
        hits.sort((a, b) => a.deletedAt.compareTo(b.deletedAt));
        final base = hits.first.deletedAt.isAfter(inc.deletedAt) &&
                hits.every((h) => h.tombstoneId != inc.tombstoneId)
            ? inc
            : hits.first;
        final mergedRefs = _dedupe([
          ...base.refs,
          for (final h in hits) ...h.refs,
          ...inc.refs,
        ]);
        final mergedShared = <String>{
          ...base.sharedIds,
          for (final h in hits) ...h.sharedIds,
          ...inc.sharedIds,
        }.toList();
        final merged = BrainDeletionTombstone(
          tombstoneId: base.tombstoneId,
          kind: inc.kind,
          refs: List.unmodifiable(mergedRefs),
          sharedIds: List.unmodifiable(mergedShared),
          requestId: base.requestId,
          deletedAt: base.deletedAt,
        );
        final unchanged = hits.length == 1 &&
            identical(base, hits.first) &&
            mergedRefs.length == base.refs.length &&
            mergedShared.length == base.sharedIds.length;
        if (unchanged) continue;
        final dropped = {for (final h in hits) h.tombstoneId};
        var placed = false;
        final next = <BrainDeletionTombstone>[];
        for (final t in all) {
          if (dropped.contains(t.tombstoneId)) {
            if (!placed) {
              next.add(merged);
              placed = true;
            }
          } else {
            next.add(t);
          }
        }
        all = next;
        touched++;
      }
      if (touched > 0) await _store.writeAll(all);
      return touched;
    });
  }

  static List<BrainStoreRef> _dedupe(Iterable<BrainStoreRef> refs) {
    final seen = <String>{};
    return [
      for (final r in refs)
        if (seen.add(r.key)) r,
    ];
  }

  /// كل الآثار كما هي (قراءة فقط).
  Future<List<BrainDeletionTombstone>> all() => _store.readAll();

  /// الأثر الذي يغطي أي من [refs] أو [sharedId] للنوع [kind]، أو null.
  Future<BrainDeletionTombstone?> find(
    BrainItemKind kind, {
    List<BrainStoreRef> refs = const [],
    String? sharedId,
  }) async {
    final cleanShared = sharedId?.trim();
    for (final t in await _store.readAll()) {
      if (t.kind != kind) continue;
      if (refs.any(t.coversRef)) return t;
      if (cleanShared != null && cleanShared.isNotEmpty &&
          t.coversSharedId(cleanShared)) {
        return t;
      }
    }
    return null;
  }

  /// هل أي من النسخ/الهوية محذوف نهائياً؟
  Future<bool> isDeleted(
    BrainItemKind kind, {
    List<BrainStoreRef> refs = const [],
    String? sharedId,
  }) async =>
      await find(kind, refs: refs, sharedId: sharedId) != null;

  /// يرمي [BrainItemDeletedException] إن كان العنصر محذوفاً. للمسارات التي
  /// قد تُنشئ أو تُفعّل أو تربط نسخة: تستدعيه قبل أي كتابة.
  Future<void> assertNotDeleted(
    BrainItemKind kind, {
    List<BrainStoreRef> refs = const [],
    String? sharedId,
  }) async {
    final t = await find(kind, refs: refs, sharedId: sharedId);
    if (t != null) throw BrainItemDeletedException(t);
  }
}

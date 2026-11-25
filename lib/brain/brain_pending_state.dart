import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'brain_item_disabler.dart' show BrainDisableKind;
import 'brain_item_identity.dart';
import 'brain_memory.dart' show formatBrainTimestamp, parseBrainTimestamp;

/// سجل تغييرات الحالة المعلقة عند انقطاع الإنترنت (B127A).
///
/// **ماذا يفعل:** يحفظ *نيّة* تغيير حالة عنصر (تعطيل/تفعيل) لم يُمكن تطبيقها
/// الآن، بمعرّف العنصر الأصلي ومكانه، ليراها التطبيق لاحقاً بعد إعادة
/// التشغيل. تسجيل فقط.
///
/// **ما لا يفعله (حدود هذه المرحلة):**
///  * لا ينفّذ التغيير ولا يعيد المحاولة ولا يتصل بالشبكة (لا محرك مزامنة).
///  * لا يعطّل شاملاً ولا يحذف بنفسه؛ [BrainPendingTarget.purged] (B128A) نيّة
///    حذف نهائي لنسخة الخادم تُسجَّل هنا فقط، ينفّذها المنسّق عند الاتصال.
///  * لا قاعدة ولا جدول ولا ترحيلة: لم يكن للهاتف طابور مؤجل قائم (طابور
///    `deferred_tasks` في الخادم لمهام الوكيل ويحتاج الخادم نفسه)، فاعتُمد
///    نمط [SafSelectionStore] القائم: ملف JSON صغير **خارج** قاعدة العقل.
///  * **الخادم اليوم لا يدعم تغيير الحالة** (B120/B121)، لذا يرفض السجل
///    تسجيل تغيير لنسخة خادم ما لم تُحقن قدرة صريحة؛ فلا تتراكم نوايا لا
///    تُنفَّذ أبداً.
///
/// **منع التكرار:** سجل معلّق واحد لكل نسخة؛ تغيير جديد لنسخة لها سجل معلّق
/// يستبدله (الأحدث يحكم) ويُعلَّم القديم `superseded` ولا يُحذف.

/// الحالة المطلوبة للعنصر. `purged` (B128A) هو طلب حذف نهائي لنسخة الخادم؛
/// يُسجَّل بالآلية نفسها لتُعاد محاولته عند عودة الاتصال، ولا يُنفَّذ هنا.
enum BrainPendingTarget {
  disabled('disabled'),
  active('active'),
  purged('purged');

  const BrainPendingTarget(this.dbValue);
  final String dbValue;

  static BrainPendingTarget? fromDb(Object? v) {
    for (final t in BrainPendingTarget.values) {
      if (t.dbValue == v) return t;
    }
    return null;
  }
}

/// حالة السجل نفسه.
enum BrainPendingStatus {
  pending('pending'),
  applied('applied'),
  failed('failed'),
  superseded('superseded');

  const BrainPendingStatus(this.dbValue);
  final String dbValue;

  static BrainPendingStatus? fromDb(Object? v) {
    for (final s in BrainPendingStatus.values) {
      if (s.dbValue == v) return s;
    }
    return null;
  }
}

/// تغيير حالة معلّق واحد، بالمعرّف الأصلي للنسخة كما هو.
class BrainPendingChange {
  const BrainPendingChange({
    required this.changeId,
    required this.ref,
    required this.target,
    required this.requestedAt,
    this.status = BrainPendingStatus.pending,
    this.attempts = 0,
    this.lastError = '',
  });

  /// معرّف السجل (فريد؛ يمرّره المستدعي أو يُولَّد).
  final String changeId;
  final BrainStoreRef ref;
  final BrainPendingTarget target;
  final DateTime requestedAt;
  final BrainPendingStatus status;
  final int attempts;

  /// آخر خطأ (مقصوص الطول؛ لا يُخزَّن فيه محتوى العنصر).
  final String lastError;

  bool get isPending => status == BrainPendingStatus.pending;

  BrainPendingChange copyWith({
    BrainPendingStatus? status,
    int? attempts,
    String? lastError,
  }) =>
      BrainPendingChange(
        changeId: changeId,
        ref: ref,
        target: target,
        requestedAt: requestedAt,
        status: status ?? this.status,
        attempts: attempts ?? this.attempts,
        lastError: lastError ?? this.lastError,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'changeId': changeId,
        'kind': ref.kind.name,
        'store': ref.location.name,
        'itemId': ref.originalId,
        'target': target.dbValue,
        'requestedAt': formatBrainTimestamp(requestedAt),
        'status': status.dbValue,
        'attempts': attempts,
        'lastError': lastError,
      };

  /// يقرأ سجلاً مخزَّناً؛ أي حقل غير سليم يعيد null (يُتجاهل السجل ولا
  /// يُخمَّن).
  static BrainPendingChange? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['changeId'];
    final itemId = raw['itemId'];
    if (id is! String || id.isEmpty || itemId is! String || itemId.isEmpty) {
      return null;
    }
    BrainDisableKind? kind;
    for (final k in BrainDisableKind.values) {
      if (k.name == raw['kind']) kind = k;
    }
    final target = BrainPendingTarget.fromDb(raw['target']);
    final status = BrainPendingStatus.fromDb(raw['status']);
    final at = raw['requestedAt'];
    if (kind == null || target == null || status == null || at is! String) {
      return null;
    }
    final BrainStoreRef ref;
    try {
      if (raw['store'] == BrainStoreLocation.server.name) {
        final n = int.tryParse(itemId);
        if (n == null) return null;
        ref = BrainStoreRef.server(kind, n);
      } else if (raw['store'] == BrainStoreLocation.phone.name) {
        ref = BrainStoreRef.phone(kind, itemId);
      } else {
        return null;
      }
      return BrainPendingChange(
        changeId: id,
        ref: ref,
        target: target,
        requestedAt: parseBrainTimestamp(at),
        status: status,
        attempts: raw['attempts'] is int ? raw['attempts'] as int : 0,
        lastError: raw['lastError'] is String ? raw['lastError'] as String : '',
      );
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }
}

/// فشل في قراءة/كتابة ملف السجل (لا يُبتلع كي لا يُفقد سجل صامتاً).
class BrainPendingStoreException implements Exception {
  BrainPendingStoreException(this.message);
  final String message;
  @override
  String toString() => 'BrainPendingStoreException: $message';
}

/// تخزين قائمة السجلات. الواجهة صغيرة عمداً؛ التنفيذان أدناه.
abstract class BrainPendingStore {
  /// كل السجلات المخزَّنة (المعلقة وغيرها). الملف غير الموجود = قائمة فارغة.
  /// الملف التالف يرمي [BrainPendingStoreException] ولا يُستبدل صامتاً.
  Future<List<BrainPendingChange>> readAll();

  /// يستبدل المحتوى كاملاً بالقائمة المعطاة.
  Future<void> writeAll(List<BrainPendingChange> changes);
}

class InMemoryBrainPendingStore implements BrainPendingStore {
  InMemoryBrainPendingStore([List<BrainPendingChange>? initial])
      : _items = List<BrainPendingChange>.of(initial ?? const []);
  List<BrainPendingChange> _items;

  @override
  Future<List<BrainPendingChange>> readAll() async =>
      List<BrainPendingChange>.unmodifiable(_items);

  @override
  Future<void> writeAll(List<BrainPendingChange> changes) async {
    _items = List<BrainPendingChange>.of(changes);
  }
}

/// `<application support dir>/brain_pending_state.json` (خارج قاعدة العقل).
/// الكتابة عبر ملف مؤقت ثم إعادة تسمية كي لا يبقى ملف نصف مكتوب.
class FileBrainPendingStore implements BrainPendingStore {
  FileBrainPendingStore({Future<Directory> Function()? baseDirectory})
      : _baseDirectory = baseDirectory ?? getApplicationSupportDirectory;

  static const String fileName = 'brain_pending_state.json';
  static const int formatVersion = 1;
  final Future<Directory> Function() _baseDirectory;

  Future<File> _file() async =>
      File('${(await _baseDirectory()).path}${Platform.pathSeparator}$fileName');

  @override
  Future<List<BrainPendingChange>> readAll() async {
    final f = await _file();
    if (!await f.exists()) return const [];
    final Object? decoded;
    try {
      decoded = jsonDecode(await f.readAsString());
    } on FormatException catch (e) {
      throw BrainPendingStoreException('corrupt pending file: ${e.message}');
    }
    if (decoded is! Map || decoded['version'] != formatVersion || decoded['changes'] is! List) {
      throw BrainPendingStoreException('unrecognized pending file format');
    }
    return [
      for (final raw in decoded['changes'] as List)
        if (BrainPendingChange.fromJson(raw) != null) BrainPendingChange.fromJson(raw)!,
    ];
  }

  @override
  Future<void> writeAll(List<BrainPendingChange> changes) async {
    final f = await _file();
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    final body = jsonEncode(<String, dynamic>{
      'version': formatVersion,
      'changes': [for (final c in changes) c.toJson()],
    });
    try {
      await tmp.writeAsString(body, flush: true);
      await tmp.rename(f.path);
    } on FileSystemException catch (e) {
      throw BrainPendingStoreException('cannot write pending file: ${e.message}');
    }
  }
}

/// لماذا رُفض تسجيل التغيير.
enum BrainPendingRefusal {
  /// المكان لا يدعم تغيير الحالة (الخادم حالياً).
  unsupportedByStore,

  /// عدد المعلّقة بلغ الحد.
  limitReached,

  /// للنسخة طلب حذف نهائي معلّق أو مؤكَّد (B128A): لا تعطيل ولا تفعيل بعده.
  itemDeleted,
}

class BrainPendingRefusedException implements Exception {
  BrainPendingRefusedException(this.refusal, this.message);
  final BrainPendingRefusal refusal;
  final String message;
  @override
  String toString() => 'BrainPendingRefusedException(${refusal.name}): $message';
}

/// يسجّل تغييرات الحالة المعلقة ويدير حالة سجلاتها فقط.
class BrainPendingStateLog {
  BrainPendingStateLog({
    required BrainPendingStore store,
    this.serverSupportsStateChange = false,
    DateTime Function()? clock,
  })  : _store = store,
        _clock = clock ?? (() => DateTime.now().toUtc());

  /// أقصى عدد للسجلات المعلقة معاً.
  static const int maxPending = 200;

  /// أقصى عدد للسجلات المخزَّنة كلها (B127B2): عند تجاوزه تُحذف الأقدم من غير
  /// المعلّقة (التفصيل في `_compact`).
  static const int maxStored = 500;
  static const int maxErrorChars = 200;

  final BrainPendingStore _store;
  final DateTime Function() _clock;

  /// هل يقبل الخادم تغيير الحالة؟ الافتراضي لا (B120/B121)؛ يُفعَّل فقط حين
  /// يوفّر الخادم نقطة فعلية لذلك.
  final bool serverSupportsStateChange;

  /// يسجّل تغييراً معلّقاً. إن وُجد سجل معلّق للنسخة نفسها يُعلَّم
  /// `superseded` ويُحفظ الجديد. الطلب بـ[changeId] موجود يعيد السجل
  /// الموجود كما هو (تكرار الطلب نفسه لا ينتج سجلاً ثانياً).
  Future<BrainPendingChange> record(
    BrainStoreRef ref,
    BrainPendingTarget target, {
    String? changeId,
  }) async {
    if (ref.isServer && !serverSupportsStateChange) {
      throw BrainPendingRefusedException(BrainPendingRefusal.unsupportedByStore,
          'the server does not support state changes yet');
    }
    final all = await _store.readAll();
    // B128A: الحذف النهائي لا يُستبدل بتعطيل/تفعيل لاحق؛ فلا تُلغي حالة
    // أحدث طلب حذف معلّقاً ولا يُعاد تفعيل محذوف. الحذف الفاشل لا يمنع إعادة
    // الطلب.
    if (target != BrainPendingTarget.purged &&
        all.any((c) =>
            c.ref == ref &&
            c.target == BrainPendingTarget.purged &&
            (c.status == BrainPendingStatus.pending ||
                c.status == BrainPendingStatus.applied))) {
      throw BrainPendingRefusedException(BrainPendingRefusal.itemDeleted,
          'the item has a permanent deletion request');
    }
    if (changeId != null) {
      for (final c in all) {
        if (c.changeId == changeId) return c;
      }
    }
    final pendingCount = all.where((c) => c.isPending).length;
    final replaced = all.any((c) => c.isPending && c.ref == ref);
    if (!replaced && pendingCount >= maxPending) {
      throw BrainPendingRefusedException(
          BrainPendingRefusal.limitReached, 'too many pending changes');
    }
    final now = _clock();
    final created = BrainPendingChange(
      changeId: changeId ?? 'pc-${now.microsecondsSinceEpoch}-${all.length}',
      ref: ref,
      target: target,
      requestedAt: now,
    );
    final next = <BrainPendingChange>[
      for (final c in all)
        if (c.isPending && c.ref == ref)
          c.copyWith(status: BrainPendingStatus.superseded)
        else
          c,
      created,
    ];
    await _store.writeAll(_compact(next));
    return created;
  }

  /// كل السجلات المخزَّنة (المعلقة والمطبّقة والفاشلة والمستبدَلة)، كما هي.
  Future<List<BrainPendingChange>> all() => _store.readAll();

  /// يقصّ غير المعلّق حين يتجاوز العدد [maxStored] ليبقى الحد صارماً: يُحذف
  /// أولاً الأقدم من السجلات التي سُبقت بأحدث منها لنسختها، ثم الأقدم من
  /// أحدث سجل لنسخة (آخر حالة معروفة لنسخة قديمة جداً). المعلّق لا يُمسّ.
  List<BrainPendingChange> _compact(List<BrainPendingChange> items) {
    if (items.length <= maxStored) return items;
    final newest = <String, BrainPendingChange>{};
    for (final c in items) {
      final cur = newest[c.ref.key];
      if (cur == null || c.requestedAt.isAfter(cur.requestedAt)) {
        newest[c.ref.key] = c;
      }
    }
    final newestIds = {for (final c in newest.values) c.changeId};
    int byTime(BrainPendingChange a, BrainPendingChange b) =>
        a.requestedAt.compareTo(b.requestedAt);
    final older = items
        .where((c) => !c.isPending && !newestIds.contains(c.changeId))
        .toList()
      ..sort(byTime);
    final latest = items
        .where((c) => !c.isPending && newestIds.contains(c.changeId))
        .toList()
      ..sort(byTime);
    final drop = <String>{
      for (final c in [...older, ...latest].take(items.length - maxStored))
        c.changeId
    };
    return [
      for (final c in items)
        if (!drop.contains(c.changeId)) c
    ];
  }

  /// السجلات المعلقة فقط، الأقدم أولاً.
  Future<List<BrainPendingChange>> pending() async {
    final all = await _store.readAll();
    final out = all.where((c) => c.isPending).toList()
      ..sort((a, b) {
        final c = a.requestedAt.compareTo(b.requestedAt);
        return c != 0 ? c : a.changeId.compareTo(b.changeId);
      });
    return List<BrainPendingChange>.unmodifiable(out);
  }

  /// المعلّق الحالي لنسخة معيّنة، أو null.
  Future<BrainPendingChange?> pendingFor(BrainStoreRef ref) async {
    for (final c in await pending()) {
      if (c.ref == ref) return c;
    }
    return null;
  }

  /// يعلّم السجل `applied` بعد أن يطبّقه من يملك التنفيذ (لا ينفّذ هو شيئاً).
  Future<void> markApplied(String changeId) =>
      _resolve(changeId, BrainPendingStatus.applied, null);

  /// يعلّم السجل `failed` مع نص خطأ مقصوص، ويزيد عدد المحاولات.
  Future<void> markFailed(String changeId, String error) =>
      _resolve(changeId, BrainPendingStatus.failed, error);

  Future<void> _resolve(
      String changeId, BrainPendingStatus status, String? error) async {
    final all = await _store.readAll();
    var found = false;
    final next = <BrainPendingChange>[
      for (final c in all)
        if (c.changeId == changeId && c.isPending)
          () {
            found = true;
            final msg = error == null
                ? ''
                : (error.length > maxErrorChars
                    ? error.substring(0, maxErrorChars)
                    : error);
            return c.copyWith(
                status: status, attempts: c.attempts + 1, lastError: msg);
          }()
        else
          c,
    ];
    if (found) await _store.writeAll(_compact(next));
  }
}

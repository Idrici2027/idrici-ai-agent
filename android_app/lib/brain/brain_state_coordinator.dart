import 'dart:async';

import 'brain_deletion_tombstones.dart';
import 'brain_disable.dart' show BrainItemActivity;
import 'brain_item_disabler.dart';
import 'brain_item_identity.dart';
import 'brain_pending_state.dart';
import 'experience_exceptions.dart';
import 'knowledge_exceptions.dart';
import 'memory_exceptions.dart';
import 'skill_exceptions.dart';

/// منسّق حالة العناصر (تعطيل وإعادة تفعيل) بين الهاتف والخادم (B127B1/B127B2).
///
/// **ماذا يفعل:**
///  * **التعطيل:** الهاتف فوراً ثم الخادم (B127B1).
///  * **إعادة التفعيل (B127B2):** الخادم أولاً ثم الهاتف؛ العكس عن التعطيل
///    عمداً كي لا يُفعَّل شيء على الهاتف قبل أن يُعرف أن نسخة الخادم ليست
///    محذوفة نهائياً.
///  * كل تغيير للخادم يُسجَّل أولاً في [BrainPendingStateLog] الموجود، وهذا
///    **يستبدل أي سجل معلّق أقدم** للنسخة نفسها، فلا تُرسَل حالة قديمة
///    فوق أحدث. عند انقطاع الاتصال يبقى السجل معلّقاً، و[flushPending] يعيد
///    إرساله عند عودة الاتصال (الأقدم أولاً، والرد الأحدث لا يُلغى).
///  * كل العمليات تمرّ عبر قفل واحد متسلسل، فلا تتداخل إعادة إرسال معلّقة مع
///    طلب جديد.
///
/// **النجاح الكامل:** لا تعيد الدالة [BrainStateOutcome.serverApplied] إلا بعد
/// تأكيد الهاتف (قراءة حالة الصف بعد الكتابة) وتأكيد الخادم (ردّ ناجح).
/// الانقطاع يعطي [BrainStateOutcome.serverPending] (ليس نجاحاً كاملاً).
///
/// **العنصر المحذوف نهائياً:** لا يُعاد تفعيله. نسخة الهاتف المفقودة، أو ردّ
/// الخادم بأن العنصر محذوف، يرميان [BrainStateSyncException] بسبب
/// [BrainStateFailure.itemDeleted]، ولا يُنشأ شيء ولا يُسجَّل معلّقاً.
///
/// **الحذف النهائي لنسخة الخادم (B128A):** [requestServerPurge] يسجّل النيّة
/// في السجل نفسه بهدف `purged` ويرسلها عبر المنسّق نفسه (وإعادة الإرسال عند
/// عودة الاتصال هي [flushPending] نفسها). خلافاً للتعطيل، ردّ «العنصر غير
/// موجود/محذوف» على الحذف **نجاح** (الحذف المكرر آمن). وإن مُرّر سجل الآثار
/// ([BrainDeletionTombstoneLog]) فلا تعطيل ولا تفعيل لعنصر محذوف نهائياً،
/// والمعلّق من هذا النوع لعنصر صار محذوفاً يُعلَّم `failed` ولا يُرسل.
///
/// **ما لا يفعله:** لا قاعدة ولا جدول ولا محرك مزامنة (السجل JSON الموجود)،
/// ولا حذف للمشتقات والسجلات (مهمة B128).
abstract class BrainServerStateSender {
  /// يعطّل نسخة الخادم. [requestedAt] وقت نيّة المستخدم (لا وقت الإرسال).
  Future<void> disable(BrainStoreRef ref, {required DateTime requestedAt});

  /// يعيد تفعيل نسخة الخادم (B127B2).
  Future<void> enable(BrainStoreRef ref, {required DateTime requestedAt});

  /// يحذف نسخة الخادم نهائياً (B128A). [requestId] و[sharedId] اختياريان
  /// ويُسجَّلان مع أثر الحذف على الخادم. الحذف المكرر يجب ألا يفشل.
  ///
  /// B128A2: يعيد **نتيجة الخادم الفعلية** ([BrainServerPurgeResult])؛ ردّ
  /// ناجح بلا `verified` لا يُعدّ حذفاً مؤكَّداً.
  Future<BrainServerPurgeResult> purge(BrainStoreRef ref,
      {String? requestId, String? sharedId});

  /// هل الخطأ [error] انقطاع اتصال (لا رفضاً من الخادم)؟
  bool isOffline(Object error);

  /// هل ردّ الخادم يعني أن العنصر محذوف نهائياً؟
  bool isGone(Object error);
}

/// ردّ الخادم على حذف نهائي (B128A1): `verified` يعني أن الخادم تحقق من اختفاء
/// الصف ومشتقاته داخل معاملة الحذف؛ `alreadyDeleted` أن الطلب مكرّر.
class BrainServerPurgeResult {
  const BrainServerPurgeResult(
      {required this.verified, this.alreadyDeleted = false});
  final bool verified;
  final bool alreadyDeleted;
}

/// الخادم ردّ بنجاح لكنه لم يؤكّد التحقق من الحذف: لا يُعلن الحذف نهائياً.
class BrainPurgeUnverifiedException implements Exception {
  @override
  String toString() => 'BrainPurgeUnverifiedException: server did not verify';
}

/// تقرير طلب حذف الخادم: النتيجة المعلنة + ردّ الخادم الفعلي إن وُجد.
class BrainServerPurgeReport {
  const BrainServerPurgeReport(this.outcome, [this.result]);
  final BrainStateOutcome outcome;

  /// ردّ الخادم في هذه المحاولة؛ null إن كان معلّقاً (انقطاع)، أو سبق تأكيده،
  /// أو ردّ الخادم بأن العنصر غير موجود (محذوف من قبل).
  final BrainServerPurgeResult? result;
}

/// نتيجة طلب تغيير الحالة.
enum BrainStateOutcome {
  /// نُفّذ على الهاتف فقط (لا نسخة خادم مطلوبة).
  phoneOnly,

  /// أُكِّد على الهاتف والخادم معاً: النجاح الكامل الوحيد.
  serverApplied,

  /// الهاتف مؤكَّد والخادم منقطع: سُجّلت العملية معلّقة.
  serverPending,
}

/// سبب فشل التغيير.
enum BrainStateFailure {
  /// العنصر محذوف نهائياً (على الهاتف أو الخادم): لا إعادة تفعيل.
  itemDeleted,

  /// رفض الخادم الطلب أو لم يؤكّده.
  serverRejected,
}

class BrainStateSyncException implements Exception {
  BrainStateSyncException(this.failure,
      {this.phoneApplied = false, this.serverApplied = false, this.cause});
  final BrainStateFailure failure;

  /// هل غُيّرت نسخة الهاتف قبل الفشل؟ (الواجهة تذكرها للمستخدم.)
  final bool phoneApplied;

  /// هل أكّد الخادم التغيير قبل الفشل؟
  final bool serverApplied;
  final Object? cause;
  @override
  String toString() =>
      'BrainStateSyncException(${failure.name}, phoneApplied: $phoneApplied, '
      'serverApplied: $serverApplied)';
}

/// آخر حالة معروفة لنسخة خادم من السجل (B127B2).
class BrainServerItemState {
  const BrainServerItemState(this.target, {required this.isPending});

  /// الحالة المطلوبة/المؤكَّدة آخر مرة.
  final BrainPendingTarget target;

  /// true: لم يؤكّدها الخادم بعد (بانتظار عودة الاتصال).
  final bool isPending;
}

class BrainStateCoordinator {
  BrainStateCoordinator({
    required BrainItemDisabler disabler,
    required BrainPendingStateLog log,
    required BrainServerStateSender server,
    BrainDeletionTombstoneLog? tombstones,
  })  : _disabler = disabler,
        _log = log,
        _server = server,
        _tombstones = tombstones;

  final BrainItemDisabler _disabler;
  final BrainPendingStateLog _log;
  final BrainServerStateSender _server;

  /// سجل آثار الحذف النهائي (B128A)؛ null = لا فحص (السلوك السابق).
  final BrainDeletionTombstoneLog? _tombstones;

  Future<void> _tail = Future<void>.value();

  /// أنواع يملك الخادم لها نقطة حالة (المعرفة ليست على الخادم).
  static const Set<BrainDisableKind> serverKinds = {
    BrainDisableKind.memory,
    BrainDisableKind.experience,
    BrainDisableKind.skill,
  };

  /// يعطّل العنصر: الهاتف فوراً ثم الخادم. [phoneId] نسخة الهاتف و[serverId]
  /// نسخة الخادم؛ واحد منهما على الأقل.
  Future<BrainStateOutcome> disable(
    BrainDisableKind kind, {
    String? phoneId,
    int? serverId,
  }) =>
      _change(kind, BrainPendingTarget.disabled,
          phoneId: phoneId, serverId: serverId);

  /// يعيد تفعيل العنصر (B127B2): الخادم أولاً ثم الهاتف. يُرفض العنصر المحذوف
  /// نهائياً.
  Future<BrainStateOutcome> enable(
    BrainDisableKind kind, {
    String? phoneId,
    int? serverId,
  }) =>
      _change(kind, BrainPendingTarget.active,
          phoneId: phoneId, serverId: serverId);

  Future<BrainStateOutcome> _change(
    BrainDisableKind kind,
    BrainPendingTarget target, {
    String? phoneId,
    int? serverId,
  }) {
    if (phoneId == null && serverId == null) {
      throw ArgumentError('phoneId or serverId is required');
    }
    if (serverId != null && !serverKinds.contains(kind)) {
      throw BrainPendingRefusedException(BrainPendingRefusal.unsupportedByStore,
          'the server has no state endpoint for ${kind.name}');
    }
    return _locked(() async {
      // B128A: العنصر المحذوف نهائياً لا يُعطَّل ولا يُفعَّل ولا يُسجَّل له
      // معلّق؛ يُرفض قبل أي كتابة.
      if (await _isDeleted(kind, phoneId, serverId)) {
        throw BrainStateSyncException(BrainStateFailure.itemDeleted);
      }
      if (target == BrainPendingTarget.disabled) {
        if (phoneId != null) await _applyPhone(kind, phoneId, target);
        if (serverId == null) return BrainStateOutcome.phoneOnly;
        return _sendServer(kind, serverId, target,
            phoneApplied: phoneId != null);
      }
      // إعادة التفعيل: لا شيء يُفعَّل قبل التحقق من أن النسخ غير محذوفة.
      if (phoneId != null && !await _disabler.exists(kind, phoneId)) {
        throw BrainStateSyncException(BrainStateFailure.itemDeleted);
      }
      if (serverId == null) {
        await _applyPhone(kind, phoneId!, target);
        return BrainStateOutcome.phoneOnly;
      }
      final out = await _sendServer(kind, serverId, target, phoneApplied: false);
      if (phoneId != null) {
        try {
          await _applyPhone(kind, phoneId, target);
        } on BrainStateSyncException catch (e) {
          throw BrainStateSyncException(e.failure,
              serverApplied: out == BrainStateOutcome.serverApplied,
              cause: e.cause);
        }
      }
      return out;
    });
  }

  /// يكتب حالة الهاتف ثم يقرأها للتأكيد؛ أي اختلاف يُعدّ فشلاً.
  Future<void> _applyPhone(
      BrainDisableKind kind, String id, BrainPendingTarget target) async {
    final want = target == BrainPendingTarget.disabled
        ? BrainItemActivity.disabled
        : BrainItemActivity.active;
    final BrainItemActivity got;
    try {
      got = target == BrainPendingTarget.disabled
          ? await _disabler.disable(kind, id)
          : await _disabler.enable(kind, id);
    } catch (e) {
      if (_isMissing(e)) {
        throw BrainStateSyncException(BrainStateFailure.itemDeleted, cause: e);
      }
      rethrow;
    }
    if (got != want) {
      throw StateError('phone state not confirmed for ${kind.name}');
    }
  }

  static bool _isMissing(Object e) =>
      e is MemoryNotFoundException ||
      e is KnowledgeNotFoundException ||
      e is ExperienceNotFoundException ||
      e is SkillNotFoundException;

  /// يسجّل النيّة (فتستبدل أي معلّق أقدم للنسخة نفسها) ثم يرسلها ويؤكّدها.
  Future<BrainStateOutcome> _sendServer(
    BrainDisableKind kind,
    int serverId,
    BrainPendingTarget target, {
    required bool phoneApplied,
  }) async {
    final ref = BrainStoreRef.server(kind, serverId);
    final intent = await _log.record(ref, target);
    try {
      await _dispatch(intent);
      await _log.markApplied(intent.changeId);
      return BrainStateOutcome.serverApplied;
    } catch (e) {
      if (_server.isOffline(e)) return BrainStateOutcome.serverPending;
      final gone = _server.isGone(e);
      await _log.markFailed(
          intent.changeId, gone ? 'deleted' : e.runtimeType.toString());
      throw BrainStateSyncException(
          gone ? BrainStateFailure.itemDeleted : BrainStateFailure.serverRejected,
          phoneApplied: phoneApplied,
          cause: e);
    }
  }

  Future<bool> _isDeleted(
      BrainDisableKind kind, String? phoneId, int? serverId) async {
    final t = _tombstones;
    if (t == null) return false;
    return t.isDeleted(kind, refs: [
      if (phoneId != null) BrainStoreRef.phone(kind, phoneId),
      if (serverId != null) BrainStoreRef.server(kind, serverId),
    ]);
  }

  Future<BrainServerPurgeResult?> _dispatch(BrainPendingChange c) async {
    switch (c.target) {
      case BrainPendingTarget.disabled:
        await _server.disable(c.ref, requestedAt: c.requestedAt);
        return null;
      case BrainPendingTarget.active:
        await _server.enable(c.ref, requestedAt: c.requestedAt);
        return null;
      case BrainPendingTarget.purged:
        // معرّف الطلب والهوية المشتركة من الأثر المخزَّن (يصمدان لإعادة
        // التشغيل بين التسجيل والإرسال).
        final t = await _tombstones?.find(c.ref.kind, refs: [c.ref]);
        final r = await _server.purge(c.ref,
            requestId: t?.requestId,
            sharedId: (t != null && t.sharedIds.isNotEmpty)
                ? t.sharedIds.first
                : null);
        // B128A2: لا تأكيد بلا `verified` من الخادم نفسه.
        if (!r.verified) throw BrainPurgeUnverifiedException();
        return r;
    }
  }

  /// يطلب حذف نسخة الخادم نهائياً (B128A): يسجّل النيّة بهدف `purged` ثم
  /// يرسلها. **تكرار الطلب آمن:** إن أُكِّد حذف سابق فلا إرسال؛ وإن كان معلّقاً
  /// أُعيد إرساله هو نفسه (لا سجل ثانٍ)؛ وإن فشل سابقاً (رفض الخادم) سُجّلت
  /// محاولة جديدة. الانقطاع يبقيه معلّقاً (`serverPending`)، وردّ «غير موجود/
  /// محذوف» نجاح. [phoneDeleted] لتقرير الواجهة بما حُذف فعلاً قبل الفشل.
  Future<BrainStateOutcome> requestServerPurge(
    BrainDisableKind kind,
    int serverId, {
    bool phoneDeleted = false,
  }) async =>
      (await requestServerPurgeReport(kind, serverId,
              phoneDeleted: phoneDeleted))
          .outcome;

  /// مثل [requestServerPurge] لكنه يعيد معها ردّ الخادم الفعلي (B128A2).
  /// التأكيد لا يتم إلا إذا أعاد الخادم `verified: true`؛ وإلا يُعلَّم السجل
  /// `failed` ويُرمى [BrainStateSyncException] (والعنصر لا يُعدّ محذوفاً).
  Future<BrainServerPurgeReport> requestServerPurgeReport(
    BrainDisableKind kind,
    int serverId, {
    bool phoneDeleted = false,
  }) {
    if (!serverKinds.contains(kind)) {
      throw BrainPendingRefusedException(BrainPendingRefusal.unsupportedByStore,
          'the server has no delete endpoint for ${kind.name}');
    }
    return _locked(() async {
      final ref = BrainStoreRef.server(kind, serverId);
      final history = [
        for (final c in await _log.all())
          if (c.ref == ref && c.target == BrainPendingTarget.purged) c,
      ];
      if (history.any((c) => c.status == BrainPendingStatus.applied)) {
        return const BrainServerPurgeReport(BrainStateOutcome.serverApplied);
      }
      BrainPendingChange? intent;
      for (final c in history) {
        if (c.isPending) intent = c;
      }
      intent ??= await _log.record(ref, BrainPendingTarget.purged,
          changeId: 'purge-${kind.name}-${ref.key}-${history.length}');
      try {
        final result = await _dispatch(intent);
        await _log.markApplied(intent.changeId);
        return BrainServerPurgeReport(BrainStateOutcome.serverApplied, result);
      } catch (e) {
        if (_server.isOffline(e)) {
          return const BrainServerPurgeReport(BrainStateOutcome.serverPending);
        }
        if (_server.isGone(e)) {
          await _log.markApplied(intent.changeId);
          return const BrainServerPurgeReport(BrainStateOutcome.serverApplied);
        }
        await _log.markFailed(intent.changeId, e.runtimeType.toString());
        throw BrainStateSyncException(BrainStateFailure.serverRejected,
            phoneApplied: phoneDeleted, cause: e);
      }
    });
  }

  /// يعيد إرسال تغييرات الخادم المعلّقة (تعطيل وإعادة تفعيل) الأقدم أولاً.
  /// عند أول انقطاع يتوقف وتبقى البقية معلّقة. قبل كل إرسال يتأكد أن السجل ما
  /// زال هو المعلّق الحالي للنسخة (لا يُرسل سجل استُبدل بأحدث). يعلّم
  /// المحذوف/المرفوض `failed` ولا يعيده. يعيد عدد ما أكّده الخادم.
  Future<int> flushPending() => _locked(() async {
        var applied = 0;
        for (final c in await _log.pending()) {
          if (!c.ref.isServer) continue;
          final current = await _log.pendingFor(c.ref);
          if (current == null || current.changeId != c.changeId) continue;
          // B128A: تعطيل/تفعيل معلّق لعنصر صار محذوفاً نهائياً لا يُرسل.
          if (c.target != BrainPendingTarget.purged &&
              await _isDeleted(c.ref.kind, null, c.ref.serverId)) {
            await _log.markFailed(c.changeId, 'deleted');
            continue;
          }
          try {
            await _dispatch(c);
            await _log.markApplied(c.changeId);
            applied++;
          } catch (e) {
            if (_server.isOffline(e)) break;
            final gone = _server.isGone(e);
            if (gone && c.target == BrainPendingTarget.purged) {
              // الحذف المكرر/السابق: العنصر غير موجود = هو المطلوب.
              await _log.markApplied(c.changeId);
              applied++;
              continue;
            }
            await _log.markFailed(
                c.changeId, gone ? 'deleted' : e.runtimeType.toString());
          }
        }
        return applied;
      });

  /// آخر حالة معروفة لكل نسخة خادم (مفتاحها `<النوع>:<معرّف الخادم>`) من
  /// السجل نفسه: المعلّق أو المؤكَّد الأحدث. الفاشل والمستبدَل لا يُحسب.
  Future<Map<String, BrainServerItemState>> serverStates() async {
    final latest = <String, BrainPendingChange>{};
    for (final c in await _log.all()) {
      if (!c.ref.isServer) continue;
      if (c.status != BrainPendingStatus.pending &&
          c.status != BrainPendingStatus.applied) {
        continue;
      }
      final k = '${c.ref.kind.name}:${c.ref.originalId}';
      final cur = latest[k];
      if (cur == null ||
          c.requestedAt.isAfter(cur.requestedAt) ||
          (c.requestedAt == cur.requestedAt &&
              c.changeId.compareTo(cur.changeId) > 0)) {
        latest[k] = c;
      }
    }
    return {
      for (final e in latest.entries)
        e.key: BrainServerItemState(e.value.target, isPending: e.value.isPending)
    };
  }

  Future<T> _locked<T>(Future<T> Function() body) {
    final prev = _tail;
    final done = Completer<void>();
    _tail = done.future;
    return prev.then((_) => body()).whenComplete(done.complete);
  }
}

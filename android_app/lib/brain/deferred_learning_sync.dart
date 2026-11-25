import 'conversation_retrieval.dart';
import 'deferred_learning_queue.dart';

/// مزامنة قائمة التعلم المؤجلة مع الخادم (C5B4).
///
/// القائمة (C5A) أسئلة **عجز العقل المحلي عنها**. هذا الصنف يرسل نسخة منها إلى
/// الخادم **فقط** حين:
///  1. وافق المستخدم صراحةً على هذا الإرسال بالذات ([isAllowed]؛ موافقة
///     مستقلة عن موافقة مزامنة المحادثات، وتفشل مغلقة: غيابها أو رميها = لا
///     إرسال، وتُفحص قبل أي قراءة أو طلب شبكة وقبل كل دفعة)، و
///  2. أمكن الاتصال (محاولة الإرسال نفسها هي الفحص؛ فشلها يُبقي كل شيء كما هو).
///
/// **ليست معرفة ولا إجابة:** ما يُرسل هو ما في [DeferredLearningItem.toSyncJson]
/// (المعرّف، السؤال، المحادثة، السياق، سبب العجز، الأوقات والعدّاد)؛ لا حقل
/// إجابة، ولا يقرأ هذا الصنف ردّ الخادم إلا لمعرفة أيّ المعرّفات وصلت. لا
/// يكتب في جداول العقل ولا يحوّل سؤالاً إلى ذكرى أو معرفة.
///
/// **بلا فقد ولا تكرار:**
///  * الهوية المعرّف الثابت (`dq-...`) لا النص؛ والخادم يتجاهل ما وصله من قبل
///    ويدمج العدّاد فقط، فضياع الردّ بعد معالجة الخادم يعني إعادة إرسال
///    المعرّفات نفسها لا صفوفاً جديدة.
///  * لا يُعلَّم عنصر «واصلاً» إلا إن عاد معرّفه صراحةً بنتيجة `accepted` أو
///    `duplicate`، وبقيمة العدّاد التي **أُرسلت** في اللقطة؛ فما زاد عدّاده أو
///    أُضيف أثناء الإرسال يبقى معلّقاً.
///  * كل دفعة تُؤكَّد وتُحفظ وحدها: فشل الدفعة الثانية لا يُفقد الأولى.
///  * عنصر رفضه الخادم (سرّ، حدّ) يبقى محلياً غير واصل ولا يُحذف.
///
/// الخصوصية: سؤال يشبه سراً (أو سياقه) لا يُرسل أبداً حتى مع الموافقة (فحص
/// ثانٍ بالنمط نفسه عند الإرسال) ويبقى على الهاتف.
class DeferredLearningSync {
  DeferredLearningSync({
    required this.queue,
    required this.isAllowed,
    required this.send,
    this.isNetworkFailure = _never,
    this.batchSize = defaultBatchSize,
  }) : assert(batchSize > 0);

  /// أقصى عدد عناصر في الطلب الواحد (دون سقف الخادم: 100).
  static const int defaultBatchSize = 50;

  final DeferredLearningQueue queue;

  /// بوابة الموافقة. **يجب** أن تعيد true صراحةً؛ أي غير ذلك أو استثناء = لا
  /// إرسال.
  final Future<bool> Function() isAllowed;

  /// ينفّذ الطلب: `POST /deferred-questions/sync` ويعيد جسم الردّ. يرمي عند
  /// فشل الشبكة أو الخادم.
  final Future<Map<String, dynamic>> Function(List<Map<String, Object?>> items)
      send;

  /// يصنّف الاستثناء: هل هو انقطاع/مهلة/5xx (يستحق إعادة المحاولة)؟
  final bool Function(Object error) isNetworkFailure;

  final int batchSize;

  static bool _never(Object _) => false;

  bool _busy = false;

  /// هل في الطابور ما يصلح للإرسال ولم يصل بعد؟ (لا يفحص الموافقة.) تُستعمل
  /// لتقرير سؤال المستخدم مرة واحدة ولا يُسأل من لا شيء عنده.
  Future<int> sendableCount() async {
    final pending = await queue.pendingSync();
    return pending.where((i) => !looksSensitive(i)).length;
  }

  /// هل يوجد ما سيُرسل فعلاً الآن؟ (موافقة + عناصر صالحة). لا يرمي.
  Future<bool> hasWorkToDo() async {
    try {
      if (!await _allowed()) return false;
      return await sendableCount() > 0;
    } catch (_) {
      return false;
    }
  }

  /// يشبه سراً؟ فلا يُرسل (السؤال أو أي رسالة سياقية).
  static bool looksSensitive(DeferredLearningItem item) {
    if (ConversationBrainRetriever.looksSensitive(item.question)) return true;
    for (final t in item.recent) {
      if (ConversationBrainRetriever.looksSensitive(t.text)) return true;
    }
    return false;
  }

  Future<bool> _allowed() async {
    try {
      return (await isAllowed()) == true;
    } catch (_) {
      return false;
    }
  }

  /// محاولة مزامنة واحدة. **لا ترمي أبداً**؛ كل شيء في [DeferredSyncReport].
  Future<DeferredSyncReport> sync() async {
    if (_busy) return const DeferredSyncReport(DeferredSyncStatus.busy);
    _busy = true;
    try {
      // البوابة أولاً، قبل أي قراءة للقائمة وقبل أي طلب شبكة.
      if (!await _allowed()) {
        return const DeferredSyncReport(DeferredSyncStatus.blockedByConsent);
      }

      final pending = await queue.pendingSync();
      final sendable = <DeferredLearningItem>[];
      var skippedSensitive = 0;
      for (final item in pending) {
        if (looksSensitive(item)) {
          skippedSensitive++;
        } else {
          sendable.add(item);
        }
      }
      if (sendable.isEmpty) {
        return DeferredSyncReport(DeferredSyncStatus.nothingToSend,
            skippedSensitive: skippedSensitive);
      }

      var accepted = 0;
      var duplicates = 0;
      var rejected = 0;
      var unacknowledged = 0;
      var sent = 0;
      var failed = false;
      var networkFailure = false;
      var consentRevoked = false;

      for (var start = 0; start < sendable.length; start += batchSize) {
        // الموافقة قد تُسحب بين دفعتين: لا دفعة بعد السحب.
        if (start > 0 && !await _allowed()) {
          consentRevoked = true;
          break;
        }
        final end = start + batchSize > sendable.length
            ? sendable.length
            : start + batchSize;
        final batch = sendable.sublist(start, end);
        // ما أُرسل بالضبط (العدّاد وقت اللقطة) هو ما يُؤكَّد لاحقاً.
        final sentCounts = <String, int>{
          for (final i in batch) i.id: i.seenCount,
        };

        Map<String, dynamic> ack;
        try {
          ack = await send([for (final i in batch) i.toSyncJson()]);
        } catch (e) {
          failed = true;
          networkFailure = _classify(e);
          break;
        }
        sent += batch.length;

        final results = ack['results'];
        final confirmed = <String, int>{};
        for (final entry in sentCounts.entries) {
          final raw = results is Map ? results[entry.key] : null;
          final result = raw is Map ? raw['result'] : null;
          if (result == 'accepted') {
            accepted++;
            confirmed[entry.key] = entry.value;
          } else if (result == 'duplicate') {
            duplicates++;
            confirmed[entry.key] = entry.value;
          } else if (result == 'rejected') {
            rejected++; // يبقى محلياً غير واصل.
          } else {
            unacknowledged++; // لم يؤكَّد صراحةً: لا يُعدّ واصلاً.
          }
        }
        // فشل الحفظ لا يضيّع شيئاً: يبقى معلّقاً ويُعاد بأمان (الخادم يتجاهله).
        await queue.markSynced(confirmed);
      }

      final DeferredSyncStatus status;
      if (failed) {
        status = networkFailure
            ? DeferredSyncStatus.failedNetwork
            : DeferredSyncStatus.failedOther;
      } else if (consentRevoked) {
        status = DeferredSyncStatus.blockedByConsent;
      } else if (rejected > 0 || unacknowledged > 0) {
        status = DeferredSyncStatus.partial;
      } else {
        status = DeferredSyncStatus.synced;
      }
      return DeferredSyncReport(
        status,
        sent: sent,
        accepted: accepted,
        duplicates: duplicates,
        rejected: rejected,
        unacknowledged: unacknowledged,
        skippedSensitive: skippedSensitive,
      );
    } catch (_) {
      return const DeferredSyncReport(DeferredSyncStatus.failedOther);
    } finally {
      _busy = false;
    }
  }

  bool _classify(Object error) {
    try {
      return isNetworkFailure(error);
    } catch (_) {
      return false;
    }
  }
}

/// نتيجة محاولة المزامنة.
enum DeferredSyncStatus {
  /// لا موافقة (أو سُحبت): لم يُرسل شيء ولم يتغير شيء.
  blockedByConsent,

  /// لا شيء ينتظر (أو ما ينتظر يشبه سراً ويبقى محلياً).
  nothingToSend,

  /// كل ما أُرسل أكّده الخادم.
  synced,

  /// أُرسل لكن بعضه رُفض أو لم يؤكَّد: يبقى محلياً غير واصل.
  partial,

  /// فشل شبكة/خادم (انقطاع، مهلة، 5xx): ما لم يؤكَّد باقٍ للمحاولة التالية.
  failedNetwork,

  /// فشل آخر (رفض الخادم للطلب، استثناء): لا يُعاد تلقائياً.
  failedOther,

  /// محاولة أخرى جارية.
  busy,
}

class DeferredSyncReport {
  const DeferredSyncReport(
    this.status, {
    this.sent = 0,
    this.accepted = 0,
    this.duplicates = 0,
    this.rejected = 0,
    this.unacknowledged = 0,
    this.skippedSensitive = 0,
  });

  final DeferredSyncStatus status;

  /// عدد العناصر التي وصل بها طلب ناجح (لا عدد المؤكَّد).
  final int sent;
  final int accepted;
  final int duplicates;
  final int rejected;
  final int unacknowledged;
  final int skippedSensitive;

  /// هل تستحق المحاولة إعادة تلقائية بتراجع؟
  bool get shouldRetry => status == DeferredSyncStatus.failedNetwork;
}

import 'brain_deletion_tombstones.dart';
import 'brain_item_disabler.dart' show BrainDisableKind;
import 'brain_item_identity.dart';
import 'brain_item_purger.dart';
import 'brain_pending_state.dart';
import 'brain_state_coordinator.dart';

/// أساس موحّد لتسجيل طلبات الحذف النهائي بين الهاتف والخادم (B128A).
///
/// **ما يفعله (فوق الأنظمة الموجودة فقط):**
///  1. يحلّ الهوية المشتركة من علامة الرابط الصريحة (B127A، قراءة فقط) ويجد
///     نسخة الخادم المرتبطة أو نسخة الهاتف المرتبطة؛ لا تشابه نصي إطلاقاً.
///  2. **فحص مسبق** بلا كتابة: إن كانت نسخة الهاتف مرتبطة بمهمة قيد التنفيذ
///     (قاعدة [BrainItemPurger] الموجودة) يُرفض الطلب قبل تسجيل أي شيء.
///  3. **يسجّل أثر الحذف أولاً** ([BrainDeletionTombstoneLog]) بمراجع النسختين
///     ومعرّف الهوية المشتركة: النيّة تصمد لانقطاع التطبيق قبل اكتمال الحذف،
///     وأثناء ذلك لا يُفعَّل العنصر ولا يُربط (حراسة المنسّق والرابط).
///  4. يحذف نسخة الهاتف عبر [BrainItemPurger] نفسه (لا حذف جديد).
///  5. يحذف نسخة الخادم عبر [BrainStateCoordinator.requestServerPurge]: عند
///     الانقطاع يبقى معلّقاً في [BrainPendingStateLog] ويُعاد إرساله مع
///     `flushPending` الموجودة.
///
/// **تكرار الطلب آمن:** الطلب نفسه (أو لعنصر سبق حذفه) لا ينشئ أثراً ثانياً
/// ولا طلب خادم ثانياً ولا يفشل: نسخة الهاتف الغائبة تُعدّ محذوفة، ونسخة
/// الخادم المؤكَّد حذفها لا تُرسل ثانية. ولا طريق في هذا الملف يُنشئ عنصراً.
///
/// **ما لا يفعله (مهمة B128):** لا يحذف المشتقات ولا السجلات ولا النسخ
/// الاحتياطية ولا المراجع المعلّقة بنفسه (يمرّر فقط [includeDerived] كما هو
/// لـ[BrainItemPurger] الموجود، وافتراضه false)، ولا يعيد بناء التعطيل
/// والمزامنة.

/// رُفض الطلب قبل تسجيل أي شيء. [message] بالعربية للمستخدم.
class BrainDeletionRefusedException implements Exception {
  BrainDeletionRefusedException(this.message);
  final String message;
  @override
  String toString() => 'BrainDeletionRefusedException: $message';
}

/// بوابة حذف نسخة الهاتف: الفحص المسبق والتنفيذ. التنفيذ الفعلي
/// [BrainItemPurgerGateway] فوق [BrainItemPurger]؛ والواجهة تتيح اختباراً
/// بلا قاعدة.
abstract class BrainDeletionPhoneGateway {
  /// سبب المنع بالعربية إن كان الحذف ممنوعاً الآن، وإلا null. النسخة غير
  /// الموجودة ليست مانعاً (حُذفت من قبل).
  Future<String?> blockedReason(BrainDisableKind kind, String id);

  /// يحذف نسخة الهاتف نهائياً ويعيد نتيجة [BrainItemPurger]، أو null إن لم
  /// تكن موجودة (محذوفة من قبل).
  Future<BrainPurgeResult?> purge(BrainDisableKind kind, String id,
      {bool includeDerived = false});
}

class BrainItemPurgerGateway implements BrainDeletionPhoneGateway {
  BrainItemPurgerGateway(this._purger);
  final BrainItemPurger _purger;

  @override
  Future<String?> blockedReason(BrainDisableKind kind, String id) async {
    try {
      final plan = await _purger.plan(BrainPurgeKind.values.byName(kind.name), id);
      return plan.blockedReason;
    } on BrainPurgeRefusedException catch (e) {
      if (e.refusal == BrainPurgeRefusal.notFound) return null;
      rethrow;
    }
  }

  @override
  Future<BrainPurgeResult?> purge(BrainDisableKind kind, String id,
      {bool includeDerived = false}) async {
    try {
      return await _purger.purge(BrainPurgeKind.values.byName(kind.name), id,
          confirm: true, includeDerived: includeDerived);
    } on BrainPurgeRefusedException catch (e) {
      if (e.refusal == BrainPurgeRefusal.notFound) return null;
      rethrow;
    }
  }
}

/// مصادر الحذف التي تُعرض حالتها كلاً على حدة (B128A2).
enum BrainDeletionSource { phone, server, backup }

/// حالة الحذف في مصدر واحد.
enum BrainSourceStatus {
  /// لا نسخة مطلوبة في هذا المصدر.
  notApplicable,

  /// أُكِّد الحذف في هذا المصدر.
  confirmed,

  /// الحذف مسجّل ولم يُؤكَّد بعد (انقطاع أو تعذّر كتابة).
  pending,
}

/// نتيجة طلب حذف نهائي.
class BrainDeletionResult {
  const BrainDeletionResult({
    required this.tombstone,
    required this.createdTombstone,
    required this.phoneResult,
    required this.serverOutcome,
    this.phoneRequested = false,
    this.serverResult,
    this.backupStatus = BrainSourceStatus.notApplicable,
  });

  /// هل طُلبت نسخة هاتف في هذا الطلب (حتى لو كانت محذوفة من قبل)؟
  final bool phoneRequested;

  /// ردّ الخادم الفعلي في هذه المحاولة (B128A2)؛ null إن معلّق أو سبق تأكيده.
  final BrainServerPurgeResult? serverResult;

  /// حالة النسخة الاحتياطية المحلية على الهاتف.
  final BrainSourceStatus backupStatus;

  /// حالة الهاتف: النسخة الغائبة محذوفة من قبل، فتُعدّ مؤكَّدة.
  BrainSourceStatus get phoneStatus => phoneRequested
      ? BrainSourceStatus.confirmed
      : BrainSourceStatus.notApplicable;

  /// حالة الخادم: لا تكون «مؤكَّدة» إلا بتأكيد الخادم نفسه.
  BrainSourceStatus get serverStatus => switch (serverOutcome) {
        null || BrainStateOutcome.phoneOnly => BrainSourceStatus.notApplicable,
        BrainStateOutcome.serverApplied => BrainSourceStatus.confirmed,
        BrainStateOutcome.serverPending => BrainSourceStatus.pending,
      };

  /// حالة كل مصدر على حدة.
  Map<BrainDeletionSource, BrainSourceStatus> get sources => {
        BrainDeletionSource.phone: phoneStatus,
        BrainDeletionSource.server: serverStatus,
        BrainDeletionSource.backup: backupStatus,
      };

  /// المصادر التي ما زال حذفها معلّقاً.
  List<BrainDeletionSource> get pendingSources => [
        for (final e in sources.entries)
          if (e.value == BrainSourceStatus.pending) e.key
      ];

  /// «حُذف نهائياً» لا تُعرض إلا إذا أُكِّد الحذف في كل المصادر المطلوبة
  /// (ولا مصدر معلّق، وواحد على الأقل مؤكَّد).
  bool get isFullyDeleted =>
      pendingSources.isEmpty &&
      sources.values.any((s) => s == BrainSourceStatus.confirmed);

  static String _sourceName(BrainDeletionSource s) => switch (s) {
        BrainDeletionSource.phone => 'الهاتف',
        BrainDeletionSource.server => 'الخادم',
        BrainDeletionSource.backup => 'النسخة الاحتياطية',
      };

  static String _statusName(BrainSourceStatus s) => switch (s) {
        BrainSourceStatus.confirmed => 'حُذف',
        BrainSourceStatus.pending => 'معلّق',
        BrainSourceStatus.notApplicable => 'لا نسخة',
      };

  /// سطر حالة لكل مصدر، مثل: «الهاتف: حُذف · الخادم: معلّق».
  String get statusLine => [
        for (final e in sources.entries)
          '${_sourceName(e.key)}: ${_statusName(e.value)}'
      ].join(' · ');

  /// رسالة المستخدم: «حُذف نهائياً» فقط بعد تأكيد كل المصادر، وإلا بيان
  /// المصادر المعلّقة صراحةً.
  String get headline {
    if (isFullyDeleted) return 'حُذف نهائياً';
    final names = pendingSources.map(_sourceName).join(' و');
    return 'الحذف غير مكتمل: ما زال معلّقاً في $names.';
  }

  final BrainDeletionTombstone tombstone;

  /// false: الطلب مكرّر (دُمج في أثر موجود).
  final bool createdTombstone;

  /// نتيجة حذف الهاتف، أو null إن لم تُطلب نسخة هاتف أو كانت محذوفة من قبل.
  final BrainPurgeResult? phoneResult;

  /// null: لا نسخة خادم مطلوبة. [BrainStateOutcome.serverPending]: الحذف معلّق
  /// حتى عودة الاتصال (ليس نجاحاً كاملاً). [BrainStateOutcome.serverApplied]:
  /// أكّد الخادم.
  final BrainStateOutcome? serverOutcome;

  bool get phoneDeleted => phoneResult != null;

  /// الطلب لم يغيّر شيئاً: أثر موجود، ولا هاتف حُذف الآن، والخادم مؤكَّد أو
  /// غير مطلوب.
  bool get isDuplicate =>
      !createdTombstone &&
      !phoneDeleted &&
      (serverOutcome == null || serverOutcome == BrainStateOutcome.serverApplied);

  /// هل بقي شيء معلّق على الخادم؟
  bool get isServerPending => serverOutcome == BrainStateOutcome.serverPending;
}

/// يزيل العنصر المحذوف من النسخة الاحتياطية المحلية بالهوية فقط ويعيد true إن
/// كُتب الملف فعلاً. فشله يُبقي مصدر «النسخة الاحتياطية» معلّقاً.
typedef BrainBackupRemover = Future<bool> Function(
  BrainDisableKind kind, {
  int? serverId,
  String? sharedId,
});

class BrainDeletionRequestService {
  BrainDeletionRequestService({
    required BrainDeletionTombstoneLog tombstones,
    required BrainStateCoordinator coordinator,
    required BrainDeletionPhoneGateway phone,
    Future<BrainIdentityLink?> Function(BrainDisableKind kind, String phoneId)?
        linkReader,
    Future<List<String>> Function(BrainDisableKind kind, int serverId)?
        phoneCopyLookup,
    BrainBackupRemover? backupRemover,
  })  : _tombstones = tombstones,
        _coordinator = coordinator,
        _phone = phone,
        _linkReader = linkReader,
        _phoneCopyLookup = phoneCopyLookup,
        _backupRemover = backupRemover;

  /// يزيل نسخة النسخة الاحتياطية المحلية (B128A2)؛ null = لا نسخة احتياطية.
  final BrainBackupRemover? _backupRemover;

  final BrainDeletionTombstoneLog _tombstones;
  final BrainStateCoordinator _coordinator;
  final BrainDeletionPhoneGateway _phone;
  final Future<BrainIdentityLink?> Function(BrainDisableKind, String)?
      _linkReader;
  final Future<List<String>> Function(BrainDisableKind, int)? _phoneCopyLookup;

  /// يسجّل ويبدأ تنفيذ حذف نهائي. واحد على الأقل من [phoneId] و[serverId].
  /// إن مُرّر أحدهما فقط يُستكمل الآخر من الرابط الصريح (B127A) إن وُجد
  /// بلا التباس. [requestId] اختياري لتعريف الطلب (إعادته بالمعرّف نفسه هي
  /// الطلب المكرّر نفسه).
  Future<BrainDeletionResult> request(
    BrainDisableKind kind, {
    String? phoneId,
    int? serverId,
    String? requestId,
    bool includeDerived = false,
  }) async {
    if (phoneId == null && serverId == null) {
      throw ArgumentError('phoneId or serverId is required');
    }
    final serverCapable = BrainStateCoordinator.serverKinds.contains(kind);
    if (serverId != null && !serverCapable) {
      throw BrainPendingRefusedException(BrainPendingRefusal.unsupportedByStore,
          'the server has no delete endpoint for ${kind.name}');
    }

    // 1) الهوية (قراءة فقط): نسخة الهاتف المرتبطة بنسخة الخادم المعطاة؛ تُحذف
    // معها إن كانت وحيدة. أكثر من مدَّعٍ التباس: لا اختيار تلقائي.
    var phone = phoneId;
    if (phone == null && serverId != null && _phoneCopyLookup != null) {
      // بحث أفضل جهد: تعذّر قاعدة العقل (معطّلة مثلاً) لا يمنع حذف نسخة
      // الخادم نفسها كما كان قبل B128A؛ نسخة الهاتف المرتبطة تبقى كما هي.
      try {
        final copies = await _phoneCopyLookup!(kind, serverId);
        if (copies.length == 1) phone = copies.single;
      } catch (_) {}
    }
    BrainIdentityLink? link;
    if (phone != null && _linkReader != null) {
      link = await _linkReader!(kind, phone);
    }
    var server = serverId;
    if (link != null && link.serverIds.length == 1) {
      final linked = link.serverIds.single;
      if (serverId != null && serverId != linked) {
        throw BrainDeletionRefusedException(
            'نسخة الهاتف مرتبطة بنسخة خادم أخرى؛ لم يُسجَّل شيء.');
      }
      if (serverCapable) server ??= linked;
    }

    // 2) فحص مسبق قبل أي تسجيل.
    if (phone != null) {
      final blocked = await _phone.blockedReason(kind, phone);
      if (blocked != null) throw BrainDeletionRefusedException(blocked);
    }

    // 3) أثر الحذف أولاً.
    final reg = await _tombstones.register(
      kind: kind,
      refs: [
        if (phone != null) BrainStoreRef.phone(kind, phone),
        if (server != null) BrainStoreRef.server(kind, server),
      ],
      sharedId: link?.sharedId,
      requestId: requestId,
    );

    // 3.5) النسخة الاحتياطية المحلية: بالهوية فقط، ولا يوقف فشلها الحذف.
    var backupStatus = BrainSourceStatus.notApplicable;
    final remover = _backupRemover;
    if (remover != null && (server != null || link?.sharedId != null)) {
      var removed = false;
      try {
        removed = await remover(kind,
            serverId: server, sharedId: link?.sharedId);
      } catch (_) {}
      backupStatus =
          removed ? BrainSourceStatus.confirmed : BrainSourceStatus.pending;
    }

    // 4) الهاتف عبر المنفّذ الموجود (الغائب = محذوف من قبل).
    BrainPurgeResult? phoneResult;
    if (phone != null) {
      phoneResult =
          await _phone.purge(kind, phone, includeDerived: includeDerived);
    }

    // 5) الخادم عبر المنسّق (تعليق عند الانقطاع، ولا إرسال لمؤكَّد سابقاً).
    BrainStateOutcome? serverOutcome;
    BrainServerPurgeResult? serverResult;
    if (server != null) {
      final report = await _coordinator.requestServerPurgeReport(kind, server,
          phoneDeleted: phoneResult != null);
      serverOutcome = report.outcome;
      serverResult = report.result;
    }

    return BrainDeletionResult(
      tombstone: reg.tombstone,
      createdTombstone: reg.created,
      phoneResult: phoneResult,
      serverOutcome: serverOutcome,
      phoneRequested: phone != null,
      serverResult: serverResult,
      backupStatus: backupStatus,
    );
  }
}

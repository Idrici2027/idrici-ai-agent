import '../chat_api.dart' show ChatApi;

/// تفاصيل مهارة واحدة على الخادم (B124): الإصدارات، ومقترحات التطوير،
/// والتفعيلات والرجوعات، والتشغيلات ونتائجها وإخفاقاتها، كما تعيدها نقاط
/// الخادم الموجودة. للقراءة فقط: لا شيء يُكتب أو يُنسخ إلى الهاتف، ولا تُخلط
/// إصدارات المهارة ببعضها (لكل إصدار نتائجه وتفعيله ومقترحه).
///
/// كل قسم من الأقسام الأربعة يُجلب مستقلاً وله خطأ خاص: فشل قسم لا يخفي بقية
/// الأقسام، وغياب البيانات (null) يختلف عن «لا توجد بيانات» (قائمة فارغة).
class ServerSkillDetail {
  const ServerSkillDetail({
    this.currentVersion,
    this.versions,
    this.proposals,
    this.historyError,
    this.overall,
    this.currentResults,
    this.hotspots,
    this.evaluationError,
    this.runs,
    this.runsError,
    this.activations,
    this.activationsError,
  });

  /// رقم الإصدار الحالي كما سجّله الخادم (من التاريخ أو التقييم).
  final int? currentVersion;

  /// إصدارات المهارة الأقدم أولاً، أو null إن لم يُجلب التاريخ.
  final List<ServerSkillVersion>? versions;
  final List<ServerSkillProposal>? proposals;
  final String? historyError;

  /// إحصاءات كل التشغيلات، وإحصاءات الإصدار الحالي، وبؤر إخفاقه.
  final ServerSkillResults? overall;
  final ServerSkillResults? currentResults;
  final List<ServerFailureSpot>? hotspots;
  final String? evaluationError;

  /// آخر التشغيلات (الأحدث أولاً) بنتائجها وإخفاقاتها.
  final List<ServerSkillRun>? runs;
  final String? runsError;

  /// سجل التفعيل والرجوع (الأحدث أولاً).
  final List<ServerSkillActivation>? activations;
  final String? activationsError;

  /// هل فشل أي قسم؟ تستعمله الواجهة لإظهار «إعادة المحاولة».
  bool get hasError =>
      historyError != null ||
      evaluationError != null ||
      runsError != null ||
      activationsError != null;

  /// يبني التفاصيل من استجابات النقاط الأربع. أي استجابة null تعني أن جلبها
  /// فشل ويُمرَّر خطؤها في [errors] بمفتاح القسم: history / evaluation /
  /// runs / activations.
  factory ServerSkillDetail.fromResponses({
    Map<String, dynamic>? history,
    Map<String, dynamic>? evaluation,
    Map<String, dynamic>? runs,
    Map<String, dynamic>? activations,
    Map<String, String> errors = const {},
  }) {
    final cur = _intOf(history?['current_version']) ??
        _intOf(evaluation?['current_version']);
    final cr = evaluation?['current'];
    return ServerSkillDetail(
      currentVersion: cur,
      versions: history == null
          ? null
          : _maps(history['versions']).map(ServerSkillVersion.fromJson).toList(),
      proposals: history == null
          ? null
          : _maps(history['proposals'])
              .map(ServerSkillProposal.fromJson)
              .toList(),
      historyError: errors['history'],
      overall: evaluation == null
          ? null
          : (evaluation['overall'] is Map
              ? ServerSkillResults.fromJson(_map(evaluation['overall']))
              : null),
      currentResults: cr is Map ? ServerSkillResults.fromJson(_map(cr)) : null,
      hotspots: evaluation == null
          ? null
          : _maps(evaluation['failure_hotspots'])
              .map(ServerFailureSpot.fromJson)
              .toList(),
      evaluationError: errors['evaluation'],
      runs: runs == null
          ? null
          : _maps(runs['runs']).map(ServerSkillRun.fromJson).toList(),
      runsError: errors['runs'],
      activations: activations == null
          ? null
          : _maps(activations['activations'])
              .map(ServerSkillActivation.fromJson)
              .toList(),
      activationsError: errors['activations'],
    );
  }
}

/// يجلب الأقسام الأربعة معاً ومستقلة عن بعضها (فشل أحدها لا يلغي الباقي).
Future<ServerSkillDetail> loadServerSkillDetail(ChatApi api, int skillId) async {
  final errors = <String, String>{};
  Future<Map<String, dynamic>?> guard(
    String name,
    Future<Map<String, dynamic>> Function() call,
  ) async {
    try {
      return await call();
    } catch (e) {
      errors[name] = '$e';
      return null;
    }
  }

  final results = await Future.wait([
    guard('history', () => api.skillHistory(skillId)),
    guard('evaluation', () => api.skillEvaluation(skillId)),
    guard('runs', () => api.skillRuns(skillId)),
    guard('activations', () => api.skillActivations(skillId)),
  ]);
  return ServerSkillDetail.fromResponses(
    history: results[0],
    evaluation: results[1],
    runs: results[2],
    activations: results[3],
    errors: errors,
  );
}

/// إحصاءات تشغيلات كما يحسبها الخادم (إصدار واحد أو الكل).
class ServerSkillResults {
  const ServerSkillResults({
    this.version,
    required this.runs,
    required this.done,
    required this.failed,
    required this.stoppedByUser,
    this.successRate,
    this.stepSuccessRate,
    this.reliability,
    this.lastRun,
  });

  final int? version;
  final int runs;
  final int done;
  final int failed;
  final int stoppedByUser;

  /// نسبة النجاح (0..1) أو null إن لم تُحسب تشغيلات.
  final double? successRate;
  final double? stepSuccessRate;

  /// مستوى الموثوقية بقيمة الخادم (untested/experimental/...).
  final String? reliability;
  final DateTime? lastRun;

  factory ServerSkillResults.fromJson(Map<String, dynamic> j) =>
      ServerSkillResults(
        version: _intOf(j['version']),
        runs: _intOf(j['runs']) ?? 0,
        done: _intOf(j['done']) ?? 0,
        failed: _intOf(j['failed']) ?? 0,
        stoppedByUser: _intOf(j['stopped_by_user']) ?? 0,
        successRate: _doubleOf(j['success_rate']),
        stepSuccessRate: _doubleOf(j['step_success_rate']),
        reliability: j['reliability']?.toString(),
        lastRun: _epoch(j['last_run']),
      );
}

/// بؤرة إخفاق: خطوة وأداة ونوع وعدد مرات الإخفاق.
class ServerFailureSpot {
  const ServerFailureSpot({
    required this.step,
    required this.tool,
    required this.kind,
    this.count,
    this.reason,
  });

  final int? step;
  final String tool;
  final String kind;

  /// عدد مرات الإخفاق في البؤرة، أو null لإخفاق مفرد داخل تشغيل.
  final int? count;

  /// سبب آخر إخفاق إن سجّله الخادم.
  final String? reason;

  factory ServerFailureSpot.fromJson(Map<String, dynamic> j) =>
      ServerFailureSpot(
        step: _intOf(j['step']),
        tool: j['tool']?.toString() ?? '',
        kind: j['kind']?.toString() ?? '',
        count: _intOf(j['count']),
        reason: (j['last_reason'] ?? j['reason'])?.toString(),
      );
}

/// إصدار واحد من مهارة الخادم مع تفعيله ومقترحه ونتائجه.
class ServerSkillVersion {
  const ServerSkillVersion({
    required this.version,
    required this.current,
    this.createdAt,
    required this.reason,
    required this.summary,
    required this.origin,
    this.proposalId,
    this.restoredVersion,
    this.sameTextAs,
    this.activation,
    this.results,
    this.hotspots = const [],
  });

  final int version;
  final bool current;
  final DateTime? createdAt;

  /// سبب إنشاء الإصدار وملخص تغييره كما سُجّلا.
  final String reason;
  final String summary;

  /// نشأة الإصدار: initial / proposal / rollback / manual (قيم الخادم).
  final String origin;
  final int? proposalId;
  final int? restoredVersion;

  /// رقم إصدار سابق بالنص نفسه إن وُجد (لا يُدمج الإصداران).
  final int? sameTextAs;
  final ServerSkillActivation? activation;

  /// نتائج تشغيل هذا الإصدار وحده.
  final ServerSkillResults? results;
  final List<ServerFailureSpot> hotspots;

  factory ServerSkillVersion.fromJson(Map<String, dynamic> j) {
    final res = j['results'];
    final act = j['activation'];
    return ServerSkillVersion(
      version: _intOf(j['version']) ?? 0,
      current: j['current'] == true,
      createdAt: _epoch(j['created']),
      reason: j['reason']?.toString() ?? '',
      summary: j['summary']?.toString() ?? '',
      origin: j['origin']?.toString() ?? '',
      proposalId: _intOf(j['proposal_id']),
      restoredVersion: _intOf(j['restored_version']),
      sameTextAs: _intOf(j['same_text_as']),
      activation:
          act is Map ? ServerSkillActivation.fromJson(_map(act)) : null,
      results: res is Map
          ? ServerSkillResults.fromJson({..._map(res), 'version': j['version']})
          : null,
      hotspots: res is Map
          ? _maps(res['hotspots']).map(ServerFailureSpot.fromJson).toList()
          : const [],
    );
  }
}

/// مقترح تطوير لمهارة الخادم (إصدار مرشَّح لا يُفعَّل إلا بموافقة صريحة).
class ServerSkillProposal {
  const ServerSkillProposal({
    required this.id,
    required this.status,
    this.baseVersion,
    this.createdAt,
    this.decidedAt,
    required this.decisionNote,
    this.resultingVersion,
    required this.summary,
    required this.reason,
  });

  final int id;

  /// pending / accepted / rejected / superseded (قيم الخادم).
  final String status;
  final int? baseVersion;
  final DateTime? createdAt;
  final DateTime? decidedAt;
  final String decisionNote;

  /// الإصدار الناتج عن المقترح إن اعتُمد.
  final int? resultingVersion;
  final String summary;
  final String reason;

  factory ServerSkillProposal.fromJson(Map<String, dynamic> j) =>
      ServerSkillProposal(
        id: _intOf(j['id']) ?? 0,
        status: j['status']?.toString() ?? '',
        baseVersion: _intOf(j['base_version']),
        createdAt: _epoch(j['created']),
        decidedAt: _epoch(j['decided']),
        decisionNote: j['decision_note']?.toString() ?? '',
        resultingVersion: _intOf(j['resulting_version']),
        summary: j['summary']?.toString() ?? '',
        reason: j['reason']?.toString() ?? '',
      );
}

/// تفعيل (اعتماد مقترح) أو رجوع لإصدار مهارة على الخادم.
class ServerSkillActivation {
  const ServerSkillActivation({
    this.id,
    required this.kind,
    this.fromVersion,
    this.toVersion,
    this.restoredVersion,
    this.proposalId,
    required this.approvalNote,
    required this.reason,
    this.approvedAt,
    this.activatedAt,
    required this.status,
  });

  final int? id;

  /// accept / rollback (قيم الخادم).
  final String kind;
  final int? fromVersion;
  final int? toVersion;
  final int? restoredVersion;
  final int? proposalId;
  final String approvalNote;
  final String reason;
  final DateTime? approvedAt;
  final DateTime? activatedAt;

  /// active / replaced / rolled_back (قيم الخادم).
  final String status;

  factory ServerSkillActivation.fromJson(Map<String, dynamic> j) =>
      ServerSkillActivation(
        id: _intOf(j['id']),
        kind: j['kind']?.toString() ?? '',
        fromVersion: _intOf(j['from_version']),
        toVersion: _intOf(j['to_version']),
        restoredVersion: _intOf(j['restored_version']),
        proposalId: _intOf(j['proposal_id']),
        approvalNote: j['approval_note']?.toString() ?? '',
        reason: j['reason']?.toString() ?? '',
        approvedAt: _epoch(j['approved_at']),
        activatedAt: _epoch(j['activated_at']),
        status: j['status']?.toString() ?? '',
      );
}

/// تشغيل واحد لمهارة الخادم مع إخفاقاته.
class ServerSkillRun {
  const ServerSkillRun({
    required this.runId,
    required this.version,
    required this.status,
    required this.okSteps,
    required this.totalSteps,
    this.firstFailedStep,
    required this.failures,
    this.reliabilityAfter,
    this.createdAt,
  });

  final String runId;

  /// إصدار المهارة الذي شُغّل (لا يُخلط بغيره).
  final int version;

  /// done / failed / stopped (قيم الخادم).
  final String status;
  final int okSteps;
  final int totalSteps;
  final int? firstFailedStep;
  final List<ServerFailureSpot> failures;
  final String? reliabilityAfter;
  final DateTime? createdAt;

  factory ServerSkillRun.fromJson(Map<String, dynamic> j) => ServerSkillRun(
        runId: j['run_id']?.toString() ?? '',
        version: _intOf(j['skill_version']) ?? 0,
        status: j['status']?.toString() ?? '',
        okSteps: _intOf(j['ok_steps']) ?? 0,
        totalSteps: _intOf(j['total_steps']) ?? 0,
        firstFailedStep: _intOf(j['first_failed_step']),
        failures:
            _maps(j['failures']).map(ServerFailureSpot.fromJson).toList(),
        reliabilityAfter: j['reliability_after']?.toString(),
        createdAt: _epoch(j['created']),
      );
}

// ---------------------------------------------------------- مساعدات التحويل

int? _intOf(Object? v) => v is num ? v.toInt() : null;

double? _doubleOf(Object? v) => v is num ? v.toDouble() : null;

Map<String, dynamic> _map(Object? v) =>
    v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

List<Map<String, dynamic>> _maps(Object? v) =>
    v is List ? [for (final e in v) if (e is Map) _map(e)] : const [];

/// ثواني العصر التي يخزّنها الخادم إلى UTC، أو null إن غابت أو لم تصلح.
DateTime? _epoch(Object? raw) {
  if (raw is! num || !raw.isFinite || raw <= 0) return null;
  return DateTime.fromMillisecondsSinceEpoch((raw * 1000).round(), isUtc: true);
}

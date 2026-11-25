import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:path_provider/path_provider.dart';

import 'nasiyah_attempt_classifier.dart';
import 'nasiyah_attempt_extractor.dart';
import 'nasiyah_attempt_log.dart';

/// C18-C — ربط نتيجة تحليل كل محاولة بالمحاولة والسجل الذي يدعمها، وتحديد
/// درجة الثقة، والتصريح بعدم كفاية الأدلة عند الحاجة.
///
/// كل [AttemptFinding] يحمل:
///  * المحاولة (رقمها وهدفها) وتصنيف C18-B وأدلته.
///  * المدخلات الداعمة في سجل C17 (رقم المدخل واسم ملفه ونوعه وبصمته) — هي
///    المدخلات التي حملت الدليل: `started` و`finished` — والمدخلات ذات الصلة
///    (`linked` و`note`) مُدرجة منفصلة ولا تُعدّ دليلاً.
///  * درجة الثقة [AnalysisConfidence] مع أسبابها.
///  * [evidenceSufficient] و[insufficiency] عند عدم كفاية الأدلة.
///
/// الارتباط لا يُعدّ سبباً: كل نتيجة هي ارتباط بين بيانات مسجَّلة وصنف، و
/// [AttemptFinding.causeEstablished] ثابت `false` دائماً؛ لا تُنسب علّة
/// لفشل ولا يُستنتج سبب.
///
/// قراءة فقط: لا كتابة ولا حذف ولا تعديل لأي ملف في السجل ولا تخزين جديد.
/// المحلِّل يقرأ ملفات المدخلات بنفسه (واجهة C17 لا تكشف أرقام المدخلات
/// وبصماتها) ويعيد التحقق من سلسلة بصماتها بالصيغة نفسها، ويرفض السجل
/// التالف كاملاً بالرمز [AttemptLogCode.corrupt].
///
/// قواعد الثقة (قواعد حتمية مكتوبة، ليست احتمالاً إحصائياً):
///  * نجاح: مرتفعة إن كان بين الاختبارات الناجحة اختبار من النوع real أو
///    dart؛ متوسطة إن كانت كلها model أو other (محاكاة لا تثبت الكود نفسه).
///  * فشل اختبار: مرتفعة (حالة `failed` مسجَّلة منظَّمة، لا نص حرّ).
///  * فشل برمجي / مشكلة بيئة: مصدرهما نص حرّ فقط؛ لا ترتفع أبداً إلى مرتفعة.
///    متوسطة إن اتفق مصدران مستقلان فأكثر، منخفضة إن كان مصدراً واحداً. تفصيل
///    اختبار غير مُشغَّل يُحسب مصدرين (النص + حالة notRun المنظَّمة).
///  * نقص بيانات: منخفضة دائماً، و[AttemptFinding.evidenceSufficient] false.
///  * وجود ملاحظة (`note`) على المحاولة يخفض «المرتفعة» إلى «متوسطة»، لأن
///    الملاحظة قد تصحّح المسجَّل ولا يُفسَّر نصها هنا.

enum AnalysisConfidence { high, medium, low }

enum AttemptInsufficiency {
  /// المحاولة لم تنتهِ: لا نتيجة مسجلة.
  notFinished,

  /// فشل أو إيقاف بلا دليل صريح لأي صنف.
  noExplicitEvidence,

  /// دليل لأكثر من صنف؛ لم يُرجَّح أحدها.
  conflictingEvidence,

  /// السجل يقول «نجاح» وتناقضه اختباراته.
  inconsistentRecord,
}

/// إشارة إلى مدخل واحد في سجل C17.
class AttemptLogEntryRef {
  const AttemptLogEntryRef({
    required this.seq,
    required this.fileName,
    required this.type,
    required this.attempt,
    required this.at,
    required this.hash,
  });

  /// رقم المدخل في السلسلة (1، 2، ...).
  final int seq;

  /// اسم ملف المدخل داخل `nasiyah_attempt_log/entries/` (مثل `000002.json`).
  final String fileName;

  /// started / finished / linked / note.
  final String type;

  /// رقم المحاولة التي يخصها المدخل.
  final int attempt;
  final String at;

  /// بصمة المدخل (SHA-256) كما حُسبت في السلسلة.
  final String hash;

  Map<String, Object?> toJson() => {
        'seq': seq,
        'fileName': fileName,
        'type': type,
        'attempt': attempt,
        'at': at,
        'hash': hash,
      };
}

class AttemptFinding {
  const AttemptFinding({
    required this.number,
    required this.goal,
    required this.category,
    required this.confidence,
    required this.confidenceReasons,
    required this.evidenceSufficient,
    required this.insufficiency,
    required this.evidence,
    required this.candidates,
    required this.supportingEntries,
    required this.relatedEntries,
    required this.summary,
  });

  final int number;
  final String goal;
  final AttemptCategory category;
  final AnalysisConfidence confidence;
  final List<String> confidenceReasons;

  /// false عند نقص البيانات؛ ويُذكر السبب في [insufficiency].
  final bool evidenceSufficient;
  final AttemptInsufficiency? insufficiency;
  final List<AttemptEvidence> evidence;
  final List<AttemptCategory> candidates;

  /// المدخلات التي حملت الدليل (started و finished) بترتيب أرقامها.
  final List<AttemptLogEntryRef> supportingEntries;

  /// مدخلات خاصة بالمحاولة لكنها ليست دليلاً: linked و note. لا تُفسَّر هنا.
  final List<AttemptLogEntryRef> relatedEntries;
  final String summary;

  /// ثابت: الارتباط ليس سبباً مؤكداً.
  bool get causeEstablished => false;

  static const String causeNote =
      'This is an association between recorded data and a category. '
      'It does not establish a cause.';

  Map<String, Object?> toJson() => {
        'number': number,
        'goal': goal,
        'category': category.name,
        'confidence': confidence.name,
        'confidenceReasons': confidenceReasons,
        'evidenceSufficient': evidenceSufficient,
        'insufficiency': insufficiency?.name,
        'candidates': [for (final c in candidates) c.name],
        'evidence': [for (final e in evidence) e.toJson()],
        'supportingEntries': [for (final r in supportingEntries) r.toJson()],
        'relatedEntries': [for (final r in relatedEntries) r.toJson()],
        'summary': summary,
        'causeEstablished': causeEstablished,
        'note': causeNote,
      };
}

class AttemptAnalysisReport {
  const AttemptAnalysisReport({
    required this.entryCount,
    required this.logFingerprint,
    required this.findings,
  });

  /// عدد مدخلات السجل وقت التحليل.
  final int entryCount;

  /// بصمة آخر مدخل (رأس السلسلة) وقت التحليل؛ تحدد حالة السجل التي بُنيت
  /// عليها النتائج. سجل فارغ ⇒ بصمة البداية (64 صفراً).
  final String logFingerprint;
  final List<AttemptFinding> findings;

  Map<String, Object?> toJson() => {
        'entryCount': entryCount,
        'logFingerprint': logFingerprint,
        'findings': [for (final f in findings) f.toJson()],
      };
}

class NasiyahAttemptAnalyzer {
  NasiyahAttemptAnalyzer({Future<Directory> Function()? baseDirectory})
      : _baseDirectory = baseDirectory ?? getApplicationSupportDirectory {
    _log = NasiyahAttemptLog(baseDirectory: _baseDirectory);
  }

  final Future<Directory> Function() _baseDirectory;
  late final NasiyahAttemptLog _log;

  static final RegExp _entryName = RegExp(r'^\d{6}\.json$');
  static final String _sep = Platform.pathSeparator;

  /// يحلل كل المحاولات. السجل التالف يُرفض كاملاً ولا يُمسّ ولا يُصلَح.
  Future<AttemptLogOutcome<AttemptAnalysisReport>> analyzeAll() async {
    try {
      final read = await _readEntries();
      if (read.problem != null) {
        return AttemptLogOutcome.failure(AttemptLogCode.corrupt,
            'The attempt log is damaged: ${read.problem}');
      }
      final extracts = await NasiyahAttemptExtractor.extractAll(_log);
      if (!extracts.ok) {
        return AttemptLogOutcome.failure(extracts.code, extracts.message);
      }
      final v = await _log.verify();
      if (!v.ok) {
        return AttemptLogOutcome.failure(AttemptLogCode.corrupt,
            'The attempt log is damaged: ${v.problems.first}');
      }
      if (v.entryCount != read.entries.length) {
        return const AttemptLogOutcome.failure(AttemptLogCode.ioFailure,
            'The attempt log changed while it was being read; try again.');
      }
      return AttemptLogOutcome.success(AttemptAnalysisReport(
        entryCount: read.entries.length,
        logFingerprint: read.lastHash,
        findings: List<AttemptFinding>.unmodifiable(
            [for (final e in extracts.value!) analyze(e, read.entries)]),
      ));
    } catch (e) {
      return AttemptLogOutcome.failure(
          AttemptLogCode.ioFailure, 'Analyzing the attempt log failed: $e');
    }
  }

  Future<AttemptLogOutcome<AttemptFinding>> analyzeOne(int number) async {
    final all = await analyzeAll();
    if (!all.ok) return AttemptLogOutcome.failure(all.code, all.message);
    for (final f in all.value!.findings) {
      if (f.number == number) return AttemptLogOutcome.success(f);
    }
    return const AttemptLogOutcome.failure(
        AttemptLogCode.notFound, 'No such attempt.');
  }

  /// دالة نقية: تحلل بيانات محاولة واحدة وتربطها بمدخلات السجل الخاصة بها.
  static AttemptFinding analyze(
      AttemptExtract e, List<AttemptLogEntryRef> allEntries) {
    final cls = NasiyahAttemptClassifier.classify(e);
    final mine = allEntries.where((r) => r.attempt == e.number).toList()
      ..sort((a, b) => a.seq.compareTo(b.seq));
    final supporting = [
      for (final r in mine)
        if (r.type == 'started' || r.type == 'finished') r
    ];
    final related = [
      for (final r in mine)
        if (r.type == 'linked' || r.type == 'note') r
    ];
    final hasNotes = mine.any((r) => r.type == 'note');

    final reasons = <String>[];
    var confidence = AnalysisConfidence.low;
    AttemptInsufficiency? insufficiency;

    switch (cls.category) {
      case AttemptCategory.success:
        final strong = e.tests.any((t) =>
            t.status == AttemptTestStatus.passed &&
            (t.kind == AttemptTestKind.real || t.kind == AttemptTestKind.dart));
        if (strong) {
          confidence = AnalysisConfidence.high;
          reasons.add('Recorded success; at least one passed test is real or '
              'dart, and no test failed or was skipped.');
        } else {
          confidence = AnalysisConfidence.medium;
          reasons.add('Recorded success, but every passed test is a model or '
              'other kind (a simulation does not prove the code itself).');
        }
        break;
      case AttemptCategory.testFailure:
        confidence = AnalysisConfidence.high;
        reasons.add('A test is recorded with status failed (a structured '
            'record, not free text).');
        break;
      case AttemptCategory.codeFailure:
      case AttemptCategory.environmentIssue:
        final n = _independentSources(cls.evidence);
        if (n >= 2) {
          confidence = AnalysisConfidence.medium;
          reasons.add('$n independent recorded sources agree, but the '
              'evidence is explicit free text matched by pattern, never '
              'enough for high confidence.');
        } else {
          confidence = AnalysisConfidence.low;
          reasons.add('Only one recorded source (free text) supports this '
              'category.');
        }
        break;
      case AttemptCategory.insufficientData:
        confidence = AnalysisConfidence.low;
        if (e.result == AttemptState.inProgress) {
          insufficiency = AttemptInsufficiency.notFinished;
          reasons.add('No result was recorded for this attempt.');
        } else if (cls.candidates.length > 1) {
          insufficiency = AttemptInsufficiency.conflictingEvidence;
          reasons.add('Evidence points to more than one category '
              '(${cls.candidates.map((c) => c.name).join(', ')}); none was '
              'preferred.');
        } else if (e.result == AttemptState.success) {
          insufficiency = AttemptInsufficiency.inconsistentRecord;
          reasons.add('The record says success but its tests or errors do '
              'not support it.');
        } else {
          insufficiency = AttemptInsufficiency.noExplicitEvidence;
          reasons.add('The recorded data gives no explicit evidence of any '
              'category.');
        }
        break;
    }

    if (hasNotes && confidence == AnalysisConfidence.high) {
      confidence = AnalysisConfidence.medium;
      reasons.add('The attempt has note entries (possible corrections) that '
          'were not interpreted, so confidence is capped at medium.');
    }

    final sufficient = cls.category != AttemptCategory.insufficientData;
    final summary = sufficient
        ? 'Recorded data is associated with ${cls.category.name} '
            '(confidence: ${confidence.name}). ${AttemptFinding.causeNote}'
        : 'Evidence is insufficient to assign a category '
            '(${insufficiency!.name}). ${AttemptFinding.causeNote}';

    return AttemptFinding(
      number: e.number,
      goal: e.goal,
      category: cls.category,
      confidence: confidence,
      confidenceReasons: List<String>.unmodifiable(reasons),
      evidenceSufficient: sufficient,
      insufficiency: insufficiency,
      evidence: cls.evidence,
      candidates: cls.candidates,
      supportingEntries: List<AttemptLogEntryRef>.unmodifiable(supporting),
      relatedEntries: List<AttemptLogEntryRef>.unmodifiable(related),
      summary: summary,
    );
  }

  /// عدد المصادر المسجلة المستقلة لأدلة النص. تفصيل اختبار غير مُشغَّل يُحسب
  /// مصدرين: النص + حالة notRun المنظَّمة المتفقة معه.
  static int _independentSources(List<AttemptEvidence> evidence) {
    final keys = <String>{};
    for (final ev in evidence) {
      if (ev.pattern == null) continue;
      keys.add('${ev.source.name}|${ev.testName}|${ev.text}');
      if (ev.source == AttemptEvidenceSource.notRunTest) {
        keys.add('status|${ev.testName}');
      }
    }
    return keys.length;
  }

  // ------------------------------------------------------------ read entries

  /// يقرأ ملفات المدخلات (قراءة فقط) ويتحقق من السلسلة بالصيغة نفسها:
  /// `SHA-256("prev\nseq\nbody")`.
  Future<_ReadEntries> _readEntries() async {
    final base = await _baseDirectory();
    final dir = Directory('${base.path}$_sep${NasiyahAttemptLog.folderName}'
        '$_sep${NasiyahAttemptLog.entriesFolder}');
    if (!await dir.exists()) {
      return _ReadEntries(const [], NasiyahAttemptLog.genesis, null);
    }
    final names = <String>[];
    await for (final f in dir.list(followLinks: false)) {
      final name = f.path.split(_sep).last;
      if (f is Link) return _ReadEntries.bad('Symbolic links are not allowed: $name');
      if (f is File && name.endsWith('.tmp')) continue; // بقايا كتابة منقطعة
      if (f is! File || !_entryName.hasMatch(name)) {
        return _ReadEntries.bad('Unexpected item in the log: $name');
      }
      names.add(name);
    }
    names.sort();

    final refs = <AttemptLogEntryRef>[];
    var prev = NasiyahAttemptLog.genesis;
    for (var i = 0; i < names.length; i++) {
      final seq = i + 1;
      final expectedName = '${seq.toString().padLeft(6, '0')}.json';
      if (names[i] != expectedName) {
        return _ReadEntries.bad('Entry sequence is broken: expected '
            '$expectedName but found ${names[i]}.');
      }
      final Object? raw;
      try {
        raw = jsonDecode(await File('${dir.path}$_sep${names[i]}').readAsString());
      } catch (e) {
        return _ReadEntries.bad('Entry ${names[i]}: unreadable ($e)');
      }
      if (raw is! Map ||
          raw['format'] != NasiyahAttemptLog.formatVersion ||
          raw['seq'] != seq ||
          raw['prev'] != prev) {
        return _ReadEntries.bad('Entry ${names[i]}: does not follow the '
            'previous entry');
      }
      final body = raw['body'];
      final hash = raw['hash'];
      if (body is! String || hash is! String) {
        return _ReadEntries.bad('Entry ${names[i]}: body or hash missing');
      }
      final expected =
          sha256.convert(utf8.encode('$prev\n$seq\n$body')).toString();
      if (expected != hash) {
        return _ReadEntries.bad('Entry ${names[i]}: fingerprint mismatch '
            '(the entry was changed)');
      }
      final Object? parsed;
      try {
        parsed = jsonDecode(body);
      } catch (_) {
        return _ReadEntries.bad('Entry ${names[i]}: body is not valid JSON');
      }
      if (parsed is! Map ||
          parsed['type'] is! String ||
          parsed['attempt'] is! int ||
          parsed['at'] is! String) {
        return _ReadEntries.bad('Entry ${names[i]}: body has no type, '
            'attempt or date');
      }
      refs.add(AttemptLogEntryRef(
        seq: seq,
        fileName: names[i],
        type: parsed['type'] as String,
        attempt: parsed['attempt'] as int,
        at: parsed['at'] as String,
        hash: hash,
      ));
      prev = hash;
    }
    return _ReadEntries(List<AttemptLogEntryRef>.unmodifiable(refs), prev, null);
  }
}

class _ReadEntries {
  _ReadEntries(this.entries, this.lastHash, this.problem);
  _ReadEntries.bad(String why)
      : entries = const [],
        lastHash = '',
        problem = why;
  final List<AttemptLogEntryRef> entries;
  final String lastHash;
  final String? problem;
}

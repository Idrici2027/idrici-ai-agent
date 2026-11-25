import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:path_provider/path_provider.dart';

/// C17 — سجل دائم لمحاولات التطوير التي تنفذها الناصية.
///
/// يسجل لكل محاولة: رقمها وتاريخها، هدفها وسبب اختيارها، الملفات التي تغيّرت،
/// الاختبارات ونتائجها الفعلية، النتيجة (نجاح / فشل / إيقاف) وسببها، وروابطها
/// بتقرير التطوير ونسخة ZIP الناتجة.
///
/// التخزين: ملفات JSON بالكتابة الذرية (ملف مؤقت ثم إعادة تسمية) وبصمات SHA-256
/// وبمجلد أساس قابل للحقن، أي نمط [NasiyahWorkspaceManager] نفسه. لا قاعدة
/// بيانات جديدة: قاعدة SQLite للدماغ يتحقق مدقق النسخ الاحتياطي من جداولها لكل
/// إصدار مخطط، فإضافة جدول إليها كانت ستغيّر صيغة النسخ الاحتياطي. المجلد
/// `nasiyah_attempt_log` شقيق لـ `nasiyah_workspaces` (لا داخله) كي لا يعدّه
/// `NasiyahWorkspaceManager.list()` نسخة عمل.
///
/// القواعد:
///  * السجل للإضافة فقط: لا تحديث ولا حذف ولا إعادة كتابة لمدخل قائم. تصحيح
///    معلومة يتم بإضافة ملاحظة ([addNote]) تظهر مع الأصل، لا بتغييره.
///  * كل مدخل يحمل بصمة تشمل بصمة سابقه (سلسلة)؛ أي تعديل أو حذف أو إعادة ترتيب
///    أو قطع للذيل يُكتشف، فيُرفض السجل (القراءة والإضافة) ولا يُصلَح تلقائياً.
///    هذا كشف تلاعب لا منع له: من يعيد حساب السلسلة كلها عمداً لا يوقفه هذا.
///  * رقم المحاولة دائم ومتسلسل ولا يُعاد استخدامه ولو فشلت المحاولة.
///  * النجاح لا يُسجَّل إلا إذا نُفِّذ اختبار واحد على الأقل وكلها نجحت؛ اختبار
///    فاشل أو غير مُشغَّل يمنع النجاح. محاولة بدأت ولم تنتهِ تبقى "قيد التنفيذ"
///    ولا تُحسب نجاحاً أبداً.
///  * النتيجة تُسجَّل مرة واحدة لكل محاولة.
///  * لا شبكة ولا GitHub ولا تعديل لأي ملف خارج مجلد السجل.

enum AttemptLogCode {
  ok,
  invalidInput,
  notFound,
  alreadyFinished,
  successRejected,
  corrupt,
  ioFailure,
}

class AttemptLogOutcome<T> {
  const AttemptLogOutcome._(this.code, this.message, this.value);
  const AttemptLogOutcome.success(T value, [String message = 'ok'])
      : this._(AttemptLogCode.ok, message, value);
  const AttemptLogOutcome.failure(AttemptLogCode code, String message)
      : this._(code, message, null);

  final AttemptLogCode code;
  final String message;
  final T? value;
  bool get ok => code == AttemptLogCode.ok;
}

enum AttemptOutcome { success, failure, stopped }

enum AttemptState { inProgress, success, failure, stopped }

enum AttemptTestStatus { passed, failed, notRun }

/// real: نُفِّذ على الملفات الفعلية؛ model: محاكاة للمنطق وليست الكود نفسه؛
/// dart: اختبارات `flutter test` الحقيقية؛ other: غير ذلك.
enum AttemptTestKind { real, model, dart, other }

enum AttemptFileChange { added, modified, removed }

enum AttemptLinkKind { report, package }

class AttemptChangedFile {
  const AttemptChangedFile(this.path, this.change);
  final String path;
  final AttemptFileChange change;
  Map<String, Object?> toJson() => {'path': path, 'change': change.name};
}

class AttemptTestResult {
  const AttemptTestResult({
    required this.name,
    required this.kind,
    required this.status,
    this.detail = '',
  });
  final String name;
  final AttemptTestKind kind;
  final AttemptTestStatus status;
  final String detail;
  Map<String, Object?> toJson() => {
        'name': name,
        'kind': kind.name,
        'status': status.name,
        'detail': detail,
      };
}

class AttemptLink {
  const AttemptLink({
    required this.kind,
    required this.path,
    required this.at,
    this.sha256,
  });
  final AttemptLinkKind kind;
  final String path;
  final String at;

  /// بصمة الملف وقت الربط (اختيارية)؛ تتيح التحقق لاحقاً أن الملف لم يتغير.
  final String? sha256;
}

class AttemptNote {
  const AttemptNote(this.at, this.text);
  final String at;
  final String text;
}

class AttemptRecord {
  const AttemptRecord({
    required this.number,
    required this.startedAt,
    required this.goal,
    required this.reason,
    required this.stepId,
    required this.workspaceId,
    required this.state,
    required this.finishedAt,
    required this.changedFiles,
    required this.tests,
    required this.failureReason,
    required this.stopReason,
    required this.links,
    required this.notes,
  });

  final int number;
  final String startedAt;
  final String goal;
  final String reason;
  final String? stepId;
  final String? workspaceId;
  final AttemptState state;
  final String? finishedAt;
  final List<AttemptChangedFile> changedFiles;
  final List<AttemptTestResult> tests;
  final String? failureReason;
  final String? stopReason;
  final List<AttemptLink> links;
  final List<AttemptNote> notes;

  bool get isSuccess => state == AttemptState.success;
  bool get isFinished => state != AttemptState.inProgress;
}

class AttemptLogVerification {
  const AttemptLogVerification({
    required this.ok,
    required this.entryCount,
    required this.problems,
    required this.headStale,
  });
  final bool ok;
  final int entryCount;
  final List<String> problems;

  /// المؤشر `head.json` متأخر عن آخر مدخل (انقطاع بين الكتابتين): السجل سليم
  /// ويُصلَح المؤشر عند الإضافة التالية.
  final bool headStale;
}

class NasiyahAttemptLog {
  NasiyahAttemptLog({
    Future<Directory> Function()? baseDirectory,
    DateTime Function()? clock,
    this.beforeHeadWrite,
  })  : _baseDirectory = baseDirectory ?? getApplicationSupportDirectory,
        _clock = clock ?? DateTime.now;

  static const String folderName = 'nasiyah_attempt_log';
  static const String entriesFolder = 'entries';
  static const String headName = 'head.json';
  static const int formatVersion = 1;
  static const int _maxText = 4000;
  static const int _maxItems = 5000;
  static final String genesis = List<String>.filled(64, '0').join();
  static final RegExp _entryName = RegExp(r'^\d{6}\.json$');
  static final RegExp _hex64 = RegExp(r'^[0-9a-f]{64}$');
  static final String _sep = Platform.pathSeparator;

  final Future<Directory> Function() _baseDirectory;
  final DateTime Function() _clock;

  /// نقطة حقن للاختبار: تُستدعى بعد كتابة المدخل وقبل كتابة `head.json`
  /// (لمحاكاة انقطاع بين الكتابتين).
  final Future<void> Function()? beforeHeadWrite;

  Future<void> _tail = Future<void>.value();

  // ------------------------------------------------------------ write API

  /// يبدأ محاولة جديدة برقم دائم تالٍ. تبقى "قيد التنفيذ" حتى [finish].
  Future<AttemptLogOutcome<AttemptRecord>> begin({
    required String goal,
    required String reason,
    String? stepId,
    String? workspaceId,
  }) {
    return _append((state) => {
          'type': 'started',
          'attempt': state.length + 1,
          'at': _now(),
          'goal': goal.trim(),
          'reason': reason.trim(),
          'stepId': _blankToNull(stepId),
          'workspaceId': _blankToNull(workspaceId),
        });
  }

  /// يسجل نتيجة المحاولة (مرة واحدة فقط).
  ///  * success: يلزم اختبار واحد على الأقل وكلها [AttemptTestStatus.passed].
  ///  * failure: يلزم [failureReason].
  ///  * stopped: يلزم [stopReason].
  Future<AttemptLogOutcome<AttemptRecord>> finish(
    int attempt, {
    required AttemptOutcome outcome,
    List<AttemptChangedFile> changedFiles = const [],
    List<AttemptTestResult> tests = const [],
    String? failureReason,
    String? stopReason,
  }) {
    return _append((state) => {
          'type': 'finished',
          'attempt': attempt,
          'at': _now(),
          'outcome': outcome.name,
          'changedFiles': [for (final f in changedFiles) f.toJson()],
          'tests': [for (final t in tests) t.toJson()],
          'failureReason': _blankToNull(failureReason),
          'stopReason': _blankToNull(stopReason),
        });
  }

  /// يربط المحاولة بتقرير التطوير أو بنسخة ZIP الناتجة (مسار نسبي آمن).
  Future<AttemptLogOutcome<AttemptRecord>> link(
    int attempt, {
    required AttemptLinkKind kind,
    required String path,
    String? sha256,
  }) {
    return _append((state) => {
          'type': 'linked',
          'attempt': attempt,
          'at': _now(),
          'linkKind': kind.name,
          'path': path,
          'sha256': sha256,
        });
  }

  /// كـ [link] لكن يحسب بصمة [file] الآن ويسجلها.
  Future<AttemptLogOutcome<AttemptRecord>> linkFile(
    int attempt, {
    required AttemptLinkKind kind,
    required String relativePath,
    required File file,
  }) async {
    try {
      if (!await file.exists()) {
        return const AttemptLogOutcome.failure(
            AttemptLogCode.invalidInput, 'The file to link does not exist.');
      }
      final digest = (await sha256.bind(file.openRead()).first).toString();
      return await link(attempt, kind: kind, path: relativePath, sha256: digest);
    } catch (e) {
      return AttemptLogOutcome.failure(
          AttemptLogCode.ioFailure, 'Could not fingerprint the file: $e');
    }
  }

  /// يضيف ملاحظة (تصحيح أو توضيح). الأصل لا يتغير ويبقى ظاهراً.
  Future<AttemptLogOutcome<AttemptRecord>> addNote(int attempt, String text) {
    return _append((state) => {
          'type': 'note',
          'attempt': attempt,
          'at': _now(),
          'text': text.trim(),
        });
  }

  /// كل محاولة بدأت ولم تنتهِ (مثلاً انقطع التطبيق) تُسجَّل "موقوفة" بسبب
  /// صريح؛ لا تُسجَّل نجاحاً أبداً. تُستدعى صراحةً من المنادي لا تلقائياً.
  Future<AttemptLogOutcome<List<AttemptRecord>>> closeInterrupted({
    String reason = 'Interrupted: no finish record was written for this attempt.',
  }) async {
    final all = await attempts();
    if (!all.ok) return AttemptLogOutcome.failure(all.code, all.message);
    final closed = <AttemptRecord>[];
    for (final a in all.value!) {
      if (a.state != AttemptState.inProgress) continue;
      final r = await finish(a.number,
          outcome: AttemptOutcome.stopped, stopReason: reason);
      if (!r.ok) return AttemptLogOutcome.failure(r.code, r.message);
      closed.add(r.value!);
    }
    return AttemptLogOutcome.success(closed);
  }

  // ------------------------------------------------------------ read API

  /// كل المحاولات بترتيب أرقامها. يُرفض السجل التالف كاملاً (لا قراءة جزئية).
  Future<AttemptLogOutcome<List<AttemptRecord>>> attempts() async {
    try {
      final loaded = await _load();
      if (loaded.problems.isNotEmpty) {
        return AttemptLogOutcome.failure(AttemptLogCode.corrupt,
            'The attempt log is damaged: ${loaded.problems.first}');
      }
      final numbers = loaded.state.keys.toList()..sort();
      return AttemptLogOutcome.success(
          [for (final n in numbers) loaded.state[n]!.toRecord()]);
    } catch (e) {
      return AttemptLogOutcome.failure(
          AttemptLogCode.ioFailure, 'Reading the attempt log failed: $e');
    }
  }

  Future<AttemptLogOutcome<AttemptRecord>> attempt(int number) async {
    final all = await attempts();
    if (!all.ok) return AttemptLogOutcome.failure(all.code, all.message);
    for (final a in all.value!) {
      if (a.number == number) return AttemptLogOutcome.success(a);
    }
    return const AttemptLogOutcome.failure(
        AttemptLogCode.notFound, 'No such attempt.');
  }

  /// يفحص السلسلة والمؤشر دون تغيير شيء.
  Future<AttemptLogVerification> verify() async {
    try {
      final l = await _load();
      return AttemptLogVerification(
          ok: l.problems.isEmpty,
          entryCount: l.count,
          problems: l.problems,
          headStale: l.headStale);
    } catch (e) {
      return AttemptLogVerification(
          ok: false,
          entryCount: 0,
          problems: ['Verification failed: $e'],
          headStale: false);
    }
  }

  // ------------------------------------------------------------ append core

  String _now() => _clock().toUtc().toIso8601String();

  Future<AttemptLogOutcome<AttemptRecord>> _append(
      Map<String, Object?> Function(Map<int, _Attempt> state) make) {
    final run = _tail.then((_) => _appendLocked(make));
    _tail = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  Future<AttemptLogOutcome<AttemptRecord>> _appendLocked(
      Map<String, Object?> Function(Map<int, _Attempt> state) make) async {
    try {
      final loaded = await _load();
      if (loaded.problems.isNotEmpty) {
        return AttemptLogOutcome.failure(
            AttemptLogCode.corrupt,
            'The attempt log is damaged and was left unchanged: '
            '${loaded.problems.first}');
      }
      final body = make(loaded.state);
      final err = _apply(loaded.state, body);
      if (err != null) return AttemptLogOutcome.failure(err.code, err.message);

      final bodyText = jsonEncode(body);
      final seq = loaded.count + 1;
      final prev = loaded.count == 0 ? genesis : loaded.lastHash;
      final hash = _entryHash(prev, seq, bodyText);
      await _writeEntry(seq, prev, bodyText, hash);
      if (beforeHeadWrite != null) await beforeHeadWrite!();
      await _writeHead(seq, hash);
      final number = body['attempt'] as int;
      return AttemptLogOutcome.success(loaded.state[number]!.toRecord());
    } catch (e) {
      return AttemptLogOutcome.failure(
          AttemptLogCode.ioFailure, 'Writing the attempt log failed: $e');
    }
  }

  // ------------------------------------------------------------ storage

  Future<Directory> _logDir() async {
    final base = await _baseDirectory();
    return Directory('${base.path}$_sep$folderName');
  }

  Future<Directory> _entriesDir() async {
    final d = await _logDir();
    return Directory('${d.path}$_sep$entriesFolder');
  }

  static String _entryFileName(int seq) => '${seq.toString().padLeft(6, '0')}.json';

  static String _entryHash(String prev, int seq, String bodyText) =>
      sha256.convert(utf8.encode('$prev\n$seq\n$bodyText')).toString();

  Future<void> _writeEntry(
      int seq, String prev, String bodyText, String hash) async {
    final dir = await _entriesDir();
    await dir.create(recursive: true);
    final target = File('${dir.path}$_sep${_entryFileName(seq)}');
    if (await target.exists()) {
      throw StateError('Entry $seq already exists; refusing to overwrite it.');
    }
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'format': formatVersion,
          'seq': seq,
          'prev': prev,
          'body': bodyText,
          'hash': hash,
        }),
        flush: true);
    await tmp.rename(target.path);
  }

  Future<void> _writeHead(int seq, String hash) async {
    final dir = await _logDir();
    await dir.create(recursive: true);
    final target = File('${dir.path}$_sep$headName');
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsString(
        jsonEncode({'format': formatVersion, 'seq': seq, 'hash': hash}),
        flush: true);
    await tmp.rename(target.path);
  }

  /// يقرأ كل المدخلات ويتحقق من السلسلة والدلالات ويعيد الحالة المطوية.
  Future<_Loaded> _load() async {
    final problems = <String>[];
    final state = <int, _Attempt>{};
    final hashes = <String>[];
    final dir = await _entriesDir();
    final names = <String>[];
    if (await dir.exists()) {
      await for (final e in dir.list(followLinks: false)) {
        final name = e.path.split(_sep).last;
        if (e is Link) {
          problems.add('Symbolic links are not allowed: $name');
          continue;
        }
        if (e is File && name.endsWith('.tmp')) continue; // بقايا كتابة منقطعة
        if (e is! File || !_entryName.hasMatch(name)) {
          problems.add('Unexpected item in the log: $name');
          continue;
        }
        names.add(name);
      }
      names.sort();
    }

    for (var i = 0; i < names.length && problems.isEmpty; i++) {
      final seq = i + 1;
      if (names[i] != _entryFileName(seq)) {
        problems.add('Entry sequence is broken: expected ${_entryFileName(seq)}'
            ' but found ${names[i]}.');
        break;
      }
      final prev = i == 0 ? genesis : hashes[i - 1];
      final checked =
          await _checkEntry(File('${dir.path}$_sep${names[i]}'), seq, prev, state);
      if (checked.$1 != null) {
        problems.add('Entry ${_entryFileName(seq)}: ${checked.$1}');
        break;
      }
      hashes.add(checked.$2);
    }

    var headStale = false;
    if (problems.isEmpty) {
      final head = await _readHead();
      final count = hashes.length;
      if (head == null) {
        if (await File('${(await _logDir()).path}$_sep$headName').exists()) {
          problems.add('The head pointer is unreadable.');
        } else if (count > 0) {
          headStale = true; // مؤشر مفقود: يُعاد بناؤه عند الإضافة التالية
        }
      } else {
        final hSeq = head.$1;
        final hHash = head.$2;
        if (hSeq > count) {
          problems.add('The log was truncated: the head points to entry '
              '$hSeq but only $count exist.');
        } else if (hSeq == 0) {
          if (count > 0) headStale = true;
        } else if (hashes[hSeq - 1] != hHash) {
          problems.add('The head pointer does not match entry $hSeq.');
        } else if (hSeq < count) {
          headStale = true;
        }
      }
    }
    return _Loaded(
      problems: problems,
      state: state,
      count: hashes.length,
      lastHash: hashes.isEmpty ? genesis : hashes.last,
      headStale: headStale,
    );
  }

  /// يعيد (سبب الرفض أو null، بصمة المدخل).
  Future<(String?, String)> _checkEntry(
      File f, int seq, String prev, Map<int, _Attempt> state) async {
    final Object? raw;
    try {
      raw = jsonDecode(await f.readAsString());
    } catch (e) {
      return ('unreadable ($e)', '');
    }
    if (raw is! Map) return ('not an object', '');
    if (raw['format'] != formatVersion) return ('unsupported format', '');
    if (raw['seq'] != seq) return ('sequence number does not match its file', '');
    if (raw['prev'] != prev) return ('does not follow the previous entry', '');
    final bodyText = raw['body'];
    final hash = raw['hash'];
    if (bodyText is! String || hash is! String) return ('body or hash missing', '');
    if (_entryHash(prev, seq, bodyText) != hash) {
      return ('fingerprint mismatch (the entry was changed)', '');
    }
    final Object? body;
    try {
      body = jsonDecode(bodyText);
    } catch (e) {
      return ('body is not valid JSON', '');
    }
    if (body is! Map<String, dynamic>) return ('body is not an object', '');
    final err = _apply(state, Map<String, Object?>.of(body));
    if (err != null) return ('invalid record: ${err.message}', '');
    return (null, hash);
  }

  Future<(int, String)?> _readHead() async {
    final f = File('${(await _logDir()).path}$_sep$headName');
    if (!await f.exists()) return null;
    try {
      final raw = jsonDecode(await f.readAsString());
      if (raw is! Map || raw['format'] != formatVersion) return null;
      final s = raw['seq'];
      final h = raw['hash'];
      if (s is! int || h is! String || s < 0) return null;
      return (s, h);
    } catch (_) {
      return null;
    }
  }

  // ------------------------------------------------------------ rules

  /// يطبق مدخلاً على الحالة بعد التحقق منه؛ يعيد null أو سبب الرفض.
  /// نفس القواعد تُستعمل عند الإضافة وعند إعادة التشغيل من القرص.
  static _Err? _apply(Map<int, _Attempt> state, Map<String, Object?> b) {
    final n = b['attempt'];
    if (n is! int || n < 1) {
      return const _Err(AttemptLogCode.invalidInput, 'Attempt number is invalid.');
    }
    final at = b['at'];
    if (at is! String || DateTime.tryParse(at) == null) {
      return const _Err(AttemptLogCode.invalidInput, 'The date is invalid.');
    }
    switch (b['type']) {
      case 'started':
        return _applyStarted(state, b, n, at);
      case 'finished':
        return _applyFinished(state, b, n, at);
      case 'linked':
        return _applyLinked(state, b, n, at);
      case 'note':
        return _applyNote(state, b, n, at);
      default:
        return const _Err(AttemptLogCode.invalidInput, 'Unknown record type.');
    }
  }

  static _Err? _applyStarted(
      Map<int, _Attempt> state, Map<String, Object?> b, int n, String at) {
    if (n != state.length + 1) {
      return _Err(AttemptLogCode.invalidInput,
          'Attempt numbers must be consecutive: expected ${state.length + 1}.');
    }
    final goal = _text(b['goal']);
    final reason = _text(b['reason']);
    if (goal == null) {
      return const _Err(AttemptLogCode.invalidInput, 'A goal is required.');
    }
    if (reason == null) {
      return const _Err(
          AttemptLogCode.invalidInput, 'The reason for choosing it is required.');
    }
    final stepId = b['stepId'];
    final workspaceId = b['workspaceId'];
    if (stepId != null && _text(stepId, 200) == null) {
      return const _Err(AttemptLogCode.invalidInput, 'stepId is invalid.');
    }
    if (workspaceId != null && _text(workspaceId, 200) == null) {
      return const _Err(AttemptLogCode.invalidInput, 'workspaceId is invalid.');
    }
    state[n] = _Attempt(
        n, at, goal, reason, stepId as String?, workspaceId as String?);
    return null;
  }

  static _Err? _applyFinished(
      Map<int, _Attempt> state, Map<String, Object?> b, int n, String at) {
    final a = state[n];
    if (a == null) {
      return const _Err(AttemptLogCode.notFound, 'No such attempt.');
    }
    if (a.outcome != null) {
      return const _Err(AttemptLogCode.alreadyFinished,
          'This attempt already has a recorded result; it cannot be changed.');
    }
    final outcome = _enumByName(AttemptOutcome.values, b['outcome']);
    if (outcome == null) {
      return const _Err(AttemptLogCode.invalidInput, 'The outcome is invalid.');
    }
    final files = _parseFiles(b['changedFiles']);
    if (files == null) {
      return const _Err(
          AttemptLogCode.invalidInput, 'The changed-files list is invalid.');
    }
    final tests = _parseTests(b['tests']);
    if (tests == null) {
      return const _Err(AttemptLogCode.invalidInput, 'The test list is invalid.');
    }
    final failureRaw = b['failureReason'];
    final stopRaw = b['stopReason'];
    final failure = failureRaw == null ? null : _text(failureRaw);
    final stop = stopRaw == null ? null : _text(stopRaw);
    if ((failureRaw != null && failure == null) ||
        (stopRaw != null && stop == null)) {
      return const _Err(AttemptLogCode.invalidInput, 'A reason is invalid.');
    }
    switch (outcome) {
      case AttemptOutcome.success:
        if (failure != null || stop != null) {
          return const _Err(AttemptLogCode.invalidInput,
              'A success cannot carry a failure or stop reason.');
        }
        if (tests.isEmpty) {
          return const _Err(AttemptLogCode.successRejected,
              'A success needs at least one recorded test result.');
        }
        for (final t in tests) {
          if (t.status == AttemptTestStatus.failed) {
            return _Err(AttemptLogCode.successRejected,
                'Cannot record success: test "${t.name}" failed.');
          }
          if (t.status == AttemptTestStatus.notRun) {
            return _Err(AttemptLogCode.successRejected,
                'Cannot record success: test "${t.name}" was not run.');
          }
        }
        break;
      case AttemptOutcome.failure:
        if (failure == null || stop != null) {
          return const _Err(AttemptLogCode.invalidInput,
              'A failure needs a failure reason (and no stop reason).');
        }
        break;
      case AttemptOutcome.stopped:
        if (stop == null || failure != null) {
          return const _Err(AttemptLogCode.invalidInput,
              'A stopped attempt needs a stop reason (and no failure reason).');
        }
        break;
    }
    a
      ..outcome = outcome
      ..finishedAt = at
      ..changedFiles = files
      ..tests = tests
      ..failureReason = failure
      ..stopReason = stop;
    return null;
  }

  static _Err? _applyLinked(
      Map<int, _Attempt> state, Map<String, Object?> b, int n, String at) {
    final a = state[n];
    if (a == null) {
      return const _Err(AttemptLogCode.notFound, 'No such attempt.');
    }
    final kind = _enumByName(AttemptLinkKind.values, b['linkKind']);
    if (kind == null) {
      return const _Err(AttemptLogCode.invalidInput, 'The link kind is invalid.');
    }
    final path = b['path'];
    if (path is! String || _safeRelative(path) == null) {
      return const _Err(AttemptLogCode.invalidInput,
          'The link path must be relative and stay inside the project.');
    }
    final digest = b['sha256'];
    if (digest != null && (digest is! String || !_hex64.hasMatch(digest))) {
      return const _Err(AttemptLogCode.invalidInput,
          'sha256 must be 64 lowercase hex characters.');
    }
    a.links.add(AttemptLink(
        kind: kind, path: path, at: at, sha256: digest as String?));
    return null;
  }

  static _Err? _applyNote(
      Map<int, _Attempt> state, Map<String, Object?> b, int n, String at) {
    final a = state[n];
    if (a == null) {
      return const _Err(AttemptLogCode.notFound, 'No such attempt.');
    }
    final text = _text(b['text']);
    if (text == null) {
      return const _Err(AttemptLogCode.invalidInput, 'The note is empty.');
    }
    a.notes.add(AttemptNote(at, text));
    return null;
  }

  // ------------------------------------------------------------ helpers

  static String? _blankToNull(String? v) {
    final t = v?.trim();
    return (t == null || t.isEmpty) ? null : t;
  }

  static String? _text(Object? v, [int max = _maxText]) {
    if (v is! String || v.trim().isEmpty || v.length > max) return null;
    return v;
  }

  static T? _enumByName<T extends Enum>(List<T> values, Object? raw) {
    if (raw is! String) return null;
    for (final v in values) {
      if (v.name == raw) return v;
    }
    return null;
  }

  static List<AttemptChangedFile>? _parseFiles(Object? raw) {
    if (raw is! List || raw.length > _maxItems) return null;
    final out = <AttemptChangedFile>[];
    for (final e in raw) {
      if (e is! Map) return null;
      final path = e['path'];
      final change = _enumByName(AttemptFileChange.values, e['change']);
      if (path is! String || _safeRelative(path) == null || change == null) {
        return null;
      }
      out.add(AttemptChangedFile(path, change));
    }
    return out;
  }

  static List<AttemptTestResult>? _parseTests(Object? raw) {
    if (raw is! List || raw.length > _maxItems) return null;
    final out = <AttemptTestResult>[];
    for (final e in raw) {
      if (e is! Map) return null;
      final name = _text(e['name'], 300);
      final kind = _enumByName(AttemptTestKind.values, e['kind']);
      final status = _enumByName(AttemptTestStatus.values, e['status']);
      final detail = e['detail'];
      if (name == null || kind == null || status == null) return null;
      if (detail != null && (detail is! String || detail.length > _maxText)) {
        return null;
      }
      out.add(AttemptTestResult(
          name: name,
          kind: kind,
          status: status,
          detail: (detail as String?) ?? ''));
    }
    return out;
  }

  /// مسار نسبي آمن (فواصل `/`) أو null — نفس قاعدة NasiyahWorkspaceManager.
  static String? _safeRelative(String p) {
    if (p.isEmpty || p.startsWith('/') || p.contains('\\') || p.contains('\u0000')) {
      return null;
    }
    if (RegExp(r'^[A-Za-z]:').hasMatch(p)) return null;
    for (final s in p.split('/')) {
      if (s.isEmpty || s == '.' || s == '..') return null;
    }
    return p;
  }
}

class _Err {
  const _Err(this.code, this.message);
  final AttemptLogCode code;
  final String message;
}

class _Loaded {
  const _Loaded({
    required this.problems,
    required this.state,
    required this.count,
    required this.lastHash,
    required this.headStale,
  });
  final List<String> problems;
  final Map<int, _Attempt> state;
  final int count;
  final String lastHash;
  final bool headStale;
}

class _Attempt {
  _Attempt(this.number, this.startedAt, this.goal, this.reason, this.stepId,
      this.workspaceId);
  final int number;
  final String startedAt;
  final String goal;
  final String reason;
  final String? stepId;
  final String? workspaceId;
  AttemptOutcome? outcome;
  String? finishedAt;
  String? failureReason;
  String? stopReason;
  List<AttemptChangedFile> changedFiles = const [];
  List<AttemptTestResult> tests = const [];
  final List<AttemptLink> links = [];
  final List<AttemptNote> notes = [];

  AttemptRecord toRecord() {
    final o = outcome;
    return AttemptRecord(
      number: number,
      startedAt: startedAt,
      goal: goal,
      reason: reason,
      stepId: stepId,
      workspaceId: workspaceId,
      state: o == null
          ? AttemptState.inProgress
          : (o == AttemptOutcome.success
              ? AttemptState.success
              : (o == AttemptOutcome.failure
                  ? AttemptState.failure
                  : AttemptState.stopped)),
      finishedAt: finishedAt,
      changedFiles: List<AttemptChangedFile>.unmodifiable(changedFiles),
      tests: List<AttemptTestResult>.unmodifiable(tests),
      failureReason: failureReason,
      stopReason: stopReason,
      links: List<AttemptLink>.unmodifiable(links),
      notes: List<AttemptNote>.unmodifiable(notes),
    );
  }
}

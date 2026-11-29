import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:path_provider/path_provider.dart';

/// C11 — أساس بيئة تطوير معزولة للناصية: نسخة عمل منفصلة عن النسخة المستقرة.
///
/// القواعد:
///  * النسخة المستقرة (المصدر) تُقرأ فقط؛ لا تُكتب ولا تُحذف ولا يُنقل شيء إليها.
///  * التعديل لا يتم إلا عبر [NasiyahWorkspaceManager.writeFile] داخل `source/`
///    لنسخة العمل (مسارات نسبية آمنة)، فلا طريق لكتابة المستقرة من هنا.
///  * كل نسخة عمل لها سجل `workspace.json` يحدد مصدرها وبصمته وبصمات ملفاتها.
///  * النسخة غير المكتملة (`.partial` أو بلا سجل) أو التالفة (بصمة لا تطابق)
///    تُرفض ولا تُستخدم.
///  * التخلص من نسخة العمل يحذف مجلدها وحده.
///  * لا شبكة ولا GitHub ولا نشر ولا رفع ولا تعديل تلقائي على المشروع.
///
/// يعيد استخدام أنماط الملفات الموجودة: مجلد أساس قابل للحقن بافتراضي
/// `getApplicationSupportDirectory` (كما في FileSafSelectionStore)، وبصمات SHA-256
/// من حزمة crypto، وبناء الجلسة في مجلد مؤقت ثم إعادة تسميته (كما في backup_staging).

enum WorkspaceCode {
  ok,
  invalidId,
  invalidSource,
  sourceOverlap,
  sourceChanged,
  copyMismatch,
  alreadyExists,
  notFound,
  incomplete,
  corrupt,
  unsafePath,
  ioFailure,
}

class WorkspaceOutcome<T> {
  const WorkspaceOutcome._(this.code, this.message, this.value);
  const WorkspaceOutcome.success(T value, [String message = 'ok'])
      : this._(WorkspaceCode.ok, message, value);
  const WorkspaceOutcome.failure(WorkspaceCode code, String message)
      : this._(code, message, null);

  final WorkspaceCode code;
  final String message;
  final T? value;
  bool get ok => code == WorkspaceCode.ok;
}

enum WorkspaceStatus { ready, incomplete, corrupt }

class WorkspaceInspection {
  const WorkspaceInspection(this.id, this.status, this.reason, {this.workspace});
  final String id;
  final WorkspaceStatus status;
  final String reason;
  final NasiyahWorkspace? workspace;
  bool get usable => status == WorkspaceStatus.ready && workspace != null;
}

class NasiyahWorkspace {
  const NasiyahWorkspace({
    required this.id,
    required this.createdAt,
    required this.sourcePath,
    required this.sourceLabel,
    required this.sourceFingerprint,
    required this.fileCount,
    required this.totalBytes,
    required this.baseline,
    required this.current,
    required this.rootPath,
    this.archiveRoot,
  });

  final String id;
  final String createdAt;
  final String sourcePath;
  final String sourceLabel;
  final String sourceFingerprint;
  final int fileCount;
  final int totalBytes;
  final Map<String, String> baseline;
  final Map<String, String> current;

  /// مجلد نسخة العمل (يحوي `source/` و`workspace.json`).
  final String rootPath;

  /// C58: اسم المجلد الجذري الواحد الذي كان يضم ملفات الأرشيف المستورد (أُزيل عند
  /// الاستخراج). null إن لم يكن للأرشيف جذر واحد أو إن سُجّلت النسخة قبل C58.
  /// يُستعمل عند تصدير ZIP كي تبقى بنية الأرشيف كما استُورد.
  final String? archiveRoot;

  /// مجلد الملفات القابلة للتعديل داخل نسخة العمل.
  String get filesPath => '$rootPath${Platform.pathSeparator}source';

  /// الملفات المختلفة عن الأصل (أُضيفت أو عُدّلت أو حُذفت عبر writeFile).
  List<String> get changedFiles {
    final all = {...baseline.keys, ...current.keys};
    final out = [
      for (final k in all)
        if (baseline[k] != current[k]) k
    ]..sort();
    return out;
  }
}

class NasiyahWorkspaceManager {
  NasiyahWorkspaceManager({
    Future<Directory> Function()? baseDirectory,
    DateTime Function()? clock,
    this.beforeFinalize,
  })  : _baseDirectory = baseDirectory ?? getApplicationSupportDirectory,
        _clock = clock ?? DateTime.now;

  static const String rootFolderName = 'nasiyah_workspaces';
  static const String manifestName = 'workspace.json';
  static const String filesFolder = 'source';
  static const String partialSuffix = '.partial';
  static const int formatVersion = 1;
  static final RegExp _idPattern = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

  final Future<Directory> Function() _baseDirectory;
  final DateTime Function() _clock;

  /// نقطة حقن للاختبار: تُستدعى قبل إعادة التسمية النهائية (للفشل المتعمَّد).
  final Future<void> Function()? beforeFinalize;

  int _counter = 0;
  static final String _sep = Platform.pathSeparator;

  Future<Directory> _root() async {
    final base = await _baseDirectory();
    return Directory('${base.path}$_sep$rootFolderName');
  }

  // ------------------------------------------------------------ create

  /// ينسخ [stableSource] (للقراءة فقط) إلى نسخة عمل جديدة ويسجّل مصدرها.
  /// عند أي فشل لا يبقى مجلد نهائي، ولا يُمسّ المصدر.
  Future<WorkspaceOutcome<NasiyahWorkspace>> create({
    required Directory stableSource,
    required String sourceLabel,
    String? id,
    String? archiveRoot,
  }) async {
    final wsId = id ?? _newId();
    if (!_idPattern.hasMatch(wsId)) {
      return const WorkspaceOutcome.failure(
          WorkspaceCode.invalidId, 'Workspace id must match [A-Za-z0-9_-]{1,64}.');
    }
    Directory? partial;
    try {
      if (!await stableSource.exists()) {
        return const WorkspaceOutcome.failure(
            WorkspaceCode.invalidSource, 'The stable source folder does not exist.');
      }
      final root = await _root();
      final srcReal = await stableSource.resolveSymbolicLinks();
      // التحقق من التداخل قبل إنشاء أي شيء، كي لا يُمسّ المصدر حتى عند الرفض.
      final baseDir = await _baseDirectory();
      final baseReal = await baseDir.exists()
          ? await baseDir.resolveSymbolicLinks()
          : baseDir.absolute.path;
      final rootReal = '$baseReal$_sep$rootFolderName';
      if (_inside(rootReal, srcReal) || _inside(srcReal, rootReal)) {
        return const WorkspaceOutcome.failure(WorkspaceCode.sourceOverlap,
            'The workspace area and the stable source must not contain each other.');
      }
      await root.create(recursive: true);
      final finalDir = Directory('${root.path}$_sep$wsId');
      partial = Directory('${finalDir.path}$partialSuffix');
      if (await finalDir.exists() || await partial.exists()) {
        return const WorkspaceOutcome.failure(
            WorkspaceCode.alreadyExists, 'A workspace with this id already exists.');
      }

      final before = await _hashTree(Directory(srcReal));
      if (before.error != null) {
        return WorkspaceOutcome.failure(WorkspaceCode.invalidSource, before.error!);
      }
      if (before.hashes.isEmpty) {
        return const WorkspaceOutcome.failure(
            WorkspaceCode.invalidSource, 'The stable source is empty.');
      }

      final filesDir = Directory('${partial.path}$_sep$filesFolder');
      await filesDir.create(recursive: true);
      for (final rel in before.hashes.keys) {
        final from = File('$srcReal$_sep${rel.replaceAll('/', _sep)}');
        final to = File('${filesDir.path}$_sep${rel.replaceAll('/', _sep)}');
        await to.parent.create(recursive: true);
        await from.openRead().pipe(to.openWrite());
      }

      final copied = await _hashTree(filesDir);
      if (copied.error != null || !_sameMap(copied.hashes, before.hashes)) {
        await _deleteQuietly(partial);
        return const WorkspaceOutcome.failure(WorkspaceCode.copyMismatch,
            'The copy does not match the source; nothing was kept.');
      }
      final after = await _hashTree(Directory(srcReal));
      if (after.error != null || !_sameMap(after.hashes, before.hashes)) {
        await _deleteQuietly(partial);
        return const WorkspaceOutcome.failure(WorkspaceCode.sourceChanged,
            'The stable source changed while it was being copied.');
      }

      final ws = NasiyahWorkspace(
        id: wsId,
        createdAt: _clock().toUtc().toIso8601String(),
        sourcePath: srcReal,
        sourceLabel: sourceLabel,
        sourceFingerprint: _fingerprint(before.hashes),
        fileCount: before.hashes.length,
        totalBytes: before.totalBytes,
        baseline: before.hashes,
        current: Map<String, String>.of(before.hashes),
        rootPath: finalDir.path,
        archiveRoot: _safeArchiveRoot(archiveRoot),
      );
      await _writeManifest(partial.path, ws);
      if (beforeFinalize != null) await beforeFinalize!();
      await partial.rename(finalDir.path);
      return WorkspaceOutcome.success(ws, 'Workspace created.');
    } catch (e) {
      if (partial != null) await _deleteQuietly(partial);
      return WorkspaceOutcome.failure(WorkspaceCode.ioFailure, 'Workspace creation failed: $e');
    }
  }

  // ------------------------------------------------------------ inspect/open

  /// يفحص نسخة عمل: ready / incomplete / corrupt. لا يغيّر شيئاً.
  Future<WorkspaceInspection> inspect(String id) async {
    if (!_idPattern.hasMatch(id)) {
      return WorkspaceInspection(id, WorkspaceStatus.corrupt, 'Invalid id.');
    }
    try {
      final root = await _root();
      if (await Directory('${root.path}$_sep$id$partialSuffix').exists()) {
        return WorkspaceInspection(
            id, WorkspaceStatus.incomplete, 'Unfinished (.partial) workspace.');
      }
      final dir = Directory('${root.path}$_sep$id');
      if (!await dir.exists()) {
        return WorkspaceInspection(id, WorkspaceStatus.incomplete, 'Workspace not found.');
      }
      final manifest = File('${dir.path}$_sep$manifestName');
      if (!await manifest.exists()) {
        return WorkspaceInspection(
            id, WorkspaceStatus.incomplete, 'Workspace record is missing.');
      }
      final NasiyahWorkspace ws;
      try {
        ws = _parseManifest(
            jsonDecode(await manifest.readAsString()), id, dir.path);
      } catch (e) {
        return WorkspaceInspection(
            id, WorkspaceStatus.corrupt, 'Workspace record is unreadable: $e');
      }
      final files = Directory(ws.filesPath);
      if (!await files.exists()) {
        return WorkspaceInspection(
            id, WorkspaceStatus.corrupt, 'The workspace files folder is missing.');
      }
      final now = await _hashTree(files);
      if (now.error != null) {
        return WorkspaceInspection(id, WorkspaceStatus.corrupt, now.error!);
      }
      for (final k in ws.current.keys) {
        if (!now.hashes.containsKey(k)) {
          return WorkspaceInspection(
              id, WorkspaceStatus.corrupt, 'File is missing: $k');
        }
        if (now.hashes[k] != ws.current[k]) {
          return WorkspaceInspection(
              id, WorkspaceStatus.corrupt, 'File does not match its fingerprint: $k');
        }
      }
      for (final k in now.hashes.keys) {
        if (!ws.current.containsKey(k)) {
          return WorkspaceInspection(
              id, WorkspaceStatus.corrupt, 'Unrecorded file: $k');
        }
      }
      return WorkspaceInspection(id, WorkspaceStatus.ready, 'ok', workspace: ws);
    } catch (e) {
      return WorkspaceInspection(id, WorkspaceStatus.corrupt, 'Inspection failed: $e');
    }
  }

  /// يعيد نسخة العمل فقط إن كانت سليمة؛ غير المكتملة أو التالفة تُرفض.
  Future<WorkspaceOutcome<NasiyahWorkspace>> open(String id) async {
    final i = await inspect(id);
    if (i.usable) return WorkspaceOutcome.success(i.workspace!);
    return WorkspaceOutcome.failure(
        i.status == WorkspaceStatus.incomplete
            ? (i.reason == 'Workspace not found.'
                ? WorkspaceCode.notFound
                : WorkspaceCode.incomplete)
            : WorkspaceCode.corrupt,
        'Workspace refused: ${i.reason}');
  }

  /// فحص كل نسخ العمل (وكذلك `.partial`).
  Future<List<WorkspaceInspection>> list() async {
    final root = await _root();
    if (!await root.exists()) return const [];
    final ids = <String>{};
    await for (final e in root.list(followLinks: false)) {
      if (e is! Directory) continue;
      var name = e.path.split(_sep).last;
      if (name.endsWith(partialSuffix)) {
        name = name.substring(0, name.length - partialSuffix.length);
      }
      ids.add(name);
    }
    final out = <WorkspaceInspection>[];
    for (final id in ids.toList()..sort()) {
      out.add(await inspect(id));
    }
    return out;
  }

  // ------------------------------------------------------------ edit

  /// الطريق الوحيد المسموح للتعديل: كتابة ملف داخل `source/` لنسخة العمل.
  /// يرفض المسارات الخارجة (.. ، مطلقة) وأي نسخة غير سليمة.
  Future<WorkspaceOutcome<NasiyahWorkspace>> writeFile(
      String id, String relativePath, List<int> bytes) async {
    final rel = _safeRelative(relativePath);
    if (rel == null) {
      return const WorkspaceOutcome.failure(
          WorkspaceCode.unsafePath, 'Path must be relative and stay inside the workspace.');
    }
    final opened = await open(id);
    if (!opened.ok) return opened;
    final ws = opened.value!;
    // F61: فحص الروابط الرمزية والمسار المحلول **عند الكتابة** نفسها.
    final link = linkProblem(ws.filesPath, rel);
    if (link != null) {
      return WorkspaceOutcome.failure(WorkspaceCode.unsafePath, link);
    }
    try {
      final target = File('${ws.filesPath}$_sep${rel.replaceAll('/', _sep)}');
      await target.parent.create(recursive: true);
      final linkAfter = linkProblem(ws.filesPath, rel);
      if (linkAfter != null) {
        return WorkspaceOutcome.failure(WorkspaceCode.unsafePath, linkAfter);
      }
      final tmp = File('${target.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(target.path);
      final current = Map<String, String>.of(ws.current)
        ..[rel] = sha256.convert(bytes).toString();
      final updated = NasiyahWorkspace(
        id: ws.id,
        createdAt: ws.createdAt,
        sourcePath: ws.sourcePath,
        sourceLabel: ws.sourceLabel,
        sourceFingerprint: ws.sourceFingerprint,
        fileCount: ws.fileCount,
        totalBytes: ws.totalBytes,
        baseline: ws.baseline,
        current: current,
        rootPath: ws.rootPath,
        archiveRoot: ws.archiveRoot,
      );
      await _writeManifest(ws.rootPath, updated);
      return WorkspaceOutcome.success(updated);
    } catch (e) {
      return WorkspaceOutcome.failure(WorkspaceCode.ioFailure, 'Write failed: $e');
    }
  }

  /// يحذف ملفاً داخل `source/` لنسخة العمل، **فقط** إن كان ملفاً جديداً (ليس من
  /// الأصل المسجَّل). يرفض حذف أي ملف أصلي أو مساراً غير آمن. يُستخدم للتراجع عن
  /// ملفات أُنشئت في هذه الجلسة (محرك تعديل الكود العام، F60).
  Future<WorkspaceOutcome<NasiyahWorkspace>> deleteFile(
      String id, String relativePath) async {
    final rel = _safeRelative(relativePath);
    if (rel == null) {
      return const WorkspaceOutcome.failure(
          WorkspaceCode.unsafePath, 'Path must be relative and stay inside the workspace.');
    }
    final opened = await open(id);
    if (!opened.ok) return opened;
    final ws = opened.value!;
    if (ws.baseline.containsKey(rel)) {
      return const WorkspaceOutcome.failure(WorkspaceCode.unsafePath,
          'Refusing to delete an original project file.');
    }
    final linkDel = linkProblem(ws.filesPath, rel);
    if (linkDel != null) {
      return WorkspaceOutcome.failure(WorkspaceCode.unsafePath, linkDel);
    }
    try {
      final target = File('${ws.filesPath}$_sep${rel.replaceAll('/', _sep)}');
      if (!await target.exists()) {
        return const WorkspaceOutcome.failure(
            WorkspaceCode.notFound, 'File not found in the workspace.');
      }
      await target.delete();
      final current = Map<String, String>.of(ws.current)..remove(rel);
      final updated = NasiyahWorkspace(
        id: ws.id,
        createdAt: ws.createdAt,
        sourcePath: ws.sourcePath,
        sourceLabel: ws.sourceLabel,
        sourceFingerprint: ws.sourceFingerprint,
        fileCount: ws.fileCount,
        totalBytes: ws.totalBytes,
        baseline: ws.baseline,
        current: current,
        rootPath: ws.rootPath,
        archiveRoot: ws.archiveRoot,
      );
      await _writeManifest(ws.rootPath, updated);
      return WorkspaceOutcome.success(updated);
    } catch (e) {
      return WorkspaceOutcome.failure(WorkspaceCode.ioFailure, 'Delete failed: $e');
    }
  }

  // ------------------------------------------------------------ source check

  /// هل ما زالت النسخة المستقرة كما كانت عند إنشاء نسخة العمل؟ (قراءة فقط)
  Future<WorkspaceOutcome<bool>> verifySourceUnchanged(String id) async {
    final opened = await open(id);
    if (!opened.ok) {
      return WorkspaceOutcome.failure(opened.code, opened.message);
    }
    final ws = opened.value!;
    final dir = Directory(ws.sourcePath);
    if (!await dir.exists()) {
      return const WorkspaceOutcome.failure(
          WorkspaceCode.sourceChanged, 'The stable source is no longer there.');
    }
    final now = await _hashTree(dir);
    if (now.error != null) {
      return WorkspaceOutcome.failure(WorkspaceCode.sourceChanged, now.error!);
    }
    final same = _fingerprint(now.hashes) == ws.sourceFingerprint;
    return same
        ? const WorkspaceOutcome.success(true)
        : const WorkspaceOutcome.failure(
            WorkspaceCode.sourceChanged, 'The stable source differs from the recorded one.');
  }

  // ------------------------------------------------------------ discard

  /// يحذف مجلد نسخة العمل وحده (ولو كانت تالفة أو `.partial`). لا يمسّ المصدر.
  Future<WorkspaceOutcome<bool>> discard(String id) async {
    if (!_idPattern.hasMatch(id)) {
      return const WorkspaceOutcome.failure(
          WorkspaceCode.invalidId, 'Invalid workspace id.');
    }
    try {
      final root = await _root();
      var removed = false;
      for (final name in [id, '$id$partialSuffix']) {
        final dir = Directory('${root.path}$_sep$name');
        if (await FileSystemEntity.type(dir.path, followLinks: false) ==
            FileSystemEntityType.directory) {
          await dir.delete(recursive: true);
          removed = true;
        }
      }
      return removed
          ? const WorkspaceOutcome.success(true, 'Workspace discarded.')
          : const WorkspaceOutcome.failure(WorkspaceCode.notFound, 'Workspace not found.');
    } catch (e) {
      return WorkspaceOutcome.failure(WorkspaceCode.ioFailure, 'Discard failed: $e');
    }
  }

  /// يحذف بقايا `.partial` فقط (نسخ لم تكتمل)؛ لا يمسّ نسخاً نهائية.
  Future<int> cleanupIncomplete() async {
    final root = await _root();
    if (!await root.exists()) return 0;
    var n = 0;
    await for (final e in root.list(followLinks: false)) {
      if (e is Directory && e.path.endsWith(partialSuffix)) {
        await e.delete(recursive: true);
        n++;
      }
    }
    return n;
  }

  // ------------------------------------------------------------ helpers

  String _newId() => 'ws-${_clock().toUtc().microsecondsSinceEpoch}-${_counter++}';

  static bool _inside(String child, String parent) =>
      child == parent || child.startsWith(parent.endsWith(_sep) ? parent : '$parent$_sep');

  static bool _sameMap(Map<String, String> a, Map<String, String> b) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }

  static String _fingerprint(Map<String, String> hashes) {
    final keys = hashes.keys.toList()..sort();
    final b = StringBuffer();
    for (final k in keys) {
      b.write('$k\u0000${hashes[k]}\n');
    }
    return sha256.convert(utf8.encode(b.toString())).toString();
  }

  /// اسم مجلد جذري واحد آمن (قطعة واحدة بلا فواصل) أو null.
  static String? _safeArchiveRoot(Object? v) {
    if (v is! String || v.isEmpty || v.length > 200) return null;
    if (v == '.' || v == '..') return null;
    if (v.contains('/') || v.contains('\\') || v.contains('\u0000')) return null;
    return v;
  }

  /// يتحقق من أن [rel] لا يمر عبر رابط رمزي داخل مساحة العمل، ومن أن أقرب أب
  /// موجود يقع (بعد حل الروابط) داخل جذر الملفات. يعيد سبب الرفض أو null.
  static String? linkProblem(String filesPath, String rel) {
    final sep = Platform.pathSeparator;
    if (FileSystemEntity.typeSync(filesPath, followLinks: false) ==
        FileSystemEntityType.link) {
      return 'جذر مساحة العمل رابط رمزي';
    }
    var cur = filesPath;
    String lastExisting = filesPath;
    for (final seg in rel.split('/')) {
      cur = '$cur$sep$seg';
      final t = FileSystemEntity.typeSync(cur, followLinks: false);
      if (t == FileSystemEntityType.link) return 'رابط رمزي في المسار: $seg';
      if (t == FileSystemEntityType.notFound) break;
      lastExisting = cur;
    }
    try {
      final root = Directory(filesPath).resolveSymbolicLinksSync();
      final dirOfLast = FileSystemEntity.typeSync(lastExisting,
                  followLinks: false) ==
              FileSystemEntityType.directory
          ? lastExisting
          : File(lastExisting).parent.path;
      final real = Directory(dirOfLast).resolveSymbolicLinksSync();
      final prefix = root.endsWith(sep) ? root : '$root$sep';
      if (real != root && !real.startsWith(prefix)) {
        return 'المسار المحلول يخرج من مساحة العمل';
      }
    } catch (e) {
      return 'تعذّر التحقق من المسار المحلول: $e';
    }
    return null;
  }

  /// مسار نسبي آمن (فواصل `/`) أو null.
  static String? _safeRelative(String p) {
    if (p.isEmpty || p.startsWith('/') || p.contains('\\') || p.contains('\u0000')) {
      return null;
    }
    if (RegExp(r'^[A-Za-z]:').hasMatch(p)) return null;
    final parts = p.split('/');
    for (final s in parts) {
      if (s.isEmpty || s == '.' || s == '..') return null;
    }
    return parts.join('/');
  }

  Future<_Tree> _hashTree(Directory dir) async {
    final hashes = <String, String>{};
    var total = 0;
    final prefix = dir.path.endsWith(_sep) ? dir.path : '${dir.path}$_sep';
    await for (final e in dir.list(recursive: true, followLinks: false)) {
      if (e is Link) return _Tree(hashes, total, 'Symbolic links are not allowed: ${e.path}');
      if (e is File) {
        final rel = e.path.substring(prefix.length).replaceAll(_sep, '/');
        hashes[rel] = (await sha256.bind(e.openRead()).first).toString();
        total += await e.length();
      }
    }
    return _Tree(hashes, total, null);
  }

  Future<void> _writeManifest(String dirPath, NasiyahWorkspace ws) async {
    final tmp = File('$dirPath$_sep$manifestName.tmp');
    await tmp.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'format': formatVersion,
          'id': ws.id,
          'state': 'ready',
          'created_at': ws.createdAt,
          'archive_root': ws.archiveRoot,
          'source': {
            'path': ws.sourcePath,
            'label': ws.sourceLabel,
            'fingerprint': ws.sourceFingerprint,
            'file_count': ws.fileCount,
            'total_bytes': ws.totalBytes,
          },
          'baseline': ws.baseline,
          'current': ws.current,
        }),
        flush: true);
    await tmp.rename('$dirPath$_sep$manifestName');
  }

  NasiyahWorkspace _parseManifest(Object? raw, String id, String dirPath) {
    if (raw is! Map) throw const FormatException('not an object');
    if (raw['format'] != formatVersion) throw const FormatException('unsupported format');
    if (raw['id'] != id) throw const FormatException('id mismatch');
    if (raw['state'] != 'ready') throw const FormatException('state is not ready');
    final src = raw['source'];
    if (src is! Map) throw const FormatException('source missing');
    Map<String, String> hashes(Object? v) {
      if (v is! Map) throw const FormatException('hash map missing');
      final out = <String, String>{};
      for (final e in v.entries) {
        final k = e.key;
        final h = e.value;
        if (k is! String || h is! String) {
          throw const FormatException('bad hash entry');
        }
        out[k] = h;
      }
      return out;
    }

    final path = src['path'];
    final label = src['label'];
    final fp = src['fingerprint'];
    final count = src['file_count'];
    final bytes = src['total_bytes'];
    final created = raw['created_at'];
    if (path is! String || label is! String || fp is! String ||
        count is! int || bytes is! int || created is! String) {
      throw const FormatException('source fields invalid');
    }
    return NasiyahWorkspace(
      id: id,
      createdAt: created,
      sourcePath: path,
      sourceLabel: label,
      sourceFingerprint: fp,
      fileCount: count,
      totalBytes: bytes,
      baseline: hashes(raw['baseline']),
      current: hashes(raw['current']),
      rootPath: dirPath,
      archiveRoot: _safeArchiveRoot(raw['archive_root']),
    );
  }

  Future<void> _deleteQuietly(Directory d) async {
    try {
      if (await d.exists()) await d.delete(recursive: true);
    } catch (_) {}
  }
}

class _Tree {
  const _Tree(this.hashes, this.totalBytes, this.error);
  final Map<String, String> hashes;
  final int totalBytes;
  final String? error;
}

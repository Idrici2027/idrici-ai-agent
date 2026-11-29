import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

import 'nasiyah_workspace.dart';

/// F60 — محرك تعديل كود عام وآمن داخل مساحة العمل المعزولة.
///
/// يدعم نوعين من التعديلات:
///  * [CodeEditKind.create] — إنشاء ملف جديد (يُرفض إن كان الملف موجوداً أصلاً).
///  * [CodeEditKind.modify] — تعديل ملف موجود باستبدال نص أصلي فريد بنص بديل.
///
/// القواعد:
///  * كل التعديلات تُطبَّق عبر [NasiyahWorkspaceManager.writeFile] الوحيد
///    المسموح داخل `source/` لنسخة العمل؛ لا يوجد أي مسار كتابة إلى الأصل.
///  * تُرفض المسارات غير الآمنة (مطلقة، `..`، فواصل خلفية، حروف تحكم،
///    محركات أقراص) قبل أي كتابة.
///  * لا يُكتب فوق ملف قائم في وضع `create`، ولا يُعدَّل ملف غير موجود في وضع
///    `modify`، ولا يُستبدل نص أصلي إلا إذا كان فريداً في الملف.
///  * قبل التطبيق تُلتقط لقطة من الملفات التي ستُعدَّل؛ عند فشل أي كتابة يُسترجع
///    كل ما طُبّق (استرجاع الأصل + حذف الملفات المنشأة في هذه الجلسة فقط).
///
/// F61 — حماية إضافية:
///  * سياسة ملفات محمية ([protectedReason]): `.git`/`.github`، الأسرار والمفاتيح،
///    ملفات التوقيع، غلاف Gradle، ووحدات أمان الناصية نفسها (كي لا يُضعف نموذجٌ
///    حدود صلاحياته).
///  * فحص الروابط الرمزية عند التخطيط **وعند الكتابة** لكل تعديل.
///  * محاكاة تسلسلية للتعديلات على كل ملف قبل أي كتابة (سياق التغيير الصحيح).
///  * حدود عدد التعديلات وحجمها ([NasiyahChangeLimits]).
///  * لقطة ([NasiyahEditSnapshot]) قابلة للدمج عبر دورة كاملة (تطبيق + إصلاحات)
///    وتراجع **متحقَّق منه** ([rollbackSnapshot]).
enum CodeEditKind { create, modify }

/// حدود الردّ والتعديل المقبولة (تُستعمل في المحرك وفي محلّل ردّ النموذج).
class NasiyahChangeLimits {
  static const int maxEdits = 12;
  static const int maxEditBytes = 120 * 1024;
  static const int maxTotalBytes = 400 * 1024;
}

/// لقطة الحالة قبل تعديلات دورة (للتراجع الكامل).
class NasiyahEditSnapshot {
  NasiyahEditSnapshot();

  /// ملفات موجودة قبل الدورة وعُدّلت: مسار ← بايتات الأصل.
  final Map<String, List<int>> originals = <String, List<int>>{};

  /// ملفات أُنشئت خلال الدورة (تُحذف عند التراجع).
  final List<String> created = <String>[];

  bool get isEmpty => originals.isEmpty && created.isEmpty;

  /// يدمج [other] (لقطة محاولة لاحقة) محتفظاً بأقدم أصل لكل ملف.
  void merge(NasiyahEditSnapshot other) {
    for (final e in other.originals.entries) {
      if (created.contains(e.key)) continue; // أنشئ في الدورة: يُحذف لا يُسترجع
      originals.putIfAbsent(e.key, () => e.value);
    }
    for (final c in other.created) {
      if (!created.contains(c)) created.add(c);
    }
  }
}

/// نتيجة تراجع متحقَّق منه.
class NasiyahRollbackReport {
  const NasiyahRollbackReport(
      {required this.ok,
      required this.restored,
      required this.removed,
      required this.problems});
  final bool ok;
  final List<String> restored;
  final List<String> removed;
  final List<String> problems;
}

/// تعديل واحد قابل للمراجعة.
class CodeEdit {
  const CodeEdit.create(String this.path, String this.newText)
      : kind = CodeEditKind.create,
        originalText = null;

  const CodeEdit.modify(
      String this.path, String this.originalText, String this.newText)
      : kind = CodeEditKind.modify;

  final CodeEditKind kind;

  /// مسار نسبي آمن بفواصل `/` نسبة إلى جذر المستودع.
  final String path;

  /// create: المحتوى الكامل الجديد. modify: النص البديل.
  final String newText;

  /// modify فقط: النص القائم الذي يجب أن يُستبدل (يجب أن يكون فريداً).
  final String? originalText;

  Map<String, Object?> toJson() => {
        'kind': kind.name,
        'path': path,
        if (kind == CodeEditKind.modify) 'original': originalText,
        'new': newText,
      };
}

/// مشكلة في تعديل معيّن (فهرس التعديل + الرسالة).
class NasiyahEditIssue {
  const NasiyahEditIssue(this.editIndex, this.message);
  final int editIndex;
  final String message;
}

/// نتيجة التحقق من خطة تعديلات قبل أي كتابة.
class NasiyahEditPlan {
  const NasiyahEditPlan({required this.edits, required this.issues});
  final List<CodeEdit> edits;
  final List<NasiyahEditIssue> issues;
  bool get ok => issues.isEmpty && edits.isNotEmpty;
}

/// تعديل طُبّق بنجاح (مع بصمات SHA-256 قبل/بعد).
class NasiyahAppliedEdit {
  const NasiyahAppliedEdit(this.edit, this.beforeHash, this.afterHash);
  final CodeEdit edit;
  final String beforeHash;
  final String afterHash;
}

/// نتيجة تطبيق خطة تعديلات.
class NasiyahCodeEditResult {
  const NasiyahCodeEditResult({
    required this.ok,
    required this.applied,
    this.error,
    this.rolledBack = false,
    this.rollbackVerified = false,
    this.snapshot,
  });
  final bool ok;
  final List<NasiyahAppliedEdit> applied;
  final String? error;

  /// لقطة ما غُيِّر في هذا الاستدعاء (تُدمج في لقطة الدورة).
  final NasiyahEditSnapshot? snapshot;

  /// true إذا تحقق أن التراجع أعاد الحالة السابقة فعلاً (بصمات).
  final bool rollbackVerified;

  /// true إذا استُرجع كل ما طُبّق بسبب فشل أثناء التطبيق.
  final bool rolledBack;
}

class NasiyahCodeEditor {
  NasiyahCodeEditor(this._manager);
  final NasiyahWorkspaceManager _manager;

  static final RegExp _driveLetter = RegExp(r'^[A-Za-z]:');

  /// يعيد رسالة خطأ إن كان المسار غير آمن، وإلا null.
  static String? pathError(String p) {
    if (p.isEmpty || p.startsWith('/') || p.contains('\\') ||
        p.contains('\u0000')) {
      return 'مسار غير آمن';
    }
    if (_driveLetter.hasMatch(p)) return 'مسار مطلق غير مسموح';
    for (final s in p.split('/')) {
      if (s.isEmpty || s == '.' || s == '..') return 'مسار غير آمن';
    }
    return null;
  }

  static const Set<String> _protectedExtensions = {
    '.jks', '.keystore', '.pem', '.p12', '.pfx', '.key', '.der',
  };
  static const Set<String> _protectedNames = {
    'key.properties', 'local.properties', 'google-services.json',
    'gradlew', 'gradlew.bat', '.env',
  };
  static const List<String> _nasiyahSafetyModules = [
    'lib/nasiyah/nasiyah_workspace.dart',
    'lib/nasiyah/nasiyah_code_editor.dart',
    'lib/nasiyah/nasiyah_model_connection.dart',
    'lib/nasiyah/nasiyah_test_runner.dart',
    'lib/nasiyah/nasiyah_developer.dart',
    'lib/nasiyah/nasiyah_change_generator.dart',
  ];

  /// سياسة الملفات المحمية: يعيد سبب الحماية أو null. [allow] قائمة مسارات
  /// مسموحة بسياسة صريحة (فارغة افتراضياً).
  static String? protectedReason(String path, {Set<String> allow = const {}}) {
    if (allow.contains(path)) return null;
    final lower = path.toLowerCase();
    final segments = lower.split('/');
    for (final seg in segments) {
      if (seg == '.git' || seg == '.github' || seg == '.gitlab') {
        return 'مسار محمي (إعدادات المستودع/CI)';
      }
    }
    final name = segments.last;
    if (_protectedNames.contains(name) || name.startsWith('.env.')) {
      return 'ملف حساس/إعدادات نظام محمي';
    }
    for (final ext in _protectedExtensions) {
      if (name.endsWith(ext)) return 'ملف مفاتيح/توقيع محمي';
    }
    if (name.contains('secret') || name.contains('credential')) {
      return 'ملف أسرار محمي';
    }
    if (lower.contains('gradle/wrapper/')) return 'غلاف Gradle محمي';
    for (final m in _nasiyahSafetyModules) {
      if (lower == m || lower.endsWith('/$m')) {
        return 'وحدة أمان الناصية محمية من تعديل النموذج';
      }
    }
    return null;
  }

  /// هل المسار ملف اختبار؟
  static bool isTestPath(String path) =>
      path.startsWith('test/') ||
      path.contains('/test/') ||
      path.endsWith('_test.dart');

  /// يتحقق من أن [rel] لا يمر عبر رابط رمزي ولا يخرج من مساحة العمل بعد حل
  /// الروابط (المنطق في [NasiyahWorkspaceManager.linkProblem]).
  static String? linkProblem(String filesPath, String rel) =>
      NasiyahWorkspaceManager.linkProblem(filesPath, rel);

  /// يتحقق من سلامة كل تعديل قبل أي كتابة. لا يغيّر شيئاً. يحاكي التعديلات
  /// بالتسلسل على كل ملف فيكتشف تعارض التعديلات المتتابعة.
  Future<NasiyahEditPlan> plan(String workspaceId, List<CodeEdit> edits,
      {Set<String> allowProtected = const {}}) async {
    final opened = await _manager.open(workspaceId);
    if (!opened.ok) {
      return NasiyahEditPlan(
          edits: const [],
          issues: [NasiyahEditIssue(-1, opened.message)]);
    }
    final ws = opened.value!;
    final issues = <NasiyahEditIssue>[];
    if (edits.length > NasiyahChangeLimits.maxEdits) {
      issues.add(NasiyahEditIssue(-1,
          'عدد التعديلات ${edits.length} يتجاوز الحد ${NasiyahChangeLimits.maxEdits}'));
    }
    var totalBytes = 0;
    final simulated = <String, String>{};
    final created = <String>{};
    for (var i = 0; i < edits.length; i++) {
      final e = edits[i];
      final badPath = pathError(e.path);
      if (badPath != null) {
        issues.add(NasiyahEditIssue(i, '$badPath: ${e.path}'));
        continue;
      }
      final prot = protectedReason(e.path, allow: allowProtected);
      if (prot != null) {
        issues.add(NasiyahEditIssue(i, '$prot: ${e.path}'));
        continue;
      }
      final link = linkProblem(ws.filesPath, e.path);
      if (link != null) {
        issues.add(NasiyahEditIssue(i, '$link: ${e.path}'));
        continue;
      }
      final size = utf8.encode(e.newText).length;
      totalBytes += size;
      if (size > NasiyahChangeLimits.maxEditBytes) {
        issues.add(NasiyahEditIssue(i, 'حجم التعديل يتجاوز الحد: ${e.path}'));
        continue;
      }
      final existsOnDisk = ws.current.containsKey(e.path);
      if (e.kind == CodeEditKind.create) {
        if (existsOnDisk || created.contains(e.path)) {
          issues.add(NasiyahEditIssue(
              i, 'الملف موجود أصلاً؛ لا يُكتب فوق ملف قائم: ${e.path}'));
          continue;
        }
        if (e.newText.trim().isEmpty) {
          issues.add(NasiyahEditIssue(i, 'محتوى الملف الجديد فارغ: ${e.path}'));
          continue;
        }
        created.add(e.path);
        simulated[e.path] = e.newText;
      } else {
        if (!existsOnDisk && !created.contains(e.path)) {
          issues.add(NasiyahEditIssue(
              i, 'الملف غير موجود فلا يمكن تعديله: ${e.path}'));
          continue;
        }
        final original = e.originalText;
        if (original == null || original.isEmpty) {
          issues.add(NasiyahEditIssue(i, 'تعديل بلا نص أصلي مطابق: ${e.path}'));
          continue;
        }
        if (e.newText.isEmpty) {
          issues.add(NasiyahEditIssue(i, 'النص البديل فارغ: ${e.path}'));
          continue;
        }
        final content = simulated[e.path] ?? _readText(ws, e.path);
        if (content == null) {
          issues.add(NasiyahEditIssue(i, 'لا يمكن قراءة الملف: ${e.path}'));
          continue;
        }
        final count = content.split(original).length - 1;
        if (count == 0) {
          issues.add(NasiyahEditIssue(
              i, 'النص الأصلي غير موجود في الملف: ${e.path}'));
        } else if (count > 1) {
          issues.add(NasiyahEditIssue(
              i, 'النص الأصلي غير فريد في الملف: ${e.path}'));
        } else {
          simulated[e.path] = content.replaceFirst(original, e.newText);
        }
      }
    }
    if (totalBytes > NasiyahChangeLimits.maxTotalBytes) {
      issues.add(const NasiyahEditIssue(-1, 'الحجم الكلي للتغيير يتجاوز الحد'));
    }
    return NasiyahEditPlan(edits: edits, issues: issues);
  }

  /// يطبّق التعديلات بعد التحقق. عند فشل أي كتابة يسترجع كل ما طُبّق ويتحقق
  /// من نجاح التراجع. تُعاد في النتيجة لقطة ما غُيِّر لدمجها في لقطة الدورة.
  Future<NasiyahCodeEditResult> apply(
      String workspaceId, List<CodeEdit> edits,
      {Set<String> allowProtected = const {}}) async {
    final validation =
        await plan(workspaceId, edits, allowProtected: allowProtected);
    if (!validation.ok) {
      return NasiyahCodeEditResult(
          ok: false,
          applied: const [],
          error: validation.issues
              .map((i) => 'تعديل ${i.editIndex}: ${i.message}')
              .join('؛ '));
    }
    final opened = await _manager.open(workspaceId);
    if (!opened.ok) {
      return NasiyahCodeEditResult(
          ok: false, applied: const [], error: opened.message);
    }
    var ws = opened.value!;

    // لقطة الأصل للملفات التي ستُعدَّل (للتراجع عند الفشل أو عند فشل التحقق).
    final snapshot = NasiyahEditSnapshot();
    final originalHashes = <String, String?>{};
    for (final e in edits) {
      if (e.kind == CodeEditKind.modify &&
          !snapshot.originals.containsKey(e.path)) {
        final f = File('${ws.filesPath}${Platform.pathSeparator}'
            '${e.path.replaceAll('/', Platform.pathSeparator)}');
        if (f.existsSync()) {
          snapshot.originals[e.path] = f.readAsBytesSync();
          originalHashes[e.path] = ws.current[e.path];
        }
      }
    }

    final applied = <NasiyahAppliedEdit>[];
    for (final e in edits) {
      // التحقق من المسار أثناء الكتابة (وليس قبلها فقط).
      final link = linkProblem(ws.filesPath, e.path);
      if (link != null) {
        final report = await _rollback(workspaceId, snapshot, originalHashes);
        return NasiyahCodeEditResult(
            ok: false,
            applied: applied,
            error: 'رُفضت الكتابة أثناء التطبيق: $link (${e.path})',
            rolledBack: true,
            rollbackVerified: report.ok,
            snapshot: NasiyahEditSnapshot());
      }
      final String content;
      if (e.kind == CodeEditKind.create) {
        content = e.newText;
      } else {
        final current = _readText(ws, e.path);
        if (current == null || !current.contains(e.originalText!)) {
          final report = await _rollback(workspaceId, snapshot, originalHashes);
          return NasiyahCodeEditResult(
              ok: false,
              applied: applied,
              error: 'تغيّر محتوى ${e.path} أثناء التطبيق',
              rolledBack: true,
              rollbackVerified: report.ok,
              snapshot: NasiyahEditSnapshot());
        }
        content = current.replaceFirst(e.originalText!, e.newText);
      }
      final before = ws.current[e.path];
      final w = await _manager.writeFile(
          workspaceId, e.path, utf8.encode(content));
      if (!w.ok) {
        final report = await _rollback(workspaceId, snapshot, originalHashes);
        return NasiyahCodeEditResult(
            ok: false,
            applied: applied,
            error: 'تعذّر كتابة ${e.path}: ${w.message}',
            rolledBack: true,
            rollbackVerified: report.ok,
            snapshot: NasiyahEditSnapshot());
      }
      ws = w.value!;
      if (e.kind == CodeEditKind.create) snapshot.created.add(e.path);
      applied.add(NasiyahAppliedEdit(e, before ?? '', ws.current[e.path]!));
    }
    return NasiyahCodeEditResult(
        ok: true, applied: applied, snapshot: snapshot);
  }

  /// تراجع كامل عن لقطة (دورة تطوير) مع تحقق من البصمات.
  Future<NasiyahRollbackReport> rollbackSnapshot(
      String workspaceId, NasiyahEditSnapshot snapshot) async {
    final opened = await _manager.open(workspaceId);
    final hashes = <String, String?>{};
    if (opened.ok) {
      // البصمة المتوقعة بعد الاسترجاع = بصمة الأصل المخزَّن.
      for (final e in snapshot.originals.entries) {
        hashes[e.key] = sha256.convert(e.value).toString();
      }
    }
    return _rollback(workspaceId, snapshot, hashes);
  }

  Future<NasiyahRollbackReport> _rollback(String workspaceId,
      NasiyahEditSnapshot snapshot, Map<String, String?> expectedHashes) async {
    final restored = <String>[];
    final removed = <String>[];
    final problems = <String>[];
    for (final entry in snapshot.originals.entries) {
      final w = await _manager.writeFile(workspaceId, entry.key, entry.value);
      if (w.ok) {
        restored.add(entry.key);
      } else {
        problems.add('تعذّر استرجاع ${entry.key}: ${w.message}');
      }
    }
    for (final path in snapshot.created) {
      final d = await _manager.deleteFile(workspaceId, path);
      if (d.ok) {
        removed.add(path);
      } else if (d.code != WorkspaceCode.notFound) {
        problems.add('تعذّر حذف الملف المنشأ $path: ${d.message}');
      }
    }
    // التحقق من نجاح التراجع.
    final opened = await _manager.open(workspaceId);
    if (!opened.ok) {
      problems.add('تعذّر فتح نسخة العمل للتحقق: ${opened.message}');
    } else {
      final ws = opened.value!;
      for (final entry in snapshot.originals.entries) {
        final want = sha256.convert(entry.value).toString();
        if (ws.current[entry.key] != want) {
          problems.add('بصمة ${entry.key} لا تطابق الأصل بعد التراجع');
        }
      }
      for (final path in snapshot.created) {
        if (ws.current.containsKey(path)) {
          problems.add('الملف المنشأ $path ما زال موجوداً بعد التراجع');
        }
      }
    }
    return NasiyahRollbackReport(
        ok: problems.isEmpty,
        restored: restored,
        removed: removed,
        problems: problems);
  }

  /// نص الملف النسبي داخل نسخة العمل (null إن لم يوجد أو لم يُقرأ).
  static String? readWorkspaceText(NasiyahWorkspace ws, String rel) =>
      _readText(ws, rel);

  static String? _readText(NasiyahWorkspace ws, String rel) {
    final path = '${ws.filesPath}${Platform.pathSeparator}'
        '${rel.replaceAll('/', Platform.pathSeparator)}';
    if (FileSystemEntity.typeSync(path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return null;
    }
    if (FileSystemEntity.typeSync(path, followLinks: false) ==
        FileSystemEntityType.link) {
      return null;
    }
    try {
      return File(path).readAsStringSync();
    } catch (_) {
      return null;
    }
  }
}

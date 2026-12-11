import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

/// تخزين العالم الافتراضي: ملف JSON مستقل لكل روبوت
/// (`<app support>/world/robots/<id>.json`) + `meta.json` للساعة.
///
/// لماذا ملفات منفصلة؟ لتكون ذاكرة كل روبوت مستقلة فعلاً على القرص: تلف ملف
/// واحد أو حذفه لا يمس غيره، ولا يوجد ملف مشترك تتسرب عبره أسرارهم.
///
/// هذا الدليل منفصل تماماً عن قاعدة العقل (SQLite) وعن النسخ الاحتياطي
/// والمزامنة: لا يقرأ منها ولا يكتب إليها. ذاكرة Nemo الحقيقية تبقى في قاعدة
/// العقل؛ سجله هنا يخص حياته داخل العالم فقط.
class WorldStore {
  WorldStore({Directory? rootOverride}) : _rootOverride = rootOverride;

  static const String seedAsset = 'assets/world/robots_seed.json';
  final Directory? _rootOverride;

  Future<Directory> _robotsDir() async {
    final base = _rootOverride ?? await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/world/robots');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<File> _societyFile() async {
    final dir = await _robotsDir();
    return File('${dir.parent.path}/society.json');
  }

  DateTime _lastSocietyBackup = DateTime.fromMillisecondsSinceEpoch(0);

  /// سجلات المجتمع المشتركة (مباريات، سجلات الجامعة والسوق، المخزون، الدروس
  /// المستوردة). ملف واحد دائم؛ لا يُحذف عند بدء مباراة أو إعادة تشغيل التطبيق.
  /// التالف يُنقل إلى `.bad` وتُستعاد نسخة `.bak` إن وُجدت.
  Future<Map<String, dynamic>?> _loadSociety() async {
    final file = await _societyFile();
    for (final f in [file, File('${file.path}.bak')]) {
      if (!await f.exists()) continue;
      try {
        final decoded = jsonDecode(await f.readAsString());
        if (decoded is Map<String, dynamic>) return decoded;
      } catch (_) {}
      if (f.path == file.path) await _quarantine(f);
    }
    return null;
  }

  Future<File> _metaFile() async {
    final dir = await _robotsDir();
    return File('${dir.parent.path}/meta.json');
  }

  /// يبني حمولة التحميل للصفحة: سجل لكل روبوت (المحفوظ إن صحّ وإلا البذرة)
  /// + ساعة العالم. لا يحذف أي ملف موجود؛ التالف يُنقل إلى `.bad`.
  Future<String> loadPayload() async {
    final seedRaw = await rootBundle.loadString(seedAsset);
    final seeds = (jsonDecode(seedRaw) as List).cast<Map<String, dynamic>>();
    final dir = await _robotsDir();
    final records = <Map<String, dynamic>>[];

    for (final seed in seeds) {
      final id = seed['id'] as String;
      final file = File('${dir.path}/$id.json');
      Map<String, dynamic>? saved;
      if (await file.exists()) {
        try {
          final decoded = jsonDecode(await file.readAsString());
          if (decoded is Map<String, dynamic> && decoded['id'] == id) {
            saved = decoded;
          } else {
            await _quarantine(file);
          }
        } catch (_) {
          await _quarantine(file);
        }
      }
      records.add(saved ?? seed);
    }

    double clock = 8 * 60 + 30;
    double offlineSeconds = 0;
    try {
      final meta = await _metaFile();
      if (await meta.exists()) {
        final m = jsonDecode(await meta.readAsString());
        final v = m is Map ? m['clockMinutes'] : null;
        final savedAt = m is Map ? m['savedAtEpochMs'] : null;
        if (v is num && v.isFinite && v >= 0) clock = v.toDouble();
        if (savedAt is num && savedAt.isFinite && savedAt > 0) {
          // Catch-up محدود لتفادي قفزة ضخمة بعد انقطاع طويل أو تغيير ساعة الجهاز.
          offlineSeconds = ((DateTime.now().millisecondsSinceEpoch - savedAt) / 1000)
              .clamp(0, 900).toDouble();
        }
      }
    } catch (_) {}

    return jsonEncode({
      'records': records,
      'clockMinutes': clock,
      'offlineSeconds': offlineSeconds,
      'society': await _loadSociety(),
      // البذور الحالية: تُستعمل في الصفحة لترحيل السجلات القديمة (هوية/شخصية) دون استبدالها.
      'seeds': seeds,
    });
  }

  /// يقرأ سجل وكيل واحد كما حُفظ (للقراءة فقط). null إن لم يوجد أو كان تالفاً.
  Future<Map<String, dynamic>?> readRecord(String id) async {
    if (!RegExp(r'^[a-z0-9_]{1,24}$').hasMatch(id)) return null;
    try {
      final dir = await _robotsDir();
      final file = File('${dir.path}/$id.json');
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      return decoded is Map<String, dynamic> && decoded['id'] == id ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _quarantine(File file) async {
    try {
      await file.rename('${file.path}.bad');
    } catch (_) {}
  }

  /// يحفظ ما أرسلته الصفحة: كل روبوت في ملفه فقط. الكتابة ذرّية (tmp ثم rename).
  Future<void> savePayload(String json) async {
    final decoded = jsonDecode(json);
    if (decoded is! Map) return;
    final robots = decoded['robots'];
    final dir = await _robotsDir();

    if (robots is Map) {
      for (final entry in robots.entries) {
        final id = '${entry.key}';
        // معرّف الملف من قائمة معروفة فقط: لا مسارات حرّة.
        if (!RegExp(r'^[a-z0-9_]{1,24}$').hasMatch(id)) continue;
        final rec = entry.value;
        if (rec is! Map || rec['id'] != id) continue;
        await _atomicWrite(File('${dir.path}/$id.json'), jsonEncode(rec));
      }
    }
    final society = decoded['society'];
    if (society is Map && society['v'] == 1) {
      final sf = await _societyFile();
      // نسخة احتياطية كل 5 دقائق على الأكثر (سجلات المجتمع دائمة ولا تُفقد).
      final now = DateTime.now();
      if (await sf.exists() && now.difference(_lastSocietyBackup).inMinutes >= 5) {
        try {
          await sf.copy('${sf.path}.bak');
          _lastSocietyBackup = now;
        } catch (_) {}
      }
      await _atomicWrite(sf, jsonEncode(society));
    }
    final clock = decoded['clockMinutes'];
    if (clock is num && clock.isFinite && clock >= 0) {
      await _atomicWrite(await _metaFile(), jsonEncode({
        'clockMinutes': clock,
        'savedAtEpochMs': DateTime.now().millisecondsSinceEpoch,
      }));
    }
  }

  Future<void> _atomicWrite(File target, String content) async {
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsString(content, flush: true);
    await tmp.rename(target.path);
  }

  // ------------------------------------------------------------------ مكتبة منتجات المخبر
  // الملفات (PDF/PNG/ZIP/MD) تُحفظ على الجهاز فقط تحت `<app support>/world/library/<workId>/`،
  // ومسارها النسبي وحجمها وبصمتها تُسجَّل في society.json. لا نسخ على الخادم ولا حذف تلقائي.

  static final RegExp _safeId = RegExp(r'^[A-Za-z0-9_\-]{1,64}$');
  static final RegExp _safeName = RegExp(r'^[A-Za-z0-9_\-]+(\.[A-Za-z0-9]{1,5})$');

  /// يتحقق من الترويسة الفعلية للملف حسب نوعه (لا يكفي أن يكون حجمه > 0).
  static bool validLibraryBytes(String ext, List<int> b) {
    if (b.length < 64) return false;
    bool starts(List<int> m) {
      if (b.length < m.length) return false;
      for (var i = 0; i < m.length; i++) {
        if (b[i] != m[i]) return false;
      }
      return true;
    }

    switch (ext) {
      case 'pdf':
        final tail = String.fromCharCodes(b.sublist(b.length > 1024 ? b.length - 1024 : 0));
        return starts([0x25, 0x50, 0x44, 0x46, 0x2D]) && tail.contains('%%EOF');
      case 'png':
        return starts([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
      case 'jpg':
        return starts([0xFF, 0xD8, 0xFF]);
      case 'zip':
        return starts([0x50, 0x4B, 0x03, 0x04]);
      case 'md':
        try {
          return utf8.decode(b).trim().length > 20;
        } catch (_) {
          return false;
        }
      default:
        return false;
    }
  }

  Future<Directory> _libraryDir(String workId) async {
    final base = _rootOverride ?? await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/world/library/$workId');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// يحفظ ملف منتج بكتابة ذرّية ثم يعيد قراءته للتحقق من الحجم والبصمة والترويسة.
  /// يعيد {path,size,sha256,ext,valid}؛ valid=false إن فشل أي تحقق (ولا يُدّعى نجاح).
  Future<Map<String, dynamic>> saveLibraryFile(
      String workId, String name, List<int> bytes) async {
    if (!_safeId.hasMatch(workId) || !_safeName.hasMatch(name)) {
      return {'valid': false, 'error': 'bad_name'};
    }
    final ext = name.substring(name.lastIndexOf('.') + 1).toLowerCase();
    final dir = await _libraryDir(workId);
    final file = File('${dir.path}/$name');
    final tmp = File('${file.path}.tmp');
    try {
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);
      final back = await file.readAsBytes();
      final sum = sha256.convert(back).toString();
      final ok = back.length == bytes.length &&
          sum == sha256.convert(bytes).toString() &&
          validLibraryBytes(ext, back);
      return {
        'path': 'world/library/$workId/$name',
        'size': back.length,
        'sha256': sum,
        'ext': ext,
        'valid': ok,
      };
    } catch (e) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      return {'valid': false, 'error': 'write_failed'};
    }
  }

  static const Set<String> _serverExts = {'pdf', 'png', 'jpg', 'zip', 'md'};

  /// مجلد محلي آمن لمنتج خادمي (معرّفه مثل `p:job:zayd:1:ab12:v1` لا يطابق _safeId).
  static String serverProductDir(String productId) =>
      'srv_${sha256.convert(utf8.encode(productId)).toString().substring(0, 40)}';

  /// اسم محلي آمن لملف خادمي (يُبقي الاسم إن كان آمناً، وإلا ينظّفه). null إن كان النوع غير مدعوم.
  static String? safeServerFileName(String name, String ext) {
    final e = ext.toLowerCase();
    if (!_serverExts.contains(e)) return null;
    if (_safeName.hasMatch(name) && name.toLowerCase().endsWith('.$e')) return name;
    var stem = name.contains('.') ? name.substring(0, name.lastIndexOf('.')) : name;
    stem = stem.replaceAll(RegExp(r'[^A-Za-z0-9_\-]'), '_');
    if (stem.isEmpty) stem = 'file';
    if (stem.length > 60) stem = stem.substring(0, 60);
    return '$stem.$e';
  }

  /// يحفظ ملف منتج نزّله الهاتف من الخادم، بعد التحقق من أن بصمته هي المتوقعة، في مجلد المنتج المحلي.
  /// نفس فحوص saveLibraryFile (كتابة ذرّية + إعادة قراءة + ترويسة). يعيد {path,size,sha256,ext,valid}.
  Future<Map<String, dynamic>> saveServerProductFile(String productId,
      String name, String ext, List<int> bytes, String expectedSha256) async {
    final local = safeServerFileName(name, ext);
    if (local == null) return {'valid': false, 'error': 'bad_ext'};
    if (sha256.convert(bytes).toString() != expectedSha256.toLowerCase()) {
      return {'valid': false, 'error': 'sha256_mismatch'};
    }
    return saveLibraryFile(serverProductDir(productId), local, bytes);
  }

  /// يقرأ ملف مكتبة محلياً (للرفع إلى الخادم) من مساره النسبي المسجَّل فقط؛ null إن لم يوجد أو كان المسار غير آمن.
  Future<List<int>?> readLibraryBytes(String relative) async {
    final abs = await libraryAbsolutePath(relative);
    if (abs == null) return null;
    try {
      return await File(abs).readAsBytes();
    } catch (_) {
      return null;
    }
  }

  /// المسار المطلق لملف مكتبة (للفتح) إن كان موجوداً وداخل دليل المكتبة فقط.
  Future<String?> libraryAbsolutePath(String relative) async {
    if (!RegExp(r'^world/library/[A-Za-z0-9_\-]{1,64}/[A-Za-z0-9_\-]+\.[A-Za-z0-9]{1,5}$')
        .hasMatch(relative)) return null;
    final base = _rootOverride ?? await getApplicationSupportDirectory();
    final f = File('${base.path}/$relative');
    return await f.exists() ? f.path : null;
  }
}

import 'dart:convert';
import 'dart:io';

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
    try {
      final meta = await _metaFile();
      if (await meta.exists()) {
        final m = jsonDecode(await meta.readAsString());
        final v = m is Map ? m['clockMinutes'] : null;
        if (v is num && v.isFinite && v >= 0) clock = v.toDouble();
      }
    } catch (_) {}

    return jsonEncode({
      'records': records,
      'clockMinutes': clock,
      'society': await _loadSociety(),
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
      await _atomicWrite(await _metaFile(), jsonEncode({'clockMinutes': clock}));
    }
  }

  Future<void> _atomicWrite(File target, String content) async {
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsString(content, flush: true);
    await tmp.rename(target.path);
  }
}

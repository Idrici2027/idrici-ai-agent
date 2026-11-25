import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// حالة التعلم المحلي المستقلة عن الخادم (C4).
///
/// ملف JSON صغير واحد **خارج** قاعدة العقل (نمط `SafSelectionStore` و
/// `BrainPendingState` القائم): لا جدول ولا ترحيلة ولا مستودع جديد.
///
/// يحمل شيئين فقط:
///  1. **إعداد التعلم التلقائي المحلي** (`autoLearn`): يُقرأ من الجهاز دون أي
///     اتصال؛ فلا يشترط التعلمُ المحلي وصولَ Render لمعرفة أنه مفعّل. غياب
///     الملف = مفعّل (كالافتراضي على الخادم). ملف تالف = يُرمى خطأ عند القراءة
///     والمستدعي يعامله إيقافاً (الأحوط: لا نتجاوز اختياراً قد يكون إيقافاً).
///  2. **سجل «بانتظار مطابقة الخادم»**: العناصر التي حُفظت محلياً وتعذّرت
///     مقارنتها بما عند الخادم (انقطاع/مهلة). يحمل (الصنف، معرّف الصف المحلي،
///     وقت الحفظ) فقط — **لا نصاً ولا محتوى**. عند عودة الخادم تُقارَن هذه
///     الصفوف بلقطته ويُسجَّل ما يتطابق منها في [readOverlaps]، فلا يمرّ
///     التكرار مجهولاً. لا يُحذف شيء ولا يُرسَل شيء إلى الخادم من هنا.
///
/// الكتابات تُنفَّذ بالتتابع وبكتابة ذرّية (ملف مؤقت ثم إعادة تسمية). فشل
/// السجل لا يمنع التعلم (يُبتلع)، أما فشل حفظ الإعداد فيُعاد للمستدعي.
class LocalLearningState {
  LocalLearningState({Future<File> Function()? file})
      : _fileProvider = file ?? _defaultFile;

  static const String fileName = 'idrici_local_learning.json';

  /// سقف السجلين كي لا يتضخم الملف بلا حدّ.
  static const int maxPending = 500;
  static const int maxOverlaps = 500;

  final Future<File> Function() _fileProvider;
  Future<void> _tail = Future<void>.value();

  static Future<File> _defaultFile() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}${Platform.pathSeparator}$fileName');
  }

  // ------------------------------------------------------------- setting

  /// الإعداد المحلي. غياب الملف أو المفتاح = true. يرمي إن كان الملف تالفاً.
  Future<bool> readAutoLearn() async {
    final doc = await _load();
    return doc['autoLearn'] != false;
  }

  /// هل اختار المستخدم (أو زُرع) إعداداً محلياً صريحاً؟
  Future<bool> hasAutoLearnSetting() async {
    try {
      return (await _load()).containsKey('autoLearn');
    } catch (_) {
      return true; // ملف تالف: لا نكتب فوقه بالزرع.
    }
  }

  /// يحفظ اختيار المستخدم. يعيد false إن تعذّر الحفظ.
  Future<bool> writeAutoLearn(bool enabled) => _serial(() async {
        Map<String, dynamic> doc;
        try {
          doc = await _load();
        } catch (_) {
          doc = <String, dynamic>{}; // اختيار صريح يعلو الملف التالف.
        }
        doc['autoLearn'] = enabled;
        doc['autoLearnUpdatedAt'] = DateTime.now().toUtc().toIso8601String();
        return _save(doc);
      });

  /// يزرع قيمة (من الخادم عند أول اتصال ناجح) **فقط** إن لم يوجد إعداد محلي.
  /// لا يكتب فوق اختيار المستخدم أبداً.
  Future<void> seedAutoLearnIfAbsent(bool enabled) => _serial(() async {
        try {
          final doc = await _load();
          if (doc.containsKey('autoLearn')) return false;
          doc['autoLearn'] = enabled;
          doc['autoLearnUpdatedAt'] =
              DateTime.now().toUtc().toIso8601String();
          return _save(doc);
        } catch (_) {
          return false;
        }
      });

  // ------------------------------------------------------------- ledger

  /// العناصر المحفوظة محلياً بلا مطابقة للخادم بعد.
  Future<List<PendingServerCheck>> readPending() async {
    try {
      return _readList(await _load(), 'pendingServerCheck');
    } catch (_) {
      return const [];
    }
  }

  /// يضيف عناصر بانتظار المطابقة (بلا تكرار لنفس الصنف والمعرّف).
  Future<void> addPending(List<PendingServerCheck> items) async {
    if (items.isEmpty) return;
    await _serial(() async {
      try {
        final doc = await _load();
        final list = _readList(doc, 'pendingServerCheck');
        final seen = {for (final p in list) p.key};
        for (final p in items) {
          if (seen.add(p.key)) list.add(p);
        }
        final start = list.length > maxPending ? list.length - maxPending : 0;
        doc['pendingServerCheck'] = [
          for (final p in list.sublist(start)) p.toJson()
        ];
        return _save(doc);
      } catch (_) {
        return false; // السجل لا يمنع التعلم.
      }
    });
  }

  /// يُنهي المطابقة: يزيل [checked] من الانتظار ويسجّل [overlapping] منها
  /// (الصفوف المحلية المطابقة لما عند الخادم).
  Future<void> resolvePending(
      {required Set<String> checked,
      required List<PendingServerCheck> overlapping}) async {
    if (checked.isEmpty) return;
    await _serial(() async {
      try {
        final doc = await _load();
        final pending = _readList(doc, 'pendingServerCheck')
            .where((p) => !checked.contains(p.key))
            .toList();
        final overlaps = _readList(doc, 'serverOverlaps');
        final seen = {for (final p in overlaps) p.key};
        for (final p in overlapping) {
          if (seen.add(p.key)) overlaps.add(p);
        }
        final start =
            overlaps.length > maxOverlaps ? overlaps.length - maxOverlaps : 0;
        doc['pendingServerCheck'] = [for (final p in pending) p.toJson()];
        doc['serverOverlaps'] = [
          for (final p in overlaps.sublist(start)) p.toJson()
        ];
        doc['lastReconciledAt'] = DateTime.now().toUtc().toIso8601String();
        return _save(doc);
      } catch (_) {
        return false;
      }
    });
  }

  /// صفوف محلية ثبت لاحقاً أن عند الخادم مثلها (للمراجعة؛ لم يُحذف شيء).
  Future<List<PendingServerCheck>> readOverlaps() async {
    try {
      return _readList(await _load(), 'serverOverlaps');
    } catch (_) {
      return const [];
    }
  }

  // ------------------------------------------------------------ internals

  List<PendingServerCheck> _readList(Map<String, dynamic> doc, String key) {
    final raw = doc[key];
    if (raw is! List) return <PendingServerCheck>[];
    return [
      for (final e in raw)
        if (e is Map)
          if (PendingServerCheck.tryParse(e) case final p?) p
    ];
  }

  Future<T> _serial<T>(Future<T> Function() op) {
    final run = _tail.then((_) => op());
    _tail = run.then((_) {}, onError: (_) {});
    return run;
  }

  Future<Map<String, dynamic>> _load() async {
    final file = await _fileProvider();
    if (!await file.exists()) return <String, dynamic>{};
    final text = await file.readAsString();
    if (text.trim().isEmpty) return <String, dynamic>{};
    final decoded = jsonDecode(text);
    if (decoded is! Map) throw const FormatException('bad local learning file');
    return Map<String, dynamic>.from(decoded);
  }

  Future<bool> _save(Map<String, dynamic> doc) async {
    try {
      final file = await _fileProvider();
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(jsonEncode(doc), flush: true);
      await tmp.rename(file.path);
      return true;
    } catch (_) {
      return false;
    }
  }
}

/// مرجع صف محلي بانتظار مطابقة الخادم (بلا أي محتوى).
class PendingServerCheck {
  const PendingServerCheck(
      {required this.category, required this.id, required this.at});

  /// اسم صنف الاستخلاص: memory | knowledge | experience | skill.
  final String category;
  final String id;
  final DateTime at;

  String get key => '$category:$id';

  Map<String, Object?> toJson() =>
      {'category': category, 'id': id, 'at': at.toUtc().toIso8601String()};

  static PendingServerCheck? tryParse(Map<dynamic, dynamic> m) {
    final c = m['category'];
    final i = m['id'];
    if (c is! String || i is! String || c.isEmpty || i.isEmpty) return null;
    final at = DateTime.tryParse('${m['at']}') ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    return PendingServerCheck(category: c, id: i, at: at);
  }
}

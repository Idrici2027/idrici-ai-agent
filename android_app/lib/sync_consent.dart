import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// قرار المستخدم في إرسال المحادثات المحفوظة على الهاتف إلى الخادم (C5B3).
///
/// - [unasked]: لم يُسأل بعد (أو الملف غير مقروء). **لا يُرسل شيء**.
/// - [granted]: وافق صراحةً؛ يجوز رفع المحادثات والرسائل المعلّقة.
/// - [declined]: رفض؛ كل شيء يبقى على الهاتف ولا يخرج منه.
enum SyncConsent {
  unasked,
  granted,
  declined;

  static SyncConsent? parse(Object? raw) {
    for (final v in SyncConsent.values) {
      if (v.name == raw) return v;
    }
    return null;
  }
}

/// يحفظ [SyncConsent] في ملف JSON صغير واحد خارج ملف النسخة وقاعدة العقل
/// (نمط `LocalLearningState`): بلا جدول ولا ترحيلة ولا نظام تخزين جديد.
///
/// القاعدة الأمنية: **لا موافقة بالافتراض**. الملف المفقود أو التالف أو غير
/// الكائن أو بقيمة غير معروفة = [SyncConsent.unasked] (فلا يرسل أحد شيئاً ولا
/// تُعدّ موافقة). الموافقة لا تُقرأ إلا من قيمة `granted` صريحة كتبها المستخدم.
///
/// إن فشلت كتابة الملف بعد اختيار صريح فالاختيار يبقى في الذاكرة طوال الجلسة
/// (فلا يُتجاهل جوابٌ أعطاه المستخدم للتو)، ثم يُسأل من جديد في الجلسة التالية.
class SyncConsentStore {
  /// [fileName] اسم ملف آخر لموافقة مستقلة بالنمط نفسه (C5B4: موافقة إرسال
  /// الأسئلة المؤجلة منفصلة عن موافقة مزامنة المحادثات، فلا تُعدّ إحداهما
  /// موافقة على الأخرى؛ C5B5: وكذلك موافقة الذكريات والتجارب والمهارات).
  SyncConsentStore({Future<File> Function()? file, String? fileName})
      : _fileProvider = file ??
            (() => _defaultFile(fileName ?? SyncConsentStore.fileName));

  static const String fileName = 'idrici_sync_consent.json';

  /// ملف موافقة إرسال الأسئلة المؤجلة (C5B4).
  static const String deferredFileName = 'idrici_deferred_sync_consent.json';

  /// ملف موافقة إرسال الذكريات والتجارب والمهارات (C5B5). مستقل عن موافقة
  /// مزامنة المحادثات وعن موافقة الأسئلة المؤجلة: لا تُعدّ إحداها موافقة على
  /// غيرها، ولا يُقرأ هذا الملف من أي موافقة أخرى.
  static const String brainFileName = 'idrici_brain_items_consent.json';

  final Future<File> Function() _fileProvider;
  Future<void> _tail = Future<void>.value();

  /// آخر اختيار صريح في هذه الجلسة (يعلو الملف).
  SyncConsent? _session;

  static Future<File> _defaultFile(String name) async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}${Platform.pathSeparator}$name');
  }

  /// القرار الحالي. لا يرمي أبداً.
  Future<SyncConsent> read() async {
    final session = _session;
    if (session != null) return session;
    try {
      final file = await _fileProvider();
      if (!await file.exists()) return SyncConsent.unasked;
      final text = await file.readAsString();
      if (text.trim().isEmpty) return SyncConsent.unasked;
      final decoded = jsonDecode(text);
      if (decoded is! Map) return SyncConsent.unasked;
      return SyncConsent.parse(decoded['consent']) ?? SyncConsent.unasked;
    } catch (_) {
      return SyncConsent.unasked;
    }
  }

  /// هل وافق المستخدم صراحةً؟ (هذه هي بوابة الرفع في `LocalBackup`.)
  Future<bool> isGranted() async => (await read()) == SyncConsent.granted;

  /// يحفظ اختياراً صريحاً ([SyncConsent.granted] أو [SyncConsent.declined]).
  /// يعيد false إن تعذّرت كتابة الملف (يبقى الاختيار سارياً في هذه الجلسة).
  /// [SyncConsent.unasked] ليس اختياراً ولا يُكتب.
  Future<bool> write(SyncConsent value) {
    if (value == SyncConsent.unasked) return Future<bool>.value(false);
    _session = value;
    final run = _tail.then<bool>((_) async {
      try {
        final file = await _fileProvider();
        await file.parent.create(recursive: true);
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(
          jsonEncode({
            'consent': value.name,
            'updatedAt': DateTime.now().toUtc().toIso8601String(),
          }),
          flush: true,
        );
        await tmp.rename(file.path);
        return true;
      } catch (_) {
        return false;
      }
    });
    _tail = run.then((_) {});
    return run;
  }
}

import 'dart:math';

/// معرّفات المحادثات المحلية (C5).
///
/// تُنشأ على الهاتف دون أي اتصال، فيبدأ المستخدم محادثة جديدة ويكتب ويحفظ
/// حتى لو كان خادم Render نائماً أو الإنترنت مقطوعاً. الشكل `loc-` ثم 32
/// خانة سداسية عشرية (36 حرفاً) يطابق ما يقبله الخادم عند الاستعادة
/// (`[A-Za-z0-9_-]{1,64}`)، فتصعد المحادثة إلى الخادم بالمعرّف نفسه لاحقاً
/// عبر `LocalBackup.restoreMissing` دون أي تحويل.
class LocalConversationId {
  const LocalConversationId._();

  static const String prefix = 'loc-';

  static final RegExp _serverSafe = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

  /// معرّف جديد عشوائي (32 خانة سداسية). [random] للاختبارات فقط.
  static String generate({Random? random}) {
    final rng = random ?? Random.secure();
    final buffer = StringBuffer(prefix);
    for (var i = 0; i < 32; i++) {
      buffer.write(rng.nextInt(16).toRadixString(16));
    }
    return buffer.toString();
  }

  /// هل أُنشئ المعرّف على الهاتف (لا على الخادم)؟
  static bool isLocal(String id) => id.startsWith(prefix);

  /// هل يقبله الخادم معرّفاً عند الاستعادة؟
  static bool isServerSafe(String id) => _serverSafe.hasMatch(id);
}

// اختبارات حفظ ملفات المكتبة الخادمية محلياً (لم تُشغَّل في بيئة الإعداد: لا Flutter SDK).
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/world/world_store.dart';

List<int> pdf() => [...'%PDF-1.4\n'.codeUnits, ...List.filled(200, 65), ...'\n%%EOF\n'.codeUnits];

void main() {
  test('serverProductDir: آمن ومستقر لمعرّف يحوي «:»', () {
    final d = WorldStore.serverProductDir('p:job:zayd:1:ab12cd:v1');
    expect(RegExp(r'^[A-Za-z0-9_\-]{1,64}$').hasMatch(d), isTrue);
    expect(d, WorldStore.serverProductDir('p:job:zayd:1:ab12cd:v1'));
    expect(d, isNot(WorldStore.serverProductDir('p:job:zayd:1:ab12cd:v2')));
  });

  test('safeServerFileName: يُبقي الآمن وينظّف غيره ويرفض النوع غير المدعوم', () {
    expect(WorldStore.safeServerFileName('report.pdf', 'pdf'), 'report.pdf');
    expect(WorldStore.safeServerFileName('my report (1).v2.pdf', 'pdf'), 'my_report__1__v2.pdf');
    expect(WorldStore.safeServerFileName('../x.pdf', 'pdf'), isNot(contains('/')));
    expect(WorldStore.safeServerFileName('run.exe', 'exe'), isNull);
  });

  test('saveServerProductFile: يرفض بصمة خاطئة ويقبل الصحيحة ثم readLibraryBytes يعيدها', () async {
    final dir = await Directory.systemTemp.createTemp('wsrv');
    final store = WorldStore(rootOverride: dir);
    final bytes = pdf();
    final good = sha256.convert(bytes).toString();
    final bad = await store.saveServerProductFile('p:w1:v1', 'a.pdf', 'pdf', bytes, 'f' * 64);
    expect(bad['valid'], isFalse);
    expect(bad['error'], 'sha256_mismatch');
    final ok = await store.saveServerProductFile('p:w1:v1', 'a.pdf', 'pdf', bytes, good);
    expect(ok['valid'], isTrue);
    expect(ok['sha256'], good);
    final back = await store.readLibraryBytes(ok['path'] as String);
    expect(back, isNotNull);
    expect(sha256.convert(back!).toString(), good);
    expect(await store.readLibraryBytes('world/library/../../etc/passwd'), isNull);
    await dir.delete(recursive: true);
  });
}

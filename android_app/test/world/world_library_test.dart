// اختبارات حفظ والتحقق من ملفات مكتبة المخبر (لم تُشغَّل في بيئة الإعداد: لا SDK).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/world/world_store.dart';

List<int> pdf() => [...'%PDF-1.4\n'.codeUnits, ...List.filled(200, 65), ...'\n%%EOF\n'.codeUnits];

void main() {
  test('validLibraryBytes: ترويسات صحيحة تُقبل وغيرها تُرفض', () {
    expect(WorldStore.validLibraryBytes('pdf', pdf()), isTrue);
    expect(WorldStore.validLibraryBytes('pdf', List.filled(300, 0)), isFalse);
    expect(WorldStore.validLibraryBytes('png', [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, ...List.filled(80, 1)]), isTrue);
    expect(WorldStore.validLibraryBytes('zip', [0x50, 0x4B, 0x03, 0x04, ...List.filled(80, 1)]), isTrue);
    expect(WorldStore.validLibraryBytes('exe', pdf()), isFalse);
    expect(WorldStore.validLibraryBytes('pdf', []), isFalse);
  });

  test('saveLibraryFile: حفظ ذرّي + بصمة + رفض الأسماء الخطرة', () async {
    final dir = await Directory.systemTemp.createTemp('wl');
    final store = WorldStore(rootOverride: dir);
    final r = await store.saveLibraryFile('w1_noor', 'w1_noor_v1.pdf', pdf());
    expect(r['valid'], isTrue);
    expect(r['path'], 'world/library/w1_noor/w1_noor_v1.pdf');
    expect(await store.libraryAbsolutePath(r['path'] as String), isNotNull);
    expect((await store.saveLibraryFile('../x', 'a.pdf', pdf()))['valid'], isFalse);
    expect((await store.saveLibraryFile('w1', '../a.pdf', pdf()))['valid'], isFalse);
    expect((await store.saveLibraryFile('w1', 'bad.pdf', List.filled(300, 0)))['valid'], isFalse);
    expect(await store.libraryAbsolutePath('world/library/../../x.pdf'), isNull);
    await dir.delete(recursive: true);
  });
}

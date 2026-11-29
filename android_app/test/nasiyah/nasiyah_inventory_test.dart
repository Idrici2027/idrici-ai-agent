import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/nasiyah/nasiyah_inventory.dart';

// C9 inventory tests. STATUS: written but NOT executed (no Flutter SDK).
// Run: cd android_app && flutter test test/nasiyah/nasiyah_inventory_test.dart

void main() {
  late Directory root;
  setUp(() {
    root = Directory.systemTemp.createTempSync('c9');
    Directory('${root.path}/lib/nasiyah').createSync(recursive: true);
    File('${root.path}/lib/a.dart').writeAsStringSync('class Foo {} bar() {}');
    File('${root.path}/lib/b.dart').writeAsStringSync('_notifyLater(x)');
  });
  tearDown(() => root.deleteSync(recursive: true));

  void spec(List<Map<String, Object?>> checks) =>
      File('${root.path}/lib/nasiyah/inventory_spec.json')
          .writeAsStringSync(jsonEncode({'checks': checks}));

  Map<String, Object?> check(String id, String kind, List<String> files,
          List<String> all, [List<String>? placeholder]) =>
      {
        'id': id, 'kind': kind, 'title': id, 'files': files, 'all': all,
        if (placeholder != null) 'placeholder': placeholder,
      };

  test('statuses: present, partial, missing, placeholder, absent files', () async {
    spec([
      check('p', 'capability', ['lib/'], ['class Foo', r'bar\(']),
      check('q', 'capability', ['lib/'], ['class Foo', 'zzz']),
      check('m', 'safeguard', ['lib/'], ['nothing']),
      check('h', 'capability', ['lib/b.dart'], ['_notify'], [r'_notifyLater\(']),
      check('n', 'capability', ['nodir/', 'nofile.dart'], ['x']),
    ]);
    final r = await NasiyahInventory().scan(root);
    final s = {for (final f in r.findings) f.id: f.status};
    expect(s['p'], InventoryStatus.present);
    expect(s['q'], InventoryStatus.partial);
    expect(s['m'], InventoryStatus.missing);
    expect(s['h'], InventoryStatus.placeholder);
    expect(s['n'], InventoryStatus.missing);
  });

  test('buckets: existing / missing_or_incomplete / weaknesses', () async {
    spec([
      check('p', 'capability', ['lib/'], ['class Foo']),
      check('q', 'capability', ['lib/'], ['zzz']),
      check('m', 'safeguard', ['lib/'], ['nothing']),
      check('ok', 'safeguard', ['lib/'], ['class Foo']),
    ]);
    final r = await NasiyahInventory().scan(root);
    expect(r.existing.map((f) => f.id), ['p']);
    expect(r.missingOrIncomplete.map((f) => f.id), ['q']);
    expect(r.weaknesses.map((f) => f.id), ['m']);
  });

  test('save writes JSON readable later and changes no project file', () async {
    spec([check('p', 'capability', ['lib/'], ['class Foo'])]);
    final before = File('${root.path}/lib/a.dart').readAsStringSync();
    final r = await NasiyahInventory().scan(root);
    final out = await r.save(File('${root.path}/out/inv.json'));
    final j = jsonDecode(out.readAsStringSync()) as Map<String, dynamic>;
    expect(j['summary']['existing'], 1);
    expect(File('${root.path}/lib/a.dart').readAsStringSync(), before);
  });
}

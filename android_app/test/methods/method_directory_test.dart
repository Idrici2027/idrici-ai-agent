import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_storage.dart';
import 'package:idrici_ai/brain/brain_storage_location.dart';
import 'package:idrici_ai/methods/methods.dart';
import 'package:idrici_ai/nasiyah/nasiyah_capability_gap_detector.dart';

// اختبارات طبقة الوصول الموحَّدة للأساليب (C22).
// الحالة: كُتبت ولم تُشغَّل (لا Dart ولا Flutter SDK في بيئة الإعداد).
// للتشغيل: cd android_app && flutter test test/methods/method_directory_test.dart

/// خادم لا يُستدعى في هذه الاختبارات: الإضافة وقراءة السجل محليتان.
class _NoRemote implements MethodRemote {
  @override
  Future<Map<String, dynamic>> research(
    String name, {
    Map<String, dynamic>? known,
    List<Map<String, dynamic>> history = const [],
    Map<String, dynamic>? clarification,
    bool havePack = false,
    bool refresh = false,
  }) =>
      throw UnsupportedError('not used');

  @override
  Future<Map<String, dynamic>> explain({
    required String name,
    required String lang,
    required Map<String, dynamic> pack,
    String? focus,
  }) =>
      throw UnsupportedError('not used');

  @override
  Future<Map<String, dynamic>> exam({
    required String name,
    required String lang,
    required int level,
    required Map<String, dynamic> pack,
    required List<String> avoid,
  }) =>
      throw UnsupportedError('not used');

  @override
  Future<Map<String, dynamic>> grade({
    required Map<String, dynamic> exam,
    required Map<String, String> answers,
    required String lang,
  }) =>
      throw UnsupportedError('not used');
}

void main() {
  late Directory tmp;
  late BrainStorage storage;
  late MethodLibrary library;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('idrici_c22_');
    storage = BrainStorage(
      provider: InternalBrainLocationProvider(baseDirectory: () async => tmp),
    );
    await storage.initialize();
    library = MethodLibrary(
      registry: MemoryMethodRegistryStore(),
      storage: storage,
      remote: _NoRemote(),
      purge: (kind, id) async {},
    );
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('built-in entries point at the original registry objects', () {
    const directory = MethodDirectory();
    final entries = directory.builtIn();
    expect(entries.length, builtInRegisteredMethods.length);
    for (var i = 0; i < entries.length; i++) {
      final original = builtInRegisteredMethods[i];
      expect(entries[i].kind, MethodKind.builtIn);
      expect(entries[i].name, original.name);
      expect(entries[i].origin, original.where);
      expect(identical(entries[i].source, original), isTrue);
      expect(identical(entries[i].registered, original), isTrue);
    }
    expect(entries.map((e) => e.id).toSet().length, entries.length);
  });

  test('suggested entries cover the whole catalog without copying it', () {
    const directory = MethodDirectory();
    final entries = directory.suggested();
    final catalogIds = [
      for (final list in methodSuggestionCatalog.values)
        for (final s in list) s.id,
    ];
    expect(entries.map((e) => e.id).toList(), catalogIds);
    for (final entry in entries) {
      expect(entry.kind, MethodKind.suggested);
      expect(entry.suggestion, isNotNull);
      expect(entry.userRecord, isNull);
    }
  });

  test('without a library there are no user methods and nothing breaks', () async {
    const directory = MethodDirectory();
    expect(await directory.userMethods(), isEmpty);
    expect(await directory.libraryNames(), isEmpty);
    final existing = await directory.existing();
    expect(existing.map((e) => e.id).toList(),
        directory.builtIn().map((e) => e.id).toList());
  });

  test('user methods come from MethodLibrary and keep the same record', () async {
    final directory = MethodDirectory(library: library);
    final record = await library.addName('K-means');
    final users = await directory.userMethods();
    expect(users.length, 1);
    expect(users.single.kind, MethodKind.userLibrary);
    expect(users.single.id, record.id);
    expect(users.single.name, 'K-means');
    expect(identical(users.single.userRecord, record), isTrue);
    expect(users.single.origin, userMethodsOrigin);
    expect(await directory.libraryNames(), ['K-means']);
  });

  test('existing lists user methods then built-in, never suggestions', () async {
    final directory = MethodDirectory(library: library);
    await library.addName('K-means');
    final existing = await directory.existing();
    expect(existing.first.kind, MethodKind.userLibrary);
    expect(existing.skip(1).every((e) => e.kind == MethodKind.builtIn), isTrue);
    expect(existing.any((e) => e.kind == MethodKind.suggested), isFalse);
  });

  test('findById reaches every kind and returns null for unknown ids', () async {
    final directory = MethodDirectory(library: library);
    final record = await library.addName('K-means');
    expect((await directory.findById(record.id))?.kind, MethodKind.userLibrary);
    final builtIn = directory.builtIn().first;
    expect((await directory.findById(builtIn.id))?.kind, MethodKind.builtIn);
    final suggested = directory.suggested().first;
    expect((await directory.findById(suggested.id))?.kind, MethodKind.suggested);
    expect(await directory.findById('no-such-method'), isNull);
  });

  test('suggest passes the library names to the C21 suggester', () async {
    final directory = MethodDirectory(library: library);
    final first = directory.suggested().first;
    await library.addName(first.name);
    final report = await directory.suggest(CapabilityGapReport(const []));
    expect(report.libraryNamesConsulted, 1);
    expect(report.builtInConsulted, builtInRegisteredMethods.length);
  });

  test('the entry point still exposes the original library API', () {
    expect(MethodLibrary.nameKey('K-means'), MethodLibrary.nameKey('k means'));
    expect(methodSectionType, 'method_section');
    expect(normalizeMethodName('  SHA  256 '), 'sha 256');
  });
}

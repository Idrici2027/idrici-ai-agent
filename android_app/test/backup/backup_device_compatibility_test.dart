import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_device_compatibility.dart';
import 'package:idrici_ai/backup/backup_format.dart';
import 'package:idrici_ai/backup/backup_validator.dart';
import 'package:idrici_ai/backup/backup_zip.dart';

// WRITTEN, NOT EXECUTED (no Dart/Flutter SDK available). The decision logic
// is exercised by tools/check_device_compatibility.py (a transcription).

Map<String, dynamic> _manifest({int schema = 2, int fv = 1}) => {
      'format': kBackupFormatName,
      'formatVersion': fv,
      'backupId': 'b1',
      'createdAt': '2026-03-04T05:06:07.089Z',
      'appVersion': '1.0.0',
      'database': {
        'entry': kDatabaseEntry,
        'sizeBytes': 4096,
        'sha256': 'a' * 64,
        'schemaVersion': schema,
        'brainId': 'brain-1',
        'brainCreatedAt': '2026-03-01T00:00:00.000Z',
        'tableCounts': {
          for (final t in kRequiredTablesBySchemaVersion[schema] ?? <String>{}) t: 0
        },
      },
      'entries': [kManifestEntry, kDatabaseEntry, kChecksumsEntry],
    };

void main() {
  const v = DeviceCompatibilityValidator();

  test('valid current manifest is compatible', () {
    final r = v.checkManifest(_manifest(schema: kLatestSupportedSchemaVersion));
    expect(r.isCompatible, isTrue);
    expect(r.requiresMigration, isFalse);
  });

  test('older supported schema is compatible and requires migration', () {
    final r = v.checkManifest(_manifest(schema: 1));
    expect(r.isCompatible, isTrue);
    expect(r.requiresMigration, kLatestSupportedSchemaVersion > 1);
  });

  test('unsupported format version and newer schema are both reported', () {
    final m = _manifest(fv: 99);
    (m['database'] as Map)['schemaVersion'] = kLatestSupportedSchemaVersion + 1;
    final r = v.checkManifest(m);
    expect(r.codes, contains(DeviceCompatibilityCode.unsupportedFormatVersion));
    expect(r.codes, contains(DeviceCompatibilityCode.schemaNewerThanDevice));
  });

  test('missing metadata is listed', () {
    final m = _manifest()..remove('appVersion');
    (m['database'] as Map).remove('brainId');
    final r = v.checkManifest(m);
    expect(r.isCompatible, isFalse);
    expect(r.issues.map((i) => i.field), containsAll(['appVersion', 'database.brainId']));
  });

  test('malformed JSON / non-object', () {
    expect(v.checkManifestBytes(utf8.encode('{')).codes,
        [DeviceCompatibilityCode.manifestMalformed]);
    expect(v.checkManifestBytes(utf8.encode('[]')).codes,
        [DeviceCompatibilityCode.manifestMalformed]);
  });

  test('missing required tables for the declared schema', () {
    final m = _manifest();
    ((m['database'] as Map)['tableCounts'] as Map).remove('memories');
    expect(v.checkManifest(m).codes,
        contains(DeviceCompatibilityCode.requiredTablesMissing));
  });

  test('checkArchive reads only the manifest and leaves the archive untouched',
      () async {
    final dir = await Directory.systemTemp.createTemp('compat');
    try {
      final f = File('${dir.path}/a.idrici');
      await writeStoredZip(f, [
        ZipSource.bytes(kManifestEntry,
            Uint8List.fromList(utf8.encode(jsonEncode(_manifest())))),
      ]);
      final before = await f.readAsBytes();
      final r = await v.checkArchive(f);
      expect(r.isCompatible, isTrue);
      expect(await f.readAsBytes(), before);
      expect((await dir.list().toList()).length, 1);
      final missing = await v.checkArchive(File('${dir.path}/nope'));
      expect(missing.codes, [DeviceCompatibilityCode.manifestUnreadable]);
    } finally {
      await dir.delete(recursive: true);
    }
  });
}

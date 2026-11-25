import 'dart:convert';

import 'backup_exceptions.dart';

/// Idrici backup archive format. Version of the CONTAINER layout, independent
/// of the database schema version. Documented in docs/BACKUP_FORMAT.md.
const int kBackupFormatVersion = 1;
const String kBackupFormatName = 'idrici-brain-backup';
const String kBackupFileExtension = 'idrici';

const String kManifestEntry = 'manifest.json';
const String kDatabaseEntry = 'brain.sqlite';
const String kChecksumsEntry = 'checksums.sha256';
const String kSqliteChecksumAlgorithm = 'sha256';

/// Description of the SQLite snapshot stored in the archive.
class BackupDatabaseInfo {
  const BackupDatabaseInfo({
    required this.entry,
    required this.sizeBytes,
    required this.sha256,
    required this.schemaVersion,
    required this.tableCounts,
    required this.brainId,
    required this.brainCreatedAt,
  });

  final String entry;
  final int sizeBytes;
  final String sha256;
  final int schemaVersion;

  /// Row count of EVERY user table of the snapshot (links included).
  final Map<String, int> tableCounts;
  final String brainId;
  final String brainCreatedAt;

  Map<String, Object?> toJson() => {
        'entry': entry,
        'sizeBytes': sizeBytes,
        'checksumAlgorithm': kSqliteChecksumAlgorithm,
        'sha256': sha256,
        'schemaVersion': schemaVersion,
        'brainId': brainId,
        'brainCreatedAt': brainCreatedAt,
        'tableCounts': tableCounts,
      };
}

/// ملخص لقطة العقل الموحدة (B129) المضمَّنة في `brain.sqlite` (جدول
/// `brain_meta` الموجود، المفتاح `unified_backup_foundation`).
///
/// حقل **اختياري** في المانيفست (إضافة داخل الإصدار 1 كما تسمح قواعد
/// التوافق في docs/BACKUP_FORMAT.md): لا يحمل إلا أعداداً وبصمة، أما المحتوى
/// فيبقى في القاعدة المضمَّنة. بصمته تُطابَق عند الاستعادة بما في القاعدة.
class BackupBrainFoundationInfo {
  const BackupBrainFoundationInfo({
    required this.format,
    required this.formatVersion,
    required this.sha256,
    required this.sizeBytes,
    required this.complete,
    required this.itemCount,
    required this.tombstoneCount,
    required this.counts,
  });

  /// اسم تنسيق اللقطة (`idrici-brain-foundation`).
  final String format;
  final int formatVersion;

  /// SHA-256 لبايتات JSON اللقطة المخزَّنة في `brain_meta` كما هي.
  final String sha256;
  final int sizeBytes;

  /// هل كانت كل المصادر مقروءة كاملة وقت النسخ (`BrainBackupSnapshot.isComplete`).
  final bool complete;
  final int itemCount;

  /// كل علامات الحذف النهائي المحمولة (هاتف وخادم).
  final int tombstoneCount;

  /// عدد العناصر المحتفَظ بها لكل نوع.
  final Map<String, int> counts;

  Map<String, Object?> toJson() => {
        'format': format,
        'formatVersion': formatVersion,
        'sha256': sha256,
        'sizeBytes': sizeBytes,
        'complete': complete,
        'itemCount': itemCount,
        'tombstoneCount': tombstoneCount,
        'counts': counts,
      };

  /// قراءة صارمة: الحقل إن وُجد يجب أن يكون سليماً كاملاً (لا تخمين).
  static BackupBrainFoundationInfo parse(Object? raw) {
    if (raw is! Map<String, dynamic>) {
      throw const BackupVerificationException(
          'brainFoundation section is not an object');
    }
    String str(String k) {
      final v = raw[k];
      if (v is! String || v.isEmpty) {
        throw BackupVerificationException('brainFoundation.$k missing');
      }
      return v;
    }

    int integer(String k) {
      final v = raw[k];
      if (v is! int || v < 0) {
        throw BackupVerificationException('brainFoundation.$k missing');
      }
      return v;
    }

    final hash = str('sha256');
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) {
      throw const BackupVerificationException(
          'brainFoundation.sha256 is not a SHA-256');
    }
    final complete = raw['complete'];
    if (complete is! bool) {
      throw const BackupVerificationException(
          'brainFoundation.complete missing');
    }
    final counts = raw['counts'];
    if (counts is! Map<String, dynamic>) {
      throw const BackupVerificationException('brainFoundation.counts missing');
    }
    return BackupBrainFoundationInfo(
      format: str('format'),
      formatVersion: integer('formatVersion'),
      sha256: hash,
      sizeBytes: integer('sizeBytes'),
      complete: complete,
      itemCount: integer('itemCount'),
      tombstoneCount: integer('tombstoneCount'),
      counts: {
        for (final e in counts.entries)
          e.key: e.value is int && (e.value as int) >= 0
              ? e.value as int
              : throw BackupVerificationException(
                  'brainFoundation.counts.${e.key} is not a count'),
      },
    );
  }
}

/// manifest.json
class BackupManifest {
  const BackupManifest({
    required this.backupId,
    required this.createdAt,
    required this.appVersion,
    required this.database,
    this.brainFoundation,
  });

  final String backupId;

  /// ISO-8601 UTC.
  final String createdAt;
  final String appVersion;
  final BackupDatabaseInfo database;

  /// ملخص اللقطة الموحدة؛ null لنسخة قديمة (قبل B129) أو بلا لقطة.
  final BackupBrainFoundationInfo? brainFoundation;

  int get formatVersion => kBackupFormatVersion;

  Map<String, Object?> toJson() => {
        'format': kBackupFormatName,
        'formatVersion': kBackupFormatVersion,
        'backupId': backupId,
        'createdAt': createdAt,
        'appVersion': appVersion,
        'database': database.toJson(),
        if (brainFoundation != null) 'brainFoundation': brainFoundation!.toJson(),
        'entries': [kManifestEntry, kDatabaseEntry, kChecksumsEntry],
      };

  /// Deterministic, human-readable JSON (UTF-8).
  List<int> encode() =>
      utf8.encode('${const JsonEncoder.withIndent('  ').convert(toJson())}\n');

  /// Strict parse used by read-back verification. Throws
  /// [BackupVerificationException] on any structural problem.
  static BackupManifest parse(List<int> bytes) {
    final Object? root;
    try {
      root = jsonDecode(utf8.decode(bytes));
    } catch (e) {
      throw BackupVerificationException('manifest.json is not valid JSON: $e');
    }
    if (root is! Map<String, dynamic>) {
      throw const BackupVerificationException('manifest.json is not an object');
    }
    if (root['format'] != kBackupFormatName) {
      throw BackupVerificationException(
          'Unknown backup format: ${root['format']}');
    }
    final fv = root['formatVersion'];
    if (fv is! int) {
      throw const BackupVerificationException('formatVersion missing');
    }
    if (fv != kBackupFormatVersion) {
      throw BackupVerificationException(
          'Unsupported backup format version $fv (this app writes '
          '$kBackupFormatVersion)');
    }
    final db = root['database'];
    if (db is! Map<String, dynamic>) {
      throw const BackupVerificationException('database section missing');
    }
    final counts = db['tableCounts'];
    if (counts is! Map<String, dynamic>) {
      throw const BackupVerificationException('tableCounts missing');
    }
    String str(Map<String, dynamic> m, String k) {
      final v = m[k];
      if (v is! String || v.isEmpty) {
        throw BackupVerificationException('manifest field "$k" missing');
      }
      return v;
    }

    int integer(Map<String, dynamic> m, String k) {
      final v = m[k];
      if (v is! int) {
        throw BackupVerificationException('manifest field "$k" missing');
      }
      return v;
    }

    return BackupManifest(
      brainFoundation: root.containsKey('brainFoundation')
          ? BackupBrainFoundationInfo.parse(root['brainFoundation'])
          : null,
      backupId: str(root, 'backupId'),
      createdAt: str(root, 'createdAt'),
      appVersion: str(root, 'appVersion'),
      database: BackupDatabaseInfo(
        entry: str(db, 'entry'),
        sizeBytes: integer(db, 'sizeBytes'),
        sha256: str(db, 'sha256'),
        schemaVersion: integer(db, 'schemaVersion'),
        brainId: str(db, 'brainId'),
        brainCreatedAt: str(db, 'brainCreatedAt'),
        tableCounts: {
          for (final e in counts.entries)
            e.key: e.value is int
                ? e.value as int
                : throw BackupVerificationException(
                    'tableCounts.${e.key} is not an integer'),
        },
      ),
    );
  }
}

/// `checksums.sha256` uses the `sha256sum` layout: "<hex>  <name>\n".
String formatChecksums(Map<String, String> sha256ByEntry) {
  final names = sha256ByEntry.keys.toList()..sort();
  return names.map((n) => '${sha256ByEntry[n]}  $n\n').join();
}

/// Parses [formatChecksums] output. Throws [BackupVerificationException].
Map<String, String> parseChecksums(String text) {
  final out = <String, String>{};
  final re = RegExp(r'^([0-9a-f]{64})  ([^\s/\\]+)$');
  for (final line in text.split('\n')) {
    if (line.isEmpty) continue;
    final m = re.firstMatch(line);
    if (m == null) {
      throw BackupVerificationException('Malformed checksums line: "$line"');
    }
    if (out.containsKey(m.group(2))) {
      throw BackupVerificationException('Duplicate checksum for ${m.group(2)}');
    }
    out[m.group(2)!] = m.group(1)!;
  }
  return out;
}

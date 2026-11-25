import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show Digest, sha256;
import 'package:sqlite3/sqlite3.dart';

import '../brain/brain_migrations.dart';
import 'backup_exceptions.dart' show BackupVerificationException;
import 'backup_format.dart';
import 'backup_sql.dart';
import 'backup_zip.dart' show crc32Update, isSafeEntryName;

// Part 3C2-A — Backup validation engine.
//
// SCOPE: read-only inspection of a `.idrici` archive written by the 3C1
// BackupEngine (docs/BACKUP_FORMAT.md). It does NOT restore, stage, activate,
// replace, roll back or migrate anything, and it never touches the live Brain
// database. Staging (3C2-B) will call [BackupValidator.validate] first.
//
// The manifest is never trusted: every claim (entry set, sizes, checksums,
// schema version, brain id, row counts) is re-derived from the archive bytes
// and from the SQLite file itself.
//
// SECURITY
//  * Entry names are only ever compared with the three known names; no entry
//    is ever written to a path derived from its name.
//  * The database entry is streamed to ONE scratch file whose name is a
//    constant ([kValidationScratchFileName]) inside a private, uniquely named
//    sub-directory of a caller-supplied directory, opened read-only, and
//    always deleted (success, failure or exception). It is an inspection copy
//    for PRAGMA checks, not a restoration database.
//  * Failure messages carry codes, entry names and counts only. They never
//    contain database rows, manifest values other than the version numbers,
//    or raw SQLite messages. Nothing is logged.

/// Reason a backup was rejected. Stable: 3C2-B and the UI can switch on it.
enum BackupValidationCode {
  archiveNotFound,
  archiveUnreadable,
  archiveTruncated,
  archiveCorrupt,
  unsupportedArchiveFeature,
  unsafeEntryName,
  duplicateEntry,
  missingEntry,
  unexpectedEntry,
  entryTooLarge,
  manifestMalformed,
  manifestFieldMissing,
  unsupportedFormat,
  unsupportedFormatVersion,
  unsupportedSchemaVersion,
  checksumsMalformed,
  checksumMissing,
  checksumMismatch,
  sizeMismatch,
  databaseInvalid,
  missingTables,
  integrityCheckFailed,
  foreignKeyCheckFailed,
  databaseMetadataMismatch,
  tableCountMismatch,
  scratchUnavailable,
  internalError,
}

/// Facts that were verified. Present only on success.
class BackupValidationReport {
  const BackupValidationReport({
    required this.backupId,
    required this.createdAt,
    required this.appVersion,
    required this.formatVersion,
    required this.schemaVersion,
    required this.brainId,
    required this.databaseSizeBytes,
    required this.databaseSha256,
    required this.tableCounts,
    this.brainFoundationSha256,
  });

  final String backupId;
  final String createdAt;
  final String appVersion;
  final int formatVersion;
  final int schemaVersion;
  final String brainId;
  final int databaseSizeBytes;
  final String databaseSha256;

  /// Row counts measured on the archived database (not copied from the
  /// manifest).
  final Map<String, int> tableCounts;

  /// B129C (additive): SHA-256 that the manifest declares for the embedded
  /// brain foundation (`brainFoundation.sha256`), or null for a backup made
  /// before B129 (no such section). The direct staging workflow hands it to
  /// the final-deletion step so a foundation that differs from what the
  /// manifest declared is refused, exactly as on the migration path.
  final String? brainFoundationSha256;
}

/// Outcome of [BackupValidator.validate]. Never throws for a bad backup.
class BackupValidationResult {
  const BackupValidationResult.valid(BackupValidationReport this.report)
      : code = null,
        message = null;
  const BackupValidationResult.invalid(
      BackupValidationCode this.code, String this.message)
      : report = null;

  final BackupValidationReport? report;
  final BackupValidationCode? code;
  final String? message;

  bool get isValid => report != null;
}

/// Internal control-flow exception, always converted to a result.
class _Reject implements Exception {
  _Reject(this.code, this.message);
  final BackupValidationCode code;
  final String message;
}

/// Name of the inspection copy of the database inside the scratch directory.
const String kValidationScratchFileName = 'validation-inspect.sqlite';

/// Upper bounds. STORED entries cannot expand, but the limits stop absurd
/// declared sizes before any allocation or disk use.
const int kMaxManifestBytes = 1 << 20; // 1 MiB
const int kMaxChecksumsBytes = 4096;
const int kDefaultMaxDatabaseBytes = 2 * 1024 * 1024 * 1024; // 2 GiB

/// Backup container versions this build can read.
const Set<int> kSupportedBackupFormatVersions = {1};

/// Tables that MUST exist for each recognised schema version. Mirrors
/// `brainMigrations` (checked by tools/check_backup_validator.py). A schema
/// version missing from this map is "not recognised".
const Map<int, Set<String>> kRequiredTablesBySchemaVersion = {
  1: {'schema_migrations', 'brain_meta'},
  2: {
    'schema_migrations',
    'brain_meta',
    'projects',
    'tasks',
    'memories',
    'knowledge',
    'experiences',
    'skills',
    'knowledge_memories',
    'skill_knowledge',
    'skill_experiences',
  },
};

/// Newest schema this build understands (the migrator's target).
int get kLatestSupportedSchemaVersion => brainMigrations.last.version;

bool isSupportedSchemaVersion(int v) =>
    v >= 1 &&
    v <= kLatestSupportedSchemaVersion &&
    kRequiredTablesBySchemaVersion.containsKey(v);

const int _sigLocal = 0x04034b50;
const int _sigCentral = 0x02014b50;
const int _sigEnd = 0x06054b50;
const int _sigZip64Locator = 0x07064b50;

class _ZipEntry {
  _ZipEntry(this.name, this.crc32, this.size, this.localOffset);
  final String name;
  final int crc32;
  final int size;
  final int localOffset;
  int dataStart = -1;
}

/// Validates a backup archive. Stateless; safe to reuse.
class BackupValidator {
  const BackupValidator();

  /// Validates [archive].
  ///
  /// [scratchDirectory] receives the temporary inspection copy of the
  /// database (see the SECURITY notes above). It must exist or be creatable
  /// and must NOT be the live database directory; callers should pass an
  /// app-private temp directory. Everything created in it is removed.
  Future<BackupValidationResult> validate(
    File archive, {
    required Directory scratchDirectory,
    int maxDatabaseBytes = kDefaultMaxDatabaseBytes,
  }) async {
    try {
      return BackupValidationResult.valid(
          await _run(archive, scratchDirectory, maxDatabaseBytes));
    } on _Reject catch (r) {
      return BackupValidationResult.invalid(r.code, r.message);
    } on FileSystemException {
      return BackupValidationResult.invalid(
          BackupValidationCode.archiveUnreadable,
          'The archive could not be read');
    } catch (_) {
      // Never leak details (they could include file contents).
      return BackupValidationResult.invalid(
          BackupValidationCode.internalError, 'Unexpected validation error');
    }
  }

  Future<BackupValidationReport> _run(
      File archive, Directory scratchRoot, int maxDb) async {
    // 1. Can the archive be opened?
    if (!await archive.exists()) {
      throw _Reject(BackupValidationCode.archiveNotFound, 'Archive not found');
    }
    final length = await archive.length();
    final entries = await _readDirectory(archive, length);

    // 2. Required entries: exactly the three known names.
    final byName = <String, _ZipEntry>{};
    for (final e in entries) {
      if (!isSafeEntryName(e.name)) {
        throw _Reject(BackupValidationCode.unsafeEntryName,
            'Archive contains an unsafe entry name');
      }
      if (byName.containsKey(e.name)) {
        throw _Reject(BackupValidationCode.duplicateEntry,
            'Duplicate archive entry: ${e.name}');
      }
      byName[e.name] = e;
    }
    const required = [kManifestEntry, kChecksumsEntry, kDatabaseEntry];
    for (final n in required) {
      if (!byName.containsKey(n)) {
        throw _Reject(BackupValidationCode.missingEntry, 'Missing entry: $n');
      }
    }
    if (byName.length != required.length) {
      throw _Reject(BackupValidationCode.unexpectedEntry,
          'Archive contains unexpected entries');
    }
    final manifestEntry = byName[kManifestEntry]!;
    final checksumsEntry = byName[kChecksumsEntry]!;
    final dbEntry = byName[kDatabaseEntry]!;

    if (manifestEntry.size > kMaxManifestBytes ||
        checksumsEntry.size > kMaxChecksumsBytes ||
        dbEntry.size > maxDb) {
      throw _Reject(BackupValidationCode.entryTooLarge,
          'An archive entry exceeds the allowed size');
    }
    if (dbEntry.size == 0) {
      throw _Reject(BackupValidationCode.databaseInvalid,
          'brain.sqlite is empty');
    }
    await _locateData(archive, length, entries);

    // 3. Manifest exists and is valid JSON object with the right format.
    final manifestBytes = await _readAll(archive, manifestEntry);
    final checksumsBytes = await _readAll(archive, checksumsEntry);
    final Object? root;
    try {
      root = jsonDecode(utf8.decode(manifestBytes));
    } catch (_) {
      throw _Reject(BackupValidationCode.manifestMalformed,
          'manifest.json is not valid UTF-8 JSON');
    }
    if (root is! Map<String, dynamic>) {
      throw _Reject(BackupValidationCode.manifestMalformed,
          'manifest.json is not a JSON object');
    }

    // 4. Required manifest fields.
    final format = root['format'];
    if (format == null) {
      throw _Reject(BackupValidationCode.manifestFieldMissing,
          'Manifest field "format" is missing');
    }
    if (format != kBackupFormatName) {
      throw _Reject(BackupValidationCode.unsupportedFormat,
          'Not an Idrici Brain backup');
    }
    final fv = root['formatVersion'];
    if (fv is! int) {
      throw _Reject(BackupValidationCode.manifestFieldMissing,
          'Manifest field "formatVersion" is missing or not an integer');
    }
    final db = root['database'];
    if (db is! Map<String, dynamic>) {
      throw _Reject(BackupValidationCode.manifestFieldMissing,
          'Manifest section "database" is missing');
    }
    String str(Map<String, dynamic> m, String k, String where) {
      final v = m[k];
      if (v is! String || v.isEmpty) {
        throw _Reject(BackupValidationCode.manifestFieldMissing,
            'Manifest field "$where$k" is missing or not a string');
      }
      return v;
    }

    int integer(Map<String, dynamic> m, String k, String where) {
      final v = m[k];
      if (v is! int) {
        throw _Reject(BackupValidationCode.manifestFieldMissing,
            'Manifest field "$where$k" is missing or not an integer');
      }
      return v;
    }

    final backupId = str(root, 'backupId', '');
    final createdAt = str(root, 'createdAt', '');
    final appVersion = str(root, 'appVersion', '');
    final dbName = str(db, 'entry', 'database.');
    final dbSize = integer(db, 'sizeBytes', 'database.');
    final dbSha = str(db, 'sha256', 'database.');
    final schemaVersion = integer(db, 'schemaVersion', 'database.');
    final brainId = str(db, 'brainId', 'database.');
    final counts = db['tableCounts'];
    if (counts is! Map<String, dynamic>) {
      throw _Reject(BackupValidationCode.manifestFieldMissing,
          'Manifest field "database.tableCounts" is missing');
    }
    final claimedCounts = <String, int>{};
    for (final e in counts.entries) {
      final v = e.value;
      if (v is! int || v < 0) {
        throw _Reject(BackupValidationCode.manifestMalformed,
            'database.tableCounts has a non-integer value');
      }
      claimedCounts[e.key] = v;
    }

    // B129C: the optional foundation section must be well formed when present
    // (an unreadable declaration is a rejection, never a silent skip).
    String? foundationSha;
    if (root.containsKey('brainFoundation')) {
      try {
        foundationSha =
            BackupBrainFoundationInfo.parse(root['brainFoundation']).sha256;
      } on BackupVerificationException {
        throw _Reject(BackupValidationCode.manifestMalformed,
            'Manifest section "brainFoundation" is malformed');
      }
    }

    // 5. Backup format version.
    if (!kSupportedBackupFormatVersions.contains(fv)) {
      throw _Reject(BackupValidationCode.unsupportedFormatVersion,
          'Unsupported backup format version $fv '
          '(supported: ${kSupportedBackupFormatVersions.toList()..sort()})');
    }

    // 6. Schema version recognised (before spending time on the database).
    if (!isSupportedSchemaVersion(schemaVersion)) {
      throw _Reject(
          BackupValidationCode.unsupportedSchemaVersion,
          'Unsupported database schema version $schemaVersion '
          '(supported: 1..$kLatestSupportedSchemaVersion)');
    }
    if (dbName != kDatabaseEntry) {
      throw _Reject(BackupValidationCode.manifestMalformed,
          'Manifest names an unknown database entry');
    }

    // 7. Checksums present and correct (recomputed from the archive bytes).
    final checksums = _parseChecksums(checksumsBytes);
    for (final n in [kManifestEntry, kDatabaseEntry]) {
      if (!checksums.containsKey(n)) {
        throw _Reject(BackupValidationCode.checksumMissing,
            'checksums.sha256 has no entry for $n');
      }
    }
    if (checksums.length != 2) {
      throw _Reject(BackupValidationCode.checksumsMalformed,
          'checksums.sha256 lists unexpected names');
    }
    if (sha256.convert(manifestBytes).toString() != checksums[kManifestEntry]) {
      throw _Reject(BackupValidationCode.checksumMismatch,
          'manifest.json checksum mismatch');
    }
    if (dbEntry.size != dbSize) {
      throw _Reject(BackupValidationCode.sizeMismatch,
          'brain.sqlite size differs from the manifest');
    }
    final d = await _digest(archive, dbEntry);
    if (d.crc32 != dbEntry.crc32) {
      throw _Reject(BackupValidationCode.checksumMismatch,
          'brain.sqlite CRC-32 mismatch');
    }
    if (d.sha256 != checksums[kDatabaseEntry]) {
      throw _Reject(BackupValidationCode.checksumMismatch,
          'brain.sqlite SHA-256 differs from checksums.sha256');
    }
    if (d.sha256 != dbSha) {
      throw _Reject(BackupValidationCode.checksumMismatch,
          'brain.sqlite SHA-256 differs from the manifest');
    }
    // The two small entries also carry a ZIP CRC.
    if (crc32Update(0, manifestBytes) != manifestEntry.crc32 ||
        crc32Update(0, checksumsBytes) != checksumsEntry.crc32) {
      throw _Reject(BackupValidationCode.checksumMismatch,
          'An entry CRC-32 does not match its content');
    }

    // 8-10. Database: header, structure, tables, integrity.
    final counted = await _inspectDatabase(
      archive: archive,
      dbEntry: dbEntry,
      scratchRoot: scratchRoot,
      schemaVersion: schemaVersion,
      brainId: brainId,
      claimedCounts: claimedCounts,
    );

    return BackupValidationReport(
      backupId: backupId,
      createdAt: createdAt,
      appVersion: appVersion,
      formatVersion: fv,
      schemaVersion: schemaVersion,
      brainId: brainId,
      databaseSizeBytes: dbEntry.size,
      databaseSha256: d.sha256,
      tableCounts: counted,
      brainFoundationSha256: foundationSha,
    );
  }

  // ------------------------------------------------------------------ ZIP

  /// Reads the central directory with strict bounds checks.
  Future<List<_ZipEntry>> _readDirectory(File file, int length) async {
    if (length < 22) {
      throw _Reject(BackupValidationCode.archiveTruncated,
          'The file is too small to be a backup archive');
    }
    final raf = await file.open();
    try {
      final tail = length < 65557 ? length : 65557;
      await raf.setPosition(length - tail);
      final buf = await raf.read(tail);
      if (buf.length != tail) {
        throw _Reject(BackupValidationCode.archiveUnreadable,
            'The archive could not be read');
      }
      final bd = ByteData.sublistView(buf);
      var eocd = -1;
      for (var i = buf.length - 22; i >= 0; i--) {
        if (bd.getUint32(i, Endian.little) == _sigEnd) {
          eocd = i;
          break;
        }
      }
      if (eocd < 0) {
        // No end record: either not a ZIP at all or cut off (a complete file
        // always ends with it). Both are rejected; the code tells them apart
        // by the leading signature.
        await raf.setPosition(0);
        final head = await raf.read(4);
        final looksZip = head.length == 4 &&
            ByteData.sublistView(head).getUint32(0, Endian.little) ==
                _sigLocal;
        throw _Reject(
            looksZip
                ? BackupValidationCode.archiveTruncated
                : BackupValidationCode.archiveCorrupt,
            looksZip
                ? 'The archive is truncated (no end record)'
                : 'The file is not a ZIP archive');
      }
      // ZIP64 or multi-disk archives are not part of format v1.
      if (eocd >= 20 &&
          bd.getUint32(eocd - 20, Endian.little) == _sigZip64Locator) {
        throw _Reject(BackupValidationCode.unsupportedArchiveFeature,
            'ZIP64 archives are not supported');
      }
      final diskNo = bd.getUint16(eocd + 4, Endian.little);
      final cdDisk = bd.getUint16(eocd + 6, Endian.little);
      final countDisk = bd.getUint16(eocd + 8, Endian.little);
      final count = bd.getUint16(eocd + 10, Endian.little);
      final cdSize = bd.getUint32(eocd + 12, Endian.little);
      final cdOffset = bd.getUint32(eocd + 16, Endian.little);
      final commentLen = bd.getUint16(eocd + 20, Endian.little);
      if (diskNo != 0 || cdDisk != 0 || countDisk != count) {
        throw _Reject(BackupValidationCode.unsupportedArchiveFeature,
            'Multi-disk archives are not supported');
      }
      if (cdOffset == 0xFFFFFFFF || cdSize == 0xFFFFFFFF || count == 0xFFFF) {
        throw _Reject(BackupValidationCode.unsupportedArchiveFeature,
            'ZIP64 archives are not supported');
      }
      if (eocd + 22 + commentLen != buf.length) {
        throw _Reject(BackupValidationCode.archiveCorrupt,
            'Unexpected data after the ZIP end record');
      }
      if (count > 64) {
        // Format v1 has exactly 3 entries; refuse before parsing anything.
        throw _Reject(BackupValidationCode.unexpectedEntry,
            'Archive declares too many entries');
      }
      if (cdOffset + cdSize > length) {
        throw _Reject(BackupValidationCode.archiveTruncated,
            'The ZIP central directory lies outside the file');
      }
      await raf.setPosition(cdOffset);
      final cd = await raf.read(cdSize);
      if (cd.length != cdSize) {
        throw _Reject(BackupValidationCode.archiveTruncated,
            'The ZIP central directory is truncated');
      }
      final cb = ByteData.sublistView(cd);
      final out = <_ZipEntry>[];
      var p = 0;
      for (var n = 0; n < count; n++) {
        if (p + 46 > cd.length ||
            cb.getUint32(p, Endian.little) != _sigCentral) {
          throw _Reject(BackupValidationCode.archiveCorrupt,
              'The ZIP central directory is corrupt');
        }
        final flags = cb.getUint16(p + 8, Endian.little);
        final method = cb.getUint16(p + 10, Endian.little);
        final crc = cb.getUint32(p + 16, Endian.little);
        final csize = cb.getUint32(p + 20, Endian.little);
        final usize = cb.getUint32(p + 24, Endian.little);
        final nlen = cb.getUint16(p + 28, Endian.little);
        final xlen = cb.getUint16(p + 30, Endian.little);
        final clen = cb.getUint16(p + 32, Endian.little);
        final off = cb.getUint32(p + 42, Endian.little);
        if (p + 46 + nlen + xlen + clen > cd.length) {
          throw _Reject(BackupValidationCode.archiveCorrupt,
              'A ZIP entry header is cut off');
        }
        if ((flags & 0x1) != 0) {
          throw _Reject(BackupValidationCode.unsupportedArchiveFeature,
              'Encrypted entries are not supported');
        }
        if ((flags & 0x8) != 0) {
          throw _Reject(BackupValidationCode.unsupportedArchiveFeature,
              'Data-descriptor entries are not supported');
        }
        if (method != 0 || csize != usize) {
          throw _Reject(BackupValidationCode.unsupportedArchiveFeature,
              'Only STORED (uncompressed) entries are supported');
        }
        if (usize == 0xFFFFFFFF || off == 0xFFFFFFFF) {
          throw _Reject(BackupValidationCode.unsupportedArchiveFeature,
              'ZIP64 entries are not supported');
        }
        // Names are decoded only to be compared with the known names. A
        // malformed UTF-8 name can never match them, so it is rejected as
        // unsafe by isSafeEntryName / the unexpected-entry rule.
        final nameBytes = cd.sublist(p + 46, p + 46 + nlen);
        final name = utf8.decode(nameBytes, allowMalformed: true);
        out.add(_ZipEntry(name, crc, usize, off));
        p += 46 + nlen + xlen + clen;
      }
      if (p != cd.length) {
        throw _Reject(BackupValidationCode.archiveCorrupt,
            'Unexpected data inside the ZIP central directory');
      }
      return out;
    } finally {
      await raf.close();
    }
  }

  /// Checks each local header against the central directory and records
  /// where its data starts. Detects truncated data and name mismatches.
  Future<void> _locateData(
      File file, int length, List<_ZipEntry> entries) async {
    final raf = await file.open();
    try {
      for (final e in entries) {
        if (e.localOffset + 30 > length) {
          throw _Reject(BackupValidationCode.archiveTruncated,
              'Local header of ${e.name} lies outside the file');
        }
        await raf.setPosition(e.localOffset);
        final h = await raf.read(30);
        if (h.length != 30) {
          throw _Reject(BackupValidationCode.archiveTruncated,
              'Local header of ${e.name} is truncated');
        }
        final bd = ByteData.sublistView(h);
        if (bd.getUint32(0, Endian.little) != _sigLocal) {
          throw _Reject(BackupValidationCode.archiveCorrupt,
              'Bad local header for ${e.name}');
        }
        final nlen = bd.getUint16(26, Endian.little);
        final xlen = bd.getUint16(28, Endian.little);
        final nameBytes = await raf.read(nlen);
        if (nameBytes.length != nlen ||
            utf8.decode(nameBytes, allowMalformed: true) != e.name) {
          throw _Reject(BackupValidationCode.archiveCorrupt,
              'Local header name differs from the directory for ${e.name}');
        }
        final start = e.localOffset + 30 + nlen + xlen;
        if (start + e.size > length) {
          throw _Reject(BackupValidationCode.archiveTruncated,
              'Data of ${e.name} is truncated');
        }
        e.dataStart = start;
      }
    } finally {
      await raf.close();
    }
  }

  Stream<List<int>> _open(File file, _ZipEntry e) =>
      file.openRead(e.dataStart, e.dataStart + e.size);

  Future<Uint8List> _readAll(File file, _ZipEntry e) async {
    final b = BytesBuilder(copy: false);
    await for (final c in _open(file, e)) {
      b.add(c);
    }
    final bytes = b.takeBytes();
    if (bytes.length != e.size) {
      throw _Reject(BackupValidationCode.archiveTruncated,
          'Data of ${e.name} is truncated');
    }
    return bytes;
  }

  Future<({int crc32, String sha256})> _digest(File file, _ZipEntry e) async {
    var crc = 0;
    var seen = 0;
    final sink = _DigestSink();
    final conv = sha256.startChunkedConversion(sink);
    await for (final c in _open(file, e)) {
      crc = crc32Update(crc, c);
      conv.add(c);
      seen += c.length;
    }
    conv.close();
    if (seen != e.size) {
      throw _Reject(BackupValidationCode.archiveTruncated,
          'Data of ${e.name} is truncated');
    }
    return (crc32: crc, sha256: sink.value.toString());
  }

  Map<String, String> _parseChecksums(Uint8List bytes) {
    final String text;
    try {
      text = utf8.decode(bytes);
    } catch (_) {
      throw _Reject(BackupValidationCode.checksumsMalformed,
          'checksums.sha256 is not valid UTF-8');
    }
    final out = <String, String>{};
    final re = RegExp(r'^([0-9a-f]{64})  ([^\s/\\]+)$');
    for (final line in text.split('\n')) {
      if (line.isEmpty) continue;
      final m = re.firstMatch(line);
      if (m == null) {
        throw _Reject(BackupValidationCode.checksumsMalformed,
            'checksums.sha256 has a malformed line');
      }
      if (out.containsKey(m.group(2))) {
        throw _Reject(BackupValidationCode.checksumsMalformed,
            'checksums.sha256 has a duplicate name');
      }
      out[m.group(2)!] = m.group(1)!;
    }
    if (out.isEmpty) {
      throw _Reject(BackupValidationCode.checksumMissing,
          'checksums.sha256 is empty');
    }
    return out;
  }

  // --------------------------------------------------------------- SQLite

  Future<Map<String, int>> _inspectDatabase({
    required File archive,
    required _ZipEntry dbEntry,
    required Directory scratchRoot,
    required int schemaVersion,
    required String brainId,
    required Map<String, int> claimedCounts,
  }) async {
    Directory? work;
    try {
      try {
        await scratchRoot.create(recursive: true);
        work = await scratchRoot.createTemp('idrici-validate-');
      } on FileSystemException {
        throw _Reject(BackupValidationCode.scratchUnavailable,
            'The validation scratch directory is not writable');
      }
      // Fixed, constant file name: never derived from archive content.
      final scratch = File('${work.path}/$kValidationScratchFileName');
      final sink = scratch.openWrite();
      try {
        await sink.addStream(_open(archive, dbEntry));
      } finally {
        await sink.close();
      }
      if (await scratch.length() != dbEntry.size) {
        throw _Reject(BackupValidationCode.archiveTruncated,
            'brain.sqlite could not be read completely');
      }
      await _checkSqliteHeader(scratch, dbEntry.size);
      return _inspectWithSqlite(
          scratch, schemaVersion, brainId, claimedCounts);
    } finally {
      if (work != null) {
        try {
          await work.delete(recursive: true);
        } catch (_) {
          // Best effort; the directory is private to this validation.
        }
      }
    }
  }

  /// Cheap structural checks on the 100-byte SQLite header, before SQLite
  /// itself is asked to open the file.
  Future<void> _checkSqliteHeader(File file, int size) async {
    final raf = await file.open();
    try {
      final h = await raf.read(100);
      const magic = 'SQLite format 3\u0000';
      if (h.length < 100 ||
          String.fromCharCodes(h.sublist(0, 16)) != magic) {
        throw _Reject(BackupValidationCode.databaseInvalid,
            'brain.sqlite is not a SQLite database');
      }
      final bd = ByteData.sublistView(h);
      var pageSize = bd.getUint16(16, Endian.big);
      if (pageSize == 1) pageSize = 65536;
      final validPage = pageSize >= 512 &&
          pageSize <= 65536 &&
          (pageSize & (pageSize - 1)) == 0;
      if (!validPage) {
        throw _Reject(BackupValidationCode.databaseInvalid,
            'brain.sqlite has an invalid page size');
      }
      // Snapshots are single files in journal_mode=delete (bytes 18/19 = 1).
      // WAL mode (2) would need a -wal file that an archive cannot carry.
      if (h[18] != 1 || h[19] != 1) {
        throw _Reject(BackupValidationCode.databaseInvalid,
            'brain.sqlite is not a single-file (non-WAL) snapshot');
      }
      if (size % pageSize != 0) {
        throw _Reject(BackupValidationCode.databaseInvalid,
            'brain.sqlite size is not a whole number of pages');
      }
      final headerPages = bd.getUint32(28, Endian.big);
      if (headerPages != 0 && headerPages * pageSize != size) {
        throw _Reject(BackupValidationCode.databaseInvalid,
            'brain.sqlite page count does not match its size');
      }
    } finally {
      await raf.close();
    }
  }

  Map<String, int> _inspectWithSqlite(File file, int schemaVersion,
      String brainId, Map<String, int> claimedCounts) {
    final Database snap;
    try {
      snap = sqlite3.open(file.path, mode: OpenMode.readOnly);
    } catch (_) {
      throw _Reject(BackupValidationCode.databaseInvalid,
          'brain.sqlite cannot be opened as a database');
    }
    try {
      // Tables first: a missing table is reported as such, even when the
      // schema is too damaged to run the heavier checks.
      final ResultSet tableRows;
      try {
        tableRows = snap.select(BackupSql.listTables);
      } on SqliteException {
        throw _Reject(BackupValidationCode.databaseInvalid,
            'brain.sqlite schema cannot be read');
      }
      final tables = {for (final r in tableRows) r['name'] as String};
      final missing = kRequiredTablesBySchemaVersion[schemaVersion]!
          .difference(tables)
          .toList()
        ..sort();
      if (missing.isNotEmpty) {
        throw _Reject(BackupValidationCode.missingTables,
            'Required tables are missing: ${missing.join(', ')}');
      }

      try {
        final integrity = snap.select(BackupSql.integrityCheck);
        if (integrity.length != 1 || integrity.first.values.first != 'ok') {
          throw _Reject(BackupValidationCode.integrityCheckFailed,
              'SQLite integrity_check failed '
              '(${integrity.length} problem(s) reported)');
        }
        final fk = snap.select(BackupSql.foreignKeyCheck);
        if (fk.isNotEmpty) {
          throw _Reject(BackupValidationCode.foreignKeyCheckFailed,
              'foreign_key_check reported ${fk.length} violation(s)');
        }
      } on SqliteException {
        throw _Reject(BackupValidationCode.integrityCheckFailed,
            'SQLite could not complete the integrity check');
      }

      final version =
          snap.select(BackupSql.userVersion).first.values.first as int;
      if (version != schemaVersion) {
        throw _Reject(BackupValidationCode.databaseMetadataMismatch,
            'Database user_version $version differs from the manifest '
            '($schemaVersion)');
      }
      final idRows = snap.select(BackupSql.metaValue, ['brain_id']);
      if (idRows.isEmpty || idRows.first['value'] != brainId) {
        throw _Reject(BackupValidationCode.databaseMetadataMismatch,
            'brain_meta.brain_id differs from the manifest');
      }

      final actual = <String, int>{};
      try {
        for (final t in tables) {
          actual[t] = snap.select(BackupSql.countRows(t)).first['n'] as int;
        }
      } on SqliteException {
        throw _Reject(BackupValidationCode.databaseInvalid,
            'A table could not be read');
      }
      final claimedKeys = claimedCounts.keys.toSet();
      if (claimedKeys.length != actual.length ||
          !claimedKeys.containsAll(actual.keys)) {
        throw _Reject(BackupValidationCode.tableCountMismatch,
            'Manifest table list differs from the database');
      }
      for (final e in actual.entries) {
        if (claimedCounts[e.key] != e.value) {
          throw _Reject(BackupValidationCode.tableCountMismatch,
              'Row count of ${e.key} differs from the manifest');
        }
      }
      return actual;
    } finally {
      snap.dispose();
    }
  }
}

/// Collects the single digest of a chunked SHA-256 conversion.
class _DigestSink implements Sink<Digest> {
  Digest? _value;
  Digest get value => _value!;
  @override
  void add(Digest data) => _value = data;
  @override
  void close() {}
}

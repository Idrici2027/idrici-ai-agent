import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:sqlite3/sqlite3.dart';

import '../brain/brain_backup_foundation.dart'
    show
        BrainBackupSnapshot,
        kBrainBackupFoundationFormat,
        kBrainBackupFoundationVersion;
import '../brain/brain_deletion_tombstones.dart';
import '../brain/brain_item_disabler.dart' show BrainDisableKind;
import '../brain/brain_item_identity.dart';
import 'backup_exceptions.dart';
import 'backup_format.dart';

// B129 — تضمين لقطة العقل الموحدة في حزمة النسخ `.idrici` وقراءتها منها.
//
// **الفكرة:** لا ملف جديد داخل الحزمة ولا جدول جديد في القاعدة. صيغة الحزمة
// ما زالت ثلاثة مدخلات بالضبط (`manifest.json` و`checksums.sha256` و
// `brain.sqlite`). اللقطة (`BrainBackupSnapshot`، فهرس الهوية والمصدر والمكان
// والحالة والإصدار والعلاقات + علامات الحذف النهائي) تُكتب في جدول
// `brain_meta` **الموجود** تحت المفتاح [kBrainFoundationMetaKey] داخل **نسخة
// اللقطة المؤقتة** من القاعدة (لا القاعدة الحيّة أبداً)، فتصير:
//   * مشمولة ببصمة `brain.sqlite` المسجّلة في المانيفست و`checksums.sha256`،
//   * مسافرة مع القاعدة نفسها عند الاستعادة والتجهيز،
//   * مختصَرة في المانيفست بحقل اختياري `brainFoundation` (أعداد وبصمة فقط).
//
// **الفشل مغلق:** لقطة لا تُقرأ أو لا يُعرف تنسيقها أو لا تطابق بصمتها ما في
// المانيفست ← استثناء ولا يُتجاهل شيء؛ لأن إسقاط علامات الحذف بصمت قد يُعيد
// عنصراً محذوفاً نهائياً.
//
// لا تُنفَّذ هنا أي استعادة (تُنفَّذ في `backup_brain_restore.dart`).

/// مفتاح `brain_meta` الذي يحمل JSON اللقطة داخل `brain.sqlite` المضمَّن.
const String kBrainFoundationMetaKey = 'unified_backup_foundation';

/// اللقطة جُمعت وتحتاج تضميناً (JSON + بصمته + ملخصه للمانيفست).
class BrainFoundationEmbedding {
  const BrainFoundationEmbedding._(this.bytes, this.sha256Hex, this.info);

  /// بايتات JSON اللقطة (UTF-8) كما ستُخزَّن حرفياً.
  final Uint8List bytes;
  final String sha256Hex;

  /// ما سيُكتب في المانيفست.
  final BackupBrainFoundationInfo info;

  String get text => utf8.decode(bytes);
}

/// يضمّن لقطة العقل في نسخة قاعدة مؤقتة خاصة بالنسخ الاحتياطي.
class BrainFoundationEmbedder {
  const BrainFoundationEmbedder();

  /// يشفّر [snapshot] ويحسب بصمته وملخصه. لا يكتب شيئاً.
  BrainFoundationEmbedding prepare(BrainBackupSnapshot snapshot) {
    final bytes = Uint8List.fromList(snapshot.encode());
    final digest = sha256.convert(bytes).toString();
    return BrainFoundationEmbedding._(
      bytes,
      digest,
      BackupBrainFoundationInfo(
        format: kBrainBackupFoundationFormat,
        formatVersion: kBrainBackupFoundationVersion,
        sha256: digest,
        sizeBytes: bytes.length,
        complete: snapshot.isComplete,
        itemCount: snapshot.items.length,
        tombstoneCount: snapshot.tombstones.length,
        counts: snapshot.countsByKind,
      ),
    );
  }

  /// يكتب اللقطة في `brain_meta` لملف [snapshotFile] (**نسخة اللقطة المؤقتة
  /// فقط**، يملكها محرك النسخ ولا يملكها أحد غيره). الكتابة بمعاملة واحدة،
  /// ثم يُعاد القراءة ويُقارَن بالبصمة؛ أي اختلاف ← [BackupVerificationException].
  void embed(File snapshotFile, BrainFoundationEmbedding embedding) {
    final Database db;
    try {
      db = sqlite3.open(snapshotFile.path);
    } catch (e) {
      throw BackupSnapshotException('Cannot open snapshot for embedding', e);
    }
    try {
      db.execute('BEGIN IMMEDIATE');
      try {
        db.execute(
            'INSERT OR REPLACE INTO brain_meta (key, value) VALUES (?, ?)',
            [kBrainFoundationMetaKey, embedding.text]);
        db.execute('COMMIT');
      } catch (_) {
        try {
          db.execute('ROLLBACK');
        } catch (_) {}
        rethrow;
      }
      final back = db.select('SELECT value FROM brain_meta WHERE key = ?',
          [kBrainFoundationMetaKey]);
      if (back.length != 1 ||
          sha256.convert(utf8.encode(back.first['value'] as String)).toString() !=
              embedding.sha256Hex) {
        throw const BackupVerificationException(
            'Embedded brain foundation differs from the collected one');
      }
    } on BackupException {
      rethrow;
    } catch (e) {
      throw BackupSnapshotException('Cannot embed brain foundation', e);
    } finally {
      db.dispose();
    }
  }
}

/// اللقطة المضمَّنة لم تُقرأ أو لا تُقبل. [message] بالإنجليزية للسجل،
/// و[code] ثابت. الاستعادة لا تكمل عند رميها.
class BrainFoundationFormatException implements Exception {
  const BrainFoundationFormatException(this.code, this.message);
  final BrainFoundationProblem code;
  final String message;
  @override
  String toString() => 'BrainFoundationFormatException($code): $message';
}

enum BrainFoundationProblem {
  /// النص ليس JSON كائناً.
  notJson,

  /// اسم التنسيق غير معروف.
  unknownFormat,

  /// إصدار التنسيق أحدث مما يعرفه التطبيق (علامات الحذف قد تتغير دلالتها).
  unsupportedVersion,

  /// علامة حذف غير مقروءة (إسقاطها قد يُعيد محذوفاً).
  unreadableTombstone,

  /// بنية أساسية ناقصة (عناصر/علاقات/علامات ليست قوائم).
  malformed,

  /// البصمة لا تطابق المتوقع (المانيفست).
  checksumMismatch,
}

/// اللقطة كما قُرئت من القاعدة المضمَّنة (قراءة فقط، بلا محتوى عناصر).
class BrainFoundationRecord {
  BrainFoundationRecord._({
    required this.raw,
    required this.text,
    required this.sha256Hex,
    required this.tombstones,
  });

  /// الخريطة كما هي (تُعاد كتابتها بالاستعادة بعد تطبيق الحذف).
  final Map<String, dynamic> raw;

  /// النص المخزَّن حرفياً وبصمته.
  final String text;
  final String sha256Hex;

  /// كل علامات الحذف المحمولة (هاتف وخادم) كعلامات قابلة للتطبيق.
  final List<BrainDeletionTombstone> tombstones;

  bool get complete => raw['complete'] == true;

  List<Map<String, dynamic>> get items => _maps(raw['items']);
  List<Map<String, dynamic>> get relations => _maps(raw['relations']);
  List<Map<String, dynamic>> get versions => _maps(raw['versions']);

  static List<Map<String, dynamic>> _maps(Object? v) => v is List
      ? [
          for (final e in v)
            if (e is Map<String, dynamic>) e,
        ]
      : const [];

  /// يحلّل [text] بصرامة. [expectedSha256] (من المانيفست) إن مُرّر يجب أن
  /// يطابق بصمة النص.
  static BrainFoundationRecord parse(String text, {String? expectedSha256}) {
    final digest = sha256.convert(utf8.encode(text)).toString();
    if (expectedSha256 != null && expectedSha256 != digest) {
      throw const BrainFoundationFormatException(
          BrainFoundationProblem.checksumMismatch,
          'Embedded foundation checksum differs from the manifest');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      throw const BrainFoundationFormatException(
          BrainFoundationProblem.notJson, 'Foundation is not valid JSON');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const BrainFoundationFormatException(
          BrainFoundationProblem.notJson, 'Foundation is not an object');
    }
    if (decoded['format'] != kBrainBackupFoundationFormat) {
      throw BrainFoundationFormatException(BrainFoundationProblem.unknownFormat,
          'Unknown foundation format: ${decoded['format']}');
    }
    final v = decoded['formatVersion'];
    if (v is! int || v > kBrainBackupFoundationVersion) {
      throw BrainFoundationFormatException(
          BrainFoundationProblem.unsupportedVersion,
          'Unsupported foundation version: $v');
    }
    for (final key in const ['items', 'relations', 'versions', 'tombstones']) {
      final list = decoded[key];
      if (list is! List) {
        throw BrainFoundationFormatException(
            BrainFoundationProblem.malformed, 'Foundation.$key is not a list');
      }
      // عنصر غير كائن ← لا يُسقَط بصمت عند إعادة الكتابة.
      if (key != 'tombstones' && list.any((e) => e is! Map<String, dynamic>)) {
        throw BrainFoundationFormatException(BrainFoundationProblem.malformed,
            'Foundation.$key holds a non-object entry');
      }
    }
    final fallbackAt = decoded['createdAt'];
    final tombstones = <BrainDeletionTombstone>[];
    for (final raw in decoded['tombstones'] as List) {
      final t = _tombstoneOf(raw, fallbackAt is String ? fallbackAt : null);
      if (t == null) {
        throw const BrainFoundationFormatException(
            BrainFoundationProblem.unreadableTombstone,
            'Unreadable tombstone in the embedded foundation');
      }
      tombstones.add(t);
    }
    return BrainFoundationRecord._(
      raw: decoded,
      text: text,
      sha256Hex: digest,
      tombstones: List.unmodifiable(tombstones),
    );
  }

  /// علامة الهاتف بشكلها المخزَّن؛ علامة الخادم قد يغيب فيها `requestId` أو
  /// `deletedAt` (الخادم لا يضمنهما) فتُملأ بقيم حتمية لا تخمين فيها.
  static BrainDeletionTombstone? _tombstoneOf(Object? raw, String? fallbackAt) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    if (map['origin'] == 'server') {
      final refs = map['refs'];
      final firstId = refs is List && refs.isNotEmpty && refs.first is Map
          ? (refs.first as Map)['id']
          : null;
      if (map['requestId'] is! String || (map['requestId'] as String).isEmpty) {
        if (firstId is! String) return null;
        map['requestId'] = 'srv-$firstId';
      }
      if (map['tombstoneId'] is! String ||
          (map['tombstoneId'] as String).isEmpty) {
        if (firstId is! String) return null;
        map['tombstoneId'] = 'srv-tb-${map['kind']}-$firstId';
      }
      if (map['deletedAt'] is! String) {
        if (fallbackAt == null) return null;
        map['deletedAt'] = fallbackAt;
      }
    }
    return BrainDeletionTombstone.fromJson(map);
  }
}

/// يقرأ اللقطة من ملف قاعدة (الحزمة المُستورَدة أو الجلسة المجهَّزة).
class BrainFoundationReader {
  const BrainFoundationReader();

  /// null: لا لقطة (حزمة قبل B129). تُفتح القاعدة للقراءة فقط.
  BrainFoundationRecord? read(String databasePath, {String? expectedSha256}) {
    final Database db;
    try {
      db = sqlite3.open(databasePath, mode: OpenMode.readOnly);
    } catch (e) {
      throw BackupVerificationException('Database cannot be opened: $e');
    }
    try {
      final rows = db.select('SELECT value FROM brain_meta WHERE key = ?',
          [kBrainFoundationMetaKey]);
      if (rows.isEmpty) {
        if (expectedSha256 != null) {
          throw const BrainFoundationFormatException(
              BrainFoundationProblem.checksumMismatch,
              'The manifest declares a foundation that is absent');
        }
        return null;
      }
      return BrainFoundationRecord.parse(rows.first['value'] as String,
          expectedSha256: expectedSha256);
    } finally {
      db.dispose();
    }
  }
}

/// نوع العلامة → جدول القاعدة (الأنواع الأربعة لها جدول هاتفي).
String brainTableOf(BrainItemKind kind) {
  switch (kind) {
    case BrainDisableKind.memory:
      return 'memories';
    case BrainDisableKind.knowledge:
      return 'knowledge';
    case BrainDisableKind.experience:
      return 'experiences';
    case BrainDisableKind.skill:
      return 'skills';
  }
}

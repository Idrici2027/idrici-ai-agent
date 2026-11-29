import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import '../neural/text_generator.dart';

/// C36: versioned, integrity-checked JSON checkpoint storage.
class ModelWeights {
  const ModelWeights({this.formatVersion = 1});
  final int formatVersion;

  String _canonical(Map<String, Object?> modelState) => jsonEncode({
    'format_version': formatVersion,
    'model_state': modelState,
  });

  Future<void> save(File file, Map<String, Object?> modelState) async {
    final payload = _canonical(modelState);
    final envelope = jsonEncode({
      'format_version': formatVersion,
      'sha256': sha256.convert(utf8.encode(payload)).toString(),
      'payload': payload,
    });
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    try {
      await temp.writeAsString(envelope, flush: true);
      await temp.rename(file.path);
    } catch (_) {
      if (await temp.exists()) await temp.delete();
      rethrow;
    }
  }

  Future<Map<String, Object?>> load(File file) async {
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is! Map || decoded['format_version'] != formatVersion ||
        decoded['payload'] is! String || decoded['sha256'] is! String) {
      throw FormatException('Unsupported or malformed model checkpoint.');
    }
    final payload = decoded['payload'] as String;
    final digest = sha256.convert(utf8.encode(payload)).toString();
    if (digest != decoded['sha256']) throw FormatException('Model checkpoint checksum mismatch.');
    final body = jsonDecode(payload);
    if (body is! Map || body['format_version'] != formatVersion || body['model_state'] is! Map) {
      throw FormatException('Invalid checkpoint payload.');
    }
    return Map<String, Object?>.from(body['model_state'] as Map);
  }

  Future<void> saveGenerator(File file, TextGenerator generator) =>
      save(file, generator.exportState());

  Future<void> loadGenerator(File file, TextGenerator generator) async =>
      generator.importState(await load(file));
}

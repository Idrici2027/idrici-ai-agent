import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Remembers which folder URI the user selected, so "revoked" can be told
/// apart from "never selected" (once Android drops a grant, its own list no
/// longer mentions the folder).
///
/// This is NOT the Brain database and does not touch it: it is one tiny JSON
/// file next to (not inside) the `brain/` directory. Failures never throw.
abstract class SafSelectionStore {
  /// The stored URI, or null when none / unreadable.
  Future<String?> read();

  /// Returns false when the value could not be saved.
  Future<bool> write(String uri);

  /// Returns false when the value could not be cleared.
  Future<bool> clear();
}

class InMemorySafSelectionStore implements SafSelectionStore {
  InMemorySafSelectionStore([this._uri]);
  String? _uri;

  @override
  Future<String?> read() async => _uri;

  @override
  Future<bool> write(String uri) async {
    _uri = uri;
    return true;
  }

  @override
  Future<bool> clear() async {
    _uri = null;
    return true;
  }
}

/// `<application support dir>/saf_selection.json`.
class FileSafSelectionStore implements SafSelectionStore {
  FileSafSelectionStore({Future<Directory> Function()? baseDirectory})
      : _baseDirectory = baseDirectory ?? getApplicationSupportDirectory;

  static const String fileName = 'saf_selection.json';
  final Future<Directory> Function() _baseDirectory;

  Future<File> _file() async {
    final dir = await _baseDirectory();
    return File('${dir.path}${Platform.pathSeparator}$fileName');
  }

  @override
  Future<String?> read() async {
    try {
      final file = await _file();
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map && decoded['uri'] is String) {
        final value = decoded['uri'] as String;
        return value.trim().isEmpty ? null : value;
      }
      return null;
    } catch (_) {
      return null; // damaged file: behave as "nothing stored"
    }
  }

  @override
  Future<bool> write(String uri) async {
    try {
      final file = await _file();
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(jsonEncode({'uri': uri}), flush: true);
      await tmp.rename(file.path);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> clear() async {
    try {
      final file = await _file();
      if (await file.exists()) await file.delete();
      return true;
    } catch (_) {
      return false;
    }
  }
}

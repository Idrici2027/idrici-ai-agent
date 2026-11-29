import 'dart:convert' show jsonDecode, utf8;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

import 'idrisi_model.dart';
import 'idrisi_spec.dart';
import 'subword_tokenizer.dart';

/// نموذج محمّل جاهز للاستدلال.
class IdrisiLoadedModel {
  const IdrisiLoadedModel({
    required this.model,
    required this.tokenizer,
    required this.source,
    required this.meta,
    this.templateWords,
  });
  final IdrisiLm model;
  /// كلمات القوالب المرافقة للنموذج (اختيارية).
  final Set<String>? templateWords;
  final SubwordTokenizer tokenizer;

  /// 'installed' (أوزان محدَّثة على الهاتف) أو 'bundled' (المرفقة مع التطبيق).
  final String source;
  final Map<String, Object?> meta;
}

typedef AssetBytes = Future<Uint8List> Function(String path);

/// تخزين أوزان ومفردات إدريسي بشكل متوافق مع أندرويد:
///   <ApplicationSupport>/idrisi_lm/current/{idrisi_lm.idrisi, idrisi_vocab.json}
///   <ApplicationSupport>/idrisi_lm/previous/...   (للتراجع)
/// والنسخة المرفقة في assets/model/ هي المرجع الأخير عند أي فشل.
/// التدريب الثقيل يتم خارج الهاتف (tools/idrisi_lm) وتُنقل الملفات هنا عبر [install].
class IdrisiModelStore {
  IdrisiModelStore({Future<Directory> Function()? baseDirectory, AssetBytes? assetBytes})
      : _base = baseDirectory ?? getApplicationSupportDirectory,
        _asset = assetBytes ?? _defaultAsset;

  static const String assetModel = 'assets/model/idrisi_lm.idrisi';
  static const String assetVocab = 'assets/model/idrisi_vocab.json';
  static const String modelName = 'idrisi_lm.idrisi';
  static const String vocabName = 'idrisi_vocab.json';
  static const String assetTemplateWords = 'assets/model/idrisi_template_words.json';
  static const String templateWordsName = 'idrisi_template_words.json';

  final Future<Directory> Function() _base;
  final AssetBytes _asset;

  static Future<Uint8List> _defaultAsset(String path) async {
    final data = await rootBundle.load(path);
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  Future<Directory> _root() async {
    final base = await _base();
    return Directory('${base.path}${Platform.pathSeparator}idrisi_lm');
  }

  static Set<String>? _parseWords(Uint8List? bytes) {
    if (bytes == null) return null;
    try {
      final d = jsonDecode(utf8.decode(bytes));
      if (d is Map && d['words'] is List) {
        return (d['words'] as List).map((e) => e as String).toSet();
      }
    } on Object {
      // قائمة تالفة: تُهمل (يعمل النموذج بلا فحص الكلمات الجديدة).
    }
    return null;
  }

  static IdrisiLoadedModel _build(Uint8List modelBytes, Uint8List vocabBytes, String source,
      {Uint8List? wordsBytes}) {
    final vocabJson = utf8.decode(vocabBytes);
    final file = IdrisiModelFile.parse(modelBytes);
    if (file.vocabSha256 != IdrisiModelFile.vocabDigest(vocabJson)) {
      throw const FormatException('المفردات لا تطابق الأوزان (vocab_sha256).');
    }
    final tok = SubwordTokenizer.fromJson(vocabJson);
    if (tok.vocabSize != file.config.vocab) {
      throw const FormatException('حجم المفردات لا يطابق إعداد النموذج.');
    }
    if (file.config.maxSeq < IdrisiSpec.maxSeq) {
      throw const FormatException('سياق النموذج أقصر من المطلوب.');
    }
    return IdrisiLoadedModel(
        model: IdrisiLm.fromFile(file), tokenizer: tok, source: source, meta: file.meta,
        templateWords: _parseWords(wordsBytes));
  }

  /// يحمّل المثبَّت إن سلم، وإلا المرفق. يرمي فقط إن فشل الاثنان.
  Future<IdrisiLoadedModel> load() async {
    try {
      final dir = Directory('${(await _root()).path}${Platform.pathSeparator}current');
      final m = File('${dir.path}${Platform.pathSeparator}$modelName');
      final v = File('${dir.path}${Platform.pathSeparator}$vocabName');
      if (await m.exists() && await v.exists()) {
        final w = File('${dir.path}${Platform.pathSeparator}$templateWordsName');
        return _build(await m.readAsBytes(), await v.readAsBytes(), 'installed',
            wordsBytes: await w.exists() ? await w.readAsBytes() : null);
      }
    } on Object {
      // نسخة تالفة: نعود إلى المرفقة (ولا نحذف شيئاً هنا).
    }
    Uint8List? words;
    try {
      words = await _asset(assetTemplateWords);
    } on Object {
      words = null;
    }
    return _build(await _asset(assetModel), await _asset(assetVocab), 'bundled', wordsBytes: words);
  }

  /// يثبّت نموذجاً مدرَّباً خارجياً بعد التحقق الكامل منه وتجربة توليد قصيرة.
  /// يحتفظ بالسابق في previous. يرمي [FormatException] دون أي تغيير إن فشل التحقق.
  Future<IdrisiLoadedModel> install(File modelFile, File vocabFile, {File? templateWordsFile}) async {
    final modelBytes = await modelFile.readAsBytes();
    final vocabBytes = await vocabFile.readAsBytes();
    final wordsBytes = templateWordsFile == null ? null : await templateWordsFile.readAsBytes();
    final loaded = _build(modelBytes, vocabBytes, 'installed', wordsBytes: wordsBytes);
    // تجربة تشغيل فعلية: رمز واحد عبر النموذج.
    loaded.model.newSession().step(IdrisiSpec.bos);

    final root = await _root();
    final sep = Platform.pathSeparator;
    final current = Directory('${root.path}${sep}current');
    final previous = Directory('${root.path}${sep}previous');
    final staging = Directory('${root.path}${sep}staging');
    if (await staging.exists()) await staging.delete(recursive: true);
    await staging.create(recursive: true);
    await File('${staging.path}$sep$modelName').writeAsBytes(modelBytes, flush: true);
    await File('${staging.path}$sep$vocabName').writeAsBytes(vocabBytes, flush: true);
    if (wordsBytes != null) {
      await File('${staging.path}$sep$templateWordsName').writeAsBytes(wordsBytes, flush: true);
    }
    if (await previous.exists()) await previous.delete(recursive: true);
    if (await current.exists()) await current.rename(previous.path);
    await staging.rename(current.path);
    return loaded;
  }

  /// يعيد النموذج السابق (إن وُجد) ويُرجع true عند النجاح.
  Future<bool> rollback() async {
    final root = await _root();
    final sep = Platform.pathSeparator;
    final current = Directory('${root.path}${sep}current');
    final previous = Directory('${root.path}${sep}previous');
    if (!await previous.exists()) return false;
    final tmp = Directory('${root.path}${sep}discarded');
    if (await tmp.exists()) await tmp.delete(recursive: true);
    if (await current.exists()) await current.rename(tmp.path);
    await previous.rename(current.path);
    if (await tmp.exists()) await tmp.delete(recursive: true);
    return true;
  }
}

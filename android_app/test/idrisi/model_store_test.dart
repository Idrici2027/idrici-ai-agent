import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/neural/idrisi/idrisi_model_store.dart';
import 'package:idrici_ai/neural/idrisi/idrisi_runtime_host.dart';

Future<Uint8List> assetFromDisk(String path) async => File(path).readAsBytes();

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('idrisi_store'));
  tearDown(() => tmp.deleteSync(recursive: true));

  IdrisiModelStore store() =>
      IdrisiModelStore(baseDirectory: () async => tmp, assetBytes: assetFromDisk);

  test('يحمّل النسخة المرفقة عند عدم وجود مثبَّتة', () async {
    final m = await store().load();
    expect(m.source, 'bundled');
    expect(m.tokenizer.vocabSize, m.model.config.vocab);
  });

  test('تثبيت نموذج جديد ثم تحميله ثم تراجع', () async {
    final s = store();
    final m = File('assets/model/idrisi_lm.idrisi');
    final v = File('assets/model/idrisi_vocab.json');
    final installed = await s.install(m, v);
    expect(installed.source, 'installed');
    expect((await s.load()).source, 'installed');
    await s.install(m, v); // الثاني ينقل الأول إلى previous
    expect(await s.rollback(), isTrue);
    expect((await s.load()).source, 'installed');
    expect(await store().rollback(), isFalse);
  });

  test('نموذج تالف أو مفردات لا تطابقه لا يُثبَّتان ولا يغيّران شيئاً', () async {
    final s = store();
    final bad = File('${tmp.path}/bad.idrisi')
      ..writeAsBytesSync(File('assets/model/idrisi_lm.idrisi').readAsBytesSync()..[100] ^= 0xFF);
    final v = File('assets/model/idrisi_vocab.json');
    await expectLater(s.install(bad, v), throwsA(isA<FormatException>()));
    final otherVocab = File('${tmp.path}/v.json')
      ..writeAsStringSync(v.readAsStringSync().replaceFirst('"pieces"', ' "pieces"'));
    await expectLater(s.install(File('assets/model/idrisi_lm.idrisi'), otherVocab),
        throwsA(isA<FormatException>()));
    expect((await s.load()).source, 'bundled');
  });

  test('نسخة مثبَّتة تالفة => يعود للمرفقة', () async {
    final s = store();
    await s.install(File('assets/model/idrisi_lm.idrisi'), File('assets/model/idrisi_vocab.json'));
    File('${tmp.path}/idrisi_lm/current/idrisi_lm.idrisi').writeAsBytesSync([1, 2, 3]);
    expect((await s.load()).source, 'bundled');
  });

  test('IdrisiRuntimeHost لا يرمي ويقدّم runtime جاهزاً حتى لو فشل كل شيء', () async {
    final host = IdrisiRuntimeHost(
        store: IdrisiModelStore(
            baseDirectory: () async => tmp,
            assetBytes: (_) async => throw StateError('no assets')));
    final rt = await host.ensureReady();
    expect(host.source, 'none');
    expect(host.lastError, isNotNull);
    expect(rt.engine, isNotNull);
    expect(rt.hasNeuralModel, isFalse);
    expect(rt.answer('ما اسمي').text, isNotEmpty);

    final ok = IdrisiRuntimeHost(
        store: IdrisiModelStore(baseDirectory: () async => tmp, assetBytes: assetFromDisk));
    expect((await ok.ensureReady()).hasNeuralModel, isTrue);
  });
}

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/chat_api.dart';
import 'package:idrici_ai/neural/idrisi/idrisi_model.dart';
import 'package:idrici_ai/neural/idrisi/idrisi_prompt.dart';
import 'package:idrici_ai/neural/idrisi/local_answer_engine.dart';
import 'package:idrici_ai/neural/idrisi/subword_tokenizer.dart';
import 'package:idrici_ai/neural/language_runtime.dart';
import 'package:idrici_ai/neural/unified_brain.dart';

LanguageRuntime runtime() {
  final vocab = File('assets/model/idrisi_vocab.json').readAsStringSync();
  final lm = IdrisiLm.fromFile(
      IdrisiModelFile.parse(File('assets/model/idrisi_lm.idrisi').readAsBytesSync()));
  return LanguageRuntime(
      engine: LocalAnswerEngine(model: lm, tokenizer: SubwordTokenizer.fromJson(vocab)));
}

void main() {
  late LanguageRuntime rt;
  setUpAll(() => rt = runtime());

  test('الخادم غير متاح: يجيب النموذج المحلي ولا يرمي', () async {
    var remoteCalls = 0;
    final brain = UnifiedBrain(localRuntime: rt);
    final res = await brain.handle(
      const BrainRequest(prompt: 'مرحبا'),
      remoteResponder: (_) async {
        remoteCalls++;
        throw ChatApiException('offline', offline: true);
      },
      localFallbackWhen: ChatApi.isServerUnreachable,
    );
    expect(remoteCalls, 1);
    expect(res.remoteUsed, isFalse);
    expect(res.usedLocalFallback, isTrue);
    expect(res.localAnswer, isNotNull);
    expect(res.text.trim(), isNotEmpty);
    expect(res.text, isNot('مرحبا')); // ليس صدى لنص المستخدم
  });

  test('سياق المحادثة يصل النموذج المحلي عند الانقطاع', () async {
    final brain = UnifiedBrain(localRuntime: rt);
    final res = await brain.handle(
      const BrainRequest(prompt: 'أين أسكن', history: [
        PromptTurn('u', 'أنا أسكن في بجاية'),
        PromptTurn('b', 'حسنا، فهمت.'),
      ]),
      remoteResponder: (_) async => throw ChatApiException('x', offline: true),
      localFallbackWhen: ChatApi.isServerUnreachable,
    );
    expect(res.usedLocalFallback, isTrue);
    expect(res.text, contains('بجاية'));
  });

  test('الخادم يعمل: المسار الخارجي يبقى دون تعطيل ولا يُستدعى المحلي', () async {
    final brain = UnifiedBrain(localRuntime: rt);
    final res = await brain.handle(const BrainRequest(prompt: 'مرحبا'),
        remoteResponder: (_) async => 'رد الخادم');
    expect(res.remoteUsed, isTrue);
    expect(res.usedLocalFallback, isFalse);
    expect(res.text, 'رد الخادم');
    expect(res.localAnswer, isNull);
  });

  test('خطأ ليس انقطاعاً (مثل مفتاح خاطئ) لا يُحوَّل للمحلي بصمت', () async {
    final brain = UnifiedBrain(localRuntime: rt);
    expect(
      () => brain.handle(const BrainRequest(prompt: 'مرحبا'),
          remoteResponder: (_) async =>
              throw ChatApiException('unauthorized', statusCode: 401),
          localFallbackWhen: ChatApi.isServerUnreachable),
      throwsA(isA<ChatApiException>()),
    );
  });

  test('allowLocalFallback=false يعيد الخطأ الأصلي', () async {
    final brain = UnifiedBrain(localRuntime: rt);
    expect(
      () => brain.handle(const BrainRequest(prompt: 'مرحبا', allowLocalFallback: false),
          remoteResponder: (_) async => throw ChatApiException('x', offline: true),
          localFallbackWhen: ChatApi.isServerUnreachable),
      throwsA(isA<ChatApiException>()),
    );
  });

  test('forceLocalOnly لا يستدعي الخادم إطلاقاً', () async {
    var calls = 0;
    final brain = UnifiedBrain(localRuntime: rt);
    final res = await brain.handle(const BrainRequest(prompt: 'مرحبا', forceLocalOnly: true),
        remoteResponder: (_) async {
      calls++;
      return 'x';
    });
    expect(calls, 0);
    expect(res.remoteUsed, isFalse);
    expect(res.localAnswer, isNotNull);
  });

  test('بلا localRuntime: الانقطاع يعيد الخطأ كما كان (توافق سابق)', () async {
    const brain = UnifiedBrain();
    expect(
      () => brain.handle(const BrainRequest(prompt: 'مرحبا'),
          remoteResponder: (_) async => throw ChatApiException('x', offline: true),
          localFallbackWhen: ChatApi.isServerUnreachable),
      throwsA(isA<ChatApiException>()),
    );
  });

  test('الحساب المحلي حتمي وموثَّق', () async {
    final brain = UnifiedBrain(localRuntime: rt);
    final res = await brain.handle(const BrainRequest(prompt: 'احسب 6 * 7', forceLocalOnly: true));
    expect(res.text, contains('42'));
    expect(res.localAnswer!.mode, LocalAnswerMode.calculated);
  });

  test('لا بيانات سياق تُرسل في مغلف الخادم دون موافقة', () async {
    BrainRequestEnvelope? seen;
    final brain = UnifiedBrain(localRuntime: rt);
    await brain.handle(const BrainRequest(prompt: 'مرحبا', useLocalContext: true),
        remoteResponder: (env) async {
      seen = env;
      return 'ok';
    });
    expect(seen!.localContextWire, isEmpty);
  });
}

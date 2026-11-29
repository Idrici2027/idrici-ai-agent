
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/neural/attention.dart';
import 'package:idrici_ai/neural/embeddings.dart';
import 'package:idrici_ai/neural/neural_layers.dart';
import 'package:idrici_ai/neural/neural_architecture.dart';
import 'package:idrici_ai/neural/text_generator.dart';
import 'package:idrici_ai/neural/tokenizer.dart';
import 'package:idrici_ai/training/model_evaluator.dart';
import 'package:idrici_ai/training/model_weights.dart';
import 'package:idrici_ai/training/training_data.dart';
import 'package:idrici_ai/training/training_engine.dart';

void main() {
  test('tokenizer -> embeddings -> attention -> generator is dimensionally connected', () {
    final tokenizer = MultilingualTokenizer();
    tokenizer.buildVocabulary(['مرحبا world 123', 'مرحبا again']);
    final ids = tokenizer.encode('مرحبا world');
    final embeddings = TokenEmbeddings(vocabularySize: tokenizer.vocabSize, dimension: 8);
    expect(embeddings.encode(ids), hasLength(2));
    expect(const SelfAttention().call(embeddings.encode(ids)), hasLength(2));
    final model = TextGenerator(tokenizer: tokenizer, embeddings: embeddings,
      projection: DenseLayer(inputSize: 8, outputSize: tokenizer.vocabSize, useRelu: false));
    expect(model.generate('مرحبا', maxNewTokens: 2), isNotEmpty);
  });

  test('small training/evaluation updates projection and returns finite metrics', () {
    final tokenizer = MultilingualTokenizer();
    tokenizer.buildVocabulary(['hello world hello', 'مرحبا بالعالم']);
    final embeddings = TokenEmbeddings(vocabularySize: tokenizer.vocabSize, dimension: 8);
    final model = TextGenerator(tokenizer: tokenizer, embeddings: embeddings,
      projection: DenseLayer(inputSize: 8, outputSize: tokenizer.vocabSize, useRelu: false));
    final examples = const TrainingData(maxExamples: 20).buildExamples(
      ['hello world hello'], tokenizer, contextLength: 2);
    expect(examples, isNotEmpty);
    final before = const ModelEvaluator().evaluate(model, examples);
    final trained = const TrainingEngine().train(model, examples, maxSteps: 10);
    final after = const ModelEvaluator().evaluate(model, examples);
    expect(trained.steps, greaterThan(0));
    expect(trained.meanLoss.isFinite, isTrue);
    expect(before.meanLoss.isFinite && after.meanLoss.isFinite, isTrue);
  });


  test('C28 architecture head is connected to the C30-C35 training path', () {
    final tokenizer = MultilingualTokenizer();
    tokenizer.buildVocabulary(['one two three']);
    final embeddings = TokenEmbeddings(vocabularySize: tokenizer.vocabSize, dimension: 6);
    final architecture = NeuralArchitecture(inputSize: 6, hiddenSizes: [6],
        outputSize: tokenizer.vocabSize, seed: 9);
    final model = TextGenerator(tokenizer: tokenizer, embeddings: embeddings,
      projection: DenseLayer(inputSize: 6, outputSize: tokenizer.vocabSize, useRelu: false),
      architecture: architecture);
    final examples = const TrainingData(maxExamples: 8).buildExamples(['one two'], tokenizer, contextLength: 1);
    final result = const TrainingEngine().train(model, examples, maxSteps: 2);
    expect(result.steps, 2);
    expect(model.hasTrainingUpdates, isTrue);
  });

  test('checkpoint integrity round-trip', () async {
    final dir = await Directory.systemTemp.createTemp('idrici_weights_');
    try {
      final file = File('${dir.path}/weights.json');
      const store = ModelWeights();
      await store.save(file, {'layer': [1.0, 2.0]});
      expect(await store.load(file), contains('layer'));
      final raw = await file.readAsString();
      await file.writeAsString(raw.replaceFirst('1.0', '9.0'));
      expect(store.load(file), throwsA(isA<FormatException>()));
    } finally {
      await dir.delete(recursive: true);
    }
  });
}

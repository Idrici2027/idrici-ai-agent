import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/neural/neural_architecture.dart';

void main() {
  test('initializes private trainable weights deterministically from seed', () {
    final a = NeuralArchitecture(inputSize: 2, hiddenSizes: [3], outputSize: 1, seed: 7);
    final b = NeuralArchitecture(inputSize: 2, hiddenSizes: [3], outputSize: 1, seed: 7);
    expect(a.parameterCount, 13);
    expect(a.forward([0.2, 0.4]), b.forward([0.2, 0.4]));
  });
  test('rejects invalid dimensions and input shape', () {
    expect(() => NeuralArchitecture(inputSize: 0, hiddenSizes: [], outputSize: 1), throwsArgumentError);
    final net = NeuralArchitecture(inputSize: 2, hiddenSizes: [], outputSize: 1);
    expect(() => net.forward([1]), throwsArgumentError);
  });
  test('one SGD sample is finite and runs', () {
    final net = NeuralArchitecture(inputSize: 2, hiddenSizes: [2], outputSize: 1);
    final loss = net.trainSample([0.1, 0.3], [0.5]);
    expect(loss.isFinite, isTrue);
    expect(net.forward([0.1, 0.3]).length, 1);
  });
}

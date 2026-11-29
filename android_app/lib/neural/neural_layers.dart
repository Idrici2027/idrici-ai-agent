import 'dart:math' as math;

/// C31: lightweight dense layer for CPU-friendly inference and output training.
class DenseLayer {
  DenseLayer({required this.inputSize, required this.outputSize, int seed = 37, this.useRelu = true})
      : _weights = _init(inputSize, outputSize, seed),
        _bias = List<double>.filled(outputSize, 0) {
    if (inputSize < 1 || outputSize < 1) throw ArgumentError('Layer dimensions must be positive.');
  }
  final int inputSize, outputSize;
  final bool useRelu;
  final List<List<double>> _weights;
  final List<double> _bias;

  static List<List<double>> _init(int input, int output, int seed) {
    if (input < 1 || output < 1) throw ArgumentError('Layer dimensions must be positive.');
    var state = seed & 0x7fffffff;
    double random() { state = (1103515245 * state + 12345) & 0x7fffffff; return state / 0x7fffffff; }
    final limit = math.sqrt(6.0 / (input + output));
    return List.generate(output, (_) => List.generate(input, (_) => (random() * 2 - 1) * limit));
  }

  List<double> call(List<double> input) {
    if (input.length != inputSize || input.any((v) => !v.isFinite)) throw ArgumentError('Invalid layer input.');
    return List.unmodifiable(List.generate(outputSize, (j) {
      var sum = _bias[j];
      for (var i = 0; i < inputSize; i++) { sum += _weights[j][i] * input[i]; }
      return useRelu ? math.max(0.0, sum).toDouble() : sum;
    }));
  }

  /// One supervised softmax-cross-entropy update; returns pre-update loss.
  double trainSoftmax(List<double> input, int targetIndex, {double learningRate = 0.01}) {
    if (input.length != inputSize || input.any((v) => !v.isFinite) ||
        targetIndex < 0 || targetIndex >= outputSize ||
        !learningRate.isFinite || learningRate <= 0) throw ArgumentError('Invalid supervised layer sample.');
    if (useRelu) throw StateError('Softmax training requires a linear output layer.');
    final logits = call(input);
    final maxLogit = logits.reduce((a, b) => a > b ? a : b);
    final exp = logits.map((v) => math.exp(v - maxLogit)).toList();
    final total = exp.fold<double>(0, (a, b) => a + b);
    final probs = exp.map((v) => v / total).toList();
    final loss = -math.log(probs[targetIndex].clamp(1e-15, 1.0));
    for (var j = 0; j < outputSize; j++) {
      final delta = probs[j] - (j == targetIndex ? 1.0 : 0.0);
      for (var i = 0; i < inputSize; i++) { _weights[j][i] -= learningRate * delta * input[i]; }
      _bias[j] -= learningRate * delta;
    }
    return loss;
  }

  Map<String, Object> exportState() => {
    'inputSize': inputSize, 'outputSize': outputSize,
    'weights': _weights.map((r) => List<double>.of(r)).toList(),
    'bias': List<double>.of(_bias),
  };

  void importState(Map<String, Object?> state) {
    if (state['inputSize'] != inputSize || state['outputSize'] != outputSize ||
        state['weights'] is! List || state['bias'] is! List) {
      throw ArgumentError('Dense checkpoint architecture mismatch.');
    }
    final weights = state['weights'] as List, bias = state['bias'] as List;
    if (weights.length != outputSize || bias.length != outputSize) throw ArgumentError('Dense checkpoint shape mismatch.');
    for (var j = 0; j < outputSize; j++) {
      if (weights[j] is! List || (weights[j] as List).length != inputSize ||
          (weights[j] as List).any((v) => v is! num || !v.toDouble().isFinite) ||
          bias[j] is! num || !(bias[j] as num).toDouble().isFinite) {
        throw ArgumentError('Dense checkpoint contains invalid values.');
      }
      for (var i = 0; i < inputSize; i++) { _weights[j][i] = (weights[j][i] as num).toDouble(); }
      _bias[j] = (bias[j] as num).toDouble();
    }
  }
}

/// Sequential composition validates adjacent dimensions at construction.
class NeuralSequential {
  NeuralSequential(List<DenseLayer> layers) : layers = List.unmodifiable(layers) {
    if (layers.isEmpty) throw ArgumentError('At least one layer is required.');
    for (var i = 1; i < layers.length; i++) {
      if (layers[i - 1].outputSize != layers[i].inputSize) {
        throw ArgumentError('Adjacent layer dimensions do not match.');
      }
    }
  }
  final List<DenseLayer> layers;
  List<double> call(List<double> input) {
    var result = input;
    for (final layer in layers) { result = layer.call(result); }
    return result;
  }
}

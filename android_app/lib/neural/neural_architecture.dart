import 'dart:math' as math;
import 'dart:typed_data';

import 'tokenizer.dart';

/// C28: شبكة Dense صغيرة قابلة للتدريب محلياً. الأوزان تهيأ من الصفر دائماً.
/// يستخدم تهيئة Glorot/Xavier الموحدة: sqrt(6 / (fanIn + fanOut)).
/// لا تحميل checkpoints أو أوزان نماذج خارجية في هذه الوحدة.
class NeuralArchitecture {
  NeuralArchitecture({required this.inputSize, required List<int> hiddenSizes, required this.outputSize, int seed = 17})
      : hiddenSizes = List.unmodifiable(hiddenSizes) {
    if (inputSize < 1 || outputSize < 1 || hiddenSizes.any((n) => n < 1)) {
      throw ArgumentError('يجب أن تكون أبعاد الشبكة أعداداً موجبة.');
    }
    final dims = [inputSize, ...hiddenSizes, outputSize];
    var state = seed & 0x7fffffff;
    double random() { state = (1103515245 * state + 12345) & 0x7fffffff; return state / 0x7fffffff; }
    _weights = [];
    _biases = [];
    for (var l = 0; l < dims.length - 1; l++) {
      final fanIn = dims[l], fanOut = dims[l + 1];
      final limit = math.sqrt(6.0 / (fanIn + fanOut));
      _weights.add(List.generate(fanOut, (_) => Float64List.fromList(List.generate(fanIn, (_) => (random() * 2 - 1) * limit))));
      _biases.add(Float64List(fanOut));
    }
  }

  final int inputSize;
  final List<int> hiddenSizes;
  final int outputSize;
  late final List<List<Float64List>> _weights;
  late final List<Float64List> _biases;
  int get parameterCount => _weights.fold<int>(0, (s, layer) => s + layer.fold<int>(0, (a, row) => a + row.length)) + _biases.fold<int>(0, (a, b) => a + b.length);

  List<double> forward(List<double> input) {
    if (input.length != inputSize || input.any((v) => !v.isFinite)) throw ArgumentError('مدخل الشبكة غير صالح أو أبعاده لا تطابق inputSize.');
    var values = List<double>.of(input);
    for (var l = 0; l < _weights.length; l++) {
      final next = <double>[];
      for (var j = 0; j < _weights[l].length; j++) {
        var sum = _biases[l][j];
        for (var i = 0; i < values.length; i++) { sum += _weights[l][j][i] * values[i]; }
        next.add(l == _weights.length - 1 ? sum : math.max(0.0, sum).toDouble());
      }
      values = next;
    }
    return List.unmodifiable(values);
  }

  /// يربط C29 بـC28: يحوّل معرّفات الرموز إلى متجه عددي ثابت الطول.
  List<double> forwardText(MultilingualTokenizer tokenizer, String text) {
    final ids = tokenizer.encode(text);
    if (ids.length != inputSize) throw ArgumentError('طول النص بعد الترميز (${ids.length}) لا يساوي inputSize ($inputSize).');
    final scale = tokenizer.vocabSize > 1 ? tokenizer.vocabSize - 1 : 1;
    return forward(ids.map((id) => id / scale).toList(growable: false));
  }

  /// خطوة SGD واحدة لمثال واحد باستخدام MSE واشتقاق خلفي؛ لا optimizer خارجي.
  double trainSample(List<double> input, List<double> target, {double learningRate = 0.01}) {
    if (target.length != outputSize || target.any((v) => !v.isFinite) || !learningRate.isFinite || learningRate <= 0) throw ArgumentError('الهدف أو معدل التعلم غير صالح.');
    if (input.length != inputSize || input.any((v) => !v.isFinite)) throw ArgumentError('المدخل غير صالح.');
    final activations = <List<double>>[List<double>.of(input)];
    final pre = <List<double>>[];
    for (var l = 0; l < _weights.length; l++) {
      final z = <double>[];
      for (var j = 0; j < _weights[l].length; j++) {
        var sum = _biases[l][j];
        for (var i = 0; i < activations.last.length; i++) { sum += _weights[l][j][i] * activations.last[i]; }
        z.add(sum);
      }
      pre.add(z);
      activations.add([for (final v in z) l == _weights.length - 1 ? v : math.max(0.0, v).toDouble()]);
    }
    final output = activations.last;
    var loss = 0.0;
    var delta = List<double>.generate(outputSize, (i) { final e = output[i] - target[i]; loss += e * e; return 2 * e / outputSize; });
    for (var l = _weights.length - 1; l >= 0; l--) {
      final previous = activations[l];
      final priorDelta = List<double>.filled(previous.length, 0);
      for (var j = 0; j < delta.length; j++) {
        for (var i = 0; i < previous.length; i++) {
          priorDelta[i] += _weights[l][j][i] * delta[j];
          _weights[l][j][i] -= learningRate * delta[j] * previous[i];
        }
        _biases[l][j] -= learningRate * delta[j];
      }
      if (l > 0) { delta = [for (var i = 0; i < priorDelta.length; i++) pre[l - 1][i] > 0 ? priorDelta[i] : 0.0]; }
    }
    return loss / outputSize;
  }

  /// Export a shape-tagged local checkpoint payload (weights are never bundled).
  Map<String, Object> exportState() => {
    'inputSize': inputSize, 'hiddenSizes': hiddenSizes, 'outputSize': outputSize,
    'weights': _weights.map((layer) => layer.map((row) => row.toList()).toList()).toList(),
    'biases': _biases.map((row) => row.toList()).toList(),
  };

  /// Import only a matching finite checkpoint; dimensions cannot be changed.
  void importState(Map<String, Object?> state) {
    if (state['inputSize'] != inputSize || state['outputSize'] != outputSize ||
        state['hiddenSizes'] is! List ||
        (state['hiddenSizes'] as List).length != hiddenSizes.length ||
        !(state['hiddenSizes'] as List).asMap().entries.every((e) => e.value == hiddenSizes[e.key])) {
      throw ArgumentError('Checkpoint architecture does not match this network.');
    }
    final rawW = state['weights'], rawB = state['biases'];
    if (rawW is! List || rawB is! List || rawW.length != _weights.length || rawB.length != _biases.length) {
      throw ArgumentError('Checkpoint layer count is invalid.');
    }
    for (var l = 0; l < _weights.length; l++) {
      if (rawW[l] is! List || rawB[l] is! List ||
          (rawW[l] as List).length != _weights[l].length ||
          (rawB[l] as List).length != _biases[l].length) throw ArgumentError('Checkpoint shape is invalid.');
      for (var j = 0; j < _weights[l].length; j++) {
        final row = (rawW[l] as List)[j];
        if (row is! List || row.length != _weights[l][j].length ||
            row.any((v) => v is! num || !v.toDouble().isFinite)) throw ArgumentError('Checkpoint weights are invalid.');
        for (var i = 0; i < row.length; i++) { _weights[l][j][i] = (row[i] as num).toDouble(); }
      }
      final bias = rawB[l] as List;
      if (bias.any((v) => v is! num || !v.toDouble().isFinite)) throw ArgumentError('Checkpoint biases are invalid.');
      for (var j = 0; j < bias.length; j++) { _biases[l][j] = (bias[j] as num).toDouble(); }
    }
  }
}

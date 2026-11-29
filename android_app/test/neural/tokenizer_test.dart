import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/neural/tokenizer.dart';
import 'package:idrici_ai/neural/neural_architecture.dart';

void main() {
  test('keeps Arabic, Latin, digits and punctuation as Unicode tokens', () {
    final tokenizer = MultilingualTokenizer()..buildVocabulary(['إدريسي AI 2026!']);
    final ids = tokenizer.encode('إدريسي AI 2026!', addBoundaryTokens: true);
    expect(ids.first, 2);
    expect(ids.last, 3);
    expect(tokenizer.decode(ids), 'إدريسي ai 2026 !');
  });
  test('unknown tokens map to UNK and invalid ids are rejected', () {
    final tokenizer = MultilingualTokenizer(vocabulary: ['hello']);
    expect(tokenizer.encode('missing'), [1]);
    expect(() => tokenizer.decode([999]), throwsRangeError);
  });
  test('tokenized text can feed the custom network', () {
    final tokenizer = MultilingualTokenizer(vocabulary: ['hi', 'there']);
    final network = NeuralArchitecture(inputSize: 2, hiddenSizes: [2], outputSize: 1);
    expect(network.forwardText(tokenizer, 'hi there').length, 1);
    expect(() => network.forwardText(tokenizer, 'hi'), throwsArgumentError);
  });
}

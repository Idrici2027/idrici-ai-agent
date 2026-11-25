/// C43: bounded deterministic arithmetic and comparison checks.
/// No eval(), dynamic code, network, or generated-text arithmetic is used.
class MathResult {
  const MathResult({required this.expression, required this.value});
  final String expression;
  final double value;
}

class MathLogicAdapter {
  const MathLogicAdapter();

  MathResult calculate(String expression) {
    final parser = _ArithmeticParser(expression);
    final value = parser.parse();
    if (!value.isFinite) throw FormatException('Non-finite arithmetic result.');
    return MathResult(expression: expression, value: value);
  }

  bool compare(String expression) {
    final match = RegExp(r'^\s*(.+?)\s*(<=|>=|==|!=|<|>)\s*(.+?)\s*$').firstMatch(expression);
    if (match == null) throw FormatException('Expected a numeric comparison.');
    final left = calculate(match.group(1)!).value;
    final right = calculate(match.group(3)!).value;
    switch (match.group(2)) {
      case '<': return left < right;
      case '>': return left > right;
      case '<=': return left <= right;
      case '>=': return left >= right;
      case '==': return (left - right).abs() <= 1e-10;
      case '!=': return (left - right).abs() > 1e-10;
    }
    throw FormatException('Unsupported comparison operator.');
  }
}

class _ArithmeticParser {
  _ArithmeticParser(this.source);
  final String source;
  int index = 0;

  double parse() {
    if (source.trim().isEmpty || source.length > 256) throw FormatException('Expression is empty or too long.');
    final value = _expression();
    _space();
    if (index != source.length) throw FormatException('Unexpected character at $index.');
    return value;
  }

  double _expression() {
    var value = _term();
    while (true) {
      _space();
      if (_take('+')) value += _term();
      else if (_take('-')) value -= _term();
      else return value;
    }
  }

  double _term() {
    var value = _factor();
    while (true) {
      _space();
      if (_take('*')) value *= _factor();
      else if (_take('/')) {
        final divisor = _factor();
        if (divisor == 0) throw FormatException('Division by zero.');
        value /= divisor;
      } else return value;
    }
  }

  double _factor() {
    _space();
    if (_take('+')) return _factor();
    if (_take('-')) return -_factor();
    if (_take('(')) {
      final value = _expression();
      _space();
      if (!_take(')')) throw FormatException('Missing closing parenthesis.');
      return value;
    }
    final start = index;
    while (index < source.length && RegExp(r'[0-9.]').hasMatch(source[index])) { index++; }
    if (start == index) throw FormatException('Expected a number at $index.');
    final raw = source.substring(start, index);
    final value = double.tryParse(raw);
    if (value == null || !value.isFinite) throw FormatException('Invalid number: $raw');
    return value;
  }

  void _space() { while (index < source.length && source[index].trim().isEmpty) { index++; } }
  bool _take(String value) {
    if (index < source.length && source[index] == value) { index++; return true; }
    return false;
  }
}

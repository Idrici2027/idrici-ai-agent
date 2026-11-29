/// مواصفات نموذج إدريسي المشتركة مع أداة التدريب
/// (tools/idrisi_lm/idrisi/spec.py). لا يُغيَّر أحدهما دون الآخر.
class IdrisiSpec {
  const IdrisiSpec._();

  static const int formatVersion = 1;
  static const List<String> specials = [
    '<pad>', '<unk>', '<bos>', '<eos>',
    '<ctx>', '</ctx>', '<q>', '</q>', '<a>',
    '<sep>', '<rel>',
    '<mem>', '<know>', '<exp>', '<skill>',
    '<hist>', '</hist>', '<u>', '<b>',
    '<i_chat>', '<i_recall>', '<i_howto>', '<i_fact>', '<i_unknown>',
    '<method>', '<r1>', '<r2>', '<r3>', '<r4>', '<r5>', '<r6>', '<r7>',
  ];
  static const int numSpecials = 32;
  static const int pad = 0, unk = 1, bos = 2, eos = 3;
  static const int ctx = 4, ctxEnd = 5, q = 6, qEnd = 7, a = 8;
  static const int sep = 9, rel = 10;
  static const int hist = 15, histEnd = 16, userTurn = 17, botTurn = 18;
  static const int maxPieceChars = 16;
  static const int maxSeq = 512;
  static const int promptBudget = 200;
  static const int itemMaxTokens = 60;
  static const int histMaxTokens = 30;
  static const int qMaxTokens = 40;

  /// رمز نوع الدليل.
  static const Map<String, int> kind = {
    'mem': 11, 'know': 12, 'exp': 13, 'skill': 14, 'method': 24,
  };

  /// رمز النية.
  static const Map<String, int> intent = {
    'chat': 19, 'recall': 20, 'howto': 21, 'fact': 22, 'unknown': 23,
  };
}

import 'idrisi_spec.dart';
import 'subword_tokenizer.dart';

/// عنصر دليل داخل المدخل: النوع (mem/know/exp/skill/method) والنص وهل هو مرتبط بما قبله.
class PromptItem {
  const PromptItem(this.kind, this.text, {this.related = false});
  final String kind;
  final String text;
  final bool related;
}

/// دور في سياق المحادثة: 'u' للمستخدم و'b' لإدريسي.
class PromptTurn {
  const PromptTurn(this.role, this.text);
  final String role;
  final String text;
}

/// يبني ids المدخل بنفس صيغة prompt.py (مرآة حرفية، بما فيها قواعد الإسقاط).
class IdrisiPromptBuilder {
  const IdrisiPromptBuilder(this.tokenizer);
  final SubwordTokenizer tokenizer;

  List<int> _cut(List<int> ids, int max) => ids.length > max ? ids.sublist(0, max) : ids;

  List<int> build({
    required String intent,
    required List<PromptItem> items,
    required List<PromptTurn> history,
    required String question,
  }) {
    final intentId = IdrisiSpec.intent[intent];
    if (intentId == null) throw ArgumentError('نية غير معروفة: $intent');
    final q = _cut(tokenizer.encode(question), IdrisiSpec.qMaxTokens);
    final head = <int>[IdrisiSpec.bos, intentId];
    final tail = <int>[IdrisiSpec.q, ...q, IdrisiSpec.qEnd, IdrisiSpec.a];
    final budget = IdrisiSpec.promptBudget - head.length - tail.length;

    final ctxParts = <List<int>>[];
    for (var i = 0; i < items.length; i++) {
      final kindId = IdrisiSpec.kind[items[i].kind];
      if (kindId == null) throw ArgumentError('نوع دليل غير معروف: ${items[i].kind}');
      final ids = <int>[
        if (i > 0) (items[i].related ? IdrisiSpec.rel : IdrisiSpec.sep),
        kindId,
        ..._cut(tokenizer.encode(items[i].text), IdrisiSpec.itemMaxTokens),
      ];
      ctxParts.add(ids);
    }
    final histParts = <List<int>>[
      for (final t in history)
        [
          t.role == 'u' ? IdrisiSpec.userTurn : IdrisiSpec.botTurn,
          ..._cut(tokenizer.encode(t.text), IdrisiSpec.histMaxTokens),
        ]
    ];

    int total() {
      var c = 0;
      for (final p in ctxParts) {
        c += p.length;
      }
      if (ctxParts.isNotEmpty) c += 2;
      var h = 0;
      for (final p in histParts) {
        h += p.length;
      }
      if (histParts.isNotEmpty) h += 2;
      return c + h;
    }

    while (total() > budget && (histParts.isNotEmpty || ctxParts.length > 1)) {
      if (histParts.isNotEmpty) {
        histParts.removeAt(0);
      } else {
        ctxParts.removeLast();
      }
    }

    final ids = <int>[...head];
    if (ctxParts.isNotEmpty) {
      ids.add(IdrisiSpec.ctx);
      for (final p in ctxParts) {
        ids.addAll(p);
      }
      ids.add(IdrisiSpec.ctxEnd);
    }
    if (histParts.isNotEmpty) {
      ids.add(IdrisiSpec.hist);
      for (final p in histParts) {
        ids.addAll(p);
      }
      ids.add(IdrisiSpec.histEnd);
    }
    ids.addAll(tail);
    return ids.length > IdrisiSpec.promptBudget
        ? ids.sublist(0, IdrisiSpec.promptBudget)
        : ids;
  }
}

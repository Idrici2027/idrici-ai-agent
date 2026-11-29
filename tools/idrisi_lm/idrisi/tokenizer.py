"""Tokenizer فرعي (WordPiece-greedy) مع مفردات BPE تُبنى محلياً. أي حرف يُشفَّر حتى لو لم تُرَ كلمته."""
import json
from collections import Counter

from . import spec

# مجموعة الأحرف الأساسية موحّدة مع spec.BASE_CHARS (أغنى: أشكال عرض عربية، أرقام عربية-هندية، علامات أوسع).
BASE_CHARS = spec.BASE_CHARS


class SubwordTokenizer:
    def __init__(self, pieces):
        self.pieces = list(pieces)
        if self.pieces[: spec.NUM_SPECIALS] != spec.SPECIALS:
            raise ValueError("المفردات يجب أن تبدأ بالرموز الخاصة")
        self.index = {p: i for i, p in enumerate(self.pieces)}

    @property
    def vocab_size(self):
        return len(self.pieces)

    def encode_word(self, word):
        ids, start, n = [], 0, len(word)
        while start < n:
            found = None
            end = min(n, start + spec.MAX_PIECE_CHARS)
            while end > start:
                cand = ("" if start == 0 else "##") + word[start:end]
                if cand in self.index:
                    found = (self.index[cand], end)
                    break
                end -= 1
            if found is None:
                ids.append(spec.UNK)
                start += 1
            else:
                ids.append(found[0])
                start = found[1]
        return ids

    def encode(self, text):
        ids = []
        for w in spec.split_words(text):
            ids.extend(self.encode_word(w))
        return ids

    def decode(self, ids):
        return spec.detokenize([self.pieces[i] for i in ids if i >= spec.NUM_SPECIALS])

    def to_json(self):
        return json.dumps({"format": spec.FORMAT_VERSION, "pieces": self.pieces}, ensure_ascii=False)

    @staticmethod
    def from_json(s):
        d = json.loads(s)
        return SubwordTokenizer(d["pieces"])


def train_tokenizer(texts, vocab_size=6000):
    """BPE على مستوى الكلمات؛ الرموز: حرف أول 'c' ومتابع '##c'. الهدف مفردات أكبر تغطي أنماطًا عربية أكثر."""
    words = Counter()
    for t in texts:
        for w in spec.split_words(t):
            words[w] += 1
    chars = set(BASE_CHARS)
    for w in words:
        chars.update(w)
    pieces = list(spec.SPECIALS)
    seen = set(pieces)
    for c in sorted(chars):
        for p in (c, "##" + c):
            if p not in seen:
                seen.add(p)
                pieces.append(p)
    seqs = {w: [w[0]] + ["##" + c for c in w[1:]] for w in words}
    while len(pieces) < vocab_size:
        pairs = Counter()
        for w, s in seqs.items():
            f = words[w]
            for a, b in zip(s, s[1:]):
                pairs[(a, b)] += f
        if not pairs:
            break
        (a, b), cnt = max(pairs.items(), key=lambda kv: (kv[1], kv[0]))
        if cnt < 2:
            break
        merged = a + b[2:]
        if len(merged.replace("##", "")) > spec.MAX_PIECE_CHARS:
            pairs[(a, b)] = 0
            continue
        if merged not in seen:
            seen.add(merged)
            pieces.append(merged)
        for w, s in seqs.items():
            i, out = 0, []
            while i < len(s):
                if i + 1 < len(s) and s[i] == a and s[i + 1] == b:
                    out.append(merged)
                    i += 2
                else:
                    out.append(s[i])
                    i += 1
            seqs[w] = out
    return SubwordTokenizer(pieces)

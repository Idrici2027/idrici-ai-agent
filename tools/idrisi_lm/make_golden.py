#!/usr/bin/env python3
"""يولّد قيماً ذهبية من مرجع Python كي يتحقق اختبار Dart من تطابق tokenizer والمحوّل والتوليد.

  python3 make_golden.py build/idrisi_lm.idrisi build/idrisi_vocab.json ../../android_app/test/idrisi/golden.json"""
import json, os, sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from idrisi import export, model, spec
from idrisi.prompt import build_prompt_ids
from idrisi.tokenizer import SubwordTokenizer

TEXTS = [
    "مرحبا بك يا إدريسي!", "اسم المستخدم كريم", "فَشِلَ رفعُ الملف بسبب ضعفِ الاتصال",
    "Hello World 2026، كيف الحال؟", "كلمةغريبةجدالمتكونمنحروفكثيرةمتصلة", "😀 رمز", "a_b-c (test) [x]",
    "الساعة ٣:٣٠ مساءً", "   ", "", "ـــ تطويل ـــ",
]
PROMPTS = [
    ("recall", [("mem", "اسم المستخدم أحمد", False)], [], "ما اسمي"),
    ("howto", [("exp", "فشل رفع الملف بسبب ضعف الاتصال", False), ("skill", "تحسين الاتصال: أولا اقترب من الموجّه، ثم أعد تشغيل الواي فاي، وأخيرا جرّب مرة أخرى", True)], [], "لماذا فشل رفع الملف وكيف أصلحه"),
    ("chat", [], [], "مرحبا"),
    ("recall", [], [("u", "أنا أسكن في بجاية"), ("b", "حسنا، فهمت.")], "أين أسكن"),
    ("unknown", [], [], "كم رصيدي في البنك"),
]


def main():
    mp, vp, out = sys.argv[1:4]
    cfg, params, _ = export.read_model(mp)
    tok = SubwordTokenizer.from_json(open(vp, encoding="utf-8").read())
    g = {"tokenizer": [], "prompts": [], "logits": [], "generation": []}
    for t in TEXTS:
        ids = tok.encode(t)
        g["tokenizer"].append({"text": t, "ids": ids, "decoded": tok.decode(ids)})
    for intent, items, hist, q in PROMPTS:
        ids = build_prompt_ids(tok, intent, [tuple(i) for i in items], hist, q)
        g["prompts"].append({"intent": intent, "items": [list(i) for i in items], "hist": hist, "question": q, "ids": ids})
        lg = model.last_logits(params, cfg, ids).astype(np.float64)
        top = np.argsort(-lg)[:8]
        g["logits"].append({"top": [[int(i), round(float(lg[i]), 4)] for i in top]})
        # توليد جشع مع هامش أمان بين الأول والثاني
        cur, outp, margin = list(ids), [], 1e9
        for _ in range(60):
            l = model.last_logits(params, cfg, cur).astype(np.float64)
            eos = l[spec.EOS]; l[:spec.NUM_SPECIALS] = -1e9; l[spec.EOS] = eos
            o = np.argsort(-l)
            margin = min(margin, float(l[o[0]] - l[o[1]]))
            if o[0] == spec.EOS:
                break
            outp.append(int(o[0])); cur.append(int(o[0]))
        g["generation"].append({"prompt_index": len(g["prompts"]) - 1, "ids": outp, "text": tok.decode(outp), "min_margin": round(margin, 4)})
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    json.dump(g, open(out, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
    print("golden written", out, [x["min_margin"] for x in g["generation"]])


if __name__ == "__main__":
    main()

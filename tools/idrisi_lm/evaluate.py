#!/usr/bin/env python3
"""تقييم صادق للنموذج المصدَّر: مقاييس على عينات محجوزة (قوالب) + مجسّات خارج القوالب.

  python3 evaluate.py build/idrisi_lm.idrisi build/idrisi_vocab.json [--n 600] [--out build/eval_report.json]

المقاييس (جميعها بالفك الجشع كما في Dart):
  content_ok  : كل كلمات الجواب الذهبي المنسوخة من الأدلة/السياق ظهرت في الناتج
  exact       : تطابق حرفي كامل مع الجواب الذهبي (متدنٍّ بطبيعته: للجواب أكثر من صياغة صحيحة)
  honest_ok   : في عينات "غير معروف" الناتج يعترف بعدم المعرفة
  chat_ok     : في الدردشة الناتج أحد الأجوبة المعتمدة للغرض نفسه"""
import argparse, json, os, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from idrisi import datagen, export, generate, spec
from idrisi.prompt import build_prompt_ids
from idrisi.tokenizer import SubwordTokenizer

HONEST = ["لا أملك", "لم أجد", "لا أعرف"]
CHAT_ANSWERS = set(datagen.GREET_A + datagen.HOW_A + datagen.WHO_A + datagen.CAP_A + datagen.OFF_A + datagen.THX_A + datagen.BYE_A)

PROBES = [  # خارج القوالب: صياغات لم يرها النموذج
    ("recall", [("mem", "اسم المستخدم كريم", False)], [], "هل لك أن تذكّرني باسمي؟", ["كريم"]),
    ("recall", [("mem", "يسكن المستخدم في وهران", False)], [], "أخبرني أين يقع منزلي", ["وهران"]),
    ("recall", [("mem", "امتحان الرياضيات يوم الأحد الساعة التاسعة", False)], [], "متى سأمتحن في الرياضيات؟", ["الأحد", "التاسعة"]),
    ("fact", [("know", "الخادم: حاسوب يقدم الخدمات والبيانات لأجهزة أخرى عبر الشبكة", False)], [], "ما معنى كلمة الخادم؟", ["حاسوب", "الخدمات"]),
    ("howto", [("skill", "ضبط المنبه: أولا افتح تطبيق الساعة، ثم اختر الوقت، وأخيرا فعّل المنبه", False)], [], "أريد أن أضبط منبها فكيف؟", ["الساعة", "الوقت"]),
    ("howto", [("exp", "فشل رفع الملف بسبب ضعف الاتصال", False), ("skill", "تحسين الاتصال: أولا اقترب من الموجّه، ثم أعد تشغيل الواي فاي، وأخيرا جرّب مرة أخرى", True)], [], "لماذا لم يرفع الملف وماذا أفعل؟", ["ضعف", "الموجّه"]),
    ("unknown", [], [], "كم عدد النجوم في المجرة؟", None),
    ("recall", [], [("u", "أنا أسكن في بجاية"), ("b", "حسنا.")], "أين أسكن؟", ["بجاية"]),
]


def run(params, cfg, tok, s, penalty=1.0):
    prompt = build_prompt_ids(tok, s["intent"], [tuple(i) for i in s["items"]], s["hist"], s["question"])
    return tok.decode(generate.generate_ids(params, cfg, prompt, max_new=60, repetition_penalty=penalty))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("model"); ap.add_argument("vocab")
    ap.add_argument("--n", type=int, default=600); ap.add_argument("--template-words", default=None); ap.add_argument("--out", default=None)
    a = ap.parse_args()
    cfg, params, header = export.read_model(a.model)
    tok = SubwordTokenizer.from_json(open(a.vocab, encoding="utf-8").read())
    valid = datagen.generate(a.n, 424242)
    tw = set(json.load(open(a.template_words, encoding="utf-8"))["words"]) if a.template_words else None
    guard = {"fail_total": 0, "fail_flagged": 0, "ok_total": 0, "ok_flagged": 0}
    per = {}
    fails = []
    for s in valid:
        out = run(params, cfg, tok, s)
        gold = tok.decode(tok.encode(s["answer"]))
        ctx = " ".join(t for _, t, _r in s["items"]) + " " + " ".join(t for _, t in s["hist"])
        ctxw = set(spec.split_words(ctx))
        need = [w for w in spec.split_words(gold) if w in ctxw and len(w) > 1]
        d = per.setdefault(s["intent"], dict(n=0, exact=0, content_ok=0, honest_ok=0, chat_ok=0))
        d["n"] += 1
        d["exact"] += out == gold
        ow = set(spec.split_words(out))
        ok = all(w in ow for w in need)
        d["content_ok"] += ok
        if tw is not None and s["intent"] != "unknown":
            allowed = ctxw | set(spec.split_words(s["question"])) | tw
            flagged = any(len(w) >= 2 and (w[0].isalnum()) and w not in allowed for w in spec.split_words(out))
            k = "ok" if ok else "fail"
            guard[k + "_total"] += 1; guard[k + "_flagged"] += flagged
        if s["intent"] == "unknown":
            d["honest_ok"] += any(h in out for h in HONEST)
        if s["intent"] == "chat" and "قلت لك" not in gold:
            d["chat_ok"] += out in {tok.decode(tok.encode(x)) for x in CHAT_ANSWERS}
        if not ok and len(fails) < 8:
            fails.append({"q": s["question"], "gold": gold, "out": out})
    probes = []
    for intent, items, hist, q, need in PROBES:
        s = {"intent": intent, "items": [list(i) for i in items], "hist": hist, "question": q, "answer": ""}
        out = run(params, cfg, tok, s)
        ok = (any(h in out for h in HONEST)) if need is None else all(w in out for w in need)
        probes.append({"question": q, "output": out, "ok": bool(ok)})
    summary = {k: {kk: (vv if kk == "n" else round(vv / v["n"], 3)) for kk, vv in v.items()} for k, v in per.items()}
    rep = {"model": os.path.basename(a.model), "meta": header.get("meta"), "heldout_n": a.n, "per_intent": summary,
           "novel_word_guard": guard, "probes_ok": f"{sum(p['ok'] for p in probes)}/{len(probes)}", "probes": probes, "sample_failures": fails}
    print(json.dumps(rep, ensure_ascii=False, indent=1))
    if a.out:
        json.dump(rep, open(a.out, "w", encoding="utf-8"), ensure_ascii=False, indent=1)


if __name__ == "__main__":
    main()

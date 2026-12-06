#!/usr/bin/env python3
"""تدريب نموذج إدريسي على جهاز خارجي ثم تصدير الملفات للهاتف.

  python3 train.py --out build --steps 200               # تدريب على البنية المحدثة
  python3 train.py --out build --steps 200 --resume build/ckpt_latest.idrisi  # استكمال من نقطة استعادة
  python3 train.py --out build --data extra.jsonl ...     # إضافة عينات jsonl

المخرجات في --out: idrisi_vocab.json, idrisi_lm.idrisi, ckpt_latest.idrisi, eval_report.json, train_log.txt"""
import argparse, json, math, os, sys, time

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from idrisi import datagen, export, generate, model, spec
from idrisi.prompt import build_prompt_ids
from idrisi.tokenizer import train_tokenizer


def encode_sample(tok, s):
    prompt = build_prompt_ids(tok, s["intent"], [tuple(i) for i in s["items"]], s["hist"], s["question"])
    ans = tok.encode(s["answer"])[: spec.MAX_SEQ - len(prompt) - 2] + [spec.EOS]
    ids = prompt + ans
    mask = [0] * len(prompt) + [1] * len(ans)
    return ids, mask, prompt


def batchify(encoded_list):
    """encoded_list: قائمة من (ids, mask, prompt) للدفعة الحالية فقط."""
    L = max(len(e[0]) for e in encoded_list)
    ids = np.zeros((len(encoded_list), L), np.int64); mk = np.zeros((len(encoded_list), L), np.int64)
    for r, e in enumerate(encoded_list):
        a, m, _ = e
        ids[r, :len(a)] = a; mk[r, :len(m)] = m
    return ids, mk


def evaluate(params, cfg, tok, samples, limit=400):
    per = {}
    for s in samples[:limit]:
        _, _, prompt = encode_sample(tok, s)
        out = tok.decode(generate.generate_ids(params, cfg, prompt, max_new=60))
        ok = out.strip() == tok.decode(tok.encode(s["answer"])).strip()
        d = per.setdefault(s["intent"], [0, 0]); d[0] += ok; d[1] += 1
    return {k: {"exact": v[0], "total": v[1], "rate": round(v[0] / v[1], 3)} for k, v in per.items()}, \
        round(sum(v[0] for v in per.values()) / max(1, sum(v[1] for v in per.values())), 3)


def save_ckpt(path, cfg, params, tok_json, meta):
    export.write_model(path, cfg, params, tok_json, meta)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="build"); ap.add_argument("--steps", type=int, default=200)
    ap.add_argument("--train-samples", type=int, default=30000); ap.add_argument("--valid-samples", type=int, default=500)
    ap.add_argument("--vocab", type=int, default=7000); ap.add_argument("--batch", type=int, default=8)
    ap.add_argument("--lr", type=float, default=1.5e-3); ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--d-model", type=int, default=192); ap.add_argument("--layers", type=int, default=8)
    ap.add_argument("--n-heads", type=int, default=16); ap.add_argument("--d-ff", type=int, default=768)
    ap.add_argument("--data", action="append", default=[])
    ap.add_argument("--resume", default=None)
    ap.add_argument("--base-step", type=int, default=-1)
    ap.add_argument("--ckpt-every", type=int, default=50)
    ap.add_argument("--ckpt-path", default=None)
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    ckpt_path = a.ckpt_path or os.path.join(a.out, "ckpt_latest.idrisi")
    log = open(os.path.join(a.out, "train_log.txt"), "a", encoding="utf-8")
    def P(*x):
        s = " ".join(str(i) for i in x); print(s, flush=True); log.write(s + "\n"); log.flush()

    train = datagen.generate(a.train_samples, a.seed)
    valid = datagen.generate(a.valid_samples, a.seed + 1000)
    for path in a.data:
        train += [json.loads(l) for l in open(path, encoding="utf-8") if l.strip()]
    if a.resume:
        tok_json = open(os.path.join(a.out, "idrisi_vocab.json"), encoding="utf-8").read()
        from idrisi.tokenizer import SubwordTokenizer
        tok = SubwordTokenizer.from_json(tok_json)
    else:
        tok = train_tokenizer(list(datagen.corpus_texts(train)), a.vocab)
        tok_json = tok.to_json()
        open(os.path.join(a.out, "idrisi_vocab.json"), "w", encoding="utf-8").write(tok_json)
    P("vocab", tok.vocab_size, "samples", len(train))
    base_step = 0
    if a.resume:
        cfg, params, hdr = export.read_model(a.resume)
        base_step = int(hdr.get("meta", {}).get("step", 0) or 0)
    else:
        cfg = model.Config(tok.vocab_size, d_model=a.d_model, n_layers=a.layers, n_heads=a.n_heads, d_ff=a.d_ff, max_seq=spec.MAX_SEQ)
        params = model.init_params(cfg, seed=a.seed)
    if a.base_step >= 0:
        base_step = a.base_step
    P("params", sum(v.size for v in params.values()), "base_step", base_step)
    opt = model.AdamW(params, lr=a.lr)
    rng = np.random.RandomState(a.seed)
    n = len(train)
    order = rng.permutation(n); pos = 0; t0 = time.time(); ema = None
    # جدول معدل تعلم مستمر عبر الاستئناف: تحمية عالمية واحدة ثم كوساين على أفق طويل.
    warm = 200
    horizon = 4000
    for step in range(1, a.steps + 1):
        gstep = base_step + step
        if pos + a.batch > n:
            order = rng.permutation(n); pos = 0
        idx = order[pos:pos + a.batch]; pos += a.batch
        encoded = [encode_sample(tok, train[i]) for i in idx]
        ids, mk = batchify(encoded)
        loss, g = model.loss_and_grads(params, cfg, ids, mk)
        # Clamp the cosine progress: without this, cos(pi * gstep / horizon)
        # starts rising again after horizon and unintentionally restarts the LR.
        progress = min(max(gstep / horizon, 0.0), 1.0)
        lr = a.lr * min(1.0, gstep / warm) * (0.1 + 0.9 * 0.5 * (1 + math.cos(math.pi * progress)))
        opt.step(params, g, lr)
        ema = loss if ema is None else 0.98 * ema + 0.02 * loss
        if step % 20 == 0:
            P(f"step {step} loss {ema:.4f} lr {lr:.5f} {time.time()-t0:.0f}s")
        if a.ckpt_every > 0 and step % a.ckpt_every == 0:
            save_ckpt(ckpt_path, cfg, params, tok_json, {"name": "idrisi-lm", "step": gstep, "ckpt": True})
            P(f"checkpoint saved at step {gstep} -> {ckpt_path}")
    rep, overall = evaluate(params, cfg, tok, valid, limit=20)
    P("eval exact-match", overall, rep)
    meta = {"name": "idrisi-lm", "steps": a.steps, "train_samples": len(train), "final_loss": round(float(ema), 4),
            "heldout_exact_match": overall, "data": "synthetic-templates+custom", "note": "نموذج محدث؛ راجع M9_PROGRESS_AR.md للحدود"}
    export.write_model(os.path.join(a.out, "idrisi_lm.idrisi"), cfg, params, tok_json, meta)
    json.dump({"meta": meta, "per_intent": rep}, open(os.path.join(a.out, "eval_report.json"), "w", encoding="utf-8"), ensure_ascii=False, indent=1)
    tw = datagen.template_words(train)
    json.dump({"format": 1, "words": tw}, open(os.path.join(a.out, "idrisi_template_words.json"), "w", encoding="utf-8"), ensure_ascii=False)
    P("template words", len(tw))
    P("saved", os.path.getsize(os.path.join(a.out, "idrisi_lm.idrisi")), "bytes")


if __name__ == "__main__":
    main()

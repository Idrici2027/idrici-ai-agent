import os, sys, tempfile, unittest
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import numpy as np
from idrisi import datagen, export, generate, model, spec
from idrisi.prompt import build_prompt_ids
from idrisi.tokenizer import SubwordTokenizer, train_tokenizer

SAMPLES = datagen.generate(600, 3)
TOK = train_tokenizer(list(datagen.corpus_texts(SAMPLES)), 700)


class TokenizerTests(unittest.TestCase):
    def test_roundtrip_and_oov(self):
        for t in ["اسم المستخدم أحمد", "Hello 2026!", "كلمةلمتراهاالنموذج", "😀"]:
            ids = TOK.encode(t)
            self.assertTrue(all(0 <= i < TOK.vocab_size for i in ids))
        self.assertEqual(TOK.decode(TOK.encode("ما اسمي؟")), "ما اسمي؟")
        self.assertNotIn(spec.UNK, TOK.encode("كلمة جديدة تماما بلا أخطاء"))

    def test_json_roundtrip(self):
        t2 = SubwordTokenizer.from_json(TOK.to_json())
        self.assertEqual(t2.encode("مرحبا بك"), TOK.encode("مرحبا بك"))

    def test_normalization_strips_marks(self):
        self.assertEqual(spec.normalize("فَشِلَ"), "فشل")


class PromptTests(unittest.TestCase):
    def test_budget_and_layout(self):
        s = SAMPLES[0]
        ids = build_prompt_ids(TOK, s["intent"], [tuple(i) for i in s["items"]], s["hist"], s["question"])
        self.assertEqual(ids[0], spec.BOS)
        self.assertEqual(ids[-1], spec.A)
        self.assertLessEqual(len(ids), spec.PROMPT_BUDGET)
        long_items = [("mem", "كلمة " * 100, False)] * 8
        ids = build_prompt_ids(TOK, "recall", long_items, [("u", "نص " * 50)] * 6, "سؤال")
        self.assertLessEqual(len(ids), spec.PROMPT_BUDGET)

    def test_all_samples_fit(self):
        for s in SAMPLES:
            ids = build_prompt_ids(TOK, s["intent"], [tuple(i) for i in s["items"]], s["hist"], s["question"])
            self.assertLess(len(ids) + len(TOK.encode(s["answer"])) + 1, spec.MAX_SEQ)


class ExportTests(unittest.TestCase):
    def test_roundtrip_and_tamper(self):
        cfg = model.Config(TOK.vocab_size, d_model=16, n_layers=1, n_heads=2, d_ff=32, max_seq=spec.MAX_SEQ)
        p = model.init_params(cfg, seed=2)
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "m.idrisi")
            export.write_model(path, cfg, p, TOK.to_json(), {"k": 1})
            cfg2, p2, h = export.read_model(path)
            self.assertEqual(cfg2.to_dict(), cfg.to_dict())
            for k in p:
                self.assertTrue(np.array_equal(p[k], p2[k]))
            self.assertEqual(h["vocab_sha256"], export.vocab_sha(TOK.to_json()))
            raw = bytearray(open(path, "rb").read()); raw[-5] ^= 0xFF
            open(path, "wb").write(raw)
            with self.assertRaises(ValueError):
                export.read_model(path)


class TinyTrainTests(unittest.TestCase):
    def test_loss_decreases_and_generates(self):
        cfg = model.Config(TOK.vocab_size, d_model=32, n_layers=2, n_heads=2, d_ff=64, max_seq=spec.MAX_SEQ)
        p = model.init_params(cfg, seed=1)
        opt = model.AdamW(p, lr=3e-3)
        rows = []
        for s in SAMPLES[:64]:
            pr = build_prompt_ids(TOK, s["intent"], [tuple(i) for i in s["items"]], s["hist"], s["question"])
            a = TOK.encode(s["answer"]) + [spec.EOS]
            rows.append((pr + a, [0] * len(pr) + [1] * len(a)))
        L = max(len(r[0]) for r in rows)
        ids = np.zeros((len(rows), L), np.int64); mk = np.zeros_like(ids)
        for i, (a, m) in enumerate(rows):
            ids[i, :len(a)] = a; mk[i, :len(m)] = m
        first = None
        for step in range(60):
            loss, g = model.loss_and_grads(p, cfg, ids, mk)
            first = first or loss
            opt.step(p, g, 3e-3)
        self.assertLess(loss, first * 0.6)
        out = generate.generate_ids(p, cfg, rows[0][0][:sum(1 for x in rows[0][1] if x == 0)], max_new=5)
        self.assertLessEqual(len(out), 5)


if __name__ == "__main__":
    unittest.main()

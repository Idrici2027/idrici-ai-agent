"""Smoke test for the shipped Idrisi checkpoint and its general-fact prompt path."""
import os
import unittest

from idrisi import export, generate
from idrisi.prompt import build_prompt_ids
from idrisi.tokenizer import SubwordTokenizer

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))


class PackagedModelSmoke(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        build = os.path.join(ROOT, "build")
        cls.cfg, cls.params, cls.header = export.read_model(
            os.path.join(build, "idrisi_lm.idrisi"))
        with open(os.path.join(build, "idrisi_vocab.json"), encoding="utf-8") as f:
            cls.tokenizer = SubwordTokenizer.from_json(f.read())

    def test_checkpoint_metadata_and_parameter_count(self):
        self.assertEqual(sum(v.size for v in self.params.values()), 3_667_104)
        self.assertEqual(self.header.get("meta", {}).get("step"), 22600)
        self.assertEqual(self.tokenizer.vocab_size, 7000)

    def test_fact_intent_runs_without_retrieved_evidence(self):
        question = "ما الفرق بين الذكاء الاصطناعي والتعلم الآلي؟"
        prompt = build_prompt_ids(self.tokenizer, "fact", [], [], question)
        generated = generate.generate_ids(self.params, self.cfg, prompt, max_new=40)
        answer = self.tokenizer.decode(generated).strip()
        self.assertTrue(answer)
        self.assertLessEqual(len(answer), 600)


if __name__ == "__main__":
    unittest.main()

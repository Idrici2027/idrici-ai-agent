import tempfile
import unittest
from pathlib import Path

import os
from unittest import mock

from app.agent.memory import MemoryStore, RecallLimits, needs_prior_knowledge


class RecallContextTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.s = MemoryStore(Path(self.tmp.name) / "t.db")
        self.cur = self.s.create_conversation("default")["id"]

    def tearDown(self):
        self.tmp.cleanup()

    def ctx(self, q):
        return self.s.build_recall_context("default", q, self.cur) or ""

    def test_items_carry_their_source(self):
        self.s.add("أحب القهوة صباحاً")
        self.assertIn("source: saved memory #", self.ctx("ما هي القهوة التي أحبها؟"))

    def test_unrelated_items_are_not_inserted(self):
        self.s.add("أحب القهوة صباحاً")
        self.s.add_experience("default", "خطأ Gradle", "حدّث wrapper")
        c = self.ctx("ما هي عاصمة فرنسا؟")
        self.assertNotIn("القهوة", c)
        self.assertNotIn("Gradle", c)

    def test_function_words_alone_do_not_match(self):
        self.s.add("ما هو لون السيارة الحمراء")
        self.assertEqual(self.ctx("ما هو"), "")

    def test_duplicates_inserted_once(self):
        old = self.s.create_conversation("default")["id"]
        self.s.add_conversation_message("default", old, "user", "مشروعي اسمه Idrici ويستخدم Flutter")
        self.s.add("مشروعي اسمه Idrici ويستخدم Flutter")
        c = self.ctx("ما هو مشروعي Flutter؟")
        self.assertIn("source: saved memory", c)
        self.assertNotIn("Matching passages", c)  # same text already inserted

    def test_nothing_stored_returns_none(self):
        self.assertIsNone(self.s.build_recall_context("default", "ما هو مشروعي؟", self.cur))

    def test_needs_prior_knowledge(self):
        self.assertTrue(needs_prior_knowledge("هل تتذكر اسم مشروعي؟"))
        self.assertFalse(needs_prior_knowledge("اكتب دالة بايثون"))

    # ---- B78: limits, priority, configurability
    def test_total_cap_and_priority_keep_best_match(self):
        self.s.add("القهوة العربية المرة")
        self.s.add("أحب القهوة العربية المرة صباحاً مع الهيل")
        self.s.add("القهوة")
        c = self.ctx_l("القهوة العربية المرة مع الهيل", RecallLimits(max_items=1))
        self.assertIn("مع الهيل", c)           # highest relevance wins
        self.assertEqual(c.count("source: saved memory"), 1)

    def test_per_kind_cap_and_switch_off(self):
        for i in range(5):
            self.s.add(f"مشروع رقم{i} يستخدم Flutter")
        c = self.ctx_l("مشروع Flutter", RecallLimits(max_memories=2))
        self.assertEqual(c.count("source: saved memory"), 2)
        self.assertNotIn("source: saved memory", self.ctx_l("مشروع Flutter", RecallLimits(max_memories=0)))

    def test_min_relevance_filters_weak_items(self):
        self.s.add("أحب القهوة")
        q = "القهوة والشاي والعصير والحليب والماء"
        self.assertIn("أحب القهوة", self.ctx_l(q, RecallLimits(min_relevance=0.0)))
        self.assertNotIn("أحب القهوة", self.ctx_l(q, RecallLimits(min_relevance=0.9)))

    def test_char_budget_drops_lowest_ranked(self):
        self.s.add("Flutter " + "س" * 300)
        self.s.add("Flutter Dart")
        c = self.ctx_l("Flutter Dart", RecallLimits(max_chars=200))
        self.assertIn("Flutter Dart", c)
        self.assertNotIn("سسسس", c)

    def test_env_overrides_and_bad_values_ignored(self):
        env = {"IDRICI_RECALL_MAX_ITEMS": "3", "IDRICI_RECALL_MAX_SKILLS": "abc",
               "IDRICI_RECALL_MIN_RELEVANCE": "7"}
        with mock.patch.dict(os.environ, env):
            lim = RecallLimits.from_env()
        self.assertEqual((lim.max_items, lim.max_skills, lim.min_relevance), (3, 3, 0.34))

    def test_sources_kept_for_every_kind(self):
        old = self.s.create_conversation("default")["id"]
        self.s.add_conversation_message("default", old, "user", "قررنا استخدام Riverpod للحالة")
        self.s.add("نستخدم Riverpod دائماً")
        self.s.add_experience("default", "Riverpod", "جرّب Riverpod مع Flutter")
        self.s.add_skill("default", "Riverpod", "إدارة الحالة", "استخدم Riverpod")
        c = self.ctx("Riverpod")
        for tag in ("saved memory #", "experience #", "skill #"):
            self.assertIn(tag, c)

    def test_no_limits_hit_still_returns_none_when_empty(self):
        self.assertIsNone(self.s.build_recall_context(
            "default", "Riverpod", self.cur, limits=RecallLimits(max_items=0)))

    # ---- B79: feedback, stats, learned ranking
    def _two_equal(self):
        a = self.s.add("القهوة العربية بالهيل")["id"]
        b = self.s.add("القهوة التركية بالسكر")["id"]   # newer, same relevance
        return a, b

    def test_feedback_updates_stats_and_keeps_item_unchanged(self):
        a, _ = self._two_equal()
        before = self.s.list()
        r = self.s.record_recall_feedback("default", f"memory:{a}", True)
        r = self.s.record_recall_feedback("default", f"memory:{a}", True)
        r = self.s.record_recall_feedback("default", f"memory:{a}", False)
        self.assertEqual((r["useful"], r["not_useful"]), (2, 1))
        self.assertAlmostEqual(r["importance"], 3 / 5)
        self.assertEqual(self.s.list(), before)       # source data untouched

    def test_invalid_or_unknown_refs_are_rejected(self):
        for ref in ("memory:999", "bogus", "memory:1; DROP", "skill:5", "message:77"):
            with self.assertRaises(ValueError):
                self.s.record_recall_feedback("default", ref, True)

    def test_other_owner_cannot_score_my_items(self):
        e = self.s.add_experience("default", "t", "c")["id"]
        with self.assertRaises(ValueError):
            self.s.record_recall_feedback("other", f"experience:{e}", True)

    def test_useful_results_rank_higher_later(self):
        a, b = self._two_equal()
        one = RecallLimits(max_items=1)
        self.assertIn("بالسكر", self.ctx_l("القهوة", one))  # tie -> newest first
        for _ in range(5):
            self.s.record_recall_feedback("default", f"memory:{a}", True)
        self.assertIn("بالهيل", self.ctx_l("القهوة", one))
        # weight 0 switches learning off
        self.assertIn("بالسكر", self.ctx_l(
            "القهوة", RecallLimits(max_items=1, learning_weight=0.0)))

    def test_feedback_never_admits_irrelevant_items(self):
        a, _ = self._two_equal()
        for _ in range(5):
            self.s.record_recall_feedback("default", f"memory:{a}", True)
        self.assertNotIn("القهوة", self.ctx("ما عاصمة فرنسا"))

    def test_refs_out_lists_kept_items(self):
        a, _ = self._two_equal()
        refs = []
        self.s.build_recall_context("default", "القهوة العربية", self.cur, refs_out=refs)
        self.assertIn(f"memory:{a}", refs)
        self.assertIn(f"[ref memory:{a}]", self.ctx("القهوة العربية"))

    def ctx_l(self, q, limits):
        return self.s.build_recall_context("default", q, self.cur, limits=limits) or ""


if __name__ == "__main__":
    unittest.main()

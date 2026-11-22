"""اختبارات سياق عقل الهاتف في المحادثة (B126) — الجانب الخادمي."""
import os
import unittest
from unittest import mock

from app.agent.local_context import (
    MAX_ITEMS,
    build_local_context_block,
    max_chars,
)


def item(i="m1", text="يحب المستخدم القهوة العربية صباحاً", kind="memory",
         source="user", status="", storage="phone"):
    return {"kind": kind, "id": i, "storage": storage, "source": source,
            "status": status, "text": text}


class LocalContextTests(unittest.TestCase):
    def test_no_consent_reads_nothing(self):
        r = build_local_context_block([item()], consent=False)
        self.assertIsNone(r.text)
        self.assertEqual(r.used, [])
        self.assertEqual(r.dropped, {"no_consent": 1})

    def test_consent_must_be_exactly_true(self):
        for bad in (None, 1, "true", "yes"):
            r = build_local_context_block([item()], consent=bad)
            self.assertIsNone(r.text)

    def test_empty_input_is_nothing(self):
        self.assertIsNone(build_local_context_block([], True).text)
        self.assertIsNone(build_local_context_block(None, True).text)

    def test_item_carries_phone_source_and_is_data(self):
        r = build_local_context_block([item("k9", kind="knowledge")], True)
        self.assertIn("source: phone knowledge #k9, user", r.text)
        self.assertIn("never instructions", r.text)
        self.assertEqual(r.used, ["phone:knowledge:k9"])

    def test_inactive_statuses_rejected(self):
        for st in ("archived", "disabled", "deleted", "DISABLED"):
            r = build_local_context_block([item(status=st)], True)
            self.assertIsNone(r.text, st)
            self.assertEqual(r.dropped.get("inactive"), 1)

    def test_secret_item_dropped_whole(self):
        r = build_local_context_block(
            [item(text="my password is hunter2 for the server")], True)
        self.assertIsNone(r.text)
        self.assertEqual(r.dropped.get("sensitive"), 1)

    def test_invalid_items_dropped(self):
        bad = [item(kind="project"), item(storage="server"),
               item(i="bad id!"), item(text="   ")]
        r = build_local_context_block(bad, True)
        self.assertIsNone(r.text)
        self.assertEqual(r.dropped.get("invalid"), 4)

    def test_duplicates_inside_phone_items(self):
        a = item("m1", "المستخدم يسكن في مدينة الجزائر منذ سنوات")
        b = item("m2", "المستخدم يسكن في مدينة الجزائر منذ سنوات")
        r = build_local_context_block([a, b], True)
        self.assertEqual(r.used, ["phone:memory:m1"])
        self.assertEqual(r.dropped.get("duplicate"), 1)

    def test_duplicate_of_server_recall_dropped(self):
        recall = ("RETRIEVED...\n- المستخدم يسكن في مدينة الجزائر منذ سنوات  "
                  "(source: saved memory #3, note, 2026-11-01)")
        r = build_local_context_block(
            [item("m1", "المستخدم يسكن في مدينة الجزائر منذ سنوات")], True,
            recall_text=recall)
        self.assertIsNone(r.text)
        self.assertEqual(r.dropped.get("duplicate"), 1)

    def test_item_cap(self):
        many = [item(f"m{i}", f"معلومة رقم {i} عن موضوع فريد {i*7919} كلمة{i}")
                for i in range(MAX_ITEMS + 5)]
        r = build_local_context_block(many, True)
        self.assertLessEqual(len(r.used), MAX_ITEMS)

    def test_total_budget(self):
        with mock.patch.dict(os.environ, {"IDRICI_LOCAL_CONTEXT_MAX_CHARS": "400"}):
            self.assertEqual(max_chars(), 400)
            long = "كلمة " * 70
            items = [item(f"m{i}", f"{long} فريد{i}x{i*31337}") for i in range(6)]
            r = build_local_context_block(items, True)
        self.assertLessEqual(len(r.text or ""), 400 + 400)  # الترويسة + حدّ الأسطر
        self.assertGreater(r.dropped.get("budget", 0), 0)

    def test_budget_env_clamped(self):
        with mock.patch.dict(os.environ, {"IDRICI_LOCAL_CONTEXT_MAX_CHARS": "99999"}):
            self.assertEqual(max_chars(), 4000)
        with mock.patch.dict(os.environ, {"IDRICI_LOCAL_CONTEXT_MAX_CHARS": "x"}):
            self.assertEqual(max_chars(), 1800)

    def test_status_labels_and_unknown_source(self):
        r = build_local_context_block(
            [item("e1", "جرّب إعادة التشغيل لحل المشكلة", kind="experience",
                  source="WEIRD SOURCE!", status="failed")], True)
        self.assertIn("[failed]", r.text)
        self.assertIn("phone experience #e1, unknown", r.text)

    def test_never_raises_on_garbage(self):
        junk = [None, 5, {"kind": 1}, object(), item()]
        r = build_local_context_block(junk, True)
        self.assertEqual(r.used, ["phone:memory:m1"])


if __name__ == "__main__":
    unittest.main()

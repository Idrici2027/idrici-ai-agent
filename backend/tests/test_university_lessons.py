"""اختبارات جلب دروس الجامعة الافتراضية (بلا شبكة: fetch_json مُحقَن) وسياق world_life."""
import unittest

from app.agent import university as uni
from app.agent.local_context import WORLD_SOURCE, build_local_context_block

LONG = "هيكل البيانات طريقة لتنظيم المعلومات داخل ذاكرة الحاسوب بحيث يسهل الوصول إليها وتعديلها بكفاءة عالية في البرامج"


def fake_fetch(url):
    if "list=search" in url:
        return {"query": {"search": [{"title": "هيكل بيانات"}, {"title": "مصفوفة"}, {"title": "قصير"}]}}
    if "summary" in url and "%D9%82%D8%B5%D9%8A%D8%B1" in url:
        return {"title": "قصير", "extract": "كلمتان فقط"}
    return {"title": "x", "extract": "<b>" + LONG + "</b>"}


class UniversityTests(unittest.TestCase):
    def test_lessons_carry_source_date_and_untrusted_flag(self):
        r = uni.fetch_subject({"id": "ai.y2.s0", "name": "هياكل البيانات", "major": "برمجة"}, fake_fetch)
        self.assertIsNone(r["error"])
        self.assertGreaterEqual(len(r["lessons"]), 1)
        for l in r["lessons"]:
            self.assertEqual(l["trust"], "imported")
            self.assertTrue(l["url"].startswith("https://ar.wikipedia.org/wiki/"))
            self.assertRegex(l["fetchedAt"], r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")
            self.assertEqual(l["provider"], uni.ALLOWED_HOST)
            self.assertNotIn("<b>", l["text"])

    def test_short_extracts_are_not_lessons(self):
        r = uni.fetch_subject({"id": "ai.y2.s0", "name": "x"}, lambda u: {"query": {"search": [{"title": "قصير"}]}} if "list=search" in u else {"extract": "قصير جدا"})
        self.assertEqual(r["lessons"], [])
        self.assertEqual(r["error"], "no_results")

    def test_network_failure_is_reported_not_raised(self):
        def boom(url):
            raise OSError("offline")
        r = uni.fetch_subject({"id": "ai.y2.s0", "name": "x"}, boom)
        self.assertEqual(r["lessons"], [])
        self.assertTrue(r["error"].startswith("fetch_failed"))

    def test_invalid_subject_rejected_without_fetch(self):
        called = []
        r = uni.fetch_subject({"id": "../etc/passwd", "name": "x"}, lambda u: called.append(u) or {})
        self.assertEqual(r["error"], "invalid_subject")
        self.assertEqual(called, [])

    def test_only_allowed_host_and_https(self):
        for bad in ("http://ar.wikipedia.org/x", "https://evil.example/x", "https://ar.wikipedia.org.evil.example/x"):
            with self.assertRaises(ValueError):
                uni.default_fetch_json(bad)

    def test_subject_cap(self):
        subs = [{"id": f"ai.y2.s{i}", "name": "n"} for i in range(30)]
        self.assertEqual(len(uni.fetch_lessons(subs, fake_fetch)), uni.MAX_SUBJECTS)

    def test_urls_are_built_from_subject_text_only(self):
        u = uni.search_url("هياكل البيانات")
        self.assertTrue(u.startswith("https://ar.wikipedia.org/w/api.php?"))


class WorldLifeContextTests(unittest.TestCase):
    def item(self, i, text, source=WORLD_SOURCE):
        return {"kind": "memory", "id": i, "storage": "phone", "source": source, "status": "active", "text": text}

    def test_world_items_get_explanatory_note(self):
        r = build_local_context_block([self.item("wl_m1", "[حياتي الافتراضية] لعبت المباراة رقم 3 وسجلت هدفاً")], True)
        self.assertIn("WORLD LIFE", r.text)
        self.assertIn("never invent", r.text.lower())
        self.assertIn("world_life", r.text)

    def test_plain_phone_items_do_not_get_world_note(self):
        r = build_local_context_block([self.item("m1", "يحب المستخدم القهوة", source="user")], True)
        self.assertNotIn("WORLD LIFE", r.text)

    def test_no_memory_marker_item_passes(self):
        r = build_local_context_block([self.item("wl_none", "[حياتي الافتراضية] لا أتذكر شيئاً عن هذا")], True)
        self.assertIn("لا أتذكر", r.text)


if __name__ == "__main__":
    unittest.main()

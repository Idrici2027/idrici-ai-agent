"""B119: إعداد التعلم التلقائي الدائم وتأثيره الفعلي (بلا FastAPI)."""
import asyncio
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.learning import auto_learn_active, learn_from_turn  # noqa: E402
from app.agent.learning_settings import LearningSettings  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402

REPLY = json.dumps({
    "memories": ["المستخدم يعمل على مشروع اسمه Idrici"],
    "experiences": [{"title": "درس", "content": "جرّبت حلاً ونجح",
                     "outcome": "نجح"}],
})
MESSAGE = "أنا أعمل على مشروع اسمه Idrici منذ أشهر"


class FakeProvider:
    def __init__(self, text):
        self.text, self.calls = text, 0

    async def generate(self, messages, tools=None):
        self.calls += 1
        return {"text": self.text, "provider": "fake", "tool_calls": []}


class LearningSettingsTests(unittest.TestCase):
    def setUp(self):
        self._env = os.environ.pop("IDRICI_AUTO_LEARN", None)
        self.tmp = tempfile.TemporaryDirectory()
        self.path = Path(self.tmp.name) / "t.db"
        self.store = MemoryStore(self.path)

    def tearDown(self):
        # إعادة المتغير لحالته الأصلية دائماً حتى لا يتسرب لبقية الاختبارات.
        os.environ.pop("IDRICI_AUTO_LEARN", None)
        if self._env is not None:
            os.environ["IDRICI_AUTO_LEARN"] = self._env
        self.tmp.cleanup()

    def _learn(self, provider):
        return asyncio.run(learn_from_turn(
            provider, self.store, "default", None, MESSAGE, "حسناً"))

    def test_default_is_enabled_and_learns(self):
        self.assertTrue(LearningSettings(self.store).get_auto_learn())
        provider = FakeProvider(REPLY)
        out = self._learn(provider)
        self.assertEqual(out, {"memories": 1, "experiences": 1})
        self.assertEqual(provider.calls, 1)

    def test_paused_stops_acquisition_only(self):
        self.store.add("معلومة محفوظة سابقاً عن Flutter", category="note")
        LearningSettings(self.store).set_auto_learn(False)

        provider = FakeProvider(REPLY)
        out = self._learn(provider)

        # لا اكتساب ولا حتى استدعاء للنموذج.
        self.assertEqual(out, {"memories": 0, "experiences": 0})
        self.assertEqual(provider.calls, 0)
        self.assertEqual(len(self.store.list()), 1)
        self.assertEqual(self.store.list_experiences("default"), [])
        # الذاكرة والبحث فيما هو محفوظ يعملان كالمعتاد.
        self.assertEqual(len(self.store.search("Flutter")), 1)
        self.store.add("ذكرى يدوية جديدة بطلب المستخدم")
        self.assertEqual(len(self.store.list()), 2)

    def test_resume_learns_again(self):
        settings = LearningSettings(self.store)
        settings.set_auto_learn(False)
        settings.set_auto_learn(True)
        self.assertEqual(self._learn(FakeProvider(REPLY))["memories"], 1)

    def test_setting_persists_across_restart(self):
        LearningSettings(self.store).set_auto_learn(False)
        reopened = MemoryStore(self.path)
        self.assertFalse(LearningSettings(reopened).get_auto_learn())
        self.assertFalse(auto_learn_active(reopened))

    def test_admin_env_lock_still_wins(self):
        os.environ["IDRICI_AUTO_LEARN"] = "0"
        self.assertFalse(auto_learn_active(self.store))
        self.assertTrue(LearningSettings(self.store).get_auto_learn())


if __name__ == "__main__":
    unittest.main()

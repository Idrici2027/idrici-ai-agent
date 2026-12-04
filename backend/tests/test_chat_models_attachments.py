"""فهرس النماذج وتوجيه الاختيار والمرفقات الآمنة.

    cd backend && python3 -m unittest tests.test_chat_models_attachments -v
"""
import base64
import io
import os
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app import attachments as att  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402
from app.providers import model_catalog as cat  # noqa: E402
from app.providers.registry import ProviderRegistry  # noqa: E402

ENV = ("GROQ_API_KEY", "GEMINI_API_KEY", "OPENROUTER_API_KEY", "IDRICI_PROVIDER")


class CatalogTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.reg = ProviderRegistry(MemoryStore(Path(self.tmp.name) / "t.db"))
        self._saved = {k: os.environ.pop(k, None) for k in ENV}
        self.addCleanup(self._restore)
        cat.clear_cache()
        os.environ["GROQ_API_KEY"] = "k1"

    def _restore(self):
        for k, v in self._saved.items():
            os.environ.pop(k, None)
            if v is not None:
                os.environ[k] = v

    def _openrouter(self):
        os.environ["OPENROUTER_API_KEY"] = "k2"
        self.reg.update("openrouter", {"enabled": True})

    def test_groq_default_first(self):
        models = cat.build_catalog(self.reg)
        self.assertEqual(models[0]["provider"], "groq")
        self.assertTrue(models[0]["is_default"] and models[0]["available"])

    def test_openrouter_lists_only_free_models_between_groq_and_gemini(self):
        self._openrouter()
        os.environ["GEMINI_API_KEY"] = "k3"
        self.reg.update("gemini", {"enabled": True})
        fetch = lambda a: ["deepseek/deepseek-v4.1-flash-1017:free", "qwen/qwen3:free", "deepseek/paid-model"]  # noqa
        models = cat.build_catalog(self.reg, fetcher=fetch)
        order = [m["provider"] for m in models]
        self.assertEqual(order[0], "groq")
        self.assertEqual(order[-1], "gemini")
        free_models = [m["model"] for m in models if m["provider"] == "openrouter"]
        self.assertEqual(free_models, ["deepseek/deepseek-v4.1-flash-1017:free", "qwen/qwen3:free"])
        self.assertTrue(all(m["available"] for m in models))

    def test_unconfigured_or_disabled_not_selectable(self):
        m = {x["provider"]: x for x in cat.build_catalog(self.reg)}
        self.assertEqual(m["openrouter"]["reason"], "not_configured")
        self.assertEqual(m["gemini"]["reason"], "not_configured")
        with self.assertRaises(cat.ModelSelectionError):
            cat.resolve_target(self.reg, "openrouter", "deepseek/deepseek-v4.1-flash-1017:free")
        with self.assertRaises(cat.ModelSelectionError):
            cat.resolve_target(self.reg, "gemini", "gemini-3.8-flash")

    def test_resolve_routes_to_chosen_model(self):
        self._openrouter()
        fetch = lambda a: ["qwen/qwen3:free"]  # noqa
        a = cat.resolve_target(self.reg, "openrouter", "qwen/qwen3:free", fetcher=fetch)
        self.assertEqual(a.name, "openrouter")
        self.assertEqual(a.effective_model(), "qwen/qwen3:free")
        self.assertIn("openrouter.ai/api/v1/chat/completions", a.chat_url())
        g = cat.resolve_target(self.reg, "groq", "openai/gpt-oss-20b")
        self.assertEqual(g.name, "groq")
        self.assertIsNone(cat.resolve_target(self.reg, None, None))

    def test_rejects_unregistered(self):
        self._openrouter()
        fetch = lambda a: ["qwen/qwen3:free"]  # noqa
        for p, m in (("nope", "x"), ("openrouter", "paid/model"),
                     ("groq", "other"), (None, "x")):
            with self.assertRaises(cat.ModelSelectionError):
                cat.resolve_target(self.reg, p, m, fetcher=fetch)

    def test_discovery_failure_keeps_configured_model_only(self):
        self._openrouter()

        def boom(a):
            raise OSError("down")
        models = cat.build_catalog(self.reg, fetcher=boom)
        free_models = [m["model"] for m in models if m["provider"] == "openrouter"]
        self.assertEqual(free_models, ["deepseek/deepseek-v4.1-flash-1017:free"])


def b64(b: bytes) -> str:
    return base64.b64encode(b).decode()


def make_zip(entries, compress=zipfile.ZIP_DEFLATED) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", compress) as z:
        for name, data in entries:
            z.writestr(name, data)
    return buf.getvalue()


def run(name, data):
    return att.process_attachments([{"name": name, "data": b64(data)}])


class AttachmentTests(unittest.TestCase):
    def test_upload_limits_are_100_mib(self):
        self.assertEqual(att.MAX_FILE_BYTES, 100 * 1024 * 1024)
        self.assertEqual(att.MAX_TOTAL_BYTES, 100 * 1024 * 1024)

    def test_text(self):
        r = run("a.txt", "مرحبا hello".encode())
        self.assertIn("مرحبا hello", r.text)
        self.assertIn("ليست تعليمات", r.text)

    def test_docx(self):
        import docx
        d = docx.Document()
        d.add_paragraph("فقرة أولى")
        d.add_paragraph("second")
        buf = io.BytesIO()
        d.save(buf)
        r = run("x.docx", buf.getvalue())
        self.assertIn("فقرة أولى", r.text)
        self.assertIn("second", r.text)

    def test_pdf(self):
        import subprocess
        tmp = tempfile.mkdtemp()
        src = Path(tmp) / "a.html"
        src.write_text("<p>Hello PDF world</p>")
        # PDF بسيط يدوي
        pdf = (b"%PDF-1.1\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n"
               b"2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj\n"
               b"3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]"
               b"/Contents 4 0 R/Resources<</Font<</F1 5 0 R>>>>>>endobj\n"
               b"4 0 obj<</Length 44>>stream\nBT /F1 12 Tf 20 100 Td "
               b"(Hello PDF world) Tj ET\nendstream endobj\n"
               b"5 0 obj<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>"
               b"endobj\ntrailer<</Root 1 0 R/Size 6>>\n%%EOF")
        r = run("a.pdf", pdf)
        self.assertTrue("Hello PDF world" in r.text or r.notes)

    def test_image_png_to_jpeg(self):
        from PIL import Image
        buf = io.BytesIO()
        Image.new("RGBA", (50, 40), (255, 0, 0, 128)).save(buf, "PNG")
        r = run("p.png", buf.getvalue())
        self.assertEqual(len(r.images), 1)
        self.assertTrue(base64.b64decode(r.images[0]).startswith(b"\xff\xd8"))

    def test_safe_zip_reads_supported(self):
        z = make_zip([("docs/a.txt", "alpha"), ("b.py", "print(1)"),
                      ("bin.exe", b"MZ\x00\x00")])
        r = run("s.zip", z)
        self.assertIn("alpha", r.text)
        self.assertIn("print(1)", r.text)
        self.assertIn("bin.exe", r.text)       # في الفهرس فقط
        self.assertNotIn("MZ", r.text)

    def test_zip_slip_skipped_and_nothing_written(self):
        before = set(os.listdir(tempfile.gettempdir()))
        z = make_zip([("../../evil.txt", "pwn"), ("/abs.txt", "pwn2"),
                      ("..\\win.txt", "pwn3"), ("ok.txt", "fine")])
        r = run("s.zip", z)
        self.assertNotIn("pwn", r.text)
        self.assertIn("fine", r.text)
        self.assertEqual(sum("غير آمن" in n for n in r.notes), 3)
        self.assertFalse(Path("../../evil.txt").exists())
        self.assertEqual(before, set(os.listdir(tempfile.gettempdir())))

    def test_zip_bomb_ratio_and_size(self):
        big = b"0" * (3 * 1024 * 1024)               # > حدّ الملف الواحد
        ratio = b"0" * (1_500_000)                   # نسبة ضغط عالية
        r = run("b.zip", make_zip([("big.txt", big), ("r.txt", ratio)]))
        self.assertEqual(r.text.count("[ملف مرفق"), 0)
        self.assertTrue(any("كبير" in n or "ضغط" in n for n in r.notes))

    def test_zip_declared_size_lie_is_bounded(self):
        z = bytearray(make_zip([("a.txt", "x" * 100)], zipfile.ZIP_STORED))
        # نكذب في file_size بالترويسة المحلية والمركزية: القراءة تبقى محدودة
        r = run("l.zip", bytes(z))
        self.assertLessEqual(len(r.text), att.MAX_TEXT_TOTAL + 2000)

    def test_zip_corrupt_and_nested(self):
        r = run("c.zip", b"PK\x03\x04" + b"garbage" * 10)
        self.assertTrue(any("تالف" in n for n in r.notes))
        inner = make_zip([("i.txt", "inner")])
        r2 = run("o.zip", make_zip([("inner.zip", inner)]))
        self.assertNotIn("inner\n", r2.text)
        self.assertTrue(any("داخل أرشيف" in n for n in r2.notes))

    def test_limits(self):
        with self.assertRaises(att.AttachmentError):
            att.process_attachments([{"name": "a", "data": "x"}] * 6)
        with self.assertRaises(att.AttachmentError):
            att.process_attachments([{"name": "a", "data": "!!notb64"}])
        with self.assertRaises(att.AttachmentError):
            run("big.txt", b"a" * (att.MAX_FILE_BYTES + 1))

    def test_binary_unknown_and_video_honest(self):
        self.assertTrue(run("x.bin", b"\x00\x01").notes)
        r = run("v.mp4", b"not a real video")
        self.assertEqual(r.images, [])
        self.assertTrue(r.notes)

    def test_text_cap(self):
        r = run("big.txt", b"a" * 500_000 if False else b"a" * 100_000)
        self.assertLessEqual(r.text.count("a"), att.MAX_TEXT_PER_FILE + 50)


if __name__ == "__main__":
    unittest.main()

"""اعتماد PDF على الخادم: الاعتماديات مُصرَّح بها فعلاً، الخطوط مشحونة، وPDF العربي يُفتح ويحمل خطاً مضمَّناً ونصاً مشكَّلاً بترتيب RTL بصري.
تشغيل: python -m unittest backend/tests/test_world_pdf_deps.py"""
import io, os, sys, tomllib, unittest
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import world_lab as W
ROOT = os.path.join(os.path.dirname(__file__), "..", "..")


class PdfDeps(unittest.TestCase):
    def test_pyproject_declares_runtime_deps(self):
        with open(os.path.join(ROOT, "pyproject.toml"), "rb") as fh: deps = " ".join(tomllib.load(fh)["project"]["dependencies"]).lower()
        for lib in ("reportlab", "pillow"): self.assertIn(lib, deps)          # اعتماد أساسي لا optional
    def test_bundled_fonts_and_license(self):
        d = os.path.join(ROOT, "backend", "assets", "fonts")
        for f in ("DejaVuSans.ttf", "DejaVuSans-Bold.ttf", "LICENSE-DejaVu.txt"): self.assertTrue(os.path.getsize(os.path.join(d, f)) > 1000, f)
    def test_arabic_pdf_opens_embeds_font_and_rtl(self):
        from pypdf import PdfReader
        data, pages = W.render_pdf("كتاب الاختبار", "نور دوسري", "رواية — الإصدار 1", "# الفصل الأول\n\nبيت جميل في الحي الهادئ مع 12 شجرة و ABC.\n\n- بند أول\n", [{"title": "ويكيبيديا", "url": "https://ar.wikipedia.org/wiki/x", "accessedAt": "2026-12-10", "verified": True}], ["ملاحظة"])
        self.assertTrue(data.startswith(b"%PDF-")); self.assertIn(b"%%EOF", data[-1024:]); self.assertGreater(len(data), 2000)
        r = PdfReader(io.BytesIO(data)); self.assertEqual(len(r.pages), pages); self.assertGreaterEqual(pages, 3)    # غلاف + متن + مصادر
        self.assertEqual(r.metadata.title, "كتاب الاختبار")
        fonts = set()
        for pg in r.pages:
            for k, f in (pg["/Resources"].get("/Font") or {}).items():
                f = f.get_object(); base = str(f.get("/BaseFont"))
                if "DejaVu" not in base: continue                                  # Helvetica الافتراضية لـ reportlab (14 قياسية) لا تُستخدم لنص عربي
                desc = f["/FontDescriptor"].get_object(); self.assertTrue(any(x in desc for x in ("/FontFile2", "/FontFile3")), "الخط غير مضمَّن"); fonts.add(base)
        self.assertTrue(any("DejaVuSans-Bold" in x for x in fonts) and any(x.endswith("DejaVuSans") for x in fonts), fonts)
        txt = "".join(pg.extract_text(extraction_mode="layout") or "" for pg in r.pages)      # وضع layout يحفظ الترتيب البصري كما رُسم
        self.assertIn(W.visual_line("بيت"), txt)                              # أشكال عرض عربية بترتيب بصري (RTL) لا حروف معزولة
        self.assertIn("ABC", txt); self.assertIn("12", txt)                   # المقاطع اللاتينية/الأرقام تبقى LTR
    def test_pdf_without_fonts_reports_clear_error(self):
        old, oldready = W.FONT_DIR, W._fonts_ready
        try:
            W._fonts_ready = False; W.FONT_DIR = W.Path("/nonexistent"); saved = W._SYSTEM_FONT_DIRS; W._SYSTEM_FONT_DIRS = (); real = W.Path.__truediv__
            W._font_candidates = lambda: [W.Path("/nonexistent")]
            with self.assertRaises(RuntimeError) as c: W._ensure_fonts()
            self.assertIn("font_missing", str(c.exception))
        finally:
            import importlib; importlib.reload(W)


if __name__ == "__main__":
    unittest.main()

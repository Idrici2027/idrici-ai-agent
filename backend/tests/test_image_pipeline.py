"""خط الصور من الخادم إلى النموذج: التجهيز، الصور المتعددة، دعم الرؤية.

    cd backend && python3 -m unittest tests.test_image_pipeline -v
"""
import asyncio
import base64
import io
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from PIL import Image  # noqa: E402

from app import attachments as att  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402
from app.models import model_provider as mp  # noqa: E402
from app.providers import model_catalog as cat  # noqa: E402
from app.providers.base import ProviderConfig  # noqa: E402
from app.providers.openai_compatible_adapter import (  # noqa: E402
    OpenAICompatibleAdapter,
)
from app.providers.registry import ProviderRegistry  # noqa: E402


def _png(size=(64, 48), color=(200, 30, 30), mode="RGB") -> bytes:
    buf = io.BytesIO()
    Image.new(mode, size, color).save(buf, "PNG")
    return buf.getvalue()


def _item(name: str, data: bytes) -> dict:
    return {"name": name, "data": base64.b64encode(data).decode()}


def _decode(b64: str) -> Image.Image:
    return Image.open(io.BytesIO(base64.b64decode(b64)))


class ImageProcessingTests(unittest.TestCase):
    def test_png_becomes_valid_jpeg_with_real_pixels(self):
        res = att.process_attachments([_item("a.png", _png(color=(250, 0, 0)))])
        self.assertEqual(len(res.images), 1)
        img = _decode(res.images[0])
        self.assertEqual(img.format, "JPEG")
        r, g, b = img.convert("RGB").getpixel((10, 10))
        self.assertGreater(r, 200)
        self.assertLess(g, 60)
        self.assertEqual(res.images_requested, 1)

    def test_multiple_images_all_kept_in_order(self):
        colors = [(250, 0, 0), (0, 250, 0), (0, 0, 250)]
        res = att.process_attachments(
            [_item(f"p{i}.png", _png(color=c)) for i, c in enumerate(colors)])
        self.assertEqual(len(res.images), 3)
        for b64, c in zip(res.images, colors):
            px = _decode(b64).convert("RGB").getpixel((5, 5))
            dom = max(range(3), key=lambda k: px[k])
            self.assertEqual(dom, max(range(3), key=lambda k: c[k]))

    def test_images_over_limit_are_reported_not_silent(self):
        items = [_item(f"p{i}.png", _png()) for i in range(att.MAX_IMAGES + 1)]
        # حدّ العدد الكلي 5؛ نبقى ضمنه ونتحقق من حدّ الصور (4)
        res = att.process_attachments(items[:5])
        self.assertEqual(len(res.images), att.MAX_IMAGES)
        self.assertTrue(any("حدّ الصور" in n for n in res.notes))

    def test_transparent_png_gets_white_background_not_black(self):
        res = att.process_attachments(
            [_item("t.png", _png(color=(0, 0, 0, 0), mode="RGBA"))])
        px = _decode(res.images[0]).convert("RGB").getpixel((5, 5))
        self.assertTrue(all(v > 240 for v in px), px)

    def test_exif_orientation_is_applied(self):
        img = Image.new("RGB", (80, 40), (10, 200, 10))
        exif = Image.Exif()
        exif[274] = 6  # يُدار 90° لعرضه صحيحاً
        buf = io.BytesIO()
        img.save(buf, "JPEG", exif=exif)
        res = att.process_attachments([_item("r.jpg", buf.getvalue())])
        out = _decode(res.images[0])
        self.assertEqual(out.size, (40, 80))

    def test_gif_webp_bmp_supported(self):
        for fmt in ("GIF", "WEBP", "BMP"):
            buf = io.BytesIO()
            Image.new("RGB", (30, 30), (1, 2, 3)).save(buf, fmt)
            res = att.process_attachments(
                [_item(f"x.{fmt.lower()}", buf.getvalue())])
            self.assertEqual(len(res.images), 1, fmt)

    def test_image_detected_by_content_even_without_extension(self):
        res = att.process_attachments([_item("noext", _png())])
        self.assertEqual(len(res.images), 1)

    def test_corrupt_image_is_reported(self):
        res = att.process_attachments(
            [_item("bad.png", b"\x89PNG\r\n\x1a\n" + b"junk" * 20)])
        self.assertEqual(res.images, [])
        self.assertEqual(res.images_requested, 1)
        self.assertTrue(res.notes)

    def test_heic_gets_clear_note(self):
        heic = b"\x00\x00\x00\x18ftypheic" + b"\x00" * 64
        res = att.process_attachments([_item("p.heic", heic)])
        self.assertEqual(res.images, [])
        self.assertTrue(any("HEIC" in n for n in res.notes))

    def test_large_batch_fits_total_budget(self):
        import random
        rnd = random.Random(7)
        big = Image.frombytes(
            "RGB", (1800, 1800),
            bytes(rnd.getrandbits(8) for _ in range(1800 * 1800 * 3)))
        buf = io.BytesIO()
        big.save(buf, "PNG")
        raw = buf.getvalue()
        items = [_item(f"n{i}.png", raw) for i in range(4)]
        # الحدّ الفعلي يتسع لهذه الصور بعد التصغير الأول؛ نخفضه لاختبار آلية الضغط.
        with mock.patch.object(att, "MAX_IMAGES_TOTAL_BYTES", 1_000_000):
            res = att.process_attachments(items)
        total = sum(len(b) * 3 // 4 for b in res.images)
        self.assertEqual(len(res.images), 4)
        self.assertLessEqual(total, 1_000_000)
        self.assertTrue(any("ضُغطت" in n for n in res.notes))
        for b64 in res.images:
            self.assertEqual(_decode(b64).format, "JPEG")

    def test_chunked_base64_like_the_phone_matches_standard(self):
        data = os.urandom(100_003)
        out, carry = [], b""
        for i in range(0, len(data), 8192):
            carry += data[i:i + 8192]
            usable = len(carry) - (len(carry) % 3)
            if usable:
                out.append(base64.b64encode(carry[:usable]))
                carry = carry[usable:]
        if carry:
            out.append(base64.b64encode(carry))
        self.assertEqual(b"".join(out), base64.b64encode(data))
        res = att.process_attachments(
            [{"name": "x.bin", "data": b"".join(out).decode()}])
        self.assertTrue(res.notes)  # قُبل base64 ثم صُنّف «غير مدعوم»


class CameraVsAttachmentTests(unittest.TestCase):
    def _messages(self, camera: bool, attached: int):
        parts = [{"type": "text", "text": "q"}]
        if camera:
            parts.append({"type": "image_url",
                          "image_url": {"url": "data:image/jpeg;base64,CAM"}})
        for i in range(attached):
            parts.append(mp.AttachedImagePart(
                type="image_url",
                image_url={"url": f"data:image/jpeg;base64,A{i}"}))
        return [{"role": "user", "content": parts}]

    def test_split_returns_all_images_with_source(self):
        text, imgs = mp.split_content_all(self._messages(True, 2)[0]["content"])
        self.assertEqual(text, "q")
        self.assertEqual(imgs, [("CAM", True), ("A0", False), ("A1", False)])

    def test_sources(self):
        self.assertEqual(mp.image_sources(self._messages(True, 0)), (True, False))
        self.assertEqual(mp.image_sources(self._messages(False, 2)), (False, True))
        self.assertEqual(mp.image_sources(self._messages(True, 1)), (True, True))

    def test_attached_part_serializes_like_plain_dict(self):
        part = mp.AttachedImagePart(type="image_url", image_url={"url": "u"})
        self.assertEqual(json.dumps(part), json.dumps(
            {"type": "image_url", "image_url": {"url": "u"}}))
        self.assertEqual(part, {"type": "image_url", "image_url": {"url": "u"}})


class AdapterPayloadTests(unittest.TestCase):
    def _adapter(self, vision_model=""):
        cfg = ProviderConfig(name="t", kind="openai_compatible",
                             base_url="https://x.test/v1", model="text-m",
                             vision_model=vision_model)
        return OpenAICompatibleAdapter(cfg)

    def _msgs(self, camera=False, n=2):
        parts = [{"type": "text", "text": "ما في الصور؟"}]
        if camera:
            parts.append({"type": "image_url",
                          "image_url": {"url": "data:image/jpeg;base64,CAM"}})
        parts += [mp.AttachedImagePart(
            type="image_url",
            image_url={"url": f"data:image/jpeg;base64,I{i}"})
            for i in range(n)]
        return [{"role": "user", "content": parts}]

    def test_all_attached_images_reach_vision_model(self):
        payload, ignored = self._adapter("vis-m")._build_payload(self._msgs())
        self.assertFalse(ignored)
        self.assertEqual(payload["model"], "vis-m")
        content = payload["messages"][-1]["content"]
        urls = [p["image_url"]["url"] for p in content if p["type"] == "image_url"]
        self.assertEqual(urls, ["data:image/jpeg;base64,I0",
                                "data:image/jpeg;base64,I1"])

    def test_attached_images_not_described_as_front_camera(self):
        payload, _ = self._adapter("vis-m")._build_payload(self._msgs())
        system = payload["messages"][0]["content"]
        self.assertNotIn("front camera", system)
        self.assertIn("uploaded images", system)

    def test_camera_frame_keeps_camera_instruction(self):
        payload, _ = self._adapter("vis-m")._build_payload(
            self._msgs(camera=True, n=1))
        system = payload["messages"][0]["content"]
        self.assertIn("front camera", system)
        self.assertIn("uploaded images", system)

    def test_no_private_keys_leak_to_provider(self):
        payload, _ = self._adapter("vis-m")._build_payload(
            self._msgs(camera=True, n=1))
        for part in payload["messages"][-1]["content"]:
            self.assertLessEqual(set(part), {"type", "text", "image_url"})

    def test_text_only_model_reports_images_ignored(self):
        adapter = self._adapter("")
        self.assertFalse(adapter.capabilities.vision)
        payload, ignored = adapter._build_payload(self._msgs())
        self.assertTrue(ignored)
        self.assertIsInstance(payload["messages"][-1]["content"], str)


class CatalogVisionTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.reg = ProviderRegistry(MemoryStore(Path(self.tmp.name) / "t.db"))
        self._saved = {k: os.environ.pop(k, None) for k in (
            "GROQ_API_KEY", "GEMINI_API_KEY", "OPENROUTER_API_KEY",
            "IDRICI_PROVIDER")}
        self.addCleanup(self._restore)
        cat.clear_cache()
        os.environ["GROQ_API_KEY"] = "k1"
        os.environ["OPENROUTER_API_KEY"] = "k2"
        self.reg.update("openrouter", {"enabled": True})

    def _restore(self):
        for k, v in self._saved.items():
            os.environ.pop(k, None)
            if v is not None:
                os.environ[k] = v
        cat.clear_cache()

    def _fake_openrouter(self):
        body = json.dumps({"data": [
            {"id": "vendor/see-me:free",
             "architecture": {"input_modalities": ["text", "image"]}},
            {"id": "vendor/text-only:free",
             "architecture": {"input_modalities": ["text"]}},
            {"id": "vendor/no-arch:free"},
            {"id": "vendor/paid-vision",
             "architecture": {"input_modalities": ["text", "image"]}},
        ]}).encode()

        class _Resp:
            def __enter__(self_): return self_
            def __exit__(self_, *a): return False
            def read(self_, n=-1): return body

        return mock.patch.object(cat, "urlopen", lambda *a, **k: _Resp())

    def test_catalog_marks_vision_from_provider_index(self):
        with self._fake_openrouter():
            models = cat.build_catalog(self.reg)
        by = {m["model"]: m for m in models if m["provider"] == "openrouter"}
        self.assertTrue(by["vendor/see-me:free"]["vision"])
        self.assertFalse(by["vendor/text-only:free"]["vision"])
        self.assertFalse(by["vendor/no-arch:free"]["vision"])
        self.assertNotIn("vendor/paid-vision", by)

    def test_groq_text_model_routes_images_to_vision_model(self):
        models = cat.build_catalog(self.reg)
        groq = next(m for m in models if m["provider"] == "groq")
        self.assertTrue(groq["vision"])
        self.assertTrue(groq["vision_via"])

    def test_resolved_openrouter_vision_model_receives_images_itself(self):
        with self._fake_openrouter():
            a = cat.resolve_target(self.reg, "openrouter", "vendor/see-me:free")
            b = cat.resolve_target(self.reg, "openrouter",
                                   "vendor/text-only:free")
        self.assertTrue(a.capabilities.vision)
        self.assertEqual(a.effective_vision_model(), "vendor/see-me:free")
        self.assertFalse(b.capabilities.vision)

    def test_text_model_with_images_is_flagged_not_silently_answered(self):
        with self._fake_openrouter():
            b = cat.resolve_target(self.reg, "openrouter",
                                   "vendor/text-only:free")
        msgs = [{"role": "user", "content": [
            {"type": "text", "text": "q"},
            {"type": "image_url",
             "image_url": {"url": "data:image/jpeg;base64,AAA"}}]}]
        _payload, ignored = b._build_payload(msgs)
        self.assertTrue(ignored)  # main.py يحوّل هذا إلى رفض صريح قبل الإرسال

    def test_one_broken_provider_does_not_break_catalog(self):
        orig = cat.model_vision
        def boom(cfg, adapter, model):
            if cfg.name == "groq":
                raise RuntimeError("x")
            return orig(cfg, adapter, model)
        with mock.patch.object(cat, "_models_for",
                               side_effect=[RuntimeError("down"), ["m:free"]]):
            models = cat.build_catalog(self.reg)
        self.assertTrue(models)  # مزود واحد تعطّل والباقي يظهر

    def test_fetch_failure_does_not_claim_vision(self):
        def boom(*a, **k):
            raise OSError("offline")
        with mock.patch.object(cat, "urlopen", boom):
            models = cat.build_catalog(self.reg)
        for m in models:
            if m["provider"] == "openrouter":
                self.assertFalse(m["vision"])


if __name__ == "__main__":
    unittest.main()

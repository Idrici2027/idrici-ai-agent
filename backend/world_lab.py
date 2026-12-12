"""world_lab.py — مخبر أبحاث العالم الافتراضي (جانب الخادم).

يكتب محتوى كل مرحلة عبر مزوّد النموذج الموجود في الخادم (gen) ويولّد الملفات الفعلية:
  PDF عربي (تشكيل حروف + اتجاه RTL يدوي عبر reportlab)، لوحات PNG/JPG (رسم خوارزمي بـ Pillow)، حزم ZIP للتطبيقات.
صدق: لا يُختلق مصدر؛ المصادر تأتي فقط من ويكيبيديا/Crossref حين تنجح الشبكة وتُوسم verified=True، وإلا تُترك فارغة
(غير متحقق). لا يُدّعى تنفيذ تجارب ولا بناء APK؛ حالة المنتج تُرجَع بدقة. لا شيء يُحفظ على الخادم.
الدوال النقية (render_*, shape_ar, parse_*) لا تحتاج FastAPI؛ make_router يستورد FastAPI عند الاستدعاء فقط.
"""
from __future__ import annotations

import asyncio
import base64
import csv
import hashlib
import io
import json
import os
import random
import re
import unicodedata
import urllib.parse
import urllib.request
import zipfile
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Awaitable, Callable

FONT_DIR = Path(os.environ.get("WORLD_LAB_FONT_DIR", Path(__file__).resolve().parent / "assets" / "fonts"))
MAX_TOTAL_B64 = 8 * 1024 * 1024
MAX_ZIP_FILES, MAX_ZIP_BYTES = 40, 300_000
Gen = Callable[[list[dict[str, str]]], Awaitable[str]]

# ------------------------------------------------------------------ تشكيل الحروف العربية + اتجاه النص
_FORMS: dict[tuple, str] = {}
for _cp in list(range(0xFB50, 0xFE00)) + list(range(0xFE70, 0xFF00)):
    _d = unicodedata.decomposition(chr(_cp))
    if _d.startswith("<") and any(_d.startswith(t) for t in ("<isolated>", "<final>", "<initial>", "<medial>")):
        _p = _d.split()
        _FORMS[(tuple(int(x, 16) for x in _p[1:]), _p[0][1:-1])] = chr(_cp)
_RIGHT_ONLY = {0x622, 0x623, 0x624, 0x625, 0x627, 0x629, 0x62F, 0x630, 0x631, 0x632, 0x648, 0x698, 0x671}
_TASHKEEL = re.compile("[\u064B-\u065F\u0670\u0640]")
_LAM_ALEF = {0x622, 0x623, 0x625, 0x627}
_MIRROR = str.maketrans("()[]{}<>«»", ")(][}{><»«")


def _is_letter(c: int) -> bool:
    return (0x621 <= c <= 0x64A) or c in (0x671, 0x67E, 0x686, 0x698, 0x6A9, 0x6AF, 0x6CC, 0x6A4)


def _dual(c: int) -> bool:
    return _is_letter(c) and c != 0x621 and c not in _RIGHT_ONLY


def shape_ar(text: str) -> str:
    """يحوّل الحروف العربية المنطقية إلى أشكال العرض (معزول/أول/وسط/آخر) مع لام-ألف. التشكيل يُحذف."""
    t = _TASHKEEL.sub("", text)
    cps = [ord(ch) for ch in t]
    out: list[str] = []
    i = 0
    while i < len(cps):
        c = cps[i]
        if not _is_letter(c):
            out.append(chr(c)); i += 1; continue
        prev = cps[i - 1] if i > 0 else 0
        joins_prev = _dual(prev) and c != 0x621
        if c == 0x644 and i + 1 < len(cps) and cps[i + 1] in _LAM_ALEF:
            f = _FORMS.get(((0x644, cps[i + 1]), "final" if joins_prev else "isolated"))
            if f: out.append(f); i += 2; continue
        nxt = cps[i + 1] if i + 1 < len(cps) else 0
        joins_next = _dual(c) and _is_letter(nxt) and nxt != 0x621
        form = "medial" if joins_prev and joins_next else "final" if joins_prev else "initial" if joins_next else "isolated"
        out.append(_FORMS.get(((c,), form)) or _FORMS.get(((c,), "isolated")) or chr(c)); i += 1
    return "".join(out)


_LTR_RUN = re.compile(r"[A-Za-z0-9]+(?:[ .,:/\-%+@_'’]+[A-Za-z0-9]+)*")


def visual_line(text: str) -> str:
    """سطر منطقي (RTL أساساً) → سطر بصري جاهز للرسم من اليسار لليمين."""
    runs: list[tuple[str, str]] = []
    pos = 0
    for m in _LTR_RUN.finditer(text):
        if m.start() > pos: runs.append(("R", text[pos:m.start()]))
        runs.append(("L", m.group())); pos = m.end()
    if pos < len(text): runs.append(("R", text[pos:]))
    vis = []
    for kind, s in reversed(runs):
        vis.append(s if kind == "L" else shape_ar(s)[::-1].translate(_MIRROR))
    return "".join(vis)


# ------------------------------------------------------------------ PDF
_fonts_ready = False


_SYSTEM_FONT_DIRS = (Path("/usr/share/fonts/truetype/dejavu"), Path("/usr/share/fonts/dejavu"), Path("/Library/Fonts"))


def _font_candidates() -> list[Path]:
    """مجلدات البحث عن الخطوط: المجلد المشحون مع الخادم أولاً (مرخّص ومضمون)، ثم خطوط النظام احتياطاً."""
    return [FONT_DIR, Path(__file__).resolve().parent / "assets" / "fonts", *_SYSTEM_FONT_DIRS]


def _ensure_fonts() -> tuple[str, str]:
    global _fonts_ready
    try:
        from reportlab.pdfbase import pdfmetrics
        from reportlab.pdfbase.ttfonts import TTFont
    except ImportError as exc:  # reportlab اعتماد أساسي في pyproject.toml؛ غيابه يعني أن الاعتماديات لم تُثبَّت
        raise RuntimeError("reportlab_missing: ثبّت اعتماديات الخادم (pip install .) — reportlab مطلوب لتوليد PDF") from exc
    reg = bold = None
    for d in _font_candidates():
        if (d / "DejaVuSans.ttf").exists() and (d / "DejaVuSans-Bold.ttf").exists():
            reg, bold = d / "DejaVuSans.ttf", d / "DejaVuSans-Bold.ttf"; break
    if reg is None or bold is None:
        raise RuntimeError("font_missing: ضع DejaVuSans.ttf و DejaVuSans-Bold.ttf في " + str(FONT_DIR))
    if not _fonts_ready:
        pdfmetrics.registerFont(TTFont("WLab", str(reg))); pdfmetrics.registerFont(TTFont("WLab-B", str(bold))); _fonts_ready = True
    return "WLab", "WLab-B"


def _parse_blocks(markdown: str) -> list[tuple[str, str]]:
    blocks: list[tuple[str, str]] = []
    para: list[str] = []
    def flush():
        if para: blocks.append(("p", " ".join(para))); para.clear()
    for ln in markdown.splitlines():
        s = ln.strip()
        if not s: flush(); continue
        if s.startswith("## "): flush(); blocks.append(("h2", s[3:].strip()))
        elif s.startswith("# "): flush(); blocks.append(("h1", s[2:].strip()))
        elif s[:2] in ("- ", "* ") or re.match(r"^\d+[.)] ", s): flush(); blocks.append(("li", re.sub(r"^(\d+[.)]|[-*]) ", "", s)))
        elif s == "---": flush(); blocks.append(("hr", ""))
        else: para.append(s)
    flush()
    return blocks


def render_pdf(title: str, author: str, subtitle: str, markdown: str, sources: list[dict] | None = None,
               notes: list[str] | None = None, image: bytes | None = None, chapters_new_page: bool = False) -> tuple[bytes, int]:
    """يبني PDF عربياً. يعيد (bytes, عدد الصفحات)."""
    from reportlab.lib.pagesizes import A4
    from reportlab.pdfbase import pdfmetrics
    from reportlab.pdfgen import canvas
    F, FB = _ensure_fonts()
    W, H = A4; ML = MR = 56; MT, MB = 64, 60; TW = W - ML - MR
    buf = io.BytesIO(); c = canvas.Canvas(buf, pagesize=A4); c.setTitle(title); c.setAuthor(author)
    state = {"y": H - MT, "page": 1}

    def sw(s, font, size): return pdfmetrics.stringWidth(s, font, size)

    def wrap(text: str, font: str, size: float, width: float) -> list[str]:
        lines, cur = [], ""
        for w in text.split():
            trial = (cur + " " + w).strip()
            if sw(shape_ar(trial), font, size) <= width or not cur: cur = trial
            else: lines.append(cur); cur = w
        if cur: lines.append(cur)
        return lines

    def footer():
        c.setFont(F, 8); c.setFillGray(0.45); c.drawCentredString(W / 2, 28, str(state["page"])); c.setFillGray(0)

    def newpage():
        footer(); c.showPage(); state["page"] += 1; state["y"] = H - MT

    def line(text: str, font=F, size=11, lead=None, indent=0, align="r", gray=0.0):
        lead = lead or size * 1.7
        if state["y"] - lead < MB: newpage()
        c.setFont(font, size); c.setFillGray(gray); v = visual_line(text)
        if align == "c": c.drawCentredString(W / 2, state["y"], v)
        else: c.drawRightString(W - MR - indent, state["y"], v)
        c.setFillGray(0); state["y"] -= lead

    # الغلاف
    c.setFont(FB, 26); y = H - 230
    for ln in wrap(title, FB, 26, TW):
        c.drawCentredString(W / 2, y, visual_line(ln)); y -= 40
    c.setFont(F, 14); c.drawCentredString(W / 2, y - 10, visual_line(subtitle)); c.setFont(F, 12)
    c.drawCentredString(W / 2, y - 50, visual_line(author))
    c.setFont(F, 9); c.setFillGray(0.4)
    for i, n in enumerate((notes or [])[:6]):
        c.drawCentredString(W / 2, 150 - i * 14, visual_line(n))
    c.setFillGray(0)
    if image:
        from reportlab.lib.utils import ImageReader
        ir = ImageReader(io.BytesIO(image)); iw, ih = ir.getSize(); s = min((W - 120) / iw, 320 / ih)
        c.drawImage(ir, (W - iw * s) / 2, y - 80 - ih * s, iw * s, ih * s)
    newpage()

    first_h1 = True
    for kind, text in _parse_blocks(markdown):
        if kind == "h1":
            if chapters_new_page and not first_h1 and state["y"] < H - MT - 5: newpage()
            first_h1 = False
            state["y"] -= 10
            for ln in wrap(text, FB, 17, TW): line(ln, FB, 17, 28)
            state["y"] -= 4
        elif kind == "h2":
            state["y"] -= 6
            for ln in wrap(text, FB, 13, TW): line(ln, FB, 13, 22)
        elif kind == "li":
            ls = wrap(text, F, 11, TW - 18)
            for i, ln in enumerate(ls): line(("• " if i == 0 else "  ") + ln, F, 11, 19, indent=18)
        elif kind == "hr": state["y"] -= 8
        else:
            for ln in wrap(text, F, 11, TW): line(ln, F, 11, 19)
            state["y"] -= 5
    if sources:
        newpage(); line("المصادر", FB, 16, 28); state["y"] -= 6
        for i, s in enumerate(sources, 1):
            head = f"[{i}] {s.get('title', '')}" + (f" — {s['author']}" if s.get("author") else "") + (f" ({s['publishedAt']})" if s.get("publishedAt") else "")
            for ln in wrap(head, F, 10.5, TW): line(ln, F, 10.5, 17)
            line(f"{s.get('url', '')}  |  تاريخ الاطلاع: {s.get('accessedAt') or 'غير مسجل'}  |  " + ("متحقق من وجوده" if s.get("verified") else "غير متحقق"), F, 8.5, 14, gray=0.4)
    footer(); c.save()
    data = buf.getvalue()
    return data, state["page"]


# ------------------------------------------------------------------ اللوحات
STYLES = ("layered_waves", "color_field", "radial_burst", "geometric_blocks", "brush_strokes")


def _hex(c: str, fallback=(40, 60, 90)):
    m = re.fullmatch(r"#?([0-9a-fA-F]{6})", str(c).strip())
    return tuple(int(m.group(1)[i:i + 2], 16) for i in (0, 2, 4)) if m else fallback


def render_painting(params: dict[str, Any], seed_text: str, size=(1600, 1200)) -> bytes:
    """رسم خوارزمي أصلي (Pillow): الأسلوب والألوان من اختيار الوكيلة؛ ليس رسماً يدوياً."""
    from PIL import Image, ImageDraw, ImageFilter
    rnd = random.Random(int(hashlib.sha256(seed_text.encode()).hexdigest()[:12], 16))
    pal = [_hex(x) for x in (params.get("palette") or [])][:6] or [(30, 60, 110), (240, 170, 70), (200, 80, 70), (240, 235, 220)]
    while len(pal) < 4: pal.append(rnd.choice(pal))
    style = params.get("style") if params.get("style") in STYLES else rnd.choice(STYLES)
    w, h = size; img = Image.new("RGB", size, pal[0]); d = ImageDraw.Draw(img, "RGBA")
    if style == "layered_waves":
        import math
        for k in range(14):
            col = pal[k % len(pal)] + (170,); base = h * (0.15 + k * 0.06); amp = rnd.uniform(25, 110); fr = rnd.uniform(0.002, 0.008); ph = rnd.uniform(0, 6.28)
            d.polygon([(0, h)] + [(x, base + amp * math.sin(x * fr + ph) + 30 * math.sin(x * fr * 2.7)) for x in range(0, w + 8, 8)] + [(w, h)], fill=col)
    elif style == "color_field":
        n = rnd.randint(3, 5); ys = sorted(rnd.sample(range(100, h - 100), n - 1)); prev = 0
        for i, yy in enumerate(ys + [h]):
            d.rectangle([rnd.randint(20, 120), prev + 18, w - rnd.randint(20, 120), yy - 18], fill=pal[i % len(pal)] + (235,)); prev = yy
        img = img.filter(ImageFilter.GaussianBlur(3)); d = ImageDraw.Draw(img, "RGBA")
    elif style == "radial_burst":
        import math
        cx, cy = w * rnd.uniform(0.35, 0.65), h * rnd.uniform(0.35, 0.65)
        for k in range(160):
            a = rnd.uniform(0, 6.283); r = rnd.uniform(150, max(w, h) * 0.7); wdt = rnd.uniform(2, 14)
            d.line([(cx, cy), (cx + r * math.cos(a), cy + r * math.sin(a))], fill=pal[k % len(pal)] + (rnd.randint(70, 190),), width=int(wdt))
        d.ellipse([cx - 70, cy - 70, cx + 70, cy + 70], fill=pal[-1] + (255,))
    elif style == "geometric_blocks":
        for k in range(70):
            x, y = rnd.randint(-50, w), rnd.randint(-50, h); s = rnd.randint(60, 360)
            d.rectangle([x, y, x + s, y + int(s * rnd.uniform(0.4, 1.6))], fill=pal[k % len(pal)] + (rnd.randint(110, 230),))
    else:  # brush_strokes
        for k in range(420):
            x, y = rnd.randint(0, w), rnd.randint(0, h); L = rnd.randint(60, 260); a = rnd.uniform(-0.6, 0.6)
            d.line([(x, y), (x + L, y + L * a)], fill=pal[k % len(pal)] + (rnd.randint(90, 200),), width=rnd.randint(6, 26))
        img = img.filter(ImageFilter.GaussianBlur(1.2))
    buf = io.BytesIO(); img.save(buf, "PNG"); return buf.getvalue()


def jpg_preview(png: bytes, width=800) -> bytes:
    from PIL import Image
    im = Image.open(io.BytesIO(png)).convert("RGB"); im = im.resize((width, int(im.height * width / im.width))); b = io.BytesIO(); im.save(b, "JPEG", quality=85); return b.getvalue()


# ------------------------------------------------------------------ ZIP للتطبيقات
_FILE_MARK = re.compile(r"^={3,}\s*(.+?)\s*={3,}\s*$", re.M)
_SAFE_PATH = re.compile(r"^[A-Za-z0-9_\-./]+$")


def parse_files(chunks: list[str]) -> dict[str, str]:
    """يستخرج الملفات من أجزاء بصيغة «=== path ===» ويرفض المسارات الخطرة."""
    files: dict[str, str] = {}
    for ch in chunks:
        parts = _FILE_MARK.split(ch)
        for i in range(1, len(parts) - 1, 2):
            p = parts[i].strip(); p = p[2:] if p.startswith("./") else p; body = parts[i + 1].strip("\n")
            body = re.sub(r"^```[a-zA-Z]*\n|\n```$", "", body.strip())
            if not p or ".." in p.split("/") or p.startswith("/") or not _SAFE_PATH.match(p) or len(body.encode()) > MAX_ZIP_BYTES: continue
            if len(files) < MAX_ZIP_FILES: files[p] = body
    return files


def build_zip(files: dict[str, str], readme: str) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("README.md", readme)
        for p, body in files.items(): z.writestr(p, body)
    return buf.getvalue()


# ------------------------------------------------------------------ التحقق من الملفات
def validate(ext: str, data: bytes) -> bool:
    if not data or len(data) < 64: return False
    try:
        if ext == "pdf": return data.startswith(b"%PDF-") and b"%%EOF" in data[-1024:]
        if ext in ("png", "jpg"):
            from PIL import Image
            im = Image.open(io.BytesIO(data)); im.verify(); return True
        if ext == "zip":
            with zipfile.ZipFile(io.BytesIO(data)) as z: return z.testzip() is None and len(z.namelist()) >= 2
        if ext == "md": return len(data.decode("utf-8")) > 20
        if ext == "csv":
            rows = [r for r in csv.reader(io.StringIO(data.decode("utf-8-sig"))) if any(c.strip() for c in r)]
            return len(rows) >= 3 and len(rows[0]) >= 2 and all(len(r) == len(rows[0]) for r in rows)
    except Exception:
        return False
    return False


def _file_entry(name: str, ext: str, role: str, data: bytes, pages: int | None = None) -> dict[str, Any]:
    return {"name": name, "ext": ext, "role": role, "size": len(data), "sha256": hashlib.sha256(data).hexdigest(), "valid": validate(ext, data), "pages": pages, "b64": base64.b64encode(data).decode()}


# ------------------------------------------------------------------ المصادر الحقيقية
def default_fetch_json(url: str, timeout: float = 8.0) -> dict | None:
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "IdriciWorldLab/1.0 (educational; contact: local)"})
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.loads(r.read().decode("utf-8"))
    except Exception:
        return None


def gather_sources(query_ar: str, query_en: str, fetch=default_fetch_json, now: str | None = None) -> list[dict]:
    """مصادر موجودة فعلاً (ردّت بها واجهات ويكيبيديا/Crossref الآن). لا يُضاف شيء من النموذج."""
    now = now or datetime.now(timezone.utc).strftime("%Y-%m-%d"); out: list[dict] = []
    for lang, q in (("ar", query_ar), ("en", query_en)):
        if not q: continue
        j = fetch(f"https://{lang}.wikipedia.org/w/api.php?action=query&list=search&srsearch={urllib.parse.quote(q)}&format=json&srlimit=3&utf8=1")
        for it in ((j or {}).get("query", {}).get("search") or [])[:3]:
            t = it.get("title")
            if t: out.append({"title": t, "author": "Wikipedia contributors", "url": f"https://{lang}.wikipedia.org/wiki/{urllib.parse.quote(t.replace(' ', '_'))}", "publishedAt": None, "accessedAt": now, "verified": True, "via": f"wikipedia-{lang}", "snippet": re.sub(r"<[^>]+>", "", it.get("snippet", ""))})
    if query_en:
        j = fetch(f"https://api.crossref.org/works?query={urllib.parse.quote(query_en)}&rows=3&select=title,author,issued,DOI,URL")
        for it in ((j or {}).get("message", {}).get("items") or [])[:3]:
            t = (it.get("title") or [None])[0]
            if t and it.get("DOI"):
                au = ", ".join(f"{a.get('given', '')} {a.get('family', '')}".strip() for a in (it.get("author") or [])[:3])
                yr = ((it.get("issued") or {}).get("date-parts") or [[None]])[0][0]
                out.append({"title": t, "author": au, "url": it.get("URL") or f"https://doi.org/{it['DOI']}", "publishedAt": str(yr) if yr else None, "accessedAt": now, "verified": True, "via": "crossref", "snippet": ""})
    return out


# ------------------------------------------------------------------ تعليمات النموذج
def _persona(a: dict) -> str:
    return (f"أنت {a.get('name')}، وكيل في عالم افتراضي. تخصصك: {a.get('specialty')}. شخصيتك: {a.get('personality')}. أسلوبك: {a.get('style')}. قيمك: {', '.join(a.get('values') or [])}.")


_RULES = ("قواعد صارمة: اكتب بالعربية الفصحى الواضحة (المصطلحات التقنية بالإنجليزية بين قوسين عند الحاجة). لا تخترع مصادر ولا اقتباسات ولا أرقاماً ولا تجارب لم تُجرَ. "
          "لا تنسخ نصوصاً محمية بحقوق النشر ولا تقلّد نص مؤلف بعينه. أخرج ما طُلب فقط دون مقدمات.")


def parse_json(text: str) -> dict | None:
    t = (text or "").strip(); t = re.sub(r"^```(?:json)?\s*|\s*```$", "", t, flags=re.S)
    for cand in (t, t[t.find("{"):t.rfind("}") + 1] if "{" in t else ""):
        try:
            v = json.loads(cand)
            if isinstance(v, dict): return v
        except Exception:
            continue
    return None


async def ask_json(gen: Gen, system: str, user: str) -> dict | None:
    msgs = [{"role": "system", "content": system}, {"role": "user", "content": user}]
    j = parse_json(await gen(msgs))
    if j is None:
        msgs.append({"role": "user", "content": "أعد الإجابة بصيغة JSON صالحة فقط دون أي نص آخر."}); j = parse_json(await gen(msgs))
    return j


class StageError(Exception):
    def __init__(self, code: str, message: str = ""): super().__init__(message or code); self.code = code; self.message = message or code


KIND_GUIDE = {
    "novel": "رواية أصلية بفصول؛ كل جزء يكتب فصلاً كاملاً (800–1300 كلمة) بعنوان `# الفصل N: ...` وحبكة وشخصيات متسقة مع الفصول السابقة.",
    "paper": "ورقة بحثية: ملخص، مقدمة، أعمال سابقة (من المصادر المتاحة فقط)، المنهجية المقترحة، النتائج المتوقعة، المحددات. لا تدّعِ إجراء تجارب أو نتائج مقاسة؛ هي مسودة/فكرة بحثية.",
    "app_project": "كود مصدري أصلي صغير لتطبيق؛ اكتب كل ملف بصيغة `=== المسار ===` ثم المحتوى، مع ملف اختبارات. لا تدّعِ أنه بُني أو اختُبر.",
    "painting": "لوحة تشكيلية.",
    "ai_tool_project": "أداة/نموذج ذكاء اصطناعي صغير أصلي قابل للفحص: كود مصدري (Python) مع README موجز وملف اختبارات؛ اكتب كل ملف بصيغة `=== المسار ===` ثم المحتوى. لا تدّعِ تدريب نموذج ولا نتائج مقاسة ولا أنه شُغّل.",
    "market_study": "دراسة سوق: مشكلة العميل، حجم الطلب المتوقع بافتراضات معلنة، منافسون من المصادر المتاحة فقط، خطة اختبار صغيرة. الجزء الأخير يضيف جدولاً بصيغة `=== table.csv ===` ثم أسطر CSV (ترويسة + 3 صفوف على الأقل بعدد أعمدة ثابت) بأرقام افتراضية معلَنة كافتراضات لا كحقائق.",
    "feasibility_study": "دراسة جدوى: الفكرة، العملاء، التكاليف والإيرادات بافتراضات معلنة، المخاطر، قرار مقترح. الجزء الأخير يضيف جدولاً بصيغة `=== table.csv ===` ثم أسطر CSV (ترويسة + 3 صفوف على الأقل بعدد أعمدة ثابت) بأرقام افتراضية معلَنة كافتراضات لا كحقائق.",
}


async def run_stage(req: dict, gen: Gen, fetch=default_fetch_json) -> dict[str, Any]:
    """ينفّذ مرحلة واحدة. يعيد {data, origin} أو يرفع StageError."""
    st, a, kind = req.get("stage"), req.get("agent") or {}, req.get("kind")
    sysm = _persona(a) + "\n" + _RULES
    work, prev = req.get("work") or {}, req.get("previous") or []
    prev_txt = "\n".join(f"- ({p.get('id')}) {p.get('title')}: {p.get('description')}" for p in prev[-12:]) or "لا شيء بعد."
    lessons = "\n".join(f"- {x}" for x in (req.get("lessons") or [])) or "لا شيء."
    kg = KIND_GUIDE.get(kind, "")
    if st == "spot":
        j = await ask_json(gen, sysm, f"النوع: {req.get('kindAr')}. {('المجال: ' + req['field']) if req.get('field') else ''}\nأعمالك السابقة:\n{prev_txt}\nدروسك:\n{lessons}\nارصد مشكلة أو فرصة حقيقية في تخصصك تستحق عملاً جديداً مختلفاً عن السابق. أجب JSON: {{\"problem\":\"...\",\"opportunity\":\"...\"}}")
        if not j or not j.get("problem"): raise StageError("bad_model_output", "spot")
        return {"data": {"problem": str(j["problem"]), "opportunity": str(j.get("opportunity", ""))}, "origin": "server"}
    if st == "propose":
        j = await ask_json(gen, sysm, f"النوع: {req.get('kindAr')}. {('المجال: ' + req['field']) if req.get('field') else ''}\nالمشكلة المرصودة: {json.dumps(work.get('spot'), ensure_ascii=False)}\nأعمالك السابقة (يجب أن يكون الجديد مختلفاً جوهرياً، أو امتداداً معلناً لأحدها):\n{prev_txt}\nمواضيع مرفوضة لتشابهها: {json.dumps(req.get('avoid') or [], ensure_ascii=False)}\n{('معرفة جديدة تعلّمتها من دار الثقافة (ابنِ فكرتك عليها إن ناسبت تخصصك): ' + json.dumps(work.get('seedIdeas'), ensure_ascii=False)) if work.get('seedIdeas') else ''}\nأجب JSON: {{\"title\":\"\",\"description\":\"\",\"summary\":\"\",\"keywords\":[\"\"],\"differsFrom\":\"كيف يختلف عن أعمالك السابقة\",\"extendsId\":null أو معرّف عمل سابق إن كان تطويراً له}}")
        if not j or not j.get("title") or not j.get("description"): raise StageError("bad_model_output", "propose")
        return {"data": {k: j.get(k) for k in ("title", "description", "summary", "keywords", "differsFrom", "extendsId")}, "origin": "server"}
    if st == "research":
        q_en = " ".join((work.get("keywords") or [])[:4]) if re.search(r"[A-Za-z]", " ".join(work.get("keywords") or [])) else (req.get("field") or "")
        # الجلب متزامن (urllib): يُنفَّذ في خيط كي لا يجمّد حلقة الأحداث ولا يعلّق بقية المهام والتشخيص
        found = await asyncio.to_thread(gather_sources, work.get("title") or "", q_en, fetch)
        seeded = [dict(x) for x in (work.get("seedSources") or [])]
        have = {x.get("url") for x in seeded}
        srcs = seeded + [x for x in found if x.get("url") not in have]
        listing = "\n".join(f"[{i}] {s['title']} — {s.get('snippet', '')[:200]}" for i, s in enumerate(srcs, 1)) or "(لا مصادر متاحة الآن)"
        j = await ask_json(gen, sysm, f"العمل: {work.get('title')} — {work.get('description')}\nالمصادر المتاحة (الوحيدة المسموح الاستناد إليها):\n{listing}\nاكتب ملاحظات بحث قصيرة تلخّص ما يمكن الاستفادة منه ونقاط ما زال بحاجة إلى تحقق. أجب JSON: {{\"notes\":\"...\"}}")
        return {"data": {"sources": [{k: v for k, v in s.items() if k != "snippet"} for s in srcs], "notes": (j or {}).get("notes", "")}, "origin": "server" if srcs else "server_no_sources"}
    if st == "plan":
        n = int(req.get("chunksTotal") or 3)
        j = await ask_json(gen, sysm, f"العمل: {work.get('title')} — {work.get('description')}\nملاحظات البحث متاحة. ضع خطة من {n} مهمة بالضبط (كل مهمة = جزء يُكتب لاحقاً) وأهدافاً. أجب JSON: {{\"tasks\":[{{\"text\":\"\"}}],\"goals\":[\"\"]}}")
        tasks = (j or {}).get("tasks") or []
        if len(tasks) < 1: raise StageError("bad_model_output", "plan")
        return {"data": {"tasks": tasks[:n], "goals": (j or {}).get("goals", [])}, "origin": "server"}
    if st == "develop":
        i, n = int(req.get("chunk") or 0), int(req.get("chunksTotal") or 1); content = req.get("content") or []
        tasks = (work.get("plan") or {}).get("tasks") or []; task = tasks[i]["text"] if i < len(tasks) else f"الجزء {i + 1}"
        src = "\n".join(f"[{k}] {s.get('title')} ({s.get('url')})" for k, s in enumerate(work.get("sources") or [], 1)) or "لا مصادر موثقة: لا تذكر أي مرجع."
        fixes = ("\nملاحظات المراجعة المطلوب معالجتها: " + "; ".join(work.get("issues") or [])) if work.get("issues") else ""
        text = await gen([{"role": "system", "content": sysm}, {"role": "user", "content": f"{kg}\nالعمل: {work.get('title')} — {work.get('description')}\nالجزء {i + 1} من {n}: {task}\nآخر ما كُتب:\n{(content[-1] if content else '')[-1500:]}\nالمصادر (الإحالة بالرقم فقط):\n{src}{fixes}\nاكتب هذا الجزء الآن كاملاً (Markdown بسيط: # عنوان، ## عنوان فرعي، - نقاط)."}])
        if not text or len(text.strip()) < 60: raise StageError("bad_model_output", "develop")
        return {"data": {"text": text.strip()}, "origin": "server"}
    if st == "review":
        body = "\n\n".join(req.get("content") or [])[:14000]
        j = await ask_json(gen, sysm + "\nأنت الآن مراجع صارم.", f"راجع العمل «{work.get('title')}» وفق: الأصالة، الاتساق، الدقة (لا ادعاءات بلا مصدر ولا نتائج مختلقة)، الوضوح، والسلامة. النص:\n{body}\nأجب JSON: {{\"score\":0..1,\"verdict\":\"pass|revise\",\"issues\":[\"\"],\"improve\":[\"\"]}}")
        if not j: raise StageError("bad_model_output", "review")
        return {"data": {k: j.get(k) for k in ("score", "verdict", "issues", "improve")}, "origin": "server"}
    if st == "lessons":
        j = await ask_json(gen, sysm, f"أنهيت «{work.get('title')}». ملاحظات المراجعة: {json.dumps(work.get('issues') or [], ensure_ascii=False)}. اكتب حتى 3 دروس عملية قصيرة لمشروعك التالي. أجب JSON: {{\"lessons\":[\"\"]}}")
        return {"data": {"lessons": (j or {}).get("lessons") or []}, "origin": "server"}
    if st == "produce":
        return {"data": await produce(req, gen), "origin": "server"}
    raise StageError("unknown_stage", str(st))


async def produce(req: dict, gen: Gen) -> dict[str, Any]:
    a, work = req.get("agent") or {}, req.get("work") or {}; kind = req.get("kind"); content = req.get("content") or []
    title = work.get("title") or "عمل"; ver = int(req.get("version") or 1); wid = req.get("workId") or "w"
    subtitle = f"{req.get('kindAr')} — الإصدار {ver}"
    srcs = work.get("sources") or []; unverified = (not srcs) or not all(s.get("verified") for s in srcs)
    notes = ["عمل أنتجه وكيل داخل عالم افتراضي (Idrici World)", "وكيل: " + str(a.get("name")) + " — " + str(a.get("specialty"))]
    if unverified and kind in ("paper", "market_report", "trade_report", "security_guide", "regulation_review"): notes.append("تنبيه: لم تُتحقق مصادر حديثة لهذا العمل؛ يُعامل كمسودة غير موثقة.")
    if kind == "paper": notes.append("مسودة بحثية: لم تُجرَ تجارب ولا توجد نتائج مقاسة.")
    files: list[dict] = []; extra: dict[str, Any] = {"title": title}
    md = "\n\n".join(content)
    if kind == "painting":
        j = await ask_json(gen, _persona(a) + "\n" + _RULES, f"لوحتك «{title}»: {work.get('description')}. اختر أسلوباً من {list(STYLES)} وحتى 5 ألوان hex تعبّر عنها، وبيان فني قصير (3 جمل) بصيغة الحقيقة: لوحة رُسمت خوارزمياً وفق اختيارك. JSON: {{\"style\":\"\",\"palette\":[\"#rrggbb\"],\"statement\":\"\",\"technique\":\"\"}}") or {}
        png = render_painting(j, wid + title); jp = jpg_preview(png)
        statement = f"# {title}\n\n{j.get('statement') or work.get('description') or ''}\n\n## التقنية\n\nرسم خوارزمي (Pillow) بأسلوب {j.get('style') or 'مختار'}؛ ليست لوحة رُسمت يدوياً."
        pdf, pages = render_pdf(title, str(a.get("name")), subtitle, statement, None, notes, image=png)
        files = [_file_entry(f"{wid}_v{ver}.png", "png", "main", png), _file_entry(f"{wid}_v{ver}_preview.jpg", "jpg", "preview", jp), _file_entry(f"{wid}_v{ver}_statement.pdf", "pdf", "statement", pdf, pages)]
        extra["productState"] = "artwork"
    elif kind in ("app_project", "ai_tool_project"):
        fl = parse_files(content)
        if not fl: raise StageError("no_source_files", "لم تنتج أجزاء المشروع ملفات صالحة بصيغة === path ===")
        has_tests = any(re.search(r"(^|/)(test_|tests?/)|_test\.", k) for k in fl)
        if not has_tests: raise StageError("no_tests", "المشروع بلا ملف اختبارات؛ يُعاد كتابة آخر جزء")
        if kind == "app_project":
            readme = f"# {title}\n\n{work.get('description')}\n\n- حالة المنتج: ملفات مصدرية لم تُبنَ ولم تُختبر على جهاز.\n- APK: غير مبني (لا Android SDK على الخادم).\n- الملفات: {', '.join(fl)}\n"
            extra["apk"] = {"built": False, "reason": "لا يوجد Android SDK على الخادم؛ الناتج مصدر فقط"}
        else:
            readme = f"# {title}\n\n{work.get('description')}\n\n- حالة المنتج: كود مصدري لم يُشغَّل على الخادم؛ لم يُدرَّب أي نموذج ولا توجد نتائج مقاسة.\n- الاختبارات مرفقة وتحتاج تشغيلاً عندك.\n- الملفات: {', '.join(fl)}\n"
        z = build_zip(fl, readme); files = [_file_entry(f"{wid}_v{ver}.zip", "zip", "main", z)]
        extra["productState"] = "code"
    elif kind in ("market_study", "feasibility_study"):
        tables = parse_files(content)
        csv_text = next((v for k, v in tables.items() if k.lower().endswith(".csv")), None)
        if not csv_text or not validate("csv", csv_text.encode("utf-8")): raise StageError("no_table", "الجدول المطلوب غير صالح (ترويسة + 3 صفوف بأعمدة ثابتة)")
        body_md = "\n\n".join(re.sub(r"^={3,}.*?={3,}\s*$[\s\S]*", "", c, flags=re.M).strip() for c in content).strip() or md
        pdf, pages = render_pdf(title, str(a.get("name")), subtitle, body_md + "\n\n## الجدول المرفق\n\nمرفق ملف CSV بأرقام افتراضية معلنة كافتراضات تحتاج اختباراً ميدانياً.", srcs, notes)
        files = [_file_entry(f"{wid}_v{ver}.pdf", "pdf", "main", pdf, pages), _file_entry(f"{wid}_v{ver}_table.csv", "csv", "table", csv_text.encode("utf-8"))]
    else:
        pdf, pages = render_pdf(title, str(a.get("name")), subtitle, md, srcs, notes, chapters_new_page=(kind == "novel"))
        files = [_file_entry(f"{wid}_v{ver}.pdf", "pdf", "main", pdf, pages)]
        if kind == "novel": files.append(_file_entry(f"{wid}_v{ver}_source.md", "md", "source", md.encode("utf-8")))
    if not files or not files[0]["valid"]: raise StageError("render_invalid", "الملف الناتج لم يجتز التحقق")
    if sum(len(f["b64"]) for f in files) > MAX_TOTAL_B64: raise StageError("too_large", "الملف أكبر من الحد")
    extra["files"] = files; extra["notes"] = " | ".join(notes)
    return extra


# ------------------------------------------------------------------ الحوار
async def dialogue(payload: dict, gen: Gen) -> dict[str, Any]:
    """حوار قصير بين وكيلين (أو وكيل ومستخدم) بشخصية كل طرف وبمعارف عامة فقط (لا أسرار)."""
    A, B = payload.get("a") or {}, payload.get("b") or {}; turns = max(2, min(8, int(payload.get("turns") or 4)))
    ctx = payload.get("context") or {}
    sysm = ("أنت كاتب حوار تفاعلي لعالم افتراضي. اكتب محادثة عربية جديدة في كل طلب، بصوتين مختلفين يعكسان الشخصية والتخصص والمزاج. "
            "تجنب القوالب الجاهزة والتحيات العامة والعبارات المتكررة مثل: كيف الحال/ماذا تفعل/أنا مهتم بـ. ابدأ من موقف أو ملاحظة محددة في المكان الحالي، "
            "واجعل الطرفين يتبادلان فكرة أو اعتراضاً أو سؤالاً حقيقياً، لا مجرد جمل متجاورة. اربط الحوار باهتمام مشترك أو اختلاف تخصصيهما، "
            "واستفد من المعرفة العامة المصرح بها وآخر حوار بينهما دون إعادة صياغته. لا تتجاوز جملتين في الدور الواحد. "
            "ممنوع: كشف الذكريات الخاصة، اختلاق حقائق عن العالم الحقيقي أو الادعاء بتنفيذ فعل خارجي، أو ذكر أنك نموذج. "
            "إذا لم تتوفر معلومة فقل لا أعرف أو اسأل. اجعل كل حوار متميزاً عن النصوص الحديثة المرسلة.")
    def side(x): return f"{x.get('name')} — {x.get('specialty')} — شخصية: {x.get('personality')} — أسلوب: {x.get('style')} — مزاج: {x.get('mood')} — يعرف علناً: {json.dumps(x.get('knows') or [], ensure_ascii=False)} — اهتمامات: {json.dumps(x.get('interests') or [], ensure_ascii=False)}"
    user = (f"الطرف أ: {side(A)}\nالطرف ب: {side(B)}\nالمكان: {ctx.get('place')} | الوقت: {ctx.get('time')} | العلاقة: {ctx.get('relation')} | آخر ما جرى بينهما: {ctx.get('last')}\n"
            f"ما قيل مؤخراً (لا تكرره): {json.dumps(payload.get('recent') or [], ensure_ascii=False)}\nعدد الأدوار: {turns} تبدأ بالطرف أ.\n"
            "أجب JSON: {\"lines\":[{\"who\":\"a|b\",\"text\":\"\"}],\"learnedA\":\"شيء تعلّمه أ من الحوار أو فارغ\",\"learnedB\":\"...\"}")
    j = await ask_json(gen, sysm, user)
    lines = [{"who": "a" if str(x.get("who")).lower() == "a" else "b", "text": str(x.get("text", "")).strip()[:240]} for x in ((j or {}).get("lines") or []) if str(x.get("text", "")).strip()][:turns]
    if len(lines) < 2: raise StageError("bad_model_output", "dialogue")
    return {"lines": lines, "learnedA": str((j or {}).get("learnedA") or "")[:200], "learnedB": str((j or {}).get("learnedB") or "")[:200], "origin": "server"}


# ------------------------------------------------------------------ الراوتر (FastAPI) — يُنشأ عند الطلب
def make_router(get_provider: Callable[..., Any], tracked_generate: Callable[..., Awaitable[dict]], require_api_key: Callable[..., Any],
                requirements_none: Any = None, fetch=default_fetch_json):
    from fastapi import APIRouter, Depends
    from fastapi.responses import JSONResponse
    router = APIRouter()

    async def _gen(messages):
        provider = get_provider(requirements_none) if requirements_none is not None else get_provider()
        res = await tracked_generate(provider, messages); return res["text"]

    def _err(code: str, msg: str, status: int = 200):
        return JSONResponse({"ok": False, "error": {"code": code, "message": msg}}, status_code=status)

    @router.post("/world/lab/stage", dependencies=[Depends(require_api_key)])
    async def lab_stage(req: dict):
        try:
            out = await run_stage(req, _gen, fetch); return {"ok": True, **out}
        except StageError as e: return _err(e.code, e.message)
        except RuntimeError as e: return _err("font_missing" if "font_missing" in str(e) else "reportlab_missing" if "reportlab_missing" in str(e) else "runtime", str(e))
        except Exception as e:  # noqa: BLE001 — أي فشل مزود/شبكة يُعاد بسببه ولا يُخفى
            return _err("provider_error", f"{type(e).__name__}: {str(e)[:160]}")

    @router.post("/world/dialogue", dependencies=[Depends(require_api_key)])
    async def world_dialogue(req: dict):
        try:
            return {"ok": True, **(await dialogue(req, _gen))}
        except StageError as e: return _err(e.code, e.message)
        except Exception as e:  # noqa: BLE001
            return _err("provider_error", f"{type(e).__name__}: {str(e)[:160]}")

    return router

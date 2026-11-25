"""مكتبة الأساليب (C3): بحث موثَّق، شرح متعدد اللغات، امتحانات وتصحيح.

مبادئ هذا الملف (وهي ما يُفحص في الاختبارات):

1. **لا نتائج وهمية.** البحث يجري فقط عبر واجهات عامة مجانية بلا مفتاح
   (ويكيبيديا، arXiv، Crossref) بطلبات HTTP حقيقية عبر ``urllib`` (النمط نفسه
   المستخدم في المحوّلات الموجودة). إن لم يُرجع أي مصدر نصاً صالحاً فالنتيجة
   «فشل» ولا يُستدعى النموذج لاختلاق معرفة من لا شيء.
2. **التحقق محدود وصريح.** «التحقق» هنا يعني: المصدر وصل فعلاً، ونصّه يذكر اسم
   الأسلوب، وله رابط وتاريخ جلب، وكل قسم مولَّد يستشهد بمصدر موجود فعلاً من
   المصادر المجلوبة. هذا **لا** يثبت صحة المعلومة علمياً؛ وتُعرَض الحالة
   «جاهز» فقط عند توافر مصدرين نصيين مستقلين على الأقل.
3. **لا محرك جديد للنماذج.** التوليد يمرّ عبر المزوّد الموجود
   (``ModelProvider.generate``)؛ كل الدوال تستقبل المزوّد والجالب كمعاملين
   فتُختبر بلا شبكة.
4. **الإجابات النموذجية والتصحيح** تُتحقق شكلاً وأرقاماً على الخادم: لا نثق
   بمجموع العلامات الذي يعيده النموذج بل نعيد حسابه.
5. الأسئلة المولَّدة **لا تُنسب** إلى أي امتحان رسمي أبداً.
"""

from __future__ import annotations

import asyncio
import json
import random
import re
import socket
import xml.etree.ElementTree as ET
from dataclasses import dataclass, field
from datetime import datetime, timezone
from typing import Any, Callable
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlencode
from urllib.request import Request, urlopen

LANGS = ("ar", "fr", "en")
LANG_NAMES = {"ar": "Arabic", "fr": "French", "en": "English"}

# المستويات الستة (1..6) بالترتيب المطلوب.
LEVELS = {
    1: "foundation",
    2: "undergraduate",
    3: "master",
    4: "advanced",
    5: "doctoral",
    6: "specialized_research",
}

MAX_NAME_CHARS = 80
MAX_SOURCE_CHARS = 6000
MAX_TOTAL_SOURCE_CHARS = 18000
MIN_TEXT_CHARS = 200
HTTP_TIMEOUT = 15

# عبارة ثابتة تُعرض مع كل امتحان.
EXAM_DISCLAIMER = {
    "ar": "أسئلة مولَّدة آليًا بمستوى محاكٍ؛ لا تُنسب إلى أي امتحان أو مسابقة رسمية.",
    "fr": "Questions générées automatiquement à un niveau simulé ; "
          "elles ne sont attribuées à aucun examen ou concours officiel.",
    "en": "Automatically generated questions at a simulated level; "
          "not attributed to any official exam or competition.",
}


class MethodLibraryError(Exception):
    """خطأ مكتبة الأساليب؛ ``code`` ثابت يقرؤه التطبيق."""

    def __init__(self, code: str, message: str = "") -> None:
        super().__init__(message or code)
        self.code = code


class OfflineError(MethodLibraryError):
    """لا اتصال بالإنترنت (تعذر الوصول إلى أي مصدر)."""

    def __init__(self, message: str = "no connectivity") -> None:
        super().__init__("offline", message)


def now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


# ---------------------------------------------------------------- الأسماء

_CONTROL = re.compile(r"[\u0000-\u001F\u007F]")


def normalize_method_name(raw: str) -> str:
    """ينظّف اسم الأسلوب أو يرفضه (يرمي MethodLibraryError('bad_name'))."""
    name = _CONTROL.sub(" ", raw or "")
    name = re.sub(r"\s+", " ", name).strip()
    if len(name) < 2 or len(name) > MAX_NAME_CHARS:
        raise MethodLibraryError("bad_name", "اسم الأسلوب بين 2 و80 حرفاً")
    if not re.search(r"[^\W_]", name, re.UNICODE):
        raise MethodLibraryError("bad_name", "اسم الأسلوب بلا أحرف")
    return name


def name_tokens(name: str) -> list[str]:
    """رموز مقارنة الاسم: «K-means» تصبح kmeans و k و means."""
    low = name.lower()
    words = [w for w in re.split(r"[^\w]+", low, flags=re.UNICODE) if w]
    joined = "".join(words)
    out = [joined] if joined else []
    out += [w for w in words if len(w) >= 3 or w.isdigit()]
    return list(dict.fromkeys(out))


def mentions_name(name: str, text: str) -> bool:
    """هل يذكر ``text`` الأسلوب؟ (مطابقة بعد إزالة الفواصل والشرطات)."""
    squashed = re.sub(r"[^\w]+", "", text.lower(), flags=re.UNICODE)
    full = re.sub(r"[^\w]+", "", name.lower(), flags=re.UNICODE)
    if full and full in squashed:
        return True
    toks = [t for t in name_tokens(name)[1:]]
    return bool(toks) and all(t in text.lower() for t in toks)


# ---------------------------------------------------------------- المصادر

@dataclass
class SourceDoc:
    """مصدر مجلوب فعلياً (قبل التحقق)."""
    provider: str            # wikipedia | arxiv | crossref
    title: str
    url: str
    text: str                # نص المقال/الملخص (قد يكون فارغاً لـ Crossref)
    retrieved_at: str
    published: str = ""
    doi: str = ""
    venue: str = ""          # اسم المجلة/الناشر (Crossref)
    id: str = ""             # يُسنده التحقق: S1, S2, ...

    def to_public(self, verified: bool, reason: str = "") -> dict[str, Any]:
        return {
            "id": self.id, "provider": self.provider, "title": self.title,
            "url": self.url, "published": self.published, "doi": self.doi,
            "retrieved_at": self.retrieved_at, "text_chars": len(self.text),
            "venue": self.venue, "verified": verified, "reason": reason,
        }


HttpGet = Callable[[str, float], str]


def default_http_get(url: str, timeout: float = HTTP_TIMEOUT) -> str:
    """طلب GET حقيقي. يميّز انقطاع الاتصال (OfflineError) عن خطأ المصدر."""
    request = Request(url, headers={
        "User-Agent": "IdriciAI/0.3 (method-library; educational)",
        "Accept": "application/json, application/atom+xml, text/plain",
    })
    try:
        with urlopen(request, timeout=timeout) as response:  # noqa: S310
            return response.read().decode("utf-8", errors="replace")
    except HTTPError as exc:
        raise MethodLibraryError("source_http", f"HTTP {exc.code}") from exc
    except (URLError, socket.timeout, TimeoutError, OSError) as exc:
        raise OfflineError(str(exc)) from exc


class SourceFetcher:
    """يجلب مصادر حقيقية من ثلاث واجهات عامة. ``http_get`` قابل للحقن."""

    def __init__(self, http_get: HttpGet | None = None) -> None:
        self._get = http_get or default_http_get

    # -- ويكيبيديا: أفضل نتيجة بحث ثم نصها الكامل
    def wikipedia(self, name: str) -> list[SourceDoc]:
        search = self._get("https://en.wikipedia.org/w/api.php?" + urlencode({
            "action": "query", "list": "search", "srsearch": name,
            "srlimit": 3, "format": "json"}), HTTP_TIMEOUT)
        hits = json.loads(search).get("query", {}).get("search", [])
        docs: list[SourceDoc] = []
        for hit in hits:
            title = hit.get("title", "")
            if not title or not mentions_name(name, title + " " + _strip_tags(hit.get("snippet", ""))):
                continue
            body = self._get("https://en.wikipedia.org/w/api.php?" + urlencode({
                "action": "query", "prop": "extracts", "explaintext": 1,
                "titles": title, "format": "json", "redirects": 1}), HTTP_TIMEOUT)
            pages = json.loads(body).get("query", {}).get("pages", {})
            for page in pages.values():
                text = (page.get("extract") or "").strip()
                if text:
                    docs.append(SourceDoc(
                        provider="wikipedia", title=title,
                        url="https://en.wikipedia.org/wiki/" + quote(title.replace(" ", "_")),
                        text=text[:MAX_SOURCE_CHARS], retrieved_at=now_iso()))
            if docs:
                break  # أول نتيجة ذات صلة تكفي من هذا المزود
        return docs

    # -- arXiv: ملخصات أوراق (Atom)
    def arxiv(self, name: str) -> list[SourceDoc]:
        xml_text = self._get("http://export.arxiv.org/api/query?" + urlencode({
            "search_query": f'all:"{name}"', "max_results": 3,
            "sortBy": "relevance"}), HTTP_TIMEOUT)
        ns = {"a": "http://www.w3.org/2005/Atom"}
        try:
            root = ET.fromstring(xml_text)
        except ET.ParseError as exc:
            raise MethodLibraryError("source_parse", "arXiv XML") from exc
        docs: list[SourceDoc] = []
        for entry in root.findall("a:entry", ns):
            title = " ".join((entry.findtext("a:title", "", ns) or "").split())
            summary = " ".join((entry.findtext("a:summary", "", ns) or "").split())
            link = (entry.findtext("a:id", "", ns) or "").strip()
            if title and summary and link:
                docs.append(SourceDoc(
                    provider="arxiv", title=title, url=link,
                    text=summary[:MAX_SOURCE_CHARS], retrieved_at=now_iso(),
                    published=(entry.findtext("a:published", "", ns) or "")[:10]))
        return docs

    # -- Crossref: مراجع ببليوغرافية (بيانات وصفية فقط، بلا نص)
    def crossref(self, name: str) -> list[SourceDoc]:
        body = self._get("https://api.crossref.org/works?" + urlencode({
            "query.bibliographic": name, "rows": 5,
            "select": "DOI,title,issued,container-title,URL"}), HTTP_TIMEOUT)
        items = json.loads(body).get("message", {}).get("items", [])
        docs: list[SourceDoc] = []
        for item in items:
            titles = item.get("title") or []
            doi = item.get("DOI") or ""
            if not titles or not doi:
                continue
            year = ""
            parts = (item.get("issued") or {}).get("date-parts") or [[]]
            if parts and parts[0]:
                year = str(parts[0][0])
            venue = (item.get("container-title") or [""])[0]
            docs.append(SourceDoc(
                provider="crossref", title=titles[0],
                url=item.get("URL") or f"https://doi.org/{doi}",
                text="", retrieved_at=now_iso(), published=year, doi=doi,
                venue=venue))
        return docs

    def fetch_all(self, name: str) -> tuple[list[SourceDoc], dict[str, str]]:
        """يجرّب المزودين الثلاثة؛ يعيد (المصادر، أخطاء كل مزود).

        يرمي OfflineError إن فشل الجميع بسبب انقطاع الاتصال.
        """
        docs: list[SourceDoc] = []
        errors: dict[str, str] = {}
        offline = 0
        for label, fn in (("wikipedia", self.wikipedia),
                          ("arxiv", self.arxiv),
                          ("crossref", self.crossref)):
            try:
                docs.extend(fn(name))
            except OfflineError as exc:
                offline += 1
                errors[label] = f"offline: {exc}"
            except (MethodLibraryError, ValueError, KeyError) as exc:
                errors[label] = f"{type(exc).__name__}: {exc}"
        if offline == 3:
            raise OfflineError("تعذر الوصول إلى أي مصدر")
        return docs, errors


def _strip_tags(text: str) -> str:
    return re.sub(r"<[^>]+>", "", text or "")


# ---------------------------------------------------------------- التحقق

def verify_sources(name: str, docs: list[SourceDoc]):
    """يتحقق من المصادر المجلوبة. يعيد (نصية_موثقة، مراجع، تقرير).

    * مصدر نصي: له نص بطول كافٍ، ويذكر اسم الأسلوب في عنوانه أو نصه.
    * مرجع ببليوغرافي (Crossref): يُقبل إن ذكر عنوانه الاسم.
    * ``level``: strong (مزودان نصيان مستقلان فأكثر) | single | none.
    """
    text_docs: list[SourceDoc] = []
    refs: list[SourceDoc] = []
    report: list[dict[str, Any]] = []
    for d in docs:
        if d.provider == "crossref":
            ok = mentions_name(name, d.title)
            if ok:
                d.id = f"R{len(refs) + 1}"
                refs.append(d)
            report.append(d.to_public(ok, "" if ok else "العنوان لا يذكر الأسلوب"))
            continue
        if len(d.text) < MIN_TEXT_CHARS:
            report.append(d.to_public(False, "نص قصير جداً"))
            continue
        if not (mentions_name(name, d.title) or mentions_name(name, d.text[:3000])):
            report.append(d.to_public(False, "المصدر لا يذكر الأسلوب"))
            continue
        d.id = f"S{len(text_docs) + 1}"
        text_docs.append(d)
        report.append(d.to_public(True))
    providers = {d.provider for d in text_docs}
    level = "strong" if len(providers) >= 2 else ("single" if text_docs else "none")
    return text_docs, refs, {"level": level, "text_sources": len(text_docs),
                             "providers": sorted(providers),
                             "references": len(refs), "sources": report}


# ---------------------------------------------------------------- JSON/لغة

def parse_json_object(text: str) -> dict[str, Any]:
    """يستخرج أول كائن JSON متوازن من نص النموذج أو يرمي bad_model_output."""
    if not isinstance(text, str):
        raise MethodLibraryError("bad_model_output", "ليس نصاً")
    cleaned = re.sub(r"```(?:json)?", "", text)
    start = cleaned.find("{")
    if start < 0:
        raise MethodLibraryError("bad_model_output", "لا كائن JSON")
    depth, in_str, esc = 0, False, False
    for i in range(start, len(cleaned)):
        ch = cleaned[i]
        if in_str:
            if esc:
                esc = False
            elif ch == "\\":
                esc = True
            elif ch == '"':
                in_str = False
            continue
        if ch == '"':
            in_str = True
        elif ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                try:
                    value = json.loads(cleaned[start:i + 1])
                except json.JSONDecodeError as exc:
                    raise MethodLibraryError("bad_model_output", str(exc)) from exc
                if isinstance(value, dict):
                    return value
                break
    raise MethodLibraryError("bad_model_output", "JSON غير مكتمل")


_FR_WORDS = {"le", "la", "les", "des", "est", "une", "un", "du", "de", "et",
             "pour", "dans", "que", "qui", "sur", "avec", "par", "au"}
_EN_WORDS = {"the", "is", "of", "and", "to", "in", "that", "for", "with",
             "are", "this", "by", "on", "as"}


def looks_like_language(text: str, lang: str) -> bool:
    """فحص تقريبي (ليس كشفاً دقيقاً) لكون النص بلغة الطلب."""
    letters = [c for c in text if c.isalpha()]
    if len(letters) < 40:
        return True  # نص قصير جداً: لا حكم
    arabic = sum(1 for c in letters if "\u0600" <= c <= "\u06ff")
    ratio = arabic / len(letters)
    if lang == "ar":
        return ratio >= 0.5
    if ratio > 0.1:
        return False
    words = re.findall(r"[a-zàâçéèêëîïôûùüÿœ']+", text.lower())
    if not words:
        return False
    fr = sum(1 for w in words if w in _FR_WORDS)
    en = sum(1 for w in words if w in _EN_WORDS)
    return fr >= en if lang == "fr" else en >= fr


# ---------------------------------------------------------------- الرسومات

def validate_diagram(raw: Any) -> dict[str, Any] | None:
    """يتحقق من مواصفة رسم يولّدها النموذج ويعيدها نظيفة أو None."""
    if not isinstance(raw, dict):
        return None
    kind = raw.get("type")
    title = str(raw.get("title", ""))[:120]
    if kind == "flow":
        nodes = [str(n)[:120] for n in raw.get("nodes", []) if str(n).strip()]
        if 2 <= len(nodes) <= 14:
            return {"type": "flow", "title": title, "nodes": nodes}
        return None
    if kind == "bars":
        labels = [str(x)[:40] for x in raw.get("labels", [])]
        try:
            values = [float(v) for v in raw.get("values", [])]
        except (TypeError, ValueError):
            return None
        if labels and len(labels) == len(values) <= 20:
            return {"type": "bars", "title": title, "labels": labels,
                    "values": values}
        return None
    if kind in ("scatter", "curve"):
        series_out = []
        for s in raw.get("series", [])[:6]:
            pts = []
            for p in (s or {}).get("points", [])[:200]:
                try:
                    pts.append([float(p[0]), float(p[1])])
                except (TypeError, ValueError, IndexError):
                    return None
            if pts:
                series_out.append({"name": str(s.get("name", ""))[:40],
                                   "points": pts})
        if series_out:
            return {"type": kind, "title": title,
                    "x_label": str(raw.get("x_label", ""))[:40],
                    "y_label": str(raw.get("y_label", ""))[:40],
                    "series": series_out}
    return None


# ---------------------------------------------------------------- استدعاء النموذج

async def _ask(provider: Any, system: str, user: str) -> str:
    result = await provider.generate(
        [{"role": "system", "content": system},
         {"role": "user", "content": user}])
    text = (result or {}).get("text", "")
    if not isinstance(text, str) or not text.strip():
        raise MethodLibraryError("provider_empty", "رد فارغ من المزوّد")
    return text


async def _ask_json(provider: Any, system: str, user: str) -> dict[str, Any]:
    """يطلب JSON ويعيد المحاولة مرة واحدة إن لم يُحلَّل."""
    try:
        return parse_json_object(await _ask(provider, system, user))
    except MethodLibraryError as exc:
        if exc.code != "bad_model_output":
            raise
    retry = user + "\n\nReturn ONLY one valid JSON object. No prose, no fences."
    return parse_json_object(await _ask(provider, system, retry))


# ---------------------------------------------------------------- البحث والتعلم

SECTION_KEYS = (
    "definition", "history", "motivation", "problem_solved", "steps",
    "equations", "applications", "advantages", "disadvantages",
    "comparisons", "key_terms", "pitfalls",
)
REQUIRED_KEYS = ("definition", "steps")
MAX_SECTION_CHARS = 3000
MAX_ITEMS = 12

_PACK_SYSTEM = (
    "You are a careful scientific research assistant. You will receive "
    "numbered SOURCES (S1, S2, ...). Build a knowledge pack about the named "
    "technique using ONLY facts stated in the sources. Never add facts that "
    "are not in the sources. Every section must list in \"cites\" the source "
    "ids that support it. If the sources do not cover a section, omit it. "
    "Write plain text; write mathematics in plain Unicode (no LaTeX). "
    "Return ONLY one JSON object."
)


def _clip(value: Any, limit: int) -> str:
    return str(value or "").strip()[:limit]


def validate_pack(raw: dict[str, Any], valid_ids: set[str]) -> dict[str, Any]:
    """يتحقق من حزمة المعرفة: يُسقط الأقسام بلا استشهاد صالح.

    يرمي ``unverifiable`` إن بقي أقل من 3 أقسام أو غاب أحد الأقسام الإلزامية.
    """
    sections: list[dict[str, Any]] = []
    dropped: list[str] = []
    for sec in raw.get("sections", []):
        if not isinstance(sec, dict):
            continue
        key = sec.get("key")
        if key not in SECTION_KEYS:
            continue
        cites = [c for c in sec.get("cites", []) if c in valid_ids]
        if not cites:
            dropped.append(str(key))
            continue
        items = [_clip(i, 400) for i in sec.get("items", [])[:MAX_ITEMS]
                 if str(i).strip()]
        equations = []
        for e in sec.get("equations", [])[:MAX_ITEMS]:
            if isinstance(e, dict) and str(e.get("expr", "")).strip():
                equations.append({"name": _clip(e.get("name"), 80),
                                  "expr": _clip(e.get("expr"), 300),
                                  "note": _clip(e.get("note"), 300)})
        diagrams = [d for d in (validate_diagram(x)
                                for x in sec.get("diagrams", [])[:3]) if d]
        text = _clip(sec.get("text"), MAX_SECTION_CHARS)
        if not (text or items or equations):
            continue
        sections.append({"key": key, "text": text, "items": items,
                         "equations": equations, "diagrams": diagrams,
                         "cites": cites})
    keys = {s["key"] for s in sections}
    if len(sections) < 3 or not all(k in keys for k in REQUIRED_KEYS):
        raise MethodLibraryError(
            "unverifiable",
            "أقسام قليلة أو بلا استشهاد صالح بالمصادر المجلوبة")
    return {"sections": sections, "dropped": dropped,
            "summary_ar": _clip(raw.get("summary_ar"), 600)}


async def research_method(name: str, *, fetcher: SourceFetcher,
                          provider: Any) -> dict[str, Any]:
    """يبحث ويتحقق ويركّب حزمة معرفة. لا يخترع شيئاً عند غياب المصادر.

    يرمي OfflineError عند انقطاع الاتصال (لا يُعدّ فشل بحث؛ يُؤجَّل).
    """
    name = normalize_method_name(name)
    docs, errors = await asyncio.to_thread(fetcher.fetch_all, name)
    text_docs, refs, verification = verify_sources(name, docs)
    verification["provider_errors"] = errors
    base = {"name": name, "retrieved_at": now_iso(),
            "verification": verification,
            "references": [r.to_public(True) for r in refs]}
    if not text_docs:
        return {**base, "status": "failed", "error": "no_sources",
                "sources": [], "pack": None}

    budget, blocks = MAX_TOTAL_SOURCE_CHARS, []
    for d in text_docs:
        chunk = d.text[:max(0, min(MAX_SOURCE_CHARS, budget))]
        budget -= len(chunk)
        if chunk:
            blocks.append(f"[{d.id}] ({d.provider}) {d.title}\n{chunk}")
    user = (
        f"TECHNIQUE: {name}\n\nSOURCES:\n" + "\n\n".join(blocks) +
        "\n\nReturn JSON: {\"summary_ar\": \"2-3 sentence Arabic summary\", "
        "\"sections\": [{\"key\": one of "
        f"{list(SECTION_KEYS)}, \"text\": str, \"items\": [str], "
        "\"equations\": [{\"name\": str, \"expr\": str, \"note\": str}], "
        "\"diagrams\": [{\"type\": \"flow|scatter|curve|bars\", ...}], "
        "\"cites\": [\"S1\"]}]}. Section \"steps\" lists the algorithm "
        "steps in order inside \"items\". Diagram specs: flow={nodes:[str]}, "
        "scatter/curve={series:[{name,points:[[x,y]]}],x_label,y_label}, "
        "bars={labels:[str],values:[num]}."
    )
    raw = await _ask_json(provider, _PACK_SYSTEM, user)
    ids = {d.id for d in text_docs}
    try:
        pack = validate_pack(raw, ids)
    except MethodLibraryError as exc:
        return {**base, "status": "failed", "error": exc.code,
                "sources": [d.to_public(True) for d in text_docs],
                "pack": None}
    status = "ready" if verification["level"] == "strong" else "learned"
    return {**base, "status": status, "error": None,
            "sources": [d.to_public(True) for d in text_docs], "pack": pack}


# ---------------------------------------------------------------- شرح

EXPLAIN_TOPICS = (
    ("definition_history", "definition and history"),
    ("motivation", "why the technique appeared"),
    ("problem_solved", "the problem it solves"),
    ("steps", "how it works, step by step"),
    ("equations", "equations (when needed)"),
    ("diagrams", "diagrams and charts"),
    ("examples", "worked applied examples"),
    ("uses", "uses and applications"),
    ("pros_cons", "advantages, disadvantages and comparison with other techniques"),
)

_EXPLAIN_SYSTEM = (
    "You are a university-level teacher. Explain the technique in the "
    "REQUESTED LANGUAGE only. Use the KNOWLEDGE PACK as the factual basis; "
    "set \"grounded\": true for content that follows the pack and false for "
    "anything you add from general knowledge. Write mathematics in plain "
    "Unicode, never LaTeX. Return ONLY one JSON object."
)


def _clean_explain_sections(raw: dict[str, Any]) -> list[dict[str, Any]]:
    out = []
    for sec in raw.get("sections", []):
        if not isinstance(sec, dict):
            continue
        body = _clip(sec.get("body"), 3500)
        if not body:
            continue
        out.append({
            "key": _clip(sec.get("key"), 40) or "section",
            "title": _clip(sec.get("title"), 120),
            "body": body,
            "equations": [{"name": _clip(e.get("name"), 80),
                           "expr": _clip(e.get("expr"), 300),
                           "note": _clip(e.get("note"), 300)}
                          for e in sec.get("equations", [])[:MAX_ITEMS]
                          if isinstance(e, dict) and str(e.get("expr", "")).strip()],
            "examples": [_clip(x, 1200) for x in sec.get("examples", [])[:5]
                         if str(x).strip()],
            "diagrams": [d for d in (validate_diagram(x)
                                     for x in sec.get("diagrams", [])[:3]) if d],
            "grounded": bool(sec.get("grounded", False)),
        })
    return out


async def explain_method(name: str, lang: str, pack: dict[str, Any], *,
                         provider: Any, focus: str | None = None) -> dict[str, Any]:
    """شرح بلغة محددة؛ ``focus`` يطلب «تعمّق أكثر» في نقطة بعينها."""
    if lang not in LANGS:
        raise MethodLibraryError("bad_lang", lang)
    name = normalize_method_name(name)
    if not isinstance(pack, dict) or not pack.get("sections"):
        raise MethodLibraryError("no_pack", "لا معرفة مكتسبة لهذا الأسلوب")
    pack_json = json.dumps(pack.get("sections"), ensure_ascii=False)[:14000]
    if focus:
        focus = _clip(focus, 200)
        task = (f"Deep-dive ONLY on this point: \"{focus}\". Give a longer "
                "explanation, more worked examples and (if useful) diagrams. "
                "Return {\"sections\": [{\"key\": \"deep_dive\", \"title\": str, "
                "\"body\": str, \"equations\": [], \"examples\": [str], "
                "\"diagrams\": [], \"grounded\": bool}]}.")
    else:
        topics = "; ".join(f"{k} = {d}" for k, d in EXPLAIN_TOPICS)
        task = ("Write one section per topic, in this order, each with the "
                f"given key: {topics}. Return {{\"sections\": [{{\"key\": str, "
                "\"title\": str, \"body\": str, \"equations\": [{\"name\": str, "
                "\"expr\": str, \"note\": str}], \"examples\": [str], "
                "\"diagrams\": [{\"type\": \"flow|scatter|curve|bars\", ...}], "
                "\"grounded\": bool}]}. Skip \"equations\" when none are needed. "
                "Diagram specs: flow={nodes:[str]}, scatter/curve="
                "{series:[{name,points:[[x,y]]}],x_label,y_label}, "
                "bars={labels:[str],values:[num]}.")
    user = (f"LANGUAGE: {LANG_NAMES[lang]}\nTECHNIQUE: {name}\n"
            f"KNOWLEDGE PACK: {pack_json}\n\n{task}")
    sections: list[dict[str, Any]] = []
    for attempt in range(2):
        raw = await _ask_json(provider, _EXPLAIN_SYSTEM, user)
        sections = _clean_explain_sections(raw)
        joined = " ".join(s["body"] for s in sections)
        if sections and looks_like_language(joined, lang):
            break
        user += (f"\n\nIMPORTANT: write every text field in "
                 f"{LANG_NAMES[lang]} only.")
        sections = []
    if not sections:
        raise MethodLibraryError("bad_model_output", "شرح غير صالح أو بلغة مختلفة")
    return {"name": name, "lang": lang, "focus": focus or "",
            "generated_at": now_iso(), "sections": sections}


# ---------------------------------------------------------------- الامتحانات

QUESTION_TYPES = ("theory", "analysis", "calculation", "proof",
                  "practical", "critique")

# مواصفات كل مستوى: عدد الأسئلة الأدنى والأنواع الإلزامية ووصف الصعوبة.
LEVEL_SPEC: dict[int, dict[str, Any]] = {
    1: {"min_q": 5, "types": ("theory", "calculation"),
        "desc": "foundation: definitions, intuition, short guided computations"},
    2: {"min_q": 5, "types": ("theory", "calculation", "practical"),
        "desc": "undergraduate: mechanisms, standard computations, small data cases"},
    3: {"min_q": 6, "types": ("theory", "analysis", "calculation", "practical"),
        "desc": "master: derivations of key formulas, complexity/convergence, "
                "result interpretation"},
    4: {"min_q": 6, "types": ("analysis", "calculation", "proof", "practical"),
        "desc": "advanced: rigorous analysis, proofs, failure modes, design choices"},
    5: {"min_q": 6, "types": ("analysis", "proof", "calculation", "practical", "critique"),
        "desc": "doctoral-competition simulation: deep theory, full mathematical "
                "derivations/proofs, multi-step computations, data/result analysis, "
                "critical comparison and proposing improvements"},
    6: {"min_q": 7, "types": QUESTION_TYPES,
        "desc": "specialized research: open research-grade problems, theoretical "
                "limits, critical literature-style comparison, proposing and "
                "justifying novel solutions"},
}

_EXAM_SYSTEM = (
    "You write rigorous academic exams. Write in the REQUESTED LANGUAGE only. "
    "Base every question on the KNOWLEDGE PACK. Write mathematics in plain "
    "Unicode, never LaTeX. NEVER claim the questions come from any real or "
    "official exam or competition. Each question needs a complete model "
    "answer and a grading rubric. Return ONLY one JSON object."
)


def _words(text: str) -> set[str]:
    return set(re.findall(r"\w+", text.lower(), flags=re.UNICODE))


def similarity(a: str, b: str) -> float:
    wa, wb = _words(a), _words(b)
    return len(wa & wb) / len(wa | wb) if wa and wb else 0.0


def validate_exam(raw: dict[str, Any], level: int, avoid: list[str],
                  lang: str) -> dict[str, Any]:
    """يتحقق من الامتحان: الأنواع، الإجابات النموذجية، عدم التكرار، العلامات."""
    spec = LEVEL_SPEC[level]
    questions: list[dict[str, Any]] = []
    for q in raw.get("questions", []):
        if not isinstance(q, dict):
            continue
        prompt = _clip(q.get("prompt"), 2500)
        model = _clip(q.get("model_answer"), 3500)
        qtype = q.get("type")
        if not prompt or not model or qtype not in QUESTION_TYPES:
            continue
        if any(similarity(prompt, old) >= 0.6 for old in avoid) or any(
                similarity(prompt, e["prompt"]) >= 0.7 for e in questions):
            continue
        try:
            points = float(q.get("points", 0))
        except (TypeError, ValueError):
            points = 0.0
        questions.append({
            "id": f"q{len(questions) + 1}", "type": qtype,
            "topic": _clip(q.get("topic"), 80), "prompt": prompt,
            "data": _clip(q.get("data"), 1500),
            "points": points if points > 0 else 10.0,
            "model_answer": model,
            "rubric": [_clip(r, 300) for r in q.get("rubric", [])[:8]
                       if str(r).strip()],
        })
    if len(questions) < spec["min_q"]:
        raise MethodLibraryError(
            "exam_invalid", "أسئلة صالحة أقل من المطلوب أو مكررة")
    present = {q["type"] for q in questions}
    missing = [t for t in spec["types"] if t not in present]
    if missing:
        raise MethodLibraryError("exam_invalid", "أنواع أسئلة ناقصة: " + ",".join(missing))
    # توحيد العلامات إلى 100
    total = sum(q["points"] for q in questions)
    for q in questions:
        q["points"] = round(q["points"] * 100.0 / total, 1)
    drift = round(100.0 - sum(q["points"] for q in questions), 1)
    questions[0]["points"] = round(questions[0]["points"] + drift, 1)
    return {"questions": questions}


async def generate_exam(name: str, lang: str, level: int, pack: dict[str, Any],
                        *, provider: Any, avoid: list[str] | None = None,
                        rng: random.Random | None = None) -> dict[str, Any]:
    if lang not in LANGS:
        raise MethodLibraryError("bad_lang", lang)
    if level not in LEVELS:
        raise MethodLibraryError("bad_level", str(level))
    name = normalize_method_name(name)
    if not isinstance(pack, dict) or not pack.get("sections"):
        raise MethodLibraryError("no_pack", "لا معرفة مكتسبة لهذا الأسلوب")
    avoid = [a for a in (avoid or []) if isinstance(a, str)][:60]
    rng = rng or random.Random()
    keys = [s["key"] for s in pack["sections"] if isinstance(s, dict) and "key" in s]
    angles = rng.sample(keys, k=min(3, len(keys))) if keys else []
    spec = LEVEL_SPEC[level]
    pack_json = json.dumps(pack.get("sections"), ensure_ascii=False)[:14000]
    avoid_block = ("\nDO NOT repeat or paraphrase these earlier questions:\n- "
                   + "\n- ".join(a[:200] for a in avoid[-15:])) if avoid else ""
    user = (
        f"LANGUAGE: {LANG_NAMES[lang]}\nTECHNIQUE: {name}\n"
        f"LEVEL {level}/6: {spec['desc']}\n"
        f"Required question types (at least one each): {list(spec['types'])}. "
        f"At least {spec['min_q']} questions. Emphasise these angles this "
        f"time for variety: {angles}.{avoid_block}\n"
        f"KNOWLEDGE PACK: {pack_json}\n\n"
        "Return {\"title\": str, \"questions\": [{\"type\": one of "
        f"{list(QUESTION_TYPES)}, \"topic\": str, \"prompt\": str, "
        "\"data\": \"numbers/tables when the question needs data\", "
        "\"points\": number, \"model_answer\": str (full worked solution), "
        "\"rubric\": [str]}]}. Include data-analysis items with concrete "
        "numbers, and for levels 4-6 proofs/derivations."
    )
    raw: dict[str, Any] = {}
    exam: dict[str, Any] | None = None
    last: MethodLibraryError | None = None
    for _ in range(2):
        raw = await _ask_json(provider, _EXAM_SYSTEM, user)
        try:
            exam = validate_exam(raw, level, avoid, lang)
        except MethodLibraryError as exc:
            last = exc
            user += "\n\nYour previous attempt was invalid (" + str(exc) + \
                "). Produce a complete, different exam."
            continue
        joined = " ".join(q["prompt"] for q in exam["questions"])
        if looks_like_language(joined, lang):
            break
        exam = None
        last = MethodLibraryError("exam_invalid", "لغة الأسئلة غير مطابقة")
        user += f"\n\nWrite every field in {LANG_NAMES[lang]} only."
    if exam is None:
        raise last or MethodLibraryError("exam_invalid", "تعذر توليد امتحان")
    return {"name": name, "lang": lang, "level": level,
            "level_key": LEVELS[level], "title": _clip(raw.get("title"), 160),
            "disclaimer": EXAM_DISCLAIMER[lang], "generated_at": now_iso(),
            "questions": exam["questions"]}


# ---------------------------------------------------------------- تصحيح

_GRADE_SYSTEM = (
    "You are a strict but fair examiner. Grade each answer against the model "
    "answer and rubric. Judge the reasoning steps, not only the final result. "
    "Explain each mistake. Write feedback in the REQUESTED LANGUAGE. "
    "Return ONLY one JSON object."
)


def outcome_for_percent(percent: float) -> str:
    """success ≥ 70 · partial ≥ 40 · failure غير ذلك (مفاتيح سجل التعلم)."""
    return "success" if percent >= 70 else ("partial" if percent >= 40 else "failure")


def validate_grading(raw: dict[str, Any], exam: dict[str, Any],
                     answers: dict[str, str]) -> dict[str, Any]:
    """يقصّ العلامات إلى [0, النهاية] ويعيد حساب المجموع بنفسه."""
    by_id = {g.get("id"): g for g in raw.get("grades", []) if isinstance(g, dict)}
    results, total, max_total = [], 0.0, 0.0
    weak: list[str] = []
    for q in exam["questions"]:
        points = float(q["points"])
        max_total += points
        answer = (answers.get(q["id"]) or "").strip()
        g = by_id.get(q["id"]) or {}
        if not answer:
            score, feedback, errors, reasoning = 0.0, "", [], 0
            skipped = True
        else:
            skipped = False
            try:
                score = float(g.get("score", 0))
            except (TypeError, ValueError):
                score = 0.0
            score = max(0.0, min(points, score))
            feedback = _clip(g.get("feedback"), 1500)
            errors = [_clip(e, 400) for e in g.get("errors", [])[:8]
                      if str(e).strip()]
            try:
                reasoning = int(max(0, min(5, float(g.get("reasoning", 0)))))
            except (TypeError, ValueError):
                reasoning = 0
        total += score
        if score < points * 0.6:
            weak.append(q.get("topic") or q["type"])
        results.append({
            "id": q["id"], "score": round(score, 1), "max": points,
            "skipped": skipped, "feedback": feedback, "errors": errors,
            "reasoning": reasoning, "reasoning_max": 5,
            "model_answer": q["model_answer"]})
    percent = round(total * 100.0 / max_total, 1) if max_total else 0.0
    return {"grades": results, "total": round(total, 1),
            "max": round(max_total, 1), "percent": percent,
            "outcome": outcome_for_percent(percent),
            "weaknesses": list(dict.fromkeys(weak)),
            "summary": _clip(raw.get("summary"), 1500),
            "graded_at": now_iso()}


async def grade_exam(exam: dict[str, Any], answers: dict[str, str],
                     lang: str, *, provider: Any) -> dict[str, Any]:
    if lang not in LANGS:
        raise MethodLibraryError("bad_lang", lang)
    if not isinstance(exam, dict) or not exam.get("questions"):
        raise MethodLibraryError("bad_exam", "امتحان غير صالح")
    answers = {str(k): str(v)[:6000] for k, v in (answers or {}).items()}
    answered = [q for q in exam["questions"] if (answers.get(q["id"]) or "").strip()]
    raw: dict[str, Any] = {}
    if answered:
        items = [{"id": q["id"], "type": q["type"], "prompt": q["prompt"],
                  "data": q.get("data", ""), "max_points": q["points"],
                  "model_answer": q["model_answer"], "rubric": q.get("rubric", []),
                  "student_answer": answers[q["id"]]} for q in answered]
        user = (f"LANGUAGE: {LANG_NAMES[lang]}\nGRADE THESE:\n"
                + json.dumps(items, ensure_ascii=False)[:30000] +
                "\n\nReturn {\"summary\": str, \"grades\": [{\"id\": str, "
                "\"score\": number 0..max_points, \"reasoning\": integer 0-5 "
                "(quality of the reasoning steps), \"errors\": [str], "
                "\"feedback\": str}]}.")
        raw = await _ask_json(provider, _GRADE_SYSTEM, user)
    result = validate_grading(raw, exam, answers)
    result["name"] = exam.get("name", "")
    result["level"] = exam.get("level")
    result["lang"] = lang
    return result

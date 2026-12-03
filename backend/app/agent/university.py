"""جلب دروس الجامعة الافتراضية من الإنترنت (ويكيبيديا العربية) لخادم Idrici.

الجامعة في تطبيق الهاتف تدرّس السنة الأولى من مواد مُعدّة داخل التطبيق. أما
مواد السنوات اللاحقة فدروسها **لا تُختلق**؛ تُطلب هنا من مصدر مفتوح وتعود
مع ما يلزم للأمانة العلمية:

* `url`: رابط الصفحة الفعلي الذي جُلب منه الدرس.
* `fetchedAt`: تاريخ الجلب (UTC).
* `trust = "imported"`: مستورد وغير موثّق. لا يصير «موثّقاً» إلا بموافقة
  المستخدم من لوحة الجامعة في التطبيق؛ الخادم لا يوثّق شيئاً بنفسه.
* `provider`: المضيف الذي جاء منه المحتوى.

الأمان والتكلفة:

* مضيف واحد مسموح (`ar.wikipedia.org`) عبر HTTPS فقط؛ لا يُجلب أي عنوان
  يرسله العميل، بل نبني العناوين نحن من نص المادة.
* مهلة وحجم أقصى للاستجابة وعدد محدود للمواد والدروس في الطلب الواحد.
* لا مفاتيح ولا خدمات مدفوعة: واجهة ويكيبيديا العامة مجانية (تتطلب
  User-Agent واضحاً). إن تعذر الاتصال تعود المادة بلا دروس وبسبب صريح.
* المحتوى بيانات لا أوامر؛ تُزال منه وسوم HTML وتُقصّ أطواله.

وحدة بلا تبعيات خارجية (urllib فقط) ويمكن حقن `fetch_json` في الاختبارات.
"""
from __future__ import annotations

import json
import re
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from typing import Any, Callable

ALLOWED_HOST = "ar.wikipedia.org"
PROVIDER = ALLOWED_HOST
MAX_SUBJECTS = 12
LESSONS_PER_SUBJECT = 3
MAX_TEXT_CHARS = 900
MAX_RESPONSE_BYTES = 256 * 1024
TIMEOUT_SECONDS = 8
USER_AGENT = "IdriciAI-University/1.0 (educational; contact via app)"

_ID_RE = re.compile(r"^[a-z0-9_.]{3,40}$")
_TAG_RE = re.compile(r"<[^>]+>")
_WS_RE = re.compile(r"\s+")

FetchJson = Callable[[str], dict]


def _now() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def default_fetch_json(url: str) -> dict:
    """يجلب JSON من المضيف المسموح فقط، بحد زمن وحجم."""
    parsed = urllib.parse.urlparse(url)
    if parsed.scheme != "https" or parsed.hostname != ALLOWED_HOST:
        raise ValueError("host_not_allowed")
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, "Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=TIMEOUT_SECONDS) as resp:  # noqa: S310 (مضيف مفحوص أعلاه)
        raw = resp.read(MAX_RESPONSE_BYTES + 1)
    if len(raw) > MAX_RESPONSE_BYTES:
        raise ValueError("response_too_large")
    data = json.loads(raw.decode("utf-8"))
    if not isinstance(data, dict):
        raise ValueError("bad_json")
    return data


def clean_text(text: Any) -> str:
    s = _TAG_RE.sub(" ", str(text or ""))
    s = _WS_RE.sub(" ", s).strip()
    return s[:MAX_TEXT_CHARS]


def search_url(query: str) -> str:
    q = urllib.parse.urlencode({
        "action": "query", "list": "search", "srsearch": query, "srlimit": str(LESSONS_PER_SUBJECT + 2),
        "srnamespace": "0", "format": "json", "utf8": "1",
    })
    return f"https://{ALLOWED_HOST}/w/api.php?{q}"


def summary_url(title: str) -> str:
    return f"https://{ALLOWED_HOST}/api/rest_v1/page/summary/" + urllib.parse.quote(title.replace(" ", "_"), safe="")


def page_url(title: str) -> str:
    return f"https://{ALLOWED_HOST}/wiki/" + urllib.parse.quote(title.replace(" ", "_"), safe="")


def fetch_subject(subject: dict, fetch_json: FetchJson = default_fetch_json) -> dict:
    """دروس مادة واحدة. لا يرمي: الفشل يُسجَّل في `error`."""
    sid = str(subject.get("id", ""))
    name = clean_text(subject.get("name", ""))[:80]
    major = clean_text(subject.get("major", ""))[:60]
    out: dict = {"subject": sid, "name": name, "lessons": [], "error": None}
    if not _ID_RE.match(sid) or not name:
        out["error"] = "invalid_subject"
        return out
    try:
        found = fetch_json(search_url(f"{name} {major}".strip()))
        hits = (found.get("query") or {}).get("search") or []
        seen: set[str] = set()
        for hit in hits:
            title = clean_text(hit.get("title", ""))
            if not title or title in seen:
                continue
            seen.add(title)
            try:
                page = fetch_json(summary_url(title))
            except Exception:  # صفحة واحدة تفشل لا توقف المادة
                continue
            extract = clean_text(page.get("extract", ""))
            if len(extract.split()) < 12:
                continue  # مقتطف قصير جداً لا يصلح درساً
            out["lessons"].append({
                "title": clean_text(page.get("title") or title)[:120],
                "text": extract,
                "url": page_url(title),
                "fetchedAt": _now(),
                "provider": PROVIDER,
                "trust": "imported",
            })
            if len(out["lessons"]) >= LESSONS_PER_SUBJECT:
                break
        if not out["lessons"]:
            out["error"] = "no_results"
    except Exception as exc:  # noqa: BLE001 — الشبكة: نُرجع السبب ولا نُسقط الطلب
        out["error"] = f"fetch_failed:{type(exc).__name__}"
    return out


def fetch_lessons(subjects: list[dict], fetch_json: FetchJson = default_fetch_json) -> list[dict]:
    """دروس لعدة مواد (حد أقصى MAX_SUBJECTS). كل عنصر: {subject, lessons, error}."""
    results = []
    for subject in list(subjects or [])[:MAX_SUBJECTS]:
        r = fetch_subject(subject if isinstance(subject, dict) else {}, fetch_json)
        results.append({"subject": r["subject"], "lessons": r["lessons"], "error": r["error"]})
    return results

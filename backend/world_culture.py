"""world_culture.py — «دار الثقافة»: قراءة وتعلّم الوكلاء من مصادر خارجية حقيقية عبر الخادم فقط.

ما تفعله فعلاً:
  • لكل وكيل ملف اهتمام (تخصصه) واستعلامات بحث تدور بالتناوب؛ يُجلب من OpenAlex / Crossref / arXiv / Wikipedia
    (واجهاتها العامة المفتوحة) عبر world_net.safe_get (قائمة سماح + حماية SSRF + سقف حجم/مهلة). Google Programmable Search
    يُضاف فقط إن وُجد GOOGLE_CSE_API_KEY و GOOGLE_CSE_CX في بيئة الخادم؛ بدونهما يُعرض «غير مهيأ» ولا يُدّعى عمله.
  • كل مصدر محفوظ له: عنوان، رابط أصلي، مؤلفون/جهة إن وُجدت، تاريخ نشر إن وُجد، وقت الوصول، مقتطف/ملخص كما ردّت به الواجهة،
    مجال الصلة، وحالة التحقق: «metadata_verified» تعني أن الواجهة العامة أعادت السجل لحظة الوصول (لم نفتح الصفحة ولا ندّعي مراجعة محتواها).
  • ما «تعلّمه» الوكيل = ملخص مستخلص من مقتطف المصدر نفسه (استخلاصي، أو بصياغة النموذج إن توفر مزوّد مع الإبقاء على الإحالة)؛ لا يُخترع
    شيء، وإن لم يوجد مقتطف يُحفظ المصدر بلا «تعلّم».
  • سقف يومي لكل وكيل (تلقائي ويدوي)، وفاصل أدنى بين البحثين التلقائيين، وسجلّ تشغيل لكل محاولة بحالتها وخطئها.
  • قراءة فقط: لا كتابة/نشر/تسجيل دخول/شراء على أي موقع.
  • «حوّل المعرفة إلى فكرة مشروع»: يبدأ مهمة مخبر مرتبطة بمصادر ما تعلّمه الوكيل، فتدخل مصادره في مرحلة البحث وتظهر كمراجع داخل المنتج.
"""
from __future__ import annotations

import hashlib
import html
import json
import os
import re
import urllib.parse
import xml.etree.ElementTree as ET
from datetime import datetime, timezone
from typing import Any, Callable

import world_net as NET

SCHEMA = """
CREATE TABLE IF NOT EXISTS culture_runs(id INTEGER PRIMARY KEY AUTOINCREMENT, agent_id TEXT NOT NULL, ts REAL NOT NULL, day INTEGER NOT NULL, query TEXT, provider TEXT,
  status TEXT NOT NULL, found INTEGER NOT NULL DEFAULT 0, saved INTEGER NOT NULL DEFAULT 0, error TEXT, trigger TEXT NOT NULL DEFAULT 'auto');
CREATE TABLE IF NOT EXISTS culture_sources(id TEXT PRIMARY KEY, agent_id TEXT NOT NULL, url TEXT NOT NULL, url_norm TEXT NOT NULL, title TEXT NOT NULL, authors TEXT, publisher TEXT,
  published TEXT, via TEXT NOT NULL, summary TEXT, field TEXT, relevance REAL, verification TEXT NOT NULL, accessed_at REAL NOT NULL, accessed_iso TEXT NOT NULL, run_id INTEGER,
  UNIQUE(agent_id, url_norm));
CREATE TABLE IF NOT EXISTS culture_learnings(id TEXT PRIMARY KEY, agent_id TEXT NOT NULL, source_id TEXT NOT NULL, text TEXT NOT NULL, origin TEXT NOT NULL, created_at REAL NOT NULL,
  world_minutes REAL, used_job TEXT, UNIQUE(agent_id, source_id));
CREATE INDEX IF NOT EXISTS idx_culture_runs_agent ON culture_runs(agent_id, ts);
CREATE INDEX IF NOT EXISTS idx_culture_sources_agent ON culture_sources(agent_id, accessed_at);
"""

# ملف اهتمام لكل وكيل: استعلامات إنجليزية (للواجهات الدولية) وعربية (لويكيبيديا العربية). تُدار بالتناوب.
PROFILES: dict[str, dict[str, Any]] = {
    "zayd": {"field": "الرياضة وعلوم الأداء", "en": ["sports training periodization", "exercise physiology recovery", "athletic performance analysis", "sports injury prevention"], "ar": ["علم التدريب الرياضي", "اللياقة البدنية"]},
    "lina": {"field": "العملات الرقمية والبنوك", "en": ["cryptocurrency market risk", "central bank digital currency", "blockchain custody security", "stablecoin regulation"], "ar": ["العملات الرقمية", "عملة رقمية للبنك المركزي"]},
    "nemo": {"field": "الذكاء الاصطناعي", "en": ["large language model agents", "retrieval augmented generation", "agent memory architecture", "AI evaluation benchmark"], "ar": ["الذكاء الاصطناعي", "تعلم الآلة"]},
    "rakan": {"field": "التجارة والأسواق", "en": ["small business demand forecasting", "retail pricing strategy", "market validation lean", "supply chain small retailers"], "ar": ["التجارة الإلكترونية", "دراسة السوق"]},
    "maya": {"field": "الإعلام والاتصال", "en": ["strategic communication audience", "media literacy misinformation", "content marketing storytelling", "social media engagement research"], "ar": ["الاتصال الجماهيري", "الإعلام الرقمي"]},
    "tariq": {"field": "برمجة التطبيقات", "en": ["mobile app architecture", "software testing practices", "Flutter cross-platform development", "software usability engineering"], "ar": ["هندسة البرمجيات", "تطوير تطبيقات الهاتف"]},
    "noor": {"field": "تأليف الكتب والرواية", "en": ["narrative structure fiction writing", "oral storytelling tradition", "creative writing pedagogy", "character development novel"], "ar": ["الرواية", "فن السرد"]},
    "hadi": {"field": "الأمن السيبراني الدفاعي", "en": ["defensive cybersecurity practices", "secure software development lifecycle", "phishing awareness training", "password security usability"], "ar": ["أمن المعلومات", "التشفير"]},
    "salma": {"field": "الرسم التشكيلي", "en": ["color theory painting composition", "abstract art history", "visual perception art", "generative art"], "ar": ["الرسم التشكيلي", "نظرية الألوان"]},
    "omar": {"field": "ريادة الأعمال", "en": ["startup validation lean methodology", "entrepreneurship small business feasibility", "business model innovation", "venture early stage failure"], "ar": ["ريادة الأعمال", "نموذج العمل التجاري"]},
}
PROVIDERS_BY_AGENT: dict[str, list[str]] = {
    "zayd": ["openalex", "wikipedia", "crossref"], "lina": ["openalex", "crossref", "wikipedia"], "nemo": ["arxiv", "openalex", "wikipedia"], "rakan": ["crossref", "openalex", "wikipedia"],
    "maya": ["openalex", "crossref", "wikipedia"], "tariq": ["arxiv", "openalex", "wikipedia"], "noor": ["wikipedia", "openalex", "crossref"], "hadi": ["arxiv", "openalex", "crossref"],
    "salma": ["wikipedia", "openalex", "crossref"], "omar": ["crossref", "openalex", "wikipedia"],
}
ALL_PROVIDERS = ("openalex", "crossref", "arxiv", "wikipedia", "google_cse")
DAILY_CAP_DEFAULT, MANUAL_CAP_DEFAULT, MIN_GAP_AUTO_S = 6, 12, 1800
RESULTS_PER_RUN = 4
SNIPPET_MAX = 700
_TAG = re.compile(r"<[^>]+>")
_WS = re.compile(r"\s+")


def clean(text: Any, limit: int = SNIPPET_MAX) -> str:
    t = html.unescape(_TAG.sub(" ", str(text or "")))
    t = _WS.sub(" ", t).strip()
    return t[:limit]


def norm_url(url: str) -> str:
    p = urllib.parse.urlsplit(url.strip())
    return urllib.parse.urlunsplit((p.scheme.lower(), p.netloc.lower(), p.path.rstrip("/"), p.query, ""))


def _tokens(s: str) -> set[str]:
    return {w for w in re.findall(r"[\w\u0600-\u06FF]{3,}", s.lower())}


def relevance(query: str, title: str, snippet: str) -> float:
    q = _tokens(query)
    if not q:
        return 0.0
    hay = _tokens(title) | _tokens(snippet)
    return round(len(q & hay) / len(q), 2)


# ------------------------------------------------------------------ محوّلات المزودين (نقية، قابلة للاختبار)
def _abstract(inv: Any) -> str:
    if not isinstance(inv, dict) or not inv:
        return ""
    pos: dict[int, str] = {}
    try:
        for w, idxs in inv.items():
            for i in idxs:
                pos[int(i)] = w
    except (TypeError, ValueError):
        return ""
    return " ".join(pos[i] for i in sorted(pos))


def url_openalex(q: str, n: int) -> str:
    return "https://api.openalex.org/works?" + urllib.parse.urlencode({"search": q, "per-page": n, "select": "id,doi,title,publication_year,publication_date,authorships,primary_location,abstract_inverted_index"})


def parse_openalex(body: bytes) -> list[dict[str, Any]]:
    j = json.loads(body.decode("utf-8"))
    out = []
    for it in (j.get("results") or []):
        title = clean(it.get("title"), 300)
        url = it.get("doi") or it.get("id")
        if not title or not url:
            continue
        au = ", ".join(clean((a.get("author") or {}).get("display_name"), 60) for a in (it.get("authorships") or [])[:4] if (a.get("author") or {}).get("display_name"))
        pub = clean(((it.get("primary_location") or {}).get("source") or {}).get("display_name"), 120)
        out.append({"title": title, "url": url, "authors": au, "publisher": pub, "published": it.get("publication_date") or (str(it["publication_year"]) if it.get("publication_year") else None), "snippet": clean(_abstract(it.get("abstract_inverted_index"))), "via": "openalex"})
    return out


def url_crossref(q: str, n: int) -> str:
    return "https://api.crossref.org/works?" + urllib.parse.urlencode({"query": q, "rows": n, "select": "title,author,issued,DOI,URL,container-title,abstract"})


def parse_crossref(body: bytes) -> list[dict[str, Any]]:
    j = json.loads(body.decode("utf-8"))
    out = []
    for it in ((j.get("message") or {}).get("items") or []):
        title = clean((it.get("title") or [""])[0], 300)
        doi = it.get("DOI")
        if not title or not doi:
            continue
        au = ", ".join(f"{a.get('given', '')} {a.get('family', '')}".strip() for a in (it.get("author") or [])[:4])
        parts = ((it.get("issued") or {}).get("date-parts") or [[None]])[0]
        pub = "-".join(f"{int(x):02d}" if i else str(x) for i, x in enumerate(parts) if x) or None
        out.append({"title": title, "url": it.get("URL") or f"https://doi.org/{doi}", "authors": au, "publisher": clean((it.get("container-title") or [""])[0], 120), "published": pub, "snippet": clean(it.get("abstract")), "via": "crossref"})
    return out


def url_arxiv(q: str, n: int) -> str:
    return "https://export.arxiv.org/api/query?" + urllib.parse.urlencode({"search_query": "all:" + q, "start": 0, "max_results": n, "sortBy": "relevance"})


def parse_arxiv(body: bytes) -> list[dict[str, Any]]:
    txt = body.decode("utf-8", "replace")
    if re.search(r"<!DOCTYPE|<!ENTITY", txt, re.I):
        raise NET.NetError("unsafe_xml", "XML يحتوي تعريفات كيانات")
    ns = {"a": "http://www.w3.org/2005/Atom"}
    root = ET.fromstring(txt)
    out = []
    for e in root.findall("a:entry", ns):
        title = clean((e.findtext("a:title", "", ns) or ""), 300)
        url = (e.findtext("a:id", "", ns) or "").strip()
        if not title or not url:
            continue
        au = ", ".join(clean(a.findtext("a:name", "", ns), 60) for a in e.findall("a:author", ns)[:4])
        out.append({"title": title, "url": url.replace("http://", "https://", 1), "authors": au, "publisher": "arXiv", "published": (e.findtext("a:published", "", ns) or "")[:10] or None, "snippet": clean(e.findtext("a:summary", "", ns)), "via": "arxiv"})
    return out


def url_wikipedia(q: str, n: int, lang: str) -> str:
    return f"https://{lang}.wikipedia.org/w/api.php?" + urllib.parse.urlencode({"action": "query", "generator": "search", "gsrsearch": q, "gsrlimit": n, "prop": "extracts|info", "exintro": 1, "explaintext": 1, "exchars": 600, "inprop": "url", "format": "json", "utf8": 1})


def parse_wikipedia(body: bytes, lang: str) -> list[dict[str, Any]]:
    j = json.loads(body.decode("utf-8"))
    pages = sorted(((j.get("query") or {}).get("pages") or {}).values(), key=lambda p: p.get("index", 99))
    out = []
    for p in pages:
        t = clean(p.get("title"), 200)
        if not t:
            continue
        out.append({"title": t, "url": p.get("fullurl") or f"https://{lang}.wikipedia.org/wiki/{urllib.parse.quote(t.replace(' ', '_'))}", "authors": "Wikipedia contributors", "publisher": f"Wikipedia ({lang})", "published": None, "snippet": clean(p.get("extract")), "via": f"wikipedia-{lang}"})
    return out


def url_google(q: str, n: int, key: str, cx: str) -> str:
    return "https://www.googleapis.com/customsearch/v1?" + urllib.parse.urlencode({"key": key, "cx": cx, "q": q, "num": min(n, 10)})


def parse_google(body: bytes) -> list[dict[str, Any]]:
    j = json.loads(body.decode("utf-8"))
    return [{"title": clean(it.get("title"), 300), "url": it.get("link"), "authors": "", "publisher": clean(it.get("displayLink"), 100), "published": None, "snippet": clean(it.get("snippet")), "via": "google_cse"}
            for it in (j.get("items") or []) if it.get("title") and it.get("link")]


def _h(*parts: Any) -> str:
    """بصمة ثابتة عبر إعادة التشغيل (hash() في بايثون يتغير كل تشغيل فلا يصلح لمفاتيح دائمة)."""
    return hashlib.sha1("\x1f".join(map(str, parts)).encode("utf-8")).hexdigest()[:12]


def _iso(ts: float) -> str:
    return datetime.fromtimestamp(ts, timezone.utc).strftime("%Y-%m-%d %H:%M:%S")


class Culture:
    """يعمل فوق اتصال SQLite الخاص بـWorldServer (يُحقن) ودالة جلب بايتات آمنة."""

    def __init__(self, ws: Any, fetch: Callable[[str], bytes] | None = None, auto: bool | None = None, env: dict[str, str] | None = None):
        self.ws = ws
        self.env = env if env is not None else os.environ
        self.fetch = fetch
        self._allowed = set(NET.DEFAULT_ALLOWED_HOSTS)
        self._google = (self.env.get("GOOGLE_CSE_API_KEY") or "", self.env.get("GOOGLE_CSE_CX") or "")
        if all(self._google):
            self._allowed.add("www.googleapis.com")
        if self.fetch is None:
            self.fetch = NET.make_fetcher(allowed_hosts=frozenset(self._allowed))
        if auto is None:
            on = lambda k: str(self.env.get(k, "")).lower() in ("1", "true", "yes")  # noqa: E731
            auto = on("IDRICI_CULTURE_AUTO") or (on("IDRICI_WORLD_WORKER") and str(self.env.get("IDRICI_CULTURE_AUTO", "")).lower() not in ("0", "false", "no"))
        self.auto = bool(auto)
        self.daily_cap = max(1, int(self.env.get("IDRICI_CULTURE_DAILY_CAP") or DAILY_CAP_DEFAULT))
        self.manual_cap = max(1, int(self.env.get("IDRICI_CULTURE_MANUAL_CAP") or MANUAL_CAP_DEFAULT))
        self.min_gap = float(self.env.get("IDRICI_CULTURE_MIN_GAP_SECONDS") or MIN_GAP_AUTO_S)
        self._last_provider_call: dict[str, float] = {}
        with ws._lock:
            ws.db.executescript(SCHEMA)

    # ------------------------------------------------------------ حالة
    def providers(self) -> dict[str, dict[str, Any]]:
        g = all(self._google)
        return {p: {"configured": (g if p == "google_cse" else True), "note": ("يلزم GOOGLE_CSE_API_KEY و GOOGLE_CSE_CX على الخادم" if (p == "google_cse" and not g) else "")} for p in ALL_PROVIDERS}

    def _day(self) -> int:
        return int(self.ws.now_fn() // 86400)

    def _count_today(self, agent: str, manual: bool | None = None) -> int:
        """عدد محاولات اليوم الفعلية (الرافضة لا تُحتسب). manual=None للكل، True لليدوي، False للتلقائي."""
        q, a = "SELECT COUNT(*) c FROM culture_runs WHERE agent_id=? AND day=? AND status!='refused'", [agent, self._day()]
        if manual is True: q += " AND trigger='manual'"
        elif manual is False: q += " AND trigger!='manual'"
        with self.ws._lock:
            return int(self.ws.db.execute(q, a).fetchone()["c"])

    def status(self, agent: str | None = None) -> dict[str, Any]:
        agents = [agent] if agent else list(PROFILES)
        now = self.ws.now_fn(); out = []
        with self.ws._lock:
            for a in agents:
                last = self.ws.db.execute("SELECT * FROM culture_runs WHERE agent_id=? ORDER BY id DESC LIMIT 1", (a,)).fetchone()
                last_ok = self.ws.db.execute("SELECT ts FROM culture_runs WHERE agent_id=? AND status='ok' ORDER BY id DESC LIMIT 1", (a,)).fetchone()
                n_src = self.ws.db.execute("SELECT COUNT(*) c FROM culture_sources WHERE agent_id=?", (a,)).fetchone()["c"]
                n_learn = self.ws.db.execute("SELECT COUNT(*) c FROM culture_learnings WHERE agent_id=?", (a,)).fetchone()["c"]
                err = self.ws.db.execute("SELECT error, ts FROM culture_runs WHERE agent_id=? AND status='failed' ORDER BY id DESC LIMIT 1", (a,)).fetchone()
                used = self._count_today(a, False); manual_used = self._count_today(a, True)
                out.append({"agentId": a, "field": PROFILES[a]["field"], "queries": PROFILES[a]["en"], "sources": n_src, "learnings": n_learn, "usedToday": used, "dailyCap": self.daily_cap,
                            "manualUsedToday": manual_used, "manualCap": self.manual_cap,
                            "lastRunAt": last["ts"] if last else None, "lastStatus": last["status"] if last else None, "lastQuery": last["query"] if last else None,
                            "lastProvider": last["provider"] if last else None, "lastSuccessAt": last_ok["ts"] if last_ok else None,
                            "lastError": err["error"] if err else None, "lastErrorAt": err["ts"] if err else None,
                            "nextAutoAt": (max(now, (last["ts"] + self.min_gap)) if last else now) if self.auto else None})
        return {"auto": self.auto, "providers": self.providers(), "agents": out, "dailyCap": self.daily_cap}

    # ------------------------------------------------------------ بحث
    def _pick(self, agent: str, provider: str | None, query: str | None) -> tuple[str, str, str]:
        with self.ws._lock:
            n = self.ws.db.execute("SELECT COUNT(*) c FROM culture_runs WHERE agent_id=? AND status!='refused'", (agent,)).fetchone()["c"]
        prof = PROFILES[agent]
        order = [p for p in PROVIDERS_BY_AGENT[agent] if self.providers()[p]["configured"]]
        if self.providers()["google_cse"]["configured"]:
            order.append("google_cse")
        prov = provider if provider in ALL_PROVIDERS else order[n % len(order)]
        if prov == "wikipedia":
            lang = "ar" if (n // len(order)) % 2 == 0 else "en"
            pool = prof["ar"] if lang == "ar" else prof["en"]
            return prov, (query or pool[(n // 2) % len(pool)]), lang
        pool = prof["en"]
        return prov, (query or pool[(n // len(order)) % len(pool)]), "en"

    def _request_url(self, prov: str, q: str, lang: str) -> str:
        if prov == "openalex": return url_openalex(q, RESULTS_PER_RUN)
        if prov == "crossref": return url_crossref(q, RESULTS_PER_RUN)
        if prov == "arxiv": return url_arxiv(q, RESULTS_PER_RUN)
        if prov == "wikipedia": return url_wikipedia(q, RESULTS_PER_RUN, lang)
        if prov == "google_cse":
            if not all(self._google): raise NET.NetError("not_configured", "Google Programmable Search غير مهيأ على الخادم")
            return url_google(q, RESULTS_PER_RUN, *self._google)
        raise NET.NetError("bad_provider", prov)

    def _parse(self, prov: str, body: bytes, lang: str) -> list[dict[str, Any]]:
        return {"openalex": parse_openalex, "crossref": parse_crossref, "arxiv": parse_arxiv, "google_cse": parse_google}.get(prov, lambda b: parse_wikipedia(b, lang))(body)

    def search(self, agent: str, query: str | None = None, provider: str | None = None, trigger: str = "manual") -> dict[str, Any]:
        """بحث واحد لوكيل. يعيد {ok, run, sources[], learnings[]} أو {ok:False, error:{code,message}}. يُسجَّل كل شيء حتى الفشل."""
        if agent not in PROFILES:
            return {"ok": False, "error": {"code": "bad_agent", "message": "وكيل غير معروف"}}
        if query is not None:
            query = clean(query, 160)
            if len(query) < 3:
                return {"ok": False, "error": {"code": "bad_query", "message": "استعلام قصير جداً"}}
        now = self.ws.now_fn()
        manual = trigger == "manual"
        used = self._count_today(agent, manual)
        if used >= (self.manual_cap if manual else self.daily_cap):
            self._log_run(agent, now, query, provider, "refused", 0, 0, "daily_cap", trigger)
            return {"ok": False, "error": {"code": "daily_cap", "message": "بلغ الوكيل سقف البحث اليومي"}, "usedToday": used}
        prov, q, lang = self._pick(agent, provider, query)
        gap = now - self._last_provider_call.get(prov, 0.0)
        if prov == "arxiv" and gap < 3.0:
            prov, q, lang = self._pick(agent, "openalex", query)
        try:
            url = self._request_url(prov, q, lang)
            self._last_provider_call[prov] = now
            body = self.fetch(url)
            items = self._parse(prov, body, lang)
        except NET.NetError as e:
            rid = self._log_run(agent, now, q, prov, "failed", 0, 0, f"{e.code}: {e.message}"[:240], trigger)
            return {"ok": False, "error": {"code": e.code, "message": e.message}, "run": rid}
        except (ValueError, ET.ParseError, KeyError, TypeError) as e:
            rid = self._log_run(agent, now, q, prov, "failed", 0, 0, f"bad_response: {type(e).__name__}"[:240], trigger)
            return {"ok": False, "error": {"code": "bad_response", "message": "ردّ المصدر غير مفهوم"}, "run": rid}
        field = PROFILES[agent]["field"]
        saved_sources: list[dict[str, Any]] = []; learnings: list[dict[str, Any]] = []
        with self.ws.tx():
            rid = self.ws.db.execute("INSERT INTO culture_runs(agent_id,ts,day,query,provider,status,found,saved,error,trigger) VALUES(?,?,?,?,?,?,?,?,?,?)", (agent, now, self._day(), q, prov, "ok", len(items), 0, None, trigger)).lastrowid
            for it in items:
                url_s = str(it.get("url") or "")
                if not url_s.startswith("https://"):
                    continue
                un = norm_url(url_s)
                if self.ws.db.execute("SELECT 1 FROM culture_sources WHERE agent_id=? AND url_norm=?", (agent, un)).fetchone():
                    continue
                sid = "cs:" + _h(agent, un)
                rel = relevance(q, it["title"], it.get("snippet", ""))
                self.ws.db.execute("INSERT INTO culture_sources(id,agent_id,url,url_norm,title,authors,publisher,published,via,summary,field,relevance,verification,accessed_at,accessed_iso,run_id) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                                   (sid, agent, url_s, un, it["title"], it.get("authors") or "", it.get("publisher") or "", it.get("published"), it["via"], it.get("snippet") or "", field, rel, "metadata_verified", now, _iso(now), rid))
                saved_sources.append({"id": sid, **{k: it.get(k) for k in ("title", "url", "authors", "publisher", "published", "via")}, "summary": it.get("snippet") or "", "relevance": rel, "verification": "metadata_verified", "accessedAt": now, "accessedIso": _iso(now)})
            self.ws.db.execute("UPDATE culture_runs SET saved=? WHERE id=?", (len(saved_sources), rid))
        for s in saved_sources:
            if len(s["summary"]) >= 40:
                lr = self._learn(agent, s)
                if lr: learnings.append(lr)
        return {"ok": True, "run": rid, "provider": prov, "query": q, "found": len(items), "sources": saved_sources, "learnings": learnings}

    def _log_run(self, agent: str, ts: float, q: str | None, prov: str | None, status: str, found: int, saved: int, err: str | None, trigger: str) -> int:
        with self.ws.tx():
            return self.ws.db.execute("INSERT INTO culture_runs(agent_id,ts,day,query,provider,status,found,saved,error,trigger) VALUES(?,?,?,?,?,?,?,?,?,?)", (agent, ts, self._day(), q, prov, status, found, saved, err, trigger)).lastrowid

    def _learn(self, agent: str, s: dict[str, Any]) -> dict[str, Any] | None:
        """«ما تعلّمه»: جملتان على الأكثر من مقتطف المصدر نفسه، مع الإحالة. استخلاصي (لا نموذج) حتى لا تُختلق معلومة."""
        sents = [x.strip() for x in re.split(r"(?<=[.!؟?۔])\s+", s["summary"]) if len(x.strip()) > 25][:2]
        if not sents:
            return None
        text = " ".join(sents)[:420] + f" — [{s['via']}] {s['title'][:90]}"
        lid = "cl:" + s["id"][3:]
        m = self.ws.clock_minutes()
        with self.ws.tx():
            c = self.ws.db.execute("INSERT OR IGNORE INTO culture_learnings(id,agent_id,source_id,text,origin,created_at,world_minutes) VALUES(?,?,?,?,?,?,?)", (lid, agent, s["id"], text, "extractive", self.ws.now_fn(), m))
        if c.rowcount != 1:
            return None
        sim = getattr(self.ws, "sim", None)
        if sim is not None:
            sim.remember(agent, "culture", text, source=s["id"])
        return {"id": lid, "sourceId": s["id"], "text": text, "origin": "extractive"}

    # ------------------------------------------------------------ قراءة
    def sources(self, agent: str, limit: int = 30) -> list[dict[str, Any]]:
        with self.ws._lock:
            rows = self.ws.db.execute("SELECT * FROM culture_sources WHERE agent_id=? ORDER BY accessed_at DESC, id LIMIT ?", (agent, max(1, min(limit, 100)))).fetchall()
        return [{"id": r["id"], "title": r["title"], "url": r["url"], "authors": r["authors"], "publisher": r["publisher"], "published": r["published"], "via": r["via"], "summary": r["summary"], "field": r["field"],
                 "relevance": r["relevance"], "verification": r["verification"], "accessedAt": r["accessed_at"], "accessedIso": r["accessed_iso"]} for r in rows]

    def learnings(self, agent: str, limit: int = 30) -> list[dict[str, Any]]:
        with self.ws._lock:
            rows = self.ws.db.execute("SELECT * FROM culture_learnings WHERE agent_id=? ORDER BY created_at DESC, id LIMIT ?", (agent, max(1, min(limit, 100)))).fetchall()
        return [{"id": r["id"], "sourceId": r["source_id"], "text": r["text"], "origin": r["origin"], "createdAt": r["created_at"], "usedJob": r["used_job"]} for r in rows]

    def sources_by_ids(self, agent: str, ids: list[str]) -> list[dict[str, Any]]:
        if not ids:
            return []
        with self.ws._lock:
            rows = self.ws.db.execute(f"SELECT * FROM culture_sources WHERE agent_id=? AND id IN ({','.join('?' * len(ids))})", [agent, *ids]).fetchall()
        return [{"title": r["title"], "author": r["authors"], "url": r["url"], "publishedAt": r["published"], "accessedAt": r["accessed_iso"][:10], "verified": r["verification"] == "metadata_verified", "via": r["via"], "culture": True, "snippet": r["summary"]} for r in rows]

    # ------------------------------------------------------------ تحويل المعرفة إلى مشروع
    def make_project(self, agent: str, learning_ids: list[str] | None = None, kind: str | None = None, idem: str | None = None) -> dict[str, Any]:
        ls = [l for l in self.learnings(agent, 100) if (not learning_ids or l["id"] in learning_ids)][:4]
        if not ls:
            return {"ok": False, "error": {"code": "no_knowledge", "message": "لا معرفة محفوظة لهذا الوكيل بعد؛ ابدأ بحثاً أولاً"}}
        sids = [l["sourceId"] for l in ls]
        seed = {"sourceIds": sids, "ideas": [l["text"] for l in ls], "learningIds": [l["id"] for l in ls]}
        jid = self.ws.start_job(agent, kind, idem or f"culture:{agent}:{_h(*sids)}:{int(self.ws.now_fn() // 3600)}", seed=seed)
        if jid is None:
            return {"ok": False, "error": {"code": "job_conflict", "message": "للوكيل مشروع نشط أو المفتاح مستخدم لطلب مختلف"}}
        with self.ws.tx():
            for l in ls:
                self.ws.db.execute("UPDATE culture_learnings SET used_job=? WHERE id=?", (jid, l["id"]))
        return {"ok": True, "jobId": jid, "learnings": ls}

    # ------------------------------------------------------------ تلقائي (من النبضة)
    def auto_step(self, max_runs: int = 2, priority: list[str] | None = None) -> list[dict[str, Any]]:
        if not self.auto:
            return []
        now = self.ws.now_fn(); done: list[dict[str, Any]] = []
        order = [a for a in (priority or []) if a in PROFILES] + [a for a in PROFILES if a not in (priority or [])]
        for a in order:
            if len(done) >= max_runs:
                break
            if self._count_today(a, False) >= self.daily_cap:
                continue
            with self.ws._lock:
                last = self.ws.db.execute("SELECT ts FROM culture_runs WHERE agent_id=? AND trigger='auto' ORDER BY id DESC LIMIT 1", (a,)).fetchone()
            if last and now - last["ts"] < self.min_gap:
                continue
            r = self.search(a, trigger="auto"); done.append({"agentId": a, "ok": r.get("ok", False), "error": (r.get("error") or {}).get("code")})
        return done

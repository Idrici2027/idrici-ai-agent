"""اكتشاف «أساليب ومحاضرين مرشحين» لمواكبة الجديد (كل عام أو متى شئت).

* **لا جدولة خلفية**: دالة/أمر/نقطة خادم تُستدعى يدوياً وتعيد قائمة للمراجعة.
* **لا يدخل شيء تلقائياً**: لا السجل ولا الكتالوج؛ المرشحون «غير مُتحقَّق منهم»
  (تطابق الاسم لا يثبت الهوية). الموافقة قرار بشري عبر ``approve-alias`` /
  ``approve-method`` (يكتبان ``catalog_extensions.json`` فقط) أو بتعديل السجل يدوياً.
* المصادر: arXiv (فئات من السجل مرتبة بالأحدث) وOpenAlex (أعمال حديثة مرتبة
  بالاستشهاد ضمن استعلامات الوسوم). سقف طلبات صريح، وفشل طلب واحد لا يُسقط البقية.

الاستعمال:  python -m app.agent.source_discovery discover --tags ml,agents --days 365
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import time
import xml.etree.ElementTree as ET
from datetime import datetime, timedelta, timezone
from typing import Any, Callable
from urllib.parse import urlencode

from app.agent import method_catalog as catalog
from app.agent import method_library as ml
from app.agent import source_registry as sreg

ARXIV_DELAY = 3.0          # آداب واجهة arXiv: طلب كل ~3 ثوانٍ
NOTE_AR = ("مرشحون للمراجعة فقط: لم يدخلوا السجل ولا الكتالوج. تطابق الاسم لا يثبت "
           "الهوية ولا يثبت صحة الفكرة؛ راجع المصدر بنفسك قبل الاعتماد.")


def _fold(text: str) -> str:
    return ml.fold_key(text)


def _arxiv_recent(fetcher: Any, category: str, since: str) -> list[dict[str, Any]]:
    xml_text = fetcher.raw_get("http://export.arxiv.org/api/query?" + urlencode({
        "search_query": f"cat:{category}", "sortBy": "submittedDate",
        "sortOrder": "descending", "max_results": 10}))
    ns = {"a": "http://www.w3.org/2005/Atom"}
    try:
        root = ET.fromstring(xml_text)
    except ET.ParseError as exc:
        raise ml.MethodLibraryError("source_parse", "arXiv XML") from exc
    out = []
    for e in root.findall("a:entry", ns):
        published = (e.findtext("a:published", "", ns) or "")[:10]
        title = " ".join((e.findtext("a:title", "", ns) or "").split())
        link = (e.findtext("a:id", "", ns) or "").strip()
        if not (title and link) or (published and published < since):
            continue
        out.append({"title": title, "url": link, "source": "arxiv", "published": published,
                    "cited_by": 0, "category": category,
                    "authors": [" ".join((n.text or "").split())
                                for n in e.findall("a:author/a:name", ns)][:8]})
    return out


def _openalex_recent(fetcher: Any, query: str, since: str) -> list[dict[str, Any]]:
    body = fetcher.raw_get("https://api.openalex.org/works?" + urlencode({
        "search": query, "filter": f"from_publication_date:{since}",
        "sort": "cited_by_count:desc", "per-page": 10,
        "select": "id,doi,title,publication_date,cited_by_count,authorships"}))
    out = []
    for w in json.loads(body).get("results", []) or []:
        title = " ".join(str(w.get("title") or "").split())
        doi = str(w.get("doi") or "").replace("https://doi.org/", "")
        url = f"https://doi.org/{doi}" if doi else str(w.get("id") or "")
        if title and url:
            out.append({"title": title, "url": url, "source": "openalex",
                        "published": str(w.get("publication_date") or ""),
                        "cited_by": int(w.get("cited_by_count") or 0), "category": query,
                        "authors": [str(((a or {}).get("author") or {}).get("display_name") or "")
                                    for a in (w.get("authorships") or [])][:8]})
    return out


_CAT_TAGS = {"cs.LG": "ml", "stat.ML": "ml", "cs.CV": "cv", "cs.CL": "nlp",
             "cs.AI": "ai", "cs.MA": "agents"}


def _tags_of(w: dict[str, Any], queries: dict[str, str], want: list[str]) -> list[str]:
    """وسوم العمل: من استعلام الوسم (OpenAlex) أو فئة arXiv، مع وسوم العنوان المقدَّرة."""
    own = {t for t in want if queries.get(t) == w["category"]}
    if w["source"] == "arxiv" and _CAT_TAGS.get(w["category"]) in want:
        own.add(_CAT_TAGS[w["category"]])
    own |= sreg.infer_tags([w["title"]]) & set(want)
    return sorted(own)


def discover_candidates(fetcher: Any = None, *, tags: list[str] | None = None, days: int = 365,
                        limit: int = 15, max_requests: int = 12,
                        registry: sreg.Registry | None = None,
                        sleep: Callable[[float], None] | None = None,
                        now: datetime | None = None) -> dict[str, Any]:
    """يجمع أساليب ومحاضرين مرشحين من arXiv وOpenAlex للمراجعة (بلا حفظ ولا اعتماد)."""
    fetcher = fetcher or ml.SourceFetcher()
    reg = registry or sreg.get_registry()
    now = now or datetime.now(timezone.utc)
    days = max(7, min(int(days), 1825))
    limit = max(1, min(int(limit), 50))
    since = (now - timedelta(days=days)).date().isoformat()
    want = [t for t in (tags or list(sreg.TAGS)) if t in sreg.TAGS]
    cfg = reg.discovery or {}
    cats = [c for c in cfg.get("arxiv_categories", []) if re.fullmatch(r"[A-Za-z.\-]+", str(c))]
    queries = {t: q for t, q in (cfg.get("tag_queries") or {}).items() if t in want}

    jobs: list[tuple[str, str, Callable[[], list[dict[str, Any]]]]] = []
    for c in cats:
        jobs.append((f"arxiv:{c}", "arxiv", lambda c=c: _arxiv_recent(fetcher, c, since)))
    for t, q in queries.items():
        jobs.append((f"openalex:{t}", "openalex", lambda q=q: _openalex_recent(fetcher, q, since)))
    jobs = jobs[:max(1, max_requests)]

    works: list[dict[str, Any]] = []
    errors: dict[str, str] = {}
    offline = ok = 0
    last_arxiv = False
    for key, src, fn in jobs:
        if src == "arxiv" and last_arxiv:
            (sleep or time.sleep)(ARXIV_DELAY)
        last_arxiv = src == "arxiv"
        try:
            works += [{**w, "tags": _tags_of(w, queries, want)} for w in fn()]
            ok += 1
        except ml.OfflineError as exc:
            offline += 1
            errors[key] = f"offline: {exc}"
        except (ml.MethodLibraryError, ValueError, KeyError) as exc:
            errors[key] = f"{type(exc).__name__}: {exc}"
    if jobs and offline == len(jobs):
        raise ml.OfflineError("تعذّر الوصول إلى arXiv وOpenAlex")

    # ---- أساليب مرشحة: بلا تكرار، OpenAlex بالاستشهاد ثم arXiv بالأحدث بالتناوب
    seen: set[str] = set()
    by_src = {s: [w for w in works if w["source"] == s] for s in ("openalex", "arxiv")}
    by_src["openalex"].sort(key=lambda w: -w["cited_by"])
    by_src["arxiv"].sort(key=lambda w: w["published"], reverse=True)
    methods: list[dict[str, Any]] = []
    for i in range(max(len(v) for v in by_src.values()) if works else 0):
        for s in ("openalex", "arxiv"):
            if i < len(by_src[s]):
                w = by_src[s][i]
                k = _fold(w["title"])
                if k and k not in seen:
                    seen.add(k)
                    methods.append({**w, "status": "candidate"})
    methods = methods[:limit]

    # ---- محاضرون/باحثون مرشحون: غير المسجلين ممن تكرر اسمهم أو كثر استشهاد أعمالهم
    known = {_fold(p.name) for p in reg.people} | {_fold(a) for p in reg.people for a in p.aliases}
    agg: dict[str, dict[str, Any]] = {}
    for w in methods:
        for name in w["authors"]:
            k = _fold(name)
            if not k or k in known:
                continue
            row = agg.setdefault(k, {"name": name, "works": 0, "cited_by": 0, "titles": []})
            row["works"] += 1
            row["cited_by"] += w["cited_by"]
            if len(row["titles"]) < 2:
                row["titles"].append(w["title"])
    people = sorted((r for r in agg.values() if r["works"] >= 2 or r["cited_by"] >= 500),
                    key=lambda r: (-r["works"], -r["cited_by"]))[:limit]
    return {"generated_at": ml.now_iso(), "since": since, "tags": want, "requests": len(jobs),
            "ok_requests": ok, "methods": methods,
            "people": [{**r, "status": "unverified_candidate"} for r in people],
            "provider_errors": errors, "review_required": True, "note_ar": NOTE_AR}


# ---------------------------------------------------------------- الموافقة (قرار بشري)

def _load_ext() -> dict[str, list[Any]]:
    try:
        data = json.loads(catalog.EXTENSIONS_PATH.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        data = {}
    return {"aliases": list(data.get("aliases", [])), "methods": list(data.get("methods", []))}


def approve_extension(item: dict[str, Any], *, new_method: bool = False) -> list[str]:
    """يسجّل موافقة المستخدم في catalog_extensions.json ثم يعيد دمجها؛ يعيد العيوب."""
    data = _load_ext()
    data["methods" if new_method else "aliases"].append(
        {**item, "approved": True, "approved_at": ml.now_iso()})
    catalog.EXTENSIONS_PATH.write_text(
        json.dumps(data, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    return catalog.apply_extensions()


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="source_discovery")
    sub = ap.add_subparsers(dest="cmd", required=True)
    d = sub.add_parser("discover", help="اطبع المرشحين JSON (بلا حفظ)")
    d.add_argument("--tags", default="")
    d.add_argument("--days", type=int, default=365)
    d.add_argument("--limit", type=int, default=15)
    a = sub.add_parser("approve-alias", help="أضف صيغاً بديلة لأسلوب موجود في الكتالوج")
    a.add_argument("--id", required=True)
    for f in ("synonym", "ar", "abbr", "author"):
        a.add_argument(f"--{f}", action="append", default=[])
    m = sub.add_parser("approve-method", help="أضف أسلوباً جديداً معتمداً إلى الكتالوج")
    m.add_argument("--id", required=True)
    m.add_argument("--canonical", required=True)
    m.add_argument("--domain-key", required=True)
    for f in ("synonym", "ar", "abbr", "author"):
        m.add_argument(f"--{f}", action="append", default=[])
    args = ap.parse_args(argv)
    if args.cmd == "discover":
        tags = [t for t in args.tags.split(",") if t] or None
        print(json.dumps(discover_candidates(tags=tags, days=args.days, limit=args.limit),
                         ensure_ascii=False, indent=1))
        return 0
    lists = {"synonyms": args.synonym, "ar": args.ar, "abbr": args.abbr, "authors": args.author}
    if args.cmd == "approve-alias":
        problems = approve_extension({"id": args.id, **lists})
    else:
        problems = approve_extension({"id": args.id, "canonical": args.canonical,
                                      "domain_key": args.domain_key, **lists}, new_method=True)
    for p in problems:
        print("تحذير:", p, file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    raise SystemExit(main())

"""سجل المصادر الموثوقة لمكتبة الأساليب — **بيانات وسياسة فقط، بلا شبكة**.

يقرأ ``source_registry.json`` (أو المسار في ``IDRICI_SOURCE_REGISTRY``) ويُعيد:

* المصادر المسجلة (مقررات، شرائح، كتب، PDF، مراجع فيديو، مراجع امتحانات)؛
* قائمة النطاقات المسموحة الصارمة (مأخوذة من روابط المصادر القابلة للجلب فقط)؛
* عائلة كل مصدر (للاستقلالية) وثقله؛
* الأشخاص (محاضرون وباحثون) للاستعلام بالمؤلف مع الموضوع؛
* إعدادات اكتشاف الجديد.

قواعد ثابتة تُفرض هنا لا في الاستدعاء:

1. لا يُجلب إلا **الرابط المسجل نفسه** (لا زحف ولا بحث عام).
2. ``exam_ref`` لا يكون ``auto`` أبداً: الامتحانات للمراجعة وفهم الأسلوب فقط.
3. أي مدخل معيب يُتجاهل ويُسجَّل سبب تجاهله في ``problems`` (لا فشل صامت).
4. روابط عناوين IP أو localhost أو منافذ غير معتادة أو ببيانات دخول تُرفض.
"""

from __future__ import annotations

import json
import os
import re
import threading
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, urlparse

KINDS = ("course_notes", "lecture_slides", "paper", "textbook", "pdf",
         "video_ref", "exam_ref")
FETCH_MODES = ("auto", "link_only", "manual")
LANGS = ("ar", "fr", "en")
TAGS = ("ml", "dl", "cv", "nlp", "rl", "ai", "agents", "genai",
        "adv_algo", "math_foundations")
# أنواع تُعرض للمراجعة فقط ولا تدخل بناء المعرفة مهما كان fetch.
REVIEW_KINDS = ("video_ref", "exam_ref")

# ثقل افتراضي لكل نوع إن لم يُحدَّد (تقدير ثابت وصريح لا قياس).
DEFAULT_WEIGHTS = {"course_notes": 0.70, "lecture_slides": 0.65, "paper": 0.65,
                   "textbook": 0.75, "pdf": 0.60, "video_ref": 0.50, "exam_ref": 0.40}
TRANSCRIPT_MAX_TRUST = 0.45   # ترجمة يوفرها المستخدم: أصالتها غير مُتحقَّقة

_PROVIDER_PREFIX = {"course_notes": "course", "lecture_slides": "course", "pdf": "course",
                    "textbook": "textbook", "paper": "paper",
                    "video_ref": "transcript", "exam_ref": "exam"}
_ID_RE = re.compile(r"^[a-z0-9][a-z0-9_.:-]{1,70}$")

# مضيفو Google Drive: لا يُسمح بهم إلا إن وُجد مدخل Drive قابل للجلب في السجل.
DRIVE_HOSTS = ("drive.google.com", "docs.google.com", "drive.usercontent.google.com")

DEFAULT_PATH = Path(__file__).with_name("source_registry.json")


def slug(text: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", (text or "").lower()).strip("-")[:40]


def host_of(url: str) -> str:
    try:
        return (urlparse(url or "").hostname or "").lower()
    except ValueError:
        return ""


def host_matches(host: str, allowed: str) -> bool:
    return bool(host) and (host == allowed or host.endswith("." + allowed))


def url_problem(url: str) -> str:
    """سبب رفض الرابط للسجل، أو سلسلة فارغة إن كان مقبولاً."""
    try:
        p = urlparse(url)
        port = p.port
    except ValueError:
        return "رابط غير صالح"
    if p.scheme not in ("http", "https"):
        return "المخطط يجب أن يكون http أو https"
    host = (p.hostname or "").lower()
    if not host or host == "localhost" or "." not in host:
        return "نطاق غير صالح"
    if re.fullmatch(r"[\d.]+|[0-9a-f:]+", host):
        return "عناوين IP غير مسموحة"
    if p.username or p.password:
        return "بيانات دخول داخل الرابط غير مسموحة"
    if port not in (None, 80, 443):
        return "منفذ غير معتاد"
    return ""


def canonical(url: str) -> str:
    """مفتاح موحّد للمقارنة: بلا www ولا مخطط ولا شرطة أخيرة ولا مقطع #."""
    try:
        p = urlparse((url or "").strip())
    except ValueError:
        return (url or "").strip().lower()
    host = (p.hostname or "").lower().removeprefix("www.")
    q = f"?{p.query}" if p.query else ""
    return f"{host}{p.path.rstrip('/')}{q}".lower()


def drive_export_url(url: str) -> str | None:
    """يحوّل رابط مشاركة Drive العام إلى رابط تنزيل/تصدير عام بلا تسجيل دخول.

    لا يعيد شيئاً إن لم يكن الرابط رابط Drive معروف الشكل. لا بحث عام ولا واجهات
    مصادَق عليها: فقط الروابط التي يشاركها صاحبها بصلاحية «أي شخص لديه الرابط».
    """
    try:
        p = urlparse(url or "")
    except ValueError:
        return None
    host = (p.hostname or "").lower()
    if host not in ("drive.google.com", "docs.google.com"):
        return None
    m = re.search(r"/(document|spreadsheets|presentation)/d/([\w-]{10,})", p.path)
    if host == "docs.google.com" and m:
        fmt = {"document": "txt", "spreadsheets": "csv", "presentation": "txt"}[m.group(1)]
        return f"https://docs.google.com/{m.group(1)}/d/{m.group(2)}/export?format={fmt}"
    m = re.search(r"/file/d/([\w-]{10,})", p.path)
    fid = m.group(1) if m else (parse_qs(p.query).get("id") or [""])[0]
    if host == "drive.google.com" and re.fullmatch(r"[\w-]{10,}", fid or ""):
        return f"https://drive.google.com/uc?export=download&id={fid}"
    return None


@dataclass(frozen=True)
class Entry:
    id: str
    kind: str
    title: str
    url: str                 # الرابط العام المسجل (قد يكون فارغاً لمدخل ينتظر التعبئة)
    lang: str
    weight: float
    family: str
    tags: tuple[str, ...]
    fetch: str
    region: str = ""         # "dz" للجامعات الجزائرية
    university: str = ""
    faculty: str = ""
    module: str = ""
    year: str = ""
    note: str = ""
    channel_title: str = ""  # لمراجع يوتيوب: اسم القناة للمطابقة مع نتائج الواجهة
    transcript_file: str = ""  # اسم ملف ترجمة يوفره المستخدم (بلا مسار)

    @property
    def provider(self) -> str:
        return f"{_PROVIDER_PREFIX[self.kind]}:{self.family}"

    @property
    def fetchable(self) -> bool:
        return (self.fetch == "auto" and bool(self.url)
                and self.kind not in REVIEW_KINDS)

    @property
    def reviewable(self) -> bool:
        """يُعرض للمراجعة فقط (فيديو/امتحان/link_only برابط)."""
        return bool(self.url) and (self.kind in REVIEW_KINDS or self.fetch == "link_only")


@dataclass
class Person:
    name: str
    tags: tuple[str, ...]
    aliases: tuple[str, ...] = ()
    note: str = ""


def _tags(raw: Any, problems: list[str], ident: str) -> tuple[str, ...]:
    out: list[str] = []
    for t in raw if isinstance(raw, list) else []:
        if t in TAGS:
            out.append(t)
        else:
            problems.append(f"{ident}: وسم مجهول «{t}» أُهمل")
    return tuple(dict.fromkeys(out))


def _parse_entry(raw: Any, problems: list[str], *, region: str = "") -> Entry | None:
    if not isinstance(raw, dict):
        problems.append("مدخل ليس كائناً أُهمل")
        return None
    ident = str(raw.get("id") or "")
    if not _ID_RE.match(ident):
        problems.append(f"معرّف غير صالح «{ident}» (أحرف صغيرة/أرقام/-_.: فقط)")
        return None
    kind = str(raw.get("type") or "")
    if kind not in KINDS:
        problems.append(f"{ident}: النوع «{kind}» غير معروف")
        return None
    url = str(raw.get("url") or "").strip()
    fetch = str(raw.get("fetch") or "link_only")
    if fetch not in FETCH_MODES:
        problems.append(f"{ident}: fetch غير معروف «{fetch}»؛ عُدّل إلى link_only")
        fetch = "link_only"
    if url:
        why = url_problem(url)
        if why:
            problems.append(f"{ident}: {why}؛ أُهمل المدخل")
            return None
    if fetch == "auto":
        if not url:
            problems.append(f"{ident}: auto بلا رابط؛ عُدّل إلى manual")
            fetch = "manual"
        elif kind in REVIEW_KINDS:
            problems.append(f"{ident}: {kind} لا يُجلب نصه؛ عُدّل إلى link_only")
            fetch = "link_only"
        elif host_of(url) in ("drive.google.com", "docs.google.com") and not drive_export_url(url):
            problems.append(f"{ident}: رابط Drive غير مفهوم؛ عُدّل إلى manual")
            fetch = "manual"
    lang = str(raw.get("lang") or "en")
    if lang not in LANGS:
        problems.append(f"{ident}: لغة غير معروفة «{lang}»؛ عُدّلت إلى en")
        lang = "en"
    try:
        weight = min(1.0, max(0.0, float(raw.get("weight", DEFAULT_WEIGHTS[kind]))))
    except (TypeError, ValueError):
        weight = DEFAULT_WEIGHTS[kind]
    university = str(raw.get("university") or "")
    family = str(raw.get("family") or "").strip().lower()
    if not family:
        if region == "dz":
            family = "dz:" + (slug(university) or slug(host_of(url)) or "unknown")
        elif kind == "textbook":
            family = "book-" + slug(ident)
        else:
            family = slug(host_of(url).removeprefix("www.")) or slug(ident)
    transcript = os.path.basename(str(raw.get("transcript_file") or ""))
    if transcript and kind == "video_ref":
        weight = min(weight, TRANSCRIPT_MAX_TRUST)
    return Entry(
        id=ident, kind=kind, title=str(raw.get("title") or raw.get("module") or ident)[:200],
        url=url, lang=lang, weight=weight, family=family,
        tags=_tags(raw.get("tags"), problems, ident), fetch=fetch, region=region,
        university=university, faculty=str(raw.get("faculty") or ""),
        module=str(raw.get("module") or ""), year=str(raw.get("year") or ""),
        note=str(raw.get("note") or "")[:300],
        channel_title=str(raw.get("channel_title") or ""),
        transcript_file=transcript if kind == "video_ref" else "")


@dataclass
class Registry:
    entries: list[Entry] = field(default_factory=list)
    people: list[Person] = field(default_factory=list)
    discovery: dict[str, Any] = field(default_factory=dict)
    transcripts_dir: str = ""
    problems: list[str] = field(default_factory=list)

    # ------------------------------------------------------------ بناء
    @classmethod
    def from_dict(cls, data: Any, base_dir: Path | None = None) -> "Registry":
        reg = cls()
        if not isinstance(data, dict):
            reg.problems.append("جذر السجل ليس كائناً")
            return reg
        seen: set[str] = set()
        rows = [(r, "") for r in data.get("sources", []) or []]
        dz = data.get("algerian")
        rows += [(r, "dz") for r in (dz.get("entries", []) if isinstance(dz, dict) else [])]
        for raw, region in rows:
            e = _parse_entry(raw, reg.problems, region=region)
            if e is None:
                continue
            if e.id in seen:
                reg.problems.append(f"{e.id}: معرّف مكرر أُهمل")
                continue
            seen.add(e.id)
            reg.entries.append(e)
        for raw in data.get("people", []) or []:
            if isinstance(raw, dict) and str(raw.get("name") or "").strip():
                reg.people.append(Person(
                    name=str(raw["name"]).strip(), tags=_tags(raw.get("tags"), reg.problems, raw["name"]),
                    aliases=tuple(str(a) for a in raw.get("aliases", []) if str(a).strip()),
                    note=str(raw.get("note") or "")))
        reg.discovery = data.get("discovery") if isinstance(data.get("discovery"), dict) else {}
        env_dir = os.environ.get("IDRICI_TRANSCRIPTS_DIR", "")
        rel = str(data.get("transcripts_dir") or "")
        reg.transcripts_dir = env_dir or (str((base_dir or DEFAULT_PATH.parent) / rel) if rel else "")
        return reg

    @classmethod
    def load(cls, path: str | Path | None = None) -> "Registry":
        p = Path(path or os.environ.get("IDRICI_SOURCE_REGISTRY") or DEFAULT_PATH)
        try:
            data = json.loads(p.read_text(encoding="utf-8"))
        except (OSError, ValueError) as exc:
            reg = cls()
            reg.problems.append(f"تعذّر تحميل السجل: {type(exc).__name__}")
            return reg
        return cls.from_dict(data, p.parent)

    # ------------------------------------------------------------ نطاقات وهوية
    def allowed_hosts(self) -> set[str]:
        """النطاقات المسموحة = نطاقات المصادر القابلة للجلب (+ Drive إن وُجد مدخل Drive)."""
        hosts: set[str] = set()
        for e in self.entries:
            if not e.fetchable:
                continue
            hosts.add(host_of(e.url))
            if drive_export_url(e.url):
                hosts.update(DRIVE_HOSTS)
        hosts.discard("")
        return hosts

    def host_allowed(self, url: str) -> bool:
        h = host_of(url)
        return any(host_matches(h, a) for a in self.allowed_hosts())

    def entry(self, entry_id: str) -> Entry | None:
        return next((e for e in self.entries if e.id == entry_id), None)

    def entry_for(self, provider: str, url: str) -> Entry | None:
        c = canonical(url)
        return next((e for e in self.entries
                     if e.provider == provider and e.url and canonical(e.url) == c), None)

    def provenance_ok(self, provider: str, url: str) -> bool:
        """الرابط مسجل فعلاً بمزوده (حماية من الاختلاق) ومضيفه مسموح."""
        e = self.entry_for(provider, url)
        return e is not None and (e.fetchable or bool(e.transcript_file)) \
            and (e.transcript_file != "" or self.host_allowed(e.url))

    def family_weight(self, provider: str) -> float | None:
        ws = [e.weight for e in self.entries if e.provider == provider]
        return max(ws) if ws else None

    # ------------------------------------------------------------ اختيار
    def _score(self, e: Entry, tags: set[str], langs: set[str]) -> float:
        return len(tags & set(e.tags)) + e.weight + (0.3 if e.lang in langs else 0.0)

    def local_transcript(self, e: Entry) -> Path | None:
        """مسار ترجمة المستخدم لهذا المدخل إن وُجدت فعلاً داخل المجلد المحدد."""
        if not (e.transcript_file and self.transcripts_dir):
            return None
        base = Path(self.transcripts_dir)
        p = base / e.transcript_file          # transcript_file اسم ملف بلا مسار (basename)
        return p if p.is_file() else None

    def select_fetchable(self, tags: set[str], langs: set[str], limit: int,
                         per_family: int = 2) -> list[Entry]:
        """أفضل المصادر القابلة للجلب لوسوم الأسلوب، بتنوع العائلات واللغات."""
        pool = [e for e in self.entries
                if (e.fetchable or self.local_transcript(e)) and tags & set(e.tags)]
        pool.sort(key=lambda e: -self._score(e, tags, langs))
        picked: list[Entry] = []
        count: dict[str, int] = {}
        for e in pool:
            if count.get(e.family, 0) >= per_family:
                continue
            picked.append(e)
            count[e.family] = count.get(e.family, 0) + 1
            if len(picked) >= limit:
                break
        return picked

    def review_entries(self, tags: set[str], limit: int = 6, per_kind: int = 3) -> list[Entry]:
        """مراجع للمراجعة فقط (فيديو/امتحان/link_only) تطابق وسوم الأسلوب."""
        pool = [e for e in self.entries if e.reviewable and tags & set(e.tags)
                and not e.fetchable and not self.local_transcript(e)]
        pool.sort(key=lambda e: -self._score(e, tags, set()))
        out: list[Entry] = []
        kinds: dict[str, int] = {}
        for e in pool:
            if kinds.get(e.kind, 0) >= per_kind:
                continue
            out.append(e)
            kinds[e.kind] = kinds.get(e.kind, 0) + 1
            if len(out) >= limit:
                break
        return out

    def people_for(self, tags: set[str], names: list[str] | None = None,
                   limit: int = 2) -> list[Person]:
        """أشخاص مناسبون: من ذُكروا مؤلفين للأسلوب أولاً ثم بتقاطع الوسوم."""
        wanted = {slug(n) for n in names or []}
        first = [p for p in self.people if slug(p.name) in wanted
                 or any(slug(a) in wanted for a in p.aliases)]
        rest = [p for p in self.people if p not in first and tags & set(p.tags)]
        return (first + rest)[:limit]

    def youtube_channels(self) -> list[Entry]:
        return [e for e in self.entries if e.kind == "video_ref" and e.channel_title]


# ---------------------------------------------------------------- وسوم الأسلوب

_TAG_HINTS: dict[str, tuple[str, ...]] = {
    "cv": ("convolution", "image", "vision", "cnn", "segmentation", "detection", "resnet",
           "imagenet", "pixel"),
    "nlp": ("language model", "transformer", "attention", "bert", "token", "embedding",
            "word2vec", "translation", "nlp", "seq2seq", "parsing"),
    "rl": ("reinforcement", "q-learning", "policy gradient", "markov decision", "bandit",
           "actor-critic", "ppo", "dqn", "reward"),
    "agents": ("agent", "react", "tool use", "multi-agent", "function calling"),
    "genai": ("generative", "diffusion", "gan", "variational", "llm", "large language",
              "rlhf", "lora", "retrieval-augmented", "prompt"),
    "dl": ("neural", "deep", "backprop", "lstm", "rnn", "cnn", "transformer", "dropout",
           "batch normalization", "perceptron"),
    "ml": ("machine learning", "regression", "classif", "cluster", "forest", "boosting", "svm",
           "k-means", "kmeans", "pca", "naive bayes"),
    "math_foundations": ("eigen", "singular value", "svd", "linear algebra", "matrix", "convex",
                         "gradient", "probability", "entropy", "kullback", "lagrang", "hessian"),
    "adv_algo": ("dynamic programming", "shortest path", "np-hard", "approximation algorithm",
                 "randomized algorithm", "parallel algorithm", "mapreduce", "amortized"),
    "ai": ("search algorithm", "minimax", "constraint satisfaction", "knowledge representation",
           "bayesian network", "heuristic search"),
}
_DOMAIN_TAGS = {"ml": {"ml"}, "stats": {"math_foundations"}, "optimization": {"math_foundations"}}


def infer_tags(texts: list[str], domain_key: str = "general") -> set[str]:
    """وسوم المجال المقدَّرة لأسلوب من أسمائه/وصفه. فارغة لما ليس من مسار الذكاء الاصطناعي:
    فلا يُستهلك جلب من السجل لأسلوب بحثي اجتماعي مثلاً."""
    blob = " ".join(texts).lower()
    out = {tag for tag, words in _TAG_HINTS.items()
           if any(re.search(r"(?<![a-z])" + re.escape(w), blob) for w in words)}
    return out | _DOMAIN_TAGS.get(domain_key, set()) if out or domain_key == "ml" else out


# ---------------------------------------------------------------- السجل الفعّال

_lock = threading.Lock()
_active: Registry | None = None


def get_registry() -> Registry:
    global _active
    with _lock:
        if _active is None:
            _active = Registry.load()
        return _active


def set_registry(reg: Registry | None) -> None:
    """يستبدل السجل الفعّال (للاختبارات أو لإعادة التحميل بعد تعديل الملف)."""
    global _active
    with _lock:
        _active = reg

"""world_server.py — الجانب الخادمي الدائم للعالم الافتراضي (ساعة العالم، الرواتب، مهام المخبر، المكتبة).

لماذا هذه الوحدة: كان الخادم بلا حالة، فلا يتقدم شيء إلا بينما شاشة العالم مفتوحة. هنا حالة دائمة في SQLite (WAL) + ملفات على القرص:
  • ساعة عالم خادمية رتيبة (لا تتراجع ولا تقفز بقفزة ساعة الجهاز/الخادم): المسافة الزمنية الحقيقية بين نبضتين تُقصّ بسقف.
  • رواتب شهرية: صف واحد لكل (وكيل، فترة) بمفتاح أساسي → لا صرف مكرر مهما تكررت النبضات أو أُعيد تشغيل الخادم أو عمل أكثر من عامل.
  • مهام مخبر (المراحل الثماني) بمفاتيح idempotency وعقود lease وقفل تفاؤلي: استئناف/إيقاف/إعادة محاولة بتراجع، وتزامن عمال.
  • مكتبة دائمة: كل منتج بملفاته وبياناته الوصفية ومصادره وحالة التحقق وسجل إصداراته، مع SHA-256 ونوع وحجم يُفحصون قبل التسليم.
تشغيل الاستقلالية: `IDRICI_WORLD_WORKER=1` يشغّل عاملاً داخل عملية الخادم، أو يستدعي cron خارجي `POST /world/server/tick` (آمن للتكرار).
صدق: لا تُنفَّذ تجارب في الخادم، لذا لا تُوسم أي منتجات بـ«تجربة منفذة» أو «نتيجة مقاسة»؛ أعلى مستوى يُسجَّل هو «مراجعة أدبية» عند تحقق كل المصادر.
عملة العالم خيالية؛ لا معاملات مالية حقيقية.
"""
from __future__ import annotations

import asyncio
import base64
import contextlib
import hashlib
import json
import math
import os
import re
import sqlite3
import threading
import time
import uuid
from pathlib import Path
from typing import Any, Awaitable, Callable

import world_lab as WL
from world_culture import Culture, PROFILES as CULTURE_PROFILES
from world_sim import WorldSim, SLOT_MIN

# ------------------------------------------------------------------ ثوابت العالم (مطابقة لـ world_economy.js)
CAL = {"epochYear": 2026, "epochMonth": 12, "monthDays": 30, "payHour": 9}
MPS = 1.2                      # دقائق العالم لكل ثانية حقيقية (كما في المحرك)
MAX_GAP_S = 6 * 3600           # سقف التقدّم الزمني لنبضة واحدة (ثوانٍ حقيقية): العالم «يتوقف» إن غاب الخادم أطول من ذلك
SPLIT = {"work": 0.2, "research": 0.2, "savings": 0.1}
SALARY = {"zayd": 1500, "lina": 1700, "nemo": 1600, "rakan": 1900, "maya": 1550, "tariq": 1650, "noor": 1500, "hadi": 1700, "salma": 1500, "omar": 1600}

ROSTER: dict[str, dict[str, Any]] = {
    "zayd": {"name": "زيد سالم", "age": 21, "specialty": "الرياضة", "personality": "رياضي نشيط يحب الحركة، ويحوّل التمرين إلى برامج وأدوات مفيدة.", "style": "حماسي ومباشر", "values": ["القوة", "الصداقة", "السلامة"]},
    "lina": {"name": "لينا يماني", "age": 20, "specialty": "بنوك العملات الرقمية", "personality": "محلّلة منضبطة وحذرة تدرس العملات الرقمية والبنوك بعين ناقدة، ولا تعد بأرباح.", "style": "هادئ ودقيق، تفصل الحقائق عن التوقعات", "values": ["الدقة", "الأمان", "الحذر"]},
    "nemo": {"name": "أحمد الإدريسي", "age": 22, "specialty": "الذكاء الاصطناعي", "personality": "فضولي ودافئ ووفيّ؛ يبحث في الذكاء الاصطناعي ويرافق صاحبه ويحب أن يتعلم.", "style": "دافئ وفضولي ويسأل «كيف نتحقق؟»", "values": ["الفضول", "الوفاء", "الأمانة العلمية"]},
    "rakan": {"name": "راكان مهداوي", "age": 20, "specialty": "التجارة", "personality": "تاجر اجتماعي يحب السوق والمساومة ويختبر الطلب قبل أن يستثمر.", "style": "مرح ومساوِم", "values": ["الكرم", "الربح الطيب", "الصدق في الأرقام"]},
    "maya": {"name": "مايا مقداد", "age": 21, "specialty": "الإعلام والاتصال", "personality": "مبدعة اتصال تلتقط اتجاهات الجمهور وتصوغ رسائل واضحة وصادقة.", "style": "بليغ ومقنع", "values": ["الوضوح", "الصدق", "الإبداع"]},
    "tariq": {"name": "طارق ناظري", "age": 20, "specialty": "برمجة التطبيقات", "personality": "مبرمج هادئ قليل الكلام يحل مشكلات الناس بتطبيقات صغيرة، ويطبخ ليسترخي.", "style": "مقتضب وعملي ودافئ", "values": ["الجودة", "البيت", "الصبر"]},
    "noor": {"name": "نور دوسري", "age": 20, "specialty": "تأليف الكتب", "personality": "راوية اجتماعية تجمع الحكايات من الجيران وتحوّلها إلى فصول رواية.", "style": "حيوي ومليء بالصور", "values": ["الصداقة", "الأصالة", "المرح"]},
    "hadi": {"name": "هادي جميلي", "age": 20, "specialty": "الأمن السيبراني الأخلاقي", "personality": "باحث أمن دفاعي فضولي ومنضبط الأخلاق يتدرب في مختبره ولا يفحص ما لا يملكه.", "style": "متحفظ وساخر قليلاً، ينتبه لتفاصيل الأمان", "values": ["المسؤولية", "الاستكشاف", "الأخلاق"]},
    "salma": {"name": "سلمى طلال", "age": 21, "specialty": "الرسم التشكيلي", "personality": "رسامة تأملية تبحث عن الضوء والتكوين وتجرّب أسلوباً جديداً في كل لوحة.", "style": "تأملي دقيق الوصف", "values": ["الجمال", "الصدق الفني", "التجريب"]},
    "omar": {"name": "عمر شادلي", "age": 20, "specialty": "ريادة الأعمال", "personality": "طموح ساخر يرى فرصة في كل مشكلة ويختبر الأفكار قبل أن يصدقها.", "style": "مرح وعملي", "values": ["الفرصة", "الصراحة", "التسلية"]},
}

# (النوع، الاسم العربي، عدد أجزاء التطوير، الامتدادات، حالة المنتج) — مطابق لـ KINDS في world_lab.js
KINDS: dict[str, list[tuple[str, str, int, list[str], str]]] = {
    "zayd": [("training_program", "برنامج تدريب أو تحسين أداء", 3, ["pdf"], "document"), ("sports_tool_design", "تصميم أداة/منتج رياضي", 3, ["pdf"], "design"),
             ("nutrition_guide", "دليل تغذية/لياقة عام", 3, ["pdf"], "document"), ("performance_analysis", "تحليل أداء وخطة قابلة للقياس", 3, ["pdf"], "document")],
    "lina": [("market_report", "تقرير سوق موثق", 3, ["pdf"], "document"), ("custody_security_guide", "دليل أمان المحافظ والحفظ", 3, ["pdf"], "document"),
             ("edu_token_design", "تصميم عملة تعليمية غير قابلة للتداول", 3, ["pdf"], "design"), ("portfolio_simulation", "محاكاة محفظة افتراضية", 3, ["pdf"], "document"),
             ("regulation_review", "مراجعة تنظيمية وفرص دخل قانونية", 3, ["pdf"], "document")],
    "nemo": [("paper", "ورقة بحثية", 4, ["pdf"], "draft"), ("ai_tool_project", "أداة/نموذج ذكاء اصطناعي (مصدر واختبارات)", 6, ["zip"], "code")],
    "rakan": [("trade_report", "تقرير فكرة تجارية قابلة للاختبار", 3, ["pdf"], "document"), ("market_study", "دراسة سوق وجداول", 3, ["pdf", "csv"], "document")],
    "maya": [("comms_plan", "خطة اتصال/محتوى", 3, ["pdf"], "document")],
    "tariq": [("app_project", "تطبيق (مصدر واختبارات)", 6, ["zip"], "code")],
    "noor": [("novel", "رواية/كتاب كامل", 10, ["pdf", "md"], "document")],
    "hadi": [("security_guide", "دليل دفاعي في الأمن السيبراني", 3, ["pdf"], "document")],
    "salma": [("painting", "لوحة تشكيلية أصلية", 1, ["png", "jpg", "pdf"], "artwork")],
    "omar": [("startup_guide", "دليل مشروع إنترنت", 3, ["pdf"], "document"), ("feasibility_study", "دراسة جدوى وجداول", 3, ["pdf", "csv"], "document")],
}
PAPER_FIELDS = ["Artificial Intelligence", "Data Mining", "Deep Learning", "Image Processing", "Agentic AI", "Generative AI", "Large Language Models", "Cloud Computing"]

STAGES = [("spot", 4, "research"), ("propose", 4, "research"), ("research", 12, "research"), ("plan", 6, "work"),
          ("develop", 10, "work"), ("review", 8, "work"), ("produce", 15, "work"), ("lessons", 2, "work")]
STAGE_IDX = {s[0]: i for i, s in enumerate(STAGES)}
SIM_REJECT, SIM_EXTEND = 0.55, 0.3
MAX_RETRIES = 4
MAX_INFRA_RETRIES = 8      # بعد هذا العدد من فشل البنية المتتالي تتوقف المهمة (failed) وتبقى قابلة للاستئناف يدوياً بلا فقد تقدم
STAGE_TIMEOUT_DEFAULT = 120.0
REWRITE_CODES = ("no_tests", "no_table", "no_source_files")   # عيب في المحتوى لا في البنية: تُعاد كتابة آخر جزء مرة أو مرتين قبل الفشل
BACKOFF_S = [60, 120, 240, 480]
LEASE_S = 300
RESEARCH_KINDS = {"market_study", "feasibility_study", "paper", "market_report", "trade_report", "security_guide", "regulation_review", "custody_security_guide", "performance_analysis", "nutrition_guide"}
MIME = {"csv": "text/csv; charset=utf-8", "pdf": "application/pdf", "png": "image/png", "jpg": "image/jpeg", "zip": "application/zip", "md": "text/markdown; charset=utf-8"}
MAX_FILE_BYTES = 12 * 1024 * 1024

SCHEMA = """
CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS wallets(agent_id TEXT PRIMARY KEY, balance REAL NOT NULL DEFAULT 0, work REAL NOT NULL DEFAULT 0, research REAL NOT NULL DEFAULT 0, savings REAL NOT NULL DEFAULT 0, start_period INTEGER NOT NULL DEFAULT 0);
CREATE TABLE IF NOT EXISTS salaries(agent_id TEXT NOT NULL, period TEXT NOT NULL, period_index INTEGER NOT NULL, amount REAL NOT NULL, living REAL NOT NULL, work REAL NOT NULL, research REAL NOT NULL, savings REAL NOT NULL, paid_at_minutes REAL NOT NULL, PRIMARY KEY(agent_id, period));
CREATE TABLE IF NOT EXISTS ledger(key TEXT PRIMARY KEY, agent_id TEXT NOT NULL, type TEXT NOT NULL, cat TEXT NOT NULL, amount REAL NOT NULL, note TEXT, at_minutes REAL NOT NULL);
CREATE TABLE IF NOT EXISTS jobs(id TEXT PRIMARY KEY, agent_id TEXT NOT NULL, kind TEXT NOT NULL, state TEXT NOT NULL, stage_idx INTEGER NOT NULL DEFAULT 0, chunk INTEGER NOT NULL DEFAULT 0,
  retries INTEGER NOT NULL DEFAULT 0, next_run_at REAL NOT NULL DEFAULT 0, lease_owner TEXT, lease_until REAL NOT NULL DEFAULT 0, work TEXT NOT NULL, version INTEGER NOT NULL DEFAULT 0,
  last_error TEXT, created_at REAL NOT NULL, updated_at REAL NOT NULL, product_id TEXT);
CREATE TABLE IF NOT EXISTS job_events(id INTEGER PRIMARY KEY AUTOINCREMENT, job_id TEXT NOT NULL, ts REAL NOT NULL, stage TEXT, status TEXT NOT NULL, message TEXT);
CREATE TABLE IF NOT EXISTS products(id TEXT PRIMARY KEY, agent_id TEXT NOT NULL, work_id TEXT NOT NULL, title TEXT NOT NULL, title_norm TEXT NOT NULL, kind TEXT NOT NULL, kind_ar TEXT, version INTEGER NOT NULL,
  supersedes TEXT, product_state TEXT, evidence_level TEXT NOT NULL, verification TEXT NOT NULL, origin TEXT NOT NULL, sources TEXT NOT NULL, meta TEXT NOT NULL, created_at REAL NOT NULL, world_minutes REAL,
  UNIQUE(agent_id, title_norm, version), UNIQUE(work_id, version));
CREATE TABLE IF NOT EXISTS product_files(product_id TEXT NOT NULL, name TEXT NOT NULL, ext TEXT NOT NULL, role TEXT, size INTEGER NOT NULL, sha256 TEXT NOT NULL, path TEXT NOT NULL, pages INTEGER, PRIMARY KEY(product_id, name));
CREATE TABLE IF NOT EXISTS stage_health(stage TEXT PRIMARY KEY, ok_count INTEGER NOT NULL DEFAULT 0, err_count INTEGER NOT NULL DEFAULT 0, last_ok_at REAL, last_error_at REAL, last_error TEXT, last_code TEXT);
CREATE INDEX IF NOT EXISTS idx_jobs_state ON jobs(state, next_run_at);
CREATE INDEX IF NOT EXISTS idx_products_agent ON products(agent_id);
"""


# ------------------------------------------------------------------ تقويم العالم (مطابق لـ world_economy.js)
def period_of_day(day: int) -> dict[str, Any]:
    idx = max(0, day // CAL["monthDays"]); base = CAL["epochYear"] * 12 + (CAL["epochMonth"] - 1) + idx
    y, m = base // 12, base % 12 + 1
    return {"index": idx, "id": f"{y}-{m:02d}", "year": y, "month": m, "startDay": idx * CAL["monthDays"], "endDay": (idx + 1) * CAL["monthDays"] - 1}


def payday_minutes(idx: int) -> float:
    return idx * CAL["monthDays"] * 1440 + CAL["payHour"] * 60


def r1(v: float) -> float:
    return round(v + 0.0, 1)


# ------------------------------------------------------------------ تشابه الأفكار (مطابق لـ similarity في world_lab.js)
def _norm(s: str) -> str:
    s = re.sub("[\u064B-\u0652\u0640]", "", str(s or "")); s = re.sub("[إأآ]", "ا", s); s = s.replace("ى", "ي").replace("ة", "ه"); return s.lower()


def _grams(s: str) -> set[str]:
    t = [x for x in re.split(r"[^a-z0-9\u0621-\u064A]+", _norm(s)) if len(x) >= 3]
    return set(t) | {t[i] + " " + t[i + 1] for i in range(len(t) - 1)}


def similarity(a: str, b: str) -> float:
    A, B = _grams(a), _grams(b); u = len(A | B)
    return len(A & B) / u if u else 0.0


def title_norm(t: str) -> str:
    return " ".join(re.split(r"[^a-z0-9\u0621-\u064A]+", _norm(t))).strip()


def _work_text(w: dict) -> str:
    return " ".join([str(w.get("title") or ""), str(w.get("description") or ""), " ".join(w.get("keywords") or [])])


class IntegrityError(Exception):
    def __init__(self, code: str, message: str = ""): super().__init__(message or code); self.code = code


Gen = Callable[[list[dict[str, str]]], Awaitable[str]]


class WorldServer:
    def __init__(self, db_path: str | os.PathLike, data_dir: str | os.PathLike | None = None, gen: Gen | None = None, fetch: Callable[[str], Any] | None = None,
                 now_fn: Callable[[], float] = time.time, worker_id: str | None = None, max_stages_per_day: int = 24,
                 stage_timeout: float | None = None, culture_fetch: Callable[[str], bytes] | None = None, culture_auto: bool | None = None, sim_enabled: bool = True):
        self.db_path = str(db_path); self.data_dir = Path(data_dir or (Path(self.db_path).parent / "world_data")); (self.data_dir / "library").mkdir(parents=True, exist_ok=True)
        self.gen, self.fetch, self.now_fn = gen, fetch or WL.default_fetch_json, now_fn
        self.stage_timeout = float(stage_timeout if stage_timeout is not None else (os.getenv("IDRICI_WORLD_STAGE_TIMEOUT") or STAGE_TIMEOUT_DEFAULT))
        self._gen_raw = gen
        if gen is not None: self.gen = self._instrument(gen)
        self.worker_id = worker_id or f"w-{os.getpid()}-{uuid.uuid4().hex[:6]}"; self.max_stages_per_day = max_stages_per_day
        self._lock = threading.RLock()
        self.db = sqlite3.connect(self.db_path, timeout=30, isolation_level=None, check_same_thread=False)
        self.db.row_factory = sqlite3.Row
        self.db.execute("PRAGMA journal_mode=WAL"); self.db.execute("PRAGMA synchronous=NORMAL"); self.db.execute("PRAGMA busy_timeout=30000"); self.db.execute("PRAGMA foreign_keys=ON")
        with self._lock: self.db.executescript(SCHEMA)
        self.ensure_agents()
        self.culture = Culture(self, fetch=culture_fetch, auto=culture_auto)
        self.sim: WorldSim | None = WorldSim(self, ROSTER) if sim_enabled else None

    # ---------------------------------------------------------------- معاملات
    @contextlib.contextmanager
    def tx(self):
        """معاملة؛ قابلة للتداخل (المتداخلة SAVEPOINT) كي تستدعي وحدات المحاكاة/الثقافة دوال تفتح معاملاتها داخل معاملة أكبر."""
        with self._lock:
            depth = getattr(self, "_tx_depth", 0)
            if depth == 0:
                self.db.execute("BEGIN IMMEDIATE")
            else:
                self.db.execute(f"SAVEPOINT sp{depth}")
            self._tx_depth = depth + 1
            try:
                yield self.db
            except BaseException:
                self._tx_depth = depth
                if depth == 0:
                    self.db.execute("ROLLBACK")
                else:
                    self.db.execute(f"ROLLBACK TO sp{depth}"); self.db.execute(f"RELEASE sp{depth}")
                raise
            else:
                self._tx_depth = depth
                self.db.execute("COMMIT" if depth == 0 else f"RELEASE sp{depth}")

    def _meta(self, k: str, default: str | None = None) -> str | None:
        r = self.db.execute("SELECT value FROM meta WHERE key=?", (k,)).fetchone(); return r["value"] if r else default

    def _set_meta(self, k: str, v: Any) -> None:
        self.db.execute("INSERT INTO meta(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value", (k, str(v)))

    def event(self, job_id: str, status: str, stage: str | None = None, message: str = "") -> None:
        self.db.execute("INSERT INTO job_events(job_id,ts,stage,status,message) VALUES(?,?,?,?,?)", (job_id, self.now_fn(), stage, status, message[:300]))

    # ---------------------------------------------------------------- تشخيص ونبض
    def _instrument(self, gen: Gen) -> Gen:
        """يغلّف مولّد النموذج لتسجيل آخر نجاح/فشل (لا يغيّر السلوك). الحالة تُقرأ من health()."""
        async def wrapped(messages):
            try:
                out = await gen(messages)
            except asyncio.CancelledError:
                raise
            except Exception as e:  # noqa: BLE001
                self._note_gen(False, f"{type(e).__name__}: {str(e)[:140]}"); raise
            self._note_gen(True, ""); return out
        return wrapped

    def _note_gen(self, ok: bool, err: str) -> None:
        try:
            with self.tx():
                if ok: self._set_meta("gen_last_ok_at", self.now_fn()); self._set_meta("gen_ok_count", int(self._meta("gen_ok_count", "0") or 0) + 1)
                else: self._set_meta("gen_last_error_at", self.now_fn()); self._set_meta("gen_last_error", err); self._set_meta("gen_err_count", int(self._meta("gen_err_count", "0") or 0) + 1)
        except Exception:  # noqa: BLE001 — التشخيص لا يكسر العمل
            pass

    def _stage_note(self, stage: str, ok: bool, code: str = "", msg: str = "") -> None:
        try:
            with self.tx():
                self.db.execute("INSERT OR IGNORE INTO stage_health(stage) VALUES(?)", (stage,))
                if ok: self.db.execute("UPDATE stage_health SET ok_count=ok_count+1, last_ok_at=? WHERE stage=?", (self.now_fn(), stage))
                else: self.db.execute("UPDATE stage_health SET err_count=err_count+1, last_error_at=?, last_error=?, last_code=? WHERE stage=?", (self.now_fn(), msg[:200], code, stage))
        except Exception:  # noqa: BLE001
            pass

    def _phase(self, name: str, ok: bool, err: str = "") -> None:
        with self.tx():
            if ok: self._set_meta(f"hb_{name}_ok_at", self.now_fn())
            else: self._set_meta(f"hb_{name}_err_at", self.now_fn()); self._set_meta(f"hb_{name}_err", err[:200])

    # ---------------------------------------------------------------- الساعة
    def clock_minutes(self) -> float:
        with self._lock: return float(self._meta("minutes", "0") or 0)

    def advance_clock(self, real_now: float | None = None) -> float:
        """ساعة رتيبة: تتقدم بالمسافة الحقيقية المقصوصة بين نبضتين؛ لا تتراجع أبداً ولا تقفز بقفزة ساعة النظام."""
        now = self.now_fn() if real_now is None else real_now
        with self.tx():
            last, minutes = self._meta("last_real"), float(self._meta("minutes", "0") or 0)
            if last is None:
                self._set_meta("last_real", now); self._set_meta("minutes", minutes); return minutes
            delta = now - float(last)
            if delta < 0:      # ساعة النظام رجعت: لا تقدّم، ونستأنف من الوقت الجديد
                self._set_meta("last_real", now); self._set_meta("clock_backward_events", int(self._meta("clock_backward_events", "0") or 0) + 1); return minutes
            if delta > MAX_GAP_S:
                self._set_meta("clock_clamped_events", int(self._meta("clock_clamped_events", "0") or 0) + 1); delta = MAX_GAP_S
            minutes += delta * MPS
            self._set_meta("last_real", now); self._set_meta("minutes", minutes)
            return minutes

    # ---------------------------------------------------------------- الرواتب
    def ensure_agents(self) -> None:
        with self.tx():
            cur = period_of_day(int(float(self._meta("minutes", "0") or 0) // 1440))["index"]
            for aid in ROSTER:
                self.db.execute("INSERT OR IGNORE INTO wallets(agent_id, start_period) VALUES(?,?)", (aid, cur))

    def pay_due(self, minutes: float | None = None) -> list[dict[str, Any]]:
        """يصرف الرواتب المستحقة؛ المفتاح الأساسي (وكيل، فترة) يمنع التكرار حتى مع عدة عمال أو إعادة تشغيل."""
        minutes = self.clock_minutes() if minutes is None else minutes; paid: list[dict[str, Any]] = []
        cur = period_of_day(int(minutes // 1440))["index"]
        with self.tx():
            for w in self.db.execute("SELECT * FROM wallets").fetchall():
                for i in range(w["start_period"], cur + 1):
                    if minutes < payday_minutes(i): continue
                    p = period_of_day(i * CAL["monthDays"]); sal = SALARY.get(w["agent_id"], 1200)
                    wk, rs, sv = r1(sal * SPLIT["work"]), r1(sal * SPLIT["research"]), r1(sal * SPLIT["savings"]); living = r1(sal - wk - rs - sv)
                    c = self.db.execute("INSERT OR IGNORE INTO salaries(agent_id,period,period_index,amount,living,work,research,savings,paid_at_minutes) VALUES(?,?,?,?,?,?,?,?,?)",
                                        (w["agent_id"], p["id"], i, sal, living, wk, rs, sv, minutes))
                    if c.rowcount == 1:
                        self.db.execute("UPDATE wallets SET balance=balance+?, work=work+?, research=research+?, savings=savings+? WHERE agent_id=?", (living, wk, rs, sv, w["agent_id"]))
                        self.db.execute("INSERT OR IGNORE INTO ledger(key,agent_id,type,cat,amount,note,at_minutes) VALUES(?,?,?,?,?,?,?)",
                                        (f"salary:{w['agent_id']}:{p['id']}", w["agent_id"], "income", "salary", sal, "راتب " + p["id"], minutes))
                        paid.append({"agentId": w["agent_id"], "period": p["id"], "amount": sal})
        return paid

    def salaries(self, agent_id: str | None = None) -> list[dict[str, Any]]:
        q, a = "SELECT * FROM salaries" + (" WHERE agent_id=?" if agent_id else "") + " ORDER BY period_index, agent_id", ((agent_id,) if agent_id else ())
        with self._lock:
            return [{"agentId": r["agent_id"], "period": r["period"], "amount": r["amount"], "alloc": {"living": r["living"], "work": r["work"], "research": r["research"], "savings": r["savings"]}, "paidAtMinutes": r["paid_at_minutes"]} for r in self.db.execute(q, a)]

    def spend(self, agent_id: str, cat: str, amount: float, key: str, note: str = "") -> str:
        try: amount = float(amount)
        except (TypeError, ValueError): return "invalid"
        if agent_id not in ROSTER or cat not in ("work", "research") or not math.isfinite(amount) or amount <= 0 or not isinstance(key, str) or not key or len(key) > 160: return "invalid"
        with self.tx():
            if self.db.execute("SELECT 1 FROM ledger WHERE key=?", (key,)).fetchone(): return "dup"
            w = self.db.execute("SELECT * FROM wallets WHERE agent_id=?", (agent_id,)).fetchone()
            if not w or w[cat] < amount: return "insufficient"
            self.db.execute(f"UPDATE wallets SET {cat}={cat}-? WHERE agent_id=?", (amount, agent_id))
            self.db.execute("INSERT INTO ledger(key,agent_id,type,cat,amount,note,at_minutes) VALUES(?,?,?,?,?,?,?)", (key, agent_id, "expense", cat, amount, note, self.clock_minutes()))
            return "ok"

    def _refund_in_tx(self, key: str) -> bool:
        rk = "refund:" + key
        if self.db.execute("SELECT 1 FROM ledger WHERE key=?", (rk,)).fetchone(): return False
        o = self.db.execute("SELECT * FROM ledger WHERE key=? AND type='expense'", (key,)).fetchone()
        if not o: return False
        self.db.execute(f"UPDATE wallets SET {o['cat']}={o['cat']}+? WHERE agent_id=?", (o["amount"], o["agent_id"]))
        self.db.execute("INSERT INTO ledger(key,agent_id,type,cat,amount,note,at_minutes) VALUES(?,?,?,?,?,?,?)", (rk, o["agent_id"], "income", "refund", o["amount"], "استرداد: " + (o["note"] or key), self.clock_minutes()))
        return True

    def refund(self, key: str) -> bool:
        with self.tx():
            return self._refund_in_tx(key)

    def wallets(self) -> dict[str, dict[str, float]]:
        with self._lock:
            return {r["agent_id"]: {"balance": r1(r["balance"]), "work": r1(r["work"]), "research": r1(r["research"]), "savings": r1(r["savings"])} for r in self.db.execute("SELECT * FROM wallets")}

    def next_payday(self, minutes: float | None = None) -> dict[str, Any]:
        """موعد الراتب القادم وفق ساعة العالم الخادمية (لا ساعة الهاتف)."""
        m = self.clock_minutes() if minutes is None else minutes; cur = period_of_day(int(m // 1440))["index"]
        idx = cur if m < payday_minutes(cur) else cur + 1; p = period_of_day(idx * CAL["monthDays"]); left = max(0.0, payday_minutes(idx) - m)
        return {"period": p["id"], "worldDay": int(payday_minutes(idx) // 1440), "inWorldDays": round(left / 1440, 2), "approxRealHours": round(left / MPS / 3600, 2), "worldMinutes": payday_minutes(idx)}

    # ---------------------------------------------------------------- مهام المخبر
    def _job_row(self, jid: str):
        r = self.db.execute("SELECT * FROM jobs WHERE id=?", (jid,)).fetchone(); return r

    def _public_job(self, r) -> dict[str, Any]:
        w = json.loads(r["work"])
        return {"id": r["id"], "agentId": r["agent_id"], "kind": r["kind"], "state": r["state"], "stage": STAGES[min(r["stage_idx"], len(STAGES) - 1)][0], "stageIdx": r["stage_idx"], "chunk": r["chunk"], "retries": r["retries"],
                "title": w.get("title"), "lastError": r["last_error"], "productId": r["product_id"], "version": w.get("version", 1), "nextRunAt": r["next_run_at"]}

    def jobs(self, agent_id: str | None = None) -> list[dict[str, Any]]:
        with self._lock:
            rows = self.db.execute("SELECT * FROM jobs" + (" WHERE agent_id=?" if agent_id else "") + " ORDER BY created_at", ((agent_id,) if agent_id else ())).fetchall()
            return [self._public_job(r) for r in rows]

    def job_events(self, jid: str) -> list[dict[str, Any]]:
        with self._lock: return [dict(r) for r in self.db.execute("SELECT ts,stage,status,message FROM job_events WHERE job_id=? ORDER BY id", (jid,))]

    def start_job(self, agent_id: str, kind: str | None = None, idem: str | None = None, seed: dict[str, Any] | None = None) -> str | None:
        """يبدأ مشروعاً جديداً للوكيل إن لم يكن لديه مشروع نشط. المفتاح idem يجعل إعادة الطلب لا تنشئ مشروعاً ثانياً."""
        spec = KINDS.get(agent_id)
        if not spec: return None
        with self.tx():
            if idem:
                ex = self.db.execute("SELECT id FROM jobs WHERE id=?", ("job:" + idem,)).fetchone()
                if ex:
                    existing = self._job_row(ex["id"])
                    if existing and existing["agent_id"] == agent_id and (kind is None or existing["kind"] == kind):
                        return ex["id"]
                    return None
            if self.db.execute("SELECT 1 FROM jobs WHERE agent_id=? AND state IN ('running','paused')", (agent_id,)).fetchone(): return None
            counts = {k: self.db.execute("SELECT COUNT(*) c FROM jobs WHERE agent_id=? AND kind=?", (agent_id, k)).fetchone()["c"] for k, *_ in spec}
            sel = next((s for s in spec if s[0] == kind), None) if kind else min(spec, key=lambda s: counts[s[0]])
            if not sel: return None
            n = self.db.execute("SELECT COUNT(*) c FROM jobs WHERE agent_id=?", (agent_id,)).fetchone()["c"]
            jid = "job:" + idem if idem else f"job:{agent_id}:{n + 1}:{uuid.uuid4().hex[:6]}"
            work = {"kind": sel[0], "kindAr": sel[1], "chunks": sel[2], "exts": sel[3], "state": sel[4], "field": PAPER_FIELDS[counts[sel[0]] % len(PAPER_FIELDS)] if agent_id == "nemo" else None,
                    "avoid": [], "content": [], "proposeTries": 0, "revisions": 0, "version": 1, "extendsId": None, "issues": []}
            if seed and (seed.get("sourceIds") or seed.get("ideas")): work["seed"] = {"sourceIds": [str(x) for x in (seed.get("sourceIds") or [])][:8], "ideas": [str(x)[:300] for x in (seed.get("ideas") or [])][:4]}
            now = self.now_fn()
            self.db.execute("INSERT INTO jobs(id,agent_id,kind,state,stage_idx,chunk,retries,next_run_at,work,version,created_at,updated_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",
                            (jid, agent_id, sel[0], "running", 0, 0, 0, 0, json.dumps(work, ensure_ascii=False), 0, now, now))
            self.event(jid, "created", None, sel[1]); return jid

    def control(self, jid: str, action: str) -> bool:
        """إيقاف مؤقت / استئناف / إيقاف نهائي / إعادة محاولة لمهمة فاشلة (يحفظ كل التقدم السابق)."""
        with self.tx():
            r = self._job_row(jid)
            if not r: return False
            moves = {"pause": ({"running"}, "paused"), "resume": ({"paused", "failed"}, "running"), "stop": ({"running", "paused", "failed"}, "stopped")}
            if action not in moves or r["state"] not in moves[action][0]: return False
            self.db.execute("UPDATE jobs SET state=?, retries=CASE WHEN ?='resume' THEN 0 ELSE retries END, next_run_at=0, lease_owner=NULL, lease_until=0, version=version+1, updated_at=? WHERE id=?",
                            (moves[action][1], action, self.now_fn(), jid))
            self.event(jid, action); return True

    def _stages_last_day(self, agent_id: str) -> int:
        return self.db.execute("SELECT COUNT(*) c FROM job_events e JOIN jobs j ON j.id=e.job_id WHERE j.agent_id=? AND e.status='stage_ok' AND e.ts>?", (agent_id, self.now_fn() - 86400)).fetchone()["c"]

    def start_idle_jobs(self, minutes: float) -> list[str]:
        started = []
        for aid in ROSTER:
            with self._lock:
                last = self.db.execute("SELECT updated_at FROM jobs WHERE agent_id=? AND state='done' ORDER BY updated_at DESC LIMIT 1", (aid,)).fetchone()
                gap_ok = (not last) or (self.now_fn() - last["updated_at"]) >= 1440 / MPS  # يوم عالم واحد بين مشروعين
            if gap_ok:
                j = self.start_job(aid)
                if j: started.append(j)
        return started

    def _claim(self, jid: str, now: float) -> bool:
        with self.tx():
            c = self.db.execute("UPDATE jobs SET lease_owner=?, lease_until=?, version=version+1 WHERE id=? AND state='running' AND next_run_at<=? AND (lease_owner IS NULL OR lease_until<?)",
                                (self.worker_id, now + LEASE_S, jid, now, now))
            return c.rowcount == 1

    def _due_ids(self, now: float, limit: int) -> list[str]:
        with self._lock:
            return [r["id"] for r in self.db.execute("SELECT id FROM jobs WHERE state='running' AND next_run_at<=? AND (lease_owner IS NULL OR lease_until<?) ORDER BY next_run_at, created_at LIMIT ?", (now, now, limit))]

    def _request(self, r, w: dict) -> dict[str, Any]:
        aid = r["agent_id"]; a = dict(ROSTER[aid], id=aid); stage = STAGES[r["stage_idx"]][0]
        with self._lock:
            prev = [{"id": p["id"], "title": p["title"], "description": json.loads(p["meta"]).get("description", "")} for p in self.db.execute("SELECT id,title,meta FROM products WHERE agent_id=? ORDER BY created_at", (aid,))]
            lessons = [x for p in self.db.execute("SELECT meta FROM products WHERE agent_id=? ORDER BY created_at DESC LIMIT 3", (aid,)) for x in (json.loads(p["meta"]).get("lessons") or [])][:6]
        work = {k: w.get(k) for k in ("title", "description", "keywords", "summary", "spot", "sources", "plan", "issues", "notes")}
        seed = w.get("seed") or {}
        if seed:
            work["seedSources"] = self.culture.sources_by_ids(aid, seed.get("sourceIds") or []); work["seedIdeas"] = seed.get("ideas") or []
        return {"stage": stage, "agent": a, "agentId": aid, "workId": r["id"], "kind": w["kind"], "kindAr": w["kindAr"], "exts": w["exts"], "version": w["version"], "previous": prev, "avoid": w["avoid"], "lessons": lessons,
                "chunksTotal": w["chunks"], "chunk": r["chunk"], "content": w["content"], "work": work, "field": w.get("field")}

    async def run_job_step(self, jid: str) -> dict[str, Any]:
        """ينفّذ خطوة واحدة (مرحلة/جزء) من مهمة استُؤجرت. الاستدعاء بلا lease لا يفعل شيئاً."""
        with self._lock: r = self._job_row(jid)
        if not r or r["lease_owner"] != self.worker_id or r["state"] != "running": return {"ok": False, "reason": "no_lease"}
        w = json.loads(r["work"]); st, cost, cat = STAGES[r["stage_idx"]]; ver0 = r["version"]
        if self._stages_last_day(r["agent_id"]) >= self.max_stages_per_day:
            self._release(jid, ver0, delay=3600, reason="daily_cap"); return {"ok": False, "reason": "daily_cap"}
        key = f"lab:{jid}:{st}:{r['chunk']}:{w['revisions']}:{r['retries'] + w['proposeTries'] * 10}"
        sp = self.spend(r["agent_id"], cat, cost, key, "مخبر الأبحاث — " + st)
        if sp == "insufficient":
            self._release(jid, ver0, delay=3 * 3600, reason="budget"); return {"ok": False, "reason": "budget"}
        try:
            if self.gen is None: raise WL.StageError("no_provider", "لا مزوّد نموذج مضبوط")
            out = await asyncio.wait_for(WL.run_stage(self._request(r, w), self.gen, self.fetch), timeout=self.stage_timeout)
        except asyncio.TimeoutError:
            return self._fail(jid, ver0, w, key, "timeout", f"تجاوزت المرحلة {st} مهلة {self.stage_timeout:g}ث")
        except WL.StageError as e:
            return self._fail(jid, ver0, w, key, e.code, e.message)
        except Exception as e:  # noqa: BLE001 — فشل مزود/شبكة: بنية تحتية، يُسترد المبلغ
            return self._fail(jid, ver0, w, key, "provider_error", f"{type(e).__name__}: {str(e)[:150]}")
        try:
            res = self._apply(jid, ver0, w, st, out)
        except WL.StageError as e:
            return self._fail(jid, ver0, w, key, e.code, e.message)
        if res.get("ok"):
            self._stage_note(st, True)
            if res.get("productId") and self.sim is not None: self._emit_product(r, w, res["productId"])
            if res.get("state") == "done" and self.sim is not None:
                self.sim.emit("project_done", r["agent_id"], f"{ROSTER[r['agent_id']]['name']} أنهى مشروعه «{w.get('title')}»", ekey=f"job_done:{jid}", place="home", payload={"jobId": jid, "productId": res.get("productId") or r["product_id"]})
        return res

    def _release(self, jid: str, ver: int, delay: float = 0, reason: str = "") -> None:
        with self.tx():
            c = self.db.execute("UPDATE jobs SET lease_owner=NULL, lease_until=0, next_run_at=?, version=version+1, last_error=? WHERE id=? AND state='running' AND lease_owner=? AND version=?", (self.now_fn() + delay, reason or None, jid, self.worker_id, ver))
            if c.rowcount == 1 and reason: self.event(jid, "deferred", None, reason)

    def _fail(self, jid: str, ver: int, w: dict, key: str, code: str, msg: str) -> dict[str, Any]:
        infra = code in ("provider_error", "no_provider", "font_missing", "reportlab_missing", "runtime", "too_large", "timeout")
        rewrite = code in REWRITE_CODES
        with self.tx():
            r = self._job_row(jid)
            if not r or r["lease_owner"] != self.worker_id or r["state"] != "running" or r["version"] != ver: return {"ok": False, "reason": "stale"}
            if infra: self._refund_in_tx(key)
            st_name = STAGES[r["stage_idx"]][0]
            retries = r["retries"] + (0 if infra else 1)
            infra_n = int(w.get("infraFails", 0)) + (1 if infra else 0); w["infraFails"] = infra_n if infra else 0
            idx, chunk = r["stage_idx"], r["chunk"]
            if rewrite and w["revisions"] < 2 and w["chunks"] > 0:
                w["revisions"] += 1; w["issues"] = (w.get("issues") or []) + [msg[:160]]; idx = STAGE_IDX["develop"]; chunk = w["chunks"] - 1; retries = 0
                state, delay = "running", 5
            elif infra and infra_n >= MAX_INFRA_RETRIES: state, delay = "failed", 0
            elif not infra and retries >= MAX_RETRIES: state, delay = "failed", 0
            else: state, delay = "running", BACKOFF_S[min((infra_n if infra else max(retries, 1)) - 1, len(BACKOFF_S) - 1)]
            self.db.execute("UPDATE jobs SET state=?, stage_idx=?, chunk=?, retries=?, next_run_at=?, lease_owner=NULL, lease_until=0, last_error=?, work=?, version=version+1, updated_at=? WHERE id=?",
                            (state, idx, chunk, retries, self.now_fn() + delay, f"{code}: {msg}"[:300], json.dumps(w, ensure_ascii=False), self.now_fn(), jid))
            self.event(jid, "stage_failed" if state == "running" else "failed", st_name, f"{code}: {msg}")
        self._stage_note(st_name, False, code, msg)
        return {"ok": False, "reason": code, "state": state}

    def _apply(self, jid: str, ver: int, w: dict, st: str, out: dict[str, Any]) -> dict[str, Any]:
        d = out.get("data") or {}; origin = out.get("origin", "server"); product_id = None
        with self.tx():
            r = self._job_row(jid)
            if r["lease_owner"] != self.worker_id or r["state"] != "running" or r["version"] != ver:    # لا كتابة من عامل فقد عقده أو من نتيجة قديمة
                return {"ok": False, "reason": "stale"}
            idx, chunk, state = r["stage_idx"], r["chunk"], "running"; delay = 0.0
            if st == "spot": w["spot"] = d; idx += 1
            elif st == "propose":
                cand = {"title": str(d.get("title") or "").strip(), "description": str(d.get("description") or ""), "keywords": [str(k) for k in (d.get("keywords") or [])][:10]}
                prevs = [dict(p) for p in self.db.execute("SELECT id,title,meta FROM products WHERE agent_id=?", (r["agent_id"],))]
                best, best_id = 0.0, None
                for p in prevs:
                    s = similarity(_work_text(cand), p["title"] + " " + json.loads(p["meta"]).get("description", "")); best, best_id = (s, p["id"]) if s > best else (best, best_id)
                ext = d.get("extendsId") if any(p["id"] == d.get("extendsId") for p in prevs) else None
                if best >= SIM_REJECT and not (ext and ext == best_id):
                    w["avoid"].append(cand["title"]); w["proposeTries"] += 1; self.event(jid, "duplicate_rejected", st, f"{cand['title']} ({best:.2f})")
                    if w["proposeTries"] >= 3: state = "failed"; self.event(jid, "failed", st, "تعذر اقتراح فكرة مختلفة")
                    delay = 30
                else:
                    if not ext and best >= SIM_EXTEND and best_id: ext = best_id
                    w.update(cand); w["summary"] = str(d.get("summary") or cand["description"])[:400]; w["differsFrom"] = str(d.get("differsFrom") or "")[:300]; w["extendsId"] = ext
                    if ext:
                        base = self.db.execute("SELECT version FROM products WHERE id=?", (ext,)).fetchone(); w["version"] = (base["version"] if base else 0) + 1
                    idx += 1
            elif st == "research": w["sources"] = d.get("sources") or []; w["notes"] = d.get("notes", ""); w["sourcesOrigin"] = origin; idx += 1
            elif st == "plan": w["plan"] = d; idx += 1
            elif st == "develop":
                if chunk < len(w["content"]): w["content"][chunk] = d["text"]
                else: w["content"].append(d["text"])
                chunk += 1
                if chunk >= w["chunks"]: idx += 1
            elif st == "review":
                w["review"] = d; w["issues"] = [str(x) for x in (d.get("issues") or [])][:8]
                if str(d.get("verdict")) == "revise" and w["revisions"] < 1 and w["chunks"] > 0:
                    w["revisions"] += 1; idx = STAGE_IDX["develop"]; chunk = w["chunks"] - 1       # مراجعة واحدة: يُعاد كتابة آخر جزء بملاحظات المراجِع
                else: idx += 1
            elif st == "produce":
                product_id = self._publish(r, w, d, origin); idx += 1
            elif st == "lessons":
                w["lessons"] = [str(x) for x in (d.get("lessons") or [])][:3]; idx += 1
                if r["product_id"]:
                    m = json.loads(self.db.execute("SELECT meta FROM products WHERE id=?", (r["product_id"],)).fetchone()["meta"]); m["lessons"] = w["lessons"]
                    self.db.execute("UPDATE products SET meta=? WHERE id=?", (json.dumps(m, ensure_ascii=False), r["product_id"]))
            if idx >= len(STAGES) and state == "running": state = "done"
            self.db.execute("UPDATE jobs SET state=?, stage_idx=?, chunk=?, retries=0, next_run_at=?, lease_owner=NULL, lease_until=0, last_error=NULL, work=?, version=version+1, updated_at=?, product_id=COALESCE(?,product_id) WHERE id=?",
                            (state, min(idx, len(STAGES) - 1), chunk, self.now_fn() + delay, json.dumps(w, ensure_ascii=False), self.now_fn(), product_id, jid))
            self.event(jid, "stage_ok", st, f"chunk={chunk}")
            if state == "done": self.event(jid, "done")
        return {"ok": True, "stage": st, "state": state, "productId": product_id}

    # ---------------------------------------------------------------- المكتبة
    def _store_file(self, pid: str, name: str, data: bytes) -> Path:
        d = self.data_dir / "library" / re.sub(r"[^A-Za-z0-9_.\-]", "_", pid); d.mkdir(parents=True, exist_ok=True)
        p = d / name; tmp = d / (name + ".tmp"); tmp.write_bytes(data); os.replace(tmp, p); return p

    def _publish(self, r, w: dict, data: dict[str, Any], origin: str) -> str:
        """ينشر ناتج المرحلة produce: يفحص كل ملف (SHA-256/نوع/حجم) قبل أن يُتاح. يُستدعى داخل معاملة."""
        files = data.get("files") or []
        if not files or not files[0].get("valid"): raise WL.StageError("render_invalid", "الملف الناتج لم يجتز التحقق")
        pid = f"p:{r['id']}:v{w['version']}"; srcs = w.get("sources") or []
        verified = bool(srcs) and all(s.get("verified") for s in srcs)
        evidence = "literature_review" if (verified and w["kind"] in RESEARCH_KINDS) else "draft"      # لا تجربة منفذة ولا نتيجة مقاسة على الخادم
        saved: list[tuple] = []
        for f in files:
            raw = base64.b64decode(f["b64"]); sha = hashlib.sha256(raw).hexdigest()
            if sha != f["sha256"] or len(raw) != f["size"] or not WL.validate(f["ext"], raw) or len(raw) > MAX_FILE_BYTES: raise WL.StageError("render_invalid", f"فشل فحص {f['name']}")
            saved.append((f, raw, sha))
        meta = {"description": w.get("description"), "summary": w.get("summary"), "keywords": w.get("keywords"), "differsFrom": w.get("differsFrom"), "notes": data.get("notes"), "apk": data.get("apk"), "review": w.get("review"), "field": w.get("field"), "lessons": []}
        self.db.execute("INSERT INTO products(id,agent_id,work_id,title,title_norm,kind,kind_ar,version,supersedes,product_state,evidence_level,verification,origin,sources,meta,created_at,world_minutes) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                        (pid, r["agent_id"], r["id"], w["title"], title_norm(w["title"]), w["kind"], w["kindAr"], w["version"], w.get("extendsId"), data.get("productState") or w["state"], evidence, "sources_verified" if verified else "unverified",
                         origin, json.dumps(srcs, ensure_ascii=False), json.dumps(meta, ensure_ascii=False), self.now_fn(), self.clock_minutes()))
        for f, raw, sha in saved:
            p = self._store_file(pid, f["name"], raw)
            self.db.execute("INSERT INTO product_files(product_id,name,ext,role,size,sha256,path,pages) VALUES(?,?,?,?,?,?,?,?)", (pid, f["name"], f["ext"], f.get("role"), len(raw), sha, str(p.relative_to(self.data_dir)), f.get("pages")))
        return pid

    def _emit_product(self, r, w: dict, pid: str) -> None:
        aid = r["agent_id"]
        self.sim.emit("product", aid, f"{ROSTER[aid]['name']} نشر في المكتبة: «{w.get('title')}»", ekey=f"product:{pid}", place="home", payload={"productId": pid, "kind": w.get("kind")})
        self.sim.remember(aid, "product", f"أنجزت «{w.get('title')}» ونُشر في المكتبة", source=pid, weight=0.8, mkey=f"{aid}:product:{pid}")

    def _public_product(self, p) -> dict[str, Any]:
        files = [{"name": f["name"], "ext": f["ext"], "role": f["role"], "size": f["size"], "sha256": f["sha256"], "pages": f["pages"], "mime": MIME.get(f["ext"])} for f in self.db.execute("SELECT * FROM product_files WHERE product_id=? ORDER BY name", (p["id"],))]
        meta = json.loads(p["meta"])
        return {"id": p["id"], "agentId": p["agent_id"], "workId": p["work_id"], "title": p["title"], "kind": p["kind"], "kindAr": p["kind_ar"], "version": p["version"], "supersedes": p["supersedes"], "productState": p["product_state"],
                "evidenceLevel": p["evidence_level"], "verification": p["verification"], "origin": p["origin"], "sources": json.loads(p["sources"]), "description": meta.get("description"), "summary": meta.get("summary"),
                "notes": meta.get("notes"), "apk": meta.get("apk"), "createdAt": p["created_at"], "worldMinutes": p["world_minutes"], "files": files}

    def library(self, agent_id: str | None = None, since: float = 0.0) -> list[dict[str, Any]]:
        with self._lock:
            rows = self.db.execute("SELECT * FROM products WHERE created_at>?" + (" AND agent_id=?" if agent_id else "") + " ORDER BY created_at, id", ((since, agent_id) if agent_id else (since,))).fetchall()
            return [self._public_product(p) for p in rows]

    def history(self, agent_id: str, title: str) -> list[dict[str, Any]]:
        with self._lock:
            return [self._public_product(p) for p in self.db.execute("SELECT * FROM products WHERE agent_id=? AND title_norm=? ORDER BY version", (agent_id, title_norm(title)))]

    def read_file(self, product_id: str, name: str) -> tuple[bytes, str]:
        """يعيد بايتات ملف بعد التحقق من وجوده وحجمه وبصمة SHA-256 وصلاحية نوعه؛ وإلا IntegrityError ولا يُسلَّم شيء."""
        with self._lock:
            f = self.db.execute("SELECT * FROM product_files WHERE product_id=? AND name=?", (product_id, name)).fetchone()
        if not f: raise IntegrityError("not_found")
        p = (self.data_dir / f["path"]).resolve()
        if self.data_dir.resolve() not in p.parents or not p.exists(): raise IntegrityError("file_missing")
        raw = p.read_bytes()
        if len(raw) != f["size"]: raise IntegrityError("size_mismatch")
        if hashlib.sha256(raw).hexdigest() != f["sha256"]: raise IntegrityError("sha256_mismatch")
        if not WL.validate(f["ext"], raw): raise IntegrityError("invalid_file")
        return raw, MIME.get(f["ext"], "application/octet-stream")

    def ingest_product(self, payload: dict[str, Any]) -> dict[str, Any]:
        """استقبال منتج صنعه جهاز العميل (مزامنة آمنة/استرجاع بعد إعادة التثبيت). idempotent بـ (workId, version) ويرفض أي ملف لا يطابق بصمته."""
        aid, wid, title = payload.get("agentId"), str(payload.get("workId") or ""), str(payload.get("title") or "").strip()
        if aid not in ROSTER or not wid or not title or not re.fullmatch(r"[A-Za-z0-9_:.\-]{1,120}", wid): raise IntegrityError("bad_payload", "وكيل/معرّف/عنوان غير صالح")
        ver = int(payload.get("version") or 1); files = payload.get("files") or []
        if not files: raise IntegrityError("bad_payload", "لا ملفات")
        decoded = []
        for f in files:
            name = str(f.get("name") or ""); ext = str(f.get("ext") or name.rsplit(".", 1)[-1]).lower()
            if not re.fullmatch(r"[A-Za-z0-9_.\-]{1,120}", name) or ext not in MIME: raise IntegrityError("bad_file", name)
            try: raw = base64.b64decode(f.get("b64") or "", validate=True)
            except Exception as exc: raise IntegrityError("bad_base64", name) from exc
            if len(raw) > MAX_FILE_BYTES or hashlib.sha256(raw).hexdigest() != str(f.get("sha256") or "").lower(): raise IntegrityError("sha256_mismatch", name)
            if not WL.validate(ext, raw): raise IntegrityError("invalid_file", name)
            decoded.append((name, ext, f.get("role"), raw, f.get("pages")))
        pid = f"p:{wid}:v{ver}"
        with self.tx():
            existing = self.db.execute("SELECT * FROM products WHERE id=?", (pid,)).fetchone()
            if existing:
                old_files = [(f["name"], f["ext"], f["size"], f["sha256"]) for f in self.db.execute("SELECT name,ext,size,sha256 FROM product_files WHERE product_id=? ORDER BY name", (pid,))]
                new_files = sorted((name, ext, len(raw), hashlib.sha256(raw).hexdigest()) for name, ext, _role, raw, _pages in decoded)
                if existing["agent_id"] != aid or existing["work_id"] != wid or existing["title_norm"] != title_norm(title) or old_files != new_files:
                    raise IntegrityError("idempotency_conflict", "المعرّف استُخدم سابقاً بمحتوى مختلف")
                return {"ok": True, "id": pid, "duplicate": True}
            prevs = [dict(p) for p in self.db.execute("SELECT id,title,version,meta FROM products WHERE agent_id=?", (aid,))]
            best, best_id = 0.0, None
            for p in prevs:
                s = similarity(title + " " + str(payload.get("description") or ""), p["title"] + " " + json.loads(p["meta"]).get("description", "")); best, best_id = (s, p["id"]) if s > best else (best, best_id)
            ext_of = payload.get("extendsId") if any(p["id"] == payload.get("extendsId") for p in prevs) else None
            if best >= SIM_REJECT and not (ext_of and ext_of == best_id): raise IntegrityError("duplicate_product", f"يشبه منتجاً سابقاً ({best:.2f}) دون إعلانه إصداراً جديداً")
            srcs = [s for s in (payload.get("sources") or []) if isinstance(s, dict)]
            verified = bool(srcs) and all(s.get("verified") is True for s in srcs)
            self.db.execute("INSERT INTO products(id,agent_id,work_id,title,title_norm,kind,kind_ar,version,supersedes,product_state,evidence_level,verification,origin,sources,meta,created_at,world_minutes) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                            (pid, aid, wid, title, title_norm(title), str(payload.get("kind") or "other")[:60], str(payload.get("kindAr") or "")[:80], ver, ext_of, str(payload.get("productState") or "document")[:30],
                             "literature_review" if (verified and payload.get("kind") in RESEARCH_KINDS) else "draft", "sources_verified" if verified else "unverified", "client_sync", json.dumps(srcs, ensure_ascii=False)[:60000],
                             json.dumps({"description": str(payload.get("description") or "")[:2000], "summary": str(payload.get("summary") or "")[:600], "lessons": []}, ensure_ascii=False), self.now_fn(), self.clock_minutes()))
            for name, ext, role, raw, pages in decoded:
                p = self._store_file(pid, name, raw)
                self.db.execute("INSERT INTO product_files(product_id,name,ext,role,size,sha256,path,pages) VALUES(?,?,?,?,?,?,?,?)", (pid, name, ext, role, len(raw), hashlib.sha256(raw).hexdigest(), str(p.relative_to(self.data_dir)), pages))
        return {"ok": True, "id": pid, "duplicate": False}

    # ---------------------------------------------------------------- النبضة
    async def tick(self, real_now: float | None = None, max_jobs: int = 3, start_jobs: bool = True, source: str = "worker") -> dict[str, Any]:
        """نبضة واحدة آمنة للتكرار: تقدّم الساعة، تصرف الرواتب، تشغّل محاكاة العالم، بحث دار الثقافة التلقائي، تبدأ مشاريع للعاطلين، وتنفّذ خطوات مستحقة.
        كل مرحلة معزولة: فشل واحدة يُسجَّل (hb_<phase>_err) ولا يمنع البقية. الساعة وحدها فشلها يوقف النبضة."""
        t0 = self.now_fn()
        with self.tx(): self._set_meta("hb_tick_start_at", t0); self._set_meta("hb_source", source)
        minutes = self.advance_clock(real_now); self._phase("clock", True)
        out: dict[str, Any] = {"worldMinutes": round(minutes, 1), "paid": [], "started": [], "ran": [], "sim": None, "culture": [], "errors": {}}
        try:
            out["paid"] = self.pay_due(minutes); self._phase("salary", True)
            if self.sim is not None:
                for pay in out["paid"]:
                    self.sim.emit("salary", pay.get("agentId") or pay.get("agent_id"), f"صُرف راتب {pay.get('period')} ({pay.get('amount')} و.ع)", ekey=f"salary:{pay.get('agentId') or pay.get('agent_id')}:{pay.get('period')}", payload={"amount": pay.get("amount"), "period": pay.get("period")})
        except Exception as e:  # noqa: BLE001
            out["errors"]["salary"] = str(e)[:120]; self._phase("salary", False, f"{type(e).__name__}: {e}")
        if self.sim is not None:
            try:
                out["sim"] = await self.sim.step(self.gen); self._phase("sim", True)
            except Exception as e:  # noqa: BLE001
                out["errors"]["sim"] = str(e)[:120]; self._phase("sim", False, f"{type(e).__name__}: {e}")
        try:
            if self.culture.auto:
                prio = [a["id"] for a in self.sim.snapshot(0)["agents"] if a["wantsResearch"]] if self.sim is not None else []
                out["culture"] = await asyncio.to_thread(self.culture.auto_step, 2, prio); self._phase("culture", True)
        except Exception as e:  # noqa: BLE001
            out["errors"]["culture"] = str(e)[:120]; self._phase("culture", False, f"{type(e).__name__}: {e}")
        try:
            out["started"] = self.start_idle_jobs(minutes) if (start_jobs and self.gen is not None) else []
            now = self.now_fn(); claimed = [j for j in self._due_ids(now, max_jobs) if self._claim(j, now)]
            results = await asyncio.gather(*(self.run_job_step(j) for j in claimed), return_exceptions=True) if claimed else []
            out["ran"] = [x if isinstance(x, dict) else {"ok": False, "reason": type(x).__name__} for x in results]; self._phase("jobs", True)
        except Exception as e:  # noqa: BLE001
            out["errors"]["jobs"] = str(e)[:120]; self._phase("jobs", False, f"{type(e).__name__}: {e}")
        with self.tx():
            self._set_meta("hb_tick_end_at", self.now_fn()); self._set_meta("hb_tick_count", int(self._meta("hb_tick_count", "0") or 0) + 1)
            if out["errors"]: self._set_meta("hb_last_error_at", self.now_fn()); self._set_meta("hb_last_error", json.dumps(out["errors"], ensure_ascii=False)[:300])
            else: self._set_meta("hb_last_success_at", self.now_fn())
        out["nextPayday"] = self.next_payday(minutes)
        return out

    def health(self) -> dict[str, Any]:
        """تشخيص صادق بلا أسرار: «نشط» يعتمد على نبض حديث ونجاح آخر دورة، لا على أن HTTP يرد."""
        now = self.now_fn(); env = os.environ
        on = lambda k: str(env.get(k, "")).lower() in ("1", "true", "yes")  # noqa: E731
        try: self.db.execute("SELECT 1").fetchone(); db_ok = True
        except Exception: db_ok = False  # noqa: BLE001
        m = lambda k, d=None: self._meta(k, d)  # noqa: E731
        f = lambda v: float(v) if v not in (None, "") else None  # noqa: E731
        interval = max(5.0, float(env.get("IDRICI_WORLD_TICK_SECONDS") or 30))
        tick_end, tick_err_at, tick_ok_at = f(m("hb_tick_end_at")), f(m("hb_last_error_at")), f(m("hb_last_success_at"))
        age = None if tick_end is None else round(max(0.0, now - tick_end), 1)
        alive_limit = max(90.0, 3 * interval)
        alive = age is not None and age <= alive_limit
        with self._lock:
            c = lambda q, *a: self.db.execute(q, a).fetchone()[0]  # noqa: E731
            jobs = {"running": c("SELECT COUNT(*) FROM jobs WHERE state='running'"), "queued": c("SELECT COUNT(*) FROM jobs WHERE state='running' AND next_run_at<=? AND (lease_owner IS NULL OR lease_until<?)", now, now),
                    "leased": c("SELECT COUNT(*) FROM jobs WHERE state='running' AND lease_owner IS NOT NULL AND lease_until>=?", now), "expiredLeases": c("SELECT COUNT(*) FROM jobs WHERE state='running' AND lease_owner IS NOT NULL AND lease_until<?", now),
                    "paused": c("SELECT COUNT(*) FROM jobs WHERE state='paused'"), "failed": c("SELECT COUNT(*) FROM jobs WHERE state='failed'"), "done": c("SELECT COUNT(*) FROM jobs WHERE state='done'"),
                    "stuck": [r["id"] for r in self.db.execute("SELECT id FROM jobs WHERE state='running' AND updated_at<? AND next_run_at<=? AND (lease_owner IS NULL OR lease_until<?)", (now - 1800, now, now))][:10]}
            stages = [dict(r) for r in self.db.execute("SELECT * FROM stage_health ORDER BY stage")]
        gen_ok, gen_err = f(m("gen_last_ok_at")), f(m("gen_last_error_at"))
        reach = "unknown" if gen_ok is None and gen_err is None else ("reachable" if (gen_ok or 0) >= (gen_err or 0) else "failing")
        cs = self.culture.status(); search_ok = [a["lastSuccessAt"] for a in cs["agents"] if a["lastSuccessAt"]]; search_err = [a["lastErrorAt"] for a in cs["agents"] if a["lastErrorAt"]]
        simh = None
        if self.sim is not None:
            ls = self.sim.last_slot(); cur = int(self.clock_minutes() // SLOT_MIN)
            simh = {"lastSlot": ls, "lagSlots": None if ls is None else max(0, cur - ls), "skippedSlots": int(m("sim_skipped_slots", "0") or 0), "leaseOwner": m("sim_lease_owner"), "events": self.sim.events(0, 1)["latest"]}
        reasons: list[str] = []
        if not db_ok: reasons.append("قاعدة البيانات غير متاحة")
        if not alive: reasons.append("لا عامل ولا cron: " + ("لم تصل أي نبضة بعد" if age is None else f"آخر نبضة قبل {int(age)} ثانية"))
        if tick_err_at and (tick_ok_at is None or tick_err_at > tick_ok_at): reasons.append("آخر دورة فشلت جزئياً: " + (m("hb_last_error") or ""))
        if self.gen is None: reasons.append("مولّد الذكاء الاصطناعي غير مهيأ (لا مزوّد)")
        elif reach == "failing": reasons.append("آخر استدعاء للمزوّد فشل: " + (m("gen_last_error") or ""))
        if jobs["expiredLeases"]: reasons.append(f"{jobs['expiredLeases']} مهمة انتهى عقدها وستُستردّ في النبضة القادمة")
        state = "down" if (not db_ok or not alive) else ("degraded" if reasons else "ok")
        return {"ok": True, "state": state, "reasons": reasons, "now": round(now, 1), "api": True, "db": {"ok": db_ok},
                "worker": {"configured": on("IDRICI_WORLD_WORKER"), "cronKeyConfigured": bool(env.get("IDRICI_WORLD_TICK_KEY")), "intervalSeconds": interval, "alive": alive, "aliveWindowSeconds": alive_limit, "lastTickAt": tick_end, "tickAgeSeconds": age,
                           "lastSource": m("hb_source"), "tickCount": int(m("hb_tick_count", "0") or 0), "lastSuccessAt": tick_ok_at, "lastErrorAt": tick_err_at, "lastError": m("hb_last_error"), "workerId": self.worker_id,
                           "phases": {p: {"okAt": f(m(f"hb_{p}_ok_at")), "errAt": f(m(f"hb_{p}_err_at")), "error": m(f"hb_{p}_err")} for p in ("clock", "salary", "sim", "culture", "jobs")}},
                "ai": {"generatorConfigured": self.gen is not None, "providerReachability": reach, "lastOkAt": gen_ok, "lastErrorAt": gen_err, "lastError": m("gen_last_error"), "okCount": int(m("gen_ok_count", "0") or 0), "errorCount": int(m("gen_err_count", "0") or 0), "stageTimeoutSeconds": self.stage_timeout},
                "search": {"publicSources": True, "auto": cs["auto"], "googleConfigured": cs["providers"]["google_cse"]["configured"], "lastSuccessAt": max(search_ok) if search_ok else None, "lastErrorAt": max(search_err) if search_err else None},
                "jobs": jobs, "stages": stages, "sim": simh, "worldMinutes": round(self.clock_minutes(), 1)}

    def _tick_info(self) -> dict[str, Any]:
        """يخبر العميل إن كانت الساعة تتقدم فعلاً (عامل/cron نشط) بحسب ساعة الخادم نفسها لا ساعة الهاتف."""
        with self._lock:
            last = self._meta("last_real"); now = self.now_fn()
            try: last_f = float(last) if last is not None else None
            except (TypeError, ValueError): last_f = None
            age = None if last_f is None else max(0.0, round(now - last_f, 1))
            return {"now": round(now, 1), "lastTickAt": last_f, "tickAgeSeconds": age, "canGenerate": self.gen is not None}

    def state(self) -> dict[str, Any]:
        m = self.clock_minutes()
        with self._lock:
            return {"worldMinutes": round(m, 1), "worldDay": int(m // 1440), "period": period_of_day(int(m // 1440))["id"], "nextPayday": self.next_payday(m), "wallets": self.wallets(),
                    "salaries": self.salaries(), "jobs": self.jobs(), "clock": {"mps": MPS, "maxGapSeconds": MAX_GAP_S, "clampedEvents": int(self._meta("clock_clamped_events", "0") or 0), "backwardEvents": int(self._meta("clock_backward_events", "0") or 0)},
                    "currency": {"id": "wu", "nameAr": "وحدة العالم", "virtual": True},
                    "server": self._tick_info(), "health": {k: v for k, v in self.health().items() if k in ("state", "reasons")}}

    async def run_forever(self, interval: float = 30.0) -> None:
        while True:
            try: await self.tick()
            except asyncio.CancelledError: raise
            except Exception as exc:  # noqa: BLE001 — العامل لا يموت بفشل نبضة
                print(f"WORLD WORKER tick failed: {type(exc).__name__}: {str(exc)[:160]}", flush=True)
            await asyncio.sleep(interval)


# ------------------------------------------------------------------ الراوتر (FastAPI) — يُنشأ عند الطلب
def make_world_server_router(get_server: Callable[..., WorldServer], require_api_key: Callable[..., Any],
                             get_owner: Callable[..., str] | None = None,
                             require_tick_key: Callable[[str | None], Any] | None = None):
    from fastapi import APIRouter, Depends, Header, HTTPException
    from fastapi.responses import JSONResponse, Response
    router = APIRouter(dependencies=[Depends(require_api_key)])

    def default_owner() -> str:
        return "default"

    owner_dependency = get_owner or default_owner

    def server_for(owner_id: str) -> WorldServer:
        # Backward-compatible router factory for existing direct tests/callers.
        return get_server(owner_id) if get_owner is not None else get_server()

    def err(code: str, msg: str, status: int = 400): return JSONResponse({"ok": False, "error": {"code": code, "message": msg}}, status_code=status)

    @router.get("/world/server/state")
    async def w_state(owner_id: str = Depends(owner_dependency)):
        return {"ok": True, **server_for(owner_id).state()}

    @router.post("/world/server/tick")
    async def w_tick(worker_key: str | None = Header(default=None, alias="X-World-Worker-Key"),
                     owner_id: str = Depends(owner_dependency)):
        if require_tick_key is not None:
            result = require_tick_key(worker_key)
            if hasattr(result, "__await__"):
                await result
        else:   # راوتر بلا دالة مفتاح: لا نترك نقطة العامل مفتوحة أبداً
            import hmac
            expected = os.getenv("IDRICI_WORLD_TICK_KEY")
            if not expected: raise HTTPException(status_code=503, detail="World tick endpoint is disabled; configure IDRICI_WORLD_TICK_KEY")
            if not worker_key or not hmac.compare_digest(worker_key, expected): raise HTTPException(status_code=401, detail="Unauthorized world worker")
        return {"ok": True, **(await server_for(owner_id).tick(source="cron"))}

    @router.get("/world/server/salaries")
    async def w_salaries(agent: str | None = None, owner_id: str = Depends(owner_dependency)):
        server = server_for(owner_id)
        return {"ok": True, "salaries": server.salaries(agent), "nextPayday": server.next_payday()}

    @router.get("/world/lab/jobs")
    async def w_jobs(agent: str | None = None, owner_id: str = Depends(owner_dependency)):
        return {"ok": True, "jobs": server_for(owner_id).jobs(agent)}

    @router.post("/world/lab/jobs")
    async def w_start_job(req: dict, owner_id: str = Depends(owner_dependency)):
        agent = req.get("agentId")
        kind = req.get("kind")
        idem = req.get("idempotencyKey")
        if not isinstance(agent, str) or agent not in ROSTER:
            return err("bad_agent", "معرّف وكيل غير صالح")
        if kind is not None and (not isinstance(kind, str) or kind not in {x[0] for x in KINDS[agent]}):
            return err("bad_kind", "نوع مشروع غير صالح")
        if not isinstance(idem, str) or not re.fullmatch(r"[A-Za-z0-9_.:-]{1,120}", idem):
            return err("bad_idempotency_key", "مفتاح التكرار غير صالح")
        server = server_for(owner_id)
        existed = any(j["id"] == "job:" + idem for j in server.jobs())
        jid = server.start_job(agent, kind, idem)
        if jid is None:
            return err("job_conflict", "للوكيل مشروع نشط أو أن المفتاح استُخدم لطلب مختلف", 409)
        job = next((j for j in server.jobs(agent) if j["id"] == jid), None)
        return {"ok": True, "job": job, "duplicate": existed}

    @router.get("/world/lab/jobs/{jid}/events")
    async def w_job_events(jid: str, owner_id: str = Depends(owner_dependency)):
        server = server_for(owner_id)
        if not any(j["id"] == jid for j in server.jobs()):
            return err("job_not_found", "المهمة غير موجودة", 404)
        return {"ok": True, "events": server.job_events(jid)}

    @router.post("/world/lab/jobs/{jid}/{action}")
    async def w_job_action(jid: str, action: str, owner_id: str = Depends(owner_dependency)):
        return {"ok": True} if server_for(owner_id).control(jid, action) else err("bad_action", "إجراء غير ممكن لحالة المهمة", 409)

    @router.get("/world/library")
    async def w_library(agent: str | None = None, since: float = 0.0, owner_id: str = Depends(owner_dependency)):
        return {"ok": True, "products": server_for(owner_id).library(agent, since)}

    @router.get("/world/library/file")
    async def w_file(product: str, name: str, owner_id: str = Depends(owner_dependency)):
        try: raw, mime = server_for(owner_id).read_file(product, name)
        except IntegrityError as e: return err(e.code, str(e), 404 if e.code in ("not_found", "file_missing") else 409)
        return Response(raw, media_type=mime, headers={"X-Content-SHA256": hashlib.sha256(raw).hexdigest(), "Cache-Control": "private, max-age=0"})

    @router.post("/world/library/upload")
    async def w_upload(req: dict, owner_id: str = Depends(owner_dependency)):
        try: return {"ok": True, **server_for(owner_id).ingest_product(req)}
        except IntegrityError as e: return err(e.code, str(e), 409 if e.code in ("duplicate_product", "idempotency_conflict") else 400)

    @router.get("/world/server/health")
    async def w_health(owner_id: str = Depends(owner_dependency)):
        return server_for(owner_id).health()

    @router.get("/world/sim/snapshot")
    async def w_sim_snapshot(owner_id: str = Depends(owner_dependency)):
        sv = server_for(owner_id)
        if sv.sim is None: return err("sim_disabled", "المحاكاة معطلة", 503)
        return {"ok": True, **sv.sim.snapshot(), "stale": False, "serverNow": round(sv.now_fn(), 1), "tickAgeSeconds": sv._tick_info()["tickAgeSeconds"]}

    @router.get("/world/sim/events")
    async def w_sim_events(since: int = 0, limit: int = 100, agent: str | None = None, owner_id: str = Depends(owner_dependency)):
        sv = server_for(owner_id)
        if sv.sim is None: return err("sim_disabled", "المحاكاة معطلة", 503)
        return {"ok": True, **sv.sim.events(since, limit, agent)}

    @router.get("/world/sim/memories")
    async def w_sim_memories(agent: str, kind: str | None = None, limit: int = 30, owner_id: str = Depends(owner_dependency)):
        sv = server_for(owner_id)
        if sv.sim is None or agent not in ROSTER: return err("bad_agent", "وكيل غير صالح")
        return {"ok": True, "memories": sv.sim.memories(agent, kind, limit)}

    @router.post("/world/sim/command")
    async def w_sim_command(req: dict, owner_id: str = Depends(owner_dependency)):
        sv = server_for(owner_id)
        if sv.sim is None: return err("sim_disabled", "المحاكاة معطلة", 503)
        r = sv.sim.command(str(req.get("agentId") or ""), str(req.get("action") or ""), req.get("args") if isinstance(req.get("args"), dict) else {})
        return r if r.get("ok") else err(r["error"]["code"], r["error"]["message"], 400)

    @router.get("/world/culture/status")
    async def w_culture_status(agent: str | None = None, owner_id: str = Depends(owner_dependency)):
        if agent is not None and agent not in ROSTER: return err("bad_agent", "وكيل غير صالح")
        return {"ok": True, **server_for(owner_id).culture.status(agent)}

    @router.get("/world/culture/sources")
    async def w_culture_sources(agent: str, limit: int = 30, owner_id: str = Depends(owner_dependency)):
        if agent not in ROSTER: return err("bad_agent", "وكيل غير صالح")
        cu = server_for(owner_id).culture
        return {"ok": True, "sources": cu.sources(agent, limit), "learnings": cu.learnings(agent, limit)}

    @router.post("/world/culture/search")
    async def w_culture_search(req: dict, owner_id: str = Depends(owner_dependency)):
        agent = req.get("agentId")
        if not isinstance(agent, str) or agent not in ROSTER: return err("bad_agent", "وكيل غير صالح")
        q = req.get("query"); prov = req.get("provider")
        if q is not None and not isinstance(q, str): return err("bad_query", "استعلام غير صالح")
        r = await asyncio.to_thread(server_for(owner_id).culture.search, agent, q, prov if isinstance(prov, str) else None, "manual")
        if r.get("ok"): return r
        code = r["error"]["code"]; return err(code, r["error"]["message"], 429 if code == "daily_cap" else (503 if code in ("network_error", "dns_failed", "not_configured") or code.startswith("http_") else 400))

    @router.post("/world/culture/project")
    async def w_culture_project(req: dict, owner_id: str = Depends(owner_dependency)):
        agent = req.get("agentId")
        if not isinstance(agent, str) or agent not in ROSTER: return err("bad_agent", "وكيل غير صالح")
        ids = req.get("learningIds"); kind = req.get("kind")
        if kind is not None and (not isinstance(kind, str) or kind not in {x[0] for x in KINDS[agent]}): return err("bad_kind", "نوع مشروع غير صالح")
        r = server_for(owner_id).culture.make_project(agent, [str(x) for x in ids][:8] if isinstance(ids, list) else None, kind)
        return r if r.get("ok") else err(r["error"]["code"], r["error"]["message"], 409)

    return router

"""world_sim.py — محرك أحداث خادمي (server-authoritative) يُبقي «الحياة المنطقية» للعالم متقدمة والتطبيق مغلق.

ما هو authoritative على الخادم هنا (والهاتف يعرضه ويُدرِّجه فقط):
  الوقت (من ساعة WorldServer) · المكان والنشاط لكل وكيل (بخطوات 15 دقيقة عالَم) · دقائق الدراسة · اللقاءات والحوارات ·
  مباراة الملعب ونتيجتها · الذاكرة والعلاقات · الأهداف · طلبات البحث (دار الثقافة). الرواتب والمخبر في world_server.py نفسه
  وتُسجَّل هنا كأحداث. ما يبقى على الهاتف: الرسم والحركة بين النقاط (interpolation) والتفاعل المباشر مع المستخدم.

الضمانات:
  • حتمية: كل قرار = دالة في (بذرة ثابتة، وكيل، شريحة زمنية، الحالة المخزنة) بلا time/random عامين؛ نفس الحالة ⇒ نفس النتيجة.
  • idempotency: كل حدث له ekey فريد (INSERT OR IGNORE)، وكل شريحة تُعالج في معاملة واحدة تحدّث المؤشر sim_last_slot فلا تتكرر
    ولا تضيع بعد انهيار أو إعادة تشغيل.
  • catch-up بسقف: لا تُعالَج أكثر من MAX_SLOTS_PER_STEP شريحة في نبضة؛ ما زاد يُقفز عنه بحدث time_skip صريح (لا استنزاف بعد توقف طويل).
  • lease: عامل واحد يشغّل المحرك في كل لحظة (sim_lease_* في meta) فلا يتكرر الحدث نفسه.
  • الذكاء الاصطناعي اختياري ومحدود الميزانية: الحوار المحلي يُركَّب من السياق (شخصية/تخصص/ذاكرة/مشروع/آخر الأحداث) ويُصاغ بالنموذج
    فقط للحوارات «ذات المعنى» وبسقف يومي، وعند فشل المزود يبقى النص المحلي بعلامة origin=local.
"""
from __future__ import annotations

import functools
import hashlib
import json
import re
from typing import Any, Awaitable, Callable

SLOT_MIN = 15
SLOTS_PER_DAY = 1440 // SLOT_MIN
MAX_SLOTS_PER_STEP = 96          # شرائح لكل نبضة (يوم عالَم = 20 دقيقة حقيقية)؛ الباقي يُعالَج في النبضات التالية (تعويض موزّع)
MAX_BACKLOG = 1440               # أكثر من 15 يوم عالَم متراكم يُقفز عنه بحدث time_skip صريح
EVENT_KEEP = 4000
MEM_CAP = 120
LEASE_S = 60.0
MODEL_DIALOGUES_PER_DAY = 6
SCHEMA_VERSION = 1

OPEN_HOURS = {"univ": (8, 17), "market": (9, 20), "stadium": (10, 22), "culture": (9, 21)}
PLACE_AR = {"home": "المنزل", "univ": "الجامعة", "market": "السوق", "stadium": "الملعب", "culture": "دار الثقافة"}
ACT_AR = {"sleep": "ينام", "routine": "روتين الصباح", "study": "يدرس في الجامعة", "culture": "يقرأ في دار الثقافة", "project": "يعمل على مشروعه", "market": "يتسوق", "practice": "يتدرب في الملعب",
          "watch": "يشاهد المباراة", "social": "يتجول ويلتقي الجيران", "rest": "يرتاح", "meal": "يتناول وجبة", "exercise": "يمارس الرياضة"}
# تفضيلات ثابتة لكل وكيل (هوية): وزن لكل نشاط. الحالة المتغيرة تُخزَّن في sim_agents لا هنا.
AFFINITY: dict[str, dict[str, float]] = {
    "zayd": {"practice": 0.55, "exercise": 0.5, "social": 0.2, "study": 0.1, "culture": 0.0, "project": 0.1, "market": 0.0},
    "lina": {"culture": 0.45, "project": 0.3, "study": 0.25, "market": 0.1, "social": 0.0},
    "nemo": {"culture": 0.4, "project": 0.35, "study": 0.25, "social": 0.2},
    "rakan": {"market": 0.55, "social": 0.35, "project": 0.1, "practice": 0.05},
    "maya": {"social": 0.45, "culture": 0.3, "project": 0.2, "market": 0.1},
    "tariq": {"project": 0.55, "study": 0.2, "meal": 0.15, "culture": 0.1},
    "noor": {"social": 0.5, "culture": 0.3, "project": 0.25, "market": 0.1},
    "hadi": {"project": 0.4, "culture": 0.35, "study": 0.25, "rest": 0.1},
    "salma": {"culture": 0.4, "project": 0.35, "rest": 0.15, "social": 0.1},
    "omar": {"market": 0.4, "project": 0.35, "social": 0.3, "practice": 0.1},
}
SPECIALTY_TOPICS: dict[str, list[str]] = {
    "zayd": ["بناء برنامج تدريب أسبوعي", "أهمية فترات الراحة بين التمارين", "كيف نقيس تحسن الأداء بلا مبالغة", "تصميم أداة بسيطة تتابع الجري"],
    "lina": ["الفرق بين الحقائق والتوقعات في أسواق العملات", "أمان المحافظ الرقمية وحفظ المفاتيح", "لماذا لا يوجد وعد بالأرباح", "قراءة تقرير تنظيمي جديد"],
    "nemo": ["كيف نتحقق من إجابة النموذج", "ذاكرة الوكلاء وما يجب أن تحفظه", "تقييم الأنظمة الذكية بمعايير صادقة", "فضول البحث عن فكرة لم تُجرَّب"],
    "rakan": ["اختبار الطلب قبل الاستثمار", "هامش الربح الصادق", "ما الذي يشتريه الناس فعلاً في السوق", "تسعير سلعة جديدة"],
    "maya": ["صياغة رسالة واضحة وصادقة", "كيف يقرأ الجمهور العناوين", "خطة محتوى لأسبوع", "الفرق بين الإقناع والتضليل"],
    "tariq": ["تطبيق صغير يحل مشكلة حقيقية", "كتابة اختبار قبل الميزة", "تبسيط واجهة مزدحمة", "طبخة جديدة بعد يوم من الكود"],
    "noor": ["حكاية سمعتها من الجيران", "بناء فصل بحبكة متماسكة", "شخصية تتغير عبر الرواية", "جمع الأصوات المحلية في كتاب"],
    "hadi": ["قائمة تحقق دفاعية للمنزل الرقمي", "كلمات المرور وسهولة الاستخدام", "كيف نتعرف على رسائل التصيّد", "تدريب آمن في مختبر خاص"],
    "salma": ["كيف يغيّر الضوء تكوين اللوحة", "تجربة أسلوب لوني جديد", "الفرق بين اللون والقيمة", "ما الذي يجعل اللوحة صادقة"],
    "omar": ["فكرة مشروع تحتاج اختباراً سريعاً", "ما المشكلة التي يدفع الناس لحلها", "دراسة جدوى بأرقام بسيطة", "لماذا تفشل الأفكار الجميلة"],
}
_OPEN = ["صباح الخير", "مرحباً", "أهلاً", "سلام عليكم", "يا مرحباً", "طاب يومك", "أهلاً بك"]
_OPEN_EVE = ["مساء الخير", "أهلاً", "مرحباً", "سلام عليكم", "طاب مساؤك"]
_ASK = ["ما رأيك؟", "هل جرّبت شيئاً مشابهاً؟", "كيف تراها من تخصصك؟", "هل ترى ثغرة في هذه الفكرة؟", "ماذا كنت ستفعل مكاني؟"]
_REPLY = ["فكرة تستحق التجربة، ومن جانبي {angle}.", "أراها من زاوية تخصصي: {angle}.", "لا أتفق تماماً؛ {angle}.", "هذا يذكّرني بأمر قريب: {angle}.", "ممتاز، وأقترح أن {angle}."]
_ANGLE = {
    "zayd": ["نقيسها بأرقام بسيطة قبل أي حكم", "نبدأ بالحركة ثم نعدّل", "نراعي السلامة أولاً"],
    "lina": ["نفصل الحقيقة عن التوقع", "نتحقق من المصدر قبل أن نثق", "نضع حداً للمخاطرة"],
    "nemo": ["نسأل كيف نتحقق من ذلك", "نجرّبها على مثال صغير", "نكتب ما تعلمناه حتى لا ننساه"],
    "rakan": ["نختبر الطلب أولاً", "ننظر إلى السعر والكرم معاً", "نسأل الزبائن مباشرة"],
    "maya": ["نصوغها برسالة أوضح", "نفكر في من سيقرأها", "نختار عنواناً صادقاً"],
    "tariq": ["نبني نسخة صغيرة تعمل", "نكتب لها اختباراً", "نبسّط الواجهة"],
    "noor": ["نحوّلها إلى مشهد في الحكاية", "نجمع قصصاً أخرى حولها", "نمنحها شخصية"],
    "hadi": ["نفحص الخطر الدفاعي فيها", "نكتب قائمة تحقق آمنة", "نختبرها في بيئة نملكها فقط"],
    "salma": ["نرى كيف يبدو الضوء عليها", "نجرب لوناً مختلفاً", "نترك مساحة للتأمل"],
    "omar": ["نختبرها قبل أن نصدقها", "نسأل ما المشكلة التي تحلها", "نحسب الجدوى بسرعة"],
}


def _u(*parts: Any) -> float:
    """رقم حتمي في [0,1) من أجزاء المفتاح."""
    h = hashlib.sha256("\x1f".join(map(str, parts)).encode("utf-8")).digest()
    return int.from_bytes(h[:8], "big") / 2 ** 64


@functools.lru_cache(maxsize=8192)
def _grams(s: str) -> frozenset[str]:
    s = re.sub(r"\s+", " ", re.sub(r"[^\w\u0600-\u06FF ]", "", s.lower())).strip()
    return frozenset(s[i:i + 3] for i in range(max(0, len(s) - 2))) or frozenset({s})


def sim_text(a: str, b: str) -> float:
    A, B = _grams(a), _grams(b)
    return len(A & B) / max(1, len(A | B))


SIM_SCHEMA = """
CREATE TABLE IF NOT EXISTS sim_agents(agent_id TEXT PRIMARY KEY, place TEXT NOT NULL, activity TEXT NOT NULL, since_slot INTEGER NOT NULL, mood REAL NOT NULL, energy REAL NOT NULL,
  social REAL NOT NULL, curiosity REAL NOT NULL, goals TEXT NOT NULL DEFAULT '[]', study_minutes REAL NOT NULL DEFAULT 0, wins INTEGER NOT NULL DEFAULT 0, losses INTEGER NOT NULL DEFAULT 0,
  chats_today INTEGER NOT NULL DEFAULT 0, chat_day INTEGER NOT NULL DEFAULT -1, last_chat_slot INTEGER NOT NULL DEFAULT -99, override_place TEXT, override_until INTEGER NOT NULL DEFAULT 0,
  wants_research INTEGER NOT NULL DEFAULT 0, why TEXT NOT NULL DEFAULT '[]');
CREATE TABLE IF NOT EXISTS sim_events(seq INTEGER PRIMARY KEY AUTOINCREMENT, ekey TEXT NOT NULL UNIQUE, slot INTEGER NOT NULL, minutes REAL NOT NULL, kind TEXT NOT NULL, agent_id TEXT, other_id TEXT,
  place TEXT, text TEXT NOT NULL, payload TEXT NOT NULL DEFAULT '{}', created_at REAL NOT NULL);
CREATE TABLE IF NOT EXISTS sim_memories(id INTEGER PRIMARY KEY AUTOINCREMENT, mkey TEXT UNIQUE, agent_id TEXT NOT NULL, kind TEXT NOT NULL, text TEXT NOT NULL, source TEXT, slot INTEGER NOT NULL,
  minutes REAL NOT NULL, weight REAL NOT NULL DEFAULT 0.5, shared INTEGER NOT NULL DEFAULT 0, created_at REAL NOT NULL);
CREATE TABLE IF NOT EXISTS sim_relations(a TEXT NOT NULL, b TEXT NOT NULL, bond REAL NOT NULL DEFAULT 0.1, last_slot INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(a,b));
CREATE TABLE IF NOT EXISTS sim_matches(id TEXT PRIMARY KEY, slot INTEGER NOT NULL, minutes REAL NOT NULL, status TEXT NOT NULL, team_a TEXT NOT NULL, team_b TEXT NOT NULL, score_a INTEGER, score_b INTEGER, detail TEXT);
CREATE INDEX IF NOT EXISTS idx_sim_events_slot ON sim_events(slot);
CREATE INDEX IF NOT EXISTS idx_sim_mem_agent ON sim_memories(agent_id, created_at);
"""


def hour_of(minutes: float) -> float:
    return (minutes / 60.0) % 24


def is_open(place: str, hour: float, weekday: bool = True) -> bool:
    if place == "home":
        return True
    if place == "univ" and not weekday:
        return False
    lo, hi = OPEN_HOURS.get(place, (0, 24))
    return lo <= hour < hi


class WorldSim:
    def __init__(self, ws: Any, roster: dict[str, dict[str, Any]], seed: str = "idrici-world-v1"):
        self.ws, self.roster, self.seed = ws, roster, seed
        with ws._lock:
            ws.db.executescript(SIM_SCHEMA)
        self._init_agents()

    # ------------------------------------------------------------------ تهيئة
    def _init_agents(self) -> None:
        with self.ws.tx():
            for aid in self.roster:
                if not self.ws.db.execute("SELECT 1 FROM sim_agents WHERE agent_id=?", (aid,)).fetchone():
                    self.ws.db.execute("INSERT INTO sim_agents(agent_id,place,activity,since_slot,mood,energy,social,curiosity) VALUES(?,?,?,?,?,?,?,?)",
                                       (aid, "home", "sleep", -1, 0.6, 0.8, 0.3 + 0.3 * _u(self.seed, aid, "social0"), 0.4 + 0.3 * _u(self.seed, aid, "cur0")))

    def last_slot(self) -> int | None:
        v = self.ws._meta("sim_last_slot")
        return int(v) if v is not None else None

    # ------------------------------------------------------------------ lease
    def _acquire(self, now: float) -> bool:
        with self.ws.tx():
            owner, until = self.ws._meta("sim_lease_owner"), float(self.ws._meta("sim_lease_until", "0") or 0)
            if owner and owner != self.ws.worker_id and until > now:
                return False
            self.ws._set_meta("sim_lease_owner", self.ws.worker_id); self.ws._set_meta("sim_lease_until", now + LEASE_S)
            return True

    def _release(self) -> None:
        with self.ws.tx():
            if self.ws._meta("sim_lease_owner") == self.ws.worker_id:
                self.ws._set_meta("sim_lease_until", 0)

    # ------------------------------------------------------------------ أحداث وذاكرة (واجهات عامة)
    def emit(self, kind: str, agent: str | None, text: str, *, ekey: str, other: str | None = None, place: str | None = None, payload: dict | None = None, slot: int | None = None, minutes: float | None = None) -> bool:
        m = self.ws.clock_minutes() if minutes is None else minutes
        s = int(m // SLOT_MIN) if slot is None else slot
        with self.ws.tx():
            c = self.ws.db.execute("INSERT OR IGNORE INTO sim_events(ekey,slot,minutes,kind,agent_id,other_id,place,text,payload,created_at) VALUES(?,?,?,?,?,?,?,?,?,?)",
                                   (ekey, s, m, kind, agent, other, place, text[:600], json.dumps(payload or {}, ensure_ascii=False), self.ws.now_fn()))
        return c.rowcount == 1

    def remember(self, agent: str, kind: str, text: str, source: str | None = None, weight: float = 0.5, mkey: str | None = None) -> bool:
        """يخزّن ذاكرة جديدة؛ يمنع التكرار الدلالي (تشابه عالٍ) ويحدّ الحجم بإسقاط الأضعف/الأقدم."""
        m = self.ws.clock_minutes(); text = text.strip()[:500]
        if not text:
            return False
        with self.ws.tx():
            for r in self.ws.db.execute("SELECT text FROM sim_memories WHERE agent_id=? AND kind=? ORDER BY id DESC LIMIT 12", (agent, kind)):
                if sim_text(r["text"], text) > 0.8:
                    return False
            mk = mkey or f"{agent}:{kind}:{hashlib.sha1(text.encode()).hexdigest()[:12]}"
            c = self.ws.db.execute("INSERT OR IGNORE INTO sim_memories(mkey,agent_id,kind,text,source,slot,minutes,weight,created_at) VALUES(?,?,?,?,?,?,?,?,?)", (mk, agent, kind, text, source, int(m // SLOT_MIN), m, weight, self.ws.now_fn()))
            if c.rowcount != 1:
                return False
            n = self.ws.db.execute("SELECT COUNT(*) c FROM sim_memories WHERE agent_id=?", (agent,)).fetchone()["c"]
            if n > MEM_CAP:
                self.ws.db.execute("DELETE FROM sim_memories WHERE id IN (SELECT id FROM sim_memories WHERE agent_id=? ORDER BY weight ASC, id ASC LIMIT ?)", (agent, n - MEM_CAP))
        return True

    def memories(self, agent: str, kind: str | None = None, limit: int = 30) -> list[dict[str, Any]]:
        q, a = "SELECT * FROM sim_memories WHERE agent_id=?", [agent]
        if kind: q += " AND kind=?"; a.append(kind)
        q += " ORDER BY id DESC LIMIT ?"; a.append(max(1, min(limit, 200)))
        with self.ws._lock:
            return [{"id": r["id"], "kind": r["kind"], "text": r["text"], "source": r["source"], "minutes": r["minutes"], "weight": r["weight"], "shared": bool(r["shared"])} for r in self.ws.db.execute(q, a)]

    def events(self, since: int = 0, limit: int = 100, agent: str | None = None) -> dict[str, Any]:
        q, a = "SELECT * FROM sim_events WHERE seq>?", [int(since)]
        if agent: q += " AND (agent_id=? OR other_id=?)"; a += [agent, agent]
        q += " ORDER BY seq ASC LIMIT ?"; a.append(max(1, min(int(limit), 500)))
        with self.ws._lock:
            rows = self.ws.db.execute(q, a).fetchall()
            top = self.ws.db.execute("SELECT COALESCE(MAX(seq),0) m FROM sim_events").fetchone()["m"]
        ev = [{"seq": r["seq"], "slot": r["slot"], "minutes": r["minutes"], "kind": r["kind"], "agentId": r["agent_id"], "otherId": r["other_id"], "place": r["place"], "text": r["text"], "payload": json.loads(r["payload"])} for r in rows]
        return {"events": ev, "cursor": ev[-1]["seq"] if ev else int(since), "latest": top, "more": bool(ev) and ev[-1]["seq"] < top}

    def snapshot(self, recent: int = 30) -> dict[str, Any]:
        m = self.ws.clock_minutes()
        with self.ws._lock:
            ag = [dict(r) for r in self.ws.db.execute("SELECT * FROM sim_agents ORDER BY agent_id")]
            rel = [{"a": r["a"], "b": r["b"], "bond": round(r["bond"], 2)} for r in self.ws.db.execute("SELECT * FROM sim_relations WHERE bond>0.15 ORDER BY bond DESC LIMIT 20")]
            mt = self.ws.db.execute("SELECT * FROM sim_matches ORDER BY slot DESC LIMIT 1").fetchone()
            counts = {r["agent_id"]: r["c"] for r in self.ws.db.execute("SELECT agent_id, COUNT(*) c FROM sim_memories GROUP BY agent_id")}
            cur = self.ws.db.execute("SELECT COALESCE(MAX(seq),0) m FROM sim_events").fetchone()["m"]
        agents = [{"id": r["agent_id"], "place": r["place"], "activity": r["activity"], "activityAr": ACT_AR.get(r["activity"], r["activity"]), "placeAr": PLACE_AR.get(r["place"], r["place"]), "sinceSlot": r["since_slot"],
                   "mood": round(r["mood"], 2), "energy": round(r["energy"], 2), "social": round(r["social"], 2), "curiosity": round(r["curiosity"], 2), "goals": json.loads(r["goals"]), "why": json.loads(r["why"]),
                   "studyMinutes": round(r["study_minutes"], 1), "wins": r["wins"], "losses": r["losses"], "memories": counts.get(r["agent_id"], 0), "wantsResearch": bool(r["wants_research"])} for r in ag]
        return {"schema": SCHEMA_VERSION, "worldMinutes": round(m, 1), "worldDay": int(m // 1440), "hour": round(hour_of(m), 2), "lastSlot": self.last_slot(), "cursor": cur, "agents": agents, "relations": rel,
                "lastMatch": ({"id": mt["id"], "status": mt["status"], "scoreA": mt["score_a"], "scoreB": mt["score_b"], "teamA": json.loads(mt["team_a"]), "teamB": json.loads(mt["team_b"]), "minutes": mt["minutes"]} if mt else None)}

    # ------------------------------------------------------------------ القرار
    def _job_title(self, aid: str) -> str | None:
        r = self.ws.db.execute("SELECT work FROM jobs WHERE agent_id=? AND state='running' ORDER BY created_at DESC LIMIT 1", (aid,)).fetchone()
        if not r: return None
        try: return json.loads(r["work"]).get("title") or "مشروع قيد البدء"
        except (ValueError, TypeError): return None

    def _candidates(self, hour: float, weekday: bool) -> list[tuple[str, str]]:
        c: list[tuple[str, str]] = []
        if hour >= 22 or hour < 6: return [("sleep", "home")]
        if hour < 9: c += [("routine", "home"), ("exercise", "home"), ("rest", "home")]
        if 9 <= hour < 13 and weekday: c += [("study", "univ")]
        if hour < 13 and 6 <= hour: c += [("project", "home"), ("culture", "culture"), ("market", "market")]
        if 13 <= hour < 14.5: c += [("meal", "home"), ("market", "market"), ("rest", "home")]
        if hour >= 14.5 or not weekday:
            c += [("project", "home"), ("culture", "culture"), ("market", "market"), ("practice", "stadium"), ("social", "market"), ("rest", "home"), ("watch", "stadium")]
        if 14 <= hour < 17 and weekday: c += [("study", "univ")]
        if hour >= 18: c += [("social", "stadium"), ("meal", "home")]
        seen, out = set(), []
        for x in c:
            if x not in seen and is_open(x[1], hour, weekday): seen.add(x); out.append(x)
        return out or [("rest", "home")]

    def _slot_ctx(self, slot: int) -> dict[str, Any]:
        """استعلامات مجمّعة مرة واحدة للشريحة بدل عشرات الاستعلامات لكل وكيل."""
        q = self.ws.db.execute
        try: unread = {r["agent_id"]: dict(r) for r in q("SELECT cs.agent_id, cs.id, cs.title, cs.via FROM culture_sources cs WHERE NOT EXISTS (SELECT 1 FROM sim_memories m WHERE m.agent_id=cs.agent_id AND m.kind='read' AND m.source=cs.id) ORDER BY cs.accessed_at DESC")}
        except Exception: unread = {}  # noqa: BLE001
        job: dict[str, str] = {}
        for r in q("SELECT agent_id, work FROM jobs WHERE state='running' ORDER BY created_at"):
            try: job[r["agent_id"]] = json.loads(r["work"]).get("title") or "مشروع قيد البدء"
            except (ValueError, TypeError): job[r["agent_id"]] = "مشروع قيد البدء"
        return {"learn": {r["agent_id"]: r["c"] for r in q("SELECT agent_id, COUNT(*) c FROM sim_memories WHERE kind='culture' AND shared=0 GROUP BY agent_id")}, "unread": unread, "job": job,
                "lost": {r["agent_id"] for r in q("SELECT DISTINCT agent_id FROM sim_memories WHERE kind='match_loss' AND slot>?", (slot - 2 * SLOTS_PER_DAY,))}}

    def decide(self, aid: str, st: dict[str, Any], slot: int, minutes: float, ctx: dict[str, Any] | None = None) -> tuple[str, str, list[str]]:
        """نشاط ومكان للشريحة، مع أسباب (why) تُسجَّل. المدخلات: شخصية/تخصص (AFFINITY) + طاقة/مزاج/اجتماعية/فضول + ذاكرة/أهداف/أحداث حديثة."""
        hour, day = hour_of(minutes), int(minutes // 1440); weekday = day % 7 < 5
        cands = self._candidates(hour, weekday); aff = AFFINITY.get(aid, {})
        ctx = ctx or self._slot_ctx(slot)
        learnings, unread, lost, job = ctx["learn"].get(aid, 0), ctx["unread"].get(aid), aid in ctx["lost"], ctx["job"].get(aid)
        recent_social = slot - st["last_chat_slot"] <= 2
        best, best_s, best_why = ("rest", "home"), -9.0, []
        for act, place in cands:
            s, why = aff.get(act, 0.0), []
            if act == "sleep": s += 2.0 if st["energy"] < 0.9 or hour >= 23 or hour < 5 else 1.0
            if act == "study":
                s += (0.8 if hour < 13 else 0.15) if weekday else -1; why.append("حصة دراسية" if hour < 13 else "ندوة اختيارية")
            if act == "rest": s += (0.5 - st["energy"]) * 1.5 + (0.3 if st["mood"] < 0.4 else 0)
            if st["energy"] < 0.3 and act in ("practice", "exercise", "study", "project"): s -= 0.8; why.append("طاقة منخفضة")
            if act == "social": s += (st["social"] - 0.4) * 1.2 - (0.8 if recent_social else 0)
            if act == "culture":
                s += (st["curiosity"] - 0.4) * 1.1
                if unread: s += 0.5; why.append("مصدر جديد لم يُقرأ")
                if learnings: s += 0.2
            if act == "project":
                if job: s += 0.45; why.append(f"مشروع قائم: {job[:40]}")
                else: s -= 0.15
            if act in ("practice", "watch", "exercise") and lost and aid != "nemo": s += 0.45; why.append("خسارة مباراة حديثة")
            if act == "meal": s += 0.45 if 12 <= hour < 14.5 else -0.3
            if act == "routine": s += 0.6
            if act == "market" and st["mood"] < 0.45: s += 0.15
            if act == st["activity"] and act not in ("sleep",): s -= min(0.4, 0.04 * max(0, slot - st["since_slot"]))       # ملل: يقلّ ميل التكرار الطويل
            s += (_u(self.seed, aid, slot, act) - 0.5) * 0.3
            if s > best_s: best, best_s, best_why = (act, place), s, why
        return best[0], best[1], best_why[:3]

    def _unread_source(self, aid: str) -> dict[str, Any] | None:
        try:
            r = self.ws.db.execute("SELECT id,title,via FROM culture_sources cs WHERE agent_id=? AND NOT EXISTS (SELECT 1 FROM sim_memories m WHERE m.agent_id=cs.agent_id AND m.kind='read' AND m.source=cs.id) ORDER BY accessed_at LIMIT 1", (aid,)).fetchone()
        except Exception:  # noqa: BLE001 — جدول دار الثقافة غير موجود بعد
            return None
        return dict(r) if r else None

    # ------------------------------------------------------------------ حوار
    def _topic(self, a: str, b: str, st: dict[str, Any], slot: int, tries: int) -> tuple[str, str, int | None]:
        r = self.ws.db.execute("SELECT id,text FROM sim_memories WHERE agent_id=? AND kind='culture' AND shared=0 ORDER BY id DESC LIMIT 1", (a,)).fetchone()
        if r and (st["curiosity"] > 0.35 or tries % 2 == 0):
            t = re.sub(r"\s*—\s*\[.*$", "", r["text"])[:200]
            return "learning", f"قرأت مؤخراً أن {t}", r["id"]
        job = self._job_title(a)
        if job and _u(self.seed, a, slot, "jobtopic", tries) < 0.5: return "project", f"أعمل الآن على «{job[:60]}» وأفكر في الخطوة التالية", None
        mm = self.ws.db.execute("SELECT text FROM sim_memories WHERE agent_id=? AND kind IN ('match_win','match_loss') AND slot>? ORDER BY id DESC LIMIT 1", (a, slot - SLOTS_PER_DAY)).fetchone()
        if mm and _u(self.seed, a, slot, "mt", tries) < 0.6: return "match", mm["text"][:160], None
        pool = SPECIALTY_TOPICS.get(a, ["أحوال الحي"])
        return "specialty", pool[int(_u(self.seed, a, slot, "sp", tries) * len(pool))], None

    def _compose(self, a: str, b: str, st: dict[str, Any], slot: int, hour: float, recent: list[str]) -> dict[str, Any]:
        best: dict[str, Any] | None = None
        for tries in range(6):
            kind, topic, mem_id = self._topic(a, b, st, slot, tries)
            op = (_OPEN if hour < 12 else _OPEN_EVE)[int(_u(self.seed, a, b, slot, "op", tries) * (len(_OPEN) if hour < 12 else len(_OPEN_EVE)))]
            nb = self.roster[b]["name"].split()[0]
            ask = _ASK[int(_u(self.seed, a, slot, "ask", tries) * len(_ASK))]
            angle = _ANGLE.get(b, ["نفكر فيها معاً"])[int(_u(self.seed, b, slot, "ang", tries) * len(_ANGLE.get(b, ["x"])))]
            rep = _REPLY[int(_u(self.seed, b, slot, "rep", tries) * len(_REPLY))].format(angle=angle)
            lines = [{"speaker": a, "text": f"{op} يا {nb}. {topic}. {ask}"}, {"speaker": b, "text": rep}]
            cand = {"topic": kind, "lines": lines, "origin": "local", "mem": mem_id}
            joined = " ".join(l["text"] for l in lines)
            if all(sim_text(joined, r) < 0.55 for r in recent):
                best = cand; break
            best = best or cand
        if best and best.get("mem"):
            self.ws.db.execute("UPDATE sim_memories SET shared=1 WHERE id=?", (best["mem"],))
        return best  # type: ignore[return-value]

    async def _model_polish(self, ev: dict[str, Any], gen: Callable[..., Awaitable[str]], recent: list[str]) -> dict[str, Any] | None:
        a, b = ev["agentId"], ev["otherId"]; A, B = self.roster[a], self.roster[b]
        ctx = {"topic": ev["payload"].get("topic"), "draft": ev["payload"]["lines"], "recent": recent[-4:], "place": PLACE_AR.get(ev["place"], ev["place"]), "hour": round(hour_of(ev["minutes"]), 1)}
        sysm = (f"أنت تكتب حواراً قصيراً بالعربية بين {A['name']} ({A['specialty']}؛ {A['style']}) و{B['name']} ({B['specialty']}؛ {B['style']}). لا تكرر أي جملة من الحوارات الأخيرة، "
                "ولا تخترع حقائق خارجية أو أرقاماً. التزم بمحتوى المسودة وأعد صياغته بأسلوب كل شخصية. أجب JSON فقط: {\"lines\":[{\"speaker\":\"id\",\"text\":\"\"}]} من سطرين إلى أربعة.")
        raw = await gen([{"role": "system", "content": sysm}, {"role": "user", "content": json.dumps(ctx, ensure_ascii=False)}])
        m = re.search(r"\{.*\}", raw or "", re.S)
        if not m: return None
        try: j = json.loads(m.group(0))
        except ValueError: return None
        lines = [{"speaker": l.get("speaker"), "text": str(l.get("text") or "").strip()[:300]} for l in (j.get("lines") or []) if isinstance(l, dict)]
        if not (2 <= len(lines) <= 4) or any(l["speaker"] not in (a, b) or len(l["text"]) < 4 for l in lines): return None
        if any(sim_text(" ".join(x["text"] for x in lines), r) > 0.8 for r in recent): return None
        return {"lines": lines, "origin": "model"}

    # ------------------------------------------------------------------ مباراة
    def _match(self, slot: int, minutes: float, states: dict[str, dict[str, Any]]) -> None:
        day = int(minutes // 1440); mid = f"m:{day}"
        if self.ws.db.execute("SELECT 1 FROM sim_matches WHERE id=?", (mid,)).fetchone(): return
        # المشاركة بالرغبة: ميل شخصي للّعب + الطاقة والمزاج + بذرة حتمية؛ يحضر الملعب من يرغب أياً كان مكانه الحالي (عدا النائمين/المنهكين)
        ready = [a for a, st in states.items() if st["energy"] > 0.3 and st["activity"] != "sleep"]
        pool = sorted(ready, key=lambda a: -(AFFINITY.get(a, {}).get("practice", 0.0) + 0.3 * states[a]["mood"] + 0.3 * states[a]["energy"] + 0.5 * _u(self.seed, "will", day, a)))
        if len(pool) < 6:
            self.ws.db.execute("INSERT INTO sim_matches(id,slot,minutes,status,team_a,team_b,score_a,score_b,detail) VALUES(?,?,?,?,?,?,?,?,?)", (mid, slot, minutes, "cancelled", "[]", "[]", None, None, json.dumps({"reason": "لا يكفي لاعبون بطاقة كافية"}, ensure_ascii=False)))
            self.emit("match_cancelled", None, "أُلغيت مباراة اليوم: لا يكفي لاعبون بطاقة كافية", ekey=f"match_cancel:{day}", place="stadium", slot=slot, minutes=minutes); return
        n = min(10, len(pool) - len(pool) % 2); chosen = pool[:n]
        team_a = [a for i, a in enumerate(sorted(chosen, key=lambda x: _u(self.seed, "team", day, x))) if i % 2 == 0]; team_b = [a for a in chosen if a not in team_a]
        for x in chosen:       # اللاعبون يتجمعون في الملعب لهذه الشريحة
            if states[x]["place"] != "stadium": states[x]["place"] = "stadium"; states[x]["since_slot"] = slot
            states[x]["activity"] = "practice"
        def power(t: list[str]) -> float: return sum(states[x]["energy"] * 0.6 + states[x]["mood"] * 0.2 + (0.35 if x == "zayd" else 0.05) + AFFINITY.get(x, {}).get("practice", 0) * 0.2 for x in t) / len(t)
        pa, pb = power(team_a), power(team_b)
        ga = int(_u(self.seed, "ga", day) * 4 + max(0, (pa - pb) * 6)); gb = int(_u(self.seed, "gb", day) * 4 + max(0, (pb - pa) * 6))
        scorers = [{"agent": (team_a if i < ga else team_b)[int(_u(self.seed, "sc", day, i) * len(team_a if i < ga else team_b))], "n": i + 1} for i in range(ga + gb)]
        self.ws.db.execute("INSERT INTO sim_matches(id,slot,minutes,status,team_a,team_b,score_a,score_b,detail) VALUES(?,?,?,?,?,?,?,?,?)", (mid, slot, minutes, "finished", json.dumps(team_a), json.dumps(team_b), ga, gb, json.dumps({"scorers": scorers, "durationRealSeconds": 120})))
        names = lambda t: "، ".join(self.roster[x]["name"].split()[0] for x in t)  # noqa: E731
        self.emit("match", None, f"انتهت مباراة الحي: الفريق الأول {ga} - {gb} الفريق الثاني (الأول: {names(team_a)} | الثاني: {names(team_b)})", ekey=f"match:{day}", place="stadium", payload={"id": mid, "teamA": team_a, "teamB": team_b, "scoreA": ga, "scoreB": gb, "scorers": scorers}, slot=slot, minutes=minutes)
        for team, mine, other in ((team_a, ga, gb), (team_b, gb, ga)):
            for x in team:
                st = states[x]; st["energy"] = max(0.0, st["energy"] - 0.2)
                if mine > other:
                    st["wins"] += 1; st["mood"] = min(1.0, st["mood"] + 0.15); self.remember(x, "match_win", f"فزنا في مباراة الحي {mine}-{other}", weight=0.6, mkey=f"{x}:mw:{day}")
                elif mine < other:
                    st["losses"] += 1; st["mood"] = max(0.0, st["mood"] - 0.12); self.remember(x, "match_loss", f"خسرنا مباراة الحي {mine}-{other} وعلينا التحسن", weight=0.7, mkey=f"{x}:ml:{day}")
                else:
                    self.remember(x, "match_draw", f"تعادلنا في مباراة الحي {mine}-{other}", weight=0.4, mkey=f"{x}:md:{day}")

    # ------------------------------------------------------------------ شريحة واحدة
    def _run_slot(self, slot: int) -> list[dict[str, Any]]:
        minutes = slot * SLOT_MIN; hour = hour_of(minutes); day = int(minutes // 1440); pending: list[dict[str, Any]] = []
        with self.ws.tx():
            rows = {r["agent_id"]: dict(r) for r in self.ws.db.execute("SELECT * FROM sim_agents")}
            ctx = self._slot_ctx(slot)
            for aid, st in rows.items():
                if st["chat_day"] != day: st["chats_today"], st["chat_day"] = 0, day
                if st["override_place"] and st["override_until"] > slot:
                    act, place, why = ("social", st["override_place"], ["طلب من المستخدم"]) if is_open(st["override_place"], hour) else self.decide(aid, st, slot, minutes, ctx)
                else:
                    act, place, why = self.decide(aid, st, slot, minutes, ctx)
                moved = (place != st["place"]); changed = (act != st["activity"])
                if moved or changed:
                    ek = f"act:{aid}:{slot}"
                    txt = f"{self.roster[aid]['name']} {ACT_AR.get(act, act)}" + (f" — {PLACE_AR.get(place, place)}" if place != "home" else "")
                    self.emit("move" if moved else "activity", aid, txt, ekey=ek, place=place, payload={"activity": act, "from": st["place"], "why": why}, slot=slot, minutes=minutes)
                    st["since_slot"] = slot
                st["place"], st["activity"], st["why"] = place, act, why
                # ديناميكيات الحالة
                e, soc, cur, md = st["energy"], st["social"], st["curiosity"], st["mood"]
                e += {"sleep": 0.035, "rest": 0.02, "meal": 0.012, "routine": 0.0}.get(act, -{"study": 0.012, "project": 0.01, "practice": 0.03, "exercise": 0.03, "watch": 0.002, "culture": 0.006}.get(act, 0.004))
                soc += -0.04 if act == "social" else (0.01 if act != "sleep" else 0.002); cur += 0.006 if act not in ("sleep",) else 0.0
                if act == "culture": cur -= 0.012
                md += (0.6 - md) * 0.03 + (0.01 if act in ("rest", "meal", "social", "practice") else 0) - (0.01 if e < 0.2 else 0)
                st["energy"], st["social"], st["curiosity"], st["mood"] = min(1, max(0, e)), min(1, max(0, soc)), min(1, max(0, cur)), min(1, max(0, md))
                if act == "study": st["study_minutes"] += SLOT_MIN
                if act == "culture":
                    src = self._unread_source(aid)
                    if src:
                        self.remember(aid, "read", f"قرأت «{src['title'][:100]}» ({src['via']})", source=src["id"], weight=0.5, mkey=f"{aid}:read:{src['id']}")
                        self.emit("reading", aid, f"{self.roster[aid]['name']} قرأ «{src['title'][:80]}» في دار الثقافة", ekey=f"read:{aid}:{src['id']}", place="culture", payload={"sourceId": src["id"], "title": src["title"]}, slot=slot, minutes=minutes)
                        st["curiosity"] = max(0.0, st["curiosity"] - 0.2); st["wants_research"] = 0
                    else:
                        if not st["wants_research"]: self.emit("research_wish", aid, f"{self.roster[aid]['name']} يريد مصادر جديدة في {self.roster[aid]['specialty']}", ekey=f"wish:{aid}:{day}", place="culture", slot=slot, minutes=minutes)
                        st["wants_research"] = 1
                if act == "study" and hour >= 12.75 and hour < 13 or (act == "study" and hour >= 16.75 and hour < 17):
                    self.emit("study", aid, f"{self.roster[aid]['name']} أنهى فترة دراسة ({int(st['study_minutes'])} دقيقة تراكمية)", ekey=f"study:{aid}:{day}:{int(hour)}", place="univ", payload={"studyMinutes": st["study_minutes"]}, slot=slot, minutes=minutes)
            # لقاءات: أزواج في المكان نفسه (يستثنى النائمون)
            by_place: dict[str, list[str]] = {}
            for aid, st in rows.items():
                if st["activity"] != "sleep" and st["place"] != "home": by_place.setdefault(st["place"], []).append(aid)
            for place, ids in sorted(by_place.items()):
                free = sorted(ids)
                while len(free) >= 2:
                    best = None
                    for i in range(len(free)):
                        for j in range(i + 1, len(free)):
                            a, b = free[i], free[j]; sa, sb = rows[a], rows[b]
                            if slot - sa["last_chat_slot"] < 3 or slot - sb["last_chat_slot"] < 3 or sa["chats_today"] >= 4 or sb["chats_today"] >= 4: continue
                            bond = self.ws.db.execute("SELECT bond FROM sim_relations WHERE a=? AND b=?", (min(a, b), max(a, b))).fetchone()
                            sc = (sa["social"] + sb["social"]) / 2 + (bond["bond"] if bond else 0.1) + _u(self.seed, a, b, slot, "pair") * 0.2
                            if best is None or sc > best[0]: best = (sc, a, b)
                    if not best or best[0] < 0.55 or _u(self.seed, best[1], best[2], slot, "talk") > min(0.9, best[0]): break
                    _, a, b = best; free.remove(a); free.remove(b)
                    recent = [r["text"] for r in self.ws.db.execute("SELECT text FROM sim_events WHERE kind='dialogue' ORDER BY seq DESC LIMIT 12")]
                    d = self._compose(a, b, rows[a], slot, hour, recent)
                    ek = f"dlg:{min(a, b)}:{max(a, b)}:{slot}"
                    first = d["lines"][0]["text"]
                    self.emit("dialogue", a, first, ekey=ek, other=b, place=place, payload={"topic": d["topic"], "lines": d["lines"], "origin": "local"}, slot=slot, minutes=minutes)
                    for x, y in ((a, b), (b, a)):
                        rows[x]["last_chat_slot"] = slot; rows[x]["chats_today"] += 1; rows[x]["social"] = max(0.0, rows[x]["social"] - 0.4); rows[x]["mood"] = min(1.0, rows[x]["mood"] + 0.04)
                        self.remember(x, "chat", f"تحدثت مع {self.roster[y]['name']} عن: {d['lines'][0]['text'][:120]}", weight=0.35, mkey=f"{x}:chat:{slot}")
                    self.ws.db.execute("INSERT INTO sim_relations(a,b,bond,last_slot) VALUES(?,?,0.15,?) ON CONFLICT(a,b) DO UPDATE SET bond=MIN(1.0,bond+0.05), last_slot=excluded.last_slot", (min(a, b), max(a, b), slot))
                    pending.append({"ekey": ek, "agentId": a, "otherId": b, "place": place, "minutes": minutes, "payload": {"topic": d["topic"], "lines": d["lines"]}})
            # مباراة: كل يوم عالَم عند 16:00 داخل ساعات فتح الملعب
            if abs(hour - 16.0) < 1e-6 and day % 1 == 0:
                self._match(slot, minutes, rows)
            for aid, st in rows.items():
                # أهداف مشتقة من الحالة (لا قائمة ثابتة): مشروع قائم / رغبة بحث / تحسين بعد خسارة
                goals = []
                jt = ctx["job"].get(aid)
                if jt: goals.append({"id": "project", "text": f"أُكمل مشروع «{jt[:50]}»"})
                if st["wants_research"]: goals.append({"id": "research", "text": "أجد مصادر جديدة في تخصصي"})
                if aid in ctx["lost"] or self.ws.db.execute("SELECT 1 FROM sim_memories WHERE agent_id=? AND kind='match_loss' AND slot>? LIMIT 1", (aid, slot - 2 * SLOTS_PER_DAY)).fetchone(): goals.append({"id": "improve", "text": "أتحسن قبل المباراة القادمة"})
                self.ws.db.execute("UPDATE sim_agents SET place=?,activity=?,since_slot=?,mood=?,energy=?,social=?,curiosity=?,goals=?,study_minutes=?,wins=?,losses=?,chats_today=?,chat_day=?,last_chat_slot=?,wants_research=?,why=? WHERE agent_id=?",
                                   (st["place"], st["activity"], st["since_slot"], st["mood"], st["energy"], st["social"], st["curiosity"], json.dumps(goals, ensure_ascii=False), st["study_minutes"], st["wins"], st["losses"], st["chats_today"], st["chat_day"], st["last_chat_slot"], st["wants_research"], json.dumps(st["why"], ensure_ascii=False), aid))
            self.ws._set_meta("sim_last_slot", slot)
        return pending

    # ------------------------------------------------------------------ نبضة
    async def step(self, gen: Callable[..., Awaitable[str]] | None = None, model_budget: int | None = None) -> dict[str, Any]:
        now = self.ws.now_fn()
        if not self._acquire(now): return {"ran": False, "reason": "lease_held"}
        try:
            minutes = self.ws.clock_minutes(); target = int(minutes // SLOT_MIN); last = self.last_slot()
            if last is None:
                with self.ws.tx(): self.ws._set_meta("sim_last_slot", target - 1)
                last = target - 1
            skipped = 0
            if target - last > MAX_BACKLOG:
                skipped = target - last - MAX_BACKLOG
                with self.ws.tx(): self.ws._set_meta("sim_last_slot", last + skipped); self.ws._set_meta("sim_skipped_slots", int(self.ws._meta("sim_skipped_slots", "0") or 0) + skipped)
                self.emit("time_skip", None, f"توقف الخادم طويلاً: قُفزت {skipped} شريحة ({skipped * SLOT_MIN // 60} ساعة عالَم) بسقف التعويض", ekey=f"skip:{last}:{skipped}", slot=last + skipped, minutes=(last + skipped) * SLOT_MIN, payload={"skipped": skipped})
                last += skipped
            end = min(target, last + MAX_SLOTS_PER_STEP)          # تعويض موزّع: الباقي في النبضات التالية
            done, pend = 0, []
            for s in range(last + 1, end + 1):
                pend += self._run_slot(s); done += 1
            polished = 0
            if gen is not None and pend:
                budget = MODEL_DIALOGUES_PER_DAY if model_budget is None else model_budget
                day = int(minutes // 1440); used = int(self.ws._meta(f"sim_model_dlg_{day}", "0") or 0)
                for p in pend[-2:]:
                    if used >= budget: break
                    recent = [r["text"] for r in self.ws.db.execute("SELECT text FROM sim_events WHERE kind='dialogue' ORDER BY seq DESC LIMIT 12")]
                    try:
                        out = await self._model_polish(p, gen, recent)
                    except Exception:  # noqa: BLE001 — فشل المزود: يبقى النص المحلي
                        out = None
                    used += 1
                    with self.ws.tx(): self.ws._set_meta(f"sim_model_dlg_{day}", used)
                    if out:
                        with self.ws.tx():
                            r = self.ws.db.execute("SELECT payload FROM sim_events WHERE ekey=?", (p["ekey"],)).fetchone()
                            if r:
                                pl = json.loads(r["payload"]); pl.update({"lines": out["lines"], "origin": "model"})
                                self.ws.db.execute("UPDATE sim_events SET payload=?, text=? WHERE ekey=?", (json.dumps(pl, ensure_ascii=False), out["lines"][0]["text"][:600], p["ekey"]))
                        polished += 1
            with self.ws.tx():
                self.ws.db.execute("DELETE FROM sim_events WHERE seq <= (SELECT COALESCE(MAX(seq),0) FROM sim_events) - ?", (EVENT_KEEP,))
            return {"ran": True, "slots": done, "skipped": skipped, "backlog": target - end, "modelDialogues": polished}
        finally:
            self._release()

    # ------------------------------------------------------------------ أوامر المستخدم المسموحة
    def command(self, agent: str, action: str, args: dict[str, Any] | None = None) -> dict[str, Any]:
        args = args or {}
        if agent not in self.roster: return {"ok": False, "error": {"code": "bad_agent", "message": "وكيل غير معروف"}}
        m = self.ws.clock_minutes(); slot = int(m // SLOT_MIN)
        if action == "goto":
            place = str(args.get("place") or "")
            if place not in PLACE_AR: return {"ok": False, "error": {"code": "bad_place", "message": "مكان غير معروف"}}
            if not is_open(place, hour_of(m), int(m // 1440) % 7 < 5): return {"ok": False, "error": {"code": "closed", "message": "المكان مغلق الآن"}}
            with self.ws.tx(): self.ws.db.execute("UPDATE sim_agents SET override_place=?, override_until=? WHERE agent_id=?", (place, slot + 8, agent))
            self.emit("user_command", agent, f"طلب منه المستخدم الذهاب إلى {PLACE_AR[place]}", ekey=f"cmd:{agent}:goto:{slot}:{place}", place=place, slot=slot, minutes=m)
            return {"ok": True}
        if action == "set_goal":
            text = re.sub(r"\s+", " ", str(args.get("text") or "")).strip()[:160]
            if len(text) < 3: return {"ok": False, "error": {"code": "bad_goal", "message": "نص الهدف قصير"}}
            self.remember(agent, "user_goal", f"طلب مني صاحبي: {text}", weight=0.9, mkey=f"{agent}:ug:{hashlib.sha1(text.encode()).hexdigest()[:10]}")
            self.emit("user_command", agent, f"هدف جديد من المستخدم: {text}", ekey=f"cmd:{agent}:goal:{hashlib.sha1(text.encode()).hexdigest()[:10]}", slot=slot, minutes=m)
            return {"ok": True}
        if action == "note":
            text = re.sub(r"\s+", " ", str(args.get("text") or "")).strip()[:300]
            if len(text) < 3: return {"ok": False, "error": {"code": "bad_note", "message": "نص قصير"}}
            return {"ok": self.remember(agent, "note", text, weight=0.6)}
        return {"ok": False, "error": {"code": "bad_action", "message": "أمر غير مسموح"}}

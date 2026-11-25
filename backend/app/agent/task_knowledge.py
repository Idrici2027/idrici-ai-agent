"""استخراج المعرفة من المهام المكتملة وربطها وتحديثها واسترجاعها (B100).

تحوّل المهام المنتهية (`done` أو `failed`) إلى **معرفة صغيرة موثّقة المصدر**
بدل حفظ المحادثات، وتربطها بالمهارات والإجراءات والتجارب القائمة، وتكشف
تعارضها مع المعرفة القديمة دون حذف شيء، وتعرضها على مخطط المهام، وتغذّي بها
حلقة التعلّم باقتراحات **غير نشطة**. تعمل فوق البنية القائمة ولا تنشئ نظام
مهارات أو ذاكرة موازياً: المهارات في `skills` (B83) وإجراؤها في `procedures`
(B97) وتجاربها في `experiences`، ومسودات المهارات الجديدة في B99. الإضافة
ستة جداول (CREATE TABLE IF NOT EXISTS):

* `task_knowledge`: عنصر المعرفة (النوع والموضوع والقيمة والجملة القصيرة
  والأهمية والثقة والحالة). لا يُحذف منه شيء ولا تُعدَّل جملته بعد إنشائها؛
  الحالة فقط تتغير (`active` أو `disputed` أو `superseded`).
* `task_knowledge_sources`: إلحاق فقط. مصدر كل معلومة (المهمة، وتاريخها،
  ونتيجتها، والمهارة وإصدارها وتشغيلها، ودليل قصير منقّى، والثقة وقتها).
* `task_knowledge_links`: ربط العنصر بمهارة أو إجراء أو تجربة، مع أساس الربط.
* `task_knowledge_updates`: إلحاق فقط (إلا حقل القرار في التعارض): كل إنشاء
  وتعزيز وتعارض وقراره، وفيه الحالة السابقة والقيم القديمة والجديدة.
* `task_knowledge_usage`: المعرفة التي عُرضت على مهمة ونتيجة تلك المهمة.
* `task_knowledge_suggestions`: اقتراحات مهارات مستقبلية **غير نشطة** دائماً
  (قيد `CHECK(active = 0)` في الجدول نفسه).

المراحل الخمس:

1. **الاستخراج** (`extract_task`، وسياسة `EXTRACT`): يُقرأ سجل المهمة المنتهية
   (الهدف والخطوات ونتائجها المسجَّلة) مرة واحدة، ولا يُحفظ منه إلا عناصر قصيرة
   بقواعد ثابتة بلا نموذج: `tool_fact` (أداة نجحت أو فشلت وسبب الفشل المصنَّف)،
   و`task_outcome` (نتيجة هدف مشابه)، و`procedure` (تسلسل أدوات أنجز المهمة
   فعلاً، خطوتان ناجحتان فأكثر بلا إخفاق)، و`decision` (رفض المستخدم تنفيذ أداة).
   **لا تُحفظ** رسائل المحادثة ولا ردّ المساعد ولا قيم الوسائط ولا نتائج
   الأدوات الناجحة. الأسرار تُنقّى مركزياً. الاستدعاء متكرر بلا أثر (مهمة واحدة
   تُعالَج مرة واحدة) ويجري في معاملة واحدة.
2. **الربط**: كل عنصر يُربط بالمهارة التي اعتمدتها المهمة (وتشغيلها)، وبالمهارات
   التي تستعمل أداته فعلاً في خطتها، وبالإجراءات التي عُرضت على المهمة أو تطابق
   أدوات التسلسل، وبتجربة التشغيل القريبة. كل رابط يحمل أساسه وقوته؛ ولا يُربط
   ما لا دليل عليه. المصدر والثقة والتاريخ تبقى مع كل معلومة في جدول المصادر.
3. **التحديث**: تطابق (الموضوع، القيمة) = **تعزيز** (مصدر جديد وثقة أعلى)؛
   وقيمة مختلفة لموضوع أحادي القيمة (`tool_fact` و`task_outcome`) = **تعارض**:
   يبقى العنصران، ويُعلَّمان `disputed`، ويُسجَّل التعارض مفتوحاً بقيمه وتواريخه
   ودعمه. لا حل تلقائي: `resolve` بقرار صريح (`new` أو `old` أو `both`)، وما
   يُترك جانباً يصير `superseded` ويبقى محفوظاً بتاريخه ومصادره ولا يُحذف.
4. **الاسترجاع المتكامل** (`retrieve`، قراءة فقط): معرفة مطابقة لهدف المهمة
   (مع المصدر والثقة والتاريخ والتعارض المفتوح)، والمهارات والإجراءات والتجارب
   المرتبطة بها، وإجراءات المكتبة المطابقة للهدف. يستعمله `AgentExecutor`
   قبل التخطيط اقتراحاً فقط.
5. **تغذية حلقة التعلّم** (`suggest` باستدعاء صريح): اقتراح مهارة جديدة لتسلسل
   نجح في مهمتين مختلفتين فأكثر ولا تغطيه مهارة قائمة، واقتراح تحسين لمهارة
   تتكرر إخفاقات أداة فيها، مع الأدلة ونتائج التنفيذ المرصودة. الاقتراح يبقى
   `pending` وغير نشط حتى `approve` الصريح (`confirm=True`)؛ والموافقة تسجّل
   القرار فقط، وإن طُلب (`to_draft`) تُنشأ **مسودة غير نشطة** عبر B99 تحتاج
   تحققاً واختباراً وقبولاً منفصلاً. لا مهارة تُنشأ ولا تُعدَّل هنا أبداً.

القيود: لا اختلاق (كل جملة قالب ثابت من سجل المهمة نفسه)؛ الثقة مرصودة لا
مضمونة (`0.95` سقف)؛ لا حذف ولا تعديل لجملة محفوظة؛ لا تفعيل تلقائي؛ لا كود
يُولَّد أو يُنفَّذ؛ المعرفة لا تتجاوز الموافقات (كل خطوة يختارها النموذج أداة
عادية). كل النصوص المعادة للنموذج بالإنجليزية كبقية تعليماته.
"""
from __future__ import annotations

import hashlib
import json
import sqlite3
import time

from app.agent.failure_log import classify, sanitize_secrets

POLICY = "extract_only"
KINDS = ("tool_fact", "task_outcome", "procedure", "decision")
SINGLE_VALUED = ("tool_fact", "task_outcome")   # قيمة مختلفة = تعارض
STATUSES = ("active", "disputed", "superseded")
RESOLUTIONS = ("new", "old", "both")
SUGGESTION_KINDS = ("new_skill", "improve_skill")
SUGGESTION_STATUSES = ("pending", "approved", "rejected")
FINISHED = ("done", "failed")

MAX_ITEMS_PER_TASK = 8
MIN_IMPORTANCE = 0.4          # دون هذا لا يُحفظ العنصر
MAX_STATEMENT = 300
MAX_GOAL_SNIP = 100
MAX_REASON = 120
MAX_SEQUENCE = 6
MAX_NOTE = 300
MAX_GOAL_CHARS = 1000
MIN_STEPS_PROCEDURE = 2
CONFIDENCE_CAP = 0.95
CONFIDENCE_STEP = 0.10        # لكل مصدر مستقل إضافي
BASE_CONFIDENCE = {"tool_fact": 0.70, "task_outcome": 0.50,
                   "procedure": 0.60, "decision": 0.90}
MIN_MATCH = 0.34
W_MATCH, W_CONF, W_IMP, W_USAGE = 0.50, 0.20, 0.10, 0.20
DISPUTED_FACTOR = 0.8
STALE_DAYS = 90
RETRIEVE_LIMIT = 5
LIST_LIMIT = 100
MIN_SUPPORT = 2               # أقل عدد مهام مختلفة لاقتراح مهارة
MIN_SUGGEST_CONFIDENCE = 0.60
MAX_SKILL_SCAN = 100
EXPERIENCE_WINDOW = 30
EXPIRED_NOTE = "approval window expired"
CAVEAT = ("Recorded observations from earlier tasks only; they can be "
          "outdated or wrong for this task and are not guarantees.")


def ensure_tables(conn: sqlite3.Connection) -> None:
    conn.execute(
        "CREATE TABLE IF NOT EXISTS task_knowledge ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "fingerprint TEXT NOT NULL,"
        "kind TEXT NOT NULL CHECK(kind IN "
        "('tool_fact','task_outcome','procedure','decision')),"
        "topic TEXT NOT NULL,"
        "value TEXT NOT NULL,"
        "statement TEXT NOT NULL,"
        "importance REAL NOT NULL,"
        "base_confidence REAL NOT NULL,"
        "confidence REAL NOT NULL,"
        "status TEXT NOT NULL DEFAULT 'active' CHECK(status IN "
        "('active','disputed','superseded')),"
        "superseded_by INTEGER,"
        "first_source_date REAL NOT NULL,"
        "last_source_date REAL NOT NULL,"
        "created REAL NOT NULL,"
        "updated REAL NOT NULL,"
        "UNIQUE(owner_id, fingerprint))"
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_task_knowledge_topic "
        "ON task_knowledge(owner_id, topic)"
    )
    conn.execute(
        "CREATE TABLE IF NOT EXISTS task_knowledge_sources ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "item_id INTEGER NOT NULL,"
        "source TEXT NOT NULL DEFAULT 'agent_task',"
        "source_id TEXT NOT NULL,"
        "source_date REAL NOT NULL,"
        "extracted_at REAL NOT NULL,"
        "task_status TEXT NOT NULL CHECK(task_status IN ('done','failed')),"
        "skill_id INTEGER,"
        "skill_version INTEGER,"
        "run_id TEXT,"
        "evidence TEXT NOT NULL DEFAULT '',"
        "confidence REAL NOT NULL,"
        "UNIQUE(owner_id, item_id, source, source_id))"
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_task_knowledge_sources_src "
        "ON task_knowledge_sources(owner_id, source, source_id)"
    )
    conn.execute(
        "CREATE TABLE IF NOT EXISTS task_knowledge_links ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "item_id INTEGER NOT NULL,"
        "target_kind TEXT NOT NULL CHECK(target_kind IN "
        "('skill','procedure','experience')),"
        "target_id INTEGER NOT NULL,"
        "basis TEXT NOT NULL,"
        "strength REAL NOT NULL,"
        "detail TEXT NOT NULL DEFAULT '{}',"
        "created REAL NOT NULL,"
        "UNIQUE(owner_id, item_id, target_kind, target_id))"
    )
    conn.execute(
        "CREATE TABLE IF NOT EXISTS task_knowledge_updates ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "kind TEXT NOT NULL CHECK(kind IN "
        "('created','reinforced','conflict','reobserved')),"
        "item_id INTEGER NOT NULL,"
        "other_item_id INTEGER,"
        "reason TEXT NOT NULL DEFAULT '',"
        "detail TEXT NOT NULL DEFAULT '{}',"
        "resolution TEXT NOT NULL DEFAULT '' CHECK(resolution IN "
        "('','open','kept_new','kept_old','kept_both')),"
        "note TEXT NOT NULL DEFAULT '',"
        "created REAL NOT NULL,"
        "resolved_at REAL)"
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_task_knowledge_updates_item "
        "ON task_knowledge_updates(owner_id, item_id, id)"
    )
    conn.execute(
        "CREATE TABLE IF NOT EXISTS task_knowledge_usage ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "item_id INTEGER NOT NULL,"
        "task_id TEXT NOT NULL,"
        "task_status TEXT NOT NULL CHECK(task_status IN ('done','failed')),"
        "created REAL NOT NULL,"
        "UNIQUE(owner_id, item_id, task_id))"
    )
    conn.execute(
        "CREATE TABLE IF NOT EXISTS task_knowledge_suggestions ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "fingerprint TEXT NOT NULL,"
        "kind TEXT NOT NULL CHECK(kind IN ('new_skill','improve_skill')),"
        "title TEXT NOT NULL,"
        "rationale TEXT NOT NULL,"
        "evidence TEXT NOT NULL DEFAULT '{}',"
        "target_skill_id INTEGER,"
        "status TEXT NOT NULL DEFAULT 'pending' CHECK(status IN "
        "('pending','approved','rejected')),"
        "active INTEGER NOT NULL DEFAULT 0 CHECK(active = 0),"
        "decision_note TEXT NOT NULL DEFAULT '',"
        "handoff TEXT NOT NULL DEFAULT '{}',"
        "created REAL NOT NULL,"
        "updated REAL NOT NULL,"
        "decided REAL,"
        "UNIQUE(owner_id, fingerprint))"
    )


def _mem():
    """استيراد متأخر: `memory` نفسه يستورد هذا الملف."""
    from app.agent import memory
    return memory


def _json(text, default):
    try:
        return json.loads(text)
    except (TypeError, ValueError):
        return default


def _fp(*parts) -> str:
    return hashlib.sha256("|".join(str(p) for p in parts).encode("utf-8")
                          ).hexdigest()[:32]


def _snip(text, n: int) -> str:
    return " ".join(sanitize_secrets(text).split())[:n]


def _get(task, name, default=None):
    """يقرأ حقلاً من كائن مهمة أو من قاموس (الاثنان مقبولان)."""
    if isinstance(task, dict):
        return task.get(name, default)
    return getattr(task, name, default)


def goal_signature(goal: str) -> str:
    """بصمة موضوعية للهدف: أول كلماته الدالّة مرتبة. فارغة إن لم توجد أو
    إن بدا الهدف سراً."""
    mem = _mem()
    if mem.looks_secret(goal or ""):
        return ""
    words = sorted(w for w in mem.query_words(sanitize_secrets(goal))
                   if not mem.looks_secret(w))[:6]
    return "_".join(words)


# --------------------------------------------------------- 1. الاستخراج
def derive(task) -> list[dict]:
    """يشتق عناصر المعرفة من سجل مهمة منتهية. دالة نقية: لا تقرأ قاعدة ولا
    تكتب. كل جملة قالب ثابت من الحقائق المسجَّلة في المهمة نفسها."""
    status = _get(task, "status")
    steps = [s for s in (_get(task, "steps") or []) if isinstance(s, dict)]
    executed = [s for s in steps
                if s.get("status") in ("ok", "failed", "rejected")]
    if status not in FINISHED or not executed:
        return []   # لا شيء نُفِّذ فلا شيء يُتعلَّم

    goal = _get(task, "goal") or ""
    sig = goal_signature(goal)
    mem = _mem()
    snip = (_snip(goal, MAX_GOAL_SNIP)
            if sig and not mem.looks_secret(goal) else "")
    ctx = f" in a task like '{snip}'" if snip else ""
    out: list[dict] = []

    def add(kind, topic, value, statement, importance, evidence):
        out.append({"kind": kind, "topic": topic, "value": value,
                    "statement": statement[:MAX_STATEMENT],
                    "importance": importance,
                    "evidence": evidence[:200]})

    # tool_fact: لكل أداة ما حدث لها فعلاً
    per_tool: dict[str, dict] = {}
    for s in executed:
        name = sanitize_secrets(s.get("tool"))
        if not name or s.get("status") == "rejected":
            continue
        t = per_tool.setdefault(name, {"ok": 0, "failed": 0, "reason": ""})
        if s["status"] == "ok":
            t["ok"] += 1
        else:
            t["failed"] += 1
            t["reason"] = t["reason"] or str(s.get("result") or "")
    for name, t in per_tool.items():
        counts = f"{t['ok']} ok / {t['failed']} failed call(s)"
        if t["failed"]:
            cause = classify(name, t["reason"])[0]
            reason = _snip(t["reason"], MAX_REASON)
            add("tool_fact", f"tool:{name}", f"fails:{cause}",
                f"Tool '{name}' failed (cause: {cause}"
                + (f"; recorded error: {reason}" if reason else "")
                + f"){ctx}.", 0.8, counts)
        else:
            add("tool_fact", f"tool:{name}", "works",
                f"Tool '{name}' ran successfully ({t['ok']} call(s)){ctx}.",
                0.5, counts)

    # task_outcome: نتيجة هدف مشابه
    if sig:
        add("task_outcome", f"goal:{sig}", status,
            f"A task like '{snip}' ended '{status}' after "
            f"{len(executed)} executed step(s).", 0.5,
            f"{len(executed)} executed step(s)")

    # procedure: تسلسل أنجز المهمة فعلاً (خطوتان ناجحتان فأكثر بلا إخفاق)
    ok_tools = [sanitize_secrets(s.get("tool")) for s in executed
                if s["status"] == "ok"]
    if (sig and status == "done" and len(ok_tools) >= MIN_STEPS_PROCEDURE
            and not any(s["status"] == "failed" for s in executed)):
        seq = ok_tools[:MAX_SEQUENCE]
        chain = " > ".join(seq)
        add("procedure", f"proc:{sig}:{chain}", "done",
            f"For goals like '{snip}', this tool sequence completed the "
            f"task: {chain}.", 0.6, f"{len(ok_tools)} ok step(s)")

    # decision: رفض المستخدم الصريح (انتهاء مهلة الموافقة ليس قراراً)
    seen_rej: set[str] = set()
    for s in executed:
        if s["status"] != "rejected":
            continue
        if EXPIRED_NOTE in str(s.get("result") or "").lower():
            continue
        name = sanitize_secrets(s.get("tool"))
        if not name or name in seen_rej:
            continue
        seen_rej.add(name)
        add("decision", f"decision:tool:{name}", "rejected",
            f"The user declined to run '{name}'{ctx}.", 0.6,
            "step rejected by the user")

    kept = [i for i in out if i["importance"] >= MIN_IMPORTANCE]
    kept.sort(key=lambda i: -i["importance"])
    return kept[:MAX_ITEMS_PER_TASK]


def _confidence(kind: str, support: int) -> float:
    base = BASE_CONFIDENCE[kind]
    return round(min(CONFIDENCE_CAP, base + CONFIDENCE_STEP * (support - 1)),
                 3)


class TaskKnowledge:
    def __init__(self, store, registry=None, library=None) -> None:
        # `registry`: سجل الأدوات الحالي (لتوفّر الأدوات ولمسودات B99)؛
        # `library`: مكتبة الإجراءات (B97) للاسترجاع المتكامل.
        self.store = store
        self.registry = registry
        self.library = library

    # ------------------------------------------------------------ قراءة
    def _rows(self, sql: str, *args) -> list[dict]:
        conn = self.store._conn()
        try:
            return [dict(r) for r in conn.execute(sql, args).fetchall()]
        finally:
            conn.close()

    def _support(self, owner_id: str, item_id: int) -> int:
        row = self._rows(
            "SELECT COUNT(DISTINCT source_id) AS n FROM "
            "task_knowledge_sources WHERE owner_id = ? AND item_id = ?",
            owner_id, item_id)
        return row[0]["n"] if row else 0

    def _public(self, owner_id: str, row: dict) -> dict:
        d = dict(row)
        d["support"] = self._support(owner_id, d["id"])
        return d

    # --------------------------------------------- 1 و2 و3. استخراج وربط
    def extract_task(self, owner_id: str, task) -> dict:
        """يستخرج معرفة مهمة منتهية ويربطها ويحدّث بها المعرفة القديمة، في
        معاملة واحدة. تكراره لمهمة واحدة بلا أثر. لا يُحفظ من المهمة غير
        العناصر القصيرة ومراجع مصدرها."""
        owner_id = self.store._validate_owner_id(owner_id)
        task_id = str(_get(task, "id") or "")
        base = {"policy": POLICY, "task_id": task_id,
                "stores_full_conversation": False}
        if _get(task, "status") not in FINISHED or not task_id:
            return {**base, "status": "skipped", "reason": "task_not_finished",
                    "items": []}
        done_before = self._rows(
            "SELECT DISTINCT item_id FROM task_knowledge_sources WHERE "
            "owner_id = ? AND source = 'agent_task' AND source_id = ?",
            owner_id, task_id)
        if done_before:
            return {**base, "status": "already_extracted", "items": [
                {"id": r["item_id"], "action": "existing"}
                for r in done_before]}
        cands = derive(task)
        if not cands:
            return {**base, "status": "skipped", "reason": "no_knowledge",
                    "items": []}

        ctx = self._task_context(owner_id, task)
        now = time.time()
        report: list[dict] = []
        conn = self.store._conn()
        try:
            conn.execute("BEGIN IMMEDIATE")
            try:
                for cand in cands:
                    report.append(self._store_one(conn, owner_id, cand,
                                                  ctx, now))
                conn.commit()
            except Exception:
                conn.rollback()
                raise
        finally:
            conn.close()
        return {**base, "status": "extracted", "items": report,
                "conflicts": sum(1 for r in report
                                 if r.get("conflicts_with"))}

    def _task_context(self, owner_id: str, task) -> dict:
        """ما يُربط به المصدر: المهارة المعتمدة وتشغيلها والإجراءات المعروضة
        وتجربة التشغيل. يُقرأ من سجل المهمة وجداولها، ولا يُخمَّن."""
        skill = _get(task, "skill") if isinstance(
            _get(task, "skill"), dict) else None
        run_id = _get(task, "skill_run_id") or None
        skill_id = skill.get("id") if skill else None
        version = skill.get("version") if skill else None
        run_created = None
        if run_id:
            row = self._rows(
                "SELECT skill_id, skill_version, status, created FROM "
                "skill_run_log WHERE owner_id = ? AND run_id = ?",
                owner_id, str(run_id))
            if row:
                run = row[0]
                if skill_id is None:
                    skill_id, version = run["skill_id"], run["skill_version"]
                run_created = run["created"]
        experience_id = None
        if skill_id is not None and run_created is not None:
            name = (skill or {}).get("name")
            if not name:
                found = self.store.get_skill(owner_id, int(skill_id))
                name = found["name"] if found else ""
            if name:
                from app.agent.procedure_library import ProcedureLibrary
                experience_id = ProcedureLibrary(
                    self.store)._experience_for(
                        owner_id, int(skill_id), name, run_created)
        shown = [int(p["id"]) for p in (_get(task, "procedures") or [])
                 if isinstance(p, dict) and isinstance(p.get("id"), int)]
        skill_tools = [s.get("tool") for s in ((skill or {}).get("steps")
                                               or []) if isinstance(s, dict)]
        created = _get(task, "created")
        return {
            "task_id": str(_get(task, "id")),
            "task_status": _get(task, "status"),
            "source_date": float(created) if isinstance(
                created, (int, float)) else time.time(),
            "skill_id": int(skill_id) if skill_id is not None else None,
            "skill_version": int(version) if version is not None else None,
            "skill_tools": [t for t in skill_tools if isinstance(t, str)],
            "run_id": str(run_id) if run_id else None,
            "experience_id": experience_id,
            "shown_procedures": shown,
        }

    def _store_one(self, conn, owner_id: str, cand: dict, ctx: dict,
                   now: float) -> dict:
        kind, topic, value = cand["kind"], cand["topic"], cand["value"]
        fp = _fp(owner_id, topic, value)
        row = conn.execute(
            "SELECT * FROM task_knowledge WHERE owner_id = ? AND "
            "fingerprint = ?", (owner_id, fp)).fetchone()
        conflicts: list[int] = []
        if row is not None:
            item_id, action = row["id"], "reinforced"
        else:
            rivals = ([dict(r) for r in conn.execute(
                "SELECT * FROM task_knowledge WHERE owner_id = ? AND "
                "topic = ? AND value != ? AND status != 'superseded'",
                (owner_id, topic, value)).fetchall()]
                if kind in SINGLE_VALUED else [])
            status = "disputed" if rivals else "active"
            item_id = conn.execute(
                "INSERT INTO task_knowledge (owner_id, fingerprint, kind,"
                " topic, value, statement, importance, base_confidence,"
                " confidence, status, first_source_date, last_source_date,"
                " created, updated) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (owner_id, fp, kind, topic, value, cand["statement"],
                 cand["importance"], BASE_CONFIDENCE[kind],
                 _confidence(kind, 1), status, ctx["source_date"],
                 ctx["source_date"], now, now)).lastrowid
            action = "created"
            conn.execute(
                "INSERT INTO task_knowledge_updates (owner_id, kind,"
                " item_id, reason, detail, created) VALUES (?,?,?,?,?,?)",
                (owner_id, "created", item_id, "new_item",
                 json.dumps({"source_id": ctx["task_id"]}), now))
            for old in rivals:
                conflicts.append(old["id"])
                self._open_conflict(conn, owner_id, old, item_id, value,
                                    ctx, now)
        # المصدر (إلحاق فقط) ثم إعادة حساب الثقة من عدد المهام المختلفة
        conn.execute(
            "INSERT OR IGNORE INTO task_knowledge_sources (owner_id,"
            " item_id, source, source_id, source_date, extracted_at,"
            " task_status, skill_id, skill_version, run_id, evidence,"
            " confidence) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",
            (owner_id, item_id, "agent_task", ctx["task_id"],
             ctx["source_date"], now, ctx["task_status"], ctx["skill_id"],
             ctx["skill_version"], ctx["run_id"], cand["evidence"],
             _confidence(kind, 1)))
        support = conn.execute(
            "SELECT COUNT(DISTINCT source_id) AS n FROM "
            "task_knowledge_sources WHERE owner_id = ? AND item_id = ?",
            (owner_id, item_id)).fetchone()["n"]
        conf = _confidence(kind, support)
        if action == "reinforced":
            conn.execute(
                "UPDATE task_knowledge SET confidence = ?, updated = ?,"
                " last_source_date = MAX(last_source_date, ?) WHERE id = ?",
                (conf, now, ctx["source_date"], item_id))
            conn.execute(
                "INSERT INTO task_knowledge_updates (owner_id, kind,"
                " item_id, reason, detail, created) VALUES (?,?,?,?,?,?)",
                (owner_id, "reinforced", item_id, "same_value_observed",
                 json.dumps({"source_id": ctx["task_id"],
                             "support": support, "confidence": conf}),
                 now))
            if row["status"] == "superseded" and row["superseded_by"]:
                conn.execute(
                    "INSERT INTO task_knowledge_updates (owner_id, kind,"
                    " item_id, other_item_id, reason, detail, resolution,"
                    " created) VALUES (?,?,?,?,?,?,?,?)",
                    (owner_id, "reobserved", item_id, row["superseded_by"],
                     "superseded_value_observed_again",
                     json.dumps({"source_id": ctx["task_id"]}), "open", now))
        else:
            conn.execute("UPDATE task_knowledge SET confidence = ? WHERE "
                         "id = ?", (conf, item_id))
        self._link(conn, owner_id, item_id, kind, cand, ctx, now)
        return {"id": item_id, "kind": kind, "topic": topic, "value": value,
                "action": action, "support": support, "confidence": conf,
                "conflicts_with": conflicts}

    def _open_conflict(self, conn, owner_id: str, old: dict, new_id: int,
                       new_value: str, ctx: dict, now: float) -> None:
        """يسجّل التعارض مفتوحاً ويعلّم الطرفين `disputed`. لا يغيّر جملة ولا
        يحذف شيئاً؛ الحالة السابقة تُحفظ في تفاصيل السجل."""
        old_support = conn.execute(
            "SELECT COUNT(DISTINCT source_id) AS n FROM "
            "task_knowledge_sources WHERE owner_id = ? AND item_id = ?",
            (owner_id, old["id"])).fetchone()["n"]
        detail = {"old_value": old["value"], "new_value": new_value,
                  "old_status_before": old["status"],
                  "old_confidence": old["confidence"],
                  "old_support": old_support,
                  "old_last_source_date": old["last_source_date"],
                  "new_source_date": ctx["source_date"],
                  "new_source_id": ctx["task_id"]}
        conn.execute(
            "INSERT INTO task_knowledge_updates (owner_id, kind, item_id,"
            " other_item_id, reason, detail, resolution, created) VALUES "
            "(?,?,?,?,?,?,?,?)",
            (owner_id, "conflict", new_id, old["id"], "value_changed",
             json.dumps(detail), "open", now))
        if old["status"] == "active":
            conn.execute("UPDATE task_knowledge SET status = 'disputed', "
                         "updated = ? WHERE id = ?", (now, old["id"]))

    def _link(self, conn, owner_id: str, item_id: int, kind: str,
              cand: dict, ctx: dict, now: float) -> None:
        def add(target_kind, target_id, basis, strength, detail=None):
            # رابط واحد لكل هدف؛ إن تكرر بأساس أقوى يُحتفظ بالأقوى (لا يُحذف)
            conn.execute(
                "INSERT INTO task_knowledge_links (owner_id, item_id,"
                " target_kind, target_id, basis, strength, detail, created)"
                " VALUES (?,?,?,?,?,?,?,?) ON CONFLICT(owner_id, item_id,"
                " target_kind, target_id) DO UPDATE SET basis = CASE WHEN "
                "excluded.strength > strength THEN excluded.basis ELSE "
                "basis END, detail = CASE WHEN excluded.strength > strength"
                " THEN excluded.detail ELSE detail END, strength = MAX("
                "strength, excluded.strength)",
                (owner_id, item_id, target_kind, int(target_id), basis,
                 strength, json.dumps(detail or {}), now))

        tool = (cand["topic"].split(":", 1)[1]
                if kind == "tool_fact" else None)
        if ctx["skill_id"] is not None and (
                tool is None or tool in ctx["skill_tools"]
                or not ctx["skill_tools"]):
            add("skill", ctx["skill_id"], "task_skill", 1.0,
                {"version": ctx["skill_version"], "run_id": ctx["run_id"]})
            if ctx["experience_id"] is not None:
                add("experience", ctx["experience_id"], "skill_run", 0.8,
                    {"run_id": ctx["run_id"]})
        if tool is not None:   # مهارات تستعمل الأداة فعلاً في خطتها
            for sid in self._skills_using(owner_id, {tool}):
                add("skill", sid, "uses_tool", 0.6, {"tool": tool})
        if kind in ("procedure", "task_outcome", "tool_fact"):
            for pid in ctx["shown_procedures"]:
                add("procedure", pid, "shown_in_task", 0.5)
        if kind == "procedure":
            seq = set(cand["topic"].rsplit(":", 1)[1].split(" > "))
            for row in self._rows(
                    "SELECT id, conditions FROM procedures WHERE owner_id"
                    " = ? AND status = 'active'", owner_id):
                req = set(_json(row["conditions"], {}).get(
                    "required_tools") or [])
                if req and req == seq:
                    add("procedure", row["id"], "same_tools", 1.0)

    def _skills_using(self, owner_id: str, tools: set[str],
                      require_all: bool = False) -> list[int]:
        """المهارات التي تذكر خطتها المحفوظة هذه الأدوات (قراءة خطة JSON)."""
        from app.agent.skill_runner import parse_plan
        found = []
        for sk in self.store.list_skills(owner_id, MAX_SKILL_SCAN):
            steps, problems = parse_plan(sk.get("content") or "")
            if problems:
                continue
            used = {s.get("tool") for s in steps if isinstance(s, dict)}
            if (tools <= used) if require_all else bool(tools & used):
                found.append(sk["id"])
        return found

    # ------------------------------------------------------ قراءة المعرفة
    def list(self, owner_id: str, kind: str | None = None,
             status: str | None = None, limit: int = 50) -> list[dict]:
        owner_id = self.store._validate_owner_id(owner_id)
        if kind is not None and kind not in KINDS:
            raise ValueError(f"kind must be one of {', '.join(KINDS)}")
        if status is not None and status not in STATUSES:
            raise ValueError(f"status must be one of {', '.join(STATUSES)}")
        sql, args = "SELECT * FROM task_knowledge WHERE owner_id = ?", [
            owner_id]
        if kind:
            sql, args = sql + " AND kind = ?", args + [kind]
        if status:
            sql, args = sql + " AND status = ?", args + [status]
        limit = max(1, min(int(limit), LIST_LIMIT))
        rows = self._rows(sql + " ORDER BY id DESC LIMIT ?", *args, limit)
        return [self._public(owner_id, r) for r in rows]

    def get(self, owner_id: str, item_id: int) -> dict | None:
        """العنصر بمصادره وروابطه وتاريخ تحديثاته كاملاً."""
        owner_id = self.store._validate_owner_id(owner_id)
        rows = self._rows("SELECT * FROM task_knowledge WHERE id = ? AND "
                          "owner_id = ?", int(item_id), owner_id)
        if not rows:
            return None
        item = self._public(owner_id, rows[0])
        item["sources"] = self._rows(
            "SELECT source, source_id, source_date, extracted_at, "
            "task_status, skill_id, skill_version, run_id, evidence, "
            "confidence FROM task_knowledge_sources WHERE owner_id = ? AND"
            " item_id = ? ORDER BY id", owner_id, item["id"])
        item["links"] = [
            {**r, "detail": _json(r["detail"], {})} for r in self._rows(
                "SELECT target_kind, target_id, basis, strength, detail "
                "FROM task_knowledge_links WHERE owner_id = ? AND item_id ="
                " ? ORDER BY id", owner_id, item["id"])]
        item["updates"] = [
            {**r, "detail": _json(r["detail"], {})} for r in self._rows(
                "SELECT id, kind, other_item_id, reason, detail, "
                "resolution, note, created, resolved_at FROM "
                "task_knowledge_updates WHERE owner_id = ? AND (item_id = "
                "? OR other_item_id = ?) ORDER BY id",
                owner_id, item["id"], item["id"])]
        item["usage"] = self._usage(owner_id, item["id"])
        return item

    def _usage(self, owner_id: str, item_id: int) -> dict:
        rows = self._rows(
            "SELECT task_status FROM task_knowledge_usage WHERE owner_id ="
            " ? AND item_id = ?", owner_id, item_id)
        n = len(rows)
        done = sum(1 for r in rows if r["task_status"] == "done")
        return {"shown": n, "done": done, "failed": n - done,
                "smoothed_rate": round((done + 1) / (n + 2), 3)}

    # --------------------------------------------------- 3. قرار التعارض
    def conflicts(self, owner_id: str, open_only: bool = True,
                  limit: int = 50) -> list[dict]:
        owner_id = self.store._validate_owner_id(owner_id)
        limit = max(1, min(int(limit), LIST_LIMIT))
        where = "resolution = 'open'" if open_only else "resolution != ''"
        out = []
        for r in self._rows(
                "SELECT * FROM task_knowledge_updates WHERE owner_id = ? "
                f"AND {where} ORDER BY id DESC LIMIT ?", owner_id, limit):
            sides = {}
            for key in ("item_id", "other_item_id"):
                rows = self._rows(
                    "SELECT id, kind, value, statement, confidence, status,"
                    " last_source_date FROM task_knowledge WHERE id = ? AND"
                    " owner_id = ?", r[key], owner_id) if r[key] else []
                sides[key] = ({**rows[0], "support": self._support(
                    owner_id, rows[0]["id"])} if rows else None)
            out.append({"id": r["id"], "kind": r["kind"],
                        "reason": r["reason"], "resolution": r["resolution"],
                        "detail": _json(r["detail"], {}), "note": r["note"],
                        "created": r["created"],
                        "new": sides["item_id"], "old": sides["other_item_id"]})
        return out

    def resolve(self, owner_id: str, update_id: int, keep: str,
                note: str = "") -> dict:
        """قرار صريح في تعارض مفتوح: `new` أو `old` أو `both`. ما يُترك جانباً
        يصير `superseded` ويبقى بتاريخه ومصادره. لا حذف."""
        owner_id = self.store._validate_owner_id(owner_id)
        if keep not in RESOLUTIONS:
            raise ValueError("keep must be 'new', 'old' or 'both'")
        note = _snip(note, MAX_NOTE)
        now = time.time()
        conn = self.store._conn()
        try:
            conn.execute("BEGIN IMMEDIATE")
            try:
                up = conn.execute(
                    "SELECT * FROM task_knowledge_updates WHERE id = ? AND "
                    "owner_id = ?", (int(update_id), owner_id)).fetchone()
                if up is None:
                    raise KeyError("Conflict not found")
                if up["resolution"] != "open":
                    raise ValueError("This conflict is not open")
                new_id, old_id = up["item_id"], up["other_item_id"]
                loser = {"new": old_id, "old": new_id}.get(keep)
                winner = {"new": new_id, "old": old_id}.get(keep)
                if loser is not None:
                    conn.execute(
                        "UPDATE task_knowledge SET status = 'superseded',"
                        " superseded_by = ?, updated = ? WHERE id = ? AND "
                        "owner_id = ?", (winner, now, loser, owner_id))
                conn.execute(
                    "UPDATE task_knowledge_updates SET resolution = ?, "
                    "note = ?, resolved_at = ? WHERE id = ?",
                    ({"new": "kept_new", "old": "kept_old",
                      "both": "kept_both"}[keep], note, now, up["id"]))
                for item_id in (new_id, old_id):
                    self._refresh_status(conn, owner_id, item_id, now)
                conn.commit()
            except Exception:
                conn.rollback()
                raise
        finally:
            conn.close()
        return {"update_id": int(update_id), "resolution": f"kept_{keep}",
                "deleted": False,
                "items": [self.get(owner_id, i) for i in (new_id, old_id)]}

    @staticmethod
    def _refresh_status(conn, owner_id: str, item_id: int,
                        now: float) -> None:
        """`disputed` ما دام له تعارض مفتوح، وإلا `active`. المستبعد يبقى."""
        row = conn.execute("SELECT status FROM task_knowledge WHERE id = ?",
                           (item_id,)).fetchone()
        if row is None or row["status"] == "superseded":
            return
        has_open = conn.execute(
            "SELECT 1 FROM task_knowledge_updates WHERE owner_id = ? AND "
            "kind = 'conflict' AND resolution = 'open' AND (item_id = ? OR"
            " other_item_id = ?) LIMIT 1",
            (owner_id, item_id, item_id)).fetchone()
        status = "disputed" if has_open else "active"
        if status != row["status"]:
            conn.execute("UPDATE task_knowledge SET status = ?, updated = ?"
                         " WHERE id = ?", (status, now, item_id))

    # -------------------------------------------------- 4. الاسترجاع
    def retrieve(self, owner_id: str, goal: str, context: str = "",
                 available_tools=None, limit: int = 3,
                 with_procedures: bool = True) -> dict:
        """المعرفة المناسبة لهدف المهمة وما يرتبط بها من مهارات وإجراءات
        وتجارب. قراءة فقط: لا يُنفَّذ شيء ولا يُسجَّل شيء. عند عدم وجود
        مناسب يقول ذلك فلا يُختلق شيء. المستبعَدة لا تُعرض؛ والمتنازَع
        عليها تُعرض بعلامتها وتعارضها."""
        mem = _mem()
        owner_id = self.store._validate_owner_id(owner_id)
        goal = " ".join((goal or "").split())[:MAX_GOAL_CHARS]
        wanted = mem.query_words(goal)
        if not wanted:
            raise ValueError("Task description cannot be empty")
        limit = max(0, min(int(limit), RETRIEVE_LIMIT))
        have = (set(available_tools) if available_tools is not None else
                (set(self.registry.names()) if self.registry is not None
                 else None))
        ctx_words = mem.tokens(sanitize_secrets(context or "")[:2000]) \
            - wanted
        now = time.time()
        ranked = []
        for row in self._rows(
                "SELECT * FROM task_knowledge WHERE owner_id = ? AND status"
                " != 'superseded' ORDER BY id", owner_id):
            text = f"{row['statement']} {row['topic'].replace('_', ' ')}"
            matched = sorted(w for w in wanted
                             if mem.MemoryStore._score_text({w}, text))
            compat = len(matched) / len(wanted)
            if compat < MIN_MATCH:
                continue
            usage = self._usage(owner_id, row["id"])
            ctx_hit = (sum(1 for w in ctx_words
                           if mem.MemoryStore._score_text({w}, text))
                       / len(ctx_words)) if ctx_words else 0.0
            score = (W_MATCH * compat + W_CONF * row["confidence"]
                     + W_IMP * row["importance"]
                     + W_USAGE * usage["smoothed_rate"] + 0.05 * ctx_hit)
            if row["status"] == "disputed":
                score *= DISPUTED_FACTOR
            ranked.append((round(score, 3), compat, row["id"], row, usage,
                           matched))
        ranked.sort(key=lambda r: r[:3], reverse=True)
        top = ranked[:limit]
        base = {"goal": goal, "executed": False, "caveat": CAVEAT}
        items = [self._retrieved(owner_id, sc, c, row, usage, m, now)
                 for sc, c, _, row, usage, m in top]
        skills = self._related_skills(owner_id, items, have)
        procedures = self._related_procedures(owner_id, goal, context, items,
                                              have, with_procedures)
        experiences = self._related_experiences(owner_id, items)
        if not (items or procedures):
            return {**base, "status": "no_match", "knowledge": [],
                    "skills": [], "procedures": [], "experiences": [],
                    "guidance": "No recorded knowledge fits; plan this task "
                                "normally and do not pretend to remember "
                                "anything."}
        return {**base, "status": "found", "knowledge": items,
                "skills": skills, "procedures": procedures,
                "experiences": experiences,
                "guidance": "Suggestions only: nothing was run. Disputed "
                            "items conflict with another record; treat "
                            "them with caution."}

    def _retrieved(self, owner_id: str, score: float, compat: float,
                   row: dict, usage: dict, matched: list, now: float
                   ) -> dict:
        sources = self._rows(
            "SELECT source, source_id, source_date, task_status FROM "
            "task_knowledge_sources WHERE owner_id = ? AND item_id = ? "
            "ORDER BY source_date DESC LIMIT 3", owner_id, row["id"])
        links = self._rows(
            "SELECT target_kind, target_id, basis, strength FROM "
            "task_knowledge_links WHERE owner_id = ? AND item_id = ? "
            "ORDER BY strength DESC, id", owner_id, row["id"])
        rivals = [r["other_item_id"] if r["item_id"] == row["id"]
                  else r["item_id"] for r in self._rows(
                      "SELECT item_id, other_item_id FROM "
                      "task_knowledge_updates WHERE owner_id = ? AND kind ="
                      " 'conflict' AND resolution = 'open' AND (item_id = ?"
                      " OR other_item_id = ?)", owner_id, row["id"],
                      row["id"])]
        return {
            "id": row["id"], "kind": row["kind"], "topic": row["topic"],
            "value": row["value"], "statement": row["statement"],
            "confidence": row["confidence"], "importance": row["importance"],
            "status": row["status"], "disputed": row["status"] == "disputed",
            "open_conflicts_with": rivals,
            "support": self._support(owner_id, row["id"]),
            "last_source_date": row["last_source_date"],
            "stale": (now - row["last_source_date"]) > STALE_DAYS * 86400,
            "sources": sources, "links": links, "usage": usage,
            "score": score, "compatibility": round(compat, 3),
            "matched_terms": matched}

    def _related_skills(self, owner_id: str, items: list[dict], have
                        ) -> list[dict]:
        from app.agent.skill_runner import parse_plan
        via: dict[int, list[int]] = {}
        for it in items:
            for ln in it["links"]:
                if ln["target_kind"] == "skill":
                    via.setdefault(ln["target_id"], []).append(it["id"])
        out = []
        for sid, ids in via.items():
            sk = self.store.get_skill(owner_id, sid)
            if sk is None:
                continue
            steps, problems = parse_plan(sk.get("content") or "")
            tools = ([] if problems else list(dict.fromkeys(
                s.get("tool") for s in steps if isinstance(s, dict))))
            out.append({"id": sid, "name": sk["name"],
                        "version": sk["version"], "via_knowledge": ids,
                        "tools": tools,
                        "tools_available": (None if have is None else
                                            all(t in have for t in tools))})
        return out

    def _related_procedures(self, owner_id: str, goal: str, context: str,
                            items: list[dict], have, with_library: bool
                            ) -> list[dict]:
        found: dict[int, dict] = {}
        for it in items:
            for ln in it["links"]:
                if ln["target_kind"] == "procedure":
                    rows = self._rows(
                        "SELECT id, title, status FROM procedures WHERE id"
                        " = ? AND owner_id = ?", ln["target_id"], owner_id)
                    if rows and rows[0]["status"] == "active":
                        p = found.setdefault(rows[0]["id"], {
                            "id": rows[0]["id"], "title": rows[0]["title"],
                            "via": []})
                        p["via"].append(f"knowledge:{it['id']}")
        if with_library and self.library is not None:
            try:
                lib = self.library.retrieve(
                    owner_id, goal, context,
                    available_tools=(sorted(have) if have is not None
                                     else None), limit=2)
            except Exception:  # noqa: BLE001
                lib = {}
            for p in (lib.get("procedures") or []) if isinstance(
                    lib, dict) else []:
                if isinstance(p, dict) and isinstance(p.get("id"), int):
                    e = found.setdefault(p["id"], {
                        "id": p["id"], "title": p.get("title"), "via": []})
                    e["via"].append("library_match")
        return list(found.values())

    def _related_experiences(self, owner_id: str, items: list[dict]
                             ) -> list[dict]:
        out, seen = [], set()
        for it in items:
            for ln in it["links"]:
                if ln["target_kind"] != "experience" or ln["target_id"] \
                        in seen:
                    continue
                seen.add(ln["target_id"])
                exp = self.store.get_experience(owner_id, ln["target_id"])
                if exp:
                    out.append({"id": exp["id"], "title": exp["title"],
                                "category": exp["category"],
                                "outcome": _snip(exp.get("outcome"), 150),
                                "via_knowledge": it["id"]})
        return out

    def record_usage(self, owner_id: str, task_id: str, item_ids: list,
                     task_status: str) -> int:
        """يربط المعرفة المعروضة على مهمة بنتيجتها (مرة لكل مهمة وعنصر).
        يعيد عدد الصفوف المضافة. لا يغيّر العناصر؛ يُستعمل في الترتيب
        والاقتراحات فقط."""
        owner_id = self.store._validate_owner_id(owner_id)
        if task_status not in FINISHED or not task_id:
            return 0
        added = 0
        conn = self.store._conn()
        try:
            with conn:
                for item_id in {int(i) for i in item_ids or []}:
                    if conn.execute(
                            "SELECT 1 FROM task_knowledge WHERE id = ? AND "
                            "owner_id = ?", (item_id, owner_id)).fetchone():
                        added += conn.execute(
                            "INSERT OR IGNORE INTO task_knowledge_usage "
                            "(owner_id, item_id, task_id, task_status, "
                            "created) VALUES (?,?,?,?,?)",
                            (owner_id, item_id, str(task_id), task_status,
                             time.time())).rowcount
        finally:
            conn.close()
        return added

    # ------------------------------------------------ 5. حلقة التعلّم
    def suggest(self, owner_id: str) -> dict:
        """يولّد اقتراحات مهارات مستقبلية **غير نشطة** من المعرفة ونتائج
        التنفيذ. استدعاء صريح؛ لا يُنشئ ولا يغيّر مهارة. اقتراح رُفض سابقاً
        لا يُقترح ثانية، وما هو معلّق يُحدَّث دليله فقط."""
        owner_id = self.store._validate_owner_id(owner_id)
        created, existing, skipped = [], [], []
        for cand in (self._new_skill_candidates(owner_id, skipped)
                     + self._improve_candidates(owner_id, skipped)):
            fp = _fp(owner_id, cand["kind"], cand["key"])
            now = time.time()
            conn = self.store._conn()
            try:
                with conn:
                    row = conn.execute(
                        "SELECT id, status FROM task_knowledge_suggestions "
                        "WHERE owner_id = ? AND fingerprint = ?",
                        (owner_id, fp)).fetchone()
                    if row is None:
                        sid = conn.execute(
                            "INSERT INTO task_knowledge_suggestions "
                            "(owner_id, fingerprint, kind, title, rationale,"
                            " evidence, target_skill_id, created, updated)"
                            " VALUES (?,?,?,?,?,?,?,?,?)",
                            (owner_id, fp, cand["kind"], cand["title"],
                             cand["rationale"],
                             json.dumps(cand["evidence"],
                                        ensure_ascii=False),
                             cand.get("skill_id"), now, now)).lastrowid
                        created.append(sid)
                        continue
                    if row["status"] == "pending":
                        conn.execute(
                            "UPDATE task_knowledge_suggestions SET evidence"
                            " = ?, updated = ? WHERE id = ?",
                            (json.dumps(cand["evidence"],
                                        ensure_ascii=False), now, row["id"]))
                    existing.append({"id": row["id"],
                                     "status": row["status"]})
            finally:
                conn.close()
        return {"created": created, "existing": existing,
                "skipped": skipped, "activated": False,
                "suggestions": self.suggestions(owner_id, "pending")}

    def _sources_of(self, owner_id: str, item_id: int) -> list[dict]:
        return self._rows(
            "SELECT source_id, source_date, task_status, skill_id FROM "
            "task_knowledge_sources WHERE owner_id = ? AND item_id = ? "
            "ORDER BY source_date", owner_id, item_id)

    def _new_skill_candidates(self, owner_id: str, skipped: list) -> list:
        out = []
        for row in self._rows(
                "SELECT * FROM task_knowledge WHERE owner_id = ? AND kind ="
                " 'procedure' AND status = 'active' ORDER BY id", owner_id):
            srcs = self._sources_of(owner_id, row["id"])
            tasks = sorted({s["source_id"] for s in srcs})
            if (len(tasks) < MIN_SUPPORT
                    or row["confidence"] < MIN_SUGGEST_CONFIDENCE):
                continue
            chain = row["topic"].rsplit(":", 1)[1]
            tools = set(chain.split(" > "))
            if self._skills_using(owner_id, tools, require_all=True):
                skipped.append({"item_id": row["id"],
                                "reason": "covered_by_existing_skill"})
                continue
            snip = row["statement"].split("'")[1] if "'" in row[
                "statement"] else ""
            out.append({
                "kind": "new_skill", "key": row["topic"],
                "title": f"Skill candidate: {chain}",
                "rationale": (f"The tool sequence {chain} completed the "
                              f"task in {len(tasks)} different tasks and no"
                              " saved skill covers it. A reviewed skill "
                              "could make it reusable."),
                "evidence": {
                    "item_ids": [row["id"]], "tools": chain.split(" > "),
                    "support": len(tasks), "task_ids": tasks[:10],
                    "confidence": row["confidence"],
                    "last_source_date": row["last_source_date"],
                    "goal_example": snip,
                    "usage": self._usage(owner_id, row["id"])}})
        return out

    def _improve_candidates(self, owner_id: str, skipped: list) -> list:
        groups: dict[tuple, dict] = {}
        for row in self._rows(
                "SELECT * FROM task_knowledge WHERE owner_id = ? AND kind ="
                " 'tool_fact' AND value LIKE 'fails:%' AND status != "
                "'superseded' ORDER BY id", owner_id):
            tasks_by_skill: dict[int, set] = {}
            for s in self._sources_of(owner_id, row["id"]):
                if s["skill_id"] is not None:
                    tasks_by_skill.setdefault(s["skill_id"], set()).add(
                        s["source_id"])
            for sid, tasks in tasks_by_skill.items():
                g = groups.setdefault((sid, row["id"]), {
                    "row": row, "tasks": set()})
                g["tasks"] |= tasks
        out = []
        for (sid, _), g in groups.items():
            row, tasks = g["row"], sorted(g["tasks"])
            if len(tasks) < MIN_SUPPORT:
                continue
            skill = self.store.get_skill(owner_id, sid)
            if skill is None:
                skipped.append({"item_id": row["id"],
                                "reason": "skill_missing"})
                continue
            from app.agent.skill_quality import SkillQuality
            ev = SkillQuality(self.store).evaluation(owner_id, sid)
            tool = row["topic"].split(":", 1)[1]
            cause = row["value"].split(":", 1)[1]
            out.append({
                "kind": "improve_skill", "key": f"{sid}:{row['topic']}:"
                                                f"{row['value']}",
                "skill_id": sid,
                "title": f"Review skill '{skill['name']}': '{tool}' keeps "
                         f"failing ({cause})",
                "rationale": (f"Inside skill #{sid} the tool '{tool}' "
                              f"failed with cause '{cause}' in "
                              f"{len(tasks)} different tasks. A reviewed "
                              "change to that step may help; nothing was "
                              "changed."),
                "evidence": {
                    "item_ids": [row["id"]], "tool": tool, "cause": cause,
                    "skill_id": sid, "skill_version": skill["version"],
                    "support": len(tasks), "task_ids": tasks[:10],
                    "confidence": row["confidence"],
                    "observed_runs": (ev or {}).get("current"),
                    "usage": self._usage(owner_id, row["id"])}})
        return out

    def suggestions(self, owner_id: str, status: str | None = None,
                    limit: int = 50) -> list[dict]:
        owner_id = self.store._validate_owner_id(owner_id)
        if status is not None and status not in SUGGESTION_STATUSES:
            raise ValueError("status must be pending, approved or rejected")
        sql, args = ("SELECT * FROM task_knowledge_suggestions WHERE "
                     "owner_id = ?"), [owner_id]
        if status:
            sql, args = sql + " AND status = ?", args + [status]
        limit = max(1, min(int(limit), LIST_LIMIT))
        return [self._suggestion_public(r) for r in self._rows(
            sql + " ORDER BY id DESC LIMIT ?", *args, limit)]

    @staticmethod
    def _suggestion_public(row: dict) -> dict:
        d = dict(row)
        d["evidence"] = _json(d["evidence"], {})
        d["handoff"] = _json(d["handoff"], {})
        d["active"] = False
        return d

    def suggestion(self, owner_id: str, suggestion_id: int) -> dict | None:
        owner_id = self.store._validate_owner_id(owner_id)
        rows = self._rows("SELECT * FROM task_knowledge_suggestions WHERE "
                          "id = ? AND owner_id = ?", int(suggestion_id),
                          owner_id)
        return self._suggestion_public(rows[0]) if rows else None

    def approve(self, owner_id: str, suggestion_id: int, note: str = "",
                confirm: bool = False, to_draft: bool = False) -> dict:
        """موافقة المستخدم الصريحة (`confirm=True`) تسجّل القرار فقط ولا تفعّل
        شيئاً. مع `to_draft` لمقترح مهارة جديدة تُنشأ عبر B99 **مسودة غير
        نشطة** (تحتاج تحققاً واختباراً وقبولاً منفصلاً). اقتراح التحسين
        يُنفَّذ عبر مسار B93 وB96 بقرار منفصل."""
        owner_id = self.store._validate_owner_id(owner_id)
        if confirm is not True:
            raise ValueError("Approval requires an explicit confirm=true "
                             "from the user")
        sug = self.suggestion(owner_id, suggestion_id)
        if sug is None:
            raise KeyError("Suggestion not found")
        if sug["status"] != "pending":
            raise ValueError(f"Suggestion is already {sug['status']}")
        handoff: dict = {}
        if to_draft:
            if sug["kind"] != "new_skill":
                raise ValueError("Only new-skill suggestions can become "
                                 "drafts")
            if self.registry is None:
                raise ValueError("No tool registry is available for drafts")
            from app.agent.skill_drafts import SkillDrafts
            example = sug["evidence"].get("goal_example") or ""
            if not example:
                raise ValueError("The suggestion has no goal to draft from")
            res = SkillDrafts(self.store, self.registry).propose(
                owner_id, example)
            handoff = {"draft_ids": [d["id"] for d in res.get("drafts", [])
                                     if isinstance(d, dict) and "id" in d],
                       "skipped": res.get("skipped", [])}
        now = time.time()
        conn = self.store._conn()
        try:
            with conn:
                conn.execute(
                    "UPDATE task_knowledge_suggestions SET status = "
                    "'approved', decision_note = ?, handoff = ?, updated ="
                    " ?, decided = ? WHERE id = ? AND owner_id = ? AND "
                    "status = 'pending'",
                    (_snip(note, MAX_NOTE), json.dumps(handoff), now, now,
                     sug["id"], owner_id))
        finally:
            conn.close()
        out = self.suggestion(owner_id, sug["id"])
        out["activated"] = False
        out["next_step"] = (
            "A draft was created and is inactive; review, validate, test and"
            " accept it through /skill-drafts." if handoff.get("draft_ids")
            else "Nothing was activated. Use /skill-drafts or "
                 "/skill-proposals (B93/B96) to act on this, each with its "
                 "own approval.")
        return out

    def reject(self, owner_id: str, suggestion_id: int,
               reason: str = "") -> dict:
        owner_id = self.store._validate_owner_id(owner_id)
        sug = self.suggestion(owner_id, suggestion_id)
        if sug is None:
            raise KeyError("Suggestion not found")
        if sug["status"] != "pending":
            raise ValueError(f"Suggestion is already {sug['status']}")
        now = time.time()
        conn = self.store._conn()
        try:
            with conn:
                conn.execute(
                    "UPDATE task_knowledge_suggestions SET status = "
                    "'rejected', decision_note = ?, updated = ?, decided ="
                    " ? WHERE id = ? AND owner_id = ? AND status = "
                    "'pending'", (_snip(reason, MAX_NOTE), now, now,
                                  sug["id"], owner_id))
        finally:
            conn.close()
        return self.suggestion(owner_id, sug["id"])

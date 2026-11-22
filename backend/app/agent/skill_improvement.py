"""تحويل نتائج التعلّم إلى مقترحات لتحسين المهارات (B93).

يعمل فوق البنية الحالية ولا يُنشئ نظام مهارات موازياً: المهارات في جدول
`skills`، وإصداراتها في `skill_versions` (B83)، وإخفاقاتها في
`execution_failures` (B87)، وأثر التوصيات في `recommendation_outcomes` (B92).
الإضافة الوحيدة جدول `skill_proposals` (CREATE TABLE IF NOT EXISTS) يحفظ
**المقترحات غير النشطة**:

* المقترح إصدار مرشَّح كامل (النص المقترح للمهارة) لكنه ليس نشطاً: لا يظهر في
  `skills` ولا في `skill_versions`، ولا يستخدمه المحدِّد ولا المشغّل ولا الوكيل.
  رقم الإصدار الفعلي يُعطى له عند القبول فقط.
* المهارة النشطة لا تُعدَّل أبداً من هنا إلا بعد قبول صريح (`accept`)، وعندها
  يُنشأ إصدار جديد عبر `SkillQuality.improve` نفسها (الإصدار السابق يبقى مخزَّناً
  كما هو). الرفض (`reject`) لا يمسّ المهارة. والرجوع إلى إصدار سابق (`rollback`)
  يُنشئ أيضاً إصداراً جديداً بنصّ القديم، فلا يُحذف شيء من التاريخ.
* لا يُنشأ أي مقترح تلقائياً أثناء التشغيل: الاكتشاف (`candidates`) قراءة فقط،
  والتوليد (`propose`) استدعاء صريح.

الاكتشاف: مهارة (خطة JSON قابلة للتنفيذ) تكرّر فيها الإخفاق نفسه (خطوة +
أداة + سبب معروف) في إصدارها الحالي، في تشغيلين مختلفين فأكثر، **رغم وجود
توصية مجرَّبة** (مستواها `reliable` أو `proven` في B92) للأداة والسبب نفسيهما.

التغيير المقترح محافظ ومحدَّد القواعد (لا نموذج ولا اختراع): إضافة ملاحظة
(`note`) قصيرة إلى الخطوة الفاشلة بنصيحة التوصية المجرَّبة. لا تُخترع وسائط ولا
أدوات ولا خطوات جديدة، لأن ذلك يحتاج معرفة لا تتوفر في السجلات. الملاحظة تظهر
للمستخدم عند الموافقة على الخطوة وتُدرج في خطة الوكيل، فلها أثر فعلي. كل مقترح
يحمل أسباب التغيير ومراجع الأدلة: أرقام الإخفاقات والتجارب والتشغيلات ونتائج
التوصية المجرَّبة ومصادرها.

المقترح يُهمَل (`superseded`) إن تغيّرت المهارة بعد إنشائه، ولا يُطبَّق على
نص غير الذي بُني عليه.

اعتماد المقترح وتفعيله (B94): فوق البنية نفسها، بلا نظام موازٍ.

* التحقق (`validate`، قراءة فقط): سلامة الإصدار المقترح واكتمال خطواته
  ومتطلباتها قبل أي اعتماد (خطة صالحة، الخطوات كاملة وأدواتها ووسائطها كما هي
  والفرق ملاحظات فقط ومطابق لـ `changes`، أدلة موجودة، الأدوات متاحة ووسائطها
  تامّة في سجل الأدوات الحالي). `accept` يعيد التحقق نفسه ويرفض عند أي فشل.
* التفعيل: `accept` يتطلب `confirm=True` (موافقة المستخدم الصريحة). كل شيء في
  معاملة واحدة بقفل كتابة: إعادة فحص أن المهارة لم تتغيّر، إنشاء الإصدار الجديد
  وجعله الحالي، قراءة مرتدة للتأكد، تحديث المقترح، وتسجيل التفعيل. أي إخفاق
  يُلغي المعاملة كلها فتبقى المهارة النشطة كما كانت. الإصدار السابق يبقى
  مخزَّناً، وتشغيل جارٍ يحتفظ بنسخته من الخطة فلا يتأثر بالتبديل.
* سجل التفعيل: جدول إضافي `skill_activations` (إلحاق فقط، يُحدَّث فيه عمود
  الحالة وحده): الإصدار السابق والجديد، المقترح، مصدر التحسين (الأدلة)،
  وقت الموافقة ووقت التفعيل، ملاحظة الموافقة، وبصمة النص المفعَّل.
* الرجوع: `rollback` يُنشئ إصداراً جديداً بنصّ إصدار سابق ويسجّله. وإن فشل
  الإصدار المفعَّل أثناء الاستخدام (`usage_health`: مستوى موثوقيته
  `unreliable` من سجل التشغيل بقواعد B83) يرجع `rollback_failed` إلى الإصدار الذي كان
  قبل التفعيل بطلب صريح. لا رجوع ولا تفعيل تلقائي أبداً.
"""
from __future__ import annotations

import hashlib
import json
import sqlite3
import time

from app.agent.failure_log import (FailureLimits, FailureLog, _ADVICE,
                                   sanitize_secrets)
from app.agent.skill_quality import (SkillQuality, current_version,
                                     reliability_level)

MIN_FAILURES = 2          # أقل إخفاقات للخطوة نفسها في الإصدار الحالي
MIN_RUNS = 2              # في تشغيلين مختلفين على الأقل
MAX_NOTE_CHARS = 200      # حد ملاحظة الخطوة عند التنفيذ
MAX_REFS = 5
MAX_CONTENT_CHARS = 4000  # حد نص المهارة في SkillQuality.improve
MAX_NOTE_DECISION_CHARS = 300
PROPOSAL_LIMIT = 100
STATUSES = ("pending", "accepted", "rejected", "superseded")
_RANK = {"proven": 2, "reliable": 1}

# ملاحظات قصيرة حسب السبب (نص للنموذج وللمستخدم عند الموافقة، بالإنجليزية كبقية
# تعليمات النموذج). ثابتة، لا تُولَّد.
_NOTES = {
    "tool_unavailable": "Check this integration is connected first; if not, "
                        "do not rely on this step.",
    "bad_arguments": "Validate this step's arguments against the tool's "
                     "parameters before calling it.",
    "auth": "Check the integration is connected and allowed first; retrying "
            "unchanged will likely fail the same way.",
    "not_found": "Verify the identifier or path with a read tool before "
                 "this step.",
    "rate_limit": "Space out calls and wait before any retry; do not repeat "
                  "the same call at once.",
    "unavailable": "Service may be temporarily unreachable; run a cheap "
                   "read-only check first and retry later.",
}


def ensure_tables(conn: sqlite3.Connection) -> None:
    conn.execute(
        "CREATE TABLE IF NOT EXISTS skill_proposals ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "skill_id INTEGER NOT NULL,"
        "base_version INTEGER NOT NULL,"
        "base_hash TEXT NOT NULL,"
        "fingerprint TEXT NOT NULL,"
        "status TEXT NOT NULL DEFAULT 'pending' CHECK(status IN "
        "('pending','accepted','rejected','superseded')),"
        "name TEXT NOT NULL,"
        "description TEXT NOT NULL DEFAULT '',"
        "content TEXT NOT NULL,"
        "reason TEXT NOT NULL,"
        "summary TEXT NOT NULL DEFAULT '',"
        "changes TEXT NOT NULL DEFAULT '[]',"
        "evidence TEXT NOT NULL DEFAULT '{}',"
        "created REAL NOT NULL,"
        "decided REAL,"
        "decision_note TEXT NOT NULL DEFAULT '',"
        "resulting_version INTEGER,"
        "UNIQUE(owner_id, skill_id, base_version, fingerprint))"
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_skill_proposals_skill "
        "ON skill_proposals(owner_id, skill_id, id)"
    )
    # سجل التفعيل (B94): إلحاق فقط، وعمود الحالة وحده يُحدَّث.
    conn.execute(
        "CREATE TABLE IF NOT EXISTS skill_activations ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "skill_id INTEGER NOT NULL,"
        "kind TEXT NOT NULL CHECK(kind IN ('accept','rollback')),"
        "from_version INTEGER NOT NULL,"
        "to_version INTEGER NOT NULL,"
        "restored_version INTEGER,"
        "proposal_id INTEGER,"
        "source TEXT NOT NULL DEFAULT '{}',"
        "approval_note TEXT NOT NULL DEFAULT '',"
        "reason TEXT NOT NULL DEFAULT '',"
        "content_hash TEXT NOT NULL,"
        "approved_at REAL NOT NULL,"
        "activated_at REAL NOT NULL,"
        "status TEXT NOT NULL DEFAULT 'active' CHECK(status IN "
        "('active','replaced','rolled_back')),"
        "status_changed REAL,"
        "closed_by INTEGER)"
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_skill_activations_skill "
        "ON skill_activations(owner_id, skill_id, id)"
    )


def _hash(text: str) -> str:
    return hashlib.sha256((text or "").encode("utf-8")).hexdigest()


def _public(row) -> dict:
    d = dict(row)
    for name in ("changes", "evidence"):
        try:
            d[name] = json.loads(d[name])
        except ValueError:
            d[name] = [] if name == "changes" else {}
    d.pop("base_hash", None)
    return d


def _add_note(step: dict, learned: str) -> str | None:
    """الملاحظة الجديدة للخطوة: الأصلية كما هي ثم المتعلَّمة، بحد 200 حرف.
    None إن لم تتسع كاملة أو كانت موجودة أصلاً: لا تُقصّ الملاحظة الأصلية ولا
    المتعلَّمة أبداً."""
    old = str(step.get("note") or "").strip()
    if learned in old:
        return None
    sep = " | " if old else ""
    if len(old) + len(sep) + len(learned) > MAX_NOTE_CHARS:
        return None
    return f"{old}{sep}{learned}"


class SkillImprover:
    def __init__(self, store, limits: FailureLimits | None = None,
                 registry=None) -> None:
        # `registry`: سجل الأدوات الحالي للتحقق من المتطلبات قبل الاعتماد؛
        # إن لم يُمرَّر يُسجَّل فحص المتطلبات «skipped» ولا يُفشل التحقق.
        self.registry = registry
        self.store = store
        self.quality = SkillQuality(store)
        self.failures = FailureLog(store, limits)

    # ------------------------------------------------------------ اكتشاف
    def _proven_for(self, owner_id: str, tool: str, cause: str) -> dict | None:
        """أفضل توصية مجرَّبة (reliable/proven) للأداة والسبب، أياً كانت
        المهارة التي جُرّبت فيها. قراءة فقط."""
        conn = self.store._conn()
        try:
            keys = [r[0] for r in conn.execute(
                "SELECT DISTINCT rec_key FROM recommendation_outcomes WHERE "
                "owner_id = ? AND tool = ? AND cause = ?",
                (owner_id, tool, cause))]
        finally:
            conn.close()
        best = None
        for key in keys:
            tr = self.failures.track_record(owner_id, key)
            if tr["level"] not in _RANK:
                continue
            rank = (_RANK[tr["level"]], tr["success_rate"], tr["counted"])
            if best is None or rank > best[0]:
                best = (rank, key, tr)
        if best is None:
            return None
        _, key, tr = best
        rows = [o for o in self.failures.outcomes(owner_id, key, 50)
                if o["verdict"] == "succeeded"][:MAX_REFS]
        return {"key": key, "level": tr["level"],
                "successes": tr["successes"], "counted": tr["counted"],
                "success_rate": tr["success_rate"],
                "outcome_ids": [o["id"] for o in rows],
                "sources": [f"{o['source']}:{o['source_id']}" for o in rows]}

    def _hotspots(self, owner_id: str, skill: dict, now: float) -> list[dict]:
        lim = self.failures.limits
        conn = self.store._conn()
        try:
            rows = conn.execute(
                "SELECT * FROM execution_failures WHERE owner_id = ? AND "
                "skill_id = ? AND skill_version = ? AND source = "
                "'skill_run' AND created > ? ORDER BY id DESC LIMIT ?",
                (owner_id, skill["id"], skill["version"],
                 now - lim.retention_days * 86400, lim.scan_rows)).fetchall()
        finally:
            conn.close()
        groups: dict[tuple, dict] = {}
        for r in rows:
            if r["step"] is None or r["cause"] not in _NOTES:
                continue          # بلا خطوة، أو سبب مجهول: لا نصيحة ثابتة
            g = groups.setdefault((r["step"], r["tool"], r["cause"]), {
                "step": r["step"], "tool": r["tool"], "cause": r["cause"],
                "count": 0, "first_seen": r["created"],
                "last_seen": r["created"], "failure_ids": [],
                "experience_ids": [], "run_ids": [],
                "last_reason": sanitize_secrets(r["reason"])[:200]})
            g["count"] += 1
            g["first_seen"] = min(g["first_seen"], r["created"])
            for lst, val in ((g["failure_ids"], r["id"]),
                             (g["experience_ids"], r["experience_id"]),
                             (g["run_ids"], r["source_id"])):
                if val is not None and val not in lst:
                    lst.append(val)
        out = []
        for g in groups.values():
            if g["count"] < MIN_FAILURES or len(g["run_ids"]) < MIN_RUNS:
                continue
            proven = self._proven_for(owner_id, g["tool"], g["cause"])
            if proven is None:
                continue
            for name in ("failure_ids", "experience_ids", "run_ids"):
                g[name] = g[name][:MAX_REFS]
            g["recommendation"] = proven
            out.append(g)
        out.sort(key=lambda g: (-g["count"], g["step"]))
        return out

    def candidates(self, owner_id: str, skill_id: int | None = None,
                   now: float | None = None) -> list[dict]:
        """مهارات يتكرر فيها الإخفاق رغم وجود توصية مجرَّبة لتجنبه. قراءة فقط:
        لا يُنشئ شيئاً. المهارات النصية (غير القابلة للتنفيذ) لا تُفحص."""
        from app.agent.skill_runner import parse_plan  # استيراد متأخر

        owner_id = self.store._validate_owner_id(owner_id)
        now = time.time() if now is None else float(now)
        if skill_id is not None:
            one = self.store.get_skill(owner_id, skill_id)
            skills = [one] if one else []
        else:
            skills = [self.store.get_skill(owner_id, s["id"])
                      for s in self.store.list_skills(owner_id, limit=200)]
        out = []
        for sk in filter(None, skills):
            steps, problems = parse_plan(sk["content"])
            if problems:
                continue
            spots = [h for h in self._hotspots(owner_id, sk, now)
                     if h["step"] <= len(steps)
                     and steps[h["step"] - 1].get("tool") == h["tool"]]
            if spots:
                out.append({"skill_id": sk["id"], "skill_name": sk["name"],
                            "version": sk["version"], "hotspots": spots})
        return out

    # ------------------------------------------------------------ توليد
    def propose(self, owner_id: str, skill_id: int | None = None,
                now: float | None = None) -> list[dict]:
        """يحفظ لكل مهارة مرشَّحة مقترحاً واحداً غير نشط (`pending`) فيه كل
        بؤرها، ولا يمسّ المهارة. مقترح مطابق سبق إنشاؤه (حتى لو رُفض) لا يُكرَّر
        ويُعاد كما هو. المقترحات المعلّقة الأخرى لنفس الإصدار تصير `superseded`.
        يعيد المقترحات (الجديدة والموجودة)."""
        owner_id = self.store._validate_owner_id(owner_id)
        result = []
        for cand in self.candidates(owner_id, skill_id, now):
            sk = self.store.get_skill(owner_id, cand["skill_id"])
            plan = json.loads(sk["content"])
            changes, reasons, used = [], [], []
            for h in cand["hotspots"]:
                new_note = _add_note(plan["steps"][h["step"] - 1],
                                     _NOTES[h["cause"]])
                if new_note is None:
                    continue
                rec = h["recommendation"]
                plan["steps"][h["step"] - 1]["note"] = new_note
                used.append(h)
                changes.append({
                    "kind": "note", "step": h["step"], "tool": h["tool"],
                    "cause": h["cause"], "note": new_note,
                    "advice": _ADVICE[h["cause"]].format(tool=h["tool"])})
                reasons.append(
                    f"Step {h['step']} ({h['tool']}) failed {h['count']} "
                    f"times in {len(h['run_ids'])} runs of version "
                    f"{cand['version']} ({h['cause']}), although "
                    f"recommendation {rec['key']} is {rec['level']} "
                    f"({rec['successes']}/{rec['counted']} recorded uses "
                    f"went well): add its advice to the step note.")
            if not changes:
                continue
            content = json.dumps(plan, ensure_ascii=False)
            if len(content) > MAX_CONTENT_CHARS:
                continue
            evidence = {
                "failure_ids": sorted({i for h in used
                                       for i in h["failure_ids"]}),
                "experience_ids": sorted({i for h in used
                                          for i in h["experience_ids"]}),
                "run_ids": sorted({i for h in used for i in h["run_ids"]}),
                "recommendations": [
                    {"key": h["recommendation"]["key"],
                     "level": h["recommendation"]["level"],
                     "successes": h["recommendation"]["successes"],
                     "counted": h["recommendation"]["counted"],
                     "outcome_ids": h["recommendation"]["outcome_ids"],
                     "sources": h["recommendation"]["sources"]}
                    for h in used]}
            fp = "|".join(f"{c['step']}:{c['tool']}:{c['cause']}"
                          for c in changes)
            result.append(self._save(owner_id, sk, fp, content, changes,
                                     reasons, evidence))
        return result

    def _save(self, owner_id, sk, fp, content, changes, reasons,
              evidence) -> dict:
        from app.agent.skill_quality import describe_change

        summary = describe_change(sk, {**sk, "content": content})
        conn = self.store._conn()
        try:
            with conn:
                row = conn.execute(
                    "SELECT * FROM skill_proposals WHERE owner_id = ? AND "
                    "skill_id = ? AND base_version = ? AND fingerprint = ?",
                    (owner_id, sk["id"], sk["version"], fp)).fetchone()
                if row is None:
                    conn.execute(
                        "UPDATE skill_proposals SET status = 'superseded', "
                        "decided = ? WHERE owner_id = ? AND skill_id = ? AND"
                        " status = 'pending'",
                        (time.time(), owner_id, sk["id"]))
                    new_id = conn.execute(
                        "INSERT INTO skill_proposals (owner_id, skill_id,"
                        " base_version, base_hash, fingerprint, name,"
                        " description, content, reason, summary, changes,"
                        " evidence, created) VALUES (?,?,?,?,?,?,?,?,?,?,?,"
                        "?,?)",
                        (owner_id, sk["id"], sk["version"],
                         _hash(sk["content"]), fp, sk["name"],
                         sk["description"], content, " ".join(reasons),
                         summary, json.dumps(changes, ensure_ascii=False),
                         json.dumps(evidence), time.time())).lastrowid
                    row = conn.execute("SELECT * FROM skill_proposals WHERE "
                                       "id = ?", (new_id,)).fetchone()
        finally:
            conn.close()
        return _public(row)

    # ------------------------------------------------------------ مراجعة
    def proposals(self, owner_id: str, skill_id: int | None = None,
                  status: str | None = None, limit: int = 20) -> list[dict]:
        owner_id = self.store._validate_owner_id(owner_id)
        if status is not None and status not in STATUSES:
            raise ValueError("Invalid status")
        sql, args = "SELECT * FROM skill_proposals WHERE owner_id = ?", \
            [owner_id]
        if skill_id is not None:
            sql, args = sql + " AND skill_id = ?", args + [int(skill_id)]
        if status:
            sql, args = sql + " AND status = ?", args + [status]
        try:
            limit = max(1, min(int(limit), PROPOSAL_LIMIT))
        except (TypeError, ValueError):
            limit = 20
        conn = self.store._conn()
        try:
            rows = conn.execute(sql + " ORDER BY id DESC LIMIT ?",
                                (*args, limit)).fetchall()
        finally:
            conn.close()
        return [_public(r) for r in rows]

    def get(self, owner_id: str, proposal_id: int) -> dict | None:
        owner_id = self.store._validate_owner_id(owner_id)
        conn = self.store._conn()
        try:
            row = conn.execute(
                "SELECT * FROM skill_proposals WHERE id = ? AND owner_id = ?",
                (int(proposal_id), owner_id)).fetchone()
        finally:
            conn.close()
        return _public(row) if row else None

    def _decide(self, owner_id: str, proposal_id: int, status: str,
                note: str, version: int | None = None) -> bool:
        conn = self.store._conn()
        try:
            with conn:
                return conn.execute(
                    "UPDATE skill_proposals SET status = ?, decided = ?, "
                    "decision_note = ?, resulting_version = ? WHERE id = ? "
                    "AND owner_id = ? AND status = 'pending'",
                    (status, time.time(),
                     sanitize_secrets(note)[:MAX_NOTE_DECISION_CHARS],
                     version, int(proposal_id), owner_id)).rowcount == 1
        finally:
            conn.close()

    def _pending(self, owner_id: str, proposal_id: int) -> dict:
        owner_id = self.store._validate_owner_id(owner_id)
        prop = self.get(owner_id, proposal_id)
        if prop is None:
            raise KeyError("Proposal not found")
        if prop["status"] != "pending":
            raise ValueError(f"The proposal is already {prop['status']}")
        return prop

    # ------------------------------------------------------------ تحقق (B94)
    def _base_hash(self, owner_id: str, proposal_id: int) -> str:
        conn = self.store._conn()
        try:
            row = conn.execute(
                "SELECT base_hash FROM skill_proposals WHERE id = ? AND "
                "owner_id = ?", (int(proposal_id), owner_id)).fetchone()
        finally:
            conn.close()
        return row[0] if row else ""

    def validate(self, owner_id: str, proposal_id: int) -> dict:
        """فحص قراءة فقط لسلامة المقترح واكتمال خطواته ومتطلباتها قبل
        اعتماده. لا يغيّر أي شيء. يعيد `valid` وقائمة `checks` (اسم، نجاح،
        تفصيل) و`problems` للفاشل منها."""
        from app.agent.skill_runner import (STEP_KEYS, SkillPlanError,
                                            check_plan, parse_plan)

        owner_id = self.store._validate_owner_id(owner_id)
        prop = self.get(owner_id, proposal_id)
        if prop is None:
            raise KeyError("Proposal not found")
        checks: list[dict] = []

        def add(name, ok, detail, **extra):
            checks.append({"name": name, "ok": bool(ok), "detail": detail,
                           **extra})

        def report() -> dict:
            return {"proposal_id": prop["id"], "skill_id": prop["skill_id"],
                    "valid": all(c["ok"] for c in checks), "checks": checks,
                    "problems": [f"{c['name']}: {c['detail']}"
                                 for c in checks if not c["ok"]]}

        add("pending", prop["status"] == "pending",
            f"status is {prop['status']}")
        sk = self.store.get_skill(owner_id, prop["skill_id"])
        add("skill_exists", sk is not None,
            "skill found" if sk else "skill not found")
        if sk is None:
            return report()
        fresh = (sk["version"] == prop["base_version"]
                 and _hash(sk["content"])
                 == self._base_hash(owner_id, proposal_id))
        add("base_unchanged", fresh,
            "the skill is the version this proposal was built on" if fresh
            else "the skill changed after this proposal was made")
        content = prop["content"]
        add("size", len(content) <= MAX_CONTENT_CHARS,
            f"{len(content)} of {MAX_CONTENT_CHARS} characters")
        steps, problems = parse_plan(content)
        add("plan_valid", not problems,
            "; ".join(problems) or f"{len(steps)} steps")
        if problems:
            return report()
        shape = []
        for i, st in enumerate(steps, 1):
            if not isinstance(st, dict) or set(st) - STEP_KEYS:
                shape.append(f"step {i}: only tool / args / note allowed")
                continue
            if not isinstance(st.get("tool"), str) \
                    or not isinstance(st.get("args", {}), dict):
                shape.append(f"step {i}: needs a tool name and an args object")
            note = st.get("note")
            if note is not None and (not isinstance(note, str)
                                     or len(note) > MAX_NOTE_CHARS):
                shape.append(f"step {i}: note must be text of at most "
                             f"{MAX_NOTE_CHARS} characters")
        add("step_shape", not shape, "; ".join(shape) or "all steps well formed")
        add("metadata_unchanged",
            prop["name"] == sk["name"]
            and prop["description"] == sk["description"],
            "name and description match the skill")
        add("differs", content != sk["content"],
            "differs from the current text" if content != sk["content"]
            else "identical to the current text")
        base_steps, base_problems = parse_plan(sk["content"])
        if fresh and not base_problems and not shape:
            gaps = []
            if len(steps) != len(base_steps):
                gaps.append(f"steps {len(base_steps)} -> {len(steps)}")
            for i in range(min(len(steps), len(base_steps))):
                a, b = base_steps[i], steps[i]
                if a.get("tool") != b.get("tool") \
                        or a.get("args", {}) != b.get("args", {}):
                    gaps.append(f"step {i + 1}: tool or arguments changed")
            add("steps_complete", not gaps,
                "; ".join(gaps) or "every step kept with its tool and "
                                   "arguments (notes only differ)")
            declared, mismatch = set(), []
            for c in prop["changes"]:
                n = c.get("step")
                if c.get("kind") != "note" or not isinstance(n, int) \
                        or not 1 <= n <= len(steps) \
                        or steps[n - 1].get("tool") != c.get("tool") \
                        or steps[n - 1].get("note") != c.get("note"):
                    mismatch.append(f"declared change {c} does not match "
                                    f"the proposed text")
                else:
                    declared.add(n)
            if len(steps) == len(base_steps):
                for i in range(len(steps)):
                    if steps[i].get("note") != base_steps[i].get("note") \
                            and (i + 1) not in declared:
                        mismatch.append(f"step {i + 1}: undeclared change")
            if not declared and not mismatch:
                mismatch.append("no declared changes")
            add("changes_match", not mismatch,
                "; ".join(mismatch) or f"{len(declared)} declared change(s) "
                                       f"match the text")
        ev = prop["evidence"] if isinstance(prop["evidence"], dict) else {}
        recs = ev.get("recommendations") or []
        # مقترحات حلقة التعلّم (B96) مصدرها فرص مسجّلة (إخفاقات أو أزمنة
        # خطوات) لا توصية مجرَّبة؛ ما عداها يبقى شرط B93 كما هو.
        learned = (ev.get("origin") == "learning_loop"
                   and bool(ev.get("opportunities"))
                   and bool(ev.get("failure_ids") or ev.get("timing_ids")))
        tried = (bool(ev.get("failure_ids")) and bool(recs)
                 and all(isinstance(r, dict) and r.get("key")
                         and r.get("level") in _RANK for r in recs))
        add("evidence", tried or learned,
            "failure references and a tried recommendation are present"
            if tried else "recorded opportunities (failures / step timings)"
                          " from the learning loop are present" if learned
            else "the improvement source (failures / recommendation) is "
                 "missing")
        if self.registry is None:
            add("requirements", True,
                "no tool registry given; tool requirements were not checked",
                skipped=True)
        else:
            try:
                check_plan(steps, self.registry)
                add("requirements", True,
                    "every tool is connected and its arguments are complete")
            except SkillPlanError as exc:
                add("requirements", False, "; ".join(exc.problems))
        return report()

    # ------------------------------------------------------------ تفعيل (B94)
    def _log_activation(self, conn, owner_id: str, skill_id: int, kind: str,
                        from_version: int, to_version: int, content: str,
                        approved_at: float, activated_at: float,
                        source: dict, note: str = "", reason: str = "",
                        proposal_id: int | None = None,
                        restored_version: int | None = None) -> int:
        """يسجّل التفعيل داخل معاملة المستدعي، ويغلق صفوف التفعيل النشطة
        السابقة للمهارة (`replaced`، أو `rolled_back` للتفعيل الذي رُجع عنه)."""
        new_id = conn.execute(
            "INSERT INTO skill_activations (owner_id, skill_id, kind,"
            " from_version, to_version, restored_version, proposal_id,"
            " source, approval_note, reason, content_hash, approved_at,"
            " activated_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)",
            (owner_id, skill_id, kind, from_version, to_version,
             restored_version, proposal_id,
             json.dumps(source, ensure_ascii=False), note, reason,
             _hash(content), approved_at, activated_at)).lastrowid
        conn.execute(
            "UPDATE skill_activations SET status = CASE WHEN kind = "
            "'accept' AND to_version = ? AND ? = 'rollback' THEN "
            "'rolled_back' ELSE 'replaced' END, status_changed = ?, "
            "closed_by = ? WHERE owner_id = ? AND skill_id = ? AND "
            "status = 'active' AND id <> ?",
            (from_version, kind, activated_at, new_id, owner_id, skill_id,
             new_id))
        return new_id

    @staticmethod
    def _activation_public(row) -> dict:
        d = dict(row)
        try:
            d["source"] = json.loads(d["source"])
        except ValueError:
            d["source"] = {}
        return d

    def activations(self, owner_id: str, skill_id: int | None = None,
                    limit: int = 20) -> list[dict]:
        """سجل التفعيلات والرجوعات (الأحدث أولاً). قراءة فقط."""
        owner_id = self.store._validate_owner_id(owner_id)
        sql, args = "SELECT * FROM skill_activations WHERE owner_id = ?", \
            [owner_id]
        if skill_id is not None:
            sql, args = sql + " AND skill_id = ?", args + [int(skill_id)]
        try:
            limit = max(1, min(int(limit), PROPOSAL_LIMIT))
        except (TypeError, ValueError):
            limit = 20
        conn = self.store._conn()
        try:
            rows = conn.execute(sql + " ORDER BY id DESC LIMIT ?",
                                (*args, limit)).fetchall()
        finally:
            conn.close()
        return [self._activation_public(r) for r in rows]

    def _activation(self, owner_id: str, activation_id: int) -> dict:
        conn = self.store._conn()
        try:
            row = conn.execute("SELECT * FROM skill_activations WHERE id = ?"
                               " AND owner_id = ?",
                               (activation_id, owner_id)).fetchone()
        finally:
            conn.close()
        return self._activation_public(row)

    def accept(self, owner_id: str, proposal_id: int, note: str = "",
               confirm: bool = False) -> dict:
        """الاعتماد والتفعيل بموافقة المستخدم الصريحة (`confirm=True`).
        يعيد التحقق أولاً ويرفض عند أي فشل، ثم ينفّذ كل شيء في معاملة واحدة:
        إعادة فحص أن المهارة لم تتغيّر، إنشاء الإصدار الجديد وجعله الحالي،
        قراءة مرتدة للتأكد، تحديث المقترح، وتسجيل التفعيل. أي إخفاق يُلغي
        المعاملة كلها فتبقى المهارة النشطة والإصدار السابق كما كانا."""
        if confirm is not True:
            raise ValueError("Explicit user approval is required to "
                             "activate a proposal (confirm=true)")
        approved_at = time.time()
        prop = self._pending(owner_id, proposal_id)
        owner_id = self.store._validate_owner_id(owner_id)
        report = self.validate(owner_id, proposal_id)
        failed = {c["name"] for c in report["checks"] if not c["ok"]}
        if "skill_exists" in failed:
            raise KeyError("Skill not found")
        stale_msg = ("The skill changed since this proposal was made; it "
                     "is no longer applicable")
        if "base_unchanged" in failed:
            self._decide(owner_id, proposal_id, "superseded",
                         "The skill changed after this proposal was made")
            raise ValueError(stale_msg)
        if failed:
            raise ValueError("The proposal failed validation: "
                             + "; ".join(report["problems"]))
        note = sanitize_secrets(note or "")[:MAX_NOTE_DECISION_CHARS]
        reason = (f"Accepted proposal #{prop['id']}: "
                  f"{prop['summary']}. {prop['reason']}")[:300]
        activated_at = time.time()
        stale, version, act_id = False, None, None
        conn = self.store._conn()
        try:
            with conn:
                conn.execute("BEGIN IMMEDIATE")   # قفل كتابة حتى النهاية
                row = conn.execute(
                    "SELECT content FROM skills WHERE id = ? AND owner_id "
                    "= ?", (prop["skill_id"], owner_id)).fetchone()
                p = conn.execute(
                    "SELECT status, base_version, base_hash FROM "
                    "skill_proposals WHERE id = ? AND owner_id = ?",
                    (int(proposal_id), owner_id)).fetchone()
                if row is None:
                    raise KeyError("Skill not found")
                if p["status"] != "pending":
                    raise ValueError(f"The proposal is already {p['status']}")
                from_version = current_version(conn, prop["skill_id"])
                if from_version != p["base_version"] \
                        or _hash(row["content"]) != p["base_hash"]:
                    conn.execute(
                        "UPDATE skill_proposals SET status = 'superseded', "
                        "decided = ?, decision_note = ? WHERE id = ? AND "
                        "status = 'pending'",
                        (activated_at, "The skill changed after this "
                         "proposal was made", int(proposal_id)))
                    stale = True
                else:
                    version = self.quality.improve_in_txn(
                        conn, owner_id, prop["skill_id"], prop["content"],
                        reason, None, now=activated_at)
                    back = conn.execute("SELECT content FROM skills WHERE "
                                        "id = ?", (prop["skill_id"],)
                                        ).fetchone()
                    if back["content"] != prop["content"] or \
                            current_version(conn, prop["skill_id"]) \
                            != version:
                        raise RuntimeError("Activation verification "
                                           "failed; nothing was changed")
                    conn.execute(
                        "UPDATE skill_proposals SET status = 'accepted', "
                        "decided = ?, decision_note = ?, resulting_version "
                        "= ? WHERE id = ? AND owner_id = ? AND status = "
                        "'pending'",
                        (activated_at, note, version, int(proposal_id),
                         owner_id))
                    act_id = self._log_activation(
                        conn, owner_id, prop["skill_id"], "accept",
                        from_version, version, prop["content"],
                        approved_at, activated_at,
                        {"origin": "improvement_proposal",
                         "proposal_id": prop["id"],
                         "summary": prop["summary"],
                         "reason": prop["reason"],
                         "evidence": prop["evidence"]},
                        note=note, reason=reason,
                        proposal_id=prop["id"])
        finally:
            conn.close()
        if stale:
            raise ValueError(stale_msg)
        return {"proposal": self.get(owner_id, proposal_id),
                "version": self.quality.version(owner_id, prop["skill_id"],
                                                version),
                "activation": self._activation(owner_id, act_id)}

    def reject(self, owner_id: str, proposal_id: int, note: str = "") -> dict:
        """الرفض: لا يمسّ المهارة ولا إصداراتها، ولا يُعاد إنشاء المقترح نفسه
        لنفس الإصدار."""
        self._pending(owner_id, proposal_id)
        self._decide(owner_id, proposal_id, "rejected", note)
        return self.get(owner_id, proposal_id)

    def _rollback(self, owner_id: str, skill_id: int, version: int,
                  reason: str, extra: dict | None = None) -> dict:
        owner_id = self.store._validate_owner_id(owner_id)
        approved_at = time.time()
        old = self.quality.version(owner_id, skill_id, version)
        if old is None:
            raise KeyError("Version not found")
        if old["current"]:
            raise ValueError("That version is already the current one")
        reason = sanitize_secrets(reason or "")[:250]
        full = f"Rollback to version {int(version)}: {reason}"[:300]
        activated_at = time.time()
        conn = self.store._conn()
        try:
            with conn:
                conn.execute("BEGIN IMMEDIATE")
                from_version = current_version(conn, int(skill_id))
                if from_version == int(version):
                    raise ValueError("That version is already the current "
                                     "one")
                new_v = self.quality.improve_in_txn(
                    conn, owner_id, int(skill_id), old["content"], full,
                    old["description"], now=activated_at)
                back = conn.execute("SELECT content FROM skills WHERE id = "
                                    "?", (int(skill_id),)).fetchone()
                if back["content"] != old["content"] or \
                        current_version(conn, int(skill_id)) != new_v:
                    raise RuntimeError("Rollback verification failed; "
                                       "nothing was changed")
                act_id = self._log_activation(
                    conn, owner_id, int(skill_id), "rollback", from_version,
                    new_v, old["content"], approved_at, activated_at,
                    {"origin": "rollback", "restored_version": int(version),
                     **(extra or {})},
                    reason=reason, restored_version=int(version))
        finally:
            conn.close()
        return {**self.quality.version(owner_id, int(skill_id), new_v),
                "activation": self._activation(owner_id, act_id)}

    def rollback(self, owner_id: str, skill_id: int, version: int,
                 reason: str) -> dict:
        """الرجوع الصريح إلى نص إصدار سابق بإنشاء إصدار جديد بنصّه (لا يُحذف
        ولا يُعدَّل أي إصدار) وتسجيله في سجل التفعيل. المقترحات المعلّقة
        المبنية على الإصدار الحالي تصير غير قابلة للتطبيق تلقائياً."""
        return self._rollback(owner_id, skill_id, version, reason)

    def usage_health(self, owner_id: str, skill_id: int) -> dict | None:
        """صحة الإصدار المفعَّل من مقترح أثناء الاستخدام، من سجل التشغيل
        (قراءة فقط). `failed` عندما يصير مستوى موثوقيته `unreliable` بقواعد B83
        نفسها: ثلاثة تشغيلات محسوبة فأكثر (التي أوقفها المستخدم لا تُحسب)
        وآخر تشغيلين فشلا أو نسبة النجاح أقل من النصف. أقل من ذلك مستواه
        `experimental` ولا يُعدّ فشلاً. None إن لم توجد المهارة."""
        owner_id = self.store._validate_owner_id(owner_id)
        sk = self.store.get_skill(owner_id, skill_id)
        if sk is None:
            return None
        conn = self.store._conn()
        try:
            act = conn.execute(
                "SELECT * FROM skill_activations WHERE owner_id = ? AND "
                "skill_id = ? AND kind = 'accept' AND status = 'active' "
                "AND to_version = ? ORDER BY id DESC LIMIT 1",
                (owner_id, int(skill_id), sk["version"])).fetchone()
        finally:
            conn.close()
        runs = self.quality.runs(owner_id, skill_id, 100, sk["version"])
        counted = [r for r in reversed(runs) if r["status"] != "stopped"]
        level = reliability_level([r["status"] for r in counted])
        failed_runs = [r for r in runs if r["status"] == "failed"]
        out = {"skill_id": int(skill_id), "version": sk["version"],
               "activation_id": act["id"] if act else None,
               "previous_version": act["from_version"] if act else None,
               "level": level, "counted_runs": len(counted),
               "failed_runs": len(failed_runs),
               "failed_run_ids": [r["run_id"]
                                  for r in failed_runs[:MAX_REFS]]}
        out["failed"] = bool(act) and level == "unreliable"
        return out

    def rollback_failed(self, owner_id: str, skill_id: int,
                        reason: str = "") -> dict:
        """رجوع صريح عن إصدار فُعِّل من مقترح وفشل أثناء الاستخدام، إلى
        الإصدار الذي كان قبل تفعيله. يُرفض إن لم يفشل فعلاً (حسب
        `usage_health`) أو لم يكن الإصدار الحالي مفعَّلاً من مقترح."""
        health = self.usage_health(owner_id, skill_id)
        if health is None:
            raise KeyError("Skill not found")
        if health["activation_id"] is None:
            raise ValueError("The current version was not activated from an "
                             "accepted proposal")
        if not health["failed"]:
            raise ValueError("The activated version has not failed in use "
                             f"(level: {health['level']})")
        why = sanitize_secrets(reason or "")[:120]
        text = f"failed in use ({health['level']})" + (f": {why}" if why
                                                      else "")
        return self._rollback(
            owner_id, skill_id, health["previous_version"], text,
            {"trigger": "failed_in_use",
             "failed_version": health["version"],
             "activation_id": health["activation_id"],
             "level": health["level"],
             "failed_run_ids": health["failed_run_ids"]})

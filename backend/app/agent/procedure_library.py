"""مكتبة الإجراءات: الذاكرة الإجرائية القابلة لإعادة الاستخدام (B97).

تحوّل تسلسلات الخطوات التي نجحت فعلاً إلى أنماط عامة غير مرتبطة بمهمة واحدة،
وتحفظها وتفهرسها وتسترجعها وتعرضها على مخطط المهام. تعمل فوق البنية القائمة
ولا تنشئ نظام مهارات موازياً: المصدر خطط المهارات المحفوظة (`skill_versions`)
ونتائج تشغيلها (`skill_run_log`) وتجاربها (`experiences`). الإضافة جدولان
(CREATE TABLE IF NOT EXISTS):

* `procedures`: النمط نفسه (قالب الخطوات والمدخلات والشروط والمخرجات
  والاعتماديات والمصطلحات). لا يُحذف منه شيء؛ الأرشفة علامة قابلة للعكس.
* `procedure_sources`: إلحاق فقط، يربط كل نمط بمصادره: التشغيل والمهارة
  وإصدارها والتجربة، ونتيجته المرصودة (`done` أو `failed`).

المراحل الخمس:

1. **الاستخراج** (`extract`، استدعاء صريح ومتكرر بلا أثر): من كل تشغيل محسوب
   في `skill_run_log` لم يُعالَج بعد، يُقرأ **نص الإصدار الذي شُغّل فعلاً**. يُنشأ
   نمط جديد من تشغيل ناجح كلياً فقط وبخطوتين فأكثر؛ أما التشغيل الفاشل لنمط
   موجود فيُسجَّل نتيجةً مرصودة عليه ولا يُنشئ نمطاً. التشغيل الذي أوقفه
   المستخدم لا يُحسب.
2. **التعميم** (`generalize`، دالة نقية): كل قيمة نصية أو رقمية في وسائط
   الخطوات تصير **مدخلاً** مسمّى (القيمة نفسها في خطوات متعددة = مدخل واحد)،
   ولا تُحفظ القيمة الأصلية أبداً، فلا يبقى في النمط ما يربطه بمهمة بعينها
   ولا ما قد يكون سراً. القيم المنطقية والفارغة فقط تبقى ثوابت. يُستخرج لكل
   نمط: المدخلات (الاسم والنوع ومواضع الاستعمال) والشروط (الأدوات المطلوبة
   والمتطلبات) والمخرجات (نتيجة كل خطوة ونتيجة الخطوة الأخيرة) والاعتماديات
   (الأدوات، وخطوة تعتمد على سابقة تشاركها مدخلاً). الملاحظات تُنقّى من
   الأسرار، وتُحذف إن بدت سراً.
3. **المكتبة**: بصمة النمط (أدوات + شكل الوسائط + ترابط المدخلات) تمنع
   تكراره؛ وتشغيلات جديدة بالبصمة نفسها تضيف مصدراً لا نمطاً. كل مصدر مرتبط
   بالمهارة والإصدار والتجربة (إن وُجدت: أقرب تجربة تشغيل ناجحة للمهارة في
   نافذة قصيرة). المهارات والتجارب الأصلية لا تُمسّ ولا تُحذف.
4. **الاسترجاع** (`retrieve`، قراءة فقط): مطابقة هدف المهمة لمصطلحات النمط
   بقاعدة المطابقة المشتركة نفسها، مع السياق، وسجل النتائج المرصودة
   (مُمَلَّس: نمط بنتيجة واحدة لا يُعدّ مضموناً). `0.60 مطابقة + 0.10 سياق +
   0.30 سجل`. يُرفض النمط إن نقصت أداة من الأدوات المتاحة الآن، أو إن صار
   `unreliable` بقاعدة B83 من نتائجه المرصودة. يُعلَّم `stale` إن مرّ على آخر
   نجاح أكثر من 90 يوماً.
5. **الاستخدام**: مخطط المهام (`AgentExecutor`) يعرض أفضل نمطين على النموذج
   مقترحاً فقط (`procedures`)، والنموذج يركّب خطته بنفسه وكل خطوة أداة عادية
   تخضع لقواعد الأدوات والموافقات نفسها (الأدوات من مستوى `execute` تُجهَّز
   ولا تُنفَّذ إلا بموافقة المستخدم). و`compose` يركّب خطة مهارة (بصيغة
   `idrici_skill`) من نمط ومدخلات يقدّمها المستخدم، ويفحصها بـ `check_plan`
   مقابل سجل الأدوات الحالي، ويعيدها **دون تنفيذ**، مع الخطوات التي تحتاج
   موافقة؛ وتنفيذها لاحقاً بحفظها مهارةً وتشغيلها بالمشغّل الحالي بموافقاته.

القيود: النجاح السابق ملاحظة مرصودة لا ضمان (كل مخرجات الاسترجاع تحمل هذا
التنبيه)؛ لا أسرار في النمط ولا في المدخلات المركّبة (تُرفض القيمة التي تبدو
سراً)؛ لا يُنفَّذ أي كود ولا يُولَّد: القوالب بيانات تسمّي أدوات مسجّلة؛ لا
يُحذف شيء من التجارب أو المهارات أو الأنماط؛ لا يعمل شيء من تلقاء نفسه.
"""
from __future__ import annotations

import hashlib
import json
import re
import sqlite3
import time

from app.agent.failure_log import sanitize_secrets
from app.agent.skill_quality import SkillQuality, reliability_level

MIN_STEPS = 2               # أقل خطوات لتسلسل يُستخرج نمطاً
MAX_NOTE_CHARS = 200
MAX_TITLE_CHARS = 120
MAX_TERMS = 60
MAX_INPUTS = 12
MIN_MATCH = 0.34            # أقل مطابقة لهدف المهمة ليكون النمط مرشحاً
W_MATCH, W_CONTEXT, W_RECORD = 0.60, 0.10, 0.30
STALE_DAYS = 90
EXPERIENCE_WINDOW = 30      # ثوانٍ بين التشغيل وتجربته لربطهما
RETRIEVE_LIMIT = 5
LIST_LIMIT = 100
MAX_GOAL_CHARS = 1000
STATUSES = ("active", "archived")
CAVEAT = ("Observed outcomes of earlier runs only; a past success is not a "
          "guarantee that it will work for this task.")


def ensure_tables(conn: sqlite3.Connection) -> None:
    conn.execute(
        "CREATE TABLE IF NOT EXISTS procedures ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "fingerprint TEXT NOT NULL,"
        "title TEXT NOT NULL,"
        "status TEXT NOT NULL DEFAULT 'active' CHECK(status IN "
        "('active','archived')),"
        "template TEXT NOT NULL,"
        "inputs TEXT NOT NULL DEFAULT '[]',"
        "conditions TEXT NOT NULL DEFAULT '{}',"
        "outputs TEXT NOT NULL DEFAULT '[]',"
        "dependencies TEXT NOT NULL DEFAULT '{}',"
        "terms TEXT NOT NULL DEFAULT '[]',"
        "created REAL NOT NULL,"
        "updated REAL NOT NULL,"
        "UNIQUE(owner_id, fingerprint))"
    )
    conn.execute(
        "CREATE TABLE IF NOT EXISTS procedure_sources ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "procedure_id INTEGER NOT NULL,"
        "source TEXT NOT NULL DEFAULT 'skill_run',"
        "source_id TEXT NOT NULL,"
        "skill_id INTEGER NOT NULL,"
        "skill_version INTEGER NOT NULL,"
        "experience_id INTEGER,"
        "outcome TEXT NOT NULL CHECK(outcome IN ('done','failed')),"
        "created REAL NOT NULL,"
        "UNIQUE(owner_id, source, source_id))"
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_procedure_sources_proc "
        "ON procedure_sources(owner_id, procedure_id, id)"
    )


def _mem():
    """استيراد متأخر لأدوات الذاكرة: `memory` نفسه يستورد هذا الملف."""
    from app.agent import memory
    return memory


def _json(text, default):
    try:
        return json.loads(text)
    except (TypeError, ValueError):
        return default


def _slug(key: str) -> str:
    out = re.sub(r"[^a-z0-9_]+", "_", str(key).lower()).strip("_")
    return out[:30] or "value"


# ------------------------------------------------------------- 2. تعميم
def generalize(steps: list) -> dict | None:
    """يعمّم خطة (قائمة خطوات) إلى نمط. None إن لم تصلح (شكل الخطوة غير
    سليم أو وسيط غير بسيط أو أكثر من `MAX_INPUTS` مدخلاً). لا تُحفظ أي قيمة
    نصية أو رقمية أصلية في النتيجة."""
    template, inputs, by_value = [], [], {}
    used_names: set[str] = set()
    for i, st in enumerate(steps, 1):
        if not isinstance(st, dict) or set(st) - {"tool", "args", "note"} \
                or not isinstance(st.get("tool"), str) \
                or not isinstance(st.get("args", {}), dict):
            return None
        args = {}
        for key in sorted(st.get("args", {})):
            val = st["args"][key]
            if isinstance(val, bool) or val is None or val == "":
                args[key] = {"const": val}
                continue
            if isinstance(val, (int, float)):
                kind = "number"
            elif isinstance(val, str):
                kind = "text"
            else:
                return None
            ref = (kind, val)
            name = by_value.get(ref)
            if name is None:
                base = _slug(key)
                name, n = base, 1
                while name in used_names:
                    n += 1
                    name = f"{base}_{n}"
                used_names.add(name)
                by_value[ref] = name
                inputs.append({"name": name, "type": kind, "required": True,
                               "used_in": []})
            rec = next(x for x in inputs if x["name"] == name)
            rec["used_in"].append({"step": i, "arg": key})
            args[key] = {"input": name}
        note = str(st.get("note") or "").strip()
        note = "" if _mem().looks_secret(note) else \
            sanitize_secrets(note)[:MAX_NOTE_CHARS]
        template.append({"step": i, "tool": st["tool"], "args": args,
                         "note": note})
    if len(inputs) > MAX_INPUTS:
        return None
    tools = list(dict.fromkeys(s["tool"] for s in template))
    names_by_step = {s["step"]: {a["input"] for a in s["args"].values()
                                 if "input" in a} for s in template}
    deps = []
    for s in template:
        after = [j for j in range(1, s["step"])
                 if names_by_step[s["step"]] & names_by_step[j]]
        deps.append({"step": s["step"], "after": after})
    outputs = [{"step": s["step"], "tool": s["tool"],
                "role": "final" if s["step"] == len(template)
                else "intermediate"} for s in template]
    shape = [[s["tool"], [[k, a.get("input", "const")]
                          for k, a in s["args"].items()]]
             for s in template]
    fp = hashlib.sha256(json.dumps(
        [shape, [[x["name"], x["type"], [(u["step"], u["arg"])
                                         for u in x["used_in"]]]
                 for x in inputs]]).encode("utf-8")).hexdigest()
    return {
        "fingerprint": fp, "template": template, "inputs": inputs,
        "conditions": {
            "required_tools": tools,
            "requirements": [f"tool '{t}' must be connected now"
                             for t in tools]
            + ["every input must be given by the user or the task, never "
               "a credential"]},
        "outputs": outputs,
        "dependencies": {"tools": tools, "steps": deps}}


def build_plan(template: list, inputs: list, bindings: dict,
               registry) -> tuple[dict, list[dict]]:
    """يركّب خطة مهارة (`idrici_skill`) من قالب خطوات ومدخلات وقيم يقدّمها
    المستخدم، ويفحصها بـ `check_plan` مقابل سجل الأدوات. دالة مشتركة بين
    `compose` (أنماط المكتبة، B97) ومسودات المهارات الجديدة (B99). **لا تنفّذ
    شيئاً.** ValueError عند نقص مدخل أو زيادته أو نوع غير سليم أو قيمة تبدو
    سراً أو فشل فحص الخطة. تعيد (الخطة، نتيجة الفحص بمستويات الصلاحية)."""
    from app.agent.skill_runner import (MAX_ARG_CHARS, SkillPlanError,
                                        check_plan)

    if not isinstance(bindings, dict):
        raise ValueError("bindings must be an object")
    spec = {i["name"]: i for i in inputs}
    problems = [f"unknown input '{k}'" for k in bindings if k not in spec]
    problems += [f"missing input '{n}'" for n in spec if n not in bindings]
    mem = _mem()
    for name, val in bindings.items():
        if name not in spec:
            continue
        if spec[name]["type"] == "number":
            if isinstance(val, bool) or not isinstance(val, (int, float)):
                problems.append(f"input '{name}' must be a number")
        elif not isinstance(val, str) or not val.strip() \
                or len(val) > MAX_ARG_CHARS:
            problems.append(f"input '{name}' must be non-empty text of "
                            f"at most {MAX_ARG_CHARS} characters")
        elif mem.looks_secret(val) or sanitize_secrets(val) != val:
            problems.append(f"input '{name}' looks like a secret; "
                            "credentials are never put in a plan")
    if problems:
        raise ValueError("; ".join(problems))
    steps = []
    for s in template:
        step = {"tool": s["tool"], "args": {
            k: (bindings[a["input"]] if "input" in a else a["const"])
            for k, a in s["args"].items()}}
        if s.get("note"):
            step["note"] = s["note"]
        steps.append(step)
    try:
        checked = check_plan(steps, registry)
    except SkillPlanError as exc:
        raise ValueError("The composed plan failed the check: "
                         + "; ".join(exc.problems)) from None
    return {"idrici_skill": 1, "steps": steps}, checked


class ProcedureLibrary:
    def __init__(self, store, registry=None) -> None:
        # `registry`: سجل الأدوات الحالي لفحص التوفّر والموافقات؛ بدونه
        # يقتصر الاسترجاع على أدوات تُمرَّر صراحة ولا يعمل `compose`.
        self.store = store
        self.registry = registry
        self.quality = SkillQuality(store)

    # ------------------------------------------------------------ قراءة
    def _rows(self, sql: str, *args) -> list[dict]:
        conn = self.store._conn()
        try:
            return [dict(r) for r in conn.execute(sql, args).fetchall()]
        finally:
            conn.close()

    @staticmethod
    def _public(row: dict) -> dict:
        d = dict(row)
        d["template"] = _json(d["template"], [])
        d["inputs"] = _json(d["inputs"], [])
        d["conditions"] = _json(d["conditions"], {})
        d["outputs"] = _json(d["outputs"], [])
        d["dependencies"] = _json(d["dependencies"], {})
        d["terms"] = _json(d["terms"], [])
        return d

    def _record(self, owner_id: str, pid: int, now: float | None = None,
                ) -> dict:
        """سجل النتائج المرصودة للنمط من مصادره. ليس ضماناً."""
        rows = self._rows(
            "SELECT outcome, created FROM procedure_sources WHERE owner_id "
            "= ? AND procedure_id = ? ORDER BY id", owner_id, pid)
        now = time.time() if now is None else now
        ok = [r for r in rows if r["outcome"] == "done"]
        n, s = len(rows), len(ok)
        last_ok = max((r["created"] for r in ok), default=None)
        return {
            "observed": n, "successes": s, "failures": n - s,
            "success_rate": round(s / n, 3) if n else None,
            "smoothed_rate": round((s + 1) / (n + 2), 3),
            "reliability": reliability_level([r["outcome"] for r in rows]),
            "last_success": last_ok,
            "stale": last_ok is None or now - last_ok > STALE_DAYS * 86400,
            "guarantee": False, "caveat": CAVEAT}

    # ------------------------------------------------------------ 1. استخراج
    def _version_steps(self, cache: dict, owner_id: str, skill_id: int,
                       version: int) -> list | None:
        from app.agent.skill_runner import parse_plan  # استيراد متأخر

        key = (skill_id, version)
        if key not in cache:
            v = self.quality.version(owner_id, skill_id, version)
            steps, problems = parse_plan(v["content"]) if v else ([], ["-"])
            cache[key] = (None if problems else steps,
                          v["name"] if v else "",
                          v["description"] if v else "")
        return cache[key]

    def _experience_for(self, owner_id: str, skill_id: int, name: str,
                        created: float) -> int | None:
        """أقرب تجربة لتشغيل ناجح لهذه المهارة (كتبها المشغّل عند انتهائه)."""
        rows = self._rows(
            "SELECT id, created FROM experiences WHERE owner_id = ? AND "
            "title = ? AND category IN ('proposed','verified','useful') AND"
            " content LIKE ? AND created BETWEEN ? AND ? ORDER BY created",
            owner_id, f"Skill run: {name}"[:120],
            f"%skill #{int(skill_id)})%Run result: done%",
            created - EXPERIENCE_WINDOW, created + EXPERIENCE_WINDOW)
        if not rows:
            return None
        return min(rows, key=lambda r: abs(r["created"] - created))["id"]

    def extract(self, owner_id: str, skill_id: int | None = None) -> dict:
        """يستخرج الأنماط من التشغيلات المحسوبة غير المعالَجة. يمكن تكراره بلا
        أثر: كل تشغيل يُعالَج مرة واحدة. لا يغيّر مهارة ولا تجربة ولا سجل
        تشغيل. يعيد ما أُنشئ وما أُضيف مصدراً وما تُخطّي وسببه."""
        owner_id = self.store._validate_owner_id(owner_id)
        sql = ("SELECT run_id, skill_id, skill_version, status, created FROM"
               " skill_run_log WHERE owner_id = ? AND status IN "
               "('done','failed') AND NOT EXISTS (SELECT 1 FROM "
               "procedure_sources p WHERE p.owner_id = skill_run_log.owner_id"
               " AND p.source = 'skill_run' AND p.source_id = "
               "skill_run_log.run_id)")
        args: list = [owner_id]
        if skill_id is not None:
            sql, args = sql + " AND skill_id = ?", args + [int(skill_id)]
        runs = self._rows(sql + " ORDER BY id", *args)
        cache: dict = {}
        out = {"created": [], "linked": 0, "skipped": {}, "runs_seen":
               len(runs)}

        def skip(why):
            out["skipped"][why] = out["skipped"].get(why, 0) + 1

        for r in runs:
            steps, name, desc = self._version_steps(
                cache, owner_id, r["skill_id"], r["skill_version"])
            if steps is None:
                skip("no_executable_plan")
                continue
            g = generalize(steps)
            if g is None:
                skip("not_generalizable")
                continue
            if len(steps) < MIN_STEPS:
                skip("too_few_steps")
                continue
            made = self._store_run(owner_id, r, g, name, desc)
            if made is None:
                skip("failed_run_without_pattern")
            elif made[1]:
                out["created"].append(made[0])
            else:
                out["linked"] += 1
        out["created"] = sorted(set(out["created"]))
        return out

    def _store_run(self, owner_id: str, run: dict, g: dict, name: str,
                   desc: str):
        """(id النمط، هل أُنشئ الآن) أو None إن كان التشغيل فاشلاً بلا نمط."""
        mem = _mem()
        text = sanitize_secrets(f"{name} {desc}")
        words = sorted({w for w in mem.tokens(text)
                        if not mem.looks_secret(w)}
                       | {p for t in g["conditions"]["required_tools"]
                          for p in mem.tokens(t.replace("_", " "))}
                       )[:MAX_TERMS]
        now = time.time()
        exp_id = (self._experience_for(owner_id, run["skill_id"], name,
                                       run["created"])
                  if run["status"] == "done" else None)
        conn = self.store._conn()
        try:
            with conn:
                row = conn.execute(
                    "SELECT id, terms FROM procedures WHERE owner_id = ? AND"
                    " fingerprint = ?", (owner_id, g["fingerprint"])
                ).fetchone()
                created = False
                if row is None:
                    if run["status"] != "done":
                        return None
                    title = sanitize_secrets(name)[:MAX_TITLE_CHARS] \
                        or "procedure"
                    pid = conn.execute(
                        "INSERT INTO procedures (owner_id, fingerprint,"
                        " title, template, inputs, conditions, outputs,"
                        " dependencies, terms, created, updated) VALUES "
                        "(?,?,?,?,?,?,?,?,?,?,?)",
                        (owner_id, g["fingerprint"], title,
                         json.dumps(g["template"], ensure_ascii=False),
                         json.dumps(g["inputs"]),
                         json.dumps(g["conditions"], ensure_ascii=False),
                         json.dumps(g["outputs"]),
                         json.dumps(g["dependencies"]),
                         json.dumps(words, ensure_ascii=False), now, now)
                    ).lastrowid
                    created = True
                else:
                    pid = row["id"]
                    merged = sorted(set(_json(row["terms"], [])) | set(words)
                                    )[:MAX_TERMS]
                    conn.execute("UPDATE procedures SET terms = ?, updated ="
                                 " ? WHERE id = ?",
                                 (json.dumps(merged, ensure_ascii=False),
                                  now, pid))
                conn.execute(
                    "INSERT INTO procedure_sources (owner_id, procedure_id,"
                    " source, source_id, skill_id, skill_version,"
                    " experience_id, outcome, created) VALUES "
                    "(?,?,?,?,?,?,?,?,?)",
                    (owner_id, pid, "skill_run", run["run_id"],
                     run["skill_id"], run["skill_version"], exp_id,
                     run["status"], run["created"]))
        finally:
            conn.close()
        return pid, created

    # ------------------------------------------------------------ 3. مكتبة
    def list(self, owner_id: str, status: str | None = None,
             limit: int = 50) -> list[dict]:
        owner_id = self.store._validate_owner_id(owner_id)
        if status is not None and status not in STATUSES:
            raise ValueError("Invalid status")
        try:
            limit = max(1, min(int(limit), LIST_LIMIT))
        except (TypeError, ValueError):
            limit = 50
        sql, args = "SELECT * FROM procedures WHERE owner_id = ?", [owner_id]
        if status:
            sql, args = sql + " AND status = ?", args + [status]
        return [{**self._public(r), "record": self._record(owner_id, r["id"])}
                for r in self._rows(sql + " ORDER BY updated DESC LIMIT ?",
                                    *args, limit)]

    def get(self, owner_id: str, pid: int) -> dict | None:
        owner_id = self.store._validate_owner_id(owner_id)
        rows = self._rows("SELECT * FROM procedures WHERE id = ? AND "
                          "owner_id = ?", int(pid), owner_id)
        if not rows:
            return None
        return {**self._public(rows[0]),
                "record": self._record(owner_id, rows[0]["id"]),
                "sources": self.sources(owner_id, rows[0]["id"])}

    def sources(self, owner_id: str, pid: int) -> list[dict]:
        """مصادر النمط (التشغيل والمهارة والإصدار والتجربة والنتيجة). تبقى
        المراجع حتى لو حُذفت المهارة أو التجربة لاحقاً؛ الحقول `*_exists`
        تبيّن ذلك."""
        owner_id = self.store._validate_owner_id(owner_id)
        out = []
        for r in self._rows(
                "SELECT s.*, (SELECT 1 FROM skills k WHERE k.id = "
                "s.skill_id AND k.owner_id = s.owner_id) AS sk, (SELECT 1 "
                "FROM experiences e WHERE e.id = s.experience_id AND "
                "e.owner_id = s.owner_id) AS ex FROM procedure_sources s "
                "WHERE s.owner_id = ? AND s.procedure_id = ? ORDER BY s.id",
                owner_id, int(pid)):
            r["skill_exists"] = bool(r.pop("sk"))
            r["experience_exists"] = bool(r.pop("ex"))
            out.append(r)
        return out

    def for_skill(self, owner_id: str, skill_id: int) -> list[dict]:
        """الأنماط المرتبطة بمهارة (من تشغيلاتها المصدرية). قراءة فقط."""
        owner_id = self.store._validate_owner_id(owner_id)
        ids = [r["procedure_id"] for r in self._rows(
            "SELECT DISTINCT procedure_id FROM procedure_sources WHERE "
            "owner_id = ? AND skill_id = ? ORDER BY procedure_id",
            owner_id, int(skill_id))]
        return [{"id": p["id"], "title": p["title"], "status": p["status"],
                 "record": p["record"]}
                for p in (self.get(owner_id, i) for i in ids) if p]

    def set_status(self, owner_id: str, pid: int, status: str) -> dict:
        """أرشفة النمط أو استعادته (علامة فقط؛ لا حذف). المؤرشَف لا يُسترجع."""
        owner_id = self.store._validate_owner_id(owner_id)
        if status not in STATUSES:
            raise ValueError("Invalid status")
        conn = self.store._conn()
        try:
            with conn:
                n = conn.execute(
                    "UPDATE procedures SET status = ?, updated = ? WHERE id"
                    " = ? AND owner_id = ?",
                    (status, time.time(), int(pid), owner_id)).rowcount
        finally:
            conn.close()
        if not n:
            raise KeyError("Procedure not found")
        return self.get(owner_id, pid)

    # ------------------------------------------------------------ 4. استرجاع
    def _view(self, p: dict, record: dict) -> dict:
        reg = self.registry
        steps, approvals = [], []
        for s in p["template"]:
            shown = {k: (f"{{{a['input']}}}" if "input" in a
                         else a["const"]) for k, a in s["args"].items()}
            tool = reg.get(s["tool"]) if reg else None
            need = bool(tool and tool.needs_confirmation)
            if need:
                approvals.append(s["step"])
            steps.append({"step": s["step"], "tool": s["tool"],
                          "args": shown, "note": s["note"],
                          "level": tool.level if tool else None,
                          "needs_approval": need if tool else None})
        return {
            "id": p["id"], "title": p["title"], "status": p["status"],
            "inputs": [{k: i[k] for k in ("name", "type", "required",
                                          "used_in")} for i in p["inputs"]],
            "steps": steps, "outputs": p["outputs"],
            "dependencies": p["dependencies"],
            "requirements": {
                "tools": p["conditions"].get("required_tools", []),
                "approval_steps": approvals,
                "ready": None if reg is None else True},
            "track_record": record, "caveat": CAVEAT}

    def retrieve(self, owner_id: str, goal: str, context: str = "",
                 available_tools=None, limit: int = 3) -> dict:
        """الإجراءات المناسبة لهدف المهمة وسياقها وأدواتها المتاحة الآن.
        قراءة فقط: لا يُنفَّذ شيء ولا يُسجَّل شيء. عند عدم وجود مناسب يقول
        ذلك صراحة فلا يُختلق إجراء."""
        mem = _mem()
        owner_id = self.store._validate_owner_id(owner_id)
        goal = " ".join((goal or "").split())[:MAX_GOAL_CHARS]
        wanted = mem.tokens(goal)
        if not wanted:
            raise ValueError("Task description cannot be empty")
        limit = max(0, min(int(limit), RETRIEVE_LIMIT))
        if available_tools is not None:
            have = set(available_tools)
        elif self.registry is not None:
            have = set(self.registry.names())
        else:
            have = None
        ctx = mem.tokens(sanitize_secrets(context or "")[:2000]) - wanted
        ranked, rejected = [], []
        for row in self._rows("SELECT * FROM procedures WHERE owner_id = ?"
                              " AND status = 'active' ORDER BY id",
                              owner_id):
            p = self._public(row)
            text = f"{p['title']} {' '.join(p['terms'])}"
            matched = sorted(w for w in wanted
                             if mem.MemoryStore._score_text({w}, text))
            compat = len(matched) / len(wanted)
            if compat < MIN_MATCH:
                continue
            rec = self._record(owner_id, p["id"])
            missing = ([t for t in p["conditions"].get("required_tools", [])
                        if t not in have] if have is not None else [])
            why = None
            if missing:
                why = "Tools not available now: " + ", ".join(missing)
            elif rec["reliability"] == "unreliable":
                why = "Unreliable: its latest observed outcomes mostly failed"
            if why:
                rejected.append({"id": p["id"], "title": p["title"],
                                 "compatibility": round(compat, 3),
                                 "reason": why})
                continue
            ctx_hit = (sum(1 for w in ctx if mem.MemoryStore._score_text(
                {w}, text)) / len(ctx)) if ctx else 0.5
            score = (W_MATCH * compat + W_CONTEXT * ctx_hit
                     + W_RECORD * rec["smoothed_rate"])
            ranked.append((round(score, 3), compat, p["id"], p, rec,
                           matched))
        ranked.sort(key=lambda r: r[:3], reverse=True)
        base = {"goal": goal, "executed": False, "rejected": rejected,
                "caveat": CAVEAT}
        if not ranked:
            return {**base, "status": "no_match", "procedures": [],
                    "guidance": "No saved procedure fits; plan this task "
                                "normally and do not pretend to have one."}
        return {**base, "status": "found", "procedures": [
            {**self._view(p, rec), "score": sc,
             "compatibility": round(c, 3), "matched_terms": m}
            for sc, c, _, p, rec, m in ranked[:limit]],
            "guidance": "Suggestions only: nothing was run. Steps that "
                        "change something still need the user's approval."}

    # ------------------------------------------------------------ 5. استخدام
    def compose(self, owner_id: str, pid: int, bindings: dict) -> dict:
        """يركّب خطة مهارة (`idrici_skill`) من نمط ومدخلات المستخدم ويفحصها
        مقابل سجل الأدوات الحالي. **لا ينفّذ شيئاً.** ValueError عند نقص
        مدخل أو مدخل زائد أو قيمة تبدو سراً أو فشل فحص الخطة (الأدوات
        والوسائط)، وKeyError إن لم يوجد النمط."""
        owner_id = self.store._validate_owner_id(owner_id)
        if self.registry is None:
            raise ValueError("A tool registry is required to compose a plan")
        p = self.get(owner_id, pid)
        if p is None:
            raise KeyError("Procedure not found")
        if p["status"] != "active":
            raise ValueError("The procedure is archived")
        plan, checked = build_plan(p["template"], p["inputs"], bindings,
                                   self.registry)
        return {"procedure_id": p["id"], "plan": plan,
                "plan_json": json.dumps(plan, ensure_ascii=False),
                "requirements": checked,
                "approval_steps": [c["step"] for c in checked
                                   if c["needs_approval"]],
                "executed": False, "caveat": CAVEAT,
                "next": "Nothing ran. Save it as a skill and run it with "
                        "the skill runner; every step that changes "
                        "something still needs your approval."}

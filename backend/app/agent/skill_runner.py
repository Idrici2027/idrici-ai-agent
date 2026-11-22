"""Runs a saved skill step by step through the EXISTING tool registry (B82).

* A skill is executable only if its `content` is a JSON plan written down by
  the user: {"idrici_skill": 1, "steps": [{"tool": "...", "args": {...}}]}.
  Steps are DATA that name registered tools; nothing is evaluated, imported or
  passed to a shell, and no model is consulted while a skill runs.
* Before ANY step runs, the whole plan is checked against the registry
  (tools connected, arguments known / complete / plain values, step count).
  One problem -> nothing runs, nothing is recorded.
* `read` tools run directly. A tool that needs confirmation (level `execute`)
  is never run without the user's explicit approval of THAT step, with the
  same 15-minute window as agent tasks. A refusal or an expired approval
  stops the run: later steps may depend on the refused one.
* Each step's result is recorded (redacted, shortened) in the order given.
  `stop_on_failure` (default True) ends the run at the first failed step.
* A failed or stopped run can be RESUMED (B86): steps that already succeeded
  are never run again; the others run in plan order under the same checks
  and approvals. A task's adopted skill plan runs through the same runner.
* When a run ends, its report is saved as an Experience: category `proposed`
  after a fully successful run (never auto-verified), `failed` otherwise.
"""
from __future__ import annotations

import inspect
import json
import sqlite3
import time
import uuid
from dataclasses import dataclass, field

from app.agent.core import CONFIRMATION_TTL, AgentExecutor, AgentTask
from app.agent.failure_log import FailureLog
from app.agent.memory import MAX_EXPERIENCE_CONTENT_CHARS, MemoryStore
from app.agent.skill_learning import record_step_timing
from app.agent.skill_quality import SkillQuality
from app.agent.tools import ToolRegistry

PLAN_MARKER = "idrici_skill"
PLAN_VERSION = 1
MAX_PLAN_STEPS = 12
MAX_ARG_CHARS = 4000
STEP_KEYS = {"tool", "args", "note"}
RUN_TTL = 3600


class SkillPlanError(ValueError):
    """The skill cannot be run; `problems` lists every reason."""

    def __init__(self, problems: list[str]) -> None:
        super().__init__("; ".join(problems))
        self.problems = problems


def parse_plan(content: str) -> tuple[list[dict], list[str]]:
    """Reads the JSON plan of a skill. Returns (steps, problems)."""
    try:
        data = json.loads(content or "")
    except ValueError:
        return [], ["The skill has no JSON plan (it is text only and cannot "
                    "be executed)"]
    if (not isinstance(data, dict) or data.get(PLAN_MARKER) != PLAN_VERSION
            or not isinstance(data.get("steps"), list)):
        return [], [f'The plan must be an object with "{PLAN_MARKER}": '
                    f'{PLAN_VERSION} and a "steps" list']
    steps = data["steps"]
    if not steps:
        return [], ["The plan has no steps"]
    if len(steps) > MAX_PLAN_STEPS:
        return [], [f"The plan has more than {MAX_PLAN_STEPS} steps"]
    return steps, []


def _required_params(handler) -> set[str] | None:
    try:
        sig = inspect.signature(handler)
    except (TypeError, ValueError):
        return None
    return {p.name for p in sig.parameters.values()
            if p.default is p.empty
            and p.kind in (p.POSITIONAL_OR_KEYWORD, p.KEYWORD_ONLY)}


def check_plan(steps: list, registry: ToolRegistry) -> list[dict]:
    """Validates every step; raises SkillPlanError listing all problems.
    Returns the checked steps with their permission level."""
    problems: list[str] = []
    checked: list[dict] = []
    for i, step in enumerate(steps, 1):
        label = f"Step {i}"
        if not isinstance(step, dict) or set(step) - STEP_KEYS:
            problems.append(f"{label}: must be an object with only "
                            f"tool / args / note")
            continue
        name, args = step.get("tool"), step.get("args", {})
        if not isinstance(name, str) or not isinstance(args, dict):
            problems.append(f"{label}: needs a tool name and an args object")
            continue
        tool = registry.get(name)
        if tool is None:
            problems.append(f"{label}: tool '{name}' is not available "
                            f"(unknown or its integration is not connected)")
            continue
        unknown = sorted(set(args) - set(tool.params))
        if unknown:
            problems.append(f"{label}: unknown argument(s) "
                            f"{', '.join(unknown)} for '{name}'")
        missing = (_required_params(tool.handler) or set()) - set(args)
        if missing:
            problems.append(f"{label}: missing argument(s) "
                            f"{', '.join(sorted(missing))} for '{name}'")
        for key, value in args.items():
            plain = value is None or isinstance(value, (str, int, float, bool))
            if not plain or (isinstance(value, str)
                             and len(value) > MAX_ARG_CHARS):
                problems.append(f"{label}: argument '{key}' must be a plain "
                                f"value of at most {MAX_ARG_CHARS} characters")
        checked.append({"step": i, "tool": name,
                        "level": tool.level,
                        "needs_approval": tool.needs_confirmation})
    if problems:
        raise SkillPlanError(problems)
    return checked


@dataclass
class SkillRun:
    id: str
    owner_id: str
    skill_id: int
    skill_name: str
    plan: list[dict]
    stop_on_failure: bool
    status: str = "running"  # running | awaiting_confirmation | done | failed | stopped
    index: int = 0
    results: list[dict] = field(default_factory=list)
    pending: dict | None = None
    experience_id: int | None = None
    experience_saved: bool = False
    version: int = 1
    expired: bool = False
    attempt: int = 1   # +1 each time the run is resumed (B86)
    task_id: str | None = None   # المهمة التي ينتمي إليها هذا التشغيل (B87)
    task_goal: str = ""
    cautions: list = field(default_factory=list)  # إخفاقات سابقة مشابهة
    # توصيات إرشادية من الإخفاقات المتكررة، قبل اعتماد الخطة (B91).
    recommendations: list = field(default_factory=list)
    # أفضل التوصيات المجرَّبة المعروضة قبل التشغيل (B92).
    tried_recommendations: list = field(default_factory=list)
    logged: bool = False
    reliability: str | None = None
    created: float = field(default_factory=time.time)
    task: AgentTask = field(default_factory=lambda: AgentTask("", ""))

    def public(self) -> dict:
        return {"id": self.id, "skill_id": self.skill_id,
                "skill_name": self.skill_name, "status": self.status,
                "total_steps": len(self.plan), "next_step": self.index + 1
                if self.status in ("running", "awaiting_confirmation")
                else None,
                "stop_on_failure": self.stop_on_failure,
                "steps": self.results, "pending": self.pending,
                "experience_id": self.experience_id,
                "experience_saved": self.experience_saved,
                "skill_version": self.version, "logged": self.logged,
                "reliability": self.reliability, "attempt": self.attempt,
                "cautions": self.cautions,
                "recommendations": self.recommendations,
                "tried_recommendations": self.tried_recommendations,
                "resumable": self.status in ("failed", "stopped")}


class RunStore:
    """In-memory: runs waiting for approval do not survive a restart."""

    def __init__(self) -> None:
        self._runs: dict[str, SkillRun] = {}

    def add(self, run: SkillRun) -> None:
        cutoff = time.time() - RUN_TTL
        self._runs = {k: v for k, v in self._runs.items()
                      if v.created > cutoff}
        self._runs[run.id] = run

    def get(self, run_id: str, owner_id: str) -> SkillRun | None:
        run = self._runs.get(run_id)
        return run if run and run.owner_id == owner_id else None


class SkillRunner:
    def __init__(self, registry: ToolRegistry, store: MemoryStore,
                 runs: RunStore | None = None) -> None:
        self.registry = registry
        self.store = store
        self.runs = runs or RunStore()
        # Reused only for its tool call: retry of transient read failures,
        # redaction and shortening of results.
        self._exec = AgentExecutor(None, registry)
        self.quality = SkillQuality(store)
        self.failures = FailureLog(store)

    def preflight(self, skill: dict) -> list[dict]:
        steps, problems = parse_plan(skill.get("content", ""))
        if problems:
            raise SkillPlanError(problems)
        return check_plan(steps, self.registry)

    async def start(self, owner_id: str, skill: dict,
                    stop_on_failure: bool = True,
                    origin: AgentTask | None = None) -> SkillRun:
        self.preflight(skill)  # raises before anything runs
        steps, _ = parse_plan(skill["content"])
        goal = origin.goal if origin else skill["name"]
        try:  # إخفاقات سابقة مشابهة: تحذير فقط، لا منع أبداً
            cautions = self.failures.similar(
                owner_id, goal, skill["id"],
                [s["tool"] for s in steps])
        except (ValueError, sqlite3.Error):
            cautions = []
        try:  # توصيات إرشادية: لا تمنع التشغيل ولا تغيّر المهارة (B91)
            recs = self.failures.recommendations(
                owner_id, goal, skill["id"], [s["tool"] for s in steps])
        except (ValueError, sqlite3.Error):
            recs = []
        try:  # أفضل التوصيات المجرَّبة: إرشادية، لا تمنع التشغيل (B92)
            have = {x["key"] for x in recs}
            tried = [x for x in self.failures.best_tried(
                owner_id, goal, skill["id"], [s["tool"] for s in steps])
                if x["key"] not in have]
        except (ValueError, sqlite3.Error):
            tried = []
        run = SkillRun(
            tried_recommendations=tried,
            task_id=origin.id if origin else None,
            task_goal=goal if origin else "", cautions=cautions,
            recommendations=recs,
            id=uuid.uuid4().hex[:12], owner_id=owner_id,
            skill_id=skill["id"], skill_name=skill["name"], plan=steps,
            version=int(skill.get("version", 1)),
            stop_on_failure=bool(stop_on_failure),
            task=AgentTask(id="skill", goal=skill["name"]))
        self.runs.add(run)
        await self._advance(run)
        return run

    async def start_for_task(self, owner_id: str, task: AgentTask,
                             stop_on_failure: bool = True) -> SkillRun:
        """Runs the skill plan ADOPTED by a task (task.skill), exactly as it
        was adopted, through the normal start(): whole-plan check first,
        approval for every step that needs it. A task starts it only once;
        later attempts go through resume()."""
        if task.owner_id != owner_id:
            raise KeyError("Task not found")
        sk = task.skill
        if task.skill_status != "adopted" or not sk or not sk.get("steps"):
            raise ValueError("This task has no adopted skill plan to run")
        if task.skill_run_id:
            raise ValueError("The skill plan of this task was already "
                             "started; resume that run instead")
        steps = [{k: s[k] for k in ("tool", "args", "note") if k in s}
                 for s in sk["steps"]]
        skill = {"id": sk["id"], "name": sk["name"],
                 "version": sk["version"],
                 "content": json.dumps({PLAN_MARKER: PLAN_VERSION,
                                        "steps": steps})}
        run = await self.start(owner_id, skill, stop_on_failure, origin=task)
        task.skill_run_id = run.id
        return run

    async def resume(self, owner_id: str, run_id: str) -> SkillRun:
        """Continues a failed or stopped run. Steps that succeeded are not
        run again; earlier failures and results stay in the record."""
        run = self.runs.get(run_id, owner_id)
        if run is None:
            raise KeyError("Run not found")
        if run.status not in ("failed", "stopped"):
            raise ValueError("Only a failed or stopped run can be resumed")
        done = self._ok_steps(run)
        todo = [i for i in range(len(run.plan)) if i + 1 not in done]
        if not todo:
            raise ValueError("Every step already succeeded")
        problems: list[str] = []  # the tools must still be available
        for i in todo:
            try:
                check_plan([run.plan[i]], self.registry)
            except SkillPlanError as exc:
                problems += [p.replace("Step 1", f"Step {i + 1}", 1)
                             for p in exc.problems]
        if problems:
            raise SkillPlanError(problems)  # nothing changed, nothing ran
        # "skipped" lines were placeholders for steps that never ran.
        run.results = [r for r in run.results if r["status"] != "skipped"]
        run.attempt += 1
        run.expired, run.pending, run.logged = False, None, False
        run.status, run.index = "running", todo[0]
        run.created = time.time()
        await self._advance(run)
        return run

    @staticmethod
    def _ok_steps(run: SkillRun) -> set[int]:
        return {r["plan_step"] for r in run.results if r["status"] == "ok"}

    async def confirm(self, owner_id: str, run_id: str,
                      approve: bool) -> SkillRun:
        run = self.runs.get(run_id, owner_id)
        if run is None:
            raise KeyError("Run not found")
        if run.status != "awaiting_confirmation" or not run.pending:
            raise ValueError("Run is not waiting for confirmation")
        pending, run.pending = run.pending, None
        step = run.plan[run.index]
        if time.time() - pending["created"] > CONFIRMATION_TTL:
            run.expired = True
            self._add(run, step, "rejected",
                      "The approval window expired; nothing was executed.",
                      plan_step=run.index + 1)
            return await self._stop(run, "stopped")
        if not approve:
            self._add(run, step, "rejected",
                      "The user rejected this step; nothing was executed.",
                      plan_step=run.index + 1)
            return await self._stop(run, "stopped")
        run.status = "running"
        ok = await self._run_step(run, step)
        run.index += 1
        if not ok and run.stop_on_failure:
            return await self._stop(run, "failed")
        await self._advance(run)
        return run

    # ---- internals
    async def _advance(self, run: SkillRun) -> None:
        while run.index < len(run.plan):
            if run.index + 1 in self._ok_steps(run):
                run.index += 1  # succeeded in an earlier attempt
                continue
            step = run.plan[run.index]
            tool = self.registry.get(step["tool"])
            if tool is not None and tool.needs_confirmation:
                run.status = "awaiting_confirmation"
                run.pending = {"step": run.index + 1, "tool": step["tool"],
                               "args": step.get("args", {}),
                               "note": str(step.get("note", ""))[:200],
                               "created": time.time()}
                return
            ok = await self._run_step(run, step)
            run.index += 1
            if not ok and run.stop_on_failure:
                await self._stop(run, "failed")
                return
        done = self._ok_steps(run)
        failed = any(i + 1 not in done for i in range(len(run.plan)))
        run.status = "failed" if failed else "done"
        self._finish(run)

    async def _run_step(self, run: SkillRun, step: dict) -> bool:
        name, args = step["tool"], step.get("args", {})
        if self.registry.get(name) is None:  # vanished since the check
            self._add(run, step, "failed", f"Tool '{name}' is not available",
                      plan_step=run.index + 1)
            return False
        before = len(run.task.steps)
        started = time.perf_counter()
        await self._exec._run_tool(run.task, name, args)
        rec = run.task.steps[before]
        # زمن التنفيذ الفعلي للخطوة لحلقة التعلّم (B96): تسجيل فقط، لا يؤثر
        # في التشغيل ولا يُطلق استثناءً.
        record_step_timing(self.store, run.owner_id, run.skill_id,
                           run.version, run.id, run.index + 1, name,
                           rec["status"],
                           int((time.perf_counter() - started) * 1000))
        # أثر التوصيات تلقائياً (B91): نجحت الأداة = avoided، وفشلت بالسبب
        # نفسه = repeated. لا يؤثر في التشغيل.
        self.failures.observe(run.owner_id, run.task_id or f"run:{run.id}",
                              run.recommendations, name,
                              rec["status"] == "ok", rec["result"])
        self._add(run, step, rec["status"], rec["result"], rec["args"],
                  plan_step=run.index + 1)
        return rec["status"] == "ok"

    def _add(self, run: SkillRun, step: dict, status: str, result: str,
             args: dict | None = None, plan_step: int | None = None) -> None:
        run.results.append({
            "step": len(run.results) + 1,
            "plan_step": plan_step or run.index + 1,
            "attempt": run.attempt, "tool": step["tool"],
            "args": args if args is not None else step.get("args", {}),
            "status": status, "result": str(result)[:300]})

    async def _stop(self, run: SkillRun, status: str) -> SkillRun:
        done = self._ok_steps(run)
        first = run.index + (1 if status == "stopped" else 0)
        for i in range(first, len(run.plan)):
            if i + 1 not in done:
                self._add(run, run.plan[i], "skipped",
                          "Not run: the run was stopped", plan_step=i + 1)
        run.status = status
        self._finish(run)
        return run

    def _finish(self, run: SkillRun) -> None:
        self._log_run(run)
        self._save_experience(run)
        self._record_failures(run)  # بعدها: لأنه يشير إلى التجربة
        self._conclude_recommendations(run)

    def _conclude_recommendations(self, run: SkillRun) -> None:
        """يربط كل توصية عُرضت بنتيجة تنفيذ أداتها في محاولة التشغيل هذه
        (B92). لا يؤثر في التشغيل ولا يُطلق استثناءً."""
        shown = [*run.recommendations, *run.tried_recommendations]
        if not shown:
            return
        steps = [r for r in run.results if r["attempt"] == run.attempt]
        self.failures.conclude(
            run.owner_id, source="skill_run", source_id=run.id,
            recs=shown, steps=steps, task_status=run.status,
            attempt=run.attempt, task_id=run.task_id,
            task_goal=run.task_goal or run.skill_name)

    def _log_run(self, run: SkillRun) -> None:
        """Records the run for evaluation: which step failed and why. The
        skill itself is never modified here."""
        failures = []
        for r in run.results:
            if r["attempt"] == run.attempt and r["status"] in (
                    "failed", "rejected"):  # earlier attempts: already logged
                kind = ("step_failed" if r["status"] == "failed"
                        else "expired" if run.expired else "rejected")
                failures.append({"step": r["plan_step"], "tool": r["tool"],
                                 "kind": kind, "reason": r["result"]})
        ok = len(self._ok_steps(run))
        try:
            run.reliability = self.quality.record_run(
                run.owner_id, run.skill_id, run.version, run.id, run.status,
                ok, len(run.plan), failures)
            run.logged = True
        except (ValueError, sqlite3.Error):
            run.logged = False

    def _record_failures(self, run: SkillRun) -> None:
        """صف واحد لكل خطوة فشلت في هذه المحاولة (رفض المستخدم ليس خطأً)،
        مع المهمة والمهارة والخطوة والأداة والسبب والدرس. تنقية الأسرار تتم
        داخل FailureLog.record (B88). تجربة التشغيل الأصلية يُشار إليها فقط
        ولا تتغيّر."""
        for r in run.results:
            if r["attempt"] == run.attempt and r["status"] == "failed":
                self.failures.record(
                    run.owner_id, source="skill_run", source_id=run.id,
                    tool=r["tool"], reason=r["result"], step=r["plan_step"],
                    task_id=run.task_id, task_goal=run.task_goal,
                    skill_id=run.skill_id, skill_version=run.version,
                    skill_name=run.skill_name,
                    experience_id=run.experience_id)

    def _save_experience(self, run: SkillRun) -> None:
        ok = sum(r["status"] == "ok" for r in run.results)
        total = len(run.plan)
        lines = [f"Skill: {run.skill_name} (skill #{run.skill_id})",
                 f"Run result: {run.status} ({ok}/{total} steps ok, "
                 f"stop_on_failure={run.stop_on_failure})", "Steps:"]
        for r in run.results:
            lines.append(f"{r['step']}. [{r['status']}] {r['tool']}"
                         f" - {r['result'][:160]}")
        content = "\n".join(lines)[:MAX_EXPERIENCE_CONTENT_CHARS]
        try:
            exp = self.store.add_experience(
                run.owner_id, f"Skill run: {run.skill_name}"[:120], content,
                category="proposed" if run.status == "done" else "failed",
                outcome=f"{run.status}: {ok}/{total} steps ok")
            run.experience_id, run.experience_saved = exp["id"], True
        except ValueError:
            # e.g. a result looked like a secret: never store it, never
            # break the run report.
            run.experience_saved = False

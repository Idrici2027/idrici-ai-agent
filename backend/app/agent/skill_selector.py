"""Skill discovery and selection (B84).

Given a task description, picks the best SAVED skill for it. SELECTION ONLY:
nothing is run, no step is prepared, nothing is written (no run log row, no
experience, no new version), and no model is consulted.

Built on what already exists:
* the saved skills and their current version (`MemoryStore.get_skill`),
* the same token-matching rule as every other search (`tokens`/`_score_text`),
* the B83 run log (`SkillQuality.runs`, `reliability_level`),
* the B82 plan reader and checker (`parse_plan`, `check_plan`) to report the
  requirements of a plan against the tools that are connected right now.

Ranking (all numbers are in [0, 1]):
    score = 0.60 * compatibility + 0.25 * reliability + 0.15 * recent results
* compatibility: share of the task's words found in the skill (a word in the
  name or description counts fully, one only in the content counts half).
  Below MIN_COMPATIBILITY a skill is not a candidate at all.
* reliability: level of the CURRENT version only (older versions do not vouch
  for a text that changed). "unreliable" skills are never selected.
* recent results: success rate of the last counted runs of the current
  version; neutral when there are none. Runs stopped by the user are ignored.

A plan skill whose requirements are not met right now (tool missing or not
connected, bad arguments) is not selected either. When nothing qualifies the
result says so plainly: the agent must handle the task without a skill and
must not invent or pretend to have one.
"""
from __future__ import annotations

from app.agent.memory import MemoryStore, tokens
from app.agent.skill_history import SkillHistory
from app.agent.skill_quality import SkillQuality, reliability_level
from app.agent.skill_runner import SkillPlanError, check_plan, parse_plan
from app.agent.tools import ToolRegistry

MIN_COMPATIBILITY = 0.34
CONTENT_WEIGHT = 0.5
W_COMPATIBILITY, W_RELIABILITY, W_RECENT = 0.60, 0.25, 0.15
RECENT_RUNS = 5
MAX_TASK_CHARS = 1000
MAX_ALTERNATIVES = 4
MAX_INSTRUCTION_CHARS = 1500
MAX_SKILLS_SCANNED = 200

RELIABILITY_SCORE = {"proven": 1.0, "reliable": 0.85, "untested": 0.5,
                     "experimental": 0.5, "unstable": 0.35,
                     "unreliable": 0.0}

NO_MATCH_GUIDANCE = (
    "No saved skill fits this task. Handle it with the normal tools and the "
    "usual approval rules. Do not invent a skill, do not claim to be "
    "following one, and do not run any skill for this task.")


def _compatibility(wanted: set[str], skill: dict) -> tuple[float, list[str]]:
    """(0..1, matched words). Uses the shared token-matching rule."""
    head = f"{skill['name']} {skill['description']}"
    in_head = {w for w in wanted if MemoryStore._score_text({w}, head)}
    in_body = {w for w in wanted - in_head
               if MemoryStore._score_text({w}, skill["content"])}
    value = (len(in_head) + CONTENT_WEIGHT * len(in_body)) / len(wanted)
    return round(value, 3), sorted(in_head | in_body)


def _view_steps(skill: dict, registry: ToolRegistry | None) -> dict:
    """Requirements, steps and readiness of a skill, read from its text."""
    steps, problems = parse_plan(skill["content"])
    if problems:  # text only: guidance for the agent, not executable
        return {"executable": False, "steps": [], "problems": [],
                "requirements": {"tools": [], "approval_steps": [],
                                 "ready": True},
                "instructions": skill["content"][:MAX_INSTRUCTION_CHARS]}
    checked: list[dict] = []
    plan_problems: list[str] = []
    if registry is not None:
        try:
            checked = check_plan(steps, registry)
        except SkillPlanError as exc:
            plan_problems = exc.problems
    levels = {c["step"]: c for c in checked}
    out_steps = []
    for i, s in enumerate(steps, 1):
        item = s if isinstance(s, dict) else {}
        info = levels.get(i, {})
        out_steps.append({"step": i, "tool": item.get("tool"),
                          "args": item.get("args", {}),
                          "note": str(item.get("note", "")),
                          "level": info.get("level"),
                          "needs_approval": info.get("needs_approval")})
    names = []
    for s in out_steps:
        if isinstance(s["tool"], str) and s["tool"] not in names:
            names.append(s["tool"])
    return {
        "executable": True, "steps": out_steps, "problems": plan_problems,
        "requirements": {
            "tools": names,
            "approval_steps": [s["step"] for s in out_steps
                               if s["needs_approval"]],
            # None = no registry to check against
            "ready": None if registry is None else not plan_problems},
        "instructions": ""}


class SkillSelector:
    def __init__(self, store: MemoryStore,
                 registry: ToolRegistry | None = None) -> None:
        self.store = store
        self.registry = registry
        self.quality = SkillQuality(store)
        self.evolution = SkillHistory(store)

    def _evolution(self, owner_id: str, skill_id: int) -> dict | None:
        """ملخص تطور المهارة (B95) معلومةً للعقل فقط: لا يدخل في الدرجة ولا
        في الترتيب ولا في الرفض. أي خطأ فيه يعني None ولا يوقف الاختيار."""
        try:
            return self.evolution.summary(owner_id, skill_id)
        except Exception:  # noqa: BLE001
            return None

    def _history(self, owner_id: str, skill: dict) -> dict:
        rows = self.quality.runs(owner_id, skill["id"], limit=20,
                                 version=skill["version"])
        counted = [r["status"] for r in reversed(rows)
                   if r["status"] != "stopped"]  # oldest first
        recent = counted[-RECENT_RUNS:]
        done = sum(1 for s in counted if s == "done")
        return {
            "reliability": reliability_level(counted),
            "counted_runs": len(counted), "done": done,
            "failed": len(counted) - done,
            "success_rate": round(done / len(counted), 3) if counted
            else None,
            "last_status": counted[-1] if counted else None,
            "recent_rate": (sum(1 for s in recent if s == "done")
                            / len(recent)) if recent else None}

    def select(self, owner_id: str, task: str,
               limit: int = MAX_ALTERNATIVES) -> dict:
        """Returns the best skill for `task` (or a clear no-match result)."""
        owner_id = self.store._validate_owner_id(owner_id)
        task = " ".join((task or "").split())[:MAX_TASK_CHARS]
        wanted = tokens(task)
        if not wanted:
            raise ValueError("Task description cannot be empty")
        limit = max(0, min(int(limit), 10))

        candidates, rejected = [], []
        # B130: المهارة المعطَّلة لا تُرشَّح للمهمة (تبقى محفوظة ومعروضة).
        for item in self.store.list_skills(owner_id, MAX_SKILLS_SCANNED,
                                           include_disabled=False):
            compat, matched = _compatibility(wanted, item)
            if compat < MIN_COMPATIBILITY:
                continue
            skill = self.store.get_skill(owner_id, item["id"])
            hist = self._history(owner_id, skill)
            view = _view_steps(skill, self.registry)
            reason = None
            if hist["reliability"] == "unreliable":
                reason = ("Unreliable: recent runs of its current version "
                          "mostly failed")
            elif view["problems"]:
                reason = ("Requirements not met: "
                          + "; ".join(view["problems"][:3]))
            if reason:
                rejected.append({"id": skill["id"], "name": skill["name"],
                                 "version": skill["version"],
                                 "compatibility": compat, "reason": reason})
                continue
            recent = (0.5 if hist["recent_rate"] is None
                      else hist["recent_rate"])
            score = (W_COMPATIBILITY * compat
                     + W_RELIABILITY * RELIABILITY_SCORE[hist["reliability"]]
                     + W_RECENT * recent)
            candidates.append((round(score, 3), compat, skill["updated"],
                               {"skill": skill, "matched": matched,
                                "hist": hist, "view": view}))

        candidates.sort(key=lambda c: c[:3], reverse=True)
        base = {"task": task, "executed": False, "rejected": rejected}
        if not candidates:
            return {**base, "status": "no_match", "selected": None,
                    "alternatives": [], "guidance": NO_MATCH_GUIDANCE}

        def describe(entry, full: bool) -> dict:
            score, compat, _, d = entry
            skill, hist, view = d["skill"], d["hist"], d["view"]
            out = {
                "id": skill["id"], "name": skill["name"],
                "description": skill["description"],
                "version": skill["version"], "score": score,
                "compatibility": compat, "matched_terms": d["matched"],
                "reliability": hist["reliability"],
                "past_runs": {k: hist[k] for k in (
                    "counted_runs", "done", "failed", "success_rate",
                    "last_status")},
                "executable": view["executable"],
                "evolution": self._evolution(owner_id, skill["id"])}
            if full:
                out.update(requirements=view["requirements"],
                           steps=view["steps"],
                           instructions=view["instructions"])
            return out

        return {**base, "status": "selected",
                "selected": describe(candidates[0], True),
                "alternatives": [describe(c, False)
                                 for c in candidates[1:1 + limit]],
                "guidance": ("Selection only: nothing was run. To execute "
                             "a plan skill use its check and run endpoints; "
                             "steps that change something still need the "
                             "user's approval.")}

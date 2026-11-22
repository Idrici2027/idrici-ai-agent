"""Skill evaluation, reliability and versions (B83).

Additive tables only (CREATE TABLE IF NOT EXISTS); the existing `skills`,
`experiences` and `memories` rows keep their meaning:

* `skill_versions`   - every version of a skill, immutable once written
                       (name, description, content, reason, change summary).
                       The `skills` row always mirrors the CURRENT version.
                       Nothing here is ever updated or deleted by this code.
* `skill_run_log`    - one row per finished run of a skill: version, status,
                       steps ok / total, every failure (step, tool, kind,
                       reason) and the reliability level after that run.

Nothing here changes a skill by itself: a new version is created only by an
explicit call to `SkillQuality.improve` (or by saving a skill again under the
same name, which now keeps the previous text as a version too).
"""
from __future__ import annotations

import json
import sqlite3
import time

MAX_REASON_CHARS = 300
RELIABILITY_WINDOW = 10   # most recent counted runs of a version
MIN_RUNS = 3              # below this the level is only "experimental"
PROVEN_MIN_RUNS = 5
PROVEN_RATE = 0.9
RELIABLE_RATE = 0.75
UNSTABLE_RATE = 0.5

LEVELS = ("untested", "experimental", "unreliable", "unstable", "reliable",
          "proven")


def ensure_tables(conn: sqlite3.Connection) -> None:
    conn.execute(
        "CREATE TABLE IF NOT EXISTS skill_versions ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "skill_id INTEGER NOT NULL,"
        "version INTEGER NOT NULL,"
        "name TEXT NOT NULL,"
        "description TEXT NOT NULL DEFAULT '',"
        "content TEXT NOT NULL DEFAULT '',"
        "reason TEXT NOT NULL DEFAULT '',"
        "summary TEXT NOT NULL DEFAULT '',"
        "created REAL NOT NULL,"
        "UNIQUE(skill_id, version))"
    )
    conn.execute(
        "CREATE TABLE IF NOT EXISTS skill_run_log ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "skill_id INTEGER NOT NULL,"
        "skill_version INTEGER NOT NULL,"
        "run_id TEXT NOT NULL,"
        "status TEXT NOT NULL CHECK(status IN ('done','failed','stopped')),"
        "ok_steps INTEGER NOT NULL,"
        "total_steps INTEGER NOT NULL,"
        "first_failed_step INTEGER,"
        "failures TEXT NOT NULL DEFAULT '[]',"
        "reliability_after TEXT NOT NULL,"
        "created REAL NOT NULL)"
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_skill_run_log_skill "
        "ON skill_run_log(skill_id, id)"
    )


# ------------------------------------------------------------- versions
def current_version(conn: sqlite3.Connection, skill_id: int) -> int:
    row = conn.execute("SELECT MAX(version) AS v FROM skill_versions "
                       "WHERE skill_id = ?", (skill_id,)).fetchone()
    return int(row["v"]) if row and row["v"] else 1


def describe_change(old: dict, new: dict) -> str:
    """A factual one-line summary of what differs (nothing is inferred)."""
    parts = []
    if old.get("name") != new.get("name"):
        parts.append("name changed")
    if old.get("description") != new.get("description"):
        parts.append("description changed")
    if old.get("content") != new.get("content"):
        try:
            a = json.loads(old.get("content") or "")["steps"]
            b = json.loads(new.get("content") or "")["steps"]
            changed = [i + 1 for i in range(min(len(a), len(b)))
                       if a[i] != b[i]]
            parts.append(f"steps {len(a)} -> {len(b)}"
                         + (f", changed step(s): {changed}" if changed
                            else ""))
        except (ValueError, KeyError, TypeError):
            parts.append(f"content changed ({len(old.get('content') or '')}"
                         f" -> {len(new.get('content') or '')} chars)")
    return "; ".join(parts) or "no change"


def snapshot_version(conn: sqlite3.Connection, owner_id: str, skill_id: int,
                     data: dict, reason: str = "", summary: str = "",
                     created: float | None = None) -> int:
    """Appends the next version (never overwrites one). Caller owns the
    transaction."""
    version = (current_version(conn, skill_id) + 1
               if conn.execute("SELECT 1 FROM skill_versions WHERE "
                               "skill_id = ?", (skill_id,)).fetchone()
               else 1)
    conn.execute(
        "INSERT INTO skill_versions (owner_id, skill_id, version, name,"
        " description, content, reason, summary, created)"
        " VALUES (?,?,?,?,?,?,?,?,?)",
        (owner_id, skill_id, version, data["name"],
         data.get("description", ""), data.get("content", ""), reason,
         summary, created if created is not None else time.time()))
    return version


def ensure_first_version(conn: sqlite3.Connection, owner_id: str,
                         skill_id: int, row: dict) -> None:
    """Skills saved before B83 have no version rows: record the text they
    have now as version 1."""
    if not conn.execute("SELECT 1 FROM skill_versions WHERE skill_id = ?",
                        (skill_id,)).fetchone():
        snapshot_version(conn, owner_id, skill_id, row,
                         reason="Initial version",
                         created=row.get("created"))


# ------------------------------------------------------------ reliability
def reliability_level(outcomes: list[str]) -> str:
    """`outcomes`: statuses of the counted runs of ONE version, oldest first
    ('done' or 'failed'; user refusals are not counted)."""
    window = outcomes[-RELIABILITY_WINDOW:]
    n = len(window)
    if n == 0:
        return "untested"
    if n < MIN_RUNS:
        return "experimental"
    ok = sum(1 for o in window if o == "done")
    rate = ok / n
    if window[-1] == "failed" and window[-2] == "failed":
        return "unreliable"  # the last two runs both failed
    if rate >= PROVEN_RATE and n >= PROVEN_MIN_RUNS and window[-1] == "done":
        return "proven"
    if rate >= RELIABLE_RATE:
        return "reliable"
    if rate >= UNSTABLE_RATE:
        return "unstable"
    return "unreliable"


def _counts(rows: list) -> dict:
    done = sum(1 for r in rows if r["status"] == "done")
    failed = sum(1 for r in rows if r["status"] == "failed")
    stopped = sum(1 for r in rows if r["status"] == "stopped")
    counted = done + failed
    last = rows[-1] if rows else None
    return {"runs": len(rows), "done": done, "failed": failed,
            "stopped_by_user": stopped,
            "success_rate": round(done / counted, 3) if counted else None,
            "last_status": last["status"] if last else None,
            "last_run": last["created"] if last else None,
            "reliability": reliability_level(
                [r["status"] for r in rows if r["status"] != "stopped"])}


class SkillQuality:
    def __init__(self, store) -> None:
        self.store = store

    # ---- run log
    def record_run(self, owner_id: str, skill_id: int, version: int,
                   run_id: str, status: str, ok_steps: int, total_steps: int,
                   failures: list[dict]) -> str:
        """Stores a finished run and returns the reliability level of that
        version after it. `failures`: [{step, tool, kind, reason}]."""
        owner_id = self.store._validate_owner_id(owner_id)
        if status not in ("done", "failed", "stopped"):
            raise ValueError("Invalid run status")
        first = min((f["step"] for f in failures), default=None)
        conn = self.store._conn()
        try:
            with conn:
                prev = conn.execute(
                    "SELECT status FROM skill_run_log WHERE skill_id = ? "
                    "AND skill_version = ? AND owner_id = ? ORDER BY id",
                    (skill_id, version, owner_id)).fetchall()
                outcomes = [r["status"] for r in prev
                            if r["status"] != "stopped"]
                if status != "stopped":
                    outcomes.append(status)
                level = reliability_level(outcomes)
                conn.execute(
                    "INSERT INTO skill_run_log (owner_id, skill_id,"
                    " skill_version, run_id, status, ok_steps, total_steps,"
                    " first_failed_step, failures, reliability_after,"
                    " created) VALUES (?,?,?,?,?,?,?,?,?,?,?)",
                    (owner_id, skill_id, version, run_id, status, ok_steps,
                     total_steps, first,
                     json.dumps(failures, ensure_ascii=False), level,
                     time.time()))
        finally:
            conn.close()
        return level

    def runs(self, owner_id: str, skill_id: int, limit: int = 20,
             version: int | None = None) -> list[dict]:
        owner_id = self.store._validate_owner_id(owner_id)
        limit = max(1, min(int(limit), 100))
        sql = ("SELECT * FROM skill_run_log WHERE owner_id = ? "
               "AND skill_id = ?")
        args: list = [owner_id, skill_id]
        if version is not None:
            sql += " AND skill_version = ?"
            args.append(int(version))
        conn = self.store._conn()
        try:
            rows = conn.execute(sql + " ORDER BY id DESC LIMIT ?",
                                (*args, limit)).fetchall()
        finally:
            conn.close()
        out = []
        for r in rows:
            d = dict(r)
            d["failures"] = json.loads(d["failures"])
            out.append(d)
        return out

    # ---- evaluation
    def evaluation(self, owner_id: str, skill_id: int) -> dict | None:
        """Success rate, reliability and failure hot spots from the log.
        Read only. None if the skill does not exist for this owner."""
        skill = self.store.get_skill(owner_id, skill_id)
        if skill is None:
            return None
        owner_id = self.store._validate_owner_id(owner_id)
        conn = self.store._conn()
        try:
            rows = conn.execute(
                "SELECT * FROM skill_run_log WHERE owner_id = ? AND "
                "skill_id = ? ORDER BY id", (owner_id, skill_id)).fetchall()
        finally:
            conn.close()
        rows = [dict(r) for r in rows]
        by_version: dict[int, list] = {}
        for r in rows:
            by_version.setdefault(r["skill_version"], []).append(r)
        cur = skill["version"]
        spots: dict[tuple, dict] = {}
        for r in by_version.get(cur, []):
            for f in json.loads(r["failures"]):
                key = (f["step"], f["tool"], f["kind"])
                s = spots.setdefault(key, {"step": f["step"],
                                           "tool": f["tool"],
                                           "kind": f["kind"], "count": 0,
                                           "last_reason": ""})
                s["count"] += 1
                s["last_reason"] = f["reason"]
        return {
            "skill_id": skill_id, "current_version": cur,
            "current": {"version": cur, **_counts(by_version.get(cur, []))},
            "overall": {k: v for k, v in _counts(rows).items()
                        if k not in ("reliability",)},
            "versions": [{"version": v, **_counts(rs)}
                         for v, rs in sorted(by_version.items())],
            "failure_hotspots": sorted(spots.values(),
                                       key=lambda s: (-s["count"],
                                                      s["step"])),
        }

    # ---- versions
    def versions(self, owner_id: str, skill_id: int) -> list[dict] | None:
        """All versions, oldest first, with their reason and change summary
        (full text via `version`)."""
        skill = self.store.get_skill(owner_id, skill_id)
        if skill is None:
            return None
        owner_id = self.store._validate_owner_id(owner_id)
        conn = self.store._conn()
        try:
            rows = conn.execute(
                "SELECT version, name, description, reason, summary, created"
                ", length(content) AS content_chars FROM skill_versions "
                "WHERE owner_id = ? AND skill_id = ? ORDER BY version",
                (owner_id, skill_id)).fetchall()
        finally:
            conn.close()
        out = [dict(r) for r in rows]
        if not out:  # saved before B83 and never changed
            out = [{"version": 1, "name": skill["name"],
                    "description": skill["description"],
                    "reason": "Initial version", "summary": "",
                    "created": skill["created"],
                    "content_chars": len(skill["content"])}]
        for v in out:
            v["current"] = v["version"] == skill["version"]
        return out

    def version(self, owner_id: str, skill_id: int,
                version: int) -> dict | None:
        skill = self.store.get_skill(owner_id, skill_id)
        if skill is None:
            return None
        owner_id = self.store._validate_owner_id(owner_id)
        conn = self.store._conn()
        try:
            row = conn.execute(
                "SELECT version, name, description, content, reason, summary,"
                " created FROM skill_versions WHERE owner_id = ? AND "
                "skill_id = ? AND version = ?",
                (owner_id, skill_id, int(version))).fetchone()
        finally:
            conn.close()
        if row:
            return {**dict(row), "current": row["version"] == skill["version"]}
        if int(version) == 1 and skill["version"] == 1:
            return {"version": 1, "name": skill["name"],
                    "description": skill["description"],
                    "content": skill["content"],
                    "reason": "Initial version", "summary": "",
                    "created": skill["created"], "current": True}
        return None

    def improve_in_txn(self, conn: sqlite3.Connection, owner_id: str,
                       skill_id: int, content: str, reason: str,
                       description: str | None = None,
                       now: float | None = None) -> int:
        """ينشئ إصداراً جديداً ويجعله الحالي داخل معاملة يملكها المستدعي
        (B94): إدراج الإصدار وتحديث صف المهارة معاً أو لا شيء. يعيد رقم
        الإصدار الجديد. الإصدار السابق يبقى مخزَّناً كما هو."""
        from app.agent.skill_runner import parse_plan  # lazy: avoids a cycle

        store = self.store
        reason = store._clean_field(reason, "Reason", MAX_REASON_CHARS)
        content = store._clean_field(content, "Skill content", 4000)
        row = conn.execute(
            "SELECT id, name, description, content, created FROM "
            "skills WHERE id = ? AND owner_id = ?",
            (int(skill_id), owner_id)).fetchone()
        if row is None:
            raise KeyError("Skill not found")
        old = dict(row)
        new_desc = old["description"] if description is None else \
            store._clean_field(description, "Skill description", 300,
                               required=False)
        if content == old["content"] and new_desc == old["description"]:
            raise ValueError("The new version is identical to the "
                             "current one")
        if parse_plan(old["content"])[1] == [] and \
                parse_plan(content)[1]:
            raise ValueError(
                "The current version is an executable plan; the new "
                "one must be a valid plan too: "
                + "; ".join(parse_plan(content)[1]))
        ensure_first_version(conn, owner_id, old["id"], old)
        new = {**old, "description": new_desc, "content": content}
        now = time.time() if now is None else now
        version = snapshot_version(
            conn, owner_id, old["id"], new, reason=reason,
            summary=describe_change(old, new), created=now)
        conn.execute("UPDATE skills SET description = ?, content = ?,"
                     " updated = ? WHERE id = ?",
                     (new_desc, content, now, old["id"]))
        return version

    def improve(self, owner_id: str, skill_id: int, content: str,
                reason: str, description: str | None = None) -> dict:
        """Creates a NEW version with the given text and makes it current.
        The previous version stays stored unchanged. Only an explicit call
        does this; running a skill never edits it. If the current text is an
        executable plan, the new text must be one too."""
        owner_id = self.store._validate_owner_id(owner_id)
        conn = self.store._conn()
        try:
            with conn:
                version = self.improve_in_txn(conn, owner_id, skill_id,
                                              content, reason, description)
        finally:
            conn.close()
        return self.version(owner_id, skill_id, version)

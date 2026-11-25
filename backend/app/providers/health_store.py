"""حفظ حالة صحة المزودين وحالة الاتصال بالإنترنت في SQLite (B106 — الجزء 1).

جدولان إضافيان فقط على قاعدة الخادم الحالية، دون المساس بـ `provider_settings`:

- `provider_health`: صف واحد لكل مزود (آخر حالة، تاريخ آخر فحص، آخر نجاح،
  آخر خطأ، حدود الاستخدام الأخيرة، عدّادات الإخفاق والرفض).
- `network_state`: صف واحد (`id = 1`) لحالة الاتصال العامة بالإنترنت.

لا يُحفظ هنا أي مفتاح سري ولا نص ردّ من المزود: الحقول المخزّنة تصنيفات
ورسائل عربية ثابتة وأرقام فقط. الجدولان ليسا ضمن `/backup`.
"""
from __future__ import annotations

import json
import sqlite3
from dataclasses import dataclass, field
from typing import Any


def ensure_tables(conn: sqlite3.Connection) -> None:
    conn.execute(
        "CREATE TABLE IF NOT EXISTS provider_health ("
        "name TEXT PRIMARY KEY,"
        "status TEXT NOT NULL,"
        "checked_at REAL NOT NULL,"
        "last_ok_at REAL,"
        "last_error_at REAL,"
        "last_error_kind TEXT NOT NULL DEFAULT '',"
        "last_error TEXT NOT NULL DEFAULT '',"
        "http_status INTEGER,"
        "latency_ms REAL,"
        "consecutive_failures INTEGER NOT NULL DEFAULT 0,"
        "checks_total INTEGER NOT NULL DEFAULT 0,"
        "failures_total INTEGER NOT NULL DEFAULT 0,"
        "rejections_total INTEGER NOT NULL DEFAULT 0,"
        "rate_limit TEXT NOT NULL DEFAULT '{}',"
        "retry_after_until REAL,"
        "note TEXT NOT NULL DEFAULT '',"
        "source TEXT NOT NULL DEFAULT 'probe')"
    )
    conn.execute(
        "CREATE TABLE IF NOT EXISTS network_state ("
        "id INTEGER PRIMARY KEY CHECK(id = 1),"
        "state TEXT NOT NULL,"
        "checked_at REAL NOT NULL,"
        "last_online_at REAL,"
        "last_offline_at REAL,"
        "latency_ms REAL,"
        "consecutive_failures INTEGER NOT NULL DEFAULT 0,"
        "targets TEXT NOT NULL DEFAULT '[]')"
    )


@dataclass
class HealthRecord:
    """صف صحة مزود كما يُخزَّن."""

    name: str
    status: str
    checked_at: float
    last_ok_at: float | None = None
    last_error_at: float | None = None
    last_error_kind: str = ""
    last_error: str = ""
    http_status: int | None = None
    latency_ms: float | None = None
    consecutive_failures: int = 0
    checks_total: int = 0
    failures_total: int = 0
    rejections_total: int = 0
    rate_limit: dict[str, Any] = field(default_factory=dict)
    retry_after_until: float | None = None
    note: str = ""
    source: str = "probe"


@dataclass
class NetworkRecord:
    """صف حالة الاتصال العامة."""

    state: str
    checked_at: float
    last_online_at: float | None = None
    last_offline_at: float | None = None
    latency_ms: float | None = None
    consecutive_failures: int = 0
    targets: list[dict[str, Any]] = field(default_factory=list)


_HEALTH_COLS = (
    "name, status, checked_at, last_ok_at, last_error_at, last_error_kind, "
    "last_error, http_status, latency_ms, consecutive_failures, "
    "checks_total, failures_total, rejections_total, rate_limit, "
    "retry_after_until, note, source")


def _loads(text: str, default: Any) -> Any:
    try:
        value = json.loads(text or "")
    except ValueError:
        return default
    return value if isinstance(value, type(default)) else default


def _row_to_health(row: sqlite3.Row) -> HealthRecord:
    return HealthRecord(
        name=row["name"], status=row["status"],
        checked_at=row["checked_at"], last_ok_at=row["last_ok_at"],
        last_error_at=row["last_error_at"],
        last_error_kind=row["last_error_kind"],
        last_error=row["last_error"], http_status=row["http_status"],
        latency_ms=row["latency_ms"],
        consecutive_failures=row["consecutive_failures"],
        checks_total=row["checks_total"],
        failures_total=row["failures_total"],
        rejections_total=row["rejections_total"],
        rate_limit=_loads(row["rate_limit"], {}),
        retry_after_until=row["retry_after_until"],
        note=row["note"], source=row["source"],
    )


class HealthStore:
    """طبقة تخزين فقط: التصنيف وقواعد العمل في `ProviderHealthMonitor`."""

    def __init__(self, store) -> None:
        self.store = store

    def _query(self, sql: str, *args) -> list[sqlite3.Row]:
        conn = self.store._conn()
        try:
            return conn.execute(sql, args).fetchall()
        finally:
            conn.close()

    # ------------------------------------------------------------ المزودون
    def get(self, name: str) -> HealthRecord | None:
        rows = self._query(
            f"SELECT {_HEALTH_COLS} FROM provider_health WHERE name = ?",
            name)
        return _row_to_health(rows[0]) if rows else None

    def list_all(self) -> list[HealthRecord]:
        rows = self._query(
            f"SELECT {_HEALTH_COLS} FROM provider_health ORDER BY name")
        return [_row_to_health(r) for r in rows]

    def save(self, rec: HealthRecord) -> None:
        conn = self.store._conn()
        try:
            with conn:
                conn.execute(
                    f"INSERT OR REPLACE INTO provider_health "
                    f"({_HEALTH_COLS}) VALUES "
                    "(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                    (rec.name, rec.status, rec.checked_at, rec.last_ok_at,
                     rec.last_error_at, rec.last_error_kind, rec.last_error,
                     rec.http_status, rec.latency_ms,
                     rec.consecutive_failures, rec.checks_total,
                     rec.failures_total, rec.rejections_total,
                     json.dumps(rec.rate_limit, ensure_ascii=False,
                                sort_keys=True),
                     rec.retry_after_until, rec.note, rec.source))
        finally:
            conn.close()

    def delete(self, name: str) -> bool:
        conn = self.store._conn()
        try:
            with conn:
                cur = conn.execute(
                    "DELETE FROM provider_health WHERE name = ?", (name,))
                return cur.rowcount == 1
        finally:
            conn.close()

    # ------------------------------------------------------------ الاتصال
    def get_network(self) -> NetworkRecord | None:
        rows = self._query(
            "SELECT state, checked_at, last_online_at, last_offline_at, "
            "latency_ms, consecutive_failures, targets "
            "FROM network_state WHERE id = 1")
        if not rows:
            return None
        r = rows[0]
        return NetworkRecord(
            state=r["state"], checked_at=r["checked_at"],
            last_online_at=r["last_online_at"],
            last_offline_at=r["last_offline_at"],
            latency_ms=r["latency_ms"],
            consecutive_failures=r["consecutive_failures"],
            targets=_loads(r["targets"], []))

    def save_network(self, rec: NetworkRecord) -> None:
        conn = self.store._conn()
        try:
            with conn:
                conn.execute(
                    "INSERT OR REPLACE INTO network_state "
                    "(id, state, checked_at, last_online_at, "
                    "last_offline_at, latency_ms, consecutive_failures, "
                    "targets) VALUES (1,?,?,?,?,?,?,?)",
                    (rec.state, rec.checked_at, rec.last_online_at,
                     rec.last_offline_at, rec.latency_ms,
                     rec.consecutive_failures,
                     json.dumps(rec.targets, ensure_ascii=False)))
        finally:
            conn.close()

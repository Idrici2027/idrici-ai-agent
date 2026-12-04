"""حفظ إعدادات المزودين في قاعدة SQLite الحالية (B105).

جدول واحد `provider_settings` على مستوى الخادم. لا يُحفظ فيه أي مفتاح سري:
عمود `api_key_env` اسم متغير البيئة فقط. الجدول ليس ضمن `/backup`.
"""
from __future__ import annotations

import json
import sqlite3
import time
from typing import Any

from app.providers.base import ProviderConfig, options_json


def ensure_tables(conn: sqlite3.Connection) -> None:
    conn.execute(
        "CREATE TABLE IF NOT EXISTS provider_settings ("
        "name TEXT PRIMARY KEY,"
        "kind TEXT NOT NULL,"
        "label TEXT NOT NULL DEFAULT '',"
        "enabled INTEGER NOT NULL DEFAULT 1 CHECK(enabled IN (0,1)),"
        "is_default INTEGER NOT NULL DEFAULT 0 CHECK(is_default IN (0,1)),"
        "model TEXT NOT NULL DEFAULT '',"
        "vision_model TEXT NOT NULL DEFAULT '',"
        "base_url TEXT NOT NULL DEFAULT '',"
        "api_key_env TEXT NOT NULL DEFAULT '',"
        "options TEXT NOT NULL DEFAULT '{}',"
        "created REAL NOT NULL,"
        "updated REAL NOT NULL)"
    )
    # مزود افتراضي واحد على الأكثر، يضمنه الفهرس لا الكود وحده.
    conn.execute(
        "CREATE UNIQUE INDEX IF NOT EXISTS idx_provider_settings_default "
        "ON provider_settings(is_default) WHERE is_default = 1"
    )
    conn.execute(
        "CREATE TABLE IF NOT EXISTS provider_registry_meta ("
        "key TEXT PRIMARY KEY, value TEXT NOT NULL)"
    )


_COLUMNS = ("name, kind, label, enabled, is_default, model, vision_model, "
            "base_url, api_key_env, options, created, updated")


def _row_to_config(row: sqlite3.Row) -> ProviderConfig:
    try:
        options = json.loads(row["options"] or "{}")
    except ValueError:
        options = {}
    return ProviderConfig(
        name=row["name"],
        kind=row["kind"],
        label=row["label"],
        enabled=bool(row["enabled"]),
        is_default=bool(row["is_default"]),
        model=row["model"],
        vision_model=row["vision_model"],
        base_url=row["base_url"],
        api_key_env=row["api_key_env"],
        options=options if isinstance(options, dict) else {},
        created=row["created"],
        updated=row["updated"],
    )


class ProviderSettings:
    """طبقة تخزين فقط: التحقق وقواعد العمل في `ProviderRegistry`."""

    def __init__(self, store) -> None:
        self.store = store

    def _query(self, sql: str, *args) -> list[sqlite3.Row]:
        conn = self.store._conn()
        try:
            return conn.execute(sql, args).fetchall()
        finally:
            conn.close()

    def count(self) -> int:
        return self._query("SELECT COUNT(*) AS n FROM provider_settings")[0]["n"]

    def get_meta(self, key: str) -> str | None:
        rows = self._query(
            "SELECT value FROM provider_registry_meta WHERE key = ?", key)
        return str(rows[0]["value"]) if rows else None

    def set_meta_once(self, key: str, value: str) -> bool:
        conn = self.store._conn()
        try:
            with conn:
                cur = conn.execute(
                    "INSERT OR IGNORE INTO provider_registry_meta (key, value) "
                    "VALUES (?, ?)", (key, value))
                return cur.rowcount == 1
        finally:
            conn.close()

    def list_all(self) -> list[ProviderConfig]:
        rows = self._query(
            f"SELECT {_COLUMNS} FROM provider_settings "
            "ORDER BY is_default DESC, created, name"
        )
        return [_row_to_config(r) for r in rows]

    def get(self, name: str) -> ProviderConfig | None:
        rows = self._query(
            f"SELECT {_COLUMNS} FROM provider_settings WHERE name = ?", name
        )
        return _row_to_config(rows[0]) if rows else None

    def get_default(self) -> ProviderConfig | None:
        rows = self._query(
            f"SELECT {_COLUMNS} FROM provider_settings WHERE is_default = 1"
        )
        return _row_to_config(rows[0]) if rows else None

    def insert(self, cfg: ProviderConfig, *, make_default: bool = False,
               only_if_empty: bool = False) -> bool:
        """يضيف مزوداً؛ يعيد False إن لم يُدرَج (اسم موجود أو الجدول غير فارغ)."""
        now = time.time()
        conn = self.store._conn()
        try:
            with conn:
                if only_if_empty and conn.execute(
                    "SELECT COUNT(*) FROM provider_settings"
                ).fetchone()[0]:
                    return False
                if make_default:
                    conn.execute(
                        "UPDATE provider_settings SET is_default = 0 "
                        "WHERE is_default = 1"
                    )
                cur = conn.execute(
                    "INSERT OR IGNORE INTO provider_settings "
                    "(name, kind, label, enabled, is_default, model, "
                    "vision_model, base_url, api_key_env, options, "
                    "created, updated) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",
                    (cfg.name, cfg.kind, cfg.label, int(cfg.enabled),
                     int(make_default), cfg.model, cfg.vision_model,
                     cfg.base_url, cfg.api_key_env,
                     options_json(cfg.options), now, now),
                )
                return cur.rowcount == 1
        finally:
            conn.close()

    def update(self, name: str, fields: dict[str, Any]) -> bool:
        allowed = {"label", "enabled", "model", "vision_model", "base_url",
                   "api_key_env", "options"}
        sets, args = [], []
        for key, value in fields.items():
            if key not in allowed:
                continue
            if key == "enabled":
                value = int(bool(value))
            elif key == "options":
                value = options_json(value)
            sets.append(f"{key} = ?")
            args.append(value)
        if not sets:
            return self.get(name) is not None
        sets.append("updated = ?")
        args.extend([time.time(), name])
        conn = self.store._conn()
        try:
            with conn:
                cur = conn.execute(
                    f"UPDATE provider_settings SET {', '.join(sets)} "
                    "WHERE name = ?", args)
                return cur.rowcount == 1
        finally:
            conn.close()

    def set_default(self, name: str) -> bool:
        conn = self.store._conn()
        try:
            with conn:
                if not conn.execute(
                    "SELECT 1 FROM provider_settings WHERE name = ?", (name,)
                ).fetchone():
                    return False
                conn.execute("UPDATE provider_settings SET is_default = 0 "
                             "WHERE is_default = 1")
                conn.execute(
                    "UPDATE provider_settings SET is_default = 1, "
                    "updated = ? WHERE name = ?", (time.time(), name))
                return True
        finally:
            conn.close()

    def delete(self, name: str) -> bool:
        conn = self.store._conn()
        try:
            with conn:
                cur = conn.execute(
                    "DELETE FROM provider_settings WHERE name = ?", (name,))
                return cur.rowcount == 1
        finally:
            conn.close()

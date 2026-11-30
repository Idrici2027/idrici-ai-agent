"""خدمة مركزية لمراقبة اتصال الخادم بالإنترنت (B106 — الجزء 1).

سؤالها واحد: هل الإنترنت متاح من هذا الخادم الآن؟ تفيد في التمييز بين
«المزود معطّل» و«لا إنترنت أصلاً»، فلا يُلام مزود على انقطاع الشبكة.

- الفحص اتصال TCP فقط (مصافحة) بعدة أهداف معروفة بالتوازي، بلا إرسال أي بيانات
  ولا أي طلب HTTP، فلا كلفة ولا مفاتيح ولا أسرار.
- الحالة `online` إن نجح هدف واحد على الأقل، و`offline` إن فشلت كلها.
  وجود هدف ناجح بالاسم (لا بالعنوان الرقمي وحده) يعني أن DNS يعمل أيضاً.
- الأهداف الافتراضية قابلة للتغيير بمتغير البيئة `IDRICI_CONNECTIVITY_PROBES`
  بصيغة `host:port,host:port` (مفيد خلف جدار ناري يحجب العناوين الافتراضية).
- الحالة تُحفظ في `network_state` ويقرؤها نظام التوجيه لاحقاً عبر `current()`.
"""
from __future__ import annotations

import asyncio
import os
import re
import time
from typing import Any, Awaitable, Callable

from app.providers.health_store import HealthStore, NetworkRecord

# هدفان رقميان (لا يحتاجان DNS) وهدف باسم (يكشف تعطل DNS).
DEFAULT_TARGETS: tuple[tuple[str, int], ...] = (
    ("1.1.1.1", 443),
    ("8.8.8.8", 443),
    ("one.one.one.one", 443),
)
PROBES_ENV = "IDRICI_CONNECTIVITY_PROBES"
MAX_TARGETS = 6
DEFAULT_TIMEOUT = 3.0

ONLINE = "online"
OFFLINE = "offline"
UNKNOWN = "unknown"  # لم يُفحص بعد

_HOST_RE = re.compile(r"^[A-Za-z0-9]([A-Za-z0-9.\-]{0,251}[A-Za-z0-9])?$")

# موصّل الاتصال: يفتح ويغلق اتصالاً؛ يرفع OSError/TimeoutError عند الفشل.
Connector = Callable[[str, int, float], Awaitable[None]]


async def _tcp_connect(host: str, port: int, timeout: float) -> None:
    """مصافحة TCP ثم إغلاق فوري؛ لا تُكتب ولا تُقرأ أي بيانات."""
    _, writer = await asyncio.wait_for(
        asyncio.open_connection(host, port), timeout=timeout)
    writer.close()
    try:
        await writer.wait_closed()
    except OSError:
        pass


def parse_targets(raw: str) -> list[tuple[str, int]]:
    """يحلّل `host:port,...`؛ يتجاهل المدخلات غير الصالحة بصمت."""
    out: list[tuple[str, int]] = []
    for part in (raw or "").split(","):
        part = part.strip()
        if not part:
            continue
        host, _, port_text = part.rpartition(":")
        if not host:  # بلا منفذ: 443
            host, port_text = part, "443"
        if not _HOST_RE.match(host) or not port_text.isdigit():
            continue
        port = int(port_text)
        if 1 <= port <= 65535 and (host, port) not in out:
            out.append((host, port))
    return out[:MAX_TARGETS]


def _failure_kind(exc: BaseException) -> str:
    """تصنيف عام لسبب فشل الاتصال (دون نص الاستثناء)."""
    import socket

    if isinstance(exc, (asyncio.TimeoutError, TimeoutError)):
        return "timeout"
    if isinstance(exc, socket.gaierror):
        return "dns"
    if isinstance(exc, ConnectionRefusedError):
        return "refused"
    return "unreachable"


class ConnectivityMonitor:
    """يفحص الاتصال ويحفظ آخر حالة ويتيحها للقراءة."""

    def __init__(self, store, *, targets: list[tuple[str, int]] | None = None,
                 timeout: float | None = None,
                 connector: Connector | None = None,
                 clock: Callable[[], float] = time.time) -> None:
        self.health = HealthStore(store)
        configured = parse_targets(os.getenv(PROBES_ENV, ""))
        self.targets = list(targets) if targets else (
            configured or list(DEFAULT_TARGETS))
        self.timeout = max(0.5, min(float(timeout or DEFAULT_TIMEOUT), 15.0))
        self._connect = connector or _tcp_connect
        self._clock = clock

    # ------------------------------------------------------------ القراءة
    def current(self) -> dict[str, Any]:
        """آخر حالة محفوظة دون أي اتصال (للتوجيه والواجهة)."""
        rec = self.health.get_network()
        if rec is None:
            return {"state": UNKNOWN, "online": None, "checked_at": None,
                    "last_online_at": None, "last_offline_at": None,
                    "latency_ms": None, "consecutive_failures": 0,
                    "targets": []}
        return self._describe(rec)

    def is_online(self) -> bool | None:
        """True/False حسب آخر فحص، أو None إن لم يُفحص بعد."""
        return self.current()["online"]

    @staticmethod
    def _describe(rec: NetworkRecord) -> dict[str, Any]:
        return {
            "state": rec.state,
            "online": (rec.state == ONLINE) if rec.state in (
                ONLINE, OFFLINE) else None,
            "checked_at": rec.checked_at,
            "last_online_at": rec.last_online_at,
            "last_offline_at": rec.last_offline_at,
            "latency_ms": rec.latency_ms,
            "consecutive_failures": rec.consecutive_failures,
            "targets": rec.targets,
        }

    # ------------------------------------------------------------ الفحص
    async def _probe_one(self, host: str, port: int) -> dict[str, Any]:
        started = time.monotonic()
        try:
            await self._connect(host, port, self.timeout)
        except asyncio.CancelledError:
            raise
        except Exception as exc:  # noqa: BLE001 — كل فشل يُصنَّف لا يُرفع
            return {"host": host, "port": port, "ok": False,
                    "latency_ms": None, "error": _failure_kind(exc)}
        return {"host": host, "port": port, "ok": True,
                "latency_ms": round((time.monotonic() - started) * 1000, 1),
                "error": ""}

    async def check(self) -> dict[str, Any]:
        """يفحص كل الأهداف بالتوازي ويحفظ الحالة ويعيدها."""
        results = await asyncio.gather(
            *(self._probe_one(h, p) for h, p in self.targets))
        now = self._clock()
        ok = [r for r in results if r["ok"]]
        previous = self.health.get_network()
        rec = NetworkRecord(
            state=ONLINE if ok else OFFLINE,
            checked_at=now,
            last_online_at=previous.last_online_at if previous else None,
            last_offline_at=previous.last_offline_at if previous else None,
            latency_ms=min(r["latency_ms"] for r in ok) if ok else None,
            consecutive_failures=(
                0 if ok else (previous.consecutive_failures if previous
                              else 0) + 1),
            targets=list(results),
        )
        if ok:
            rec.last_online_at = now
        else:
            rec.last_offline_at = now
        self.health.save_network(rec)
        return self._describe(rec)

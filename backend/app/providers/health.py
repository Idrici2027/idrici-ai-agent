"""مراقبة صحة المزودين: توفر وأخطاء وحدود استخدام (B106 — الجزء 1).

خدمة مركزية واحدة `ProviderHealthMonitor` فوق سجل المزودين الموجود (B105):

1. **فحص مستقل لكل مزود مسجَّل** ديناميكياً (أي نوع محوّل، لا قائمة ثابتة).
   كل مزود يُفحص في مهمة منفصلة؛ فشل أحدها لا يمس البقية.
2. **فحص مجاني فقط**: يسأل المحوّل نفسه عن طلبه (`ProviderAdapter.health_probe`)
   وهو قراءة بيانات وصفية (قائمة النماذج). لا توليد نص ولا رموز ولا كلفة.
   مزود ناقص الإعداد (بلا مفتاح/عنوان) لا يُرسَل له أي طلب.
3. **تصنيف الأعطال**: `timeout` و`connection_error` و`service_down` و`auth_failed`
   و`rate_limited` و`quota_exhausted` و`network_down`. إن فشل الاتصال بمزود
   وكان الإنترنت نفسه مقطوعاً (`connectivity.py`) صُنّف `network_down` فلا يُلام
   المزود.
4. **حدود الاستخدام** عند توفرها في رؤوس الرد (`Retry-After` و`x-ratelimit-*`
   و`ratelimit-*`): الحدّ والمتبقي ومدة الإعادة. ما لا يرسله المزود لا يُخترع.
5. **حفظ** آخر حالة وتاريخ آخر فحص وآخر نجاح وآخر خطأ وعدّادات في `provider_health`،
   وإتاحتها للقراءة عبر `get()` و`snapshot()` و`availability()` لنظام التوجيه.

**ليس هنا**: اختيار مزود ولا انتقال احتياطي ولا إعادة محاولة (أجزاء B106 التالية).
هذه الخدمة تقرأ وتسجّل فقط ولا تغيّر إعدادات أي مزود.

**الأمان**: المفتاح يُقرأ من البيئة لحظة الفحص ويُرسَل في رأس الطلب فقط، ولا يُحفظ
ولا يُطبع. نص رد المزود لا يُخزَّن (تُستخرج منه رموز خطأ قصيرة من قائمة بيضاء
لغرض التصنيف). كل نص محفوظ أو مسجَّل يمرّ بـ `redact_text`.
"""
from __future__ import annotations

import asyncio
import json
import logging
import os
import re
import socket
import ssl
import time
from dataclasses import dataclass, field
from email.utils import parsedate_to_datetime
from typing import Any, Awaitable, Callable
from urllib.error import HTTPError, URLError
from urllib.request import HTTPRedirectHandler, Request, build_opener

from app.providers.base import (
    ProbeSpec,
    ProviderAdapter,
    ProviderConfig,
    ProviderNotFound,
)
from app.providers.connectivity import OFFLINE, ConnectivityMonitor
from app.providers.health_store import HealthRecord, HealthStore

logger = logging.getLogger("idrici.provider_health")

# ---------------------------------------------------------------- الحالات
AVAILABLE = "available"
RATE_LIMITED = "rate_limited"
QUOTA_EXHAUSTED = "quota_exhausted"
AUTH_FAILED = "auth_failed"
SERVICE_DOWN = "service_down"
TIMEOUT = "timeout"
CONNECTION_ERROR = "connection_error"
NETWORK_DOWN = "network_down"
NOT_CONFIGURED = "not_configured"
UNSUPPORTED_KIND = "unsupported_kind"
UNCHECKED = "unchecked"
CHECK_ERROR = "check_error"

# حالات تُعدّ إخفاقاً: تزيد العدّاد المتتالي وتحدّث «آخر خطأ».
FAILURE_STATUSES = frozenset({
    RATE_LIMITED, QUOTA_EXHAUSTED, AUTH_FAILED, SERVICE_DOWN, TIMEOUT,
    CONNECTION_ERROR, NETWORK_DOWN, CHECK_ERROR,
})
# حالات رفض صريح من المزود (حدّ أو حصة أو مصادقة).
REJECTION_STATUSES = frozenset({RATE_LIMITED, QUOTA_EXHAUSTED, AUTH_FAILED})
# حالات اتصال قد تعود لانقطاع الإنترنت لا للمزود.
_NETWORK_SUSPECT = frozenset({TIMEOUT, CONNECTION_ERROR})

# توفر مبسّط لنظام التوجيه.
A_AVAILABLE = "available"      # يستجيب
A_LIMITED = "limited"          # يستجيب لكنه رفض بسبب حدّ أو حصة
A_UNAVAILABLE = "unavailable"  # لا يصلح الآن
A_UNKNOWN = "unknown"          # لا معلومة موثوقة (لم يُفحص أو قديم)

_AVAILABILITY = {
    AVAILABLE: A_AVAILABLE,
    RATE_LIMITED: A_LIMITED,
    QUOTA_EXHAUSTED: A_LIMITED,
    AUTH_FAILED: A_UNAVAILABLE,
    SERVICE_DOWN: A_UNAVAILABLE,
    TIMEOUT: A_UNAVAILABLE,
    CONNECTION_ERROR: A_UNAVAILABLE,
    NETWORK_DOWN: A_UNAVAILABLE,
    NOT_CONFIGURED: A_UNAVAILABLE,
    UNSUPPORTED_KIND: A_UNAVAILABLE,
    UNCHECKED: A_UNKNOWN,
    CHECK_ERROR: A_UNKNOWN,
}

MESSAGES = {
    AVAILABLE: "المزود يستجيب",
    RATE_LIMITED: "رفض المزود الطلب لتجاوز حدّ الاستخدام",
    QUOTA_EXHAUSTED: "نفدت حصة الحساب أو رصيده لدى المزود",
    AUTH_FAILED: "رفض المزود المفتاح أو الصلاحية",
    SERVICE_DOWN: "خدمة المزود معطّلة أو غير جاهزة",
    TIMEOUT: "انتهت المهلة الزمنية دون ردّ من المزود",
    CONNECTION_ERROR: "تعذّر الاتصال بالمزود",
    NETWORK_DOWN: "لا يوجد اتصال بالإنترنت من الخادم",
    NOT_CONFIGURED: "إعداد المزود ناقص",
    UNSUPPORTED_KIND: "نوع محوّل هذا المزود غير مسجّل",
    CHECK_ERROR: "فشل داخلي أثناء الفحص",
}
_CONNECTION_DETAIL = {
    "dns": "فشل تحليل الاسم DNS",
    "refused": "رُفض الاتصال",
    "tls": "فشل اتصال TLS",
}

DEFAULT_TIMEOUT = 8.0
DEFAULT_MAX_AGE = 600.0
MIN_INTERVAL = 30.0
MAX_BODY_BYTES = 8192
MAX_RETRY_AFTER = 86400.0
# فحص الاتصال العام لا يُعاد إن كان أحدث من هذا (ثوانٍ).
NETWORK_RECHECK_AFTER = 10.0

INTERVAL_ENV = "IDRICI_HEALTH_INTERVAL"
TIMEOUT_ENV = "IDRICI_HEALTH_TIMEOUT"
MAX_AGE_ENV = "IDRICI_HEALTH_MAX_AGE"

# رموز الخطأ التي تُستخرج من جسم الرد لغرض التصنيف فقط (قائمة بيضاء قصيرة).
_QUOTA_CODES = frozenset({
    "insufficient_quota", "billing_not_active", "billing_hard_limit_reached",
    "quota_exceeded", "credit_balance_too_low", "payment_required",
})
_CODE_RE = re.compile(r"^[A-Za-z0-9_.\-]{1,60}$")

# ---------------------------------------------------------------- إخفاء الأسرار
_SECRET_PATTERNS = (
    re.compile(r"(?i)\bbearer\s+[A-Za-z0-9._~+/=\-]{6,}"),
    re.compile(r"(?i)\b(api[_-]?key|key|token|secret|authorization)"
               r"(\s*[=:]\s*)[^\s&,;\"']{4,}"),
    re.compile(r"\b(?:sk|gsk|pk|rk)[_-][A-Za-z0-9_\-]{8,}"),
    re.compile(r"\bAIza[A-Za-z0-9_\-]{10,}"),
)


def redact_text(text: str, secrets: tuple[str, ...] | list[str] = ()) -> str:
    """يخفي المفاتيح المعروفة بقيمتها وأنماط المفاتيح الشائعة من أي نص."""
    out = str(text)
    for secret in secrets:
        if secret and len(secret) >= 6:
            out = out.replace(secret, "***")
    for pattern in _SECRET_PATTERNS:
        out = pattern.sub(
            lambda m: (m.group(1) + m.group(2) + "***")
            if m.lastindex and m.lastindex >= 2 else "***", out)
    return out[:300]


# ---------------------------------------------------------------- رؤوس الحدود
_DURATION_RE = re.compile(r"(\d+(?:\.\d+)?)(ms|h|m|s)")


def parse_duration(text: str) -> float | None:
    """يحوّل `1h2m3.5s` و`250ms` و`60` إلى ثوانٍ؛ None إن لم يُفهم."""
    text = (text or "").strip().lower()
    if not text:
        return None
    try:
        return max(0.0, float(text))
    except ValueError:
        pass
    units = {"h": 3600.0, "m": 60.0, "s": 1.0, "ms": 0.001}
    total, consumed = 0.0, 0
    for match in _DURATION_RE.finditer(text):
        total += float(match.group(1)) * units[match.group(2)]
        consumed += len(match.group(0))
    return round(total, 3) if consumed == len(text) and consumed else None


def _parse_int(text: str | None) -> int | None:
    try:
        value = int(float((text or "").strip()))
    except ValueError:
        return None
    return value if value >= 0 else None


def parse_retry_after(value: str | None, now: float) -> float | None:
    """`Retry-After`: ثوانٍ أو تاريخ HTTP؛ يُقيَّد بيوم واحد."""
    if not value:
        return None
    seconds = parse_duration(value) if re.fullmatch(
        r"\s*\d+(?:\.\d+)?\s*", value) else None
    if seconds is None:
        try:
            seconds = parsedate_to_datetime(value.strip()).timestamp() - now
        except (TypeError, ValueError):
            return None
    return min(max(0.0, seconds), MAX_RETRY_AFTER)


def parse_rate_limit(headers: dict[str, str], now: float) -> dict[str, Any]:
    """يستخرج حدود الاستخدام من الرؤوس إن وُجدت؛ فارغ إن لم يرسل المزود شيئاً.

    الشكل: {"requests": {"limit", "remaining", "reset_seconds"},
    "tokens": {...}, "retry_after_seconds": ..., "observed_at": now}.
    """
    h = {k.lower(): v for k, v in headers.items()}
    out: dict[str, Any] = {}
    for scope in ("requests", "tokens"):
        entry: dict[str, Any] = {}
        for field_name, keys in (
            ("limit", (f"x-ratelimit-limit-{scope}",)
             + (("x-ratelimit-limit", "ratelimit-limit")
                if scope == "requests" else ())),
            ("remaining", (f"x-ratelimit-remaining-{scope}",)
             + (("x-ratelimit-remaining", "ratelimit-remaining")
                if scope == "requests" else ())),
        ):
            for key in keys:
                value = _parse_int(h.get(key))
                if value is not None:
                    entry[field_name] = value
                    break
        for key in (f"x-ratelimit-reset-{scope}",) + (
                ("x-ratelimit-reset", "ratelimit-reset")
                if scope == "requests" else ()):
            seconds = parse_duration(h.get(key, ""))
            if seconds is not None:
                entry["reset_seconds"] = seconds
                break
        if entry:
            out[scope] = entry
    retry = parse_retry_after(h.get("retry-after"), now)
    if retry is not None:
        out["retry_after_seconds"] = retry
    if out:
        out["observed_at"] = now
    return out


# ---------------------------------------------------------------- النقل
@dataclass
class ProbeResponse:
    status: int
    headers: dict[str, str] = field(default_factory=dict)
    body: bytes = b""


class ProbeTransportError(Exception):
    """فشل قبل أي رد HTTP؛ `kind`: timeout|dns|refused|tls|other."""

    def __init__(self, kind: str) -> None:
        super().__init__(kind)
        self.kind = kind


Transport = Callable[[ProbeSpec, float], Awaitable[ProbeResponse]]


class _NoRedirect(HTTPRedirectHandler):
    """لا يتبع التحويلات أبداً: كي لا تُرسَل رؤوس المصادقة إلى مضيف آخر."""

    def redirect_request(self, *args, **kwargs):  # noqa: D401
        return None


def _classify_exception(exc: BaseException) -> str:
    reason = exc.reason if isinstance(exc, URLError) else exc
    if isinstance(reason, (socket.timeout, TimeoutError)):
        return "timeout"
    if isinstance(reason, socket.gaierror):
        return "dns"
    if isinstance(reason, ConnectionRefusedError):
        return "refused"
    if isinstance(reason, ssl.SSLError):
        return "tls"
    return "other"


def _fetch_blocking(spec: ProbeSpec, timeout: float) -> ProbeResponse:
    if not spec.url.startswith(("https://", "http://")):
        raise ProbeTransportError("other")
    request = Request(spec.url, headers=dict(spec.headers),
                      method=spec.method)
    opener = build_opener(_NoRedirect)
    try:
        with opener.open(request, timeout=timeout) as response:
            return ProbeResponse(
                response.status,
                {k.lower(): v for k, v in response.headers.items()},
                response.read(MAX_BODY_BYTES))
    except HTTPError as exc:  # رد HTTP بحالة خطأ: مزود وصلنا إليه
        try:
            body = exc.read(MAX_BODY_BYTES)
        except Exception:  # noqa: BLE001
            body = b""
        headers = ({k.lower(): v for k, v in exc.headers.items()}
                   if exc.headers else {})
        return ProbeResponse(exc.code, headers, body)
    except (URLError, OSError) as exc:
        raise ProbeTransportError(_classify_exception(exc)) from None


async def default_transport(spec: ProbeSpec, timeout: float) -> ProbeResponse:
    """نقل HTTP القياسي (urllib في خيط)، بلا تحويلات وبمهلة صارمة."""
    try:
        return await asyncio.wait_for(
            asyncio.to_thread(_fetch_blocking, spec, timeout),
            timeout=timeout * 1.5 + 1)
    except asyncio.TimeoutError:
        raise ProbeTransportError("timeout") from None


# ---------------------------------------------------------------- التصنيف
@dataclass
class Outcome:
    """نتيجة فحص واحد قبل دمجها بالحالة المحفوظة."""

    status: str
    http_status: int | None = None
    latency_ms: float | None = None
    detail: str = ""           # تفصيل قصير (نوع فشل الاتصال)
    note: str = ""
    rate_limit: dict[str, Any] = field(default_factory=dict)
    retry_after: float | None = None


def _error_codes(body: bytes) -> set[str]:
    """رموز الخطأ القصيرة من جسم JSON (code/type/status) دون أي نص حر."""
    try:
        data = json.loads(body.decode("utf-8", errors="replace"))
    except ValueError:
        return set()
    found: set[str] = set()
    stack = [data]
    while stack:
        item = stack.pop()
        if isinstance(item, dict):
            for key in ("code", "type", "status"):
                value = item.get(key)
                if isinstance(value, str) and _CODE_RE.match(value):
                    found.add(value.lower())
            err = item.get("error")
            if isinstance(err, dict):
                stack.append(err)
    return found


def classify_http(status: int, headers: dict[str, str], body: bytes,
                  now: float) -> Outcome:
    """يصنّف رد HTTP بحالة المزود؛ يُستخدم للفحص وللأخطاء الفعلية معاً."""
    limits = parse_rate_limit(headers, now)
    retry = limits.get("retry_after_seconds")
    out = Outcome(AVAILABLE, http_status=status, rate_limit=limits,
                  retry_after=retry)
    if 200 <= status < 300:
        return out
    if 300 <= status < 400:
        out.note = "ردّ المزود بتحويل ولم يُتبَع (يكفي أنه يستجيب)"
        return out
    if status in (401, 403):
        out.status = AUTH_FAILED
    elif status == 402:
        out.status = QUOTA_EXHAUSTED
    elif status == 429:
        codes = _error_codes(body)
        out.status = (QUOTA_EXHAUSTED if codes & _QUOTA_CODES
                      else RATE_LIMITED)
    elif status == 408:
        out.status = TIMEOUT
    elif status >= 500:
        out.status = SERVICE_DOWN
    else:
        # 400/404/405...: الخادم يرد لكن نقطة الفحص غير مدعومة عنده.
        out.note = (f"المزود يستجيب لكن نقطة الفحص أعادت HTTP {status}؛ "
                    "لا يمكن التأكد من المفتاح")
    return out


def _message(outcome: Outcome) -> str:
    text = MESSAGES.get(outcome.status, outcome.status)
    if outcome.detail:
        text += f" ({_CONNECTION_DETAIL.get(outcome.detail, outcome.detail)})"
    if outcome.http_status and outcome.status != AVAILABLE:
        text += f" — HTTP {outcome.http_status}"
    return text


# ---------------------------------------------------------------- الخدمة
def _env_float(name: str, default: float, lo: float, hi: float) -> float:
    try:
        value = float(os.getenv(name, "") or default)
    except ValueError:
        value = default
    return max(lo, min(value, hi))


class ProviderHealthMonitor:
    """الخدمة المركزية لفحص المزودين وحفظ حالتهم وإتاحتها."""

    def __init__(self, registry, connectivity: ConnectivityMonitor | None = None,
                 *, transport: Transport | None = None,
                 timeout: float | None = None,
                 max_age: float | None = None,
                 clock: Callable[[], float] = time.time) -> None:
        self.registry = registry
        self.store = HealthStore(registry.settings.store)
        self.connectivity = connectivity or ConnectivityMonitor(
            registry.settings.store)
        self._transport = transport or default_transport
        self.timeout = (max(1.0, min(float(timeout), 60.0)) if timeout
                        else _env_float(TIMEOUT_ENV, DEFAULT_TIMEOUT, 1, 60))
        self.max_age = (float(max_age) if max_age
                        else _env_float(MAX_AGE_ENV, DEFAULT_MAX_AGE, 30,
                                        86400))
        self._clock = clock

    # ------------------------------------------------------------ السجل
    def _registered(self) -> list[tuple[ProviderConfig, ProviderAdapter | None]]:
        return self.registry.adapters()

    def _find(self, name: str) -> tuple[ProviderConfig, ProviderAdapter | None]:
        name = (name or "").strip().lower()
        for cfg, adapter in self._registered():
            if cfg.name == name:
                return cfg, adapter
        raise ProviderNotFound(f"مزود غير مسجّل: {name}")

    # ------------------------------------------------------------ الفحص الخام
    async def _probe(self, cfg: ProviderConfig,
                     adapter: ProviderAdapter | None) -> Outcome:
        """فحص مزود واحد دون أي أثر جانبي؛ لا يرفع استثناء أبداً."""
        secrets: tuple[str, ...] = ()
        try:
            if adapter is None:
                return Outcome(UNSUPPORTED_KIND,
                               note=f"النوع {cfg.kind} غير مسجّل")
            key = adapter.api_key()
            secrets = (key,) if key else ()
            if not adapter.is_configured():
                env = adapter.key_env_name()
                if adapter.requires_base_url and not cfg.base_url:
                    why = "base_url غير مضبوط"
                elif env:
                    why = f"متغير البيئة {env} غير مضبوط"
                else:
                    why = "الإعداد ناقص"
                return Outcome(NOT_CONFIGURED, note=why)
            if adapter.local_only:
                return Outcome(AVAILABLE, note="مزود محلي: لا اتصال شبكة")
            spec = adapter.health_probe()
            if spec is None:
                return Outcome(UNCHECKED,
                               note="لا نقطة فحص مجانية معروفة لهذا النوع")
            started = time.monotonic()
            try:
                response = await self._transport(spec, self.timeout)
            except ProbeTransportError as exc:
                if exc.kind == "timeout":
                    return Outcome(TIMEOUT)
                return Outcome(CONNECTION_ERROR, detail=exc.kind)
            outcome = classify_http(response.status, response.headers,
                                    response.body, self._clock())
            outcome.latency_ms = round(
                (time.monotonic() - started) * 1000, 1)
            return outcome
        except asyncio.CancelledError:
            raise
        except Exception as exc:  # noqa: BLE001 — الفحص لا يكسر غيره
            return Outcome(CHECK_ERROR, detail=redact_text(
                type(exc).__name__, secrets))

    async def _network_for(self, outcomes: list[Outcome]) -> dict[str, Any] | None:
        """فحص الاتصال العام إن اشتُبه به؛ يعيد استخدام فحص حديث."""
        if not any(o.status in _NETWORK_SUSPECT for o in outcomes):
            return None
        current = self.connectivity.current()
        checked = current.get("checked_at")
        if checked and self._clock() - checked < NETWORK_RECHECK_AFTER:
            return current
        return await self.connectivity.check()

    @staticmethod
    def _blame_network(outcome: Outcome, network: dict[str, Any] | None
                       ) -> Outcome:
        if (outcome.status in _NETWORK_SUSPECT and network
                and network.get("state") == OFFLINE):
            return Outcome(NETWORK_DOWN, detail=outcome.status)
        return outcome

    # ------------------------------------------------------------ الدمج والحفظ
    def _merge(self, name: str, outcome: Outcome, source: str) -> HealthRecord:
        now = self._clock()
        prev = self.store.get(name)
        rec = prev or HealthRecord(name=name, status=outcome.status,
                                   checked_at=now)
        rec.status = outcome.status
        rec.checked_at = now
        rec.http_status = outcome.http_status
        rec.latency_ms = outcome.latency_ms
        rec.source = source
        rec.note = redact_text(outcome.note)
        if source == "probe":
            rec.checks_total += 1
        if outcome.rate_limit:
            rec.rate_limit = outcome.rate_limit
        if outcome.status in FAILURE_STATUSES:
            rec.consecutive_failures += 1
            rec.failures_total += 1
            rec.last_error_at = now
            rec.last_error_kind = outcome.status
            rec.last_error = redact_text(_message(outcome))
            rec.retry_after_until = (now + outcome.retry_after
                                     if outcome.retry_after else None)
            if outcome.status in REJECTION_STATUSES:
                rec.rejections_total += 1
        elif outcome.status == AVAILABLE:
            rec.consecutive_failures = 0
            rec.last_ok_at = now
            rec.retry_after_until = None
        else:  # حالة إعداد/غير مفحوص: لا تُحسب إخفاقاً
            rec.retry_after_until = None
        self.store.save(rec)
        if outcome.status in FAILURE_STATUSES:
            logger.warning("provider health: %s -> %s", name, outcome.status)
        return rec

    # ------------------------------------------------------------ الفحص العام
    async def check(self, name: str) -> dict[str, Any]:
        """يفحص مزوداً واحداً ويحفظ حالته ويعيدها."""
        self.registry.ensure_seeded()
        cfg, adapter = self._find(name)
        outcome = await self._probe(cfg, adapter)
        network = await self._network_for([outcome])
        outcome = self._blame_network(outcome, network)
        self._merge(cfg.name, outcome, "probe")
        return self.get(cfg.name)

    async def check_all(self) -> dict[str, Any]:
        """يفحص كل المزودين المسجّلين بالتوازي وبصورة مستقلة، ويحفظ النتائج."""
        self.registry.ensure_seeded()
        items = self._registered()
        outcomes = await asyncio.gather(
            *(self._probe(cfg, adapter) for cfg, adapter in items))
        network = await self._network_for(list(outcomes))
        if network is None:
            # حالة الاتصال تُحدَّث دائماً في الفحص الشامل ليبقى سجلها طازجاً.
            network = await self.connectivity.check()
        for (cfg, _), outcome in zip(items, outcomes):
            self._merge(cfg.name, self._blame_network(outcome, network),
                        "probe")
        self.prune()
        return self.snapshot()

    def prune(self) -> int:
        """يحذف حالة مزودين لم يعودوا مسجّلين."""
        known = {cfg.name for cfg, _ in self._registered()}
        removed = 0
        for rec in self.store.list_all():
            if rec.name not in known and self.store.delete(rec.name):
                removed += 1
        return removed

    # ------------------------------------------------------------ أخطاء الطلبات الفعلية
    def record_call_failure(self, name: str, exc: BaseException
                            ) -> dict[str, Any] | None:
        """يسجّل فشل طلب توليد فعلي (رفض/حدّ/مهلة) من بيانات الاستثناء.

        يُستخدم من طبقة تستدعي `generate`؛ لا يرسل أي طلب. يعيد None إن لم
        يمكن تصنيف السبب (فلا يُخترع تشخيص).
        """
        try:
            cfg, adapter = self._find(name)
        except ProviderNotFound:
            return None
        now = self._clock()
        status = getattr(exc, "status_code", None)
        if isinstance(status, int):
            headers = getattr(exc, "rate_headers", None) or {}
            outcome = classify_http(status, headers, b"", now)
            if outcome.status == AVAILABLE:
                return None  # ليس فشلاً
        elif isinstance(exc, (asyncio.TimeoutError, TimeoutError,
                              socket.timeout)):
            outcome = Outcome(TIMEOUT)
        elif isinstance(exc, (URLError, OSError)):
            outcome = Outcome(CONNECTION_ERROR, detail=_classify_exception(exc))
        else:
            return None
        self._merge(cfg.name, outcome, "call")
        return self.get(cfg.name)

    def record_call_success(self, name: str) -> dict[str, Any] | None:
        """يسجّل نجاح طلب فعلي (يصفّر الإخفاق المتتالي)."""
        try:
            cfg, _ = self._find(name)
        except ProviderNotFound:
            return None
        self._merge(cfg.name, Outcome(AVAILABLE), "call")
        return self.get(cfg.name)

    # ------------------------------------------------------------ القراءة (للتوجيه)
    def _state(self, cfg: ProviderConfig, adapter: ProviderAdapter | None,
               rec: HealthRecord | None) -> dict[str, Any]:
        now = self._clock()
        base = {
            "name": cfg.name,
            "kind": cfg.kind,
            "label": (adapter.label if adapter else cfg.label) or cfg.name,
            "enabled": cfg.enabled,
            "is_default": cfg.is_default,
            "configured": adapter.is_configured() if adapter else False,
        }
        if rec is None:
            base.update({
                "status": UNCHECKED, "availability": A_UNKNOWN,
                "checked_at": None, "age_seconds": None, "stale": True,
                "last_ok_at": None, "last_error_at": None,
                "last_error_kind": "", "last_error": "",
                "http_status": None, "latency_ms": None,
                "consecutive_failures": 0, "checks_total": 0,
                "failures_total": 0, "rejections_total": 0,
                "rate_limit": {}, "retry_after_until": None,
                "retry_after_seconds": None, "note": "لم يُفحص بعد",
                "source": "",
            })
            return base
        age = max(0.0, now - rec.checked_at)
        stale = age > self.max_age
        availability = _AVAILABILITY.get(rec.status, A_UNKNOWN)
        if stale:
            availability = A_UNKNOWN  # لا يُوثَق بحالة قديمة
        elif (rec.status in (RATE_LIMITED, QUOTA_EXHAUSTED)
              and rec.retry_after_until and now >= rec.retry_after_until):
            availability = A_UNKNOWN  # انتهت مدة الانتظار: يحتاج فحصاً
        remaining = (max(0.0, rec.retry_after_until - now)
                     if rec.retry_after_until else None)
        base.update({
            "status": rec.status, "availability": availability,
            "checked_at": rec.checked_at, "age_seconds": round(age, 1),
            "stale": stale, "last_ok_at": rec.last_ok_at,
            "last_error_at": rec.last_error_at,
            "last_error_kind": rec.last_error_kind,
            "last_error": rec.last_error, "http_status": rec.http_status,
            "latency_ms": rec.latency_ms,
            "consecutive_failures": rec.consecutive_failures,
            "checks_total": rec.checks_total,
            "failures_total": rec.failures_total,
            "rejections_total": rec.rejections_total,
            "rate_limit": rec.rate_limit,
            "retry_after_until": rec.retry_after_until,
            "retry_after_seconds": (round(remaining, 1)
                                    if remaining is not None else None),
            "note": rec.note, "source": rec.source,
        })
        return base

    def get(self, name: str) -> dict[str, Any]:
        """آخر حالة محفوظة لمزود (بلا اتصال). ProviderNotFound إن لم يُسجَّل."""
        self.registry.ensure_seeded()
        cfg, adapter = self._find(name)
        return self._state(cfg, adapter, self.store.get(cfg.name))

    def availability(self, name: str) -> str:
        """`available|limited|unavailable|unknown` — قراءة سريعة للتوجيه."""
        return self.get(name)["availability"]

    def snapshot(self) -> dict[str, Any]:
        """حالة كل المزودين المسجّلين مع حالة الاتصال العامة (بلا اتصال)."""
        self.registry.ensure_seeded()
        records = {r.name: r for r in self.store.list_all()}
        return {
            "network": self.connectivity.current(),
            "providers": [self._state(cfg, adapter, records.get(cfg.name))
                          for cfg, adapter in self._registered()],
            "max_age_seconds": self.max_age,
        }

    # ------------------------------------------------------------ مراقبة دورية
    async def run_periodic(self, interval: float) -> None:
        """حلقة فحص دورية؛ تُلغى بإلغاء المهمة. لا تتوقف عند أي خطأ."""
        interval = max(MIN_INTERVAL, float(interval))
        while True:
            try:
                await self.check_all()
            except asyncio.CancelledError:
                raise
            except Exception as exc:  # noqa: BLE001
                logger.warning("provider health loop error: %s",
                               type(exc).__name__)
            await asyncio.sleep(interval)


def configured_interval() -> float:
    """الفترة الدورية من `IDRICI_HEALTH_INTERVAL` (ثوانٍ)؛ 0 = معطَّلة."""
    try:
        value = float(os.getenv(INTERVAL_ENV, "") or 0)
    except ValueError:
        return 0.0
    return 0.0 if value <= 0 else max(MIN_INTERVAL, value)

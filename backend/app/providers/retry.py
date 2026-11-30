"""إعادة المحاولة الآمنة بعد فشل المزود (B110).

سؤال هذه الوحدة: بعد أن فشل طلب على مزود، **هل يجوز إعادته؟ وكم مرة؟ وعلى أي
مزود؟ وماذا نُسجّل؟** تبني على B108 (اكتشاف الفشل وتصنيفه) وB109 (اختيار البديل)
دون منطق موازٍ: التنفيذ عبر `ProviderRouter.execute` والبديل عبر `fallback_for`.

**١) الحدّ الأقصى للمحاولات** (`RetryPolicy.max_retries`، الافتراضي 2، من 0 إلى 10؛
`0` يعطّل الإعادة). يشمل الحدّ المحاولات عبر إعادة تقديم المعرّف نفسه، فلا تتحول
إعادة التقديم إلى حلقة بلا نهاية. تُضبط من المتغيرات `IDRICI_RETRY_MAX_RETRIES`
و`IDRICI_RETRY_DEADLINE_SECONDS` و`IDRICI_RETRY_ATTEMPT_TIMEOUT_SECONDS`
و`IDRICI_RETRY_BACKOFF_SECONDS` و`IDRICI_RETRY_MAX_WAIT_SECONDS`، أو بتمرير
`RetryPolicy` صراحةً. قيمة غير صالحة تُهمَل وتبقى القيمة الافتراضية (لا يتعطل الخادم).

**٢) معرّف فريد للطلب** (`request_id`): كل طلب منطقي له معرّف واحد يُعاد استعماله
عند إعادة تقديمه. السجل `RetryLedger` يمنع التكرار:

- معرّف نجح من قبل ← يُعاد الردّ المحفوظ **دون أي طلب** (`deduplicated`).
- معرّف قيد التنفيذ ← يُرفض التقديم الثاني (`duplicate_in_flight`).
- معرّف فشل ← لا يُعاد إلا وفق صنف الأمان في (٤).

**٣) أخطاء لا تُعاد أبداً:** طلب غير صالح (400 و404 و409 و413 و422 وسائر 4xx) ورفض
الصلاحيات (401 و403 و407) وحالات 5xx غير العابرة (مثل 501) وأي خطأ غير مصنَّف
(كإعداد ناقص). تتوقف المحاولات فوراً **ولا يُجرَّب مزود آخر** (الخطأ في الطلب أو في
صلاحية المستخدم لا في المزود). القابل للإعادة: المهلة والاتصال و429 و408 و425
وأخطاء الخادم العابرة (500 و502 و503 و504 و520–524 و529) وردّ API بلا رمز حالة.
المزود الذي أجاب 402 (حصة منتهية) يُنتقل عنه ولا يُعاد عليه.

**٤) صنف أمان العملية** (`safety`) — يحدّد هل يُعاد طلب قد يكون نُفِّذ:

| الصنف          | القاعدة                                                                   |
|----------------|---------------------------------------------------------------------------|
| `read_only`    | توليد نص بلا أثر جانبي (الافتراضي): الإعادة لا تُكرّر أثراً.                |
| `side_effect`  | قد ينتج أثراً: لا تُعاد بعد فشل «قد يكون نُفِّذ» (مهلة، انقطاع بعد الإرسال،  |
|                | 5xx) إلا بعد **التحقق** عبر `verifier`: نُفِّذ ← يُعاد الناتج المُتحقَّق منه  |
|                | ولا يُرسَل شيء، لم يُنفَّذ ← يُعاد، غير معروف أو بلا محقِّق ← تتوقف          |
|                | (`outcome_unverified`). فشل «لم يُنفَّذ قطعاً» (429 و408 و425 ورفض الاتصال  |
|                | وDNS وفشل شهادة TLS) يُعاد دون تحقق.                                       |
| `sensitive`    | **لا تُعاد تلقائياً أبداً**: محاولة واحدة، وعند الفشل `manual_retry_required` |
|                | ولا بديل. الإعادة اليدوية تحتاج `approved=True` وتمنح محاولة واحدة فقط.     |

**٥) حدود الاستخدام والمهل:** المهلة الكلية `deadline_seconds` (الافتراضي 90 ثانية)
تشمل الانتظار؛ ومهلة المحاولة الواحدة اختيارية. عند 429 يُسجَّل في `RateLimitGate`
موعد عدم الاستخدام قبله (`Retry-After` إن أرسله المزود): لا يُطلب المزود قبله
(للطلبات التالية أيضاً)، ويُنتقل إلى بديل إن وُجد، وإلا يُنتظر بشرط ألا يتجاوز
`max_wait_seconds` ولا المهلة الكلية، وإلا يتوقف الطلب (`rate_limited_wait_too_long`).
بين المحاولات على المزود نفسه تراجع أُسّي (`backoff`) مع تشتيت عشوائي صغير.

**٦) السجل والحالة لمحرك المهام:** كل محاولة تُسجَّل (رقمها، المزود، النتيجة، الفئة،
رمز HTTP، المدة، الانتظار قبلها، والقرار التالي وسببه) في `RetryLedger` بحسب
`request_id` و`task_id` اختيارياً. `status(request_id)` و`for_task(task_id)` و`recent()`
تعيد وصفاً آمناً (بلا ردّ المزود ولا نص خطأ ولا مفتاح). السجل **في الذاكرة** كسجل
B108: يضيع بإعادة تشغيل الخادم، فلا يمنع تكراراً عبر إعادة تشغيل.

**ليس هنا:** توصيل `execute_with_retry` بمسار `/chat` وحلقة الوكيل (مواضع الاستدعاء
ما زالت تستعمل `tracked_generate`)، ولا إعادة تنفيذ أدوات الوكيل (هذه الوحدة تعيد
طلبات المزود فقط)، ولا عمل دون إنترنت.
"""
from __future__ import annotations

import asyncio
import dataclasses
import inspect
import logging
import os
import random
import re
import socket
import ssl
import threading
import time
import uuid
from collections import OrderedDict
from dataclasses import dataclass, field
from typing import Any, Awaitable, Callable

from app.providers.base import ProviderError
from app.providers.call_outcome import (
    FAIL_API_ERROR,
    FAIL_CONNECTION,
    FAIL_RATE_LIMIT,
    FAIL_TIMEOUT,
    FAILURE_MESSAGES,
    STATUS_FAILED,
    CallOutcome,
)

logger = logging.getLogger("idrici.provider_retry")

# ---------------------------------------------------------------- صنف الأمان
SAFETY_READ_ONLY = "read_only"
SAFETY_SIDE_EFFECT = "side_effect"
SAFETY_SENSITIVE = "sensitive"
SAFETY_LEVELS = (SAFETY_READ_ONLY, SAFETY_SIDE_EFFECT, SAFETY_SENSITIVE)
_SAFETY_RANK = {name: i for i, name in enumerate(SAFETY_LEVELS)}

# ---------------------------------------------------------------- يقين التنفيذ
CERT_NOT_EXECUTED = "not_executed"    # المزود لم ينفّذ الطلب قطعاً
CERT_MAYBE_EXECUTED = "maybe_executed"  # قد يكون نُفِّذ (نتيجته مجهولة)

# ---------------------------------------------------------------- حالة الطلب
STATE_IN_FLIGHT = "in_flight"
STATE_SUCCEEDED = "succeeded"
STATE_FAILED = "failed"

# ---------------------------------------------------------------- حالة النتيجة
RESULT_SUCCESS = "success"
RESULT_FAILED = "failed"
RESULT_REFUSED = "refused"   # لم يُرسَل أي طلب

# ---------------------------------------------------------------- القرارات
ACT_SUCCESS = "success"
ACT_RETRY_SAME = "retry_same_provider"
ACT_FALLBACK = "switch_provider"
ACT_STOP = "stop"
ACT_VERIFIED = "verified_executed"

# ---------------------------------------------------------------- رموز الأسباب
# أخطاء غير قابلة للإعادة:
C_INVALID_REQUEST = "invalid_request"
C_PERMISSION_DENIED = "permission_denied"
C_UNSUPPORTED_STATUS = "unsupported_status"
C_UNCLASSIFIED = "unclassified_error"
# أخطاء قابلة للإعادة:
C_RATE_LIMITED = "rate_limited"
C_QUOTA_EXHAUSTED = "quota_exhausted"
C_TIMEOUT = "timeout"
C_CONNECTION = "connection_failed"
C_SERVER_ERROR = "server_error"
C_TOO_EARLY = "too_early"
C_BAD_RESPONSE = "empty_or_malformed_response"
# أسباب التوقف:
S_RETRIES_EXHAUSTED = "retries_exhausted"
S_DEADLINE = "deadline_exceeded"
S_WAIT_TOO_LONG = "rate_limited_wait_too_long"
S_MANUAL = "manual_retry_required"
S_UNVERIFIED = "outcome_unverified"
S_CANCELLED = "cancelled"
# أسباب رفض التقديم (لم يُرسَل شيء):
D_IN_FLIGHT = "duplicate_in_flight"
D_APPROVAL = "manual_approval_required"
D_EXHAUSTED = "attempts_exhausted"
D_CACHED = "already_succeeded"

REASON_MESSAGES = {
    C_INVALID_REQUEST: "الطلب غير صالح؛ لا فائدة من إعادته",
    C_PERMISSION_DENIED: "رفض المزود الصلاحيات؛ لا تُعاد المحاولة",
    C_UNSUPPORTED_STATUS: "ردّ المزود بحالة خادم غير عابرة؛ لا تُعاد المحاولة",
    C_UNCLASSIFIED: "خطأ غير مصنَّف (إعداد ناقص مثلاً)؛ لا تُعاد المحاولة",
    C_RATE_LIMITED: "حدّ استخدام مؤقت لدى المزود",
    C_QUOTA_EXHAUSTED: "حصة المزود منتهية؛ يُنتقل عنه ولا يُعاد عليه",
    C_TIMEOUT: "انتهت المهلة الزمنية",
    C_CONNECTION: "تعذّر الاتصال بالمزود",
    C_SERVER_ERROR: "خلل عابر في خادم المزود",
    C_TOO_EARLY: "رفض المزود الطلب لأنه مبكر؛ تُعاد المحاولة لاحقاً",
    C_BAD_RESPONSE: "ردّ المزود فارغاً أو غير مفهوم",
    S_RETRIES_EXHAUSTED: "استُنفد الحدّ الأقصى لمحاولات الطلب",
    S_DEADLINE: "انتهت المهلة الكلية للطلب",
    S_WAIT_TOO_LONG: "انتظار حدّ الاستخدام أطول من المسموح",
    S_MANUAL: "عملية حساسة: لا تُعاد تلقائياً؛ تحتاج موافقة صريحة",
    S_UNVERIFIED: "قد يكون الطلب نُفِّذ ولم تتأكد نتيجته؛ لم يُكرَّر",
    S_CANCELLED: "أُلغي التنفيذ قبل اكتمال الطلب",
    D_IN_FLIGHT: "الطلب بالمعرّف نفسه قيد التنفيذ؛ لم يُرسَل شيء",
    D_APPROVAL: "عملية حساسة سبق فشلها: الإعادة تحتاج موافقة صريحة",
    D_EXHAUSTED: "استُنفد الحدّ الأقصى لمحاولات هذا المعرّف",
    D_CACHED: "الطلب نجح من قبل؛ أُعيد الردّ المحفوظ دون إرسال",
}

# ---------------------------------------------------------------- حالات HTTP
_PERMISSION_STATUSES = frozenset({401, 403, 407})
_RETRYABLE_4XX = frozenset({408, 425, 429})
_NOT_EXECUTED_STATUSES = frozenset({408, 425, 429})
_RETRYABLE_5XX = frozenset({500, 502, 503, 504, 520, 521, 522, 523, 524, 529})

# ---------------------------------------------------------------- الافتراضيات
DEFAULT_MAX_RETRIES = 2
MAX_RETRIES_LIMIT = 10
DEFAULT_DEADLINE_SECONDS = 90.0
DEFAULT_BACKOFF_SECONDS = 0.5
DEFAULT_BACKOFF_MAX_SECONDS = 8.0
DEFAULT_MAX_WAIT_SECONDS = 30.0
DEFAULT_JITTER = 0.2
# مدة عدم الاستخدام حين لا يذكر المزود `Retry-After`.
RATE_LIMIT_COOLDOWN_SECONDS = 5.0
QUOTA_COOLDOWN_SECONDS = 300.0
# حجم السجل ومدة بقاء المنتهي منه في الذاكرة.
MAX_LEDGER_ENTRIES = 500
LEDGER_TTL_SECONDS = 3600.0

REQUEST_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:-]{7,79}$")


def new_request_id() -> str:
    """معرّف طلب فريد جديد."""
    return "req-" + uuid.uuid4().hex


def validate_request_id(request_id: str) -> str:
    if not isinstance(request_id, str) or not REQUEST_ID_RE.match(request_id):
        raise ValueError(
            "request_id: من 8 إلى 80 حرفاً (حروف وأرقام و . _ : -) ويبدأ بحرف أو رقم")
    return request_id


# ================================================================ السياسة
def _env_number(env: dict, name: str, default: float, lo: float, hi: float,
                cast=float):
    """قيمة رقمية من البيئة؛ غير الصالحة أو الخارجة عن المدى تعود للافتراضية."""
    raw = env.get(name)
    if raw is None or str(raw).strip() == "":
        return default
    try:
        value = cast(str(raw).strip())
    except (TypeError, ValueError):
        return default
    if value != value or not (lo <= value <= hi):  # NaN أو خارج المدى
        return default
    return value


@dataclass(frozen=True)
class RetryPolicy:
    """حدود إعادة المحاولة. `max_retries` عدد الإعادات بعد المحاولة الأولى."""

    max_retries: int = DEFAULT_MAX_RETRIES
    deadline_seconds: float = DEFAULT_DEADLINE_SECONDS
    attempt_timeout_seconds: float | None = None
    backoff_base_seconds: float = DEFAULT_BACKOFF_SECONDS
    backoff_max_seconds: float = DEFAULT_BACKOFF_MAX_SECONDS
    max_wait_seconds: float = DEFAULT_MAX_WAIT_SECONDS
    jitter: float = DEFAULT_JITTER

    def __post_init__(self) -> None:
        if isinstance(self.max_retries, bool) or not isinstance(
                self.max_retries, int) or not (
                0 <= self.max_retries <= MAX_RETRIES_LIMIT):
            raise ValueError(
                f"max_retries: عدد صحيح من 0 إلى {MAX_RETRIES_LIMIT}")
        if not 0 < self.deadline_seconds <= 600:
            raise ValueError("deadline_seconds: من أكبر من 0 إلى 600")
        if self.attempt_timeout_seconds is not None and not (
                0 < self.attempt_timeout_seconds <= 600):
            raise ValueError("attempt_timeout_seconds: من أكبر من 0 إلى 600")
        if not 0 <= self.backoff_base_seconds <= 30:
            raise ValueError("backoff_base_seconds: من 0 إلى 30")
        if not self.backoff_base_seconds <= self.backoff_max_seconds <= 120:
            raise ValueError("backoff_max_seconds: من الأساس إلى 120")
        if not 0 <= self.max_wait_seconds <= 300:
            raise ValueError("max_wait_seconds: من 0 إلى 300")
        if not 0 <= self.jitter <= 1:
            raise ValueError("jitter: من 0 إلى 1")

    @property
    def max_attempts(self) -> int:
        """كل المحاولات المسموحة للمعرّف الواحد (الأولى + الإعادات)."""
        return self.max_retries + 1

    @classmethod
    def from_env(cls, environ: dict | None = None) -> "RetryPolicy":
        env = os.environ if environ is None else environ
        attempt = _env_number(env, "IDRICI_RETRY_ATTEMPT_TIMEOUT_SECONDS",
                              0.0, 0.001, 600.0)
        base = _env_number(env, "IDRICI_RETRY_BACKOFF_SECONDS",
                           DEFAULT_BACKOFF_SECONDS, 0.0, 30.0)
        return cls(
            max_retries=_env_number(env, "IDRICI_RETRY_MAX_RETRIES",
                                    DEFAULT_MAX_RETRIES, 0, MAX_RETRIES_LIMIT,
                                    cast=int),
            deadline_seconds=_env_number(
                env, "IDRICI_RETRY_DEADLINE_SECONDS",
                DEFAULT_DEADLINE_SECONDS, 0.001, 600.0),
            attempt_timeout_seconds=attempt or None,
            backoff_base_seconds=base,
            backoff_max_seconds=max(DEFAULT_BACKOFF_MAX_SECONDS, base),
            max_wait_seconds=_env_number(
                env, "IDRICI_RETRY_MAX_WAIT_SECONDS",
                DEFAULT_MAX_WAIT_SECONDS, 0.0, 300.0),
        )

    def backoff(self, retry_number: int, rng: Callable[[], float]) -> float:
        """التراجع قبل الإعادة رقم `retry_number` (تبدأ من 1)."""
        raw = self.backoff_base_seconds * (2 ** max(0, retry_number - 1))
        raw = min(raw, self.backoff_max_seconds)
        return max(0.0, raw * (1 + self.jitter * (2 * rng() - 1)))

    def to_dict(self) -> dict[str, Any]:
        return dataclasses.asdict(self) | {"max_attempts": self.max_attempts}


# ================================================================ تصنيف القابلية للإعادة
@dataclass(frozen=True)
class RetryClass:
    """هل يجوز إعادة هذا الفشل؟ وهل المزود قد نفّذ الطلب؟"""

    retryable: bool
    code: str
    certainty: str
    same_provider: bool = True   # هل تجوز الإعادة على المزود نفسه؟


def _exception_chain(exc: BaseException | None) -> list[BaseException]:
    out: list[BaseException] = []
    seen: set[int] = set()
    stack = [exc]
    while stack and len(out) < 12:
        item = stack.pop()
        if not isinstance(item, BaseException) or id(item) in seen:
            continue
        seen.add(id(item))
        out.append(item)
        stack.extend([item.__cause__, item.__context__,
                      getattr(item, "reason", None)])  # URLError.reason
    return out


def _never_sent(exc: BaseException | None) -> bool:
    """فشل قبل أن يصل أي بايت من الطلب: DNS أو رفض اتصال أو فشل شهادة TLS."""
    return any(isinstance(item, (ConnectionRefusedError, socket.gaierror,
                                 ssl.SSLCertVerificationError))
               for item in _exception_chain(exc))


def classify_retry(outcome: CallOutcome) -> RetryClass:
    """يصنّف نتيجة فاشلة: قابلة للإعادة أم لا، وهل قد يكون الطلب نُفِّذ.

    يعتمد على الفئة (B108) ورمز الحالة ونوع الاستثناء فقط، لا على نص أي رسالة.
    """
    kind, status = outcome.failure_kind, outcome.http_status

    if kind == FAIL_RATE_LIMIT:
        if status == 402:
            return RetryClass(True, C_QUOTA_EXHAUSTED, CERT_NOT_EXECUTED,
                              same_provider=False)
        return RetryClass(True, C_RATE_LIMITED, CERT_NOT_EXECUTED)

    if kind == FAIL_TIMEOUT:
        cert = (CERT_NOT_EXECUTED if status in _NOT_EXECUTED_STATUSES
                else CERT_MAYBE_EXECUTED)
        return RetryClass(True, C_TIMEOUT, cert)

    if kind == FAIL_CONNECTION:
        cert = (CERT_NOT_EXECUTED if _never_sent(outcome.exception)
                else CERT_MAYBE_EXECUTED)
        return RetryClass(True, C_CONNECTION, cert)

    if kind == FAIL_API_ERROR:
        if status is None:
            return RetryClass(True, C_BAD_RESPONSE, CERT_MAYBE_EXECUTED)
        if status in _PERMISSION_STATUSES:
            return RetryClass(False, C_PERMISSION_DENIED, CERT_NOT_EXECUTED)
        if status in _RETRYABLE_4XX:
            return RetryClass(True, C_TOO_EARLY, CERT_NOT_EXECUTED)
        if 400 <= status < 500:
            return RetryClass(False, C_INVALID_REQUEST, CERT_NOT_EXECUTED)
        if status in _RETRYABLE_5XX:
            return RetryClass(True, C_SERVER_ERROR, CERT_MAYBE_EXECUTED)
        return RetryClass(False, C_UNSUPPORTED_STATUS, CERT_MAYBE_EXECUTED)

    return RetryClass(False, C_UNCLASSIFIED, CERT_MAYBE_EXECUTED)


# ================================================================ التحقق
VERIFY_EXECUTED = "executed"
VERIFY_NOT_EXECUTED = "not_executed"
VERIFY_UNKNOWN = "unknown"


@dataclass
class VerifyResult:
    """جواب المحقِّق: هل نُفِّذ الطلب فعلاً؟ و`result` ناتجه إن نُفِّذ."""

    status: str
    result: Any = field(default=None, repr=False)


Verifier = Callable[[str], "VerifyResult | Awaitable[VerifyResult]"]


# ================================================================ السجل
@dataclass
class AttemptRecord:
    """محاولة واحدة: ما حدث وما قُرّر بعدها. بلا نص مزود ولا مفتاح."""

    number: int
    provider: str
    status: str                       # success | failed
    started_at: float = 0.0
    duration_ms: float = 0.0
    failure_kind: str = ""
    http_status: int | None = None
    retry_after_seconds: float | None = None
    error_type: str = ""
    certainty: str = ""
    wait_before_seconds: float = 0.0
    decision: str = ""
    decision_code: str = ""

    def to_dict(self) -> dict[str, Any]:
        return {
            "number": self.number, "provider": self.provider,
            "status": self.status, "started_at": self.started_at,
            "duration_ms": self.duration_ms,
            "failure_kind": self.failure_kind, "http_status": self.http_status,
            "retry_after_seconds": self.retry_after_seconds,
            "error_type": self.error_type, "certainty": self.certainty,
            "wait_before_seconds": self.wait_before_seconds,
            "decision": self.decision, "decision_code": self.decision_code,
            "decision_message": REASON_MESSAGES.get(self.decision_code, ""),
        }


@dataclass
class RequestRecord:
    request_id: str
    task_id: str | None
    safety: str
    state: str = STATE_IN_FLIGHT
    created: float = 0.0
    updated: float = 0.0
    attempts: list[AttemptRecord] = field(default_factory=list)
    approvals: int = 0
    stop_code: str = ""
    certainty: str = ""
    provider: str = ""
    verified: bool = False
    # ردّ ناجح محفوظ لمنع التكرار؛ لا يدخل `to_dict` أبداً.
    result: Any = field(default=None, repr=False)

    def to_dict(self) -> dict[str, Any]:
        return {
            "request_id": self.request_id, "task_id": self.task_id,
            "safety": self.safety, "state": self.state,
            "provider": self.provider, "attempt_count": len(self.attempts),
            "retries": max(0, len(self.attempts) - 1),
            "approvals": self.approvals, "stop_code": self.stop_code,
            "stop_message": REASON_MESSAGES.get(self.stop_code, ""),
            "certainty": self.certainty, "verified": self.verified,
            "manual_retry_required": (
                self.state == STATE_FAILED and self.safety == SAFETY_SENSITIVE
                and self.stop_code == S_MANUAL),
            "created": self.created, "updated": self.updated,
            "attempts": [a.to_dict() for a in self.attempts],
        }


BEGIN_START = "start"
BEGIN_CACHED = "cached"
BEGIN_IN_FLIGHT = "in_flight"
BEGIN_NEEDS_APPROVAL = "needs_approval"
BEGIN_NEEDS_VERIFICATION = "needs_verification"
BEGIN_EXHAUSTED = "exhausted"


@dataclass
class BeginDecision:
    verdict: str
    record: RequestRecord


class RetryLedger:
    """سجل طلبات في الذاكرة، آمن للخيوط ومحدود الحجم والمدة.

    هو مرجع منع التكرار وحالة الطلبات لمحرك المهام. المنتهي منه يُزال بعد
    `ttl` أو عند تجاوز `max_entries`؛ وما زال قيد التنفيذ لا يُزال أبداً.
    """

    def __init__(self, max_entries: int = MAX_LEDGER_ENTRIES,
                 ttl: float = LEDGER_TTL_SECONDS,
                 clock: Callable[[], float] = time.time) -> None:
        self._lock = threading.Lock()
        self._records: "OrderedDict[str, RequestRecord]" = OrderedDict()
        self._max = max(1, max_entries)
        self._ttl = ttl
        self._clock = clock

    # ---- بدء الطلب (ذرّي)
    def begin(self, request_id: str, *, task_id: str | None, safety: str,
              max_attempts: int, approved: bool = False) -> BeginDecision:
        with self._lock:
            now = self._clock()
            self._evict_locked(now)
            rec = self._records.get(request_id)
            if rec is None:
                rec = RequestRecord(request_id, task_id, safety,
                                    created=now, updated=now)
                self._records[request_id] = rec
                return BeginDecision(BEGIN_START, rec)

            if _SAFETY_RANK[safety] > _SAFETY_RANK[rec.safety]:
                rec.safety = safety   # الأشدّ يغلب دائماً
            if task_id and not rec.task_id:
                rec.task_id = task_id
            if rec.state == STATE_IN_FLIGHT:
                return BeginDecision(BEGIN_IN_FLIGHT, rec)
            if rec.state == STATE_SUCCEEDED:
                return BeginDecision(BEGIN_CACHED, rec)

            # فشل سابق: هل تجوز محاولة جديدة؟
            if len(rec.attempts) >= max_attempts:
                return BeginDecision(BEGIN_EXHAUSTED, rec)
            if rec.safety == SAFETY_SENSITIVE:
                if not approved:
                    return BeginDecision(BEGIN_NEEDS_APPROVAL, rec)
                rec.approvals += 1
            rec.state = STATE_IN_FLIGHT
            rec.updated = now
            if (rec.safety == SAFETY_SIDE_EFFECT
                    and rec.certainty == CERT_MAYBE_EXECUTED):
                return BeginDecision(BEGIN_NEEDS_VERIFICATION, rec)
            return BeginDecision(BEGIN_START, rec)

    # ---- التسجيل
    def add_attempt(self, request_id: str, attempt: AttemptRecord) -> None:
        with self._lock:
            rec = self._records[request_id]
            rec.attempts.append(attempt)
            rec.provider = attempt.provider
            rec.updated = self._clock()

    def attempt_count(self, request_id: str) -> int:
        with self._lock:
            rec = self._records.get(request_id)
            return len(rec.attempts) if rec else 0

    def annotate_last(self, request_id: str, decision: str, code: str) -> None:
        with self._lock:
            rec = self._records.get(request_id)
            if rec and rec.attempts:
                rec.attempts[-1].decision = decision
                rec.attempts[-1].decision_code = code

    def succeed(self, request_id: str, result: Any, provider: str, *,
                verified: bool = False) -> None:
        with self._lock:
            rec = self._records[request_id]
            rec.state, rec.result, rec.verified = STATE_SUCCEEDED, result, verified
            rec.stop_code, rec.certainty = "", ""
            rec.provider = provider or rec.provider
            rec.updated = self._clock()

    def fail(self, request_id: str, stop_code: str, certainty: str) -> None:
        with self._lock:
            rec = self._records[request_id]
            rec.state, rec.stop_code = STATE_FAILED, stop_code
            rec.certainty = certainty or CERT_MAYBE_EXECUTED
            rec.updated = self._clock()

    # ---- القراءة (أوصاف آمنة)
    def status(self, request_id: str) -> dict[str, Any] | None:
        with self._lock:
            rec = self._records.get(request_id)
            return rec.to_dict() if rec else None

    def for_task(self, task_id: str) -> list[dict[str, Any]]:
        with self._lock:
            return [r.to_dict() for r in self._records.values()
                    if r.task_id == task_id]

    def recent(self, limit: int = 20) -> list[dict[str, Any]]:
        """الأحدث تحديثاً أولاً."""
        with self._lock:
            items = sorted(self._records.values(), key=lambda r: r.updated,
                           reverse=True)
            return [r.to_dict() for r in items[:max(0, limit)]]

    def cached_result(self, request_id: str) -> Any:
        with self._lock:
            rec = self._records.get(request_id)
            return rec.result if rec else None

    def clear(self) -> None:
        with self._lock:
            self._records.clear()

    def _evict_locked(self, now: float) -> None:
        for key in [k for k, r in self._records.items()
                    if r.state != STATE_IN_FLIGHT
                    and now - r.updated > self._ttl]:
            del self._records[key]
        if len(self._records) > self._max:
            done = sorted((r for r in self._records.values()
                           if r.state != STATE_IN_FLIGHT),
                          key=lambda r: r.updated)
            for rec in done[:len(self._records) - self._max]:
                del self._records[rec.request_id]


class RateLimitGate:
    """مواعيد «لا يُطلب هذا المزود قبلها» بعد 429 أو 402. آمن للخيوط."""

    def __init__(self, clock: Callable[[], float] = time.monotonic) -> None:
        self._lock = threading.Lock()
        self._until: dict[str, float] = {}
        self._clock = clock

    def block(self, provider: str, seconds: float) -> None:
        with self._lock:
            until = self._clock() + max(0.0, seconds)
            self._until[provider] = max(self._until.get(provider, 0.0), until)

    def remaining(self, provider: str) -> float:
        with self._lock:
            left = self._until.get(provider, 0.0) - self._clock()
            if left <= 0:
                self._until.pop(provider, None)
                return 0.0
            return left

    def blocked(self) -> set[str]:
        with self._lock:
            now = self._clock()
            for name in [n for n, t in self._until.items() if t <= now]:
                del self._until[name]
            return set(self._until)

    def clear(self) -> None:
        with self._lock:
            self._until.clear()


# سجل وبوابة العملية الافتراضيان: يتشاركهما كل محرك ما لم يُمرَّر غيرهما.
DEFAULT_RETRY_LEDGER = RetryLedger()
DEFAULT_RATE_GATE = RateLimitGate()


# ================================================================ النتيجة
class RetryFailure(ProviderError):
    """فشل الطلب بعد المحاولات (أو رُفض تقديمه) ولا استثناء أصلي لرفعه."""


@dataclass
class RetryResult:
    """نهاية الطلب: نجاح أو فشل أو رفض، مع كل محاولاته. `to_dict` آمن."""

    request_id: str
    status: str
    safety: str = SAFETY_READ_ONLY
    task_id: str | None = None
    provider: str = ""
    stop_code: str = ""
    message: str = ""
    attempts: list[dict[str, Any]] = field(default_factory=list)
    deduplicated: bool = False
    verified: bool = False
    manual_retry_required: bool = False
    certainty: str = ""
    elapsed_seconds: float = 0.0
    # للمستدعي فقط: لا تدخل `to_dict`.
    result: Any = field(default=None, repr=False)
    last_outcome: CallOutcome | None = field(default=None, repr=False)

    @property
    def ok(self) -> bool:
        return self.status == RESULT_SUCCESS

    @property
    def retries(self) -> int:
        return max(0, len(self.attempts) - 1)

    def unwrap(self) -> Any:
        """يعيد الردّ عند النجاح، وإلا يرفع الاستثناء الأصلي لآخر محاولة
        (كـ `tracked_generate`) أو `RetryFailure` إن لم يوجد."""
        if self.ok:
            return self.result
        exc = self.last_outcome.exception if self.last_outcome else None
        if exc is not None:
            raise exc
        raise RetryFailure(self.message or REASON_MESSAGES.get(
            self.stop_code, self.stop_code))

    def to_dict(self) -> dict[str, Any]:
        return {
            "request_id": self.request_id, "status": self.status,
            "ok": self.ok, "safety": self.safety, "task_id": self.task_id,
            "provider": self.provider, "stop_code": self.stop_code,
            "message": self.message, "attempt_count": len(self.attempts),
            "retries": self.retries, "attempts": list(self.attempts),
            "deduplicated": self.deduplicated, "verified": self.verified,
            "manual_retry_required": self.manual_retry_required,
            "certainty": self.certainty,
            "elapsed_seconds": round(self.elapsed_seconds, 3),
        }


# ================================================================ المنفِّذ
class RetryExecutor:
    """ينفّذ طلباً مع إعادة محاولة آمنة. يُنشأ عادةً عبر
    `ProviderRouter.execute_with_retry` ويقبل حقن الساعة والنوم للاختبار."""

    def __init__(self, router, *, ledger: RetryLedger | None = None,
                 gate: RateLimitGate | None = None,
                 policy: RetryPolicy | None = None,
                 clock: Callable[[], float] = time.monotonic,
                 sleep: Callable[[float], Awaitable[None]] = asyncio.sleep,
                 rng: Callable[[], float] = random.random) -> None:
        self.router = router
        self.ledger = DEFAULT_RETRY_LEDGER if ledger is None else ledger
        self.gate = DEFAULT_RATE_GATE if gate is None else gate
        self.policy = policy
        self.clock = clock
        self.sleep = sleep
        self.rng = rng

    # ---- الواجهة
    async def run(self, selection, messages: list[dict[str, Any]],
                  tools: list[dict[str, Any]] | None = None, *,
                  request_id: str | None = None, task_id: str | None = None,
                  safety: str = SAFETY_READ_ONLY,
                  policy: RetryPolicy | None = None,
                  verifier: Verifier | None = None,
                  approved: bool = False) -> RetryResult:
        if safety not in SAFETY_LEVELS:
            raise ValueError(f"safety: القيمة يجب أن تكون واحدة من {SAFETY_LEVELS}")
        rid = validate_request_id(request_id) if request_id else new_request_id()
        pol = policy or self.policy or RetryPolicy.from_env()
        began = self.clock()

        begin = self.ledger.begin(rid, task_id=task_id, safety=safety,
                                  max_attempts=pol.max_attempts,
                                  approved=approved)
        rec = begin.record
        if begin.verdict == BEGIN_CACHED:
            return self._result(rid, RESULT_SUCCESS, began, rec.safety,
                                code=D_CACHED, deduplicated=True,
                                result=self.ledger.cached_result(rid),
                                verified=rec.verified)
        if begin.verdict in (BEGIN_IN_FLIGHT, BEGIN_NEEDS_APPROVAL,
                             BEGIN_EXHAUSTED):
            code = {BEGIN_IN_FLIGHT: D_IN_FLIGHT,
                    BEGIN_NEEDS_APPROVAL: D_APPROVAL,
                    BEGIN_EXHAUSTED: D_EXHAUSTED}[begin.verdict]
            logger.info("provider retry: refused %s (%s)", rid, code)
            return self._result(rid, RESULT_REFUSED, began, rec.safety,
                                code=code,
                                manual=begin.verdict == BEGIN_NEEDS_APPROVAL)

        # من هنا السجل في حالة `in_flight` ونحن مسؤولون عن إنهائه.
        finished = False
        try:
            result = await self._execute(
                rid, begin, selection, messages, tools, pol, verifier, began)
            finished = True
            return result
        finally:
            if not finished:  # إلغاء أو خطأ غير متوقع: لا يبقى الطلب معلَّقاً
                self.ledger.fail(rid, S_CANCELLED, CERT_MAYBE_EXECUTED)

    # ---- الحلقة
    async def _execute(self, rid, begin, selection, messages, tools, pol,
                       verifier, began) -> RetryResult:
        ledger, rec = self.ledger, begin.record
        safety = rec.safety
        deadline = began + pol.deadline_seconds
        current = selection
        tried: list[str] = []
        pending_wait = 0.0
        last_outcome: CallOutcome | None = None

        def stop(code: str, certainty: str = CERT_MAYBE_EXECUTED,
                 **extra) -> RetryResult:
            ledger.annotate_last(rid, ACT_STOP, code)
            ledger.fail(rid, code, certainty)
            logger.info("provider retry: %s stopped (%s)", rid, code)
            return self._result(rid, RESULT_FAILED, began, safety, code=code,
                                last_outcome=last_outcome, **extra)

        # ---- تحقق ما قبل الإرسال لطلب سبق فشله وقد يكون نُفِّذ
        if begin.verdict == BEGIN_NEEDS_VERIFICATION:
            verdict, payload = await self._verify(verifier, rid, deadline)
            if verdict == VERIFY_EXECUTED:
                return self._verified_success(rid, payload, began, safety,
                                              rec.provider)
            if verdict != VERIFY_NOT_EXECUTED:
                return stop(S_UNVERIFIED, rec.certainty or CERT_MAYBE_EXECUTED)

        while True:
            # ---- حدّ الاستخدام: لا يُطلب مزود ما زال في فترة منع
            gate_wait = self.gate.remaining(current.name)
            if gate_wait > 0:
                alt = self._alternative(current, tried, last_outcome,
                                        gated=True)
                if alt is not None:
                    current = alt
                    gate_wait = 0.0
                elif (gate_wait <= pol.max_wait_seconds
                      and self.clock() + gate_wait < deadline):
                    await self.sleep(gate_wait)
                    pending_wait += gate_wait
                else:
                    return stop(S_WAIT_TOO_LONG, CERT_NOT_EXECUTED)

            remaining = deadline - self.clock()
            if remaining <= 0:
                return stop(S_DEADLINE)

            outcome = await self._call(current, messages, tools, pol,
                                       remaining)
            last_outcome = outcome
            number = ledger.attempt_count(rid) + 1
            cls = None if outcome.ok else classify_retry(outcome)
            ledger.add_attempt(rid, AttemptRecord(
                number=number, provider=current.name,
                status="success" if outcome.ok else "failed",
                started_at=outcome.started_at,
                duration_ms=outcome.duration_ms,
                failure_kind=outcome.failure_kind,
                http_status=outcome.http_status,
                retry_after_seconds=outcome.retry_after_seconds,
                error_type=outcome.error_type,
                certainty=cls.certainty if cls else "",
                wait_before_seconds=round(pending_wait, 3)))
            pending_wait = 0.0

            if outcome.ok:
                ledger.annotate_last(rid, ACT_SUCCESS, "")
                ledger.succeed(rid, outcome.result, outcome.provider)
                return self._result(
                    rid, RESULT_SUCCESS, began, safety, result=outcome.result,
                    provider=outcome.provider, last_outcome=outcome)

            assert cls is not None
            self._note_limit(current.name, outcome, cls)
            if current.name not in tried:
                tried.append(current.name)

            # ---- القرار: التوقف أولاً بالأخطاء التي لا تُعاد
            if not cls.retryable:
                return stop(cls.code, cls.certainty)
            if safety == SAFETY_SENSITIVE:
                return stop(S_MANUAL, cls.certainty, manual=True)
            if ledger.attempt_count(rid) >= pol.max_attempts:
                return stop(S_RETRIES_EXHAUSTED, cls.certainty)
            if deadline - self.clock() <= 0:
                return stop(S_DEADLINE, cls.certainty)

            # ---- طلب قد يكون نُفِّذ وله أثر: تحقق قبل أي إعادة
            if (safety == SAFETY_SIDE_EFFECT
                    and cls.certainty == CERT_MAYBE_EXECUTED):
                verdict, payload = await self._verify(verifier, rid, deadline)
                if verdict == VERIFY_EXECUTED:
                    ledger.annotate_last(rid, ACT_VERIFIED, cls.code)
                    return self._verified_success(rid, payload, began, safety,
                                                  current.name)
                if verdict != VERIFY_NOT_EXECUTED:
                    return stop(S_UNVERIFIED, cls.certainty)

            # ---- البديل أولاً، وإلا إعادة على المزود نفسه
            alt = self._alternative(current, tried, outcome)
            if alt is not None:
                ledger.annotate_last(rid, ACT_FALLBACK, cls.code)
                logger.info("provider retry: %s attempt %d on %s: %s -> "
                            "switch to %s", rid, number, current.name,
                            cls.code, alt.name)
                current = alt
                continue
            if not cls.same_provider:
                return stop(cls.code, cls.certainty)
            ledger.annotate_last(rid, ACT_RETRY_SAME, cls.code)
            logger.info("provider retry: %s attempt %d on %s: %s -> retry "
                        "same provider", rid, number, current.name, cls.code)
            if cls.code != C_RATE_LIMITED:   # 429 ينتظره بوابة الحدّ أعلاه
                wait = pol.backoff(ledger.attempt_count(rid), self.rng)
                if self.clock() + wait >= deadline:
                    return stop(S_DEADLINE, cls.certainty)
                if wait > 0:
                    await self.sleep(wait)
                    pending_wait += wait

    # ---- أدوات
    def _alternative(self, current, tried: list[str],
                     outcome: CallOutcome | None, *, gated: bool = False):
        """مزود بديل (B109) يستثني الفاشلين في هذا الطلب ومن في فترة منع."""
        exclude = set(tried) | self.gate.blocked()
        exclude.add(current.name)
        if outcome is None or gated:
            # قبل أي فشل فعلي: نفترض أن المزود محجوب كي يطبّق B109 قواعده نفسها.
            outcome = CallOutcome(provider=current.name, status=STATUS_FAILED,
                                  failure_kind=FAIL_RATE_LIMIT)
        fb = self.router.fallback_for(current, outcome,
                                      exclude=tuple(sorted(exclude)))
        if not fb.found:
            return None
        return dataclasses.replace(
            current, adapter=fb.adapter, name=fb.name,
            availability=fb.availability, warnings=list(fb.warnings),
            reason=f"بديل بعد فشل {current.name}: {fb.name}", degraded=False)

    def _note_limit(self, provider: str, outcome: CallOutcome,
                    cls: RetryClass) -> None:
        if cls.code == C_QUOTA_EXHAUSTED:
            self.gate.block(provider, QUOTA_COOLDOWN_SECONDS)
        elif cls.code == C_RATE_LIMITED:
            self.gate.block(provider, outcome.retry_after_seconds
                            if outcome.retry_after_seconds
                            and outcome.retry_after_seconds > 0
                            else RATE_LIMIT_COOLDOWN_SECONDS)

    async def _call(self, current, messages, tools, pol: RetryPolicy,
                    remaining: float) -> CallOutcome:
        timeout = (remaining if pol.attempt_timeout_seconds is None
                   else min(remaining, pol.attempt_timeout_seconds))
        started = time.time()
        try:
            return await asyncio.wait_for(
                self.router.execute(current, messages, tools), timeout)
        except asyncio.TimeoutError:
            # `execute` لا يرفع أخطاء المزود؛ فهذه مهلتنا نحن (الطلب قد يكون نُفِّذ).
            outcome = CallOutcome(
                provider=current.name, status=STATUS_FAILED,
                started_at=started, duration_ms=round(timeout * 1000, 1),
                failure_kind=FAIL_TIMEOUT, error_type="TimeoutError",
                message=FAILURE_MESSAGES[FAIL_TIMEOUT])
            self.router.record_outcome(outcome)
            return outcome

    async def _verify(self, verifier: Verifier | None, rid: str,
                      deadline: float) -> tuple[str, Any]:
        """يسأل المحقِّق: هل نُفِّذ الطلب؟ أي خلل أو غياب ← مجهول (لا إعادة)."""
        if verifier is None:
            return VERIFY_UNKNOWN, None
        try:
            answer = verifier(rid)
            if inspect.isawaitable(answer):
                answer = await asyncio.wait_for(
                    answer, max(0.001, deadline - self.clock()))
        except Exception as exc:  # noqa: BLE001 — الفشل يعني «غير معروف»
            logger.warning("provider retry: verifier failed: %s",
                           type(exc).__name__)
            return VERIFY_UNKNOWN, None
        if isinstance(answer, VerifyResult) and answer.status in (
                VERIFY_EXECUTED, VERIFY_NOT_EXECUTED):
            return answer.status, answer.result
        return VERIFY_UNKNOWN, None

    def _verified_success(self, rid: str, payload: Any, began: float,
                          safety: str, provider: str) -> RetryResult:
        self.ledger.succeed(rid, payload, provider, verified=True)
        return self._result(rid, RESULT_SUCCESS, began, safety,
                            result=payload, provider=provider, verified=True)

    def _result(self, rid: str, status: str, began: float, safety: str, *,
                code: str = "", result: Any = None, provider: str = "",
                deduplicated: bool = False, verified: bool = False,
                manual: bool = False,
                last_outcome: CallOutcome | None = None) -> RetryResult:
        snap = self.ledger.status(rid) or {}
        return RetryResult(
            request_id=rid, status=status, safety=safety,
            task_id=snap.get("task_id"),
            provider=provider or snap.get("provider", ""),
            stop_code=code if status != RESULT_SUCCESS else "",
            message=REASON_MESSAGES.get(code, "") if code else "",
            attempts=snap.get("attempts", []), deduplicated=deduplicated,
            verified=verified, manual_retry_required=manual,
            certainty=snap.get("certainty", ""),
            elapsed_seconds=max(0.0, self.clock() - began),
            result=result, last_outcome=last_outcome)

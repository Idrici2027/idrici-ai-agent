"""اكتشاف فشل طلبات المزودين أثناء التنفيذ (B108).

سؤال هذه الوحدة واحد: **ماذا حدث لطلب التوليد الذي أُرسل فعلاً إلى المزود؟**
الجواب `CallOutcome`: نجاح أو فشل، ومع الفشل **فئة** واضحة وسبب مقروء.

**نقطة التنفيذ وموضع استقبال الأخطاء**

كل الطلبات تمرّ بـ `ProviderAdapter.generate` (B105). المحوّلات ترفع الأخطاء
كما هي: `ProviderError` مع `status_code` و`rate_headers` عند رد HTTP بحالة
خطأ (B106)، واستثناءات الشبكة الخام (`URLError` و`socket.timeout` ...) حين
لا يصل أي رد. كانت الأخطاء تُلتقط في مواضع الاستدعاء (المحادثة والوكيل
والتعلّم) ثم تُهمَل دون أي تصنيف. هذه الوحدة تضع نقطة استقبال واحدة:

- `classify_failure(exc)`: يصنّف أي استثناء إلى فئة.
- `attempt_call(provider, messages, tools)`: ينفّذ الطلب ويعيد `CallOutcome`
  دون أن يرفع أخطاء المزود (للمحرك).
- `tracked_generate(provider, messages, tools)`: يسلك سلوك `generate` تماماً
  (يعيد النتيجة ويرفع الاستثناء الأصلي نفسه) لكنه يسجّل النتيجة قبل ذلك،
  فتُستعمل في مواضع الاستدعاء القائمة دون تغيير سلوكها.

**الفئات**

| الفئة         | متى                                                              |
|---------------|------------------------------------------------------------------|
| `connection`  | تعذّر الوصول إلى المزود: DNS أو رفض الاتصال أو TLS أو انقطاع الشبكة |
| `timeout`     | انتهت المهلة الزمنية (HTTP 408 أيضاً)                             |
| `rate_limit`  | حدّ استخدام أو حصة (HTTP 429 و402)                                |
| `api_error`   | ردّ المزود بخطأ API: أي حالة HTTP أخرى (مصادقة 4xx أو خلل خادم 5xx) |
| `unknown`     | استثناء لا يحمل بيانات تصنيف (إعداد ناقص مثلاً)                    |

**ليس هنا**: اختيار مزود بديل ولا إعادة محاولة ولا تغيير ترتيب الاختيار
(أجزاء لاحقة). هذه الوحدة تكتشف وتصنّف وتُخبر فقط.

**الأمان**: لا يحوي `CallOutcome` ولا `to_dict` نص رسالة المزود ولا الرؤوس
ولا أي مفتاح؛ فقط الفئة ورمز الحالة واسم نوع الاستثناء ورسالة عربية ثابتة.
"""
from __future__ import annotations

import asyncio
import threading
import time
from collections import deque
from dataclasses import dataclass, field
from typing import Any, Callable
from urllib.error import URLError

from app.providers.health import parse_retry_after

# ---------------------------------------------------------------- الحالة
STATUS_SUCCESS = "success"
STATUS_FAILED = "failed"
STATUS_NONE = "none"  # لم يُنفَّذ أي طلب لهذا المزود بعد

# ---------------------------------------------------------------- الفئات
FAIL_CONNECTION = "connection"
FAIL_TIMEOUT = "timeout"
FAIL_RATE_LIMIT = "rate_limit"
FAIL_API_ERROR = "api_error"
FAIL_UNKNOWN = "unknown"

FAILURE_KINDS = (FAIL_CONNECTION, FAIL_TIMEOUT, FAIL_RATE_LIMIT,
                 FAIL_API_ERROR, FAIL_UNKNOWN)

FAILURE_MESSAGES = {
    FAIL_CONNECTION: "تعذّر الاتصال بالمزود",
    FAIL_TIMEOUT: "انتهت المهلة الزمنية دون ردّ من المزود",
    FAIL_RATE_LIMIT: "رفض المزود الطلب لتجاوز حدّ الاستخدام أو الحصة",
    FAIL_API_ERROR: "ردّ المزود بخطأ في واجهة API",
    FAIL_UNKNOWN: "فشل الطلب لسبب غير مصنَّف",
}

# حالات HTTP ذات تصنيف خاص؛ ما عداها من 400 فما فوق يُعدّ `api_error`.
_RATE_LIMIT_STATUSES = frozenset({402, 429})
_TIMEOUT_STATUSES = frozenset({408})

# سلسلة الأسباب (`__cause__`/`__context__`) تُقرأ بهذا العمق كحدّ أقصى.
_MAX_CHAIN_DEPTH = 6
MAX_LOG_ENTRIES = 200


# ---------------------------------------------------------------- التصنيف
@dataclass(frozen=True)
class FailureInfo:
    """نتيجة تصنيف استثناء واحد."""

    kind: str
    http_status: int | None = None
    retry_after_seconds: float | None = None
    error_type: str = ""

    @property
    def message(self) -> str:
        text = FAILURE_MESSAGES[self.kind]
        if self.http_status:
            text += f" — HTTP {self.http_status}"
        return text


def _chain(exc: BaseException) -> list[BaseException]:
    """الاستثناء وأسبابه بلا تكرار ولا حلقات."""
    out: list[BaseException] = []
    seen: set[int] = set()
    current: BaseException | None = exc
    while current is not None and id(current) not in seen \
            and len(out) < _MAX_CHAIN_DEPTH:
        seen.add(id(current))
        out.append(current)
        current = current.__cause__ or current.__context__
    return out


def _http_status(exc: BaseException) -> int | None:
    """رمز حالة HTTP من الاستثناء: `status_code` (B106) أو `code` (HTTPError
    ومكتبات المزودين). لا يُقبل إلا رقم صحيح بين 100 و599."""
    for attr in ("status_code", "code"):
        value = getattr(exc, attr, None)
        if isinstance(value, int) and not isinstance(value, bool) \
                and 100 <= value <= 599:
            return value
    return None


def _is_timeout(exc: BaseException) -> bool:
    if isinstance(exc, (asyncio.TimeoutError, TimeoutError)):
        return True
    # `URLError(reason=socket.timeout)` عند انتهاء مهلة المقبس في urllib.
    return isinstance(exc, URLError) and isinstance(
        exc.reason, (asyncio.TimeoutError, TimeoutError))


def _retry_after(exc: BaseException, now: float) -> float | None:
    headers = getattr(exc, "rate_headers", None)
    if not isinstance(headers, dict):
        return None
    return parse_retry_after(headers.get("retry-after"), now)


def classify_failure(exc: BaseException, *,
                     now: float | None = None) -> FailureInfo:
    """يصنّف استثناء طلب إلى فئة. لا يقرأ نص الرسالة أبداً (قد يحوي جسم
    رد المزود)؛ الاعتماد على نوع الاستثناء ورمز الحالة فقط.

    الأولوية: فئة يصرّح بها المحوّل، ثم رمز HTTP (رد وصلنا فعلاً)، ثم المهلة،
    ثم الاتصال.
    """
    moment = time.time() if now is None else now
    error_type = type(exc).__name__
    chain = _chain(exc)

    # فئة صرّح بها المحوّل نفسه (`ProviderError.failure_kind`) تسبق الاستنتاج.
    for item in chain:
        declared = getattr(item, "failure_kind", None)
        if declared in FAILURE_KINDS:
            return FailureInfo(declared, _http_status(item), None,
                               error_type)

    for item in chain:
        status = _http_status(item)
        if status is None or status < 400:
            continue
        if status in _RATE_LIMIT_STATUSES:
            return FailureInfo(FAIL_RATE_LIMIT, status,
                               _retry_after(item, moment), error_type)
        if status in _TIMEOUT_STATUSES:
            return FailureInfo(FAIL_TIMEOUT, status, None, error_type)
        return FailureInfo(FAIL_API_ERROR, status, None, error_type)

    if any(_is_timeout(item) for item in chain):
        return FailureInfo(FAIL_TIMEOUT, error_type=error_type)
    # `URLError` و`OSError` يشملان DNS ورفض الاتصال وTLS وانقطاع الشبكة.
    if any(isinstance(item, (URLError, OSError)) for item in chain):
        return FailureInfo(FAIL_CONNECTION, error_type=error_type)
    return FailureInfo(FAIL_UNKNOWN, error_type=error_type)


# ---------------------------------------------------------------- النتيجة
@dataclass
class CallOutcome:
    """ما حدث لطلب توليد واحد: نجاح، أو فشل بفئته وسببه."""

    provider: str
    status: str
    started_at: float = 0.0
    duration_ms: float = 0.0
    failure_kind: str = ""
    http_status: int | None = None
    retry_after_seconds: float | None = None
    error_type: str = ""
    message: str = ""
    # للمستدعي فقط: لا تدخل `to_dict` (قد تحمل نص المزود أو بيانات الرد).
    result: Any = field(default=None, repr=False)
    exception: BaseException | None = field(default=None, repr=False)

    @property
    def ok(self) -> bool:
        return self.status == STATUS_SUCCESS

    @property
    def failed(self) -> bool:
        return self.status == STATUS_FAILED

    def to_dict(self) -> dict[str, Any]:
        """وصف آمن للعرض والسجلات: بلا الرد ولا الاستثناء ولا أي نص مزود."""
        return {
            "provider": self.provider,
            "status": self.status,
            "ok": self.ok,
            "failure_kind": self.failure_kind,
            "http_status": self.http_status,
            "retry_after_seconds": self.retry_after_seconds,
            "error_type": self.error_type,
            "message": self.message,
            "started_at": self.started_at,
            "duration_ms": self.duration_ms,
        }


# ---------------------------------------------------------------- السجل
class OutcomeLog:
    """سجل في الذاكرة لآخر نتائج الطلبات، آمن للخيوط ومحدود الحجم.

    يحتفظ بآخر نتيجة لكل مزود وبآخر `MAX_LOG_ENTRIES` نتيجة عامة. حالة طلب
    لحظية لا تحتاج حفظاً دائماً؛ وحالة التوفر الدائمة تبقى في B106.
    """

    def __init__(self, max_entries: int = MAX_LOG_ENTRIES) -> None:
        self._lock = threading.Lock()
        self._recent: deque[CallOutcome] = deque(maxlen=max(1, max_entries))
        self._last: dict[str, CallOutcome] = {}

    def record(self, outcome: CallOutcome) -> None:
        with self._lock:
            self._recent.append(outcome)
            self._last[outcome.provider] = outcome

    def last(self, provider: str) -> CallOutcome | None:
        with self._lock:
            return self._last.get(provider)

    def recent(self, limit: int = 20, provider: str | None = None
               ) -> list[CallOutcome]:
        """الأحدث أولاً."""
        with self._lock:
            items = [o for o in reversed(self._recent)
                     if provider is None or o.provider == provider]
        return items[:max(0, limit)]

    def clear(self) -> None:
        with self._lock:
            self._recent.clear()
            self._last.clear()


# سجل العملية الافتراضي: تشاركه نقاط التنفيذ والمحرك ما لم يُمرَّر غيره.
DEFAULT_OUTCOME_LOG = OutcomeLog()


# ---------------------------------------------------------------- التنفيذ
def _provider_name(provider: Any) -> str:
    name = getattr(provider, "name", None)
    if isinstance(name, str) and name:
        return name
    cfg_name = getattr(getattr(provider, "config", None), "name", None)
    if isinstance(cfg_name, str) and cfg_name:
        return cfg_name
    return type(provider).__name__


async def attempt_call(
    provider: Any,
    messages: list[dict[str, Any]],
    tools: list[dict[str, Any]] | None = None,
    *,
    log: OutcomeLog | None = None,
    clock: Callable[[], float] = time.time,
) -> CallOutcome:
    """ينفّذ `provider.generate` ويعيد نتيجته دون أن يرفع أخطاء المزود.

    كل استثناء عادي يُصنَّف ويُسجَّل في `log` (الافتراضي: سجل العملية).
    الإلغاء (`CancelledError`) وإيقاف المفسّر لا يُلتقطان أبداً.
    """
    sink = DEFAULT_OUTCOME_LOG if log is None else log
    started = clock()
    began = time.monotonic()
    name = _provider_name(provider)
    try:
        if tools is None:
            result = await provider.generate(messages=messages)
        else:
            result = await provider.generate(messages=messages, tools=tools)
    except Exception as exc:  # noqa: BLE001 — كل فشل يُصنَّف لا يُبتلع
        info = classify_failure(exc, now=started)
        outcome = CallOutcome(
            provider=name, status=STATUS_FAILED, started_at=started,
            duration_ms=round((time.monotonic() - began) * 1000, 1),
            failure_kind=info.kind, http_status=info.http_status,
            retry_after_seconds=info.retry_after_seconds,
            error_type=info.error_type, message=info.message,
            exception=exc)
    else:
        reported = result.get("provider") if isinstance(result, dict) else None
        outcome = CallOutcome(
            provider=reported if isinstance(reported, str) and reported
            else name,
            status=STATUS_SUCCESS, started_at=started,
            duration_ms=round((time.monotonic() - began) * 1000, 1),
            result=result)
    sink.record(outcome)
    return outcome


async def tracked_generate(
    provider: Any,
    messages: list[dict[str, Any]],
    tools: list[dict[str, Any]] | None = None,
    *,
    log: OutcomeLog | None = None,
) -> dict[str, Any]:
    """بديل شفاف لـ `provider.generate`: يسجّل النتيجة ثم يتصرف كالأصل.

    النجاح يعيد الرد كما هو، والفشل يرفع **الاستثناء الأصلي نفسه**؛ فلا يتغير
    سلوك أي موضع استدعاء، وتُضاف إليه معرفة الحالة فقط.
    """
    outcome = await attempt_call(provider, messages, tools, log=log)
    if outcome.failed:
        assert outcome.exception is not None
        raise outcome.exception
    return outcome.result

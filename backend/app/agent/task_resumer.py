"""محرك استئناف المهام المؤجلة بعد عودة الاتصال (B113).

يقرأ طابور B112 (`DeferredTaskQueue`) ويستأنف مهامه حين يتوفر الإنترنت، فوق
نظام المزودين المفتوح (`ProviderRouter`، وGroq هو الافتراضي المزروع في السجل)
ومراقبة الاتصال (`ConnectivityMonitor`، B106) وإعادة المحاولة الآمنة (B110).
لا جداول جديدة: كل الحالة في `deferred_tasks`.

**دورة الاستئناف (`resume`):**

1. اتصال: فحص جديد (`ConnectivityMonitor.check`)؛ دون إنترنت لا يُستأنف شيء.
2. استرجاع المهام `pending` من القاعدة المحلية بالأولوية (الأكبر أولاً) ثم الأقدم.
3. لكل مهمة، وبالترتيب، قبل أي تنفيذ:
   * **الاعتماديات:** لا تُستأنف مهمة قبل اكتمال كل ما تعتمد عليه؛ المعتمِدة على
     متعثرة أو ملغاة تبقى معلَّقة بسبب صريح ولا تُنفَّذ.
   * **الموافقة:** المهمة الحساسة (`sensitive`) لا تُنفَّذ دون موافقة المستخدم
     (`queue.approve`)، وتُستهلك الموافقة بحجزها.
   * **المزود:** `router.select` بحاجات المهمة (نص، ورؤية/أدوات إن طُلبت)؛ يختار
     أي مزود مسجَّل مفعَّل وقادر وغير محجوب، وGroq افتراضي. إن لم يوجد مزود
     مناسب تبقى المهمة `pending` وتتوقف الدورة (لا فائدة من تجربة البقية).
   * **الحجز الذرّي** (`queue.claim`): المنجزة والملغاة والمحجوزة من غيرك لا
     تُنفَّذ أبداً، فلا تتكرر عملية أُنجزت.
4. التنفيذ عبر `runner` (الافتراضي: إرسال نص المهمة إلى المزود المختار بـ
   `router.execute_with_retry` مع نتائج الاعتماديات المنجزة سياقاً).
5. التسجيل: `completed` مع النتيجة (منقّاة من الأسرار)، أو `failed` مع الخطأ
   ورمزه ودرجة اليقين (هل قد تكون العملية نُفِّذت؟) ليُستأنف لاحقاً
   (`queue.requeue`). فشل لم يصل فيه الطلب أصلاً (انقطاع اتصال، حدّ استخدام)
   يعيد المهمة `pending` وتتوقف الدورة. إن ألغى المستخدم المهمة أثناء تنفيذها
   تُهمل النتيجة وتبقى `cancelled`.

**اكتشاف عودة الاتصال (`ReconnectionDetector`):** يقارن آخر حالة محفوظة
(`offline`) بنتيجة فحص جديد (`online`)؛ والحالة المحفوظة تبقى بعد إعادة تشغيل
التطبيق فتُكتشف العودة حتى لو انقطع الاتصال قبل الإغلاق.

**حدود:** الـ`runner` الافتراضي لا يشغّل أدوات (GitHub وRender…): المهمة التي
صُنّفت `needs_network_tools` تبقى `pending` بسبب `needs_tool_runner` حتى يُمرَّر
`runner` يشغّل الأدوات بموافقاتها. `watch` حلقة مراقبة اختيارية لا تبدأ من تلقاء
نفسها: من يريد استئنافاً تلقائياً في الخادم يشغّلها صراحةً.
"""
from __future__ import annotations

import asyncio
import logging
import time
from dataclasses import dataclass, field
from typing import Any, Awaitable, Callable

from app.agent.offline_queue import (
    DEFAULT_MAX_ATTEMPTS, STATUS_PENDING, ClaimRefused, DeferredTaskQueue,
)
from app.providers.base import ProviderError
from app.providers.connectivity import OFFLINE, ONLINE, ConnectivityMonitor
from app.providers.retry import (
    C_CONNECTION, C_QUOTA_EXHAUSTED, C_RATE_LIMITED, C_TOO_EARLY,
    CERT_NOT_EXECUTED, S_WAIT_TOO_LONG, RetryResult,
)
from app.providers.router import NoSuitableProvider, TaskRequirements

logger = logging.getLogger(__name__)

DEFAULT_MAX_PER_CYCLE = 20
DEFAULT_WATCH_INTERVAL = 30.0
MAX_CONTEXT_CHARS = 1500

# أسباب فشل لم يصل فيها الطلب إلى المزود أو رُفض مؤقتاً: تُعاد المهمة pending.
_DEFER_CODES = frozenset({C_CONNECTION, C_RATE_LIMITED, C_QUOTA_EXHAUSTED,
                          C_TOO_EARLY, S_WAIT_TOO_LONG})

# أسباب تعليق (تبقى المهمة pending ولا تُحجز).
SKIP_NEEDS_APPROVAL = "needs_approval"
SKIP_NEEDS_TOOL_RUNNER = "needs_tool_runner"

# نتيجة الدورة: لماذا توقفت.
STOP_OFFLINE = "offline"
STOP_PROVIDER = "provider_unavailable"
STOP_CONNECTION_LOST = "connection_lost"
STOP_LIMIT = "cycle_limit"


@dataclass
class RunOutcome:
    """ناتج تشغيل مهمة واحدة كما يعيده أي `runner`."""

    ok: bool
    result: Any = None
    error: str = ""
    code: str = ""
    provider: str = ""
    # CERT_NOT_EXECUTED | CERT_MAYBE_EXECUTED | "" (B110)
    certainty: str = ""


Runner = Callable[[dict, Any, "RunContext"], Awaitable[RunOutcome]]


@dataclass
class RunContext:
    """ما يحتاجه الـ`runner` غير المهمة والمزود."""

    router: Any
    request_id: str
    approved: bool
    dependency_results: list[dict] = field(default_factory=list)


class ReconnectionDetector:
    """يكتشف انتقال الاتصال من `offline` إلى `online` عبر مراقب B106."""

    def __init__(self, monitor: ConnectivityMonitor) -> None:
        self.monitor = monitor

    async def check(self) -> dict[str, Any]:
        """يفحص الاتصال الآن ويقارنه بآخر حالة محفوظة قبل الفحص."""
        before = self.monitor.current()
        now = await self.monitor.check()
        online = now["state"] == ONLINE
        offline_since = before["last_offline_at"]
        return {
            "online": online,
            "state": now["state"],
            "previous_state": before["state"],
            "reconnected": online and before["state"] == OFFLINE,
            "offline_since": offline_since if before["state"] == OFFLINE
            else None,
            "checked_at": now["checked_at"],
        }


async def default_runner(task: dict, selection: Any,
                         ctx: RunContext) -> RunOutcome:
    """يرسل نص المهمة إلى المزود المختار عبر إعادة المحاولة الآمنة (B110)."""
    messages: list[dict[str, Any]] = []
    for dep in ctx.dependency_results:
        messages.append({"role": "user", "content":
                         f"نتيجة مهمة سابقة ({dep['task']}):\n{dep['text']}"})
    messages.append({"role": "user", "content": task["task"]})
    res: RetryResult = await ctx.router.execute_with_retry(
        selection, messages, None, request_id=ctx.request_id,
        task_id=task["id"], safety=task["safety"], approved=ctx.approved)
    if res.ok:
        payload = res.result if isinstance(res.result, dict) else {
            "text": res.result}
        return RunOutcome(True, payload, provider=res.provider or
                          payload.get("provider", ""))
    return RunOutcome(False, error=res.message or res.stop_code,
                      code=res.stop_code, provider=res.provider,
                      certainty=res.certainty)


class DeferredTaskResumer:
    """يستأنف المهام المؤجلة المعلّقة عند توفر الاتصال والمزود."""

    def __init__(self, store, router, monitor: ConnectivityMonitor | None = None,
                 *, queue: DeferredTaskQueue | None = None,
                 runner: Runner | None = None,
                 max_per_cycle: int = DEFAULT_MAX_PER_CYCLE) -> None:
        self.store = store
        self.router = router
        self.queue = queue or DeferredTaskQueue(store)
        self.monitor = monitor or ConnectivityMonitor(store)
        self.detector = ReconnectionDetector(self.monitor)
        self.runner: Runner = runner or default_runner
        self._custom_runner = runner is not None
        self.max_per_cycle = max(1, min(int(max_per_cycle), 200))
        self._lock = asyncio.Lock()

    # ------------------------------------------------------------ الاتصال
    async def detect_reconnection(self) -> dict[str, Any]:
        return await self.detector.check()

    # ------------------------------------------------------------ الفحوص
    def _readiness(self, owner_id: str, task: dict) -> str | None:
        """سبب تعليق المهمة الآن، أو None إن كانت جاهزة للحجز."""
        dep = self.queue.dependency_state(owner_id, task["id"])
        if not dep["ready"]:
            return dep["state"]
        if task["safety"] == "sensitive" and not task["approved"]:
            return SKIP_NEEDS_APPROVAL
        if (task["classification"].get("needs_network_tools")
                and not self._custom_runner):
            return SKIP_NEEDS_TOOL_RUNNER
        return None

    def _select_provider(self, task: dict):
        """المزود المناسب لقدرات المهمة الآن (دون أي طلب شبكة)."""
        req = TaskRequirements(**task.get("requirements", {}))
        return self.router.select(req)

    def _dependency_context(self, owner_id: str, task: dict) -> list[dict]:
        out = []
        for dep_id in task["depends_on"]:
            dep = self.queue.get(owner_id, dep_id)
            text = ((dep or {}).get("result") or {}).get("text")
            if text:
                out.append({"task": dep["task"][:200],
                            "text": text[:MAX_CONTEXT_CHARS]})
        return out

    # ------------------------------------------------------------ الاستئناف
    async def resume(self, owner_id: str, *, limit: int | None = None,
                     check_connection: bool = True) -> dict[str, Any]:
        """دورة استئناف واحدة لمالك واحد. تعيد تقريراً بما جرى لكل مهمة."""
        owner_id = self.store._validate_owner_id(owner_id)
        limit = max(1, min(int(limit or self.max_per_cycle),
                           self.max_per_cycle))
        report: dict[str, Any] = {
            "owner_id": owner_id, "online": None, "reconnected": False,
            "attempted": 0, "completed": [], "failed": [], "deferred": [],
            "skipped": [], "refused": [], "stopped": None, "provider": None,
            "started_at": time.time()}
        async with self._lock:
            if check_connection:
                conn = await self.detect_reconnection()
                report["online"] = conn["online"]
                report["reconnected"] = conn["reconnected"]
                if not conn["online"]:
                    report["stopped"] = STOP_OFFLINE
                    return report
            tried: set[str] = set()
            while report["attempted"] < limit:
                task, skipped = self._next_ready(owner_id, tried)
                report["skipped"] = skipped
                if task is None:
                    break
                tried.add(task["id"])
                try:
                    selection = self._select_provider(task)
                except (NoSuitableProvider, ProviderError) as exc:
                    # تبقى المهمة pending؛ لا فائدة من بقية المهام الآن.
                    report["stopped"] = STOP_PROVIDER
                    report["provider"] = {
                        "selected": None, "reason": str(exc)[:200],
                        "task_id": task["id"]}
                    break
                report["provider"] = {"selected": selection.name,
                                      "degraded": selection.degraded,
                                      "warnings": list(selection.warnings)}
                stop = await self._run_one(owner_id, task, selection, report)
                if stop:
                    report["stopped"] = stop
                    break
            else:
                report["stopped"] = STOP_LIMIT
        report["finished_at"] = time.time()
        return report

    def _next_ready(self, owner_id: str, tried: set[str]
                    ) -> tuple[dict | None, list[dict]]:
        """أول مهمة جاهزة بترتيب الأولوية، مع أسباب تعليق ما سبقها."""
        skipped: list[dict] = []
        for task in self.queue.list(owner_id, STATUS_PENDING, limit=200):
            if task["id"] in tried:
                continue
            reason = self._readiness(owner_id, task)
            if reason is None:
                return task, skipped
            skipped.append({"id": task["id"], "reason": reason})
        return None, skipped

    async def _run_one(self, owner_id: str, task: dict, selection: Any,
                       report: dict) -> str | None:
        """يحجز وينفّذ ويسجّل مهمة واحدة. يعيد سبب إيقاف الدورة أو None."""
        try:
            claimed = self.queue.claim(owner_id, task["id"])
        except ClaimRefused as exc:   # سبقنا غيرنا أو تغيّرت حالتها
            report["refused"].append({"id": task["id"], "reason": exc.code})
            return None
        report["attempted"] += 1
        ctx = RunContext(
            router=self.router,
            request_id=f"dq-{claimed['id']}-{claimed['attempts']}",
            approved=task["safety"] == "sensitive",
            dependency_results=self._dependency_context(owner_id, claimed))
        try:
            outcome = await self.runner(claimed, selection, ctx)
        except asyncio.CancelledError:
            self._safe_release(owner_id, claimed["id"], "أُلغي التشغيل",
                               "cancelled")
            raise
        except Exception as exc:  # noqa: BLE001 — خلل الـrunner لا يوقف المحرك
            logger.warning("task resume: runner crashed: %s",
                           type(exc).__name__)
            outcome = RunOutcome(False, error=f"خلل في المنفِّذ: "
                                 f"{type(exc).__name__}", code="runner_error")
        return self._record(owner_id, claimed, outcome, report)

    def _record(self, owner_id: str, task: dict, outcome: RunOutcome,
                report: dict) -> str | None:
        tid = task["id"]
        try:
            if outcome.ok:
                self.queue.finish(owner_id, tid, ok=True,
                                  result=outcome.result,
                                  provider=outcome.provider)
                report["completed"].append(tid)
                return None
            retry_later = (outcome.certainty == CERT_NOT_EXECUTED
                           and outcome.code in _DEFER_CODES
                           and task["attempts"] < DEFAULT_MAX_ATTEMPTS)
            if retry_later:
                self.queue.release(owner_id, tid, error=outcome.error,
                                   error_code=outcome.code)
                report["deferred"].append(
                    {"id": tid, "code": outcome.code})
                return (STOP_CONNECTION_LOST
                        if outcome.code == C_CONNECTION else None)
            self.queue.finish(owner_id, tid, ok=False, error=outcome.error,
                              error_code=outcome.code,
                              provider=outcome.provider,
                              certainty=outcome.certainty)
            report["failed"].append({"id": tid, "code": outcome.code})
        except ValueError:
            # ألغاها المستخدم أثناء التنفيذ: تبقى cancelled ولا تُسجَّل نتيجة.
            report["refused"].append(
                {"id": tid, "reason": "cancelled_during_run"})
        return None

    def _safe_release(self, owner_id: str, tid: str, error: str,
                      code: str) -> None:
        try:
            self.queue.release(owner_id, tid, error=error, error_code=code)
        except ValueError:
            pass

    # ------------------------------------------------------------ تشغيل دوري
    async def run_once(self, owner_id: str | None = None
                       ) -> dict[str, Any]:
        """فحص اتصال واحد ثم استئناف ما يلزم. دون مالك: كل من لديه مهام pending.

        الاتصال يُفحص مرة واحدة ويشترك فيه كل الملاك.
        """
        conn = await self.detect_reconnection()
        out: dict[str, Any] = {"connection": conn, "owners": {}}
        if not conn["online"]:
            return out
        owners = ([self.store._validate_owner_id(owner_id)] if owner_id
                  else self.queue.owners_with_pending())
        for owner in owners:
            out["owners"][owner] = await self.resume(
                owner, check_connection=False)
            out["owners"][owner]["online"] = True
            out["owners"][owner]["reconnected"] = conn["reconnected"]
        return out

    async def watch(self, stop: asyncio.Event,
                    interval: float = DEFAULT_WATCH_INTERVAL,
                    on_cycle: Callable[[dict], None] | None = None) -> None:
        """حلقة مراقبة اختيارية: تستأنف كلما توفر الاتصال حتى يُضبط `stop`.

        لا تبدأ من تلقاء نفسها. أي خطأ في دورة يُسجَّل وتستمر الحلقة.
        """
        interval = max(0.05, float(interval))
        while not stop.is_set():
            try:
                cycle = await self.run_once()
                if on_cycle is not None:
                    on_cycle(cycle)
            except asyncio.CancelledError:
                raise
            except Exception as exc:  # noqa: BLE001
                logger.warning("task resume: cycle failed: %s",
                               type(exc).__name__)
            try:
                await asyncio.wait_for(stop.wait(), interval)
            except asyncio.TimeoutError:
                pass

"""محرك اختيار المزود: مزود واحد مناسب لكل طلب (B107 — الجزء 1).

نقطة قرار مركزية واحدة `ProviderRouter.select` فوق سجل المزودين (B105)
وحالة التوفر المسجَّلة (B106). العقل يطلب «مزوداً يصلح لهذه المهمة» ولا يعرف
أسماء المزودين ولا ترتيبهم.

**ترتيب القرار**

1. **اختيار صريح** (`name`): يُحترم كما هو. المزود المعطَّل يُرفض كما في B105،
   وتعارض قدرة مطلوبة مع قدرات المزود يرفع `NoSuitableProvider` ولا يُستبدل
   بمزود آخر بصمت.
2. **اختيار المشغّل** (`IDRICI_PROVIDER`): يعمل كما في B105 (حتى لو عُطّل المزود،
   وبلا صف إعدادات لأنواع المحوّلات المسجّلة). اسم مجهول يُتجاهل. تعارض القدرة
   يرفع `NoSuitableProvider` لأن بيانات المستخدم لا تُرسَل إلى مزود لم يُحدَّد.
3. **اختيار تلقائي** بين كل المزودين المسجَّلين ديناميكياً (أي نوع، لا قائمة
   ثابتة): يُستبعد المعطَّل وغير المسجَّل نوعه وناقص الإعداد ومن تنقصه قدرة
   **مطلوبة**، ثم يُرتَّب الباقون بالمفتاح:

       (فئة التوفر، قدرات مفضَّلة ناقصة، ليس الافتراضي، الأولوية، الاسم)

   - **فئة التوفر** من حالة B106: `available`/`unknown` = 0 (المجهول لا يُعاقَب
     لأن غياب الفحص ليس عطلاً)، `limited` (حدّ/حصة) = 1، `unavailable` = 2.
     مزود من فئة أعلى لا يُختار ما دام يوجد مزود من فئة أدنى مطابق.
   - **الأولوية** هي الخيار `priority` في إعدادات المزود (0–1000، **الأصغر أولاً**،
     الافتراضي 100). المزود الافتراضي المحفوظ (Groq في البداية) يسبق غيره داخل
     الفئة نفسها، والأولوية ترتّب البقية.
   - إن لم يبقَ إلا مزودات من فئة `limited` أو `unavailable` اختير أفضلها
     وعُلِّم الاختيار `degraded` مع تحذير، حتى لا تحجب حالة سلبية قديمة كل
     الطلبات؛ فالخطأ الفعلي يأتي من المزود نفسه ويُسجَّل في B106.

**القدرات**: `text` مطلوبة دائماً. `vision` و`tools` لكل منهما حاجة:
`none` أو `preferred` (يفضَّل من يدعمها ولا يُرفض من لا يدعمها) أو `required`
(من لا يدعمها لا يصلح). `preferred` للصور يحفظ سلوك B105: مزود بلا نموذج رؤية
يجيب نصاً ويعيد `image_ignored`.

**بديل عند الفشل (B109)**: `fallback_for` يختار مزوداً آخر بعد فشل طلب (القواعد
في `fallback.py`)؛ يختار فقط ولا يرسل طلباً.

**إعادة المحاولة (B110)**: `execute_with_retry` ينفّذ الطلب بمعرّف فريد وحدّ
أقصى للمحاولات ويستعمل `fallback_for` للانتقال إلى بديل؛ القواعد الكاملة في
`retry.py`. `select` و`fallback_for` نفسهما يختاران فقط ولا يرسلان شيئاً.

**تصنيف التنفيذ (B111)**: `route_for` يقرأ نتيجة `LocalityClassifier`
(محلية/API/مختلطة) ويقرر هل يلزم مزود أصلاً؛ فالمهمة المحلية لا يُختار لها مزود،
والمختلطة تُختار لجزئها الشبكي فقط. يقرأ ولا ينفّذ ولا يرسل أي طلب.

**ليس هنا**: تنفيذ المهام دون إنترنت ولا تأجيلها (جزء لاحق). `select` يختار قبل الطلب فقط ولا يرسل
أي طلب شبكة، ويقرأ حالة التوفر المحفوظة بلا اتصال. لا يحوي القرار ولا نتيجته
أي مفتاح سري ولا نص خطأ المزود.
"""
from __future__ import annotations

import logging
import os
import dataclasses
from dataclasses import dataclass, field
from typing import Any

from app.models.model_provider import has_image
from app.providers.base import (
    ProviderAdapter,
    ProviderConfig,
    ProviderDisabled,
    ProviderError,
    ProviderNotFound,
)
from app.providers.call_outcome import (
    DEFAULT_OUTCOME_LOG,
    STATUS_NONE,
    CallOutcome,
    OutcomeLog,
    attempt_call,
)
from app.providers.fallback import (
    FALLBACK_MESSAGES,
    FB_NO_ALTERNATIVE,
    FB_NOT_A_FAILURE,
    FB_PINNED,
    FB_SELECTED,
    FallbackSelection,
)
from app.providers.registry import adapter_kinds
from app.providers.retry import (
    DEFAULT_RATE_GATE,
    DEFAULT_RETRY_LEDGER,
    SAFETY_READ_ONLY,
    RateLimitGate,
    RetryExecutor,
    RetryLedger,
    RetryPolicy,
    RetryResult,
    Verifier,
)

logger = logging.getLogger("idrici.provider_router")

# ---------------------------------------------------------------- الحاجات
NEED_NONE = "none"
NEED_PREFERRED = "preferred"
NEED_REQUIRED = "required"
_NEEDS = (NEED_NONE, NEED_PREFERRED, NEED_REQUIRED)

# ---------------------------------------------------------------- الأولوية
DEFAULT_PRIORITY = 100.0

# ---------------------------------------------------------------- أنماط الاختيار
MODE_EXPLICIT = "explicit"
MODE_OPERATOR = "operator"
MODE_AUTO = "auto"
MODE_LEGACY = "legacy_default"

# ---------------------------------------------------------------- رموز الأسباب
# استبعاد صريح (لا يصلح لهذا الطلب):
R_KIND_UNREGISTERED = "kind_unregistered"
R_DISABLED = "disabled"
R_NOT_CONFIGURED = "not_configured"
R_NO_TEXT = "no_text"
R_NO_VISION = "no_vision"
R_NO_TOOLS = "no_tools"
# (B109) استبعاد من البحث عن بديل بعد فشل:
R_FAILED_PROVIDER = "failed_provider"
R_NOT_AVAILABLE_NOW = "not_available_now"
# (B110) استبعاده المستدعي: فشل في هذا الطلب نفسه أو ينتظر حدّ استخدام.
R_RETRY_EXCLUDED = "retry_excluded"
# ملاحظات لا تستبعد:
N_VISION_MISSING = "vision_preferred_missing"
N_TOOLS_MISSING = "tools_preferred_missing"
N_LIMITED = "limited"
N_UNAVAILABLE = "unavailable"
N_HEALTH_UNREADABLE = "health_unreadable"

REASON_MESSAGES = {
    R_KIND_UNREGISTERED: "نوع محوّل هذا المزود غير مسجّل",
    R_DISABLED: "المزود معطَّل",
    R_NOT_CONFIGURED: "إعداد المزود ناقص (المفتاح أو العنوان)",
    R_NO_TEXT: "المزود لا يدعم النص",
    R_NO_VISION: "المزود لا يدعم فهم الصور والمهمة تتطلبه",
    R_NO_TOOLS: "المزود لا يدعم استدعاء الأدوات الأصلي والمهمة تتطلبه",
    R_FAILED_PROVIDER: "هذا هو المزود الذي فشل طلبه",
    R_NOT_AVAILABLE_NOW: "المزود محدود الاستخدام أو غير متاح الآن",
    R_RETRY_EXCLUDED: "استُبعد أثناء إعادة المحاولة (فشل في هذا الطلب أو ينتظر حدّ استخدام)",
    N_VISION_MISSING: "المزود لا يدعم الصور؛ سيُتجاهل المرفق",
    N_TOOLS_MISSING: "المزود لا يدعم استدعاء الأدوات الأصلي",
    N_LIMITED: "المزود رفض مؤخراً بسبب حدّ أو حصة استخدام",
    N_UNAVAILABLE: "حالة المزود المسجَّلة: غير متاح",
    N_HEALTH_UNREADABLE: "تعذّرت قراءة حالة التوفر؛ عُدّت مجهولة",
}

# فئة التوفر في الترتيب (الأصغر أفضل).
_TIER = {"available": 0, "unknown": 0, "limited": 1, "unavailable": 2}


class NoSuitableProvider(ProviderError):
    """لا مزود يطابق متطلبات المهمة (يحمل قرار كل مزود دون أي سر)."""

    def __init__(self, message: str,
                 decisions: list["ProviderDecision"] | None = None) -> None:
        super().__init__(message)
        self.decisions = decisions or []

    def to_dict(self) -> dict[str, Any]:
        return {
            "error": str(self),
            "considered": [d.to_dict() for d in self.decisions],
        }


@dataclass(frozen=True)
class TaskRequirements:
    """ما تحتاجه المهمة من المزود. النص مطلوب دائماً."""

    vision: str = NEED_NONE
    tools: str = NEED_NONE

    def __post_init__(self) -> None:
        for field_name in ("vision", "tools"):
            if getattr(self, field_name) not in _NEEDS:
                raise ValueError(
                    f"{field_name}: القيمة يجب أن تكون واحدة من {_NEEDS}")

    @classmethod
    def from_messages(
        cls,
        messages: list[dict[str, Any]],
        tools: list[dict[str, Any]] | None = None,
        *,
        vision_need: str = NEED_PREFERRED,
        tools_need: str = NEED_PREFERRED,
    ) -> "TaskRequirements":
        """يستنتج الحاجات من الطلب نفسه: صورة في الرسائل، وأدوات ممرَّرة.

        الافتراضي `preferred` يحفظ سلوك B105 (الصورة تُتجاهل عند مزود بلا
        رؤية، والأدوات يحلّلها الوكيل من النص). يُمرَّر `required` لطلب صارم.
        """
        return cls(
            vision=vision_need if has_image(messages) else NEED_NONE,
            tools=tools_need if tools else NEED_NONE,
        )

    def to_dict(self) -> dict[str, str]:
        return {"text": NEED_REQUIRED, "vision": self.vision,
                "tools": self.tools}


@dataclass
class ProviderDecision:
    """قرار المحرك بشأن مزود واحد: هل يصلح؟ ولماذا؟ وبأي ترتيب؟"""

    name: str
    kind: str
    label: str
    enabled: bool
    is_default: bool
    priority: float
    availability: str = "unknown"
    status: str = "unchecked"
    retry_after_seconds: float | None = None
    eligible: bool = True
    tier: int = 0
    preference_misses: int = 0
    excluded_by: list[str] = field(default_factory=list)
    notes: list[str] = field(default_factory=list)

    def sort_key(self) -> tuple:
        return (self.tier, self.preference_misses, not self.is_default,
                self.priority, self.name)

    def to_dict(self) -> dict[str, Any]:
        return {
            "name": self.name,
            "kind": self.kind,
            "label": self.label,
            "enabled": self.enabled,
            "is_default": self.is_default,
            "priority": self.priority,
            "availability": self.availability,
            "status": self.status,
            "retry_after_seconds": self.retry_after_seconds,
            "eligible": self.eligible,
            "excluded_by": list(self.excluded_by),
            "notes": list(self.notes),
            "messages": [REASON_MESSAGES.get(code, code)
                         for code in self.excluded_by + self.notes],
        }


@dataclass
class ProviderSelection:
    """نتيجة الاختيار: المحوّل المختار وسبب اختياره وما استُبعد."""

    adapter: ProviderAdapter
    name: str
    mode: str
    reason: str
    availability: str = "unknown"
    degraded: bool = False
    warnings: list[str] = field(default_factory=list)
    considered: list[ProviderDecision] = field(default_factory=list)
    requirements: TaskRequirements = field(default_factory=TaskRequirements)

    def to_dict(self) -> dict[str, Any]:
        """وصف آمن للعرض والسجلات (بلا المحوّل ولا أي مفتاح)."""
        return {
            "selected": self.name,
            "mode": self.mode,
            "reason": self.reason,
            "availability": self.availability,
            "degraded": self.degraded,
            "warnings": list(self.warnings),
            "requirements": self.requirements.to_dict(),
            "considered": [d.to_dict() for d in self.considered],
        }


def provider_priority(cfg: ProviderConfig) -> float:
    """أولوية المزود من خيار `priority` (الأصغر أولاً)؛ الافتراضي 100."""
    value = cfg.options.get("priority", DEFAULT_PRIORITY)
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return DEFAULT_PRIORITY
    return float(value)


class ProviderRouter:
    """يختار مزوداً مناسباً لكل طلب من المزودين المسجَّلين ديناميكياً.

    `registry`: `ProviderRegistry`. `health`: `ProviderHealthMonitor` اختياري؛
    بدونه تُعدّ كل حالات التوفر مجهولة فيبقى الاختيار بالإعدادات والقدرات.
    """

    def __init__(self, registry, health=None,
                 outcomes: OutcomeLog | None = None,
                 retry_ledger: RetryLedger | None = None,
                 rate_gate: RateLimitGate | None = None) -> None:
        self.registry = registry
        self.health = health
        # (B108) نتائج الطلبات الفعلية؛ الافتراضي سجل العملية المشترك.
        self.outcomes = DEFAULT_OUTCOME_LOG if outcomes is None else outcomes
        # (B110) سجل الطلبات المُعاد محاولتها وبوابة حدود الاستخدام.
        self.retry_ledger = (DEFAULT_RETRY_LEDGER if retry_ledger is None
                             else retry_ledger)
        self.rate_gate = DEFAULT_RATE_GATE if rate_gate is None else rate_gate

    # ------------------------------------------------------------ حالة التوفر
    def _health_states(self) -> tuple[dict[str, dict[str, Any]], bool]:
        """حالة كل مزود من B106 بلا اتصال. (الحالات، هل قُرئت بنجاح)."""
        if self.health is None:
            return {}, True
        try:
            snap = self.health.snapshot()
            return {p["name"]: p for p in snap.get("providers", [])}, True
        except Exception as exc:  # noqa: BLE001
            # حالة التوفر معلومة مساعدة: فشل قراءتها لا يوقف الاختيار.
            logger.warning("provider router: health unreadable: %s",
                           type(exc).__name__)
            return {}, False

    # ------------------------------------------------------------ التقييم
    def _evaluate(self, cfg: ProviderConfig, adapter: ProviderAdapter | None,
                  req: TaskRequirements, state: dict[str, Any] | None,
                  health_ok: bool) -> ProviderDecision:
        decision = ProviderDecision(
            name=cfg.name, kind=cfg.kind,
            label=(adapter.label if adapter else cfg.label) or cfg.name,
            enabled=cfg.enabled, is_default=cfg.is_default,
            priority=provider_priority(cfg))

        if not health_ok:
            decision.notes.append(N_HEALTH_UNREADABLE)
        if state:
            decision.availability = state.get("availability", "unknown")
            decision.status = state.get("status", "unchecked")
            decision.retry_after_seconds = state.get("retry_after_seconds")
        decision.tier = _TIER.get(decision.availability, 0)

        if adapter is None:
            decision.excluded_by.append(R_KIND_UNREGISTERED)
        if not cfg.enabled:
            decision.excluded_by.append(R_DISABLED)
        if adapter is None:
            decision.eligible = False
            return decision

        if not adapter.is_configured():
            decision.excluded_by.append(R_NOT_CONFIGURED)
        caps = adapter.capabilities
        if not caps.text:
            decision.excluded_by.append(R_NO_TEXT)
        if req.vision != NEED_NONE and not caps.vision:
            if req.vision == NEED_REQUIRED:
                decision.excluded_by.append(R_NO_VISION)
            else:
                decision.notes.append(N_VISION_MISSING)
                decision.preference_misses += 1
        if req.tools != NEED_NONE and not caps.tools:
            if req.tools == NEED_REQUIRED:
                decision.excluded_by.append(R_NO_TOOLS)
            else:
                decision.notes.append(N_TOOLS_MISSING)
                decision.preference_misses += 1

        if decision.tier == 1:
            decision.notes.append(N_LIMITED)
        elif decision.tier == 2:
            decision.notes.append(N_UNAVAILABLE)

        decision.eligible = not decision.excluded_by
        return decision

    def evaluate_all(self, requirements: TaskRequirements | None = None
                     ) -> list[ProviderDecision]:
        """قرار كل مزود مسجَّل مرتّباً (الأنسب أولاً، ثم المستبعدون)."""
        req = requirements or TaskRequirements()
        states, health_ok = self._health_states()
        out = [self._evaluate(cfg, adapter, req, states.get(cfg.name),
                              health_ok)
               for cfg, adapter in self.registry.adapters()]
        out.sort(key=lambda d: (not d.eligible, d.sort_key()))
        return out

    # ------------------------------------------------------------ الاختيار
    def select(self, requirements: TaskRequirements | None = None, *,
               name: str | None = None) -> ProviderSelection:
        """يختار المزود المناسب. يرفع `ProviderNotFound` أو `ProviderDisabled`
        أو `NoSuitableProvider` ولا يختار بصمت مزوداً غير مطلوب."""
        req = requirements or TaskRequirements()
        self.registry.ensure_seeded()
        decisions = self.evaluate_all(req)
        by_name = {d.name: d for d in decisions}
        adapters = {cfg.name: (cfg, adapter)
                    for cfg, adapter in self.registry.adapters()}

        if name:
            return self._select_pinned(
                name.strip().lower(), MODE_EXPLICIT, req, decisions,
                by_name, adapters)

        env_name = os.getenv("IDRICI_PROVIDER", "").strip().lower()
        if env_name:
            if env_name in adapters:
                return self._select_pinned(
                    env_name, MODE_OPERATOR, req, decisions, by_name,
                    adapters)
            if env_name in {k["kind"] for k in adapter_kinds()}:
                # توافق ما قبل B105: اسم النوع يكفي دون صف إعدادات.
                return self._select_kind_only(env_name, req, decisions)
            # اسم مجهول: يُكمل إلى الاختيار التلقائي كما في B105.

        return self._select_auto(req, decisions, adapters)

    # ---- اختيار صريح أو من المشغّل
    def _select_pinned(self, name: str, mode: str, req: TaskRequirements,
                       decisions: list[ProviderDecision],
                       by_name: dict[str, ProviderDecision],
                       adapters: dict) -> ProviderSelection:
        if name not in by_name:
            raise ProviderNotFound(f"مزود غير مسجّل: {name}")
        cfg, adapter = adapters[name]
        decision = by_name[name]
        if adapter is None:
            raise ProviderNotFound(f"نوع المحوّل غير مسجّل: {cfg.kind}")
        if mode == MODE_EXPLICIT and not cfg.enabled:
            raise ProviderDisabled(f"المزود معطَّل: {cfg.name}")

        # التعطيل مسموح للمشغّل (B105)، وضعف الإعداد يظهر عند `generate`
        # برسالته الدقيقة كما في B105؛ المستبعِد هنا هو القدرة المطلوبة فقط.
        blockers = [c for c in decision.excluded_by
                    if c not in (R_DISABLED, R_NOT_CONFIGURED)]
        if blockers:
            who = "المحدَّد" if mode == MODE_EXPLICIT else "المحدَّد بـ IDRICI_PROVIDER"
            raise NoSuitableProvider(
                f"المزود {who} ({name}) لا يطابق المهمة: "
                + "؛ ".join(REASON_MESSAGES[c] for c in blockers),
                decisions)

        warnings = [REASON_MESSAGES[c] for c in decision.notes]
        if R_NOT_CONFIGURED in decision.excluded_by:
            warnings.append(REASON_MESSAGES[R_NOT_CONFIGURED])
        who = "طلب صريح" if mode == MODE_EXPLICIT else "اختيار المشغّل"
        return ProviderSelection(
            adapter=adapter, name=name, mode=mode,
            reason=f"{who}: {name}", availability=decision.availability,
            degraded=decision.tier > 0, warnings=warnings,
            considered=decisions, requirements=req)

    def _select_kind_only(self, kind: str, req: TaskRequirements,
                          decisions: list[ProviderDecision]
                          ) -> ProviderSelection:
        # `resolve()` يبني المحوّل لاسم النوع دون صف إعدادات (سلوك B105).
        adapter = self.registry.resolve()
        caps = adapter.capabilities
        blockers = []
        if req.vision == NEED_REQUIRED and not caps.vision:
            blockers.append(R_NO_VISION)
        if req.tools == NEED_REQUIRED and not caps.tools:
            blockers.append(R_NO_TOOLS)
        if blockers:
            raise NoSuitableProvider(
                f"المزود المحدَّد بـ IDRICI_PROVIDER ({kind}) لا يطابق "
                "المهمة: " + "؛ ".join(REASON_MESSAGES[c] for c in blockers),
                decisions)
        return ProviderSelection(
            adapter=adapter, name=adapter.name, mode=MODE_OPERATOR,
            reason=f"اختيار المشغّل بنوع المحوّل: {kind}",
            considered=decisions, requirements=req)

    # ---- اختيار تلقائي
    def _select_auto(self, req: TaskRequirements,
                     decisions: list[ProviderDecision],
                     adapters: dict) -> ProviderSelection:
        eligible = [d for d in decisions if d.eligible]
        if not eligible:
            if not any(a is not None for _, a in adapters.values()):
                return self._select_legacy(req, decisions)
            raise NoSuitableProvider(
                "لا يوجد مزود يطابق متطلبات المهمة: " + self._summary(
                    decisions), decisions)

        best = eligible[0]  # evaluate_all رتّبهم بمفتاح الترتيب
        _, adapter = adapters[best.name]
        warnings = [REASON_MESSAGES[c] for c in best.notes
                    if c != N_HEALTH_UNREADABLE]
        degraded = best.tier > 0
        if degraded:
            warnings.append(
                "لا يوجد مزود أفضل حالاً الآن؛ اختير الأقل سوءاً")
        return ProviderSelection(
            adapter=adapter, name=best.name, mode=MODE_AUTO,
            reason=self._auto_reason(best, len(eligible)),
            availability=best.availability, degraded=degraded,
            warnings=warnings, considered=decisions, requirements=req)

    def _select_legacy(self, req: TaskRequirements,
                       decisions: list[ProviderDecision]) -> ProviderSelection:
        """لا نوع مسجَّل لأي صف: الحل القديم من B105 (الافتراضي ثم Groq)."""
        adapter = self.registry.resolve()
        caps = adapter.capabilities
        if (req.vision == NEED_REQUIRED and not caps.vision) or (
                req.tools == NEED_REQUIRED and not caps.tools):
            raise NoSuitableProvider(
                "لا يوجد مزود يطابق متطلبات المهمة", decisions)
        return ProviderSelection(
            adapter=adapter, name=adapter.name, mode=MODE_LEGACY,
            reason="لا مزود مسجَّل صالح؛ استُخدم الافتراضي القديم",
            considered=decisions, requirements=req)

    @staticmethod
    def _auto_reason(best: ProviderDecision, eligible_count: int) -> str:
        parts = ["المزود الافتراضي" if best.is_default
                 else f"الأعلى أولوية ({best.priority:g})"]
        parts.append({0: "متاح أو مجهول الحالة", 1: "محدود الاستخدام حالياً",
                      2: "غير متاح حسب آخر فحص"}[best.tier])
        if eligible_count > 1:
            parts.append(f"من بين {eligible_count} مزودات صالحة")
        return f"{best.name}: " + "، ".join(parts)

    @staticmethod
    def _summary(decisions: list[ProviderDecision]) -> str:
        return "؛ ".join(
            f"{d.name} ({'، '.join(REASON_MESSAGES.get(c, c) for c in d.excluded_by)})"
            for d in decisions if d.excluded_by) or "لا مزودات مسجّلة"

    # ------------------------------------------------------------ بديل عند الفشل (B109)
    # يختار فقط: لا يرسل أي طلب ولا يعيد المحاولة، وإعادة النتيجة للمحرك
    # لينفّذ لاحقاً. القواعد الكاملة في `fallback.py`.
    def fallback_for(self, selection: ProviderSelection,
                     outcome: CallOutcome,
                     exclude: tuple[str, ...] = ()) -> FallbackSelection:
        """بعد فشل `outcome` على `selection`: أي مزود آخر يصلح لاستلام الطلب؟

        لا يرفع استثناء لغياب البديل؛ تُعاد نتيجة `found=False` بسببها.
        `exclude` (B110): أسماء مزودين يُستبعدون إضافةً (فشلوا في الطلب نفسه
        أو ينتظرون حدّ استخدام)؛ الافتراضي فارغ فيبقى سلوك B109 كما هو.
        """
        req = selection.requirements
        failed = selection.name

        def result(code: str, **extra: Any) -> FallbackSelection:
            return FallbackSelection(
                found=code == FB_SELECTED, failed_provider=failed,
                failure_kind=outcome.failure_kind, reason_code=code,
                reason=FALLBACK_MESSAGES[code], requirements=req, **extra)

        if outcome.ok:
            return result(FB_NOT_A_FAILURE)
        # اختيار المستخدم (صريح أو IDRICI_PROVIDER أو الحل القديم) لا يُبدَّل.
        if selection.mode != MODE_AUTO:
            return result(FB_PINNED)

        self.registry.ensure_seeded()
        adapters = {cfg.name: adapter
                    for cfg, adapter in self.registry.adapters()}
        considered: list[ProviderDecision] = []
        for decision in self.evaluate_all(req):
            decision = dataclasses.replace(
                decision, excluded_by=list(decision.excluded_by),
                notes=list(decision.notes))
            if decision.name == failed:
                decision.excluded_by.append(R_FAILED_PROVIDER)
            elif decision.name in exclude:
                decision.excluded_by.append(R_RETRY_EXCLUDED)
            if decision.tier > 0:
                decision.excluded_by.append(R_NOT_AVAILABLE_NOW)
            decision.eligible = not decision.excluded_by
            considered.append(decision)

        # `evaluate_all` رتّبهم بمفتاح B107؛ الأول الصالح هو الأنسب.
        best = next((d for d in considered if d.eligible), None)
        if best is None or adapters.get(best.name) is None:
            return result(FB_NO_ALTERNATIVE, considered=considered)

        logger.info("provider router: fallback %s -> %s (%s)", failed,
                    best.name, outcome.failure_kind)
        return result(
            FB_SELECTED, name=best.name, adapter=adapters[best.name],
            availability=best.availability, considered=considered,
            warnings=[REASON_MESSAGES[c] for c in best.notes
                      if c != N_HEALTH_UNREADABLE])

    async def execute_planned(self, selection: ProviderSelection,
                              messages: list[dict[str, Any]],
                              tools: list[dict[str, Any]] | None = None
                              ) -> tuple[CallOutcome, FallbackSelection | None]:
        """ينفّذ الطلب مرة واحدة؛ عند الفشل يُعاد معه البديل المختار.

        الثاني `None` عند النجاح. لا يُرسَل أي طلب إلى البديل: تنفيذه
        وإعادة المحاولة قرار المرحلة التالية.
        """
        outcome = await self.execute(selection, messages, tools)
        if outcome.ok:
            return outcome, None
        return outcome, self.fallback_for(selection, outcome)

    # ------------------------------------------------------------ إعادة المحاولة (B110)
    # الوحدة والقواعد في `retry.py`. الطلب يحمل معرّفاً فريداً؛ الحدّ الأقصى
    # للمحاولات من `RetryPolicy` (أو متغيرات `IDRICI_RETRY_*`)؛ العمليات
    # الحساسة لا تُعاد تلقائياً؛ والحالة متاحة لمحرك المهام بـ `retry_status`.
    async def execute_with_retry(
            self, selection: ProviderSelection,
            messages: list[dict[str, Any]],
            tools: list[dict[str, Any]] | None = None, *,
            request_id: str | None = None, task_id: str | None = None,
            safety: str = SAFETY_READ_ONLY,
            policy: RetryPolicy | None = None,
            verifier: Verifier | None = None,
            approved: bool = False) -> RetryResult:
        """ينفّذ الطلب مع إعادة محاولة آمنة ويعيد `RetryResult` (لا يرفع أخطاء
        المزود؛ `unwrap()` يرفع الاستثناء الأصلي عند الحاجة)."""
        return await RetryExecutor(
            self, ledger=self.retry_ledger, gate=self.rate_gate,
            policy=policy).run(
                selection, messages, tools, request_id=request_id,
                task_id=task_id, safety=safety, verifier=verifier,
                approved=approved)

    def retry_status(self, request_id: str) -> dict[str, Any] | None:
        """حالة طلب بمعرّفه: محاولاته ونتائجها والمزود المستخدم، أو None."""
        return self.retry_ledger.status(request_id)

    def retry_status_for_task(self, task_id: str) -> list[dict[str, Any]]:
        """حالة كل طلبات مهمة ما (لمحرك المهام)."""
        return self.retry_ledger.for_task(task_id)

    def recent_retries(self, limit: int = 20) -> list[dict[str, Any]]:
        """أحدث الطلبات تحديثاً. وصف آمن بلا ردّ المزود ولا أي سر."""
        return self.retry_ledger.recent(limit)

    # ------------------------------------------------------------ حالة الطلبات (B108)
    # معرفة ما حدث للطلب الفعلي فقط: لا تؤثر في `select` ولا ترتيبه، ولا تعيد
    # محاولة ولا تنتقل إلى بديل (أجزاء لاحقة تبني على هذه المعلومة).
    async def execute(self, selection_or_adapter: Any,
                      messages: list[dict[str, Any]],
                      tools: list[dict[str, Any]] | None = None
                      ) -> CallOutcome:
        """ينفّذ الطلب على المزود المختار ويعيد `CallOutcome` (نجاح أو فشل
        بفئته) ويسجّله. يقبل `ProviderSelection` أو المحوّل مباشرة."""
        provider = getattr(selection_or_adapter, "adapter",
                           selection_or_adapter)
        return await attempt_call(provider, messages, tools,
                                  log=self.outcomes)

    def record_outcome(self, outcome: CallOutcome) -> None:
        """يسجّل نتيجة طلب نُفّذ خارج `execute` (مثل مواضع الاستدعاء القائمة)."""
        self.outcomes.record(outcome)

    def last_outcome(self, name: str) -> CallOutcome | None:
        """آخر نتيجة طلب فعلي لمزود، أو None إن لم يُنفَّذ له طلب."""
        return self.outcomes.last(name)

    def call_status(self, name: str) -> dict[str, Any]:
        """حالة آخر طلب فعلي لمزود: success أو failed (مع الفئة والسبب) أو
        none. وصف آمن بلا أي نص مزود أو سر."""
        outcome = self.outcomes.last(name)
        if outcome is None:
            return {"provider": name, "status": STATUS_NONE, "ok": None,
                    "failure_kind": "", "message": "لم يُنفَّذ طلب بعد"}
        return outcome.to_dict()

    # ------------------------------------------------------------ للعرض
    def preview(self, requirements: TaskRequirements | None = None, *,
                name: str | None = None) -> dict[str, Any]:
        """ماذا كان سيُختار الآن؟ دون أي طلب شبكة ولا أي أثر جانبي."""
        try:
            return self.select(requirements, name=name).to_dict()
        except NoSuitableProvider as exc:
            return {"selected": None, **exc.to_dict(),
                    "requirements": (requirements
                                     or TaskRequirements()).to_dict()}

    # ------------------------------------------------------------ للتوجيه
    def route_for(self, classification: dict[str, Any],
                  requirements: TaskRequirements | None = None
                  ) -> dict[str, Any]:
        """قرار التوجيه من نتيجة تصنيف التنفيذ (B111). قراءة فقط.

        `classification`: ناتج `LocalityClassifier.classify`. المهمة المحلية
        بلا مزود (`provider` = None ولا يُسأل السجل)؛ والتي تحتاج نموذجاً
        لغوياً تُعاين المزود الذي كان سيُختار الآن بلا أي طلب شبكة. أي مزود
        مسجَّل يصلح؛ لا قائمة ثابتة. لا يُنفَّذ شيء هنا.
        """
        route = classification.get("route")
        if route not in ("local", "api", "mixed"):
            raise ValueError("classification.route must be local/api/mixed")
        needs_provider = bool(classification.get("needs_provider"))
        provider = (self.preview(requirements) if needs_provider else None)
        return {
            "route": route,
            "provider_required": needs_provider,
            "provider": provider,
            "provider_available": (None if provider is None
                                   else provider.get("selected") is not None),
            "network_tools_required": bool(
                classification.get("needs_network_tools")),
            "local_units": list(classification.get("local_units") or []),
            "api_units": list(classification.get("api_units") or []),
            "mixed_units": list(classification.get("mixed_units") or []),
            "executed": False,
        }

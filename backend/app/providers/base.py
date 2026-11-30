"""الواجهة الموحدة لمحولات مزودي الذكاء الاصطناعي (B105).

العقل (الوكيل والمحادثة والتعلّم) يتعامل مع `ProviderAdapter.generate` فقط،
ولا يعرف أي مزود يقف خلفه. لكل مزود محوّل مستقل يترجم الاتصال بواجهته
الخاصة (صيغة الرسائل والمصادقة والنموذج والصور) إلى هذه الواجهة الواحدة.

لا توجد هنا قائمة مزودين ثابتة: المزودون صفوف إعدادات في قاعدة البيانات،
وأنواع المحوّلات تُسجَّل في `registry.register_adapter_kind`.
"""
from __future__ import annotations

import json
import os
import re
from abc import ABC, abstractmethod
from dataclasses import dataclass, field
from typing import Any

# اسم المزود: معرّف قصير ثابت (يظهر في الردود وفي المسارات).
NAME_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,39}$")
# اسم متغير البيئة الذي يُقرأ منه المفتاح (لا المفتاح نفسه).
ENV_NAME_RE = re.compile(r"^[A-Z][A-Z0-9_]{0,63}$")

MAX_LABEL_CHARS = 80
MAX_MODEL_CHARS = 120
MAX_URL_CHARS = 300
MAX_OPTIONS_JSON_CHARS = 1000

# أسرار الخادم التي لا يجوز لأي مزود مخصّص قراءتها كمفتاح له؛ وإلا أمكن
# توجيه مفتاح آخر إلى عنوان خارجي. تُضاف إليها مفاتيح الأنواع المسجّلة.
RESERVED_ENV_NAMES = frozenset({
    "IDRICI_API_KEY",
    "GITHUB_TOKEN",
    "RENDER_API_KEY",
})


class ProviderError(RuntimeError):
    """فشل في الاتصال بمزود أو في تهيئته (يُلتقط كأي خطأ نموذج).

    (B106) يحمل اختيارياً `status_code` ورؤوس الحدود `rate_headers` (رؤوس
    الحصص و`Retry-After` فقط، لا رؤوس المصادقة) ليتمكن رصد الصحة من تصنيف
    الرفض الفعلي دون تحليل نص الرسالة. تبقى القيمتان `None` حين لا تتوفران.
    """

    status_code: int | None = None
    rate_headers: dict[str, str] | None = None
    # (B108) فئة الفشل حين يعرفها المحوّل ولا يكفي رمز HTTP لتحديدها
    # (مثل رد ناجح بلا محتوى). القيم في `call_outcome.FAILURE_KINDS`؛
    # `None` = يُستنتج التصنيف من الاستثناء نفسه.
    failure_kind: str | None = None


class ProviderDisabled(ProviderError):
    """مزود معطَّل لا يُستخدم إلا باختيار صريح من المشغّل."""


class ProviderConfigError(ValueError):
    """إعداد غير صالح (يُحوَّل إلى 400)."""


class ProviderConflict(Exception):
    """تعارض مع الحالة الحالية: اسم مكرر أو حذف المزود الافتراضي (409)."""


class ProviderNotFound(LookupError):
    """مزود غير مسجّل (404)."""


@dataclass(frozen=True)
class ProbeSpec:
    """وصف طلب فحص التوفر لمزود (B106): قراءة بيانات وصفية مجانية فقط.

    لا يُستخدم هنا أي توليد نص ولا أي طلب يستهلك رموزاً. `headers` قد تحوي
    المصادقة، لذلك لا تظهر في `repr` ولا في السجلات أبداً.
    """

    url: str
    method: str = "GET"
    headers: dict[str, str] = field(default_factory=dict, repr=False)


@dataclass(frozen=True)
class ProviderCapabilities:
    """ما يدعمه المحوّل فعلاً، لتعرف بقية الطبقات دون افتراض."""

    text: bool = True
    vision: bool = False
    # استدعاء الأدوات الأصلي للمزود: لا يُدعم بعد في أي محوّل؛ الوكيل يحلّل
    # نصّ الرد بنفسه كما كان.
    tools: bool = False

    def to_dict(self) -> dict[str, bool]:
        return {"text": self.text, "vision": self.vision, "tools": self.tools}


@dataclass
class ProviderConfig:
    """إعدادات مزود واحد كما تُحفظ. لا تحوي المفتاح السري أبداً."""

    name: str
    kind: str
    label: str = ""
    enabled: bool = True
    is_default: bool = False
    model: str = ""
    vision_model: str = ""
    base_url: str = ""
    # اسم متغير البيئة الحامل للمفتاح؛ فارغ = المتغير الافتراضي للنوع.
    api_key_env: str = ""
    options: dict[str, Any] = field(default_factory=dict)
    created: float = 0.0
    updated: float = 0.0


class ProviderAdapter(ABC):
    """محوّل مزود: واجهة واحدة مهما اختلفت واجهة API خلفها."""

    # ---- تعريف النوع (تضبطه الأصناف الفرعية) ----
    kind: str = ""
    default_label: str = ""
    default_api_key_env: str = ""
    model_env: str = ""            # متغير بيئة قديم للنموذج (توافق مع ما سبق)
    vision_model_env: str = ""
    default_model: str = ""
    default_vision_model: str = ""
    allows_base_url: bool = False
    requires_base_url: bool = False
    # مزود محلي بلا شبكة (كالتجريبي): يُعدّ متاحاً دون أي اتصال (B106).
    local_only: bool = False
    # الخيارات المسموحة لهذا النوع: الاسم ← (الأدنى، الأعلى).
    # `priority` (B107): أولوية المزود لمحرك الاختيار، الأصغر أولاً (الافتراضي 100).
    allowed_options: dict[str, tuple[float, float]] = {
        "temperature": (0.0, 2.0),
        "timeout": (5.0, 180.0),
        "priority": (0.0, 1000.0),
    }

    def __init__(self, config: ProviderConfig) -> None:
        self.config = config

    # ---- هوية وإعداد ----
    @property
    def name(self) -> str:
        return self.config.name

    @property
    def label(self) -> str:
        return self.config.label or self.default_label or self.config.name

    def key_env_name(self) -> str:
        return self.config.api_key_env or self.default_api_key_env

    def api_key(self) -> str | None:
        env = self.key_env_name()
        return (os.getenv(env) or None) if env else None

    def effective_model(self) -> str:
        return (
            self.config.model
            or (os.getenv(self.model_env) if self.model_env else "")
            or self.default_model
        )

    def effective_vision_model(self) -> str:
        return (
            self.config.vision_model
            or (os.getenv(self.vision_model_env)
                if self.vision_model_env else "")
            or self.default_vision_model
        )

    def option(self, key: str, default: float) -> float:
        value = self.config.options.get(key, default)
        return value if isinstance(value, (int, float)) else default

    def is_configured(self) -> bool:
        """هل اكتملت المتطلبات المحلية (مفتاح وعنوان)؟ دون أي اتصال."""
        return bool(self.api_key())

    @property
    def capabilities(self) -> ProviderCapabilities:
        return ProviderCapabilities()

    def health_probe(self) -> ProbeSpec | None:
        """طلب فحص التوفر المجاني لهذا النوع (B106).

        الافتراضي لأي نوع جديد: قراءة `base_url` بلا مصادقة إن وُجد (لا يُرسَل
        أي مفتاح إلى عنوان غير معروف)، وإلا `None` فيُسجَّل «بلا فحص». تتجاوزه
        المحوّلات التي تعرف نقطة بيانات وصفية مجانية (قائمة النماذج مثلاً).
        """
        if self.config.base_url:
            return ProbeSpec(url=self.config.base_url)
        return None

    # ---- الواجهة الموحدة ----
    @abstractmethod
    async def generate(
        self,
        messages: list[dict[str, Any]],
        tools: list[dict[str, Any]] | None = None,
    ) -> dict[str, Any]:
        """يعيد دائماً {"text", "tool_calls", "provider"} مهما كان المزود."""

    def result(self, text: str, **extra: Any) -> dict[str, Any]:
        # C6: تصحيح كتابة اسم الوكيل العربي فقط؛ لا تغيير لأسلوب الإجابة.
        from app.models.model_provider import normalize_agent_name

        out: dict[str, Any] = {
            "text": normalize_agent_name(text),
            "tool_calls": [],
            "provider": self.config.name,
        }
        out.update(extra)
        return out

    def describe(self) -> dict[str, Any]:
        """وصف عام آمن: لا يحوي المفتاح ولا قيمة أي متغير بيئة."""
        cfg = self.config
        return {
            "name": cfg.name,
            "kind": cfg.kind,
            "label": self.label,
            "enabled": cfg.enabled,
            "is_default": cfg.is_default,
            "configured": self.is_configured(),
            "model": self.effective_model(),
            "vision_model": self.effective_vision_model(),
            "base_url": cfg.base_url,
            "api_key_env": self.key_env_name(),
            "options": dict(cfg.options),
            "capabilities": self.capabilities.to_dict(),
        }


def options_json(options: dict[str, Any]) -> str:
    return json.dumps(options, ensure_ascii=False, sort_keys=True)

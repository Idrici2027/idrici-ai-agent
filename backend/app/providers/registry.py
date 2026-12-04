"""سجل المزودين: تسجيل وإضافة وإزالة وإدارة دون قائمة ثابتة (B105).

- **أنواع المحوّلات** (`register_adapter_kind`): كل نوع صنف محوّل مستقل. يمكن
  تسجيل نوع جديد من أي مكان دون تعديل هذا الملف. النوع العام
  `openai_compatible` يضيف أي مزود بصيغة OpenAI بالإعداد وحده.
- **المزودون**: صفوف في `provider_settings` تُضاف وتُحذف وتُعدَّل وقت التشغيل.
  عند أول استخدام فقط وعلى جدول فارغ يُزرع Groq (افتراضي ومفعَّل) وGemini
  (اختياري ومعطَّل)؛ وما يُحذف بعد ذلك لا يعود.
- `resolve()` يعيد محوّلاً واحداً: المحدَّد صراحةً أو الافتراضي. لا توجيه ذكي
  ولا بدائل عند الفشل (يأتيان في أجزاء B106 التالية). مراقبة التوفر والصحة
  (الجزء 1 من B106) في `health.py` و`connectivity.py` وتقرأ السجل عبر `adapters()`.
"""
from __future__ import annotations

import json
import os
from typing import Any
from urllib.parse import urlparse

from app.providers import settings_store
from app.providers.base import (
    ENV_NAME_RE,
    MAX_LABEL_CHARS,
    MAX_MODEL_CHARS,
    MAX_OPTIONS_JSON_CHARS,
    MAX_URL_CHARS,
    NAME_RE,
    RESERVED_ENV_NAMES,
    ProviderAdapter,
    ProviderConfig,
    ProviderConfigError,
    ProviderConflict,
    ProviderDisabled,
    ProviderNotFound,
    options_json,
)
from app.providers.gemini_adapter import GeminiAdapter
from app.providers.groq_adapter import GroqAdapter
from app.providers.mock_adapter import MockAdapter
from app.providers.openai_compatible_adapter import OpenAICompatibleAdapter
from app.providers.openrouter_adapter import OpenRouterAdapter

# المزود الأساسي الافتراضي.
DEFAULT_PROVIDER_NAME = "groq"

_KINDS: dict[str, type[ProviderAdapter]] = {}


def register_adapter_kind(cls: type[ProviderAdapter], *,
                          replace: bool = False) -> None:
    """يسجّل نوع محوّل جديداً؛ يرفض التكرار ما لم يُطلب الاستبدال."""
    if not (isinstance(cls, type) and issubclass(cls, ProviderAdapter)):
        raise ProviderConfigError("المحوّل يجب أن يرث ProviderAdapter")
    if not NAME_RE.match(cls.kind or ""):
        raise ProviderConfigError("نوع المحوّل غير صالح")
    if cls.kind in _KINDS and not replace:
        raise ProviderConflict(f"نوع المحوّل مسجّل مسبقاً: {cls.kind}")
    _KINDS[cls.kind] = cls


def unregister_adapter_kind(kind: str) -> bool:
    return _KINDS.pop(kind, None) is not None


def adapter_kinds() -> list[dict[str, Any]]:
    """الأنواع المسجّلة وما يقبله كل نوع من إعدادات."""
    return [
        {
            "kind": k,
            "label": c.default_label or k,
            "api_key_env": c.default_api_key_env,
            "allows_base_url": c.allows_base_url,
            "requires_base_url": c.requires_base_url,
            "options": sorted(c.allowed_options),
        }
        for k, c in sorted(_KINDS.items())
    ]


for _cls in (GroqAdapter, GeminiAdapter, OpenRouterAdapter,
             OpenAICompatibleAdapter, MockAdapter):
    register_adapter_kind(_cls)


def _reserved_env_names() -> set[str]:
    reserved = set(RESERVED_ENV_NAMES)
    reserved.update(c.default_api_key_env for c in _KINDS.values()
                    if c.default_api_key_env)
    return reserved


def _clean_text(value: Any, field: str, limit: int) -> str:
    if value is None:
        return ""
    if not isinstance(value, str):
        raise ProviderConfigError(f"{field} يجب أن يكون نصاً")
    value = value.strip()
    if len(value) > limit:
        raise ProviderConfigError(f"{field} أطول من {limit} حرفاً")
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in value):
        raise ProviderConfigError(f"{field} يحوي محارف تحكم")
    return value


def _clean_url(kind_cls: type[ProviderAdapter], value: Any) -> str:
    url = _clean_text(value, "base_url", MAX_URL_CHARS)
    if not url:
        if kind_cls.requires_base_url:
            raise ProviderConfigError("base_url مطلوب لهذا النوع")
        return ""
    if not kind_cls.allows_base_url:
        raise ProviderConfigError("هذا النوع لا يقبل base_url (عنوانه ثابت)")
    parsed = urlparse(url)
    host = parsed.hostname or ""
    local = host in {"localhost", "127.0.0.1", "::1"}
    if parsed.scheme != "https" and not (parsed.scheme == "http" and local):
        raise ProviderConfigError("base_url يجب أن يبدأ بـ https://")
    if not host or parsed.username or parsed.password:
        raise ProviderConfigError("base_url غير صالح")
    if parsed.query or parsed.fragment:
        raise ProviderConfigError("base_url لا يقبل استعلاماً ولا مقطعاً")
    return url.rstrip("/")


def _clean_key_env(kind_cls: type[ProviderAdapter], value: Any) -> str:
    env = _clean_text(value, "api_key_env", 64)
    if not env:
        return ""
    if not ENV_NAME_RE.match(env):
        raise ProviderConfigError("api_key_env اسم متغير بيئة غير صالح")
    own = kind_cls.default_api_key_env
    if env != own and (env.startswith("IDRICI_")
                       or env in _reserved_env_names()):
        raise ProviderConfigError(
            "api_key_env محجوز لسر آخر في الخادم؛ استخدم متغيراً خاصاً بالمزود")
    return env


def _clean_options(kind_cls: type[ProviderAdapter], value: Any) -> dict:
    if value is None:
        return {}
    if not isinstance(value, dict):
        raise ProviderConfigError("options يجب أن يكون كائناً")
    clean: dict[str, Any] = {}
    for key, val in value.items():
        bounds = kind_cls.allowed_options.get(key)
        if bounds is None:
            raise ProviderConfigError(f"خيار غير مدعوم لهذا النوع: {key}")
        if isinstance(val, bool) or not isinstance(val, (int, float)):
            raise ProviderConfigError(f"الخيار {key} يجب أن يكون رقماً")
        if not bounds[0] <= val <= bounds[1]:
            raise ProviderConfigError(
                f"الخيار {key} خارج المدى {bounds[0]}–{bounds[1]}")
        clean[key] = val
    if len(options_json(clean)) > MAX_OPTIONS_JSON_CHARS:
        raise ProviderConfigError("options أكبر من الحدّ")
    return clean


class ProviderRegistry:
    """إدارة المزودين وحل المحوّل المطلوب، فوق `ProviderSettings`."""

    def __init__(self, store) -> None:
        self.settings = settings_store.ProviderSettings(store)

    # ------------------------------------------------------------ زرع أولي
    def ensure_seeded(self) -> None:
        """تهيئة Groq وGemini وOpenRouter، وإزالة FortyTwo مرة واحدة.

        Groq يبقى الافتراضي. لا يعاد إنشاء مزود حذفه المستخدم بعد التهيئة.
        """
        if not self.settings.count():
            self.settings.insert(
                ProviderConfig(name="groq", kind="groq", label="Groq",
                               enabled=True),
                make_default=True, only_if_empty=True)
            self.settings.insert(
                ProviderConfig(name="gemini", kind="gemini",
                               label="Google Gemini", enabled=True))
            self.settings.insert(
                ProviderConfig(name="openrouter", kind="openrouter",
                               label="OpenRouter (مجاني فقط)", enabled=True,
                               model="deepseek/deepseek-v4.1-flash-1017:free"))
            self.settings.set_meta_once("builtin_providers_v3", "1")
            return

        # ترحيل آمن لقواعد البيانات الحالية: حذف FortyTwo وإضافة OpenRouter.
        # لا نمس Groq الافتراضي أو إعداد Gemini أو أي مزود مخصص آخر.
        migration = "builtin_providers_v3"
        if self.settings.get_meta(migration) is None:
            if self.settings.get_meta("builtin_providers_v2") is None:
                if self.settings.get("gemini") is not None:
                    self.settings.update("gemini", {"enabled": True})
            self.settings.delete("fortytwo")
            if self.settings.get("openrouter") is None:
                self.settings.insert(
                    ProviderConfig(
                        name="openrouter", kind="openrouter",
                        label="OpenRouter (مجاني فقط)", enabled=True,
                        model="deepseek/deepseek-v4.1-flash-1017:free"))
            self.settings.set_meta_once(migration, "1")

    # ------------------------------------------------------------ بناء
    @staticmethod
    def _adapter(cfg: ProviderConfig) -> ProviderAdapter:
        cls = _KINDS.get(cfg.kind)
        if cls is None:
            raise ProviderNotFound(f"نوع المحوّل غير مسجّل: {cfg.kind}")
        return cls(cfg)

    def _config(self, name: str) -> ProviderConfig:
        cfg = self.settings.get(name)
        if cfg is None:
            raise ProviderNotFound(f"مزود غير مسجّل: {name}")
        return cfg

    # ------------------------------------------------------------ قراءة
    def list(self) -> list[dict[str, Any]]:
        self.ensure_seeded()
        out = []
        for cfg in self.settings.list_all():
            cls = _KINDS.get(cfg.kind)
            if cls is None:
                out.append({"name": cfg.name, "kind": cfg.kind,
                            "label": cfg.label, "enabled": cfg.enabled,
                            "is_default": cfg.is_default,
                            "configured": False, "kind_available": False})
            else:
                info = cls(cfg).describe()
                info["kind_available"] = True
                out.append(info)
        return out

    def get(self, name: str) -> dict[str, Any]:
        self.ensure_seeded()
        info = self._adapter(self._config(name)).describe()
        info["kind_available"] = True
        return info

    def adapters(self) -> list[tuple[ProviderConfig, ProviderAdapter | None]]:
        """كل المزودين المسجّلين مع محوّلاتهم (None إن لم يُسجَّل نوعهم).

        قراءة فقط؛ تستخدمها مراقبة الصحة (B106) دون الوصول إلى أعضاء خاصة.
        """
        self.ensure_seeded()
        out: list[tuple[ProviderConfig, ProviderAdapter | None]] = []
        for cfg in self.settings.list_all():
            cls = _KINDS.get(cfg.kind)
            out.append((cfg, cls(cfg) if cls else None))
        return out

    def default_name(self) -> str | None:
        self.ensure_seeded()
        cfg = self.settings.get_default()
        return cfg.name if cfg else None

    # ------------------------------------------------------------ إدارة
    def register(self, name: str, kind: str, *, label: str = "",
                 enabled: bool = True, model: str = "",
                 vision_model: str = "", base_url: str = "",
                 api_key_env: str = "", options: dict | None = None,
                 make_default: bool = False) -> dict[str, Any]:
        self.ensure_seeded()
        name = (name or "").strip().lower()
        if not NAME_RE.match(name):
            raise ProviderConfigError(
                "اسم المزود: أحرف لاتينية صغيرة وأرقام و- و_ (حتى 40)")
        cls = _KINDS.get((kind or "").strip().lower())
        if cls is None:
            raise ProviderConfigError(
                "نوع المحوّل غير مسجّل؛ المتاح: "
                + ", ".join(sorted(_KINDS)))
        if make_default and not enabled:
            raise ProviderConfigError("المزود الافتراضي يجب أن يكون مفعَّلاً")
        cfg = ProviderConfig(
            name=name,
            kind=cls.kind,
            label=_clean_text(label, "label", MAX_LABEL_CHARS),
            enabled=bool(enabled),
            model=_clean_text(model, "model", MAX_MODEL_CHARS),
            vision_model=_clean_text(vision_model, "vision_model",
                                     MAX_MODEL_CHARS),
            base_url=_clean_url(cls, base_url),
            api_key_env=_clean_key_env(cls, api_key_env),
            options=_clean_options(cls, options),
        )
        if not self.settings.insert(cfg, make_default=make_default):
            raise ProviderConflict(f"المزود موجود مسبقاً: {name}")
        return self.get(name)

    def update(self, name: str, changes: dict[str, Any]) -> dict[str, Any]:
        """تعديل الإعدادات؛ الاسم والنوع لا يتغيّران (احذف وأضف من جديد)."""
        self.ensure_seeded()
        cfg = self._config(name)
        cls = _KINDS.get(cfg.kind)
        if cls is None:
            raise ProviderNotFound(f"نوع المحوّل غير مسجّل: {cfg.kind}")
        clean: dict[str, Any] = {}
        if "label" in changes:
            clean["label"] = _clean_text(changes["label"], "label",
                                         MAX_LABEL_CHARS)
        if "model" in changes:
            clean["model"] = _clean_text(changes["model"], "model",
                                         MAX_MODEL_CHARS)
        if "vision_model" in changes:
            clean["vision_model"] = _clean_text(
                changes["vision_model"], "vision_model", MAX_MODEL_CHARS)
        if "base_url" in changes:
            clean["base_url"] = _clean_url(cls, changes["base_url"])
        if "api_key_env" in changes:
            clean["api_key_env"] = _clean_key_env(cls, changes["api_key_env"])
        if "options" in changes:
            clean["options"] = _clean_options(cls, changes["options"])
        if "enabled" in changes:
            if not isinstance(changes["enabled"], bool):
                raise ProviderConfigError("enabled يجب أن يكون true أو false")
            if not changes["enabled"] and cfg.is_default:
                raise ProviderConflict(
                    "لا يُعطَّل المزود الافتراضي؛ اجعل غيره افتراضياً أولاً")
            clean["enabled"] = changes["enabled"]
        if clean.get("base_url") == "" and cls.requires_base_url:
            raise ProviderConfigError("base_url مطلوب لهذا النوع")
        self.settings.update(name, clean)
        return self.get(name)

    def set_default(self, name: str) -> dict[str, Any]:
        self.ensure_seeded()
        cfg = self._config(name)
        if not cfg.enabled:
            raise ProviderConflict("فعّل المزود قبل جعله افتراضياً")
        if cfg.kind not in _KINDS:
            raise ProviderNotFound(f"نوع المحوّل غير مسجّل: {cfg.kind}")
        self.settings.set_default(name)
        return self.get(name)

    def remove(self, name: str) -> None:
        self.ensure_seeded()
        cfg = self._config(name)
        if cfg.is_default:
            raise ProviderConflict(
                "لا يُحذف المزود الافتراضي؛ اجعل غيره افتراضياً أولاً")
        self.settings.delete(name)

    # ------------------------------------------------------------ الحل
    def resolve(self, name: str | None = None) -> ProviderAdapter:
        """المحوّل الذي يستخدمه العقل.

        الترتيب: `name` الصريح ← متغير `IDRICI_PROVIDER` (اختيار المشغّل،
        ويعمل حتى لو عُطّل المزود، وبلا تسجيل لأنواع groq/gemini/mock كما كان
        قبل B105) ← المزود الافتراضي المحفوظ ← Groq. لا بدائل عند الفشل.
        """
        self.ensure_seeded()
        if name:
            cfg = self._config(name.strip().lower())
            if not cfg.enabled:
                raise ProviderDisabled(f"المزود معطَّل: {cfg.name}")
            return self._adapter(cfg)

        env_name = os.getenv("IDRICI_PROVIDER", "").strip().lower()
        if env_name:
            cfg = self.settings.get(env_name)
            if cfg is not None:
                return self._adapter(cfg)
            if env_name in _KINDS:
                # التوافق مع ما قبل B105: اسم النوع يكفي دون صف إعدادات.
                return self._adapter(
                    ProviderConfig(name=env_name, kind=env_name))
            # اسم مجهول كان يعني Groq سابقاً؛ يُكمل إلى الافتراضي.

        cfg = self.settings.get_default()
        if cfg is not None and cfg.kind in _KINDS:
            return self._adapter(cfg)
        return self._adapter(ProviderConfig(
            name=DEFAULT_PROVIDER_NAME, kind="groq", enabled=True,
            is_default=True))

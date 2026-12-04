"""فهرس النماذج القابلة للاختيار من التطبيق وتوجيه الطلب إلى النموذج المختار.

لا يبني نظاماً موازياً: يقرأ المزودين من `ProviderRegistry` نفسه. كل صف مزود
مسجّل = نموذجه المضبوط (`model`)، ومزود FortyTwo يضيف كل نماذجه الفعلية من
`GET /models` (مخزّنة مؤقتاً). مزود جديد يظهر هنا تلقائياً متى سُجّل نوعه في
`registry.register_adapter_kind` وسُجّل له صف (`POST /providers`) ومفتاحه معبّأ.
الاختيار يُتحقَّق منه دائماً هنا؛ لا يُقبل مزود ولا نموذج غير مسجّلين.
"""
from __future__ import annotations

import dataclasses
import json
import time
from typing import Any, Callable
from urllib.request import Request, urlopen

from app.providers.base import ProviderAdapter
from app.providers.registry import ProviderRegistry

# ترتيب العرض: Groq ثم OpenRouter ثم Gemini ثم أي مزود آخر.
_KIND_ORDER = {"groq": 0, "openrouter": 1, "gemini": 2}
_DISCOVERY_KINDS = {"openrouter"}
_CACHE_TTL = 300.0
_MAX_DISCOVERED = 50
_cache: dict[str, tuple[float, list[str]]] = {}
# النماذج التي يعلن فهرس المزود نفسه أنها تقبل الصور (architecture.input_modalities).
# مصدر الحقيقة هو الفهرس الفعلي، لا اسم النموذج ولا افتراض أن النص يعني رؤية.
_vision_ids: dict[str, set[str]] = {}


class ModelSelectionError(ValueError):
    """اختيار مزود/نموذج غير صالح (يُحوَّل إلى 400 برسالة واضحة)."""


def clear_cache() -> None:
    _cache.clear()
    _vision_ids.clear()


def _accepts_images(item: dict) -> bool:
    arch = item.get("architecture")
    modalities = arch.get("input_modalities") if isinstance(arch, dict) else None
    return isinstance(modalities, list) and "image" in modalities


def _fetch_model_ids(adapter: ProviderAdapter) -> list[str]:
    """`GET {base}/models` بمفتاح المزود؛ يرفع عند أي فشل."""
    probe = adapter.health_probe()
    if probe is None:
        return []
    request = Request(probe.url, headers=dict(probe.headers), method="GET")
    with urlopen(request, timeout=5) as response:  # noqa: S310
        data = json.loads(response.read(2_000_000).decode("utf-8"))
    ids: list[str] = []
    vision: set[str] = set()
    for item in (data.get("data") if isinstance(data, dict) else None) or []:
        mid = item.get("id") if isinstance(item, dict) else None
        # لا نعرض إلا النماذج ذات اللاحقة :free؛ سعر صفر وحده لا يكفي
        # لأن بعض النماذج المجانية السعر تتطلب حساباً ممولاً.
        if (isinstance(mid, str) and mid.endswith(":free")
                and 0 < len(mid) <= 120 and mid not in ids):
            ids.append(mid)
            if _accepts_images(item):
                vision.add(mid)
    ids = ids[:_MAX_DISCOVERED]
    _vision_ids[adapter.name] = {m for m in vision if m in ids}
    return ids


def _models_for(cfg, adapter: ProviderAdapter, fetcher) -> list[str]:
    configured = adapter.effective_model()
    models = ([configured] if configured and cfg.kind != "openrouter" else [])
    if cfg.kind in _DISCOVERY_KINDS:
        now = time.monotonic()
        hit = _cache.get(cfg.name)
        if hit and now - hit[0] < _CACHE_TTL:
            found = hit[1]
        else:
            try:
                found = (fetcher or _fetch_model_ids)(adapter)
            except Exception:  # noqa: BLE001 — الفشل لا يُسقط القائمة
                found = []
            if cfg.kind == "openrouter":
                found = [mid for mid in found if isinstance(mid, str) and mid.endswith(":free")]
            if found:
                _cache[cfg.name] = (now, found)
        if cfg.kind == "openrouter":
            # مصدر الحقيقة هو فهرس OpenRouter: لا نسمح بعرض اسم مدفوع أو
            # نموذج مجاني لم يعد موجوداً في القائمة الحالية.
            models = list(found)
            if not found and configured:
                # عند تعذر جلب الفهرس مؤقتاً نُبقي النموذج الافتراضي وحده
                # لتجنب إخفاء الخادم بالكامل، مع بقاء التحقق من API عند الطلب.
                models = [configured]
        else:
            for mid in found:
                if mid not in models:
                    models.append(mid)
    return models


def model_vision(cfg, adapter: ProviderAdapter, model: str) -> tuple[bool, str]:
    """(هل يحلّل هذا الاختيار الصور فعلاً؟، النموذج الذي سيستلمها إن اختلف).

    - Gemini: كل نماذجه تقبل الصور.
    - نموذج أعلن فهرس مزوده أنه يقبل الصور: يستلمها بنفسه.
    - مزود له نموذج رؤية مضبوط (مثل Groq): تُوجَّه الصور إليه، ويُذكر اسمه.
    - غير ذلك: لا رؤية. لا يُفترض أن النموذج النصي يرى الصور.
    """
    if adapter.kind == "gemini":
        return True, ""
    if model in _vision_ids.get(cfg.name, ()):
        return True, ""
    configured = adapter.effective_vision_model()
    if configured:
        return True, ("" if configured == model else configured)
    return False, ""


def _entries_for(cfg, adapter: ProviderAdapter, fetcher) -> list[dict[str, Any]]:
    out: list[dict[str, Any]] = []
    configured = adapter.is_configured()
    if not cfg.enabled:
        reason = "disabled"
    elif not configured:
        reason = "not_configured"
    else:
        reason = ""
    available = not reason
    # النماذج لا تُجلب من الشبكة إلا لمزود جاهز.
    models = (_models_for(cfg, adapter, fetcher) if available
              else ([adapter.effective_model()]
                    if adapter.effective_model() else []))
    for model in models:
        try:
            vision, vision_via = model_vision(cfg, adapter, model)
        except Exception:  # noqa: BLE001 — غير معروف = بلا رؤية، لا انهيار
            vision, vision_via = False, ""
        out.append({
            "provider": cfg.name,
            "model": model,
            "label": model,
            "group": adapter.label,
            "kind": cfg.kind,
            "available": available,
            "reason": reason,
            # دعم تحليل الصور (Vision) فقط؛ ليس إنشاء صور ولا دليلاً عليه.
            "vision": vision,
            "vision_via": vision_via,
            "is_default": bool(
                cfg.is_default and model == adapter.effective_model()),
            # نموذج المزود المضبوط يسبق ما اكتُشف من نماذجه الأخرى.
            "is_primary": model == adapter.effective_model(),
        })
    return out


def build_catalog(registry: ProviderRegistry, *,
                  fetcher: Callable[[ProviderAdapter], list[str]] | None = None
                  ) -> list[dict[str, Any]]:
    out: list[dict[str, Any]] = []
    for cfg, adapter in registry.adapters():
        if adapter is None:
            continue
        # عطب في مزود واحد لا يُسقط القائمة كلها (كان يظهر للمستخدم 500).
        try:
            out.extend(_entries_for(cfg, adapter, fetcher))
        except Exception as exc:  # noqa: BLE001
            print(f"MODEL CATALOG ERROR: provider={getattr(cfg, 'name', '?')}"
                  f": {type(exc).__name__}: {exc}", flush=True)
    out.sort(key=lambda e: (_KIND_ORDER.get(e["kind"], 3), e["provider"],
                            not e["is_primary"], e["model"]))
    return out


def resolve_target(registry: ProviderRegistry, provider: str | None,
                   model: str | None, *,
                   fetcher: Callable[[ProviderAdapter], list[str]] | None = None
                   ) -> ProviderAdapter | None:
    """المحوّل المطابق للاختيار، أو None إن لم يُرسَل اختيار (السلوك السابق)."""
    provider = (provider or "").strip().lower()
    model = (model or "").strip()
    if not provider and not model:
        return None
    if not provider:
        raise ModelSelectionError("حدّد معرّف المزود مع النموذج")

    found = {cfg.name: (cfg, adapter)
             for cfg, adapter in registry.adapters()}
    if provider not in found or found[provider][1] is None:
        raise ModelSelectionError(f"مزود غير مسجّل: {provider}")
    cfg, adapter = found[provider]
    if not cfg.enabled:
        raise ModelSelectionError(f"المزود معطَّل: {provider}")
    if not adapter.is_configured():
        raise ModelSelectionError(f"المزود غير مُعدّ (المفتاح ناقص): {provider}")

    allowed = _models_for(cfg, adapter, fetcher)
    if not model:
        model = adapter.effective_model()
    if model not in allowed:
        raise ModelSelectionError(
            f"نموذج غير مسجّل للمزود {provider}: {model[:60]}")
    # نموذج أعلن فهرس المزود أنه يقبل الصور: يستلمها هو نفسه (لا يُهمَل المرفق
    # لمجرد أن المزود لا يملك نموذج رؤية منفصلاً مضبوطاً).
    if adapter.kind != "gemini" and model in _vision_ids.get(cfg.name, ()):
        return type(adapter)(
            dataclasses.replace(cfg, model=model, vision_model=model))
    if model == adapter.effective_model():
        return adapter
    return type(adapter)(dataclasses.replace(cfg, model=model))

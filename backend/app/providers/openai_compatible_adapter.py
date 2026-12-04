"""محوّل الواجهات المتوافقة مع OpenAI Chat Completions (B105).

يخدم أي مزود يتحدث هذه الصيغة بالإعداد وحده (عنوان ومفتاح ونموذج) دون كود
جديد، وهو أساس محوّل Groq. لا يحتوي منطق توجيه ولا بدائل (B106).
"""
from __future__ import annotations

import asyncio
import json
from typing import Any
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from app.models.model_provider import (
    ATTACHED_IMAGE_INSTRUCTION,
    FALLBACK_REPLY,
    IDENTITY_INSTRUCTION,
    VISION_INSTRUCTION,
    has_image,
    image_sources,
    split_content,
)
from app.providers.base import (
    ProbeSpec,
    ProviderAdapter,
    ProviderCapabilities,
    ProviderError,
)

# رؤوس الحدود المحفوظة مع الخطأ الفعلي (B106): لا رؤوس مصادقة ولا كوكيز.
_RATE_HEADER_PREFIXES = ("x-ratelimit-", "ratelimit-", "retry-after")


class OpenAICompatibleAdapter(ProviderAdapter):
    kind = "openai_compatible"
    default_label = "OpenAI-compatible"
    allows_base_url = True
    requires_base_url = True

    def chat_url(self) -> str:
        return self.config.base_url.rstrip("/") + "/chat/completions"

    def models_url(self) -> str:
        """نقطة قائمة النماذج: بيانات وصفية مجانية لا تستهلك رموزاً (B106)."""
        url = self.chat_url()
        suffix = "/chat/completions"
        base = url[: -len(suffix)] if url.endswith(suffix) else url.rstrip("/")
        return base + "/models"

    def health_probe(self) -> ProbeSpec | None:
        headers = {"Accept": "application/json", "User-Agent": "IdriciAI/1.0"}
        key = self.api_key()
        if key:
            headers["Authorization"] = f"Bearer {key}"
        return ProbeSpec(url=self.models_url(), headers=headers)

    def is_configured(self) -> bool:
        # المفتاح اختياري هنا (خوادم محلية)؛ إن سُمّي متغير فيجب أن يكون معبّأً.
        if not self.chat_url().startswith(("https://", "http://")):
            return False
        env = self.key_env_name()
        return True if not env else bool(self.api_key())

    @property
    def capabilities(self) -> ProviderCapabilities:
        return ProviderCapabilities(
            text=True,
            vision=bool(self.effective_vision_model()),
            tools=False,
        )

    def _build_payload(
        self, messages: list[dict[str, Any]]
    ) -> tuple[dict[str, Any], bool]:
        """يبني حمولة الطلب؛ والثاني: هل أُهملت صورة لأن المزود لا يدعمها."""
        wants_image = has_image(messages)
        with_image = wants_image and self.capabilities.vision

        system_prompt = IDENTITY_INSTRUCTION
        if with_image:
            # لقطة الكاميرا غير الصور المرفقة: لكل منهما وصفه الصادق.
            camera, attached = image_sources(messages)
            if camera:
                system_prompt += f" {VISION_INSTRUCTION}"
            if attached:
                system_prompt += f" {ATTACHED_IMAGE_INSTRUCTION}"

        api_messages: list[dict[str, Any]] = [
            {"role": "system", "content": system_prompt}
        ]
        for message in messages:
            role = message.get("role", "user")
            if role not in {"system", "user", "assistant"}:
                role = "user"
            content = message.get("content", "")
            if wants_image and not with_image:
                # مزود بلا رؤية: يُرسل النص وحده بدل خطأ، ويُعلَم المتصل.
                content = split_content(content)[0]
            api_messages.append({"role": role, "content": content})

        payload: dict[str, Any] = {
            "model": (self.effective_vision_model() if with_image
                      else self.effective_model()),
            "messages": api_messages,
            "temperature": self.option("temperature", 0.7),
        }
        return payload, wants_image and not with_image

    async def generate(
        self,
        messages: list[dict[str, Any]],
        tools: list[dict[str, Any]] | None = None,
    ) -> dict[str, Any]:
        if not self.is_configured():
            env = self.key_env_name()
            raise ProviderError(
                f"{env} is not configured" if env
                else f"{self.name}: base_url is not configured"
            )

        payload, image_ignored = self._build_payload(messages)
        sent_images = has_image(messages) and not image_ignored
        if not payload["model"]:
            raise ProviderError(f"{self.name}: no model is configured")

        headers = {
            "Content-Type": "application/json",
            "User-Agent": "IdriciAI/1.0",
        }
        key = self.api_key()
        if key:
            headers["Authorization"] = f"Bearer {key}"

        request = Request(
            self.chat_url(),
            data=json.dumps(payload).encode("utf-8"),
            headers=headers,
            method="POST",
        )
        timeout = self.option("timeout", 60)
        label = self.label

        def send_request() -> dict[str, Any]:
            try:
                with urlopen(request, timeout=timeout) as response:
                    return json.loads(response.read().decode("utf-8"))
            except HTTPError as exc:
                body = exc.read().decode("utf-8", errors="replace")
                print(f"{label} API error: HTTP {exc.code}"
                      f"{' (request carried images)' if sent_images else ''}"
                      f": {body[:2000]}", flush=True)
                error = ProviderError(
                    f"{label} API returned HTTP {exc.code}: {body[:2000]}"
                )
                # (B106) بيانات منظّمة للرصد؛ الرؤوس المحفوظة للحدود فقط.
                error.status_code = exc.code
                error.rate_headers = {
                    k.lower(): str(v) for k, v in exc.headers.items()
                    if k.lower().startswith(_RATE_HEADER_PREFIXES)
                } if exc.headers else {}
                raise error from exc

        data = await asyncio.to_thread(send_request)

        choices = data.get("choices", [])
        if not choices:
            error = ProviderError(f"{label} returned no response choices")
            error.failure_kind = "api_error"  # B108: رد API غير صالح
            raise error

        reply = choices[0].get("message", {}).get("content") or ""
        extra: dict[str, Any] = {}
        if image_ignored:
            extra["image_ignored"] = True
            print(f"{label}: images dropped, model "
                  f"{payload['model']!r} has no vision support", flush=True)
        elif sent_images:
            # النموذج الذي استلم الصور فعلاً (قد يختلف عن النموذج المختار).
            extra["vision_model_used"] = payload["model"]
        return self.result(reply or FALLBACK_REPLY, **extra)

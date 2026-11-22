"""محوّل Google Gemini: مزود اختياري (B105).

حزمة `google-genai` لا تُستورد إلا عند أول طلب، فيعمل بقية النظام وإن لم تكن
مثبّتة. صيغة Gemini تختلف عن OpenAI: محادثة نصية واحدة وصورة بجزء مستقل.
"""
from __future__ import annotations

import asyncio
import base64
from typing import Any

from app.models.model_provider import (
    FALLBACK_REPLY,
    IDENTITY_INSTRUCTION,
    VISION_INSTRUCTION,
    split_content,
)
from app.providers.base import (
    ProbeSpec,
    ProviderAdapter,
    ProviderCapabilities,
    ProviderError,
)


class GeminiAdapter(ProviderAdapter):
    kind = "gemini"
    default_label = "Google Gemini"
    default_api_key_env = "GEMINI_API_KEY"
    model_env = "GEMINI_MODEL"
    default_model = "gemini-3.8-flash"

    @property
    def capabilities(self) -> ProviderCapabilities:
        return ProviderCapabilities(text=True, vision=True, tools=False)

    def health_probe(self) -> ProbeSpec | None:
        """قائمة النماذج (صفحة واحدة): مجانية، والمفتاح في رأس لا في العنوان."""
        key = self.api_key()
        headers = {"Accept": "application/json"}
        if key:
            headers["x-goog-api-key"] = key
        return ProbeSpec(
            url="https://generativelanguage.googleapis.com/v1beta/models"
                "?pageSize=1",
            headers=headers,
        )

    def _client(self) -> Any:
        key = self.api_key()
        if not key:
            raise ProviderError(f"{self.key_env_name()} is not configured")
        try:
            from google import genai
        except ImportError as exc:
            raise ProviderError(
                "google-genai is not installed. "
                "Run: pip install google-genai"
            ) from exc
        return genai.Client(api_key=key)

    async def generate(
        self,
        messages: list[dict[str, Any]],
        tools: list[dict[str, Any]] | None = None,
    ) -> dict[str, Any]:
        client = self._client()

        lines: list[str] = []
        image_b64: str | None = None
        for message in messages:
            text, image = split_content(message.get("content", ""))
            image_b64 = image or image_b64
            lines.append(f"{message.get('role', 'user')}: {text}")

        instruction = IDENTITY_INSTRUCTION
        if image_b64:
            instruction = f"{IDENTITY_INSTRUCTION} {VISION_INSTRUCTION}"

        prompt = f"{instruction}\n\nConversation:\n" + "\n\n".join(lines)

        contents: Any = prompt
        if image_b64:
            from google.genai import types

            contents = [
                prompt,
                types.Part.from_bytes(
                    data=base64.b64decode(image_b64),
                    mime_type="image/jpeg",
                ),
            ]

        response = await asyncio.to_thread(
            client.models.generate_content,
            model=self.effective_model(),
            contents=contents,
        )
        return self.result(response.text or FALLBACK_REPLY)

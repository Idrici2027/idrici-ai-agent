"""محوّل المزود التجريبي للتطوير والاختبار (B105).

يرث `MockModelProvider` ليبقى فحص `isinstance` القائم في التعلّم التلقائي
صحيحاً (لا يتعلّم من رد تجريبي).
"""
from __future__ import annotations

from typing import Any

from app.models.model_provider import MockModelProvider
from app.providers.base import ProviderAdapter, ProviderCapabilities


class MockAdapter(ProviderAdapter, MockModelProvider):
    kind = "mock"
    default_label = "Mock"
    local_only = True  # لا شبكة: يُعدّ متاحاً دون فحص (B106)

    def is_configured(self) -> bool:
        return True

    @property
    def capabilities(self) -> ProviderCapabilities:
        return ProviderCapabilities(text=True, vision=True, tools=False)

    async def generate(
        self,
        messages: list[dict[str, Any]],
        tools: list[dict[str, Any]] | None = None,
    ) -> dict[str, Any]:
        out = await MockModelProvider.generate(self, messages, tools)
        out["provider"] = self.config.name
        return out

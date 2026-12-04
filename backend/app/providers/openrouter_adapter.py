"""محوّل OpenRouter مع قصر قائمة النماذج على النسخ المجانية فقط."""
from __future__ import annotations

from app.providers.openai_compatible_adapter import OpenAICompatibleAdapter

OPENROUTER_BASE_URL = "https://openrouter.ai/api/v1"


class OpenRouterAdapter(OpenAICompatibleAdapter):
    kind = "openrouter"
    default_label = "OpenRouter (مجاني فقط)"
    default_api_key_env = "OPENROUTER_API_KEY"
    model_env = "OPENROUTER_MODEL"
    default_model = "deepseek/deepseek-v4.1-flash-1017:free"
    allows_base_url = False
    requires_base_url = False

    def chat_url(self) -> str:
        return OPENROUTER_BASE_URL + "/chat/completions"

    def models_url(self) -> str:
        return OPENROUTER_BASE_URL + "/models"

    def is_configured(self) -> bool:
        return bool(self.api_key())

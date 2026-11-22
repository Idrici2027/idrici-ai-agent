"""محوّل Groq: المزود الأساسي الافتراضي (B105).

يعتمد على محوّل OpenAI-compatible مع عنوان ثابت وقيم Groq الافتراضية نفسها
التي كانت في `GroqModelProvider` (ومتغيرا `GROQ_MODEL` و`GROQ_VISION_MODEL`
يعملان كما كانا إن لم يُضبط نموذج في الإعدادات).
"""
from __future__ import annotations

from app.providers.openai_compatible_adapter import OpenAICompatibleAdapter

GROQ_BASE_URL = "https://api.groq.com/openai/v1"


class GroqAdapter(OpenAICompatibleAdapter):
    kind = "groq"
    default_label = "Groq"
    default_api_key_env = "GROQ_API_KEY"
    model_env = "GROQ_MODEL"
    vision_model_env = "GROQ_VISION_MODEL"
    default_model = "openai/gpt-oss-20b"
    default_vision_model = "qwen/qwen3.8-27b"
    # العنوان ثابت: لا يُغيَّر من الإعدادات.
    allows_base_url = False
    requires_base_url = False

    def chat_url(self) -> str:
        return GROQ_BASE_URL + "/chat/completions"

    def is_configured(self) -> bool:
        return bool(self.api_key())

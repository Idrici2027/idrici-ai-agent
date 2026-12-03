"""محوّل FortyTwo (Swarm Inference): واجهة متوافقة مع OpenAI Chat Completions.

العنوان وطريقة الاتصال من توثيق الخدمة (docs.fortytwo.network):
- Base URL: https://api.fortytwo.network/v1
- المصادقة: `Authorization: Bearer <FORTYTWO_API_KEY>`
- `GET /models` لقائمة النماذج و`POST /chat/completions` للمحادثة.
النموذج الافتراضي `fortytwo-preview` هو المذكور في التوثيق؛ القائمة الفعلية
تُجلب من `/models` (انظر `model_catalog.py`). العنوان ثابت ولا يُعدَّل.
"""
from __future__ import annotations

from app.providers.openai_compatible_adapter import OpenAICompatibleAdapter

FORTYTWO_BASE_URL = "https://api.fortytwo.network/v1"


class FortyTwoAdapter(OpenAICompatibleAdapter):
    kind = "fortytwo"
    default_label = "FortyTwo"
    default_api_key_env = "FORTYTWO_API_KEY"
    model_env = "FORTYTWO_MODEL"
    default_model = "fortytwo-preview"
    allows_base_url = False
    requires_base_url = False

    def chat_url(self) -> str:
        return FORTYTWO_BASE_URL + "/chat/completions"

    def is_configured(self) -> bool:
        return bool(self.api_key())

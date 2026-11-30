"""C6: اسم الوكيل — «إدريسي AI» بالعربية و«Idrici AI» بالإنجليزية.

يفحص (١) تعليمات الهوية المرسلة للمزود، و(٢) تصحيح الأخطاء الإملائية الواضحة
(«ادريكي»، «إدريكي») دون لمس بقية الإجابة، و(٣) أن المحوّل الموحّد يطبّق التصحيح.
"""
import asyncio

from app.models.model_provider import (
    ARABIC_AGENT_NAME,
    ENGLISH_AGENT_NAME,
    FALLBACK_REPLY,
    IDENTITY_INSTRUCTION,
    normalize_agent_name,
)

AR = "إدريسي AI"


# ---- التعليمات ----------------------------------------------------------
def test_constants_are_exact():
    assert ARABIC_AGENT_NAME == AR
    assert ENGLISH_AGENT_NAME == "Idrici AI"


def test_instruction_has_arabic_rule_and_forbids_wrong_spellings():
    assert f"exactly as: {AR}" in IDENTITY_INSTRUCTION
    assert "ادريكي" in IDENTITY_INSTRUCTION and "إدريكي" in IDENTITY_INSTRUCTION
    assert "Never write it as" in IDENTITY_INSTRUCTION


def test_instruction_keeps_english_name_rules():
    assert "You are Idrici AI" in IDENTITY_INSTRUCTION
    assert "I am Idrici AI" in IDENTITY_INSTRUCTION
    assert "keep the name Idrici AI" in IDENTITY_INSTRUCTION
    assert "Answer in the user's language whenever possible." in IDENTITY_INSTRUCTION


def test_instruction_keeps_other_rules_untouched():
    for kept in (
        "Never claim that you cannot speak",
        "You have a long-term memory.",
        "Do not invent past conversations.",
    ):
        assert kept in IDENTITY_INSTRUCTION


# ---- الحالة العربية -----------------------------------------------------
def test_arabic_typos_are_fixed():
    assert normalize_agent_name("أنا ادريكي AI، مساعدك.") == f"أنا {AR}، مساعدك."
    assert normalize_agent_name("أنا إدريكي AI.") == f"أنا {AR}."
    assert normalize_agent_name("اسمي إدريكي") == f"اسمي {AR}"
    assert normalize_agent_name("اسمي أدريكي.") == f"اسمي {AR}."
    assert normalize_agent_name("مرحباً، أنا ادريسي AI") == f"مرحباً، أنا {AR}"


def test_arabic_correct_name_is_unchanged():
    text = f"أنا {AR}، كيف أساعدك؟"
    assert normalize_agent_name(text) == text


def test_arabic_style_and_other_text_unchanged():
    text = "**مرحباً!**\n- أولاً\n- ثانياً\n\nالإدريسي جغرافي مشهور، وصديقي محمد ادريسي."
    assert normalize_agent_name(text) == text


def test_arabic_name_inside_words_is_not_touched():
    assert normalize_agent_name("الادريكية") == "الادريكية"
    assert normalize_agent_name("بادريكي") == "بادريكي"


def test_fix_is_idempotent():
    once = normalize_agent_name("أنا ادريكي AI ثم إدريكي AI")
    assert once == f"أنا {AR} ثم {AR}"
    assert normalize_agent_name(once) == once


# ---- الحالة الإنجليزية --------------------------------------------------
def test_english_name_is_never_changed():
    for text in (
        "I am Idrici AI.",
        "Hello! My name is Idrici AI, how can I help?",
        "Idrici AI can't do that.",
        FALLBACK_REPLY,
    ):
        assert normalize_agent_name(text) == text


def test_english_text_with_arabic_looking_words_unchanged():
    text = "The word ادريكي is not my name; I am Idrici AI."
    # الإملاء الخاطئ يُصحَّح حيثما وُجد، والاسم الإنجليزي يبقى كما هو
    assert normalize_agent_name(text) == f"The word {AR} is not my name; I am Idrici AI."


def test_non_text_values_pass_through():
    assert normalize_agent_name("") == ""
    assert normalize_agent_name(None) is None


# ---- المحوّل الموحّد -----------------------------------------------------
def test_adapter_result_applies_fix_for_arabic_and_keeps_english():
    from app.providers.base import ProviderAdapter

    class _Cfg:
        name = "t"

    class _A(ProviderAdapter):
        def __init__(self):
            self.config = _Cfg()

        async def generate(self, messages, tools=None):
            return {}

    a = _A()
    ar = a.result("أنا ادريكي AI.")
    en = a.result("I am Idrici AI.")
    assert ar["text"] == f"أنا {AR}."
    assert en["text"] == "I am Idrici AI."
    assert ar["tool_calls"] == [] and ar["provider"] == "t"

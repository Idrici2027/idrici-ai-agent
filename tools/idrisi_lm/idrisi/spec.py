"""مواصفات مشتركة بين Python (التدريب) وDart (التشغيل على الهاتف).

أي تغيير هنا يجب أن يقابله تغيير مطابق في:
  android_app/lib/neural/idrisi/idrisi_spec.dart
  android_app/lib/neural/idrisi/subword_tokenizer.dart
"""
import unicodedata

FORMAT_VERSION = 1

SPECIALS = [
    "<pad>", "<unk>", "<bos>", "<eos>",            # 0..3
    "<ctx>", "</ctx>", "<q>", "</q>", "<a>",       # 4..8
    "<sep>", "<rel>",                              # 9..10  فاصل عادي / عنصر مرتبط بما قبله
    "<mem>", "<know>", "<exp>", "<skill>",         # 11..14 نوع الدليل
    "<hist>", "</hist>", "<u>", "<b>",             # 15..18 سياق المحادثة
    "<i_chat>", "<i_recall>", "<i_howto>", "<i_fact>", "<i_unknown>",  # 19..23 النية
    "<method>", "<r1>", "<r2>", "<r3>", "<r4>", "<r5>", "<r6>", "<r7>",  # 24..31 محجوزة
]
NUM_SPECIALS = 32
assert len(SPECIALS) == NUM_SPECIALS
SID = {t: i for i, t in enumerate(SPECIALS)}
PAD, UNK, BOS, EOS = 0, 1, 2, 3
CTX, CTX_END, Q, Q_END, A = 4, 5, 6, 7, 8
SEP, REL = 9, 10
KIND = {"mem": 11, "know": 12, "exp": 13, "skill": 14, "method": 24}
HIST, HIST_END, U, B = 15, 16, 17, 18
INTENT = {"chat": 19, "recall": 20, "howto": 21, "fact": 22, "unknown": 23}

MAX_PIECE_CHARS = 16
MAX_SEQ = 512          # أقصى طول للسياق (M11: رُفع من 288 لاستيعاب سياق أطول)
PROMPT_BUDGET = 200    # أقصى رموز للمدخل؛ الباقي للجواب
ITEM_MAX_TOKENS = 60   # أقصى رموز لعنصر دليل واحد
HIST_MAX_TOKENS = 30
Q_MAX_TOKENS = 40

# مطابق لـ \s في Dart (unicode)
_WS = set("\t\n\x0b\x0c\r       　﻿") | {chr(c) for c in range(0x2000, 0x200B)}
_STRIP = set("ـ") | {chr(c) for c in range(0x064B, 0x0653)} | {"ٰ"}

# أحرف الأساس للمفردات: حروف عربية (منفصلة وعرضية)، أرقام عربية-هندية، لاتينية، أرقام، علامات ترميز ورموز شائعة.
BASE_CHARS = (
    [chr(c) for c in range(0x0621, 0x064B)] + [chr(c) for c in range(0x0660, 0x066A)]
    + [chr(c) for c in range(0xFB50, 0xFE00)] + [chr(c) for c in range(0xFE70, 0xFEFF)]
    + list("abcdefghijklmnopqrstuvwxyz0123456789_")
    + list(".,;:!?()[]{}\"'-+*/=%<>@#&،؛؟«»—–…°×÷")
)

NO_SPACE_BEFORE = set(".،,؛;:!؟?)]}")
NO_SPACE_AFTER = set("([{")


def normalize(text: str) -> str:
    """تصغير الحروف اللاتينية + حذف التطويل والتشكيل + توحيد أشكال الألف والياء العربية."""
    text = text.lower()
    # توحيد أشكال الألف (آ أ إ -> ا) للحفاظ على اللمسة الإملائية مع تحسين التعميم العربي
    text = "".join("ا" if ch in "آأإ" else ch for ch in text)
    # توحيد الياء المقصورة (ى -> ي)
    text = "".join("ي" if ch == "ى" else ch for ch in text)
    return "".join(ch for ch in text if ch not in _STRIP)


def _is_word_char(ch: str) -> bool:
    if ch == "_":
        return True
    return unicodedata.category(ch)[0] in ("L", "M", "N")


def split_words(text: str):
    """يطابق RegExp(r'[\\p{L}\\p{M}\\p{N}_]+|[^\\s]') في Dart بعد normalize."""
    text = normalize(text).strip()
    out, i, n = [], 0, len(text)
    while i < n:
        ch = text[i]
        if ch in _WS:
            i += 1
        elif _is_word_char(ch):
            j = i
            while j < n and _is_word_char(text[j]):
                j += 1
            out.append(text[i:j])
            i = j
        else:
            out.append(ch)
            i += 1
    return out


def detokenize(pieces):
    """يعيد تجميع القطع إلى نص: '##' تلصق بما قبلها، وعلامات الترقيم بلا مسافة قبلها."""
    out = ""
    prev_open = True
    for p in pieces:
        if p.startswith("##"):
            out += p[2:]
            prev_open = False
            continue
        if out and not (p in NO_SPACE_BEFORE and len(p) == 1) and not prev_open:
            out += " "
        out += p
        prev_open = len(p) == 1 and p in NO_SPACE_AFTER
    return out

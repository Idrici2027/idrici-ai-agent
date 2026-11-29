"""بناء المدخل بصيغة النموذج. مرآة لـ idrisi_prompt.dart."""
from . import spec


def build_prompt_ids(tok, intent, items, hist, question):
    """items: [(kind, text, rel)] مرتبة حسب الخطة؛ hist: [(role 'u'|'b', text)]."""
    q = tok.encode(question)[: spec.Q_MAX_TOKENS]
    head = [spec.BOS, spec.INTENT[intent]]
    tail = [spec.Q] + q + [spec.Q_END, spec.A]
    budget = spec.PROMPT_BUDGET - len(head) - len(tail)
    ctx_parts = []
    for i, (kind, text, rel) in enumerate(items):
        ids = [spec.KIND[kind]] + tok.encode(text)[: spec.ITEM_MAX_TOKENS]
        if i > 0:
            ids = [spec.REL if rel else spec.SEP] + ids
        ctx_parts.append(ids)
    hist_parts = [[spec.U if r == "u" else spec.B] + tok.encode(t)[: spec.HIST_MAX_TOKENS] for r, t in hist]
    # إسقاط: أقدم المحادثة أولاً ثم أضعف الأدلة (الأخيرة)
    def total():
        c = sum(len(p) for p in ctx_parts) + (2 if ctx_parts else 0)
        h = sum(len(p) for p in hist_parts) + (2 if hist_parts else 0)
        return c + h
    while total() > budget and (hist_parts or len(ctx_parts) > 1):
        if hist_parts:
            hist_parts.pop(0)
        else:
            ctx_parts.pop()
    ids = list(head)
    if ctx_parts:
        ids.append(spec.CTX)
        for p in ctx_parts:
            ids += p
        ids.append(spec.CTX_END)
    if hist_parts:
        ids.append(spec.HIST)
        for p in hist_parts:
            ids += p
        ids.append(spec.HIST_END)
    ids += tail
    return ids[: spec.PROMPT_BUDGET]

"""مرجع الاستدلال بـPython (أخضع كل الاختبارات المرجعية لـDart لنفس الخطوات)."""
import numpy as np

from . import model, spec


def generate_ids(params, cfg, prompt_ids, max_new=64, repetition_penalty=1.0, banned=()):
    ids = list(prompt_ids)
    out = []
    for _ in range(max_new):
        if len(ids) >= cfg.max_seq:
            break
        lg = model.last_logits(params, cfg, ids).astype(np.float64)
        for t in set(out):
            lg[t] = lg[t] / repetition_penalty if lg[t] > 0 else lg[t] * repetition_penalty
        eos = lg[spec.EOS]
        lg[:spec.NUM_SPECIALS] = -1e9
        lg[spec.EOS] = eos
        for b in banned:
            lg[b] = -1e9
        nxt = int(np.argmax(lg))
        if nxt == spec.EOS:
            break
        out.append(nxt)
        ids.append(nxt)
    return out

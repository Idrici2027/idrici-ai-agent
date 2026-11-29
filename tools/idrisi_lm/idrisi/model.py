"""محوّل (Transformer) صغير بالـnumpy مع انتشار خلفي يدوي. بنية إدريسي المستقلة (M11):
  x = E[tok]؛ لكل طبقة: pre-LN انتباه سببي متعدد الرؤوس مع ترميز موضعي دوّار (RoPE)
  ثم pre-LN شبكة SwiGLU مبوّبة؛ LN نهائي؛ logits = x · Eᵀ (ربط أوزان الإدخال والإخراج).
  بلا انحيازات في الطبقات الخطية.
  الترقية الجوهرية في M11 مقارنةً بـ M10:
    - أبعاد أكبر: d_model 128→192، طبقات 6→8، رؤوس 8→12، d_ff 384→768، سياق 288→512.
    - ترميز موضعي دوّار (RoPE) بدل جدول المواضع المكتسب P (تعميم أفضل على الطول).
    - شبكة أمامية مبوّبة SwiGLU (بوابة سيغمويد) بدل ReLU.
    - مفردات عربية أغنى (انظر spec.py وtokenizer.py)."""
import math

import numpy as np

EPS = 1e-5

_ROPE_CACHE = {}


class Config:
    def __init__(self, vocab, d_model=192, n_layers=8, n_heads=16, d_ff=768, max_seq=512):
        assert d_model % n_heads == 0
        self.vocab, self.d_model, self.n_layers = vocab, d_model, n_layers
        self.n_heads, self.d_ff, self.max_seq = n_heads, d_ff, max_seq

    def to_dict(self):
        return dict(vocab=self.vocab, d_model=self.d_model, n_layers=self.n_layers,
                    n_heads=self.n_heads, d_ff=self.d_ff, max_seq=self.max_seq)

    @staticmethod
    def from_dict(d):
        return Config(d["vocab"], d["d_model"], d["n_layers"], d["n_heads"], d["d_ff"], d["max_seq"])


def init_params(cfg, seed=7, dtype=np.float32):
    rng = np.random.RandomState(seed)
    D, F = cfg.d_model, cfg.d_ff
    n = lambda *s, std=0.02: (rng.randn(*s) * std).astype(dtype)
    p = {"E": n(cfg.vocab, D)}
    proj_std = 0.02 / math.sqrt(2 * cfg.n_layers)
    for l in range(cfg.n_layers):
        p[f"l{l}.ln1_g"] = np.ones(D, dtype); p[f"l{l}.ln1_b"] = np.zeros(D, dtype)
        for w in ("Wq", "Wk", "Wv"):
            p[f"l{l}.{w}"] = n(D, D)
        p[f"l{l}.Wo"] = n(D, D, std=proj_std)
        p[f"l{l}.ln2_g"] = np.ones(D, dtype); p[f"l{l}.ln2_b"] = np.zeros(D, dtype)
        p[f"l{l}.W1"] = n(D, 2 * F)          # SwiGLU: بوابة + رفع في مصفوفة واحدة
        p[f"l{l}.W2"] = n(F, D, std=proj_std)
    p["lnf_g"] = np.ones(D, dtype); p["lnf_b"] = np.zeros(D, dtype)
    return p


def tensor_names(cfg):
    names = ["E"]
    for l in range(cfg.n_layers):
        names += [f"l{l}.{k}" for k in ("ln1_g", "ln1_b", "Wq", "Wk", "Wv", "Wo", "ln2_g", "ln2_b", "W1", "W2")]
    return names + ["lnf_g", "lnf_b"]


def _ln_fwd(x, g, b):
    mu = x.mean(-1, keepdims=True)
    var = x.var(-1, keepdims=True)
    inv = 1.0 / np.sqrt(var + EPS)
    xh = (x - mu) * inv
    return xh * g + b, (xh, inv, g)


def _ln_bwd(dy, c):
    xh, inv, g = c
    dxh = dy * g
    dx = inv * (dxh - dxh.mean(-1, keepdims=True) - xh * (dxh * xh).mean(-1, keepdims=True))
    return dx, (dy * xh).reshape(-1, xh.shape[-1]).sum(0), dy.reshape(-1, xh.shape[-1]).sum(0)


def _heads(x, H):
    B, T, D = x.shape
    return x.reshape(B, T, H, D // H).transpose(0, 2, 1, 3)


def _merge(x):
    B, H, T, dh = x.shape
    return x.transpose(0, 2, 1, 3).reshape(B, T, H * dh)


def _rope_cache(dh, max_seq, base=10000.0):
    """يعيد (cos, sin) لكل موضع: (max_seq, dh//2). تُحفظ للاستخدام المتكرر."""
    key = (dh, max_seq)
    if key not in _ROPE_CACHE:
        inv_freq = 1.0 / (base ** (np.arange(0, dh, 2, dtype=np.float64) / dh))
        t = np.arange(max_seq, dtype=np.float64)
        freqs = np.outer(t, inv_freq)
        _ROPE_CACHE[key] = (np.cos(freqs).astype(np.float32), np.sin(freqs).astype(np.float32))
    return _ROPE_CACHE[key]


def _rope(x, cos, sin):
    """تدوير أزواج الأبعاد لكل رأس: x (B,H,T,dh) ← (B,H,T,dh)."""
    x1 = x[..., 0::2]; x2 = x[..., 1::2]
    c = cos[None, None, :, :]; s = sin[None, None, :, :]
    out = np.empty_like(x)
    out[..., 0::2] = x1 * c - x2 * s
    out[..., 1::2] = x1 * s + x2 * c
    return out


def _rope_bwd(dout, cos, sin):
    """انتشار خلفي عبر التدوير (منقولة مصفوفة الدوران)."""
    d1 = dout[..., 0::2]; d2 = dout[..., 1::2]
    c = cos[None, None, :, :]; s = sin[None, None, :, :]
    dx = np.empty_like(dout)
    dx[..., 0::2] = d1 * c + d2 * s
    dx[..., 1::2] = -d1 * s + d2 * c
    return dx


def _silu(x):
    return x / (1.0 + np.exp(-x))


def _silu_deriv(x):
    s = 1.0 / (1.0 + np.exp(-x))
    return s * (1.0 + x * (1.0 - s))


def forward(p, cfg, ids, keep=True):
    """ids: (B,T). يعيد xf (B,T,D) بعد LN النهائي وذاكرة الانتشار الخلفي."""
    B, T = ids.shape
    H = cfg.n_heads
    dh = cfg.d_model // H
    cos, sin = _rope_cache(dh, cfg.max_seq)
    x = p["E"][ids]
    cache = []
    mask = np.triu(np.ones((T, T), bool), 1)
    for l in range(cfg.n_layers):
        h, c1 = _ln_fwd(x, p[f"l{l}.ln1_g"], p[f"l{l}.ln1_b"])
        q0, k0, v = (_heads(h @ p[f"l{l}.{w}"], H) for w in ("Wq", "Wk", "Wv"))
        q = _rope(q0, cos[:T], sin[:T])
        k = _rope(k0, cos[:T], sin[:T])
        s = (q @ k.transpose(0, 1, 3, 2)) / math.sqrt(dh)
        s = np.where(mask, -1e30, s)
        s = s - s.max(-1, keepdims=True)
        pr = np.exp(s); pr /= pr.sum(-1, keepdims=True)
        ctx = _merge(pr @ v)
        x = x + ctx @ p[f"l{l}.Wo"]
        h2, c2 = _ln_fwd(x, p[f"l{l}.ln2_g"], p[f"l{l}.ln2_b"])
        a = h2 @ p[f"l{l}.W1"]                 # (B,T,2F)
        g0, u = np.split(a, 2, axis=-1)        # بوابة + رفع
        act = _silu(g0) * u
        x = x + act @ p[f"l{l}.W2"]
        if keep:
            cache.append((h, c1, q, k, v, pr, ctx, h2, c2, a, g0, u, act))
    xf, cf = _ln_fwd(x, p["lnf_g"], p["lnf_b"])
    return xf, (ids, cache, cf)


def loss_and_grads(p, cfg, ids, loss_mask):
    """loss_mask (B,T): 1 حيث الرمز الحالي هو هدف التنبؤ بالرمز التالي من ids[:,1:]... يُمرَّر ids كاملاً."""
    inp, tgt = ids[:, :-1], ids[:, 1:]
    m = loss_mask[:, 1:].astype(bool)
    xf, (ids_in, cache, cf) = forward(p, cfg, inp)
    sel = xf[m]                                   # (N,D)
    logits = sel @ p["E"].T
    logits = logits - logits.max(-1, keepdims=True)
    pr = np.exp(logits); pr /= pr.sum(-1, keepdims=True)
    t = tgt[m]
    N = max(1, len(t))
    loss = float(-np.log(pr[np.arange(len(t)), t] + 1e-12).sum() / N)
    dl = pr.copy(); dl[np.arange(len(t)), t] -= 1; dl /= N
    g = {k: np.zeros_like(v) for k, v in p.items()}
    g["E"] += dl.T @ sel
    dxf = np.zeros_like(xf); dxf[m] = dl @ p["E"]
    dx, g["lnf_g"], g["lnf_b"] = _ln_bwd(dxf, cf)
    H = cfg.n_heads
    dh = cfg.d_model // H
    T = inp.shape[1]
    cos, sin = _rope_cache(dh, cfg.max_seq)
    for l in reversed(range(cfg.n_layers)):
        h, c1, q, k, v, pr_, ctx, h2, c2, a, g0, u, act = cache[l]
        D = dx.shape[-1]; F = cfg.d_ff
        g[f"l{l}.W2"] += act.reshape(-1, F).T @ dx.reshape(-1, D)
        dact = dx @ p[f"l{l}.W2"].T
        dg = dact * u * _silu_deriv(g0)
        du = dact * _silu(g0)
        da = np.concatenate([dg, du], axis=-1)
        g[f"l{l}.W1"] += h2.reshape(-1, D).T @ da.reshape(-1, 2 * F)
        dh2 = da @ p[f"l{l}.W1"].T
        d2, g[f"l{l}.ln2_g"], g[f"l{l}.ln2_b"] = _ln_bwd(dh2, c2)
        dx = dx + d2
        g[f"l{l}.Wo"] += ctx.reshape(-1, D).T @ dx.reshape(-1, D)
        dctx = _heads(dx @ p[f"l{l}.Wo"].T, H)
        dp = dctx @ v.transpose(0, 1, 3, 2)
        dv = pr_.transpose(0, 1, 3, 2) @ dctx
        ds = pr_ * (dp - (dp * pr_).sum(-1, keepdims=True))
        sc = 1.0 / math.sqrt(dh)
        dq = (ds @ k) * sc
        dk = (ds.transpose(0, 1, 3, 2) @ q) * sc
        dq0 = _rope_bwd(dq, cos[:T], sin[:T])
        dk0 = _rope_bwd(dk, cos[:T], sin[:T])
        dh_ = 0
        for w, d in (("Wq", dq0), ("Wk", dk0), ("Wv", dv)):
            dm = _merge(d)
            g[f"l{l}.{w}"] += h.reshape(-1, D).T @ dm.reshape(-1, D)
            dh_ = dh_ + dm @ p[f"l{l}.{w}"].T
        d1, g[f"l{l}.ln1_g"], g[f"l{l}.ln1_b"] = _ln_bwd(dh_, c1)
        dx = dx + d1
    np.add.at(g["E"], inp, dx)
    return loss, g


class AdamW:
    def __init__(self, params, lr=3e-3, betas=(0.9, 0.98), wd=0.01):
        self.lr, self.b1, self.b2, self.wd, self.t = lr, betas[0], betas[1], wd, 0
        self.m = {k: np.zeros_like(v) for k, v in params.items()}
        self.v = {k: np.zeros_like(v) for k, v in params.items()}

    def step(self, params, grads, lr, clip=1.0):
        norm = math.sqrt(sum(float((g.astype(np.float64) ** 2).sum()) for g in grads.values()))
        sc = min(1.0, clip / (norm + 1e-9))
        self.t += 1
        for k in params:
            gk = grads[k] * sc
            self.m[k] = self.b1 * self.m[k] + (1 - self.b1) * gk
            self.v[k] = self.b2 * self.v[k] + (1 - self.b2) * gk * gk
            mh = self.m[k] / (1 - self.b1 ** self.t)
            vh = self.v[k] / (1 - self.b2 ** self.t)
            upd = mh / (np.sqrt(vh) + 1e-8)
            if params[k].ndim == 2:
                upd = upd + self.wd * params[k]
            params[k] -= (lr * upd).astype(params[k].dtype)
        return norm


def last_logits(p, cfg, ids):
    """logits للرمز التالي بعد تسلسل واحد (مرجع الاستدلال؛ يطابق Dart)."""
    arr = np.asarray(ids, dtype=np.int64)[None, :]
    xf, _ = forward(p, cfg, arr, keep=False)
    return xf[0, -1] @ p["E"].T

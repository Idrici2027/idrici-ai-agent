import os, sys, unittest
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import numpy as np
from idrisi import model


class GradCheck(unittest.TestCase):
    def test_numeric_gradients(self):
        cfg = model.Config(vocab=23, d_model=8, n_layers=2, n_heads=2, d_ff=16, max_seq=12)
        p = model.init_params(cfg, seed=3, dtype=np.float64)
        rng = np.random.RandomState(0)
        for k in p:   # قيم غير تافهة كي لا تكون التدرجات صفرية
            p[k] = p[k] + rng.randn(*p[k].shape) * 0.1
        ids = rng.randint(0, 23, size=(3, 9))
        mask = (rng.rand(3, 9) > 0.4).astype(np.int64); mask[:, -1] = 1
        _, g = model.loss_and_grads(p, cfg, ids, mask)
        worst = 0.0
        for k in p:
            flat = p[k].reshape(-1)
            for idx in rng.choice(flat.size, size=min(4, flat.size), replace=False):
                old = flat[idx]
                flat[idx] = old + 1e-6; lp, _ = model.loss_and_grads(p, cfg, ids, mask)
                flat[idx] = old - 1e-6; lm, _ = model.loss_and_grads(p, cfg, ids, mask)
                flat[idx] = old
                num = (lp - lm) / 2e-6
                ana = g[k].reshape(-1)[idx]
                worst = max(worst, abs(num - ana) / (abs(num) + abs(ana) + 1e-7))
        self.assertLess(worst, 1e-4, worst)

    def test_causality(self):
        cfg = model.Config(vocab=20, d_model=8, n_layers=2, n_heads=2, d_ff=16, max_seq=12)
        p = model.init_params(cfg, seed=1, dtype=np.float64)
        a = np.array([[1, 2, 3, 4, 5]]); b = np.array([[1, 2, 3, 9, 9]])
        xa, _ = model.forward(p, cfg, a, keep=False); xb, _ = model.forward(p, cfg, b, keep=False)
        self.assertTrue(np.allclose(xa[0, :3], xb[0, :3]))


if __name__ == "__main__":
    unittest.main()

#!/usr/bin/env python3
"""يعيد توليد idrisi_template_words.json من نفس بذور train.py (بلا إعادة تدريب).
  python3 make_template_words.py build/idrisi_template_words.json [--train-samples 60000] [--seed 1]"""
import argparse, json, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from idrisi import datagen
ap = argparse.ArgumentParser(); ap.add_argument("out"); ap.add_argument("--train-samples", type=int, default=60000); ap.add_argument("--seed", type=int, default=1)
a = ap.parse_args()
w = datagen.template_words(datagen.generate(a.train_samples, a.seed))
json.dump({"format": 1, "words": w}, open(a.out, "w", encoding="utf-8"), ensure_ascii=False)
print(len(w), "words")

"""صيغة الأوزان الثنائية .idrisi (IDLM) المقروءة من Dart دون مكتبات خارجية.

التخطيط: 'IDLM' | u32 version | u32 headerLen | header JSON (UTF-8، مُحاذى لـ4 بايت بمسافات)
| بيانات float32 little-endian متتابعة بحسب جدول tensors (صف رئيسي [in,out]).
الرأس يحوي sha256 للبيانات وsha256 للمفردات كي يُرفض أي خلل أو عدم تطابق."""
import hashlib
import json
import struct

import numpy as np

from . import model, spec

MAGIC = b"IDLM"


def vocab_sha(tok_json: str) -> str:
    return hashlib.sha256(tok_json.encode("utf-8")).hexdigest()


def write_model(path, cfg, params, tok_json, meta=None):
    blobs, table, off = [], [], 0
    for name in model.tensor_names(cfg):
        a = np.ascontiguousarray(params[name].astype("<f4"))
        b = a.tobytes()
        table.append({"name": name, "shape": list(a.shape), "offset": off, "count": int(a.size)})
        blobs.append(b)
        off += len(b)
    data = b"".join(blobs)
    header = {"format": spec.FORMAT_VERSION, "config": cfg.to_dict(), "tensors": table,
              "data_sha256": hashlib.sha256(data).hexdigest(), "vocab_sha256": vocab_sha(tok_json),
              "meta": meta or {}}
    hb = json.dumps(header, ensure_ascii=False).encode("utf-8")
    hb += b" " * ((-len(hb)) % 4)
    with open(path, "wb") as f:
        f.write(MAGIC + struct.pack("<II", spec.FORMAT_VERSION, len(hb)) + hb + data)


def read_model(path):
    raw = open(path, "rb").read()
    if raw[:4] != MAGIC:
        raise ValueError("ليس ملف IDLM")
    ver, hl = struct.unpack("<II", raw[4:12])
    if ver != spec.FORMAT_VERSION:
        raise ValueError("إصدار غير مدعوم")
    header = json.loads(raw[12:12 + hl].decode("utf-8"))
    data = raw[12 + hl:]
    if hashlib.sha256(data).hexdigest() != header["data_sha256"]:
        raise ValueError("فشل فحص سلامة الأوزان")
    cfg = model.Config.from_dict(header["config"])
    params = {}
    for t in header["tensors"]:
        arr = np.frombuffer(data, "<f4", count=t["count"], offset=t["offset"]).reshape(t["shape"])
        params[t["name"]] = arr.astype(np.float32)
    return cfg, params, header

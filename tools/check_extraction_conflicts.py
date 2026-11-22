#!/usr/bin/env python3
"""Replays the B69 extraction behaviour (goals/decisions/projects, uncertainty,
confidence/source date, relations, contradictions kept for review) in Python.

WHAT THIS IS, AND IS NOT
  * Every REGULAR EXPRESSION, word list and threshold below is READ FROM THE
    DART SOURCE (android_app/lib/brain/extraction_*.dart), so an edit of a
    pattern in Dart is exercised here. The surrounding control flow (segment ->
    filter -> score -> classify -> resolve conflicts -> merge -> relate ->
    persist) is a hand TRANSCRIPTION of the Dart code, with plain dicts instead
    of the SQLite repositories (this change adds no SQL).
  * It does NOT compile or run Dart (no SDK here). Real validation needs:
      cd android_app && flutter pub get && flutter analyze lib/brain
      flutter test test/brain/extraction_test.dart test/brain/extraction_conflict_test.dart
Usage: python tools/check_extraction_conflicts.py
"""
import hashlib, re, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib/brain"
SRC = {n: (LIB / n).read_text(encoding="utf-8") for n in [
    "extraction_models.dart", "extraction_engine.dart", "extraction_classifier.dart",
    "extraction_deduplicator.dart", "extraction_persister.dart",
    "extraction_conflicts.dart", "extraction_relations.dart", "extraction_service.dart"]}

fails = []; n_pass = 0
def check(cond, msg):
    global n_pass
    print(("PASS " if cond else "FAIL ") + msg)
    if cond: n_pass += 1
    else: fails.append(msg)

# ------------------------------------------------------ Dart literal reader
_LIT = re.compile(r'''r"([^"]*)"|r'([^']*)'|'((?:\\.|[^'\\])*)'|"((?:\\.|[^"\\])*)"''')
def _decode(s):
    out = []; i = 0
    while i < len(s):
        c = s[i]
        if c == "\\" and i + 1 < len(s):
            n = s[i + 1]
            if n == "u" and re.fullmatch(r"[0-9A-Fa-f]{4}", s[i + 2:i + 6] or ""):
                out.append(chr(int(s[i + 2:i + 6], 16))); i += 6; continue
            out.append({"n": "\n", "t": "\t"}.get(n, n)); i += 2; continue
        out.append(c); i += 1
    return "".join(out)

def literals(chunk):
    res = []
    for m in _LIT.finditer(chunk):
        if m.group(1) is not None: res.append(m.group(1))
        elif m.group(2) is not None: res.append(m.group(2))
        elif m.group(3) is not None: res.append(_decode(m.group(3)))
        else: res.append(_decode(m.group(4)))
    return res

def balanced_call(src, start):
    """src[start] is just after '('; returns the text up to the matching ')'."""
    depth = 1; i = start; q = None
    while i < len(src):
        c = src[i]
        if q:
            if c == "\\" and not raw: i += 1
            elif c == q: q = None
        else:
            if c in "'\"":
                raw = i > 0 and src[i - 1] == "r"; q = c
            elif c == "(": depth += 1
            elif c == ")":
                depth -= 1
                if depth == 0: return src[start:i]
        i += 1
    raise ValueError("unbalanced")

def dart_regex(file, name, flags=0):
    m = re.search(r"final RegExp %s =\s*RegExp\(" % re.escape(name), SRC[file])
    body = balanced_call(SRC[file], m.end())
    body = body.split("caseSensitive:")[0]
    ci = "caseSensitive: false" in balanced_call(SRC[file], m.end())
    return re.compile("".join(literals(body)), (re.I if ci else 0) | flags)

def dart_set(file, name):
    m = re.search(r"const Set<String> %s = \{(.*?)\};" % re.escape(name), SRC[file], re.S)
    return set(literals(m.group(1)))

# ------------------------------------------------------------ deduplicator
STOP = dart_set("extraction_deduplicator.dart", "_stop")
def normalize(s):
    s = s.lower()
    s = re.sub("[\u064B-\u065F\u0670\u0640]", "", s)
    s = re.sub("[\u0623\u0625\u0622]", "\u0627", s).replace("\u0649", "\u064A").replace("\u0629", "\u0647")
    s = "".join(c if (c.isalpha() or c.isnumeric() or c.isspace()) else " " for c in s)
    return re.sub(r"\s+", " ", s).strip()
def tokens(t): return {x for x in normalize(t).split(" ") if len(x) >= 2 and x not in STOP}
def digest(t): return hashlib.sha256(t.encode()).hexdigest()
dm = re.search(r"this\.jaccardThreshold = ([\d.]+),\s*this\.containmentThreshold = ([\d.]+),\s*this\.minContainmentTokens = (\d+),\s*this\.maxSourcesPerItem = (\d+)", SRC["extraction_deduplicator.dart"])
JACC, CONT, MINCONT, MAXSRC = float(dm[1]), float(dm[2]), int(dm[3]), int(dm[4])
def text_similar(a, b):
    na, nb = normalize(a), normalize(b)
    if not na or not nb: return False
    if na == nb: return True
    ta, tb = tokens(a), tokens(b)
    if not ta or not tb: return False
    inter = len(ta & tb); union = len(ta) + len(tb) - inter
    if union > 0 and inter / union >= JACC: return True
    small = min(len(ta), len(tb))
    return small >= MINCONT and inter / small >= CONT

# -------------------------------------------------------- conflict detector
NEG = dart_set("extraction_conflicts.dart", "_negators")
CONTRACTION = dart_regex("extraction_conflicts.dart", "_contraction")
_opp_src = re.search(r"const List<\(String, String\)> _opposites = \[(.*?)\n\];", SRC["extraction_conflicts.dart"], re.S).group(1)
OPP = set()
for m in re.finditer(r"\(\s*('(?:\\.|[^'\\])*')\s*,\s*('(?:\\.|[^'\\])*')\s*\)", _opp_src):
    a, b = [literals(g)[0] for g in m.groups()]
    OPP.add((normalize(a), normalize(b)))
SLOTS = []
for m in re.finditer(r"_Slot\('(\w+)',\s*RegExp\(", SRC["extraction_conflicts.dart"]):
    body = balanced_call(SRC["extraction_conflicts.dart"], m.end())
    SLOTS.append((m.group(1), re.compile("".join(literals(body)))))
dd = re.search(r"this\.minSharedTokens = (\d+), this\.minSimilarity = ([\d.]+)", SRC["extraction_conflicts.dart"])
MIN_SHARED, MIN_SIM = int(dd[1]), float(dd[2])

def slot_values(text):
    n = normalize(text); out = {}
    for name, rx in SLOTS:
        m = rx.search(n)
        if m and name not in out:
            v = (m.group(1) or "").strip()
            if v: out[name] = v
    return out
def _ctokens(t): return tokens(CONTRACTION.sub(" not ", t))
def _overlap(x, y):
    shared = len(x & y)
    if shared < MIN_SHARED: return False
    union = len(x) + len(y) - shared
    return union > 0 and shared / union >= MIN_SIM
def conflict_check(existing, candidate):
    a, b = existing.strip(), candidate.strip()
    if not a or not b: return None
    if normalize(a) == normalize(b): return None
    sa, sb = slot_values(a), slot_values(b)
    for k, v in sa.items():
        o = sb.get(k)
        if o is None or o == v: continue
        va, vb = set(v.split(" ")), set(o.split(" "))
        if va >= vb or vb >= va: continue
        return "valueChange"
    ta, tb = _ctokens(a), _ctokens(b)
    negA, negB = bool(ta & NEG), bool(tb & NEG)
    ca, cb = ta - NEG, tb - NEG
    if negA != negB and _overlap(ca, cb): return "negation"
    for p1, p2 in OPP:
        a_first = p1 in ca and p2 not in ca and p2 in cb and p1 not in cb
        b_first = p2 in ca and p1 not in ca and p1 in cb and p2 not in cb
        if not (a_first or b_first): continue
        drop = {p1, p2}
        if _overlap(ca - drop, cb - drop): return "opposite"
    return None

# ------------------------------------------------------------ relation finder
rf = re.search(r"this\.minSharedTokens = (\d+), this\.minOverlap = ([\d.]+), this\.maxPerItem = (\d+)", SRC["extraction_relations.dart"])
R_SHARED, R_OVERLAP, R_MAX = int(rf[1]), float(rf[2]), int(rf[3])
def topic_score(a, b):
    ta, tb = tokens(a), tokens(b)
    smaller = min(len(ta), len(tb))
    if smaller < 3: return 0
    shared = len(ta & tb)
    if shared < R_SHARED: return 0
    r = shared / smaller
    return r if r >= R_OVERLAP else 0

# ------------------------------------------------------------------- engine
E = SRC["extraction_engine.dart"]
QUESTION = dart_regex("extraction_engine.dart", "_questionEnd")
LISTLINE = dart_regex("extraction_engine.dart", "_listLine")
SPLIT = dart_regex("extraction_engine.dart", "_sentenceSplit")
TRIVIAL = dart_regex("extraction_engine.dart", "_trivial")
SENSITIVE = dart_regex("extraction_engine.dart", "_sensitive")
UNCERTAIN = dart_regex("extraction_engine.dart", "_uncertain")
PATTERNS = []
_pl = E[E.index("final List<_Pattern> _patterns = ["):E.index("class _Scored")]
for m in re.finditer(r"_Pattern\(\s*ExtractionSignal\.(\w+),\s*([\d.]+),\s*(true|false),\s*RegExp\(", _pl):
    body = balanced_call(_pl, m.end())
    ci = "caseSensitive: false" in body
    PATTERNS.append((m.group(1), float(m.group(2)), m.group(3) == "true",
                     re.compile("".join(literals(body.split("caseSensitive:")[0])), re.I if ci else 0)))
cm = re.search(r"this\.minImportance = ([\d.]+),\s*this\.minChars = (\d+),\s*this\.maxChars = (\d+),\s*this\.maxItems = (\d+),\s*this\.minConfidence = ([\d.]+)", E)
MIN_IMP, MIN_CH, MAX_CH, MAX_ITEMS, MIN_CONF = float(cm[1]), int(cm[2]), int(cm[3]), int(cm[4]), float(cm[5])

def segment(raw):
    lines = raw.replace("\r\n", "\n").replace("\r", "\n").split("\n")
    out = []; plain = []; i = 0
    while i < len(lines):
        if LISTLINE.search(lines[i]):
            j = i
            while j < len(lines) and LISTLINE.search(lines[j]): j += 1
            if j - i >= 3:
                header = lines[i - 1].strip() if i > 0 else ""
                has_header = header.endswith(":") and plain and plain[-1].strip() == header
                if has_header: plain.pop()
                body = "\n".join(l.strip() for l in lines[i:j])
                out.append((header + "\n" + body if has_header else body, True))
            else:
                plain.extend(lines[i:j])
            i = j
        else:
            plain.append(lines[i]); i += 1
    for s in SPLIT.split("\n".join(plain)):
        t = (s or "").strip()
        if t: out.append((t, False))
    return out

def score(text, is_block, role):
    signals = set(); sc = 0.2
    if is_block: signals.add("procedure"); sc += 0.45
    plain = text.replace("\u2019", "'")
    for sig, w, user_only, rx in PATTERNS:
        if user_only and role != "user": continue
        if sig in signals: continue
        if rx.search(plain): signals.add(sig); sc += w
    if not signals and role == "assistant": signals.add("factual"); sc += 0.1
    if 40 <= len(text) <= 400: sc += 0.1
    return signals, min(sc, 1.0)

def cut(s, mx):
    t = s.strip()
    if len(t) <= mx: return t
    head = t[:mx]; sp = head.rfind(" ")
    return (head[:sp] if sp > mx // 2 else head).strip()
LISTMARK = re.compile(r"^\s*(?:[0-9\u0660-\u0669]+[\.\)\-:]|[-*\u2022])\s*")
def title_of(text, mx):
    first = text.strip().split("\n")[0].strip()
    first = LISTMARK.sub("", first, count=1)
    m = re.search("[.!?\u061F:\u2026]", first)
    if m and m.start() >= 8: first = first[:m.start()]
    t = cut(first, min(mx, 60))
    return t or cut(text, mx)

def classify(text, role, is_block, signals):
    def conf(n, base=0.5): return min(base + 0.15 * n, 0.95)
    s = signals
    if role == "user" and not is_block:
        if "decision" in s: return "memory", "decision", conf(2)
        if "goal" in s: return "memory", "goal", conf(1)
        if "project" in s: return "memory", "project", conf(1)
    if is_block or "procedure" in s: return "skill", "procedure", 0.8 if is_block else conf(1)
    if "lesson" in s:
        n = 1 + ("outcomeSuccess" in s) + ("outcomeFailure" in s)
        return "experience", "lesson", conf(n)
    if role == "user":
        if "instruction" in s: return "memory", "instruction", conf(1)
        if "preference" in s: return "memory", "preference", conf(1)
        if "personalFact" in s: return "memory", "fact", conf(1)
    if "outcomeSuccess" in s or "outcomeFailure" in s: return "experience", "lesson", conf(1, 0.4)
    if "definition" in s: return "knowledge", "definition", conf(1)
    return "knowledge", "fact", conf(len(s), 0.4)

def build(text, cat, typ, conf, imp, conv, msg_id, at, src_date):
    text = text.strip()
    if cat == "memory": content, title = cut(text, 2000), title_of(text, 120)
    elif cat == "knowledge": content, title = cut(text, 4000), title_of(text, 120)
    elif cat == "experience": content, title = cut(text, 4000), title_of(text, 120)
    else: content, title = cut(text, 4000), title_of(text, 80)
    ident = content if cat == "memory" else title + " " + content
    key = cat + ":" + digest(normalize(ident))[:12]
    src = dict(conversationId=conv, messageIds=[msg_id], contentHash=digest(normalize(text)),
               extractedAt=at, sourceDate=src_date)
    return dict(key=key, category=cat, title=title, content=content, type=typ, importance=imp,
                confidence=conf, sources=[src], mergedCount=1)

def item_source_date(it):
    return max((s["sourceDate"] or s["extractedAt"]) for s in it["sources"])

def similar_items(a, b):
    if a["category"] != b["category"]: return False
    if a["category"] == "skill" and normalize(a["title"]) == normalize(b["title"]): return True
    ident = lambda i: i["content"] if i["category"] == "memory" else i["title"] + " " + i["content"]
    return text_similar(ident(a), ident(b))

def merge_items(keep, other):
    seen = set(); src = []
    for s in keep["sources"] + other["sources"]:
        k = s["conversationId"] + "|" + s["contentHash"]
        if k not in seen and len(src) < MAXSRC: seen.add(k); src.append(s)
    out = dict(keep)
    if len(other["content"]) > len(keep["content"]): out["content"] = other["content"]
    out["importance"] = max(keep["importance"], other["importance"])
    out["confidence"] = max(keep["confidence"], other["confidence"])
    out["sources"] = src; out["mergedCount"] = keep["mergedCount"] + other["mergedCount"]
    return out

def extract(conv, messages, at="2026-11-20T00:00:00.000Z"):
    """messages: list of (role, text[, iso_timestamp])."""
    rejected = {}
    def rej(r): rejected[r] = rejected.get(r, 0) + 1
    scored = []  # (importance, item, message_id)
    for idx, m in enumerate(messages):
        role, text = m[0], m[1]; ts = m[2] if len(m) > 2 else None
        if role == "system": continue
        for seg, is_block in segment(text):
            t = seg.strip()
            if len(t) < MIN_CH: rej("tooShort"); continue
            if SENSITIVE.search(t): rej("sensitive"); continue
            if not is_block:
                if QUESTION.search(t): rej("question"); continue
                if len(t) < 25 and TRIVIAL.search(t.lower()): rej("trivial"); continue
                if UNCERTAIN.search(t): rej("uncertain"); continue
            if len(t) > MAX_CH: t = t[:MAX_CH]
            signals, imp = score(t, is_block, role)
            if imp < MIN_IMP: rej("lowImportance"); continue
            cat, typ, conf = classify(t, role, is_block, signals)
            if conf < MIN_CONF: rej("uncertain"); continue
            item = build(t, cat, typ, conf, imp, conv, str(idx), at, ts)
            scored.append((imp, item, str(idx)))
    if len(scored) > MAX_ITEMS:
        scored.sort(key=lambda e: -e[0])
        for _ in range(MAX_ITEMS, len(scored)): rej("limitReached")
        scored = scored[:MAX_ITEMS]
    # contradictions BEFORE merging
    dropped = set(); conflicts = []
    for i in range(len(scored)):
        if i in dropped: continue
        for j in range(i + 1, len(scored)):
            if i in dropped: break
            if j in dropped: continue
            a, b = scored[i][1], scored[j][1]
            if a["category"] != b["category"] or a["category"] not in ("memory", "knowledge"): continue
            r = conflict_check(a["content"], b["content"])
            if r is None: continue
            keep_b = b["importance"] > a["importance"] or (b["importance"] == a["importance"] and b["confidence"] > a["confidence"])
            dropped.add(i if keep_b else j); rej("contradiction")
            conflicts.append(dict(reason=r, keptKey=(b if keep_b else a)["key"], rejected=(a if keep_b else b)))
    scored = [e for i, e in enumerate(scored) if i not in dropped]
    # same-message relations
    by_msg = {}
    for _, it, mid in scored: by_msg.setdefault(mid, []).append(it)
    rels = []
    for grp in by_msg.values():
        of = lambda c: [i for i in grp if i["category"] == c]
        for k in of("knowledge"):
            for m in of("memory"): rels.append(("knowledgeFromMemory", k["key"], m["key"], "sameMessage"))
        for s in of("skill"):
            for k in of("knowledge"): rels.append(("skillUsesKnowledge", s["key"], k["key"], "sameMessage"))
            for x in of("experience"): rels.append(("skillUsesExperience", s["key"], x["key"], "sameMessage"))
    # merge
    kept = []; remap = {}; merged = 0
    for _, it, _m in scored:
        tgt = next((i for i, k in enumerate(kept) if similar_items(k, it)), -1)
        if tgt < 0: kept.append(it); remap[it["key"]] = it["key"]
        else: kept[tgt] = merge_items(kept[tgt], it); remap[it["key"]] = kept[tgt]["key"]; merged += 1
    seen = set(); out_rels = []
    for kind, f, t, basis in rels:
        f, t = remap.get(f), remap.get(t)
        if f is None or t is None or f == t: continue
        if (kind, f, t) not in seen: seen.add((kind, f, t)); out_rels.append((kind, f, t, basis))
    txt = lambda i: i["content"] if i["category"] == "memory" else i["title"] + " " + i["content"]
    for frm, to, kind in [("knowledge", "memory", "knowledgeFromMemory"), ("skill", "knowledge", "skillUsesKnowledge"), ("skill", "experience", "skillUsesExperience")]:
        for f in [i for i in kept if i["category"] == frm]:
            sc = sorted(((topic_score(txt(f), txt(t)), t) for t in kept if t["category"] == to and t["key"] != f["key"]), key=lambda x: -x[0])
            sc = [(s, t) for s, t in sc if s > 0]
            for s, t in sc[:R_MAX]:
                if (kind, f["key"], t["key"]) not in seen:
                    seen.add((kind, f["key"], t["key"])); out_rels.append((kind, f["key"], t["key"], "sharedTopic"))
    return dict(items=kept, relations=out_rels, rejected=rejected, merged=merged, conflicts=conflicts)

# ---------------------------------------------------------------- persister
class Store:
    """Dict stand-in for the four repositories (rows: id, content/title, metadata)."""
    def __init__(self): self.rows = {c: [] for c in ("memory", "knowledge", "experience", "skill")}; self.n = 0; self.links = set()
    def add(self, cat, item, meta):
        self.n += 1; r = dict(id="%s-%d" % (cat[:1], self.n), title=item["title"], content=item["content"],
                              archived=False, metadata=meta); self.rows[cat].append(r); return r["id"]
def log_conflict(meta, item, reason, row_id, at):
    meta = {k: v for k, v in meta.items()}
    ex = dict(meta.get("extraction", {})); recs = list(ex.get("conflicts", []))
    rid = digest("%s|%s|%s" % (reason, item["key"], row_id))[:12]
    rec = dict(id=rid, reason=reason, status="open", detectedAt=at,
               candidate=dict(key=item["key"], category=item["category"], type=item["type"],
                              text=item["content"][:300], importance=item["importance"],
                              confidence=item["confidence"], sourceDate=item_source_date(item),
                              sources=item["sources"][:3]))
    for i, r in enumerate(recs):
        if r["id"] == rid: recs[i] = rec; break
    else: recs.append(rec)
    while len(recs) > 8:
        d = next((i for i, r in enumerate(recs) if r["status"] != "open"), None)
        recs.pop(0 if d is None else d)
        if d is None: ex["conflictsOverflow"] = ex.get("conflictsOverflow", 0) + 1
    ex["conflicts"] = recs; meta["extraction"] = ex; return meta
def merge_meta(meta, item, at):
    meta = dict(meta); ex = dict(meta.get("extraction", {})); seen = set(); srcs = []
    for s in list(ex.get("sources", [])) + item["sources"]:
        k = s["conversationId"] + "|" + s["contentHash"]
        if k not in seen and len(srcs) < MAXSRC: seen.add(k); srcs.append(s)
    old_sd = ex.get("sourceDate"); new_sd = item_source_date(item)
    ex.update(policy="extractOnly", importance=max(ex.get("importance", 0), item["importance"]),
              confidence=max(ex.get("confidence", 0), item["confidence"]),
              mergedCount=ex.get("mergedCount", 1) + item["mergedCount"], lastSeenAt=at,
              sourceDate=old_sd if (old_sd and old_sd > new_sd) else new_sd, sources=srcs)
    meta["extraction"] = ex; return meta
def persist(store, result, at="2026-11-20T01:00:00.000Z"):
    outcomes = []; ids = {}
    for cat in ("memory", "knowledge", "experience", "skill"):
        for item in [i for i in result["items"] if i["category"] == cat]:
            status = None; rid = None
            rows = store.rows[cat]
            if cat in ("memory", "knowledge"):
                for r in rows:
                    if r["archived"]: continue
                    reason = conflict_check(r["content"], item["content"])
                    if reason:
                        r["metadata"] = log_conflict(r["metadata"], item, reason, r["id"], at)
                        status, rid = "conflict", r["id"]; break
            if status is None:
                for r in rows:
                    same = (cat == "skill" and normalize(r["title"]) == normalize(item["title"]))
                    ident = (lambda x, y: text_similar(x, y))
                    a = r["content"] if cat == "memory" else r["title"] + " " + r["content"]
                    b = item["content"] if cat == "memory" else item["title"] + " " + item["content"]
                    if same or ident(a, b):
                        r["metadata"] = merge_meta(r["metadata"], item, at); status, rid = "merged", r["id"]; break
            if status is None:
                meta = {"extraction": dict(policy="extractOnly", importance=item["importance"],
                        confidence=item["confidence"], mergedCount=item["mergedCount"], lastSeenAt=at,
                        sourceDate=item_source_date(item), sources=item["sources"][:MAXSRC])}
                rid = store.add(cat, item, meta); status = "created"
            if status != "conflict": ids[item["key"]] = rid
            outcomes.append((item["key"], cat, status, rid))
    for kind, f, t, _b in result["relations"]:
        if f in ids and t in ids: store.links.add((kind, ids[f], ids[t]))
    return outcomes

# ============================================================== the checks
src_all = "\n".join(SRC.values())
def user(t, ts=None): return ("user", t, ts) if ts else ("user", t)
def bot(t): return ("assistant", t)

# --- A. patterns are read from Dart
check(len(PATTERNS) >= 11 and {"goal", "decision", "project"} <= {p[0] for p in PATTERNS}, "A1 Dart patterns for goal / decision / project are present (%d patterns)" % len(PATTERNS))
check(UNCERTAIN.search("Maybe I prefer tea") is not None and UNCERTAIN.search("\u0631\u0628\u0645\u0627 \u0623\u0641\u0636\u0644 \u0627\u0644\u0634\u0627\u064A") is not None, "A2 hedging regex matches English and Arabic")
check(UNCERTAIN.search("I prefer dark mode for all my apps.") is None, "A3 hedging regex ignores a plain statement")

# --- B. Step 1-2: preferences, goals, decisions, projects
r = extract("c1", [user("I prefer dark mode for all my apps."),
                   user("My goal is to ship the first beta before December."),
                   user("We decided to use SQLite as the main database."),
                   user("I'm working on a Flutter app called Idrici Brain.")])
types = {i["type"] for i in r["items"] if i["category"] == "memory"}
check({"preference", "goal", "decision", "project"} <= types, "B1 preference, goal, decision and project become memory types: %s" % sorted(types))
check(all(i["category"] == "memory" for i in r["items"]), "B2 all four are memory items (no new category)")
r = extract("c1", [user("My goal is to learn how to swim this year.")])
check([i["type"] for i in r["items"]] == ["goal"], "B3 a goal containing 'how to' stays a goal, not a skill")
r = extract("c1", [user("\u0647\u062F\u0641\u064A \u0623\u0646 \u0623\u062A\u0639\u0644\u0645 \u0627\u0644\u0628\u0631\u0645\u062C\u0629 \u0647\u0630\u0647 \u0627\u0644\u0633\u0646\u0629."),
                   user("\u0642\u0631\u0631\u062A \u0623\u0646 \u0623\u0633\u062A\u062E\u062F\u0645 \u0642\u0627\u0639\u062F\u0629 \u0628\u064A\u0627\u0646\u0627\u062A \u0645\u062D\u0644\u064A\u0629 \u0641\u064A \u0647\u0630\u0627 \u0627\u0644\u0645\u0634\u0631\u0648\u0639.")])
check({i["type"] for i in r["items"]} == {"goal", "decision"}, "B4 Arabic goal and decision are extracted: %s" % [i["type"] for i in r["items"]])
# existing behaviour is kept
sample = [user("My name is Ahmed and I live in Cairo. Thanks!"), user("I prefer dark mode for all my apps."),
          user("My password is hunter2 please remember it."), bot("SQLite is a lightweight embedded database engine."),
          bot("The problem was that the migration ran twice, and adding a lock fixed it."),
          bot("Docker is a tool for running containers.\nHow to start one:\n1. Install Docker\n2. Run the image\n3. Check the logs")]
r = extract("c1", sample); cats = {i["category"] for i in r["items"]}
check(cats == {"memory", "knowledge", "experience", "skill"}, "B5 existing sample still yields the four categories")
check(r["rejected"].get("sensitive") == 1 and not any("hunter2" in i["content"] for i in r["items"]), "B6 secrets still rejected")

# --- C. Step 4: importance, confidence, source date
r = extract("c1", [user("We decided to use SQLite as the main database.", "2026-11-03T10:00:00+00:00")] if False else [("user", "We decided to use SQLite as the main database.", "2026-11-03T10:00:00.000Z")])
it = r["items"][0]
check(0 < it["importance"] <= 1 and 0 < it["confidence"] <= 1, "C1 importance and confidence are both in 0..1 (%.2f / %.2f)" % (it["importance"], it["confidence"]))
check(item_source_date(it) == "2026-11-03T10:00:00.000Z", "C2 the source date is the message date")
r = extract("c1", [user("I prefer dark mode for all my apps.")])
check(item_source_date(r["items"][0]) == "2026-11-20T00:00:00.000Z", "C3 without a message date the extraction time is used")
check("sourceDate" in src_all and "'sourceDate': item.sourceDate" in SRC["extraction_persister.dart"], "C4 the Dart persister stores sourceDate in metadata")

# --- D. unconfirmed information is rejected
for t in ["Maybe I prefer dark mode for all my apps.", "I think my project is called Idrici Brain.",
          "I'm not sure but I live in Cairo these days.", "Apparently the migration always runs twice on this phone."]:
    r = extract("c2", [user(t)])
    check(not r["items"] and r["rejected"].get("uncertain") == 1, "D1 uncertain rejected: %r" % t[:45])
r = extract("c2", [user("\u0631\u0628\u0645\u0627 \u0623\u0641\u0636\u0644 \u0627\u0644\u0648\u0636\u0639 \u0627\u0644\u062F\u0627\u0643\u0646 \u0641\u064A \u0643\u0644 \u062A\u0637\u0628\u064A\u0642\u0627\u062A\u064A.")])
check(not r["items"] and r["rejected"].get("uncertain") == 1, "D2 Arabic hedged statement rejected")
check(MIN_CONF == 0.5, "D3 minConfidence default is 0.5 (no existing classification is below it)")

# --- E. detector
cases = [("I like dark mode for the app.", "I don't like dark mode for the app.", "negation"),
         ("I like dark mode for the app.", "I do not like dark mode for the app.", "negation"),
         ("I prefer dark mode in all apps.", "I prefer light mode in all apps.", "opposite"),
         ("My name is Ahmed and I live in Cairo.", "My name is Omar and I live in Cairo.", "valueChange"),
         ("I live in Cairo.", "I live in Dubai.", "valueChange"),
         ("I work at Acme Corp.", "I work at Globex.", "valueChange"),
         ("I am 30 years old.", "I am 31 years old.", "valueChange"),
         ("\u0627\u0633\u0645\u064A \u0623\u062D\u0645\u062F", "\u0627\u0633\u0645\u064A \u0639\u0645\u0631", "valueChange"),
         ("\u0623\u062D\u0628 \u0627\u0644\u0648\u0636\u0639 \u0627\u0644\u062F\u0627\u0643\u0646 \u0641\u064A \u062A\u0637\u0628\u064A\u0642\u0627\u062A\u064A", "\u0623\u0643\u0631\u0647 \u0627\u0644\u0648\u0636\u0639 \u0627\u0644\u062F\u0627\u0643\u0646 \u0641\u064A \u062A\u0637\u0628\u064A\u0642\u0627\u062A\u064A", "opposite"),
         ("\u0623\u062D\u0628 \u0627\u0644\u0648\u0636\u0639 \u0627\u0644\u062F\u0627\u0643\u0646 \u0641\u064A \u062A\u0637\u0628\u064A\u0642\u0627\u062A\u064A", "\u0644\u0627 \u0623\u062D\u0628 \u0627\u0644\u0648\u0636\u0639 \u0627\u0644\u062F\u0627\u0643\u0646 \u0641\u064A \u062A\u0637\u0628\u064A\u0642\u0627\u062A\u064A", "negation")]
for a, b, exp in cases:
    check(conflict_check(a, b) == exp and conflict_check(b, a) == exp, "E1 %s: %r vs %r" % (exp, a[:32], b[:32]))
no = [("My name is Ahmed.", "My name is Ahmed Ali."), ("I live in Cairo.", "I live in Cairo and I like it."),
      ("I prefer dark mode in all apps.", "I prefer dark mode in all apps."),
      ("I prefer dark mode in all apps.", "My goal is to ship the beta in December."),
      ("SQLite is a lightweight embedded database engine.", "Docker is a tool for running containers."),
      ("I like dark mode.", "I don't like spicy food at all.")]
for a, b in no: check(conflict_check(a, b) is None, "E2 no conflict: %r vs %r" % (a[:30], b[:30]))

# --- F. Step 5 inside one conversation: contradiction rejected, kept one stays
r = extract("c3", [user("I like dark mode for all my apps."), user("I don't like dark mode for all my apps.")])
check(len(r["items"]) == 1 and r["rejected"].get("contradiction") == 1 and len(r["conflicts"]) == 1,
      "F1 contradicting pair: one kept, one rejected, one conflict recorded")
check(r["merged"] == 0, "F2 opposite statements are NOT merged as duplicates")
check(r["conflicts"][0]["reason"] == "negation" and r["conflicts"][0]["keptKey"] == r["items"][0]["key"], "F3 conflict names reason and kept item")
r = extract("c3", [user("I prefer dark mode for all my apps."), user("I really prefer dark mode for all my apps.")])
check(len(r["items"]) == 1 and r["merged"] == 1 and not r["conflicts"], "F4 genuine duplicates still merge, incl. 'I really prefer' (existing test intent)")

# --- G. persistence: earlier information is never deleted or overwritten
st = Store()
r1 = extract("c1", [user("My name is Ahmed and I live in Cairo."), user("I like dark mode for all my apps.")])
persist(st, r1)
before = [(x["id"], x["content"]) for x in st.rows["memory"]]
r2 = extract("c2", [user("My name is Omar and I live in Cairo."), user("I don't like dark mode for all my apps.")], at="2026-11-21T00:00:00.000Z")
oc = persist(st, r2)
check([o[2] for o in oc] == ["conflict", "conflict"], "G1 both contradicting items are refused (status conflict): %s" % [o[2] for o in oc])
check([(x["id"], x["content"]) for x in st.rows["memory"]] == before, "G2 stored rows unchanged: same ids, same content, nothing added or removed")
logged = [c for x in st.rows["memory"] for c in x["metadata"]["extraction"].get("conflicts", [])]
check(len(logged) == 2 and all(c["status"] == "open" for c in logged), "G3 two OPEN conflict records are logged on the existing rows")
check({c["reason"] for c in logged} == {"valueChange", "negation"}, "G4 reasons recorded: %s" % sorted(c["reason"] for c in logged))
check(all(c["candidate"]["text"] and c["candidate"]["sourceDate"] and c["candidate"]["sources"] for c in logged), "G5 each record keeps the refused sentence, its source date and sources")
persist(st, r2)
logged2 = [c for x in st.rows["memory"] for c in x["metadata"]["extraction"].get("conflicts", [])]
check(len(logged2) == 2, "G6 reprocessing the same source logs the same conflicts once")
n_rows = sum(len(v) for v in st.rows.values())
persist(st, r1)
check(sum(len(v) for v in st.rows.values()) == n_rows, "G7 reprocessing the original source creates nothing new")
check(not any(c["candidate"]["text"].lower().find("password") >= 0 for c in logged), "G8 no secret reaches the conflict log")
# conflicts never leak into relations
check(not st.links, "G9 no link points to a row that only received a conflict record")

# --- H. log cap keeps a visible trace
meta = {}
for i in range(10):
    it = dict(key="memory:%02d" % i, category="memory", type="fact", content="x%d" % i, importance=.5, confidence=.6,
              sources=[dict(conversationId="c", messageIds=["0"], contentHash=str(i), extractedAt="2026-11-20T00:00:00.000Z", sourceDate=None)])
    meta = log_conflict(meta, it, "negation", "m-1", "2026-11-20T00:00:00.000Z")
ex = meta["extraction"]
check(len(ex["conflicts"]) == 8 and ex["conflictsOverflow"] == 2, "H1 log capped at 8; the 2 dropped open records are counted in conflictsOverflow")

# --- I. Step 3: relations
r = extract("c4", [user("I'm working on the Idrici Brain project, a local Android memory system."),
                   bot("Idrici Brain is a local Android memory system that stores knowledge in a SQLite database on the phone."),
                   user("Remember that the Idrici Brain local SQLite database is the single source of truth.")])
kinds = {(k, b) for k, _f, _t, b in r["relations"]}
check(any(k == "knowledgeFromMemory" for k, _b in kinds), "I1 a knowledge item is related to a memory item (%s)" % sorted(kinds))
check(any(b == "sharedTopic" for _k, b in kinds), "I2 relations between DIFFERENT messages are found by shared topic")
check(topic_score("alpha beta gamma delta", "epsilon zeta eta theta") == 0, "I3 unrelated texts get no relation")
st = Store(); persist(st, r)
check(len(st.links) >= 1, "I4 relations are stored through links (%d)" % len(st.links))

# --- J. static guards on the Dart source (no destructive call, same system)
pers = SRC["extraction_persister.dart"]; conf_src = SRC["extraction_conflicts.dart"]
check(not re.search(r"\.(delete|archive|remove)\w*\(", pers) and not re.search(r"(memories|knowledge)\.(delete|archive)", conf_src),
      "J1 persister and conflict log never delete or archive stored rows")
check("CREATE TABLE" not in src_all and "rawExecute" not in src_all and "brain.raw" not in src_all, "J2 no table, no SQL: the log lives in existing row metadata")
check(all(("class " + c) in src_all for c in ["ExtractionConflictDetector", "ExtractionConflictRecord", "ExtractionConflictReview", "ExtractionRelationFinder", "KnowledgeExtractionEngine", "ExtractionPersister", "ConversationExtractionService"]),
      "J3 existing engine, persister and service are extended, not replaced")
check("ExtractionRejection.contradiction" in E and "ExtractionRejection.uncertain" in E, "J4 engine rejects with the new reasons")
check("conflictDetector.check(m.content, item.content)" in pers and pers.index("conflictDetector.check(m.content") < pers.index("deduplicator.textSimilar(m.content"),
      "J5 the persister checks contradiction BEFORE similarity (memories)")
check(pers.index("conflictDetector.check(k.content") < pers.index("deduplicator.textSimilar(\n          '${k.title}"), "J6 same order for knowledge")
check("storesFullConversation => false" in SRC["extraction_models.dart"].replace("bool get storesFullConversation", "storesFullConversation").replace(" => false;", " => false") or "storesFullConversation => false" in SRC["extraction_models.dart"], "J7 EXTRACT-only guarantee is still in the models")
check("ExtractionPolicy.extractOnly" in SRC["extraction_models.dart"], "J8 ExtractionPolicy.extractOnly still the only policy")

print("\n%d PASS, %d FAIL" % (n_pass, len(fails)))
print("NOTE: regexes/word lists come from the Dart source; control flow is a Python transcription. Dart was NOT compiled or run.")
sys.exit(1 if fails else 0)

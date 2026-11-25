"""C19-A: MODEL check of the lessons rules (Python port, NOT the Dart code).
Parsed straight from the Dart sources: enums, constants, the action catalog and the classifier pattern labels.
The log is written by the C17 Python model; entry files are read and re-verified the way the Dart analyzer does.
Run: python3 -I C19A_tools/lessons_model_check.py <project_root>"""
import sys, re, json, hashlib, tempfile, itertools, os
from pathlib import Path
from datetime import datetime, timezone

root = Path(sys.argv[1]).resolve()
sys.path.insert(0, str(root / 'C17_tools'))
import attempt_log_model as m
LIB = root / 'nasiyah_workspaces/c12-zip-reader/source/android_app/lib/nasiyah'
cls_src = (LIB / 'nasiyah_attempt_classifier.dart').read_text(encoding='utf-8')
les_src = (LIB / 'nasiyah_lessons.dart').read_text(encoding='utf-8')
PATTERNS = [(c, l, re.compile(p, re.IGNORECASE)) for c, l, p in
            re.findall(r"_Pattern\(AttemptCategory\.(\w+),\s*'([^']+)',\s*r'([^']*)'\)", cls_src)]
CATS = re.search(r'enum AttemptCategory \{([^}]*)\}', cls_src).group(1).replace(',', ' ').split()
GENESIS = '0' * 64
CONF = ['high', 'medium', 'low']
cat_block = re.search(r'actionCatalog = \{(.*?)\n  \};', les_src, re.S).group(1)
CATALOG = {k: ''.join(re.findall(r"'((?:[^'\\]|\\.)*)'", v)) for k, v in
           re.findall(r"'([\w-]+)':\s*((?:'(?:[^'\\]|\\.)*'\s*)+),", cat_block)}
MIN_ATTEMPTS = int(re.search(r'static const int minAttempts = (\d+);', les_src).group(1))
HIGH_MIN = int(re.search(r'static const int highConfidenceMinAttempts = (\d+);', les_src).group(1))
FOLDER = re.search(r"static const String folderName = '([^']+)';", les_src).group(1)
FILE = re.search(r"static const String fileName = '([^']+)';", les_src).group(1)

# ---------------- classifier / analyzer ports (C18-B / C18-C rules, unchanged) ----------------
def classify(e):
    if e['result'] == 'success':
        if not (e['tests'] and all(t['status'] == 'passed' for t in e['tests']) and not e['errors']):
            return 'insufficientData', [], []
        return 'success', [dict(category='success', source='result', text='ok', testName=None, pattern=None)], ['success']
    if e['result'] == 'inProgress': return 'insufficientData', [], []
    ev = []
    for t in e['tests']:
        if t['status'] == 'failed': ev.append(dict(category='testFailure', source='failedTest', text=t['detail'], testName=t['name'], pattern=None))
    def scan(source, text, name=None):
        for c, l, rx in PATTERNS:
            if rx.search(text): ev.append(dict(category=c, source=source, text=text, testName=name, pattern=l))
    for s, text, name in e['errors']: scan(s, text, name)
    for t in e['tests']:
        if t['status'] == 'notRun': scan('notRunTest', t['detail'], t['name'])
    cands = [c for c in CATS if any(x['category'] == c for x in ev)]
    if len(cands) == 1: return cands[0], ev, cands
    return 'insufficientData', ev, cands

def independent_sources(ev):
    keys = set()
    for x in ev:
        if x['pattern'] is None: continue
        keys.add(f"{x['source']}|{x.get('testName')}|{x['text']}")
        if x['source'] == 'notRunTest': keys.add(f"status|{x.get('testName')}")
    return len(keys)

def analyze(e, entries):
    cat, ev, cands = classify(e)
    mine = sorted([r for r in entries if r['attempt'] == e['number']], key=lambda r: r['seq'])
    sup = [r for r in mine if r['type'] in ('started', 'finished')]
    has_notes = any(r['type'] == 'note' for r in mine)
    if cat == 'success':
        conf = 'high' if any(t['status'] == 'passed' and t['kind'] in ('real', 'dart') for t in e['tests']) else 'medium'
    elif cat == 'testFailure': conf = 'high'
    elif cat in ('codeFailure', 'environmentIssue'): conf = 'medium' if independent_sources(ev) >= 2 else 'low'
    else: conf = 'low'
    if has_notes and conf == 'high': conf = 'medium'
    return dict(number=e['number'], goal=e['goal'], category=cat, confidence=conf, sufficient=cat != 'insufficientData',
                evidence=ev, supporting=sup)

# ---------------- entry reading (mirror of the Dart analyzer) ----------------
def read_entries(log_dir):
    d = Path(log_dir) / 'entries'
    if not d.exists(): return [], GENESIS, None
    names = []
    for p in d.iterdir():
        if p.is_symlink(): return [], '', f'Symbolic links are not allowed: {p.name}'
        if p.name.endswith('.tmp') and p.is_file(): continue
        if not p.is_file() or not re.fullmatch(r'\d{6}\.json', p.name): return [], '', f'Unexpected item in the log: {p.name}'
        names.append(p.name)
    names.sort(); refs = []; prev = GENESIS
    for i, n in enumerate(names):
        seq = i + 1
        if n != f'{seq:06d}.json': return [], '', f'Entry sequence is broken: expected {seq:06d}.json but found {n}.'
        raw = json.loads((d / n).read_text())
        body, h = raw['body'], raw['hash']
        if raw.get('seq') != seq or raw.get('prev') != prev: return [], '', f'Entry {n}: does not follow the previous entry'
        if hashlib.sha256(f'{prev}\n{seq}\n{body}'.encode()).hexdigest() != h: return [], '', f'Entry {n}: fingerprint mismatch (the entry was changed)'
        b = json.loads(body)
        refs.append(dict(seq=seq, fileName=n, type=b['type'], attempt=b['attempt'], at=b['at'], hash=h)); prev = h
    return refs, prev, None

def extract_record(a):
    errs = []
    if a['failure_reason'] is not None: errs.append(('failureReason', a['failure_reason'], None))
    if a['stop_reason'] is not None: errs.append(('stopReason', a['stop_reason'], None))
    for t in a['tests']:
        if t['status'] == 'failed': errs.append(('failedTest', t.get('detail', ''), t['name']))
    return dict(number=a['number'], goal=a['goal'], result=a['state'], errors=errs,
                tests=[dict(name=t['name'], kind=t['kind'], status=t['status'], detail=t.get('detail', '')) for t in a['tests']])

# ---------------- lessons port (C19-A rules) ----------------
def lesson_id(kind, key): return 'L-' + hashlib.sha256(f'{kind}|{key}'.encode()).hexdigest()[:12]
def weakest(cs): return max(cs, key=CONF.index)
def action_for(key, mut=None):
    category, label = key.split(':', 1)
    if category == 'testFailure': return f'Run the test "{label}" early in the attempt and read its recorded detail before changing related code; do not record success while it fails.'
    if mut == 'invent_action': return CATALOG.get(label, 'Be careful next time.')
    return CATALOG.get(label)

def derive(extracts, findings, mut=None):
    MIN = 1 if mut == 'single_ok' else MIN_ATTEMPTS
    by = {e['number']: e for e in extracts}
    groups = {}
    def add(kind, key, f, ev, tests, test_name=None, contrary=None):
        g = groups.setdefault(f'{kind}|{key}', dict(kind=kind, key=key, test_name=test_name, contrary=contrary, members=[]))
        if any(x['f']['number'] == f['number'] for x in g['members']): return
        g['members'].append(dict(f=f, ev=ev, tests=tests))
    nm = (lambda s: s.lower()) if mut == 'fuzzy_name' else (lambda s: s)
    for f in findings:
        if not f['sufficient']: continue
        e = by.get(f['number']); cat = f['category']
        if cat in ('codeFailure', 'environmentIssue'):
            labels = []
            for ev in f['evidence']:
                if ev['category'] == cat and ev['pattern'] is not None and ev['pattern'] not in labels: labels.append(ev['pattern'])
            for label in labels:
                add('failureReason', f'{cat}:{label}', f, [ev for ev in f['evidence'] if ev['category'] == cat and ev['pattern'] == label], [])
        elif cat == 'testFailure':
            names = []
            for ev in f['evidence']:
                if ev['category'] == 'testFailure' and ev['source'] == 'failedTest' and ev['testName'] is not None and ev['testName'] not in names: names.append(ev['testName'])
            for name in names:
                add('failureReason', 'testFailure:' + nm(name), f, [ev for ev in f['evidence'] if ev['category'] == 'testFailure' and ev['testName'] == name],
                    [] if e is None else [t for t in e['tests'] if t['name'] == name and t['status'] == 'failed'], name, 'passed')
        elif cat == 'success':
            if e is None: continue
            passed = [t for t in e['tests'] if t['status'] == 'passed']
            kinds = []
            strong_kinds = ('real', 'dart', 'model', 'other') if mut == 'verified_by_model' else ('real', 'dart')
            for t in passed:
                if t['kind'] in strong_kinds and t['kind'] not in kinds: kinds.append(t['kind'])
            for k in kinds: add('successPattern', f'verified-by:{k}', f, f['evidence'], [t for t in passed if t['kind'] == k])
            seen = []
            for t in passed:
                i = f"{t['kind']}:{t['name']}"
                if i in seen: continue
                seen.append(i)
                add('successPattern', f'passed-test:{i}', f, f['evidence'], [x for x in passed if x['kind'] == t['kind'] and x['name'] == t['name']], t['name'], 'failed')
    success, failure, actions, skipped = [], [], [], []
    for gk in sorted(groups):
        g = groups[gk]
        allm = sorted(g['members'], key=lambda x: x['f']['number'])
        qual = allm if mut == 'include_low' else [x for x in allm if x['f']['confidence'] != 'low']
        if len(qual) < MIN:
            if mut != 'no_skip_record':
                skipped.append(dict(kind=g['kind'], key=g['key'], attempts=[x['f']['number'] for x in allm],
                                    reason='singleAttempt' if len(allm) < MIN else 'onlyLowConfidence'))
            continue
        confs = [x['f']['confidence'] for x in qual]
        conf = max(confs, key=CONF.index) if False else (min(confs, key=CONF.index) if mut == 'strongest_conf' else weakest(confs))
        if conf == 'high' and len(qual) < HIGH_MIN and mut != 'no_high_cap': conf = 'medium'
        sources = [] if mut == 'drop_sources' else [dict(attempt=x['f']['number'], goal=x['f']['goal'], confidence=x['f']['confidence'],
                                                         supporting=x['f']['supporting'], evidence=x['ev'], matchedTests=x['tests']) for x in qual]
        contrary = []
        if g['test_name'] is not None and mut != 'ignore_contrary':
            for e in sorted(extracts, key=lambda e: e['number']):
                if any(t['name'] == g['test_name'] and t['status'] == g['contrary'] for t in e['tests']): contrary.append(e['number'])
        les = dict(id=lesson_id(g['kind'], g['key']), kind=g['kind'], key=g['key'], confidence=conf, attempts=[x['f']['number'] for x in qual],
                   sources=sources, contrary=contrary, excluded=[x['f']['number'] for x in allm if x['f']['confidence'] == 'low'],
                   action=None, derivedFrom=None, causeEstablished=(mut == 'cause_true'))
        if g['kind'] == 'successPattern': success.append(les); continue
        failure.append(les)
        act = action_for(g['key'], mut)
        if act is not None:
            actions.append(dict(les, id=lesson_id('avoidanceAction', g['key']), kind='avoidanceAction', action=act, derivedFrom=les['id'],
                                confidence=conf if mut == 'action_not_capped' else weakest([conf, 'medium'])))
    return dict(lessons=success + failure + actions, skipped=skipped)

# ---------------- persistence port ----------------
def save(base, lesson_set, now, mut=None):
    body = json.dumps(lesson_set, ensure_ascii=False, separators=(',', ':'))
    h = hashlib.sha256(body.encode()).hexdigest()
    d = Path(base) / FOLDER; target = d / FILE
    if target.exists():
        stored, prob = read_file(target)
        if prob and mut != 'overwrite_damaged': return 'corrupt', False
        if not prob and stored['hash'] == h and mut != 'always_write': return 'ok', False
    d.mkdir(parents=True, exist_ok=True)
    tmp = Path(str(target) + '.tmp')
    tmp.write_text(json.dumps(dict(format=1, generatedAt=now, logFingerprint=lesson_set['logFingerprint'], hash=h, body=body), indent=2, ensure_ascii=False), encoding='utf-8')
    os.replace(tmp, target)
    return 'ok', True

def read_file(path, mut=None):
    try: raw = json.loads(Path(path).read_text(encoding='utf-8'))
    except Exception as ex: return None, f'unreadable ({ex})'
    if not isinstance(raw, dict) or raw.get('format') != 1: return None, 'unknown format'
    if not all(isinstance(raw.get(k), str) for k in ('generatedAt', 'logFingerprint', 'hash', 'body')): return None, 'fields missing or malformed'
    if hashlib.sha256(raw['body'].encode()).hexdigest() != raw['hash'] and mut != 'accept_bad_hash': return None, 'fingerprint mismatch (the file was changed)'
    try: body = json.loads(raw['body'])
    except Exception: return None, 'body is not valid JSON'
    if body.get('logFingerprint') != raw['logFingerprint']: return None, 'body does not match its header'
    return dict(hash=raw['hash'], body=body, generatedAt=raw['generatedAt']), None

results = []
def check(name, cond, info=''):
    results.append(bool(cond)); print('PASS' if cond else 'FAIL', '[MODEL]', name, info)

# ---- source parity ----
check('Dart enums: lesson kinds are exactly the three requested', re.search(r'enum LessonKind \{([^}]*)\}', les_src).group(1).replace(',', ' ').split() == ['successPattern', 'failureReason', 'avoidanceAction'])
check('Dart enums: skip reasons', re.search(r'enum LessonSkipReason \{(.*?)\n\}', les_src, re.S).group(1).count('singleAttempt') >= 1 and
      re.findall(r'^\s*(\w+),', re.search(r'enum LessonSkipReason \{(.*?)\n\}', les_src, re.S).group(1), re.M) == ['singleAttempt', 'onlyLowConfidence'])
check('Dart constants: minAttempts=2, highConfidenceMinAttempts=3', (MIN_ATTEMPTS, HIGH_MIN) == (2, 3), f'{MIN_ATTEMPTS},{HIGH_MIN}')
labels = [l for _, l, _ in PATTERNS]
check('action catalog covers exactly the classifier pattern labels (nothing invented, nothing missing)', sorted(CATALOG) == sorted(labels), f'{len(CATALOG)} vs {len(labels)}')
check('every catalog action is a non-empty sentence', all(len(v) > 30 and v.endswith('.') for v in CATALOG.values()))
check('Dart source: causeEstablished is a constant false getter', 'bool get causeEstablished => false;' in les_src and "'causeEstablished': false" in les_src)
check('Dart source: imports only dart:convert, dart:io, crypto, path_provider and the four nasiyah files',
      sorted(re.findall(r"^import '([^']+)'[^;]*;", les_src, re.M)) == sorted(['dart:convert', 'dart:io', 'package:crypto/crypto.dart', 'package:path_provider/path_provider.dart',
      'nasiyah_attempt_analysis.dart', 'nasiyah_attempt_classifier.dart', 'nasiyah_attempt_extractor.dart', 'nasiyah_attempt_log.dart']))
body_src = les_src.split('class NasiyahLessonMiner')[1]
check('Dart source: never calls a log write API (begin/finish/link/addNote/closeInterrupted)', not re.search(r'\.(begin|finish|link|linkFile|addNote|closeInterrupted)\(', body_src))
check('Dart source: the only deletion-like or write calls are on the lessons file (tmp write + rename)',
      not re.search(r'\.(delete|deleteSync)\(', body_src) and len(re.findall(r'\.writeAsString\(', body_src)) == 1 and len(re.findall(r'\.rename\(', body_src)) == 1)
check('Dart source: the lessons folder is a sibling of the log folder, not inside nasiyah_workspaces', FOLDER == 'nasiyah_lessons' and 'nasiyah_workspaces' not in body_src.replace('nasiyah_workspaces`', ''))
check('Dart source: the test-failure action template matches the model', 'Run the test "$label" early in the attempt and read its recorded ' in body_src)

# ---- pure scenarios (mirror of the Dart tests) ----
def X(n, result, errors=(), tests=()): return dict(number=n, goal=f'goal {n}', result=result, errors=list(errors), tests=list(tests))
def P(name, status, detail='', kind='real'): return dict(name=name, kind=kind, status=status, detail=detail)
def fin(e, note=False):
    b = (e['number'] - 1) * 3
    refs = [dict(seq=b + 1, fileName=f'{b+1:06d}.json', type='started', attempt=e['number'], at='', hash='h')]
    if e['result'] != 'inProgress': refs.append(dict(seq=b + 2, fileName=f'{b+2:06d}.json', type='finished', attempt=e['number'], at='', hash='h'))
    if note: refs.append(dict(seq=b + 3, fileName=f'{b+3:06d}.json', type='note', attempt=e['number'], at='', hash='h'))
    return analyze(e, refs)
def D(es, notes=(), mut=None, findings=None):
    return derive(es, findings if findings is not None else [fin(e, e['number'] in notes) for e in es], mut)
def L(s, kind, key): return next((l for l in s['lessons'] if l['kind'] == kind and l['key'] == key), None)
env = lambda n: X(n, 'stopped', [('stopReason', 'No SDK available', None)], [P('flutter test', 'notRun', 'No SDK')])
env1 = lambda n: X(n, 'stopped', [('stopReason', 'No SDK available', None)])
menu = lambda n: X(n, 'failure', [('failureReason', 'x', None), ('failedTest', 'Expected 3', 'menu')], [P('menu', 'failed', 'Expected 3', 'dart')])
ps = lambda n, name='u', kind='real': X(n, 'success', tests=[P(name, 'passed', kind=kind)])
SDK = 'environmentIssue:sdk-missing'

def scenarios(mut=None):
    out = []; chk = lambda n, c: out.append((n, bool(c)))
    s = D([env(1), env(2)], mut=mut); l = L(s, 'failureReason', SDK)
    chk('a signature in two attempts becomes a lesson linked to its sources', l and l['attempts'] == [1, 2] and l['confidence'] == 'medium' and not l['causeEstablished']
        and [r['seq'] for r in l['sources'][0]['supporting']] == [1, 2] and [r['seq'] for r in l['sources'][1]['supporting']] == [4, 5] and all(x['evidence'] for x in l['sources']))
    s = D([env(1), env(2), env(3)], mut=mut); l = L(s, 'failureReason', SDK); a = L(s, 'avoidanceAction', SDK)
    chk('the action is derived from the lesson, from the catalog, capped at medium', a and a['derivedFrom'] == l['id'] and a['action'] == CATALOG['sdk-missing'] and a['confidence'] == 'medium' and a['attempts'] == l['attempts'])
    s = D([env(1), ps(2)], mut=mut)
    chk('one attempt is not a lesson and is listed as skipped', not [x for x in s['lessons'] if x['kind'] != 'successPattern'] and [(k['key'], k['reason'], k['attempts']) for k in s['skipped'] if k['key'] == SDK] == [(SDK, 'singleAttempt', [1])])
    s = D([env1(1), env1(2)], mut=mut)
    chk('low-confidence evidence never forms a lesson', not s['lessons'] and [(k['reason'], k['attempts']) for k in s['skipped']] == [('onlyLowConfidence', [1, 2])])
    s = D([env(1), env(2), env1(3)], mut=mut); l = L(s, 'failureReason', SDK)
    chk('a low-confidence attempt is excluded from a lesson others support', l and l['attempts'] == [1, 2] and l['excluded'] == [3])
    conf = lambda n, extra: X(n, 'failure', [('failureReason', 'Connection refused', None), ('failedTest', 'x', 'm')], [P('m', 'failed', 'x')])
    s = D([conf(1, 0), conf(2, 0), X(3, 'failure', [('failureReason', 'unclear', None)]), X(4, 'failure', [('failureReason', 'unclear', None)]), X(5, 'inProgress'), X(6, 'inProgress')], mut=mut)
    chk('insufficient, conflicting and unfinished attempts give no lesson', not s['lessons'] and not s['skipped'])
    two = D([menu(1), menu(2)], mut=mut); three = D([menu(1), menu(2), menu(3)], mut=mut)
    chk('a recurring failed test: two attempts are medium, three are high', L(two, 'failureReason', 'testFailure:menu')['confidence'] == 'medium' and L(three, 'failureReason', 'testFailure:menu')['confidence'] == 'high'
        and L(three, 'avoidanceAction', 'testFailure:menu')['action'].count('"menu"') == 1 and L(three, 'failureReason', 'testFailure:menu')['sources'][0]['matchedTests'][0]['name'] == 'menu')
    chk('an action is capped at medium even when its failure lesson is high', L(three, 'failureReason', 'testFailure:menu')['confidence'] == 'high' and L(three, 'avoidanceAction', 'testFailure:menu')['confidence'] == 'medium')
    chk('a note on one source lowers the lesson to its weakest source', L(D([menu(1), menu(2), menu(3)], notes={2}, mut=mut), 'failureReason', 'testFailure:menu')['confidence'] == 'medium')
    chk('contrary attempts list where the same test passed', L(D([menu(1), menu(2), ps(3, 'menu')], mut=mut), 'failureReason', 'testFailure:menu')['contrary'] == [3])
    s = D([ps(1), ps(2)], mut=mut)
    chk('two successes with a real test give verified-by (capped medium) and passed-test lessons', L(s, 'successPattern', 'verified-by:real')['attempts'] == [1, 2] and L(s, 'successPattern', 'verified-by:real')['confidence'] == 'medium' and L(s, 'successPattern', 'passed-test:real:u'))
    chk('three high successes are high', L(D([ps(1), ps(2), ps(3)], mut=mut), 'successPattern', 'verified-by:real')['confidence'] == 'high')
    s = D([ps(1, 'sim', 'model'), ps(2, 'sim', 'model')], mut=mut)
    chk('model-only successes are never a verified-by pattern', L(s, 'successPattern', 'verified-by:model') is None and L(s, 'successPattern', 'passed-test:model:sim')['confidence'] == 'medium')
    chk('a test that failed elsewhere is listed as contrary', L(D([ps(1, 'menu'), ps(2, 'menu'), menu(3)], mut=mut), 'successPattern', 'passed-test:real:menu')['contrary'] == [3])
    chk('inconsistent successes (no passed test) give no pattern', not D([X(1, 'success'), X(2, 'success')], mut=mut)['lessons'])
    chk('success patterns produce no avoidance action', not [l for l in D([ps(1), ps(2), ps(3)], mut=mut)['lessons'] if l['kind'] == 'avoidanceAction'])
    s = D([ps(1), ps(2), ps(3), env(4), env(5), menu(6), menu(7), env1(8)], mut=mut)
    chk('invariants: every lesson has >=2 sources, no cause, no low confidence', s['lessons'] and all(len(l['sources']) >= 2 and not l['causeEstablished'] and l['confidence'] != 'low'
        and all(x['supporting'] and x['confidence'] != 'low' for x in l['sources']) for l in s['lessons']))
    a, b = D([env(1), env(2), ps(3), ps(4)], mut=mut), D([env(1), env(2), ps(3), ps(4)], mut=mut)
    chk('ids are stable, unique and repeatable', [l['id'] for l in a['lessons']] == [l['id'] for l in b['lessons']] and len({l['id'] for l in a['lessons']}) == len(a['lessons']))
    chk('names are matched exactly: Menu and menu are different tests', not D([menu(1), dict(menu(2), errors=[('failureReason', 'x', None), ('failedTest', 'Expected 3', 'Menu')], tests=[P('Menu', 'failed', 'Expected 3', 'dart')])], mut=mut)['lessons'])
    mystery = dict(number=1, goal='g', category='environmentIssue', confidence='medium', sufficient=True, supporting=[dict(seq=1, type='started')],
                   evidence=[dict(category='environmentIssue', source='stopReason', text='t', testName=None, pattern='mystery')])
    s = D([], findings=[mystery, dict(mystery, number=2)], mut=mut)
    chk('a label with no catalog entry gives a lesson but no invented action', L(s, 'failureReason', 'environmentIssue:mystery') and not [l for l in s['lessons'] if l['kind'] == 'avoidanceAction'])
    chk('empty input gives an empty set', D([]) == dict(lessons=[], skipped=[]))
    return out

for n, ok in scenarios(): check('scenario: ' + n, ok)

# ---- scenarios on a real model-written log ----
def snap(d): return {str(p.relative_to(d)): p.read_bytes() for p in sorted(Path(d).rglob('*')) if p.is_file()}
ok_t = dict(name='u', kind='real', status='passed', detail='')
bad_t = dict(name='menu', kind='dart', status='failed', detail='Expected: 3 Actual: 2')
nr_t = dict(name='all', kind='dart', status='notRun', detail='No SDK')
def build(base, extra=False):
    tick = itertools.count()
    log = m.AttemptLogModel(base, clock=lambda: datetime(2026, 11, 24, 12, 0, next(tick), tzinfo=timezone.utc))
    for i in range(2): log.begin(f'pass {i}', 'r'); log.finish(i + 1, 'success', tests=[ok_t])
    for i in range(2): log.begin(f'env {i}', 'r'); log.finish(i + 3, 'stopped', stop_reason='No SDK available', tests=[nr_t])
    for i in range(2): log.begin(f'menu {i}', 'r'); log.finish(i + 5, 'failure', failure_reason='x', tests=[ok_t, bad_t])
    if extra: log.begin('later', 'r')
    return log
def run(base):
    refs, tip, prob = read_entries(Path(base) / 'nasiyah_attempt_log')
    if prob: return None, prob
    rows = m.AttemptLogModel(base).attempts()[2]
    es = [extract_record(a) for a in rows]
    fs = [analyze(e, refs) for e in es]
    s = derive(es, fs)
    return dict(entryCount=len(refs), logFingerprint=tip, attemptCount=len(fs), lessons=s['lessons'], skipped=s['skipped'], causeEstablished=False), None

with tempfile.TemporaryDirectory() as tmp:
    base = Path(tmp) / 'base'; base.mkdir(); build(base)
    before = snap(base)
    s, prob = run(base)
    keys = {(l['kind'], l['key']) for l in s['lessons']}
    check('log read and lessons derived without problems', prob is None and s['entryCount'] == 12 and s['attemptCount'] == 6)
    check('expected lessons are found on a real log', keys == {('successPattern', 'verified-by:real'), ('successPattern', 'passed-test:real:u'), ('failureReason', SDK), ('avoidanceAction', SDK),
          ('failureReason', 'testFailure:menu'), ('avoidanceAction', 'testFailure:menu')}, str(sorted(keys)))
    ok_files = True
    for l in s['lessons']:
        for src in l['sources']:
            for r in src['supporting']:
                raw = json.loads((base / 'nasiyah_attempt_log/entries' / r['fileName']).read_text()); b = json.loads(raw['body'])
                ok_files &= raw['seq'] == r['seq'] and raw['hash'] == r['hash'] and b['attempt'] == src['attempt'] and b['type'] in ('started', 'finished')
    check('every source entry of every lesson matches its real log file (seq, hash, attempt, type)', ok_files)
    check('deriving leaves every log byte unchanged and adds no file', snap(base) == before and [p.name for p in base.iterdir()] == ['nasiyah_attempt_log'])
    # persistence
    code, written = save(base, s, '2026-11-24T13:00:00.000Z')
    lf = base / FOLDER / FILE
    check('first save writes the lessons file in a sibling folder and nothing else changes', code == 'ok' and written and lf.exists()
          and {p.name for p in base.iterdir()} == {'nasiyah_attempt_log', FOLDER} and {k: v for k, v in snap(base).items() if k.startswith('nasiyah_attempt_log')} == before)
    stored, prob = read_file(lf)
    check('saved lessons read back with a verified hash and the same lessons', prob is None and stored['body']['lessons'] == json.loads(json.dumps(s['lessons'])) and stored['body']['logFingerprint'] == s['logFingerprint'])
    first = lf.read_bytes()
    code, written = save(base, s, '2026-11-24T14:00:00.000Z')
    check('a second save with the same content writes nothing', code == 'ok' and not written and lf.read_bytes() == first)
    # log grows -> new content, stale detection by fingerprint
    log2 = m.AttemptLogModel(base); log2.clock = lambda: datetime(2026, 11, 24, 12, 30, 0, tzinfo=timezone.utc); log2.begin('later', 'r')
    s2, prob = run(base)
    check('a new log entry changes the fingerprint (the saved lessons become stale)', s2['logFingerprint'] != stored['body']['logFingerprint'])
    code, written = save(base, s2, '2026-11-24T15:00:00.000Z')
    check('the changed content is saved again', code == 'ok' and written and read_file(lf)[0]['body']['logFingerprint'] == s2['logFingerprint'])
    # damaged file
    text = lf.read_text(); lf.write_text(text.replace('causeEstablished', 'causeEstablishedX', 1)); damaged = lf.read_bytes()
    st, prob = read_file(lf)
    check('a tampered lessons file is refused', st is None and 'fingerprint mismatch' in prob, prob)
    code, written = save(base, s2, '2026-11-24T16:00:00.000Z')
    check('a damaged lessons file is not overwritten', code == 'corrupt' and not written and lf.read_bytes() == damaged)
with tempfile.TemporaryDirectory() as tmp:
    base = Path(tmp) / 'base'; base.mkdir(); build(base)
    e2 = base / 'nasiyah_attempt_log/entries/000002.json'; e2.write_text(e2.read_text().replace('success', 'failure', 1))
    s, prob = run(base)
    check('a damaged attempt log is refused and no lessons file is created', s is None and 'fingerprint mismatch' in prob and not (base / FOLDER).exists(), prob)
with tempfile.TemporaryDirectory() as tmp:
    base = Path(tmp) / 'base'; base.mkdir()
    s, prob = run(base)
    check('an empty log gives an empty set with the genesis fingerprint', prob is None and s['lessons'] == [] and s['logFingerprint'] == GENESIS)

# ---- persistence mutation scenarios ----
def persist_scenarios(mut):
    out = []
    with tempfile.TemporaryDirectory() as tmp:
        base = Path(tmp); s = dict(logFingerprint='a' * 64, entryCount=1, lessons=[], skipped=[])
        save(base, s, 't1', mut); lf = base / FOLDER / FILE; first = lf.read_bytes()
        code, written = save(base, s, 't2', mut); out.append(('unchanged content is not rewritten', not written and lf.read_bytes() == first))
        lf.write_text(lf.read_text().replace('lessons', 'lessonX', 1)); d = lf.read_bytes()
        code, written = save(base, dict(s, entryCount=2), 't3', mut)
        out.append(('damaged file is not overwritten', code == 'corrupt' and lf.read_bytes() == d))
        out.append(('tampered body is refused on read', read_file(lf, mut)[0] is None))
    return out
for n, ok in persist_scenarios(None): check('persistence: ' + n, ok)

# ---- mutation check ----
muts = ['single_ok', 'include_low', 'strongest_conf', 'no_high_cap', 'action_not_capped', 'invent_action', 'cause_true', 'fuzzy_name', 'drop_sources', 'ignore_contrary', 'no_skip_record', 'verified_by_model']
def rejected(fn, mu):
    try: return not all(ok for _, ok in fn(mu))
    except Exception: return True  # a crash on a broken variant also counts as rejection
caught = [mu for mu in muts if rejected(scenarios, mu)]
pmuts = ['overwrite_damaged', 'always_write', 'accept_bad_hash']
pcaught = [mu for mu in pmuts if rejected(persist_scenarios, mu)]
check('mutation: every deliberately broken derivation is rejected by the scenarios', len(caught) == len(muts), f'{len(caught)}/{len(muts)}; missed={sorted(set(muts)-set(caught))}')
check('mutation: every deliberately broken persistence is rejected by the scenarios', len(pcaught) == len(pmuts), f'{len(pcaught)}/{len(pmuts)}; missed={sorted(set(pmuts)-set(pcaught))}')
print(f'{sum(results)}/{len(results)} passed'); sys.exit(0 if all(results) else 1)

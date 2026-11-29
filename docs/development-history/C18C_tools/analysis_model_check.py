"""C18-C: MODEL check of the analyzer rules (Python port, NOT the Dart code).
Parsed straight from the Dart sources: the classifier patterns and the enum names.
The log is written by the C17 Python model; entry files are read and re-verified the way the Dart analyzer does.
Run: python3 -I C18C_tools/analysis_model_check.py <project_root>"""
import sys, re, json, hashlib, tempfile, itertools
from pathlib import Path
from datetime import datetime, timezone

root = Path(sys.argv[1]).resolve()
sys.path.insert(0, str(root / 'C17_tools'))
import attempt_log_model as m
LIB = root / 'nasiyah_workspaces/c12-zip-reader/source/android_app/lib/nasiyah'
cls_src = (LIB / 'nasiyah_attempt_classifier.dart').read_text(encoding='utf-8')
ana_src = (LIB / 'nasiyah_attempt_analysis.dart').read_text(encoding='utf-8')
PATTERNS = [(c, l, re.compile(p, re.IGNORECASE)) for c, l, p in
            re.findall(r"_Pattern\(AttemptCategory\.(\w+),\s*'([^']+)',\s*r'([^']*)'\)", cls_src)]
CATS = re.search(r'enum AttemptCategory \{([^}]*)\}', cls_src).group(1).replace(',', ' ').split()
CONF = re.search(r'enum AnalysisConfidence \{([^}]*)\}', ana_src).group(1).replace(',', ' ').split()
INSUF = [w for w in re.search(r'enum AttemptInsufficiency \{(.*?)\n\}', ana_src, re.S).group(1).replace('\n', ' ').split(',') ]
INSUF = re.findall(r'^\s*(\w+),', re.search(r'enum AttemptInsufficiency \{(.*?)\n\}', ana_src, re.S).group(1), re.M)
GENESIS = '0' * 64

# ---------------- classifier port (C18-B rules) ----------------
def classify(e):
    if e['result'] == 'success':
        if not (e['tests'] and all(t['status'] == 'passed' for t in e['tests']) and not e['errors']):
            return 'insufficientData', [], []
        return 'success', [dict(category='success', source='result', pattern=None)], ['success']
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

# ---------------- analyzer port (C18-C rules) ----------------
def independent_sources(ev):
    keys = set()
    for x in ev:
        if x['pattern'] is None: continue
        keys.add(f"{x['source']}|{x.get('testName')}|{x['text']}")
        if x['source'] == 'notRunTest': keys.add(f"status|{x.get('testName')}")
    return len(keys)

def analyze(e, entries, mut=None):
    cat, ev, cands = classify(e)
    mine = sorted([r for r in entries if r['attempt'] == e['number']], key=lambda r: r['seq'])
    sup = [r for r in mine if r['type'] in ('started', 'finished')]
    rel = [r for r in mine if r['type'] in ('linked', 'note')]
    has_notes = any(r['type'] == 'note' for r in mine)
    insuf = None
    if cat == 'success':
        strong = any(t['status'] == 'passed' and t['kind'] in ('real', 'dart') for t in e['tests'])
        conf = 'high' if strong else 'medium'
        if mut == 'model_is_high': conf = 'high'
    elif cat == 'testFailure': conf = 'high'
    elif cat in ('codeFailure', 'environmentIssue'):
        n = independent_sources(ev)
        conf = 'medium' if n >= 2 else 'low'
        if mut == 'text_can_be_high' and n >= 3: conf = 'high'
        if mut == 'text_always_medium': conf = 'medium'
        if mut == 'notrun_counts_once' and n >= 2: conf = 'medium' if len({(x['source'], x['text']) for x in ev if x['pattern']}) >= 2 else 'low'
    else:
        conf = 'medium' if mut == 'insufficient_medium' else 'low'
        if e['result'] == 'inProgress': insuf = 'notFinished'
        elif len(cands) > 1: insuf = 'conflictingEvidence'
        elif e['result'] == 'success': insuf = 'inconsistentRecord'
        else: insuf = 'noExplicitEvidence'
    if has_notes and conf == 'high' and mut != 'ignore_notes': conf = 'medium'
    if mut == 'link_all_entries': sup = list(entries)
    if mut == 'notes_as_support': sup = sup + [r for r in rel if r['type'] == 'note']
    return dict(number=e['number'], category=cat, confidence=conf, sufficient=cat != 'insufficientData', insufficiency=insuf,
                candidates=cands, evidence=ev, supporting=sup, related=rel, causeEstablished=False if mut != 'cause_true' else True)

# ---------------- entry reading (mirror of the Dart _readEntries) ----------------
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
        try: raw = json.loads((d / n).read_text())
        except Exception as ex: return [], '', f'Entry {n}: unreadable ({ex})'
        if not isinstance(raw, dict) or raw.get('format') != 1 or raw.get('seq') != seq or raw.get('prev') != prev:
            return [], '', f'Entry {n}: does not follow the previous entry'
        body, h = raw.get('body'), raw.get('hash')
        if not isinstance(body, str) or not isinstance(h, str): return [], '', f'Entry {n}: body or hash missing'
        if hashlib.sha256(f'{prev}\n{seq}\n{body}'.encode()).hexdigest() != h: return [], '', f'Entry {n}: fingerprint mismatch (the entry was changed)'
        try: b = json.loads(body)
        except Exception: return [], '', f'Entry {n}: body is not valid JSON'
        if not (isinstance(b, dict) and isinstance(b.get('type'), str) and isinstance(b.get('attempt'), int) and isinstance(b.get('at'), str)):
            return [], '', f'Entry {n}: body has no type, attempt or date'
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

results = []
def check(name, cond, info=''):
    results.append(bool(cond)); print('PASS' if cond else 'FAIL', '[MODEL]', name, info)

# ---- source parity ----
check('Dart enums: confidence is exactly high/medium/low', CONF == ['high', 'medium', 'low'], str(CONF))
check('Dart enums: insufficiency reasons are the four declared ones', INSUF == ['notFinished', 'noExplicitEvidence', 'conflictingEvidence', 'inconsistentRecord'], str(INSUF))
check('Dart source: causeEstablished is a constant false getter and the cause note is declared',
      'bool get causeEstablished => false;' in ana_src and 'does not establish a cause' in ana_src)
check('Dart source: the analyzer has no write/delete API (only reads entry files)',
      not re.search(r'\.(delete|deleteSync|writeAsString|writeAsBytes|rename|create)\(|truncate|openWrite', ana_src.split('class NasiyahAttemptAnalyzer')[1]))
check('Dart source: imports only dart:convert, dart:io, crypto, path_provider and the three nasiyah files',
      sorted(re.findall(r"^import '([^']+)'[^;]*;", ana_src, re.M)) == sorted(['dart:convert', 'dart:io', 'package:crypto/crypto.dart', 'package:path_provider/path_provider.dart',
      'nasiyah_attempt_classifier.dart', 'nasiyah_attempt_extractor.dart', 'nasiyah_attempt_log.dart']))

# ---- scenarios on a real model-written log ----
def snap(d): return {str(p.relative_to(d)): p.read_bytes() for p in sorted(Path(d).rglob('*')) if p.is_file()}
ok_t = dict(name='u', kind='real', status='passed', detail='')
mod_t = dict(name='sim', kind='model', status='passed', detail='')
bad_t = dict(name='menu', kind='dart', status='failed', detail='Expected: 3 Actual: 2')
nr_t = dict(name='all', kind='dart', status='notRun', detail='No SDK')

def build(base, with_notes=False):
    tick = itertools.count()
    log = m.AttemptLogModel(base, clock=lambda: datetime(2026, 11, 24, 12, 0, next(tick), tzinfo=timezone.utc))
    log.begin('g1', 'r'); log.finish(1, 'success', tests=[ok_t])                          # 1,2
    log.begin('g2', 'r'); log.finish(2, 'failure', failure_reason='x', tests=[ok_t, bad_t]) # 3,4
    log.begin('g3', 'r'); log.finish(3, 'stopped', stop_reason='Stopped', tests=[nr_t])     # 5,6
    log.begin('g4', 'r')                                                                    # 7
    log.begin('g5', 'r'); log.finish(5, 'failure', failure_reason='unclear')                # 8,9
    log.begin('g6', 'r'); log.finish(6, 'success', tests=[mod_t])                           # 10,11
    log.begin('g7', 'r'); log.finish(7, 'stopped', stop_reason='flutter: command not found') # 12,13
    if with_notes:
        log.link(1, 'report', 'C17_REPORT.md'); log.add_note(2, 'imprecise')                # 14,15
    return log

def full(base, mut=None):
    refs, tip, prob = read_entries(Path(base) / 'nasiyah_attempt_log')
    rows = m.AttemptLogModel(base).attempts()[2]
    return refs, tip, prob, [analyze(extract_record(a), refs, mut) for a in rows]

with tempfile.TemporaryDirectory() as tmp:
    base = Path(tmp) / 'base'; base.mkdir(); build(base)
    before = snap(base)
    refs, tip, prob, fs = full(base)
    check('log read and re-verified without problems', prob is None and len(refs) == 13, f'{len(refs)} entries')
    check('categories: success/testFailure/env/insufficient/insufficient/success/env', [f['category'] for f in fs] ==
          ['success', 'testFailure', 'environmentIssue', 'insufficientData', 'insufficientData', 'success', 'environmentIssue'])
    check('confidence: high/high/medium/low/low/medium(model only)/low(one text source)', [f['confidence'] for f in fs] ==
          ['high', 'high', 'medium', 'low', 'low', 'medium', 'low'])
    check('insufficiency declared: notFinished and noExplicitEvidence; none for sufficient findings',
          [f['insufficiency'] for f in fs] == [None, None, None, 'notFinished', 'noExplicitEvidence', None, None] and
          [f['sufficient'] for f in fs] == [True, True, True, False, False, True, True])
    check('supporting entries are exactly the started/finished seqs of that attempt',
          [[r['seq'] for r in f['supporting']] for f in fs] == [[1, 2], [3, 4], [5, 6], [7], [8, 9], [10, 11], [12, 13]])
    check('causeEstablished is false for every finding', all(f['causeEstablished'] is False for f in fs))
    check('fingerprint equals the last entry hash', tip == refs[-1]['hash'] == json.loads((base / 'nasiyah_attempt_log/entries/000013.json').read_text())['hash'])
    ok_files = True
    for f in fs:
        for r in f['supporting'] + f['related']:
            raw = json.loads((base / 'nasiyah_attempt_log/entries' / r['fileName']).read_text()); b = json.loads(raw['body'])
            ok_files &= raw['seq'] == r['seq'] and raw['hash'] == r['hash'] and b['type'] == r['type'] and b['attempt'] == r['attempt'] == f['number']
    check('every linked entry matches its real file (seq, hash, type, attempt)', ok_files)
    check('analysis leaves every log byte unchanged and adds no file', snap(base) == before and [p.name for p in base.iterdir()] == ['nasiyah_attempt_log'])
    check('text-only categories never reach high; every insufficient finding is low', all(f['confidence'] != 'high' for f in fs if f['category'] in ('codeFailure', 'environmentIssue')) and all(f['confidence'] == 'low' for f in fs if not f['sufficient']))

with tempfile.TemporaryDirectory() as tmp:
    base = Path(tmp) / 'base'; base.mkdir(); build(base, with_notes=True)
    refs, tip, prob, fs = full(base)
    check('note caps high at medium; note and link are related, never supporting',
          fs[1]['confidence'] == 'medium' and [r['type'] for r in fs[1]['related']] == ['note'] and [r['type'] for r in fs[0]['related']] == ['linked']
          and fs[0]['confidence'] == 'high' and all(r['type'] in ('started', 'finished') for f in fs for r in f['supporting']))

def X(result, errors=(), tests=(), n=1): return dict(number=n, goal='g', result=result, errors=list(errors), tests=list(tests))
def P(name, status, detail='', kind='real'): return dict(name=name, kind=kind, status=status, detail=detail)
def scenarios(mut=None):
    out = []; chk = lambda n, c: out.append((n, bool(c)))
    refs = [dict(seq=1, fileName='000001.json', type='started', attempt=1, at='', hash='a'), dict(seq=2, fileName='000002.json', type='finished', attempt=1, at='', hash='b'),
            dict(seq=3, fileName='000003.json', type='note', attempt=1, at='', hash='c'), dict(seq=4, fileName='000004.json', type='started', attempt=2, at='', hash='d')]
    a = lambda e, r=(): analyze(e, list(r), mut)
    chk('success by real test is high', a(X('success', tests=[P('a', 'passed')]))['confidence'] == 'high')
    chk('success by model-only test is medium', a(X('success', tests=[P('a', 'passed', kind='model')]))['confidence'] == 'medium')
    chk('text with one source is low', a(X('failure', [('failureReason', 'syntax error', None)]))['confidence'] == 'low')
    chk('text with notRun detail only is medium', a(X('stopped', [('stopReason', 'Stopped', None)], [P('t', 'notRun', 'No SDK')]))['confidence'] == 'medium')
    chk('three agreeing text sources are still not high', a(X('stopped', [('stopReason', 'No SDK available', None)], [P('t', 'notRun', 'No SDK')]))['confidence'] == 'medium')
    chk('insufficient is low and declared', (lambda f: f['confidence'] == 'low' and not f['sufficient'] and f['insufficiency'] == 'notFinished')(a(X('inProgress'))))
    chk('note caps a high success at medium', a(X('success', tests=[P('a', 'passed')]), refs)['confidence'] == 'medium')
    chk('only the attempt\'s own started/finished entries support it', [r['seq'] for r in a(X('success', tests=[P('a', 'passed')]), refs)['supporting']] == [1, 2])
    chk('notes are not supporting entries', all(r['type'] != 'note' for r in a(X('success', tests=[P('a', 'passed')]), refs)['supporting']))
    chk('conflict is declared with candidates', (lambda f: f['insufficiency'] == 'conflictingEvidence' and f['candidates'] == ['testFailure', 'environmentIssue'])(
        a(X('failure', [('failureReason', 'Connection refused', None), ('failedTest', 'Expected 200', 'api')], [P('api', 'failed', 'Expected 200')]))))
    chk('association is never a cause', a(X('success', tests=[P('a', 'passed')]))['causeEstablished'] is False)
    return out
for n, ok in scenarios(): check('scenario: ' + n, ok)

# ---- tamper / structure refusals ----
def fresh():
    t = tempfile.TemporaryDirectory(); b = Path(t.name) / 'base'; b.mkdir(); build(b); return t, b
t, b = fresh(); e2 = b / 'nasiyah_attempt_log/entries/000002.json'; e2.write_text(e2.read_text().replace('"outcome', '"outcomX', 1)); s = snap(b)
refs, tip, prob = read_entries(b / 'nasiyah_attempt_log'); check('tampered entry refused, nothing changed', prob and 'fingerprint mismatch' in prob and snap(b) == s, prob); t.cleanup()
t, b = fresh(); (b / 'nasiyah_attempt_log/entries/000003.json').unlink(); refs, tip, prob = read_entries(b / 'nasiyah_attempt_log'); check('missing middle entry refused', prob and 'sequence is broken' in prob, prob); t.cleanup()
t, b = fresh(); (b / 'nasiyah_attempt_log/entries/notes.txt').write_text('hi'); refs, tip, prob = read_entries(b / 'nasiyah_attempt_log'); check('stray file refused', prob and 'Unexpected item' in prob, prob); t.cleanup()
t, b = fresh(); (b / 'nasiyah_attempt_log/entries/000014.json.tmp').write_text('partial'); refs, tip, prob = read_entries(b / 'nasiyah_attempt_log'); check('leftover .tmp ignored', prob is None and len(refs) == 13); t.cleanup()
with tempfile.TemporaryDirectory() as tmp: r = read_entries(Path(tmp) / 'nasiyah_attempt_log'); check('missing log folder -> empty with genesis fingerprint', r == ([], GENESIS, None))

# ---- mutation check ----
muts = ['model_is_high', 'text_can_be_high', 'text_always_medium', 'notrun_counts_once', 'insufficient_medium', 'ignore_notes', 'link_all_entries', 'notes_as_support', 'cause_true']
caught = [mu for mu in muts if not all(ok for _, ok in scenarios(mu))]
check('mutation: every deliberately broken analyzer is rejected by the scenarios', len(caught) == len(muts), f'{len(caught)}/{len(muts)}; missed={sorted(set(muts)-set(caught))}')
print(f'{sum(results)}/{len(results)} passed'); sys.exit(0 if all(results) else 1)

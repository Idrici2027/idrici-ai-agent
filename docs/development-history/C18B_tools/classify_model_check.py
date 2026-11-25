"""C18-B: MODEL check of the classifier rules (Python port, NOT the Dart code).
The evidence patterns are parsed straight from nasiyah_attempt_classifier.dart, so the
model runs on the very same pattern strings. Uses the C17 Python log model for log-level checks.
Run: python3 -I C18B_tools/classify_model_check.py <project_root>"""
import sys, re, tempfile, itertools
from pathlib import Path
from datetime import datetime, timezone

root = Path(sys.argv[1]).resolve()
sys.path.insert(0, str(root / 'C17_tools'))
import attempt_log_model as m

DART = root / 'nasiyah_workspaces/c12-zip-reader/source/android_app/lib/nasiyah/nasiyah_attempt_classifier.dart'
src = DART.read_text(encoding='utf-8')
PATTERNS = [(c, l, re.compile(p, re.IGNORECASE)) for c, l, p in
            re.findall(r"_Pattern\(AttemptCategory\.(\w+),\s*'([^']+)',\s*r'([^']*)'\)", src)]
CATS = re.search(r'enum AttemptCategory \{([^}]*)\}', src).group(1).replace(',', ' ').split()
ORDER = CATS

def extract_record(a):
    errs = []
    if a['failure_reason'] is not None: errs.append(('failureReason', a['failure_reason'], None))
    if a['stop_reason'] is not None: errs.append(('stopReason', a['stop_reason'], None))
    for t in a['tests']:
        if t['status'] == 'failed': errs.append(('failedTest', t.get('detail', ''), t['name']))
    return dict(number=a['number'], goal=a['goal'], result=a['state'], errors=errs,
                tests=[dict(name=t['name'], kind=t['kind'], status=t['status'], detail=t.get('detail', '')) for t in a['tests']])

def classify(e, mut=None):
    def done(cat, ev, cands, reason): return dict(category=cat, evidence=ev, candidates=cands, reason=reason)
    if e['result'] == 'success':
        if mut != 'trust_success' and not (e['tests'] and all(t['status'] == 'passed' for t in e['tests']) and not e['errors']):
            return done('insufficientData', [], [], 'inconsistent success')
        return done('success', [dict(category='success', source='result')], ['success'], 'ok')
    if e['result'] == 'inProgress':
        return done('success' if mut == 'inprogress_success' else 'insufficientData', [], [], 'no result')
    ev = []
    for t in e['tests']:
        if t['status'] == 'failed': ev.append(dict(category='testFailure', source='failedTest', text=t['detail'], testName=t['name'], pattern=None))
    def scan(source, text, name=None):
        for c, l, rx in PATTERNS:
            if rx.search(text): ev.append(dict(category=c, source=source, text=text, testName=name, pattern=l))
    for s, text, name in e['errors']: scan(s, text, name)
    for t in e['tests']:
        if t['status'] == 'notRun': scan('notRunTest', t['detail'], t['name'])
    if mut == 'scan_goal': scan('goal', e['goal'])
    cands = [c for c in ORDER if any(x['category'] == c for x in ev)]
    if not cands:
        return done('testFailure' if mut == 'default_on_empty' else 'insufficientData', ev, cands, 'no evidence')
    if len(cands) > 1:
        return done(cands[0] if mut == 'pick_first' else 'insufficientData', ev, cands, 'conflict')
    return done(cands[0], ev, cands, 'only')

# ---- scenarios (mirror of the Dart tests) ----
def T(name, status, detail='', kind='dart'): return dict(name=name, kind=kind, status=status, detail=detail)
def X(result, errors=(), tests=(), goal='g'): return dict(number=1, goal=goal, result=result, errors=list(errors), tests=list(tests))
F = lambda s: ('failureReason', s, None)
S = lambda s: ('stopReason', s, None)
FT = lambda n, d: ('failedTest', d, n)

def run_scenarios(mut=None):
    out = []
    def chk(name, cond): out.append((name, bool(cond)))
    c = lambda e: classify(e, mut)['category']
    chk('success with passed tests', c(X('success', tests=[T('a', 'passed', 'ok')])) == 'success')
    chk('success with failed/not-run test or no tests is not success',
        all(c(X('success', tests=[T('a', s)])) == 'insufficientData' for s in ('failed', 'notRun')) and c(X('success')) == 'insufficientData')
    r = classify(X('failure', [F('Menu test failed'), FT('menu', 'Expected: 3 Actual: 2')], [T('menu', 'failed', 'Expected: 3 Actual: 2')]), mut)
    chk('failed test -> testFailure with evidence', r['category'] == 'testFailure' and r['candidates'] == ['testFailure'] and r['evidence'][0]['testName'] == 'menu')
    chk('explicit code texts -> codeFailure', all(c(X('failure', [F(t)])) == 'codeFailure' for t in [
        'Compilation failed: lib/a.dart:12:5: Error: Expected ;', 'syntax error near token', 'NoSuchMethodError: the getter x was called on null',
        "type 'int' is not a subtype of type 'String'", 'خطأ في الترجمة']))
    chk('explicit env texts -> environmentIssue', all(c(X('stopped', [S(t)])) == 'environmentIssue' for t in [
        'No SDK available', 'flutter: command not found', 'Connection refused', 'permission denied', 'no space left on device', 'لا يوجد SDK']))
    r = classify(X('stopped', [S('Stopped')], [T('flutter test', 'notRun', 'No SDK')]), mut)
    chk('env evidence in a not-run test detail counts', r['category'] == 'environmentIssue' and r['evidence'][0]['source'] == 'notRunTest')
    r = classify(X('failure', [F('It did not work')]), mut)
    chk('unrecognised reason, no tests -> insufficientData, no evidence', r['category'] == 'insufficientData' and not r['evidence'] and not r['candidates'])
    chk('stop naming no cause -> insufficientData', c(X('stopped', [S('Stopped by the user')])) == 'insufficientData')
    chk('unfinished attempt -> insufficientData, never success', c(X('inProgress')) == 'insufficientData')
    chk('"test failed" text without a failed-test record -> insufficientData', c(X('failure', [F('Menu test failed')])) == 'insufficientData')
    chk('ambiguous words alone are not evidence', all(c(X('failure', [F(t)])) == 'insufficientData' for t in ['timeout', 'error', 'No such file or directory', 'out of memory']))
    r = classify(X('failure', [F('Connection refused'), FT('api', 'Expected 200')], [T('api', 'failed', 'Expected 200')]), mut)
    chk('conflicting evidence is not guessed (candidates listed)', r['category'] == 'insufficientData' and r['candidates'] == ['testFailure', 'environmentIssue'])
    chk('goal and passed-test details are never evidence',
        c(X('failure', [F('It did not work')], [T('a', 'passed', 'syntax error handled ok')], goal='Fix the compilation error and the missing SDK problem')) == 'insufficientData')
    return out

results = []
def check(name, cond, info=''):
    results.append(bool(cond)); print('PASS' if cond else 'FAIL', '[MODEL]', name, info)

check('patterns parsed from the Dart source', len(PATTERNS) == 12 and all(l for _, l, _ in PATTERNS), f'{len(PATTERNS)} patterns')
check('Dart enum names are the five required categories', set(CATS) == {'success', 'codeFailure', 'testFailure', 'insufficientData', 'environmentIssue'}, str(CATS))
check('every pattern category is a failure category (never success/insufficientData/testFailure)',
      {c for c, _, _ in PATTERNS} <= {'codeFailure', 'environmentIssue'})
check('no pattern is a bare ambiguous word', not any(rx.fullmatch(w) for _, _, rx in PATTERNS for w in ('error', 'timeout', 'failed', 'exception', 'out of memory', 'no such file or directory')))
for name, ok in run_scenarios(): check(name, ok)

# ---- invariants over many generated records: no category without evidence ----
texts = ['', 'x', 'No SDK', 'syntax error', 'Expected 1', 'Connection refused', 'timeout', 'StateError: bad', 'permission denied', 'compile error', 'لا توجد شبكة']
bad = 0; n = 0
for res in ('success', 'failure', 'stopped', 'inProgress'):
    for ftxt in texts:
        for dtxt in texts:
            for st in ('passed', 'failed', 'notRun', None):
                tests = [] if st is None else [T('t', st, dtxt)]
                errs = []
                if res == 'failure': errs.append(F(ftxt or 'x'))
                if res == 'stopped': errs.append(S(ftxt or 'x'))
                if st == 'failed': errs.append(FT('t', dtxt))
                r = classify(X(res, errs, tests)); n += 1
                cat = r['category']
                if cat in ('codeFailure', 'testFailure', 'environmentIssue'):
                    ok = r['candidates'] == [cat] and all(x['category'] == cat for x in r['evidence']) and r['evidence'] and res in ('failure', 'stopped')
                elif cat == 'success':
                    ok = res == 'success' and tests and all(t['status'] == 'passed' for t in tests) and not errs
                else:
                    ok = len(r['candidates']) != 1 or r['candidates'] == ['success']
                    ok = ok or res in ('inProgress', 'success')
                    ok = ok and cat == 'insufficientData'
                bad += 0 if ok else 1
check('invariant: a category is only given with evidence for exactly that category; success only with all tests passed', bad == 0, f'{n} generated records, {bad} violations')

# ---- log-level: read-only and corrupt log refused ----
def snap(d): return {str(p.relative_to(d)): p.read_bytes() for p in sorted(Path(d).rglob('*')) if p.is_file()}
with tempfile.TemporaryDirectory() as tmp:
    base = Path(tmp) / 'base'; base.mkdir()
    tick = itertools.count()
    mk = lambda: m.AttemptLogModel(base, clock=lambda: datetime(2026, 11, 24, 12, 0, next(tick), tzinfo=timezone.utc))
    log = mk()
    ok_t = dict(name='u', kind='real', status='passed', detail='')
    bad_t = dict(name='menu', kind='dart', status='failed', detail='Expected: 3 Actual: 2')
    nr_t = dict(name='all', kind='dart', status='notRun', detail='No SDK')
    log.begin('g1', 'r'); log.finish(1, 'success', tests=[ok_t])
    log.begin('g2', 'r'); log.finish(2, 'failure', failure_reason='x', tests=[ok_t, bad_t])
    log.begin('g3', 'r'); log.finish(3, 'stopped', stop_reason='Stopped', tests=[nr_t])
    log.begin('g4', 'r'); log.begin('g5', 'r'); log.finish(5, 'failure', failure_reason='unclear')
    before = snap(base)
    code, _, rows = mk().attempts()
    cats = [classify(extract_record(a))['category'] for a in rows]
    check('log of 5 attempts classified', cats == ['success', 'testFailure', 'environmentIssue', 'insufficientData', 'insufficientData'], str(cats))
    check('classification leaves every log byte unchanged and adds no file', snap(base) == before and [p.name for p in base.iterdir()] == ['nasiyah_attempt_log'])
    e2 = base / 'nasiyah_attempt_log/entries/000002.json'
    e2.write_text(e2.read_text().replace('"outcome', '"outcomX', 1))
    b2 = snap(base); code, msg, rows = mk().attempts()
    check('tampered log -> corrupt, no classification, not repaired', code == 'corrupt' and rows is None and snap(base) == b2, msg)

# ---- mutation check: broken classifiers must be caught by the scenarios ----
caught = 0
muts = ['default_on_empty', 'pick_first', 'inprogress_success', 'scan_goal', 'trust_success']
for mu in muts:
    if not all(ok for _, ok in run_scenarios(mu)): caught += 1
check('mutation: every deliberately broken classifier (guessing / trusting) is rejected by the scenarios', caught == len(muts), f'{caught}/{len(muts)}')
print(f'{sum(results)}/{len(results)} passed'); sys.exit(0 if all(results) else 1)

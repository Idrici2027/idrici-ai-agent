"""C18-A: MODEL check of the extractor rules (Python port, NOT the Dart code).
Uses the C17 Python model of the attempt log. Run: python3 -I C18A_tools/extract_model_check.py <project_root>"""
import sys, tempfile, itertools, hashlib, json
from pathlib import Path
from datetime import datetime, timezone
root = Path(sys.argv[1]).resolve()
sys.path.insert(0, str(root / 'C17_tools'))
import attempt_log_model as m

def extract_record(a):
    errors = []
    if a['failure_reason'] is not None: errors.append(dict(source='failureReason', text=a['failure_reason'], testName=None))
    if a['stop_reason'] is not None: errors.append(dict(source='stopReason', text=a['stop_reason'], testName=None))
    for t in a['tests']:
        if t['status'] == 'failed': errors.append(dict(source='failedTest', text=t.get('detail', ''), testName=t['name']))
    return dict(number=a['number'], goal=a['goal'], result=a['state'], errors=errors,
                tests=[dict(name=t['name'], kind=t['kind'], status=t['status'], detail=t.get('detail', '')) for t in a['tests']])

def extract_all(log):
    code, msg, rows = log.attempts()
    if code != 'ok': return code, msg, None
    return 'ok', 'ok', [extract_record(a) for a in rows]

def snap(d): return {str(p.relative_to(d)): p.read_bytes() for p in sorted(Path(d).rglob('*')) if p.is_file()}
results = []
def check(name, cond, info=''):
    results.append(bool(cond)); print(('PASS' if cond else 'FAIL'), '[MODEL]', name, info)

def make(base):
    t = itertools.count()
    clock = lambda: datetime(2026, 11, 24, 12, 0, next(t), tzinfo=timezone.utc)
    return m.AttemptLogModel(base, clock=clock)

ok = dict(name='unit', kind='real', status='passed', detail='ok')
bad = dict(name='menu', kind='dart', status='failed', detail='Expected 3 got 2')
nr = dict(name='all', kind='dart', status='notRun', detail='No SDK')
with tempfile.TemporaryDirectory() as tmp:
    base = Path(tmp) / 'base'; base.mkdir()
    log = make(base)
    check('empty log -> empty list', extract_all(log) == ('ok', 'ok', []))
    log.begin('g1', 'r1'); log.finish(1, 'success', tests=[ok])
    log.begin('g2', 'r2'); log.finish(2, 'failure', failure_reason='Menu test failed', tests=[ok, bad])
    log.begin('g3', 'r3'); log.finish(3, 'stopped', stop_reason='Stopped by the user', tests=[nr])
    log.begin('g4', 'r4')
    before = snap(base)
    c, _, rows = extract_all(make(base))
    check('four attempts in order with goals', c == 'ok' and [r['number'] for r in rows] == [1, 2, 3, 4] and [r['goal'] for r in rows] == ['g1', 'g2', 'g3', 'g4'])
    check('results: success/failure/stopped/inProgress', [r['result'] for r in rows] == ['success', 'failure', 'stopped', 'inProgress'])
    check('success has no errors and keeps its test', rows[0]['errors'] == [] and rows[0]['tests'] == [ok])
    check('failure: reason + failed test text verbatim', [e['source'] for e in rows[1]['errors']] == ['failureReason', 'failedTest'] and rows[1]['errors'][0]['text'] == 'Menu test failed' and rows[1]['errors'][1]['text'] == 'Expected 3 got 2' and rows[1]['errors'][1]['testName'] == 'menu')
    check('stopped: stop reason is the only error; notRun is not an error', [e['source'] for e in rows[2]['errors']] == ['stopReason'] and rows[2]['tests'][0]['status'] == 'notRun')
    check('unfinished attempt stays inProgress, no errors, no tests, never success', rows[3]['result'] == 'inProgress' and rows[3]['errors'] == [] and rows[3]['tests'] == [])
    check('output has exactly the requested keys', all(set(r) == {'number', 'goal', 'result', 'errors', 'tests'} for r in rows))
    check('extraction leaves every log byte unchanged and adds no file', snap(base) == before)
    check('only the log folder exists under base', [p.name for p in base.iterdir()] == ['nasiyah_attempt_log'])
    check('unknown number -> notFound', make(base).attempt(99)[0] == 'notFound')
    e2 = base / 'nasiyah_attempt_log' / 'entries' / '000002.json'
    e2.write_text(e2.read_text().replace('"outcome', '"outcomX', 1))
    before2 = snap(base)
    c, msg, rows2 = extract_all(make(base))
    check('tampered log -> corrupt, no partial result, not repaired', c == 'corrupt' and rows2 is None and snap(base) == before2, msg)
print(f'{sum(results)}/{len(results)} passed'); sys.exit(0 if all(results) else 1)

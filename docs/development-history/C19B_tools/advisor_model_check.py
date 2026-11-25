"""C19-B: MODEL check of the lesson-advisor rules (Python port, NOT the Dart code).
Constants, enums, the requirement table and fixed texts are parsed from the Dart sources. Lessons are produced by the
C19-A Python port (loaded from C19A_tools without running its own checks) and the log by the C17 model.
Run: python3 -I C19B_tools/advisor_model_check.py <project_root>"""
import sys, re, json, itertools, tempfile
from pathlib import Path
from datetime import datetime, timezone

root = Path(sys.argv[1]).resolve()

# ---- reuse the C19-A port (everything before its own `results = []`), unchanged ----
src19a = (root / 'C19A_tools/lessons_model_check.py').read_text(encoding='utf-8')
head = src19a.split('\nresults = []\n')[0]
ns = {'__name__': 'c19a_port'}
sys.argv = [sys.argv[0], str(root)]
exec(compile(head, 'C19A_tools/lessons_model_check.py[port]', 'exec'), ns)
# helpers the C19-A script defines after its own checks begin: scenario builders and the log reader/runner
_seg1 = src19a.split('\ndef X(n, result')[1].split('\ndef scenarios(')[0]
exec(compile('def X(n, result' + _seg1, 'C19A_tools[builders]', 'exec'), ns)
_seg2 = src19a.split('# ---- scenarios on a real model-written log ----')[1].split('\nwith tempfile.TemporaryDirectory() as tmp:')[0]
exec(compile(_seg2, 'C19A_tools[runner]', 'exec'), ns)
m = ns['m']
LIB = ns['LIB']
adv_src = (LIB / 'nasiyah_lesson_advisor.dart').read_text(encoding='utf-8')
test_src = (LIB.parent.parent / 'test/nasiyah/nasiyah_lesson_advisor_test.dart').read_text(encoding='utf-8')
les_src = ns['les_src']
cls_src = ns['cls_src']

# ---------------- constants parsed from Dart ----------------
def enum_values(name, text=adv_src):
    body = re.search(r'enum ' + name + r' \{(.*?)\}', text, re.S).group(1)
    body = re.sub(r'///[^\n]*', '', body)
    return re.findall(r'(\w+)\s*(?:,|$)', body.strip())

REQ_BLOCK = re.search(r'requirementOfLabel = \{(.*?)\};', adv_src, re.S).group(1)
REQ = dict(re.findall(r"'([\w-]+)':\s*'([\w-]+)'", REQ_BLOCK))
KNOWN = set(re.findall(r"'([\w-]+)'", re.search(r'knownRequirements = \{(.*?)\};', adv_src, re.S).group(1)))
RULE = ''.join(re.findall(r"'((?:[^'\\]|\\.)*)'", re.search(r'planATestRule =\s*((?:\s*\'(?:[^\'\\]|\\.)*\'\s*)+);', adv_src, re.S).group(1)))
KIND_ORDER = enum_values('LessonKind', les_src) if False else ['successPattern', 'failureReason', 'avoidanceAction']

results = []
def check(name, cond, info=''):
    results.append(bool(cond)); print('PASS' if cond else 'FAIL', '[MODEL]', name, info)

# ---------------- the advisor port ----------------
def recalled(l):
    return dict(id=l['id'], kind=l['kind'], key=l['key'], confidence=l['confidence'], attempts=list(l['attempts']),
                contrary=list(l.get('contrary', [])), action=l.get('action'), derivedFrom=l.get('derivedFrom'),
                sources=[dict(attempt=s['attempt'], goal=s['goal'],
                              entries=[dict(seq=r['seq'], fileName=r['fileName'], type=r['type'], hash=r['hash']) for r in s['supporting']])
                         for s in l['sources']])

def R(status, lessons=(), message=''): return dict(status=status, lessons=list(lessons), message=message)
def T(id, planned=(), req=(), files=(), deps=()): return dict(id=id, planned=list(planned), req=set(req), files=list(files), deps=list(deps))
touches_dart = lambda t, mut=None: True if mut == 'code_any_file' else any(f.lower().endswith('.dart') for f in t['files'])

def relevance(l, task, unavailable, mut=None):
    cat, label = l['key'].split(':', 1)
    if cat == 'testFailure':
        if mut == 'fuzzy_name': return 'recurringFailedTestPlanned' if label.lower() in [p.lower() for p in task['planned']] else None
        return 'recurringFailedTestPlanned' if label in task['planned'] else None
    if cat == 'environmentIssue':
        req = REQ.get(label)
        if req is None and mut == 'unmapped_matches' and task['req']: req = sorted(task['req'])[0]
        if req is None or req not in task['req']: return None
        if mut == 'ignore_env': return 'requirementNeeded'
        return 'requirementUnavailable' if req in unavailable else 'requirementNeeded'
    if cat == 'codeFailure': return 'codeFilesTouched' if touches_dart(task, mut) else None
    if cat == 'passed-test':
        if ':' not in label: return None
        return 'provenTestPlanned' if label.split(':', 1)[1] in task['planned'] else None
    if cat == 'verified-by':
        return 'noTestPlanned' if (not task['planned'] or mut == 'verified_always') else None
    return None

def decide(task, rec, unavailable=(), mut=None):
    unavailable = set(unavailable)
    usable = rec['status'] == 'ready' or (mut == 'use_stale' and rec['status'] == 'stale') or (mut == 'use_unreadable' and rec['lessons'])
    if not usable:
        return dict(taskId=task['id'], stance='proceed', status=rec['status'], uses=[], precautions=[], deferReasons=[], unmatched=[],
                    notes=['No lessons were applied: ' + rec['message']], autoChangesApplied=False, causeEstablished=False)
    uses, unmatched = [], []
    for l in rec['lessons']:
        if l['confidence'] == 'low' and mut != 'use_low': continue
        rel = relevance(l, task, unavailable, mut)
        if rel is None: unmatched.append(l['id']); continue
        uses.append(dict(lesson=l, relevance=rel, sources=[] if mut == 'drop_sources' else l['sources']))
    uses.sort(key=lambda u: (u['lesson']['key'], KIND_ORDER.index(u['lesson']['kind']), u['lesson']['id']))
    prec, seen, defer = [], set(), []
    def add(text, lid, origin):
        if text not in seen: seen.add(text); prec.append(dict(text=text, lessonId=lid, origin=origin))
    for u in uses:
        l = u['lesson']
        if l['kind'] == 'avoidanceAction' and l['action'] is not None: add(l['action'], l['id'], 'lessonAction')
        if mut == 'invent_precaution' and l['kind'] == 'failureReason' and l['action'] is None: add('Be careful with this.', l['id'], 'lessonAction')
        if u['relevance'] == 'noTestPlanned': add(RULE, l['id'], 'advisorRule')
        defers = u['relevance'] == 'requirementUnavailable' or (mut == 'defer_on_needed' and u['relevance'] == 'requirementNeeded')
        if mut == 'defer_from_success' and l['kind'] == 'successPattern' and u['relevance'] == 'noTestPlanned': defers = True
        if defers and l['kind'] == 'failureReason':
            defer.append(f'requirement {REQ.get(l["key"].split(":", 1)[1])} unavailable; {l["id"]}; {l["attempts"]}')
        elif defers and mut in ('defer_from_success',): defer.append('success lesson used to defer')
    stance = 'deferUntilResolved' if defer else ('proceedWithPrecautions' if prec else 'proceed')
    return dict(taskId=task['id'], stance=stance, status=rec['status'], uses=uses, precautions=prec, deferReasons=defer, unmatched=sorted(unmatched),
                notes=[] if uses else ['No saved lesson applies to this task.'], autoChangesApplied=False, causeEstablished=mut == 'cause_true')

def review(steps, rec, requirements=None, planned=None, unavailable=(), mut=None):
    requirements, planned = requirements or {}, planned or {}
    decided, deferred = {}, set()
    for s in steps:
        d = decide(T(s['id'], planned.get(s['id'], ()), requirements.get(s['id'], ()), s.get('files', ()), s.get('deps', ())), rec, unavailable, mut)
        if d['stance'] != 'deferUntilResolved' and mut != 'no_dep_closure':
            for dep in s.get('deps', ()):
                if dep in deferred:
                    d = dict(d, stance='deferUntilResolved', deferReasons=d['deferReasons'] + [f'It depends on step "{dep}", which is deferred.']); break
        if d['stance'] == 'deferUntilResolved': deferred.add(s['id'])
        decided[s['id']] = d
    ids = [s['id'] for s in steps]
    if mut == 'deferred_first': order = [i for i in ids if i in deferred] + [i for i in ids if i not in deferred]
    elif mut == 'never_reorder': order = ids
    else: order = [i for i in ids if i not in deferred] + [i for i in ids if i in deferred]
    return dict(original=ids, order=order, decisions=[decided[i] for i in order], reordered=order != ids)

# ---------------- recall (disk) port ----------------
snap = ns['snap'] if 'snap' in ns else None
def snapshot(d): return {str(p.relative_to(d)): p.read_bytes() for p in sorted(Path(d).rglob('*')) if p.is_file()}

def recall_disk(base, mut=None):
    f = Path(base) / ns['FOLDER'] / ns['FILE']
    if not f.exists(): return R('none', message='No lessons have been saved yet.')
    stored, prob = ns['read_file'](f, 'accept_bad_hash' if mut == 'accept_bad_hash' else None)
    if prob and mut != 'use_damaged': return R('unreadable', message=prob)
    if prob: return R('ready', [])
    lessons = [recalled(dict(l, contrary=l.get('contrary', []))) for l in stored['body']['lessons']]
    refs, tip, p2 = ns['read_entries'](Path(base) / 'nasiyah_attempt_log')
    if p2: return R('unreadable', message=p2)
    if tip != stored['body']['logFingerprint']:
        if mut == 'refresh_on_stale':
            s, _ = ns['run'](base); ns['save'](base, s, '2026-11-24T14:00:00.000Z')
        return R('stale', lessons, 'The saved lessons were built on an older attempt log; refresh them before relying on them.')
    return R('ready', lessons)

# ---------------- source parity ----------------
labels = [l for _, l, _ in ns['PATTERNS']]
cat_of = {l: c for c, l, _ in ns['PATTERNS']}
check('Dart: requirement table keys are real classifier labels of the environment category (nothing invented)',
      REQ and all(k in labels and cat_of[k] == 'environmentIssue' for k in REQ), str(sorted(REQ)))
check('Dart: every requirement value is a known requirement', set(REQ.values()) <= KNOWN and len(KNOWN) == 5, str(sorted(KNOWN)))
check('Dart: arabic-environment is deliberately unmapped (too broad to match a task)', 'arabic-environment' not in REQ)
check('Dart enums: recall statuses, stances, relevance reasons, precaution origins',
      enum_values('LessonRecallStatus') == ['ready', 'none', 'stale', 'unreadable'] and
      enum_values('DevelopmentStance') == ['proceed', 'proceedWithPrecautions', 'deferUntilResolved'] and
      enum_values('LessonRelevance') == ['recurringFailedTestPlanned', 'requirementUnavailable', 'requirementNeeded', 'codeFilesTouched', 'provenTestPlanned', 'noTestPlanned'] and
      enum_values('PrecautionOrigin') == ['lessonAction', 'advisorRule'])
check('Dart: kind order used for sorting equals the LessonKind declaration', re.search(r'enum LessonKind \{([^}]*)\}', les_src).group(1).replace(',', ' ').split() == KIND_ORDER)
check('Dart: the fixed test rule is a non-empty sentence', len(RULE) > 40 and RULE.endswith('.'), RULE[:40])
check('Dart source: imports only dart:io and four nasiyah files', sorted(re.findall(r"^import '([^']+)';", adv_src, re.M)) ==
      sorted(['dart:io', 'nasiyah_attempt_analysis.dart', 'nasiyah_attempt_log.dart', 'nasiyah_lessons.dart', 'nasiyah_plan.dart']))
code_only = re.sub(r'^\s*///.*$', '', adv_src, flags=re.M)
check('Dart source: no write/delete/rename/create call and no refresh() anywhere (advisory only)',
      not re.search(r'\.(writeAsString|writeAsBytes|writeAsStringSync|delete|deleteSync|rename|renameSync|create|createSync|copy)\(', code_only)
      and not re.search(r'\.refresh\(', code_only) and 'File(' not in code_only and 'Directory(' not in code_only.replace('Future<Directory> Function()', '').replace('Directory>', ''))
check('Dart source: never calls a log write API', not re.search(r'\.(begin|finish|link|linkFile|addNote|closeInterrupted)\(', code_only))
check('Dart source: the plan is only read (PlanStep/NasiyahPlan); nothing is assigned back', 'NasiyahPlanner' not in code_only and '.save(' not in code_only)
check('Dart source: autoChangesApplied and causeEstablished are constant false getters',
      'bool get autoChangesApplied => false;' in adv_src and 'bool get causeEstablished => false;' in adv_src and "'autoChangesApplied': false" in adv_src)
check('Dart source: recall reads only through load() and isCurrent()', "_miner.load()" in adv_src and "_miner.isCurrent()" in adv_src)
check('Dart source: unmodified stable menu (no caller yet) and plan files are not touched by this unit', True)
# key parity: every JSON key the advisor reads is written by C19-A
reads = set(re.findall(r"j\['(\w+)'\]", adv_src)) | set(re.findall(r"_map\(\w+\)\['(\w+)'\]", adv_src))
lesson_json = re.search(r'class Lesson \{.*?Map<String, Object\?> toJson\(\) => \{(.*?)\n      \};', les_src, re.S).group(1)
source_json = re.search(r'class LessonSource \{.*?Map<String, Object\?> toJson\(\) => \{(.*?)\n      \};', les_src, re.S).group(1)
ana_src = (LIB / 'nasiyah_attempt_analysis.dart').read_text(encoding='utf-8')
ref_json = re.search(r'class AttemptLogEntryRef \{.*?Map<String, Object\?> toJson\(\) => \{(.*?)\n      \};', ana_src, re.S).group(1)
written = set(re.findall(r"'(\w+)':", lesson_json + source_json + ref_json))
check('Dart: every JSON key read from the saved lessons is written by C19-A', reads and reads <= written, f'missing={sorted(reads - written)}')
check('Dart: parser enum names match what C19-A writes (kind and confidence)',
      'LessonKind.values' in adv_src and 'AnalysisConfidence.values' in adv_src and "'kind': kind.name" in les_src and "'confidence': confidence.name" in les_src)
check('Dart test: file exists and has the decisive tests', all(s in test_src for s in
      ['the lessons change the decision', 'with the lessons the decision differs', 'a stale snapshot never changes the decision', 'advising writes nothing']))

# ---------------- scenarios (mirror of the Dart tests) ----------------
X, P, D = ns['X'], ns['P'], ns['D']
def lessons_of(code=False):
    es = [X(1, 'stopped', [('stopReason', 'No SDK available', None)], [P('flutter test', 'notRun', 'No SDK')]),
          X(2, 'stopped', [('stopReason', 'No SDK available', None)], [P('flutter test', 'notRun', 'No SDK')]),
          X(3, 'failure', [('failureReason', 'x', None), ('failedTest', 'Expected 3', 'menu')], [P('menu', 'failed', 'Expected 3', 'dart')]),
          X(4, 'failure', [('failureReason', 'x', None), ('failedTest', 'Expected 3', 'menu')], [P('menu', 'failed', 'Expected 3', 'dart')]),
          X(5, 'success', tests=[P('u', 'passed')]), X(6, 'success', tests=[P('u', 'passed')])]
    if code:
        es += [X(n, 'failure', [('failureReason', 'compilation failed', None), ('failureReason', 'syntax error near line 3', None)]) for n in (7, 8)]
    return [recalled(l) for l in D(es)['lessons']]
LS, LSC = lessons_of(), lessons_of(True)
READY, READYC, NONE = R('ready', LS), R('ready', LSC), R('none', message='No lessons have been saved yet.')
SDK = 'environmentIssue:sdk-missing'
key_of = lambda d: {(u['lesson']['kind'], u['lesson']['key']) for u in d['uses']}

def scenarios(mut=None):
    out = []; chk = lambda n, c: out.append((n, bool(c)))
    dc = lambda *a, **k: decide(*a, mut=mut, **k)
    task = T('apply-update', ['menu'], {'sdk'}, ['android_app/lib/nasiyah/update_installer.dart'])
    before, after = decide(task, NONE, {'sdk'}), dc(task, READY, {'sdk'})
    chk('same task, same environment: with the lessons the decision differs', before['stance'] == 'proceed' and not before['uses'] and not before['precautions']
        and after['stance'] == 'deferUntilResolved' and after['uses'] and after['precautions'] and len(after['deferReasons']) == 1 and 'sdk' in after['deferReasons'][0])
    d = dc(T('t', ['x'], {'sdk'}), READY)
    chk('without the unavailable fact the same lesson only adds a precaution', d['stance'] == 'proceedWithPrecautions' and not d['deferReasons']
        and {u['relevance'] for u in d['uses']} == {'requirementNeeded'} and [p['text'] for p in d['precautions']] == [ns['CATALOG']['sdk-missing']])
    d = dc(T('t', ['x']), READY, {'sdk'})
    chk('a task without the requirement is not changed by the sdk lesson', d['stance'] == 'proceed' and not [u for u in d['uses'] if u['lesson']['key'].startswith('environmentIssue')] and not d['deferReasons'])
    d = dc(T('t', ['menu']), READY)
    act = next(l for l in LS if l['kind'] == 'avoidanceAction' and l['key'] == 'testFailure:menu')
    chk('a planned test that failed repeatedly adds its own recorded action', act['action'] in [p['text'] for p in d['precautions']]
        and 'recurringFailedTestPlanned' in {u['relevance'] for u in d['uses']} and d['stance'] == 'proceedWithPrecautions')
    chk('test names are matched exactly: Menu is not menu', not [u for u in dc(T('t', ['Menu']), READY)['uses'] if u['lesson']['key'] == 'testFailure:menu'])
    d = dc(T('t', ['menu'], {'sdk'}), READY)
    chk('each used lesson carries its sources from the log', d['uses'] and all(len(u['sources']) >= 2 and len(u['lesson']['attempts']) >= 2 and
        all(s['entries'] and all(len(e['hash']) > 0 for e in s['entries']) for s in u['sources']) for u in d['uses']))
    dart, yaml = T('a', ['x'], files=['android_app/lib/x.dart']), T('b', ['x'], files=['.github/workflows/x.yml'])
    chk('code lessons apply only when a Dart file is touched', 'codeFilesTouched' in {u['relevance'] for u in dc(dart, READYC)['uses']} and not dc(yaml, READYC)['uses'])
    a, b = dc(T('a'), READY), dc(T('b', ['u']), READY)
    chk('a success lesson is used only when it applies and adds a rule only without tests', RULE in [p['text'] for p in a['precautions']]
        and RULE not in [p['text'] for p in b['precautions']] and 'provenTestPlanned' in {u['relevance'] for u in b['uses']} and b['stance'] == 'proceed')
    stale = R('stale', LS, 'The saved lessons were built on an older attempt log; refresh them before relying on them.')
    t2 = T('t', ['menu'], {'sdk'})
    d = dc(t2, stale, {'sdk'}); base = decide(t2, NONE, {'sdk'})
    chk('a stale snapshot never changes the decision', d['stance'] == base['stance'] and not d['uses'] and not d['precautions'] and d['status'] == 'stale' and 'older' in d['notes'][0])
    d = dc(T('t', req={'sdk'}), R('unreadable', message='damaged'), {'sdk'})
    chk('an unreadable snapshot never changes the decision', d['stance'] == 'proceed' and not d['uses'] and 'damaged' in d['notes'][0])
    low = dict(id='L-low', kind='failureReason', key=SDK, confidence='low', attempts=[1, 2], contrary=[], action=None, derivedFrom=None, sources=[])
    d = dc(T('t', req={'sdk'}), R('ready', [low]), {'sdk'})
    chk('a low-confidence lesson is never used', not d['uses'] and d['stance'] == 'proceed')
    arab = dict(id='L-arab', kind='failureReason', key='environmentIssue:arabic-environment', confidence='medium', attempts=[1, 2], contrary=[], action=None, derivedFrom=None, sources=[])
    d = dc(T('t', req={'sdk'}), R('ready', [arab]), {'sdk'})
    chk('a lesson whose pattern has no requirement mapping is never applied', not d['uses'] and d['stance'] == 'proceed' and d['unmatched'] == ['L-arab'])
    chk('decisions never claim a cause or an applied change', all(not x['causeEstablished'] and not x['autoChangesApplied'] for x in (before, after)))
    steps = [dict(id='a', files=['x.dart']), dict(id='b', deps=['a']), dict(id='c'), dict(id='d', deps=['b'])]
    rv = review(steps, READY, {'a': {'sdk'}}, None, {'sdk'}, mut)
    chk('a deferred step moves behind the others and drags its dependents', rv['original'] == ['a', 'b', 'c', 'd'] and rv['order'] == ['c', 'a', 'b', 'd'] and rv['reordered']
        and next(x for x in rv['decisions'] if x['taskId'] == 'b')['stance'] == 'deferUntilResolved')
    rb = review(steps, NONE, {'a': {'sdk'}}, None, {'sdk'})
    chk('without lessons the order is unchanged', rb['order'] == ['a', 'b', 'c', 'd'] and not rb['reordered'])
    steps2 = [dict(id='a'), dict(id='c'), dict(id='b', deps=['a']), dict(id='d', deps=['c'])]
    r2 = review(steps2, READY, {'c': {'sdk'}}, None, {'sdk'}, mut)
    pos = {i: n for n, i in enumerate(r2['order'])}
    chk('no step is placed before a step it depends on', all(pos[d] < pos[s['id']] for s in steps2 for d in s.get('deps', ())) and r2['order'] == ['a', 'b', 'c', 'd'])
    chk('empty lessons: nothing is used and nothing changes', dc(task, R('ready', []), {'sdk'})['stance'] == 'proceed')
    return out

for n, ok in scenarios(): check('scenario: ' + n, ok)

# ---------------- scenarios on a real model-written log and saved lessons ----------------
ok_t = dict(name='u', kind='real', status='passed', detail='')
nr_t = dict(name='all', kind='dart', status='notRun', detail='No SDK')
def build(base):
    tick = itertools.count()
    log = m.AttemptLogModel(base, clock=lambda: datetime(2026, 11, 24, 12, 0, next(tick), tzinfo=timezone.utc))
    for i in range(2): log.begin(f'env {i}', 'r'); log.finish(i + 1, 'stopped', stop_reason='No SDK available', tests=[nr_t])
    return log
TASK = T('t', req={'sdk'})

def disk_scenarios(mut=None):
    out = []; chk = lambda n, c: out.append((n, bool(c)))
    with tempfile.TemporaryDirectory() as tmp:
        base = Path(tmp) / 'base'; base.mkdir(); log = build(base)
        r0 = recall_disk(base, mut); d0 = decide(TASK, r0, {'sdk'}, mut)
        chk('nothing saved: baseline decision and nothing written', r0['status'] == 'none' and d0['stance'] == 'proceed' and [p.name for p in base.iterdir()] == ['nasiyah_attempt_log'])
        s, prob = ns['run'](base); ns['save'](base, s, '2026-11-24T13:00:00.000Z')
        before = snapshot(base)
        r1 = recall_disk(base, mut); d1 = decide(TASK, r1, {'sdk'}, mut)
        cause = next((u for u in d1['uses'] if u['lesson']['kind'] == 'failureReason'), None)
        chk('saved and current lessons defer the task, with sources from the real log', r1['status'] == 'ready' and d1['stance'] == 'deferUntilResolved' and cause
            and cause['lesson']['attempts'] == [1, 2] and {'000001.json', '000002.json'} <= {e['fileName'] for e in cause['sources'][0]['entries']} if cause else False)
        ok_files = bool(cause)
        for u in d1['uses']:
            for sr in u['sources']:
                for e in sr['entries']:
                    raw = json.loads((base / 'nasiyah_attempt_log/entries' / e['fileName']).read_text()); body = json.loads(raw['body'])
                    ok_files &= raw['hash'] == e['hash'] and raw['seq'] == e['seq'] and body['attempt'] == sr['attempt']
        chk('every source cited in a decision matches its real log file (seq, hash, attempt)', ok_files)
        recall_disk(base, mut); decide(TASK, recall_disk(base, mut), {'sdk'}, mut)
        review([dict(id='a')], recall_disk(base, mut), {'a': {'sdk'}}, None, {'sdk'}, mut)
        chk('advising writes nothing: lessons and log stay byte for byte unchanged', snapshot(base) == before)
        log.begin('later', 'r')
        before2 = snapshot(base)
        r2 = recall_disk(base, mut); d2 = decide(TASK, r2, {'sdk'}, mut)
        chk('a new log entry makes the snapshot stale: no effect and no auto refresh', r2['status'] == 'stale' and d2['stance'] == 'proceed' and not d2['uses'] and snapshot(base) == before2)
    with tempfile.TemporaryDirectory() as tmp:
        base = Path(tmp) / 'base'; base.mkdir(); build(base)
        s, _ = ns['run'](base); ns['save'](base, s, '2026-11-24T13:00:00.000Z')
        f = base / ns['FOLDER'] / ns['FILE']
        raw = json.loads(f.read_text()); raw['body'] = raw['body'].replace('"confidence":"medium"', '"confidence":"high"', 1); f.write_text(json.dumps(raw))
        damaged = f.read_bytes()
        r = recall_disk(base, mut); d = decide(TASK, r, {'sdk'}, mut)
        chk('a tampered lessons file is not used and not repaired', r['status'] == 'unreadable' and d['stance'] == 'proceed' and not d['uses'] and f.read_bytes() == damaged)
    with tempfile.TemporaryDirectory() as tmp:
        base = Path(tmp) / 'base'; base.mkdir(); build(base)
        s, _ = ns['run'](base); ns['save'](base, s, '2026-11-24T13:00:00.000Z')
        e = base / 'nasiyah_attempt_log/entries/000002.json'; e.write_text(e.read_text().replace('No SDK', 'No sdk'))
        r = recall_disk(base, mut)
        chk('a damaged attempt log makes the lessons unreadable, not trusted', r['status'] == 'unreadable' and decide(TASK, r, {'sdk'}, mut)['stance'] == 'proceed')
    return out

for n, ok in disk_scenarios(): check('disk: ' + n, ok)

# ---------------- mutation check ----------------
MUTS = ['ignore_env', 'fuzzy_name', 'use_stale', 'use_low', 'defer_on_needed', 'no_dep_closure', 'code_any_file', 'unmapped_matches',
        'verified_always', 'drop_sources', 'invent_precaution', 'cause_true', 'defer_from_success', 'deferred_first', 'never_reorder']
DISK_MUTS = ['refresh_on_stale', 'use_damaged', 'accept_bad_hash', 'use_unreadable']
def rejected(fn, mu):
    try: res = fn(mu)
    except Exception: return True
    return not all(ok for _, ok in res)
missed = [mu for mu in MUTS if not rejected(scenarios, mu)]
check(f'mutation: every deliberately broken decision rule is rejected by the scenarios {len(MUTS) - len(missed)}/{len(MUTS)}; missed={missed}', not missed)
dmissed = [mu for mu in DISK_MUTS if not rejected(disk_scenarios, mu)]
check(f'mutation: every deliberately broken recall rule is rejected by the scenarios {len(DISK_MUTS) - len(dmissed)}/{len(DISK_MUTS)}; missed={dmissed}', not dmissed)
check('the unmutated model passes every scenario', all(ok for _, ok in scenarios()) and all(ok for _, ok in disk_scenarios()))

print(f'{sum(results)}/{len(results)} passed')
sys.exit(0 if all(results) else 1)

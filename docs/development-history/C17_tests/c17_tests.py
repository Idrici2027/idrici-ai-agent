#!/usr/bin/env python3
"""C17 - runnable checks of the attempt log. Dart tests CANNOT run here (no SDK); every result is labelled:
  REAL    executed on the actual files of this project
  MODEL   executed on the Python port of the Dart log (C17_tools/attempt_log_model.py), NOT the Dart code
  NOT-RUN the Dart tests themselves
Usage: python3 -I c17_tests.py <C17_ROOT> <ORIGINAL_C11_ZIP> <C16_ZIP> <OUT_JSON>"""
import hashlib, importlib.util, json, os, re, shutil, subprocess, sys, tempfile, zipfile
sys.dont_write_bytecode = True
from datetime import datetime, timezone, timedelta
from pathlib import Path
ROOT, ORIG, C16, OUT = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3]), Path(sys.argv[4])
STABLE = ROOT/'idrici-ai-agent-main'; WS = ROOT/'nasiyah_workspaces/c12-zip-reader'; SRC = WS/'source'
LOGDART = 'android_app/lib/nasiyah/nasiyah_attempt_log.dart'; TESTDART = 'android_app/test/nasiyah/nasiyah_attempt_log_test.dart'
NEW = {LOGDART, TESTDART}
spec = importlib.util.spec_from_file_location('alm', ROOT/'C17_tools/attempt_log_model.py'); alm = importlib.util.module_from_spec(spec); spec.loader.exec_module(alm)
R = []
def rec(group, name, kind, ok, detail=''):
    R.append(dict(group=group, name=name, kind=kind, passed=bool(ok), detail=detail))
    print(('PASS' if ok else 'FAIL'), f'[{kind}] {group}: {name}', detail)
def sha(b): return hashlib.sha256(b).hexdigest()
def tree(d): return {p.relative_to(d).as_posix(): sha(p.read_bytes()) for p in sorted(Path(d).rglob('*')) if p.is_file() and '__pycache__' not in p.parts}
def zip_tree(path, strip=1):
    z = zipfile.ZipFile(path); return {n.split('/', strip)[1] if strip else n: sha(z.read(n)) for n in z.namelist() if not n.endswith('/') and (not strip or '/' in n)}

# ============================================================ REAL: project state
st = tree(STABLE); oz = zipfile.ZipFile(ORIG)
otree = {n.split('/', 1)[1]: sha(oz.read(n)) for n in oz.namelist() if not n.endswith('/')}
m = json.load(open(WS/'workspace.json', encoding='utf-8'))
rec('stable', 'stable tree == original C11.zip (file set + SHA-256)', 'REAL', st == otree, f'{len(st)} files')
rec('stable', 'stable tree == workspace baseline', 'REAL', st == m['baseline'])
rec('workspace', 'workspace files == recorded current hashes in workspace.json (nothing unrecorded)', 'REAL', tree(SRC) == m['current'])
c16 = zip_tree(C16, strip=0)   # members of the delivered C16.zip, by path
c16_ws = {k[len('nasiyah_workspaces/c12-zip-reader/source/'):]: v for k, v in c16.items() if k.startswith('nasiyah_workspaces/c12-zip-reader/source/')}
now_ws = tree(SRC)
added = sorted(set(now_ws) - set(c16_ws)); removed = sorted(set(c16_ws) - set(now_ws)); modified = sorted(k for k in c16_ws if k in now_ws and c16_ws[k] != now_ws[k])
rec('scope', 'C17 adds exactly the two declared files to the workspace and removes nothing', 'REAL', set(added) == NEW and not removed, str(added))
rec('scope', 'no file that existed in C16 was modified (every existing source file is byte-identical)', 'REAL', not modified, f'{len(c16_ws)} existing files compared; modified={modified}')
rec('scope', 'stable tree files are byte-identical to those in C16.zip', 'REAL', all(c16.get('idrici-ai-agent-main/' + k) == v for k, v in st.items()) and len(st) == sum(k.startswith('idrici-ai-agent-main/') for k in c16))
top_changed = sorted(k for k, v in c16.items() if not k.startswith(('idrici-ai-agent-main/', 'nasiyah_workspaces/')) and (ROOT/k).is_file() and sha((ROOT/k).read_bytes()) != v)
rec('scope', 'earlier-cycle records/tools at the top level are unchanged (only their own C16 package manifest/log are superseded)', 'REAL',
    set(top_changed) <= {'C16_PACKAGE_MANIFEST.json'} and all((ROOT/k).is_file() or k in ('C16_PACKAGE_MANIFEST.json', 'C16_TEST_LOG.txt') for k in c16 if '/' not in k or k.split('/')[0].endswith(('_tools', '_tests'))),
    f'changed={top_changed}')
rec('scope', 'only the one workspace.json record changed outside the two new files, and only by adding those two hashes', 'REAL',
    (lambda old: old['baseline'] == m['baseline'] and {k: v for k, v in m['current'].items() if k not in NEW} == old['current'] and set(m['current']) - set(old['current']) == NEW and {k: v for k, v in old.items() if k != 'current'} == {k: v for k, v in m.items() if k != 'current'})(json.loads(zipfile.ZipFile(C16).read('nasiyah_workspaces/c12-zip-reader/workspace.json'))))

# ============================================================ REAL: the Dart sources as written
dsrc = (SRC/LOGDART).read_text(encoding='utf-8'); tsrc = (SRC/TESTDART).read_text(encoding='utf-8')
imports = sorted(re.findall(r"^import '([^']+)'", dsrc, re.M))
rec('source', 'log imports only dart:convert, dart:io, crypto, path_provider (no sqlite3, no http, no new dependency)', 'REAL',
    imports == ['dart:convert', 'dart:io', 'package:crypto/crypto.dart', 'package:path_provider/path_provider.dart'], str(imports))
pub = (SRC/'android_app/pubspec.yaml').read_text(encoding='utf-8')
rec('source', 'pubspec.yaml declares crypto and path_provider already (no dependency was added)', 'REAL', 'crypto:' in pub and 'path_provider:' in pub and pub == (STABLE/'android_app/pubspec.yaml').read_text(encoding='utf-8'))
code_only = re.sub(r'///.*', '', dsrc)
rec('source', 'no delete / overwrite API on the log: no .delete(, deleteSync, truncate, and rename only for the .tmp -> final step', 'REAL',
    not re.search(r'\.(?:delete|deleteSync|truncate|setLength|writeAsStringSync)\(', code_only) and code_only.count('.rename(') == 2, f"rename calls={code_only.count('.rename(')}")
rec('source', 'no network, no process execution in the log', 'REAL', not re.search(r'HttpClient|package:http|Process\.|Socket', code_only))
rec('source', 'log folder is a sibling of nasiyah_workspaces and is not inside it', 'REAL',
    "folderName = 'nasiyah_attempt_log'" in dsrc and "rootFolderName = 'nasiyah_workspaces'" in (SRC/'android_app/lib/nasiyah/nasiyah_workspace.dart').read_text(encoding='utf-8') and 'nasiyah_workspaces' not in code_only)
rec('source', 'entry fingerprint formula in Dart equals the Python model (prev\\nseq\\nbody)', 'REAL', r"'$prev\n$seq\n$bodyText'" in dsrc and "f'{prev}\\n{seq}\\n{body_text}'" in (ROOT/'C17_tools/attempt_log_model.py').read_text(encoding='utf-8'))
rec('source', 'enum names written by Dart equal the ones the Python model validates', 'REAL',
    all(re.search(r'enum %s \{([^}]*)\}' % e, dsrc) and [x.strip() for x in re.search(r'enum %s \{([^}]*)\}' % e, dsrc).group(1).split(',') if x.strip()] == list(v)
        for e, v in (('AttemptOutcome', alm.OUTCOMES), ('AttemptTestKind', alm.TEST_KINDS), ('AttemptTestStatus', alm.TEST_STATUS), ('AttemptFileChange', alm.FILE_CHANGES), ('AttemptLinkKind', alm.LINK_KINDS))))
ntests = len(re.findall(r"^\s*test\('", tsrc, re.M))
rec('source', 'Dart test file declares its tests (count recorded, not executed)', 'REAL', ntests >= 25, f'{ntests} test() cases in {len(re.findall(r"^  group", tsrc, re.M))} groups')
sd = subprocess.run([sys.executable, '-I', str(SRC/'tools/check_dart_static.py')], capture_output=True, text=True)
rec('source', 'tools/check_dart_static.py on the workspace (imports resolve, brackets balanced; NOT a compiler)', 'REAL', sd.returncode == 0 and ' 0 problem' in sd.stdout, sd.stdout.splitlines()[0] if sd.stdout else sd.stderr[:100])
rec('source', 'brackets/parentheses balanced in both new Dart files (own count, strings and comments stripped)', 'REAL',
    all((lambda s: all(s.count(a) == s.count(b) for a, b in ('()', '[]', '{}')))(re.sub(r"r'''.*?'''|'(?:\\.|[^'\\\n])*'|//[^\n]*", '', f, flags=re.S)) for f in (dsrc, tsrc)))
# the cross-language fixture embedded in the Dart test must be a valid chain
fx = dict(re.findall(r"'([^']+)': r'''(.*?)''',", tsrc, re.S))
with tempfile.TemporaryDirectory() as t:
    for k, v in fx.items(): (Path(t)/'nasiyah_attempt_log'/k).parent.mkdir(parents=True, exist_ok=True); (Path(t)/'nasiyah_attempt_log'/k).write_text(v, encoding='utf-8')
    v = alm.AttemptLogModel(t).verify(); code, _, rows = alm.AttemptLogModel(t).attempts()
rec('source', 'the fixture embedded in the Dart test verifies under the independent Python verifier (7 entries, states success/failure/inProgress)', 'REAL',
    v['ok'] and v['entry_count'] == 7 and [a['state'] for a in rows] == ['success', 'failure', 'inProgress'], str(v['problems']))
# existing tools still pass their own selftests
for nm, rel in (('C14 cycle_report selftest', 'C14_tools/cycle_report.py'), ('C15 package_workspace selftest', 'C15_tools/package_workspace.py')):
    r = subprocess.run([sys.executable, '-I', str(ROOT/rel), '--selftest'], capture_output=True, text=True, cwd=ROOT)
    rec('regression', f'{nm} still passes (tools untouched)', 'REAL', r.returncode == 0, f'exit={r.returncode}, {r.stdout.count("PASS")} PASS lines, {r.stdout.count("FAIL")} FAIL lines')
r = subprocess.run([sys.executable, '-I', str(ROOT/'C14_tools/cycle_report.py'), str(ROOT), tempfile.mkdtemp()], capture_output=True, text=True)
rec('regression', 'C14 report generator on this tree: stable == baseline, workspace == recorded; verdict unchanged (NEEDS_REVIEW: Dart tests still not run)', 'REAL', 'verdict: NEEDS_REVIEW' in r.stdout, r.stdout.strip())
# patch for just the C17 files
pf = ROOT/'C17_CHANGES.patch'
with tempfile.TemporaryDirectory() as t:
    a = Path(t)/'a'; shutil.copytree(STABLE, a, symlinks=True)
    r1 = subprocess.run(['patch', '-p1', '--dry-run'], cwd=a, input=pf.read_text(encoding='utf-8'), capture_output=True, text=True)
    r2 = subprocess.run(['patch', '-p1'], cwd=a, input=pf.read_text(encoding='utf-8'), capture_output=True, text=True); ap = tree(a)
    r3 = subprocess.run(['patch', '-R', '-p1'], cwd=a, input=pf.read_text(encoding='utf-8'), capture_output=True, text=True)
    rec('rollback', 'C17_CHANGES.patch applies to the stable tree and equals the two new workspace files', 'REAL', r1.returncode == 0 and r2.returncode == 0 and {k for k in ap if k not in st} == NEW and all(ap[k] == now_ws[k] for k in NEW))
    rec('rollback', 'reverse patch restores the tree byte-for-byte', 'REAL', r3.returncode == 0 and tree(a) == st)

# ============================================================ MODEL: the log rules
T = lambda s='passed', k='real', n='unit', d='ok': dict(name=n, kind=k, status=s, detail=d)
CH = [dict(path='android_app/lib/nasiyah/a.dart', change='added')]
def clock():
    t = [datetime(2026, 11, 24, 12, 0, 0, tzinfo=timezone.utc)]
    def c(): t[0] += timedelta(minutes=1); return t[0]
    return c
def fresh(hook=None):
    d = tempfile.mkdtemp(); return d, (lambda h=None: alm.AttemptLogModel(d, clock(), h))
def ent(d, n): return Path(d)/'nasiyah_attempt_log/entries'/f'{n:06d}.json'
def snap(d): return {p.relative_to(d).as_posix(): p.read_text(encoding='utf-8') for p in sorted(Path(d).rglob('*')) if p.is_file()}
def seeded():
    d, op = fresh(); l = op()
    assert l.begin('g1', 'r1')[0] == 'ok' and l.finish(1, 'success', tests=[T()])[0] == 'ok' and l.begin('g2', 'r2')[0] == 'ok'
    assert l.finish(2, 'failure', tests=[T('failed')], failure_reason='x')[0] == 'ok' and l.begin('g3', 'r3')[0] == 'ok'
    return d, op
def M(group, name, ok, detail=''): rec(group, name, 'MODEL', ok, detail)

# --- save and retrieve
d, op = fresh(); c, msg, r = op().begin('Add reader', 'No dependencies', 'zip-extract-deflate', 'ws-1'); a = op().attempt(1)[2]
M('save/retrieve', 'a started attempt survives reopening and is inProgress, never success', c == 'ok' and a['state'] == 'inProgress' and a['goal'] == 'Add reader' and a['reason'] == 'No dependencies'
  and a['step_id'] == 'zip-extract-deflate' and a['workspace_id'] == 'ws-1' and a['started_at'] == '2026-11-24T12:01:00.000Z' and a['number'] == 1)
d, op = fresh(); l = op(); l.begin('g', 'r'); c, msg, _ = l.finish(1, 'success', CH, [T()]); a = op().attempt(1)[2]
M('save/retrieve', 'a finished attempt round-trips files, tests, outcome and dates', c == 'ok' and a['state'] == 'success' and a['finished_at'] == '2026-11-24T12:02:00.000Z'
  and a['changed_files'] == CH and a['tests'] == [T()] and a['failure_reason'] is None, msg)
d, op = fresh(); l = op(); l.begin('g1', 'r'); l.finish(1, 'failure', tests=[T('failed', 'dart', 'flutter test', 'boom')], failure_reason='compile error'); l.begin('g2', 'r'); l.finish(2, 'stopped', stop_reason='user cancelled')
al = op().attempts()[2]
M('save/retrieve', 'failure and stopped keep their reasons and failed tests', al[0]['state'] == 'failure' and al[0]['failure_reason'] == 'compile error' and al[0]['tests'][0]['status'] == 'failed'
  and al[1]['state'] == 'stopped' and al[1]['stop_reason'] == 'user cancelled')
d, op = fresh(); l = op(); l.begin('g', 'r'); z = Path(d)/'C17.zip'; z.write_bytes(bytes([1, 2, 3, 4]))
c1 = l.link(1, 'report', 'C17_REPORT.md')[0]; c2 = l.link_file(1, 'package', 'C17.zip', z)[0]; a = op().attempt(1)[2]
M('save/retrieve', 'links to the report and the ZIP persist; link_file records the real SHA-256', c1 == c2 == 'ok' and [x['kind'] for x in a['links']] == ['report', 'package']
  and a['links'][0]['sha256'] is None and a['links'][1]['sha256'] == hashlib.sha256(bytes([1, 2, 3, 4])).hexdigest())
M('save/retrieve', 'link_file refuses a missing file', op().link_file(1, 'package', 'C17.zip', Path(d)/'none.zip')[0] == 'invalidInput')
d, op = fresh(); l = op(); l.begin('g', 'r'); l.finish(1, 'failure', failure_reason='bad'); before = ent(d, 2).read_text(encoding='utf-8'); c = l.add_note(1, 'Correction: setup'); a = op().attempt(1)[2]
M('save/retrieve', 'a note is appended; the original record and its entry file are unchanged', c[0] == 'ok' and a['failure_reason'] == 'bad' and a['state'] == 'failure' and a['notes'][0]['text'] == 'Correction: setup' and ent(d, 2).read_text(encoding='utf-8') == before)
d, op = seeded()
M('save/retrieve', 'attempts come back in numeric order; an unknown number is notFound', [a['number'] for a in op().attempts()[2]] == [1, 2, 3] and op().attempt(99)[0] == 'notFound')
d, op = fresh(); M('save/retrieve', 'an empty log reads as an empty list and verifies', op().attempts()[:1] == ('ok',) and op().attempts()[2] == [] and op().verify()['ok'])

# --- continuity
d, op = seeded(); n = op().begin('g4', 'r4')[2]['number']
M('continuity', 'numbering continues after reopening (4 after 3) and the earlier states are intact', n == 4 and [a['state'] for a in op().attempts()[2]] == ['success', 'failure', 'inProgress', 'inProgress'])
d, op = seeded(); l = op(); before = {i: ent(d, i).read_text(encoding='utf-8') for i in range(1, 6)}
l.finish(3, 'stopped', stop_reason='x'); l.link(3, 'report', 'R.md'); l.add_note(1, 'n'); op().begin('g4', 'r4')
M('continuity', 'earlier entries stay byte-identical when later ones are appended (9 entries)', all(ent(d, i).read_text(encoding='utf-8') == before[i] for i in range(1, 6)) and ent(d, 9).exists() and op().verify()['entry_count'] == 9)
d, op = seeded(); c, msg, closed = op().close_interrupted(); a = op().attempt(3)[2]
M('continuity', 'an attempt that never finished is closed as stopped (with a reason), never as success; a second call closes nothing',
  c == 'ok' and len(closed) == 1 and a['state'] == 'stopped' and 'Interrupted' in a['stop_reason'] and op().close_interrupted()[2] == [])
def boom(): raise RuntimeError('crash')
d, op = fresh(); r = op(boom).begin('g', 'r'); v = op().verify(); a = op().attempts()[2]; c2 = op().begin('g2', 'r2'); v2 = op().verify()
M('continuity', 'a crash between the entry and the head pointer keeps the entry, verifies (stale head) and heals on the next append',
  r[0] == 'ioFailure' and v['ok'] and v['head_stale'] and a[0]['goal'] == 'g' and c2[2]['number'] == 2 and v2['ok'] and not v2['head_stale'])
d, op = seeded(); (Path(d)/'nasiyah_attempt_log/head.json').unlink(); v = op().verify(); op().begin('g4', 'r4')
M('continuity', 'a missing head pointer is rebuilt on the next append', v['ok'] and v['head_stale'] and not op().verify()['head_stale'])
d, op = seeded(); ent(d, 6).with_name('000006.json.tmp').write_text('half'); 
M('continuity', 'leftover .tmp files from an interrupted write are ignored', op().verify()['ok'] and op().begin('g4', 'r4')[2]['number'] == 4)

# --- honest outcomes
d, op = fresh(); l = op(); l.begin('g', 'r')
codes = [l.finish(1, 'success')[0], l.finish(1, 'success', tests=[T(), T('failed')])[0], l.finish(1, 'success', tests=[T(), T('notRun', 'dart')])[0]]
M('honest', 'success is refused with no tests, with a failed test, and with a test that was not run; the attempt stays inProgress', codes == ['successRejected'] * 3
  and op().attempt(1)[2]['state'] == 'inProgress' and op().verify()['entry_count'] == 1, str(codes))
d, op = fresh(); l = op(); l.begin('g', 'r')
cs = [l.finish(1, 'failure')[0], l.finish(1, 'failure', failure_reason='  ')[0], l.finish(1, 'stopped')[0], l.finish(1, 'stopped', failure_reason='x', stop_reason='y')[0], l.finish(1, 'success', tests=[T()], failure_reason='x')[0], l.finish(1, 'bogus', failure_reason='x')[0]]
M('honest', 'failure needs a reason, stopped needs a reason, success carries none, unknown outcome refused', cs == ['invalidInput'] * 6 and op().verify()['entry_count'] == 1, str(cs))
d, op = fresh(); l = op(); l.begin('g', 'r'); l.finish(1, 'failure', failure_reason='bad'); again = l.finish(1, 'success', tests=[T()]); a = op().attempt(1)[2]
M('honest', 'the result is recorded once: a later change is refused and the first result stays', again[0] == 'alreadyFinished' and a['state'] == 'failure' and a['failure_reason'] == 'bad')
d, op = fresh(); l = op()
cs = [l.finish(1, 'stopped', stop_reason='x')[0], l.link(1, 'report', 'R.md')[0], l.add_note(1, 'n')[0], l.begin(' ', 'r')[0], l.begin('g', '')[0]]
M('honest', 'unknown attempts, blank goal and blank reason are refused and nothing is written', cs == ['notFound', 'notFound', 'notFound', 'invalidInput', 'invalidInput'] and not (Path(d)/'nasiyah_attempt_log').exists(), str(cs))
d, op = fresh(); l = op(); l.begin('g', 'r')
bad = [l.link(1, 'package', p)[0] for p in ['../x.zip', '/abs.zip', 'a\\b.zip', 'C:/x.zip', 'a//b', './x', '']] + [l.link(1, 'package', 'C17.zip', 'XYZ')[0], l.link(1, 'package', 'C17.zip', 'A' * 64)[0], l.link(1, 'other', 'C17.zip')[0]]
bf = l.finish(1, 'failure', [dict(path='../outside.dart', change='added')], failure_reason='x')[0]
M('honest', 'unsafe link paths, malformed SHA-256, unknown link kinds and unsafe changed-file paths are refused', bad == ['invalidInput'] * 10 and bf == 'invalidInput' and op().verify()['entry_count'] == 1, str(bad))
d, op = fresh(); l = op(); l.begin('g', 'r'); l.finish(1, 'failure', failure_reason='x'); l.begin('h', 'r')
M('honest', 'an unexecuted (only started) attempt is never counted as a success anywhere in the log', [a['state'] for a in op().attempts()[2]] == ['failure', 'inProgress'] and not any(a['state'] == 'success' for a in op().attempts()[2]))

# --- tamper detection
def refused(d, op, why):
    v = op().verify(); s0 = snap(d)
    ok = (not v['ok'] and op().attempts()[0] == 'corrupt' and op().begin('x', 'y')[0] == 'corrupt' and op().close_interrupted()[0] == 'corrupt' and snap(d) == s0)
    M('tamper', why, ok, (v['problems'] or [''])[0][:110])
def edit_entry(d, n, fn, rehash_prev=None):
    f = ent(d, n); e = json.loads(f.read_text(encoding='utf-8')); e['body'] = fn(e['body'])
    if rehash_prev is not None: e['hash'] = alm.entry_hash(rehash_prev, n, e['body'])
    f.write_text(json.dumps(e), encoding='utf-8')
d, op = seeded(); edit_entry(d, 1, lambda b: b.replace('g1', 'G1')); refused(d, op, 'editing the text of an entry is detected and the log refuses reads and appends without touching anything')
d, op = seeded(); edit_entry(d, 4, lambda b: b.replace('"failure"', '"success"')); refused(d, op, 'turning a recorded failure into a success is detected')
d, op = seeded(); edit_entry(d, 1, lambda b: b.replace('g1', 'G1'), rehash_prev=alm.GENESIS); refused(d, op, 'rewriting an entry together with its own new fingerprint still breaks the chain')
def append_forged(d, body):
    n = len(list((Path(d)/'nasiyah_attempt_log/entries').glob('*.json'))) + 1
    last = json.loads(ent(d, n - 1).read_text(encoding='utf-8')); text = json.dumps(body, separators=(',', ':'))
    h = alm.entry_hash(last['hash'], n, text)
    ent(d, n).write_text(json.dumps(dict(format=1, seq=n, prev=last['hash'], body=text, hash=h)), encoding='utf-8')
    (Path(d)/'nasiyah_attempt_log/head.json').write_text(json.dumps(dict(format=1, seq=n, hash=h)), encoding='utf-8')
d, op = fresh(); op().begin('g', 'r')
append_forged(d, dict(type='finished', attempt=1, at='2026-11-24T13:00:00.000Z', outcome='success', changedFiles=[], tests=[T('failed', 'dart', 'flutter test', '')], failureReason=None, stopReason=None))
refused(d, op, 'a forged, fully re-chained "success" with a failed test is refused by the rules on replay')
d, op = fresh(); op().begin('g', 'r')
append_forged(d, dict(type='started', attempt=5, at='2026-11-24T13:00:00.000Z', goal='g5', reason='r5', stepId=None, workspaceId=None))
refused(d, op, 'a re-chained entry that skips an attempt number is refused')
d, op = seeded(); f = ent(d, 2); e = json.loads(f.read_text(encoding='utf-8')); e['prev'] = 'f' * 64; f.write_text(json.dumps(e), encoding='utf-8')
refused(d, op, 'changing only the prev field of an entry is detected')
d, op = seeded(); ent(d, 3).unlink(); refused(d, op, 'deleting an entry in the middle is detected')
d, op = seeded(); ent(d, 5).unlink(); refused(d, op, 'deleting the last entry is detected as truncation (head pointer ahead)')
d, op = seeded(); a2, b2 = ent(d, 2).read_text(encoding='utf-8'), ent(d, 3).read_text(encoding='utf-8'); ent(d, 2).write_text(b2, encoding='utf-8'); ent(d, 3).write_text(a2, encoding='utf-8'); refused(d, op, 'swapping two entries is detected')
d, op = seeded(); stray = ent(d, 1).with_name('notes.txt'); stray.write_text('hi'); refused(d, op, 'an unexpected file inside the log is refused')
stray.unlink(); ok1 = op().verify()['ok']; ent(d, 5).write_text('not json'); refused(d, op, 'an unreadable entry is refused'); M('tamper', '(precondition) removing the stray file made the log valid again', ok1)
d, op = seeded(); (Path(d)/'nasiyah_attempt_log/head.json').write_text(json.dumps(dict(format=1, seq=3, hash='f' * 64)), encoding='utf-8'); refused(d, op, 'a head pointer that disagrees with the chain is refused')

# --- compatibility and isolation
d, op = fresh()
for k, v in fx.items(): (Path(d)/'nasiyah_attempt_log'/k).parent.mkdir(parents=True, exist_ok=True); (Path(d)/'nasiyah_attempt_log'/k).write_text(v, encoding='utf-8')
al = op().attempts()[2]
M('compat', 'the fixture log (the one the Dart test embeds) reads back with goal, step, links, failure reason and test status', al[0]['goal'] == 'Add deflate zip reader' and al[0]['step_id'] == 'zip-extract-deflate'
  and [x['kind'] for x in al[0]['links']] == ['report', 'package'] and al[1]['failure_reason'] == 'Menu test failed' and al[1]['tests'][0]['status'] == 'failed' and op().begin('next', 'r')[2]['number'] == 4 and op().verify()['ok'])
d, op = seeded()
M('isolation', 'the log writes only inside nasiyah_attempt_log and never creates nasiyah_workspaces', [p.name for p in Path(d).iterdir()] == ['nasiyah_attempt_log'])
# non-ASCII (Arabic) text survives unchanged, since the project's own text is Arabic
d, op = fresh(); l = op(); l.begin('إضافة قارئ ZIP يدعم deflate', 'سبب: لا اعتماد جديد'); l.finish(1, 'failure', failure_reason='فشل الاختبار'); a = op().attempt(1)[2]
M('save/retrieve', 'Arabic goal, reason and failure reason round-trip exactly and the chain still verifies', a['goal'] == 'إضافة قارئ ZIP يدعم deflate' and a['failure_reason'] == 'فشل الاختبار' and op().verify()['ok'])

# ============================================================ NOT-RUN
rec('dart', 'cd android_app && flutter test test/nasiyah/nasiyah_attempt_log_test.dart', 'NOT-RUN', False, f'no Dart/Flutter SDK in this environment; {ntests} Dart tests written, none executed')

real = [r for r in R if r['kind'] == 'REAL']; mod = [r for r in R if r['kind'] == 'MODEL']; nr = [r for r in R if r['kind'] == 'NOT-RUN']
summary = dict(real_passed=sum(r['passed'] for r in real), real_total=len(real), model_passed=sum(r['passed'] for r in mod), model_total=len(mod), dart_tests='NOT RUN', dart_tests_written=ntests)
OUT.write_text(json.dumps(dict(summary=summary, results=R), ensure_ascii=False, indent=1), encoding='utf-8')
print('SUMMARY', json.dumps(summary)); sys.exit(0 if all(r['passed'] for r in real + mod) else 1)

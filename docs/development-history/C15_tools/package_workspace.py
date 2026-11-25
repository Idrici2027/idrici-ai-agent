#!/usr/bin/env python3
"""C15 — packages the isolated development workspace project as a ZIP.
Reuses: C14 cycle_report.collect() for the verdict (no second verdict logic) and the stdlib zipfile
already used by the project's tools (no new dependency). Nothing here touches the network or GitHub.

  python3 -I package_workspace.py certify ROOT OUT_DIR    # gated: refuses unless verdict == SAFE
  python3 -I package_workspace.py handoff ROOT OUT_ZIP    # plain project hand-off, stamped NOT CERTIFIED if gate fails
  python3 -I package_workspace.py record  ROOT OUT_DIR    # only writes PACKAGE_C15.md/.json (gate decision)
  python3 -I package_workspace.py verify  ZIP             # re-verify an archive against its embedded manifest
  python3 -I package_workspace.py --selftest
Exit codes: 0 ok, 2 refused by the gate / blocked by secrets, 3 archive verification failed."""
import hashlib, importlib.util, json, re, shutil, sys, tempfile, zipfile
sys.dont_write_bytecode = True
from pathlib import Path
HERE = Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location('cycle_report', HERE.parent/'C14_tools'/'cycle_report.py')
cr = importlib.util.module_from_spec(_spec); _spec.loader.exec_module(cr)

TEMP = re.compile(r'(^|/)__pycache__(/|$)|\.pyc$|\.tmp$|\.partial$|\.swp$|(^|/)\.DS_Store$|~$')
SECRET_NAME = re.compile(r'(?i)(^|/)(\.env(\..*)?|.*\.(jks|keystore|p12|pfx|pem|key)|key\.properties|local\.properties|google-services\.json|id_rsa.*|.*credentials.*\.json)$')
SECRET_RX = [re.compile(p) for p in (r'sk-(?:ant-)?[A-Za-z0-9_\-]{20,}', r'gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}', r'AKIA[0-9A-Z]{16}',
             r'AIza[0-9A-Za-z_\-]{35}', r'-----BEGIN [A-Z ]*PRIVATE KEY-----', r'xox[baprs]-[A-Za-z0-9-]{10,}', r'gsk_[A-Za-z0-9]{20,}',
             r'(?i)(?:api[_-]?key|secret|passwd|password|token)\s*[:=]\s*[\'"][A-Za-z0-9_\-/+=]{16,}[\'"]')]
PLACEHOLDER = re.compile(r'(?i)test|secret|dummy|fake|example|abcdefghijklmnopqrstuv|ABCDEF0123456789|ZZQ')
FIXTURE_PATH = re.compile(r'(^|/)(tests?|test)/|(_test|test_[^/]*)\.(py|dart)$|(^|/)tools/check_[^/]*\.py$')
REQUIRED_DOCS = ['C12_REPORT.md', 'C12_CHANGES.patch', 'C13_RESULTS.json', 'C13_TEST_REPORT.md', 'C14_TEST_LOG.txt',
                 'nasiyah_workspaces/c12-zip-reader/source/android_app/lib/nasiyah/CYCLE_REPORT_C14.md']
MANIFEST_NAME = 'C15_PACKAGE_MANIFEST.json'
def sha(b): return hashlib.sha256(b).hexdigest()

def list_files(root):
    root = Path(root); keep, temp = [], []
    for p in sorted(root.rglob('*')):
        if p.is_symlink(): raise ValueError(f'symbolic link not allowed: {p}')
        if not p.is_file(): continue
        rel = p.relative_to(root).as_posix()
        (temp if TEMP.search(rel) else keep).append(rel)
    return keep, temp

def scan_secrets(root, files):
    """Returns (blocking, allowed_fixtures). Names of secret files always block; content hits block unless a clear test placeholder in a test/check file."""
    blocking, allowed = [], []
    for rel in files:
        if SECRET_NAME.search(rel): blocking.append((rel, 'secret-like file name')); continue
        p = Path(root)/rel
        if p.stat().st_size > 2_000_000: continue
        raw = p.read_bytes()
        if b'\0' in raw[:2048]: continue
        text = raw.decode('utf-8', 'ignore')
        for rx in SECRET_RX:
            for m in rx.finditer(text):
                (allowed if (PLACEHOLDER.search(m.group(0)) and FIXTURE_PATH.search(rel)) else blocking).append((rel, m.group(0)[:10] + '…'))
    return blocking, allowed

def gate(root):
    d = cr.collect(root)
    ok = d['verdict'] == 'SAFE'
    return ok, d

def build_archive(root, files, out, extra_members):
    """Writes out via out+'.partial' then renames; returns the manifest dict. extra_members: {name: bytes}."""
    root = Path(root); out = Path(out); tmp = Path(str(out) + '.partial')
    entries = {f: sha((root/f).read_bytes()) for f in files}
    for n, b in extra_members.items(): entries[n] = sha(b)
    manifest = dict(format=1, file_count=len(entries), files=dict(sorted(entries.items())))
    out.parent.mkdir(parents=True, exist_ok=True)
    try:
        with zipfile.ZipFile(tmp, 'w', zipfile.ZIP_DEFLATED) as z:
            def put(name, data):
                zi = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0)); zi.compress_type = zipfile.ZIP_DEFLATED; zi.external_attr = 0o644 << 16
                z.writestr(zi, data)
            for f in files: put(f, (root/f).read_bytes())
            for n, b in extra_members.items(): put(n, b)
            put(MANIFEST_NAME, json.dumps(manifest, indent=1, sort_keys=True).encode())
        problems = verify_archive(tmp, root=root, files=files)
        if problems: tmp.unlink(); return None, problems
        tmp.replace(out)
    except Exception:
        if tmp.exists(): tmp.unlink()
        raise
    return manifest, []

def verify_archive(zpath, root=None, files=None):
    """Independent re-read: integrity, safe/unique names, embedded manifest == contents, optional comparison with disk."""
    probs = []
    try: z = zipfile.ZipFile(zpath)
    except Exception as e: return [f'cannot open archive: {e}']
    with z:
        bad = z.testzip()
        if bad: probs.append(f'CRC failure in {bad}')
        names = z.namelist()
        if len(names) != len(set(names)): probs.append('duplicate member names')
        for n in names:
            if n.startswith('/') or '..' in n.split('/') or '\\' in n: probs.append(f'unsafe member name: {n}')
        if MANIFEST_NAME not in names: return probs + ['embedded manifest is missing']
        man = json.loads(z.read(MANIFEST_NAME)); body = [n for n in names if n != MANIFEST_NAME]
        if set(body) != set(man['files']): probs.append('members differ from the embedded manifest')
        if man['file_count'] != len(body): probs.append('manifest file_count mismatch')
        for n in body:
            if n in man['files'] and sha(z.read(n)) != man['files'][n]: probs.append(f'content differs from manifest: {n}')
        if root is not None:
            for f in files:
                if f not in names: probs.append(f'file lost from archive: {f}')
                elif sha(z.read(f)) != sha((Path(root)/f).read_bytes()): probs.append(f'archive copy differs from disk: {f}')
    return probs

def decision(root):
    """The single decision used by every mode. Returns dict (no side effects)."""
    root = Path(root); files, temp = list_files(root)
    ok, d = gate(root); block, allowed = scan_secrets(root, files)
    ws = json.loads((root/'nasiyah_workspaces/c12-zip-reader/workspace.json').read_text())
    prefix = 'nasiyah_workspaces/c12-zip-reader/source/'
    lost = [k for k in ws['current'] if (prefix + k) not in set(files)]
    docs_missing = [r for r in REQUIRED_DOCS if r not in set(files)]
    reasons = []
    if not ok: reasons += ['quality gate: verdict ' + d['verdict'] + ' — ' + '; '.join(d['verdict_reasons'])]
    if block: reasons += [f'blocking secret finding: {r} ({w})' for r, w in block]
    if lost: reasons += [f'project file would be lost: {k}' for k in lost]
    if docs_missing: reasons += [f'required record missing: {k}' for k in docs_missing]
    return dict(approved=not reasons, reasons=reasons, verdict=d['verdict'], c13_summary=d['c13_summary'], files=len(files),
                excluded_temp=temp, secret_blocking=[list(x) for x in block], secret_fixture_placeholders=len(allowed),
                _files=files)

def render_record(dec):
    a = []; w = a.append
    w('# C15 — قرار حزمة الاعتماد'); w('')
    w(f"## القرار: **{'مُعتمَدة' if dec['approved'] else 'مرفوضة — لم تُنشأ حزمة اعتماد'}**"); w('')
    for r in dec['reasons']: w(f'- {r}')
    if dec['approved']: w('- اجتازت البوابة وفحص الأسرار والفقد والسجلات المطلوبة')
    S = dec['c13_summary']; w(''); w('## أساس القرار (من سجلات C13/C14 الفعلية)')
    w(f"- حكم C14: `{dec['verdict']}`"); w(f"- REAL {S['real_passed']}/{S['real_total']}، MODEL {S['model_passed']}/{S['model_total']}، اختبارات Dart: **{S['dart_tests']}**")
    w(f"- ملفات الحزمة المحتملة: {dec['files']}؛ مؤقتة مستبعدة: {len(dec['excluded_temp'])}")
    w(f"- أسرار حاجبة: {len(dec['secret_blocking'])}؛ قيم تجريبية في ملفات اختبار (مسموحة، فحص إرشادي): {dec['secret_fixture_placeholders']}")
    w(''); w('لا رفع إلى GitHub. هذا الملف يصف قرار البوابة وقت توليده ولا يُعدّل المستقرة.')
    return '\n'.join(a) + '\n'

def public(dec): return {k: v for k, v in dec.items() if not k.startswith('_')}
def write_record(root, out):
    dec = decision(root); out = Path(out); out.mkdir(parents=True, exist_ok=True)
    (out/'PACKAGE_C15.md').write_text(render_record(dec), encoding='utf-8')
    (out/'PACKAGE_C15.json').write_text(json.dumps(public(dec), ensure_ascii=False, indent=1, sort_keys=True), encoding='utf-8'); return dec

def certify(root, out_dir):
    dec = decision(root)
    if not dec['approved']:
        print('REFUSED: no approval package created'); [print(' -', r) for r in dec['reasons']]; return 2, dec
    out = Path(out_dir)/'C15_CERTIFIED.zip'
    man, probs = build_archive(root, dec['_files'], out, {})
    if probs: print('VERIFY FAILED', probs); return 3, dec
    print('certified package:', out, man['file_count'], 'files'); return 0, dec

def handoff(root, out_zip):
    dec = decision(root)
    status = ('PACKAGE STATUS: CERTIFIED\n' if dec['approved'] else 'PACKAGE STATUS: NOT CERTIFIED (hand-off copy of the project; no approval package was created)\n' +
              ''.join(f'- {r}\n' for r in dec['reasons']))
    block = dec['secret_blocking']
    if block: print('BLOCKED by secrets:', block); return 2, dec
    man, probs = build_archive(root, dec['_files'], out_zip, {'C15_PACKAGE_STATUS.txt': status.encode()})
    if probs: print('VERIFY FAILED', probs); return 3, dec
    print('hand-off archive:', out_zip, man['file_count'], 'files;', 'certified' if dec['approved'] else 'NOT certified'); return 0, dec

def selftest():
    ok = True
    def check(name, cond): nonlocal ok; ok &= bool(cond); print('PASS' if cond else 'FAIL', 'selftest:', name)
    def mk(t, dart='PASS', tests=None, extra=None):
        t = Path(t); st = t/'idrici-ai-agent-main'; w = t/'nasiyah_workspaces/c12-zip-reader'; st.mkdir(parents=True); (w/'source').mkdir(parents=True)
        (st/'a.txt').write_text('a'); (st/'IDRICI_NASIYAH_PLAN_C10.json').write_text(json.dumps(dict(steps=[dict(order=1, id='x', title='T', files_modify=[], files_create=['new.dart'], depends_on=[], open_questions=[], expected_result='E', priority_reason='P', score=1)])))
        (st/'IDRICI_NASIYAH_INVENTORY_C9.json').write_text(json.dumps(dict(missing_or_incomplete=[dict(id='x', title='T', impact='I')], weaknesses=[])))
        for rel, txt in (extra or {}).items():
            if rel.startswith('idrici-ai-agent-main/'): (t/rel).parent.mkdir(parents=True, exist_ok=True); (t/rel).write_text(txt)
        shutil.copytree(st, w/'source', dirs_exist_ok=True); (w/'source/new.dart').write_text('n')
        lib = w/'source/android_app/lib/nasiyah'; lib.mkdir(parents=True); (lib/'CYCLE_REPORT_C14.md').write_text('r')
        base = cr.tree(st); cur = cr.tree(w/'source'); cur_changed = {k: v for k, v in cur.items() if base.get(k) != v}
        (w/'workspace.json').write_text(json.dumps(dict(id='w', source=dict(label='L'), baseline=base, current=cur)))
        (t/'original').mkdir(); (t/'original/C11.zip').write_bytes(b'z')
        for n in REQUIRED_DOCS[:5]: (t/n).write_text('doc')
        tests = tests or [dict(group='g', name='n', kind='REAL', passed=True, detail=''), dict(group='g', name='m', kind='MODEL', passed=True, detail='')]
        sm = dict(real_passed=sum(r['passed'] for r in tests if r['kind'] == 'REAL'), real_total=sum(r['kind'] == 'REAL' for r in tests),
                  model_passed=sum(r['passed'] for r in tests if r['kind'] == 'MODEL'), model_total=sum(r['kind'] == 'MODEL' for r in tests), dart_tests=dart)
        (t/'C13_RESULTS.json').write_text(json.dumps(dict(summary=sm, results=tests)))
    with tempfile.TemporaryDirectory() as d:
        r = Path(d)/'r'; mk(r); (r/'junk.tmp').write_text('x'); (r/'x/__pycache__').mkdir(parents=True); (r/'x/__pycache__/a.pyc').write_bytes(b'0')
        code, dec = certify(r, Path(d)/'o'); z = Path(d)/'o/C15_CERTIFIED.zip'
        check('all green -> certified package created and verified', code == 0 and z.exists())
        check('temp files excluded, nothing else lost', set(dec['excluded_temp']) == {'junk.tmp', 'x/__pycache__/a.pyc'} and not verify_archive(z, r, dec['_files']) and 'junk.tmp' not in zipfile.ZipFile(z).namelist())
        check('structure preserved (original paths)', 'idrici-ai-agent-main/a.txt' in zipfile.ZipFile(z).namelist() and 'nasiyah_workspaces/c12-zip-reader/source/new.dart' in zipfile.ZipFile(z).namelist())
        check('standalone verify passes', not verify_archive(z))
        bad = Path(d)/'bad.zip'
        with zipfile.ZipFile(z) as zi, zipfile.ZipFile(bad, 'w') as zo:
            for n in zi.namelist(): zo.writestr(n, b'TAMPERED' if n.endswith('a.txt') and 'idrici' in n else zi.read(n))
        check('tampered archive is detected', any('differs' in p for p in verify_archive(bad)))
        trunc = Path(d)/'t.zip'; trunc.write_bytes(z.read_bytes()[:200])
        check('truncated archive is detected', bool(verify_archive(trunc)))
    cases = [('dart tests not run -> refused, no zip', dict(dart='NOT RUN'), {}),
             ('a failed test -> refused', dict(tests=[dict(group='g', name='n', kind='REAL', passed=False, detail='')]), {}),
             ('secret key file -> refused', {}, {'idrici-ai-agent-main/.env': 'A=1'}),
             ('real-looking API key in code -> refused', {}, {'idrici-ai-agent-main/app.py': 'k = "' + 'sk' + '-ant-api03-' + 'Zq8xK2mN7vB4cD9fG1hJ5L' + '"'}),
             ('required record missing -> refused', {}, None)]
    for name, kw, extra in cases:
        with tempfile.TemporaryDirectory() as d:
            r = Path(d)/'r'; mk(r, **kw, extra=extra or {})
            if extra is None: (r/'C13_TEST_REPORT.md').unlink()
            code, dd = certify(r, Path(d)/'o'); want = {'secret': 'secret', 'API': 'secret', 'dart': 'verdict NEEDS_REVIEW', 'failed': 'verdict REJECTED', 'required': 'required record'}
            key = next(v for k, v in want.items() if k in name); check(name + ' [reason: ' + key + ']', code == 2 and not (Path(d)/'o/C15_CERTIFIED.zip').exists() and any(key in x for x in dd['reasons']))
    with tempfile.TemporaryDirectory() as d:
        r = Path(d)/'r'; mk(r, extra={'idrici-ai-agent-main/tests/t.py': 'SECRET = "' + 'sk' + '-test-SECRET-VALUE-110' + '"'})
        code, dec = certify(r, Path(d)/'o'); check('test placeholder key in a test file is allowed but counted', code == 0 and dec['secret_fixture_placeholders'] > 0 and not dec['secret_blocking'])
    with tempfile.TemporaryDirectory() as d:
        r = Path(d)/'r'; mk(r, dart='NOT RUN'); code, dec = handoff(r, Path(d)/'h.zip')
        check('hand-off still works when gate fails but is stamped NOT CERTIFIED', code == 0 and b'NOT CERTIFIED' in zipfile.ZipFile(Path(d)/'h.zip').read('C15_PACKAGE_STATUS.txt'))
    with tempfile.TemporaryDirectory() as d:
        r = Path(d)/'r'; mk(r); a = write_record(r, Path(d)/'a'); write_record(r, Path(d)/'b')
        check('decision record is deterministic', (Path(d)/'a/PACKAGE_C15.md').read_bytes() == (Path(d)/'b/PACKAGE_C15.md').read_bytes())
    sys.exit(0 if ok else 1)

if __name__ == '__main__':
    a = sys.argv[1:]
    if a == ['--selftest']: selftest()
    elif a[0] == 'certify': sys.exit(certify(a[1], a[2])[0])
    elif a[0] == 'handoff': sys.exit(handoff(a[1], a[2])[0])
    elif a[0] == 'record': d = write_record(a[1], a[2]); print('approved:', d['approved']); sys.exit(0)
    elif a[0] == 'verify':
        p = verify_archive(a[1]); print('OK' if not p else p); sys.exit(0 if not p else 3)

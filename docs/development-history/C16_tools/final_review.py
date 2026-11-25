#!/usr/bin/env python3
"""C16 — final review of the development package BEFORE approval. Read-only.
Reviews a delivered archive (C15.zip) by extracting it to a scratch directory and checking that copy.
Reuses (does not duplicate): C14 cycle_report.collect/render (verdict + report), C15 package_workspace
(secret scan, archive verification), the project's own tools/check_dart_static.py, and C13_tests/c13_tests.py.
It never approves anything, never replaces the stable tree, never touches the network or GitHub.

  python3 -I final_review.py review  C15.zip OUT_DIR   # writes REVIEW_C16.md / REVIEW_C16.json (deterministic)
  python3 -I final_review.py show    C15.zip           # prints the decision only
  python3 -I final_review.py --selftest
Decision: READY_FOR_APPROVAL | NEEDS_FIX | REJECTED.   Exit codes: 0 ready, 1 needs fix, 2 rejected, 3 cannot review."""
import hashlib, importlib.util, json, re, shutil, subprocess, sys, tempfile, zipfile
sys.dont_write_bytecode = True
from pathlib import Path

LIB = 'android_app/lib/nasiyah/'
WSREL = 'nasiyah_workspaces/c12-zip-reader'
C11_ZIP_SHA256 = '1e7ddd33e4427c18324bcea4c3018934a35ab18a2c2c43a2885477c4189f8787'   # recorded by C12/C13
REVIEW_FILES = ('REVIEW_C16.md', 'REVIEW_C16.json')
C12_CHANGED = {LIB + 'release_zip_reader.dart', 'android_app/test/nasiyah/release_zip_reader_test.dart'}
LATER_REPORTS = {LIB + n for n in ('CYCLE_REPORT_C14.md', 'CYCLE_REPORT_C14.json', 'PACKAGE_C15.md', 'PACKAGE_C15.json')}
TOP_EXPECTED = {'C12_CHANGES.patch', 'C12_REPORT.md', 'C13_RESULTS.json', 'C13_TEST_REPORT.md', 'C13_tests', 'C14_TEST_LOG.txt',
                'C14_tools', 'C15_PACKAGE_MANIFEST.json', 'C15_PACKAGE_STATUS.txt', 'C15_TEST_LOG.txt', 'C15_tools',
                'idrici-ai-agent-main', 'nasiyah_workspaces', 'original'}
UNINTENDED = re.compile(r'(^|/)(__MACOSX|\.git|node_modules|build|\.dart_tool|\.gradle|\.idea)(/|$)|\.(apk|aab|log|bak|orig|rej|swp|pyc|class)$|(^|/)\.DS_Store$|~$')
def sha(b): return hashlib.sha256(b).hexdigest()
def load_mod(name, path):
    spec = importlib.util.spec_from_file_location(name, path); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m); return m

class Cx:  # collects checks: status in PASS / WARN (open, blocks approval) / FAIL (hard, rejects)
    def __init__(self): self.rows = []
    def add(self, area, name, status, detail=''): self.rows.append(dict(area=area, name=name, status=status, detail=detail))
    def ok(self, area, name, cond, detail='', bad='FAIL'): self.add(area, name, 'PASS' if cond else bad, detail)

def safe_extract(zpath, dest):
    """Check the archive first (CRC, safe unique names), then extract. Returns problems (list)."""
    probs = []
    try: z = zipfile.ZipFile(zpath)
    except Exception as e: return [f'cannot open archive: {e}']
    with z:
        bad = z.testzip()
        if bad: probs.append(f'CRC failure in {bad}')
        names = z.namelist()
        if len(names) != len(set(names)): probs.append('duplicate member names')
        for n in names:
            if n.startswith('/') or '..' in n.split('/') or '\\' in n or re.match(r'^[A-Za-z]:', n): probs.append(f'unsafe member name: {n}')
        if probs: return probs
        for info in z.infolist():
            if info.is_dir(): continue
            t = Path(dest)/info.filename; t.parent.mkdir(parents=True, exist_ok=True); t.write_bytes(z.read(info))
    return probs

def tree(d): return {p.relative_to(d).as_posix(): sha(p.read_bytes()) for p in sorted(Path(d).rglob('*')) if p.is_file() and '__pycache__' not in p.parts}

def c12_state_copy(root, dst):
    """Copy of the delivered tree with the files added after C12 (C14/C15 reports) removed from the workspace and
    from workspace.json 'current': the state the stored C13 results describe. Used to re-run C13 honestly."""
    shutil.copytree(root, dst, ignore=shutil.ignore_patterns('__pycache__'))
    w = Path(dst)/WSREL; m = json.loads((w/'workspace.json').read_text())
    for rel in LATER_REPORTS | {LIB + n for n in REVIEW_FILES}:
        (w/'source'/rel).unlink(missing_ok=True); m['current'].pop(rel, None)
    (w/'workspace.json').write_text(json.dumps(m, indent=2))

def review(zpath, scratch, rerun=True):
    cx = Cx(); scratch = Path(scratch); root = scratch/'x'; root.mkdir(parents=True)
    zpath = Path(zpath)
    # ---------- 1. ZIP integrity + completeness
    probs = safe_extract(zpath, root)
    cx.ok('zip', 'archive opens, CRC valid, member names safe and unique', not probs, '; '.join(probs[:5]))
    if probs: return finish(cx, None, None)
    files = tree(root)
    man_p = root/'C15_PACKAGE_MANIFEST.json'
    if man_p.is_file():
        man = json.loads(man_p.read_text()); mf = man['files']
        miss = sorted(set(mf) - set(files)); extra = sorted(set(files) - set(mf) - {'C15_PACKAGE_MANIFEST.json'})
        diff = sorted(k for k in mf if k in files and mf[k] != files[k])
        cx.ok('zip', 'embedded C15 manifest: every member present with matching SHA-256, no extra members',
              not (miss or extra or diff) and man['file_count'] == len(mf), f"{len(mf)} files; missing={miss[:3]} extra={extra[:3]} differ={diff[:3]}")
    else: cx.add('zip', 'embedded C15 manifest present', 'FAIL', 'C15_PACKAGE_MANIFEST.json missing')
    top = {n.split('/')[0] for n in files}
    cx.ok('complete', 'top-level layout is exactly the expected C12..C15 + project set', top == TOP_EXPECTED,
          f"unexpected={sorted(top - TOP_EXPECTED)} missing={sorted(TOP_EXPECTED - top)}")
    stable, wsd = root/'idrici-ai-agent-main', root/WSREL
    ws = json.loads((wsd/'workspace.json').read_text())
    base, cur = ws['baseline'], ws['current']
    live_stable = tree(stable); live_ws = tree(wsd/'source')
    lost = sorted(k for k in cur if k not in live_ws); lost_b = sorted(k for k in base if k not in live_stable)
    cx.ok('complete', 'every file recorded in workspace.json (current) and baseline exists', not (lost or lost_b),
          f'{len(cur)} workspace files, {len(base)} stable files; lost={(lost + lost_b)[:3]}')
    cx.ok('complete', 'project essentials present (pubspec.yaml, nasiyah_workspace.dart, release_zip_reader.dart + its test, patch, reports)',
          all((root/p).is_file() for p in ('idrici-ai-agent-main/android_app/pubspec.yaml', 'idrici-ai-agent-main/' + LIB + 'nasiyah_workspace.dart',
              WSREL + '/source/' + LIB + 'release_zip_reader.dart', WSREL + '/source/android_app/test/nasiyah/release_zip_reader_test.dart',
              'C12_CHANGES.patch', 'C12_REPORT.md', 'C13_RESULTS.json', 'C13_TEST_REPORT.md', 'C14_TEST_LOG.txt', 'C15_TEST_LOG.txt')))
    # ---------- 2. match with the original (C11.zip)
    oz = root/'original/C11.zip'
    cx.ok('original', 'original/C11.zip is the delivered original (SHA-256 recorded by C12/C13)', oz.is_file() and sha(oz.read_bytes()) == C11_ZIP_SHA256)
    otree = {}
    if oz.is_file():
        with zipfile.ZipFile(oz) as z:
            otree = {n.split('/', 1)[1]: sha(z.read(n)) for n in z.namelist() if not n.endswith('/')}
    cx.ok('original', 'stable tree == original C11.zip, file set and SHA-256', live_stable == otree, f'{len(live_stable)} vs {len(otree)} files')
    fp = sha(''.join(f'{k}\0{live_stable[k]}\n' for k in sorted(live_stable)).encode())
    cx.ok('original', 'recorded source fingerprint matches the stable tree', fp == ws['source']['fingerprint'])
    # ---------- 3. stable unchanged / workspace scope
    cx.ok('stable', 'stable tree == recorded baseline (the stable version was not changed)', live_stable == base)
    cx.ok('stable', 'workspace files == recorded current hashes', live_ws == cur)
    changed = sorted(k for k in set(base) | set(live_ws) if base.get(k) != live_ws.get(k))
    allowed = C12_CHANGED | LATER_REPORTS
    cx.ok('stable', 'workspace differs from the stable tree only by the 2 C12 files + the C14/C15 report files, all added',
          set(changed) == allowed and all(k not in base for k in changed), f'changed={changed}')
    cx.ok('stable', 'nothing outside android_app/lib/nasiyah/ and android_app/test/nasiyah/ was added or modified',
          all(k.startswith((LIB, 'android_app/test/nasiyah/')) for k in changed))
    cx.ok('stable', 'pubspec.yaml and backup_zip.dart (StoredZipReader) untouched in the workspace',
          all(live_ws.get(k) == live_stable.get(k) for k in ('android_app/pubspec.yaml', 'android_app/lib/backup/backup_zip.dart')))
    # ---------- 4. C13 results
    c13 = json.loads((root/'C13_RESULTS.json').read_text()); S = c13['summary']; R = c13['results']
    by = lambda k: [r for r in R if r['kind'] == k]
    cx.ok('c13', 'stored C13 summary is consistent with its own result list',
          S['real_total'] == len(by('REAL')) and S['model_total'] == len(by('MODEL')) and S['real_passed'] == sum(r['passed'] for r in by('REAL'))
          and S['model_passed'] == sum(r['passed'] for r in by('MODEL')))
    cx.ok('c13', f"stored C13: REAL {S['real_passed']}/{S['real_total']}, MODEL {S['model_passed']}/{S['model_total']} all passed",
          S['real_passed'] == S['real_total'] and S['model_passed'] == S['model_total'])
    notrun = by('NOT-RUN')
    cx.add('c13', 'real Dart tests (flutter test test/nasiyah/release_zip_reader_test.dart) executed and passed',
           'PASS' if (not notrun and S.get('dart_tests') == 'PASS') else 'WARN',
           'NOT RUN — no Dart/Flutter SDK was available in C12–C15; the Dart code has never been compiled or tested' if notrun or S.get('dart_tests') != 'PASS' else '')
    out13 = scratch/'c13_rerun.json'; cs = scratch/'c12state'
    if rerun:
        c12_state_copy(root, cs)
        rr = subprocess.run([sys.executable, '-I', str(root/'C13_tests/c13_tests.py'), str(cs), str(cs/'original/C11.zip'), str(out13)], capture_output=True, text=True)
    if not rerun: pass  # fast mode: used only by the selftest's mutation cases, never for the real review
    elif out13.is_file():
        new = json.loads(out13.read_text())['results']
        key = lambda L: sorted((r['group'], r['name'], r['kind'], r['passed']) for r in L)
        cx.ok('c13', 'C13 re-executed now on the C12-state of this package reproduces the stored results exactly (all 42 entries)', key(new) == key(R),
              f"re-run: {sum(r['passed'] for r in new if r['kind'] == 'REAL')}/{sum(r['kind'] == 'REAL' for r in new)} REAL, "
              f"{sum(r['passed'] for r in new if r['kind'] == 'MODEL')}/{sum(r['kind'] == 'MODEL' for r in new)} MODEL")
    else: cx.add('c13', 'C13 re-execution', 'FAIL', (rr.stderr or rr.stdout)[-200:])
    ds = subprocess.run([sys.executable, '-I', str(stable/'tools/check_dart_static.py')], capture_output=True, text=True, cwd=wsd/'source')
    m = re.search(r'checked (\d+) Dart files; (\d+) problem', ds.stdout)
    cx.ok('c13', 'static Dart check on the workspace source (NOT a compiler): 0 problems', bool(m) and m.group(2) == '0', m.group(0) if m else ds.stdout[-120:])
    # ---------- 5. C14 report
    cr = load_mod('cycle_report', root/'C14_tools/cycle_report.py')
    d = cr.collect(root); fresh = cr.render(d)
    cx.add('c14', f"live C14 verdict on this package: {d['verdict']}", {'SAFE': 'PASS', 'NEEDS_REVIEW': 'WARN'}.get(d['verdict'], 'FAIL'), '; '.join(d['verdict_reasons']))
    stored_md = (wsd/'source'/LIB/'CYCLE_REPORT_C14.md').read_text(encoding='utf-8'); stored_js = json.loads((wsd/'source'/LIB/'CYCLE_REPORT_C14.json').read_text(encoding='utf-8'))
    cx.ok('c14', 'stored CYCLE_REPORT_C14.md == freshly generated report (deterministic, not stale)', stored_md == fresh)
    cx.ok('c14', 'stored CYCLE_REPORT_C14.json verdict/summary agree with C13_RESULTS.json and the live verdict',
          stored_js.get('verdict') == d['verdict'] and stored_js.get('c13_summary') == S, f"stored verdict {stored_js.get('verdict')}")
    rec = json.loads((wsd/'source'/LIB/'PACKAGE_C15.json').read_text(encoding='utf-8'))
    cx.ok('c14', 'C15 decision record is consistent: it refused certification for the same reason (no approval package exists)',
          rec.get('approved') is False and rec.get('verdict') == d['verdict'] and 'C15_CERTIFIED.zip' not in files and
          b'NOT CERTIFIED' in (root/'C15_PACKAGE_STATUS.txt').read_bytes())
    # ---------- 6. secrets and unintended files
    pw = load_mod('package_workspace', root/'C15_tools/package_workspace.py')
    keep, temp = pw.list_files(root)
    block, allowed_fx = pw.scan_secrets(root, keep)
    cx.ok('secrets', 'no secret-like file names and no real-looking keys/tokens/private keys in any file', not block,
          '; '.join(f'{r} ({w})' for r, w in block[:5]))
    outside = sorted({r for r, _ in allowed_fx if not pw.FIXTURE_PATH.search(r)})
    cx.add('secrets', f'{len(allowed_fx)} placeholder-looking values, all inside test/check files (heuristic scan, reviewed by pattern, not by reading each)',
           'PASS' if not outside else 'FAIL', f'outside fixtures: {outside[:3]}')
    def original_member(k):  # part of the original C11 project (stable tree or its workspace copy)
        for pre in ('idrici-ai-agent-main/', WSREL + '/source/'):
            if k.startswith(pre) and k[len(pre):] in otree: return True
        return False
    odd = [k for k in files if UNINTENDED.search(k)]; new_odd = [k for k in odd if not original_member(k)]
    cx.ok('unintended', 'no temp/cache files, build outputs, VCS dirs, editor leftovers or APK/AAB/log files that are NOT part of the original C11 project',
          not temp and not new_odd, str(temp[:3] + new_odd[:3]))
    pre_existing = sorted(k for k in odd if original_member(k) and k.startswith('idrici-ai-agent-main/'))
    if pre_existing: cx.add('unintended', f'{len(pre_existing)} log file(s) already exist in the original C11 project (docs), not introduced by C12–C16; scanned for secrets like every file', 'PASS', ', '.join(pre_existing))
    syml = [p.as_posix() for p in root.rglob('*') if p.is_symlink()]
    cx.ok('unintended', 'no symbolic links', not syml)
    cx.ok('unintended', 'every workspace file is either in the stable tree or a recorded addition (no stray files)', set(live_ws) <= set(cur) | set(base))
    return finish(cx, d, S)

def finish(cx, d, S):
    fails = [r for r in cx.rows if r['status'] == 'FAIL']; warns = [r for r in cx.rows if r['status'] == 'WARN']
    if fails: decision = 'REJECTED'
    elif warns: decision = 'NEEDS_FIX'
    else: decision = 'READY_FOR_APPROVAL'
    actions = []
    if decision == 'NEEDS_FIX':
        actions = ['شغّل على جهاز فيه Flutter: `cd android_app && flutter test test/nasiyah/release_zip_reader_test.dart` بعد نسخ ملفَي release_zip_reader*.dart من نسخة العمل (النسخة المستقرة لا تحويهما عمداً).',
                   'شغّل `flutter analyze` — احتمال خطأ ترجمة غير مستبعد لأن الكود لم يُترجم قط.',
                   'إن فشل اختبار فأصلحه في نسخة العمل فقط ثم أعد المراجعة (C16 تُعاد تلقائياً من الأداة).',
                   'عند نجاح الاختبارات الـ14 سجّل نتيجتها في C13_RESULTS.json (dart_tests = PASS) وأعد توليد التقرير والمراجعة؛ لن يتحول الحكم إلى «جاهزة للموافقة» قبل ذلك.']
    return dict(decision=decision, fails=fails, warns=warns, checks=cx.rows, actions=actions,
                c13_summary=S, c14_verdict=d['verdict'] if d else None, c13_notes=d['notes'] if d else [])

DEC_AR = {'READY_FOR_APPROVAL': 'جاهزة للموافقة', 'NEEDS_FIX': 'تحتاج إصلاحاً', 'REJECTED': 'مرفوضة'}
AREA_AR = dict(zip=('1. سلامة ZIP', ''), complete=('2. اكتمال الملفات', ''), original=('3. التوافق مع النسخة الأصلية (C11)', ''), stable=('4. النسخة المستقرة لم تتغير', ''),
               c13=('5. اختبارات C13', ''), c14=('6. تقرير C14', ''), secrets=('7. الأسرار', ''), unintended=('8. ملفات غير مقصودة', ''))
def render(r):
    L = []; a = L.append
    a('# C16 — المراجعة النهائية لحزمة التطوير قبل الاعتماد'); a('')
    a(f"## القرار: **{DEC_AR[r['decision']]}** (`{r['decision']}`)"); a('')
    if r['decision'] == 'READY_FOR_APPROVAL': a('- اجتازت كل الفحوص بما فيها الاختبارات الفعلية. **الاعتماد بيد المستخدم وحده.**')
    for x in r['fails']: a(f"- ✘ {x['name']} — {x['detail']}")
    for x in r['warns']: a(f"- ⚠ {x['name']} — {x['detail']}")
    a(''); a('> هذه المراجعة قراءة فقط: لا تعتمد النسخة ولا تستبدل المستقرة ولا ترفع شيئاً إلى GitHub. قرار الاعتماد النهائي للمستخدم.')
    if r['actions']:
        a(''); a('## ما المطلوب قبل الاعتماد')
        for i, t in enumerate(r['actions'], 1): a(f'{i}. {t}')
    S = r['c13_summary']
    if S:
        a(''); a('## أساس القرار')
        a(f"- حكم C14 الحيّ: `{r['c14_verdict']}`؛ C13: REAL {S['real_passed']}/{S['real_total']}، MODEL {S['model_passed']}/{S['model_total']}، اختبارات Dart: **{S['dart_tests']}**")
    for area, (title, _) in AREA_AR.items():
        rows = [c for c in r['checks'] if c['area'] == area]
        if not rows: continue
        a(''); a(f'## {title}')
        for c in rows:
            mark = {'PASS': '✔', 'WARN': '⚠', 'FAIL': '✘'}[c['status']]
            a(f"- {mark} {c['name']}" + (f" — {c['detail']}" if c['detail'] and c['status'] != 'PASS' or (c['detail'] and area in ('original', 'stable', 'secrets')) else ''))
    if r['c13_notes']:
        a(''); a('## ملاحظات C13 ما زالت مفتوحة (من التقرير)')
        for n in r['c13_notes']: a(f'- {n}')
    a(''); a('## حدود هذه المراجعة (بصراحة)')
    a('- فحص الأسرار إرشادي بالأنماط وليس قراءة بشرية لكل سطر؛ لا يثبت غياب كل سر ممكن.')
    a('- «نجاح» C13 يعني ملفات حقيقية + نموذج Python للمنطق، وليس تنفيذ كود Dart. الصحة الفعلية لـ`release_zip_reader.dart` غير مثبتة.')
    a('- الفحص الساكن لـDart ليس مترجماً.')
    a('- بعد إضافة C16 ستُظهر أداة C14 ملفَّي REVIEW_C16 ضمن «الملفات المتغيّرة» (تجميلي؛ لم تُعدَّل أدوات/سجلات C14 وC15).')
    return '\n'.join(L) + '\n'

def public(r): return dict(decision=r['decision'], c14_verdict=r['c14_verdict'], c13_summary=r['c13_summary'], actions=r['actions'], checks=r['checks'],
                           counts={s: sum(c['status'] == s for c in r['checks']) for s in ('PASS', 'WARN', 'FAIL')})
def run(zpath, rerun=True):
    with tempfile.TemporaryDirectory() as t: return review(zpath, t, rerun)
def write(r, out):
    out = Path(out); out.mkdir(parents=True, exist_ok=True)
    (out/'REVIEW_C16.md').write_text(render(r), encoding='utf-8')
    (out/'REVIEW_C16.json').write_text(json.dumps(public(r), ensure_ascii=False, indent=1, sort_keys=True), encoding='utf-8')
CODE = {'READY_FOR_APPROVAL': 0, 'NEEDS_FIX': 1, 'REJECTED': 2}

def selftest(c15zip):
    ok = True
    def check(n, c): nonlocal ok; ok &= bool(c); print('PASS' if c else 'FAIL', 'selftest:', n)
    base = run(c15zip, rerun=False)
    check('real C15.zip -> NEEDS_FIX (only the unrun Dart tests block; no hard failure)', base['decision'] == 'NEEDS_FIX' and not base['fails'] and len(base['warns']) == 2)
    check('output is deterministic (two runs identical, fast mode)', render(base) == render(run(c15zip, rerun=False)))
    def mutated(name, fn, want, extra_ok=None):
        with tempfile.TemporaryDirectory() as t:
            t = Path(t); src = t/'src'; src.mkdir(); safe_extract(c15zip, src); fn(src)
            z = t/'m.zip'
            with zipfile.ZipFile(z, 'w', zipfile.ZIP_DEFLATED) as zo:
                for p in sorted(src.rglob('*')):
                    if p.is_file(): zo.write(p, p.relative_to(src).as_posix())
            r = run(z, rerun=False); check(f'{name} -> {want}', r['decision'] == want)
            return r
    mutated('pristine rebuild of the same files (re-zipped)', lambda s: None, 'NEEDS_FIX')
    mutated('stable file modified', lambda s: (s/'idrici-ai-agent-main/README.md').write_text('x'), 'REJECTED')
    mutated('workspace file tampered', lambda s: (s/WSREL/'source'/LIB/'release_zip_reader.dart').write_text('// x'), 'REJECTED')
    mutated('a real secret added', lambda s: (s/'idrici-ai-agent-main/android_app/lib/leak.dart').write_text('const k = "' + 'sk' + '-ant-api03-' + 'Zq8xK2mN7vB4cD9fG1hJ5L' + '";'), 'REJECTED')
    mutated('.env file added', lambda s: (s/'idrici-ai-agent-main/.env').write_text('A=1'), 'REJECTED')
    mutated('stray temp file added', lambda s: (s/'idrici-ai-agent-main/junk.pyc').write_bytes(b'0'), 'REJECTED')
    mutated('required file missing (patch)', lambda s: (s/'C12_CHANGES.patch').unlink(), 'REJECTED')
    def failed_c13(s):
        p = s/'C13_RESULTS.json'; d = json.loads(p.read_text()); d['results'][0]['passed'] = False; p.write_text(json.dumps(d))
    mutated('C13 result altered to a failure', failed_c13, 'REJECTED')
    def dart_pass(s):  # claiming Dart passed without evidence must not silently make it READY: records disagree -> still blocked
        p = s/'C13_RESULTS.json'; d = json.loads(p.read_text()); d['summary']['dart_tests'] = 'PASS'; d['results'] = [r for r in d['results'] if r['kind'] != 'NOT-RUN']; p.write_text(json.dumps(d))
    r = mutated('C13 edited to claim Dart PASS (records now disagree with C14 report/re-run)', dart_pass, 'REJECTED')
    with tempfile.TemporaryDirectory() as t:
        bad = Path(t)/'bad.zip'; bad.write_bytes(Path(c15zip).read_bytes()[:5000])
        check('truncated archive -> REJECTED', run(bad, rerun=False)['decision'] == 'REJECTED')
        z2 = Path(t)/'ok.zip'; shutil.copy(c15zip, z2); b = bytearray(z2.read_bytes()); b[len(b)//2] ^= 0xFF; z2.write_bytes(b)
        try: rr = run(z2, rerun=False); check('bit-flipped archive -> REJECTED', rr['decision'] == 'REJECTED')
        except Exception as e: check('bit-flipped archive -> detected (exception)', True)
    sys.exit(0 if ok else 1)

if __name__ == '__main__':
    a = sys.argv[1:]
    if a[:1] == ['--selftest']: selftest(a[1])
    elif a[0] in ('review', 'show'):
        try: r = run(a[1])
        except Exception as e: print('cannot review:', e); sys.exit(3)
        if a[0] == 'review': write(r, a[2])
        print('decision:', r['decision'], f"({sum(c['status']=='PASS' for c in r['checks'])} pass, {len(r['warns'])} warn, {len(r['fails'])} fail)")
        sys.exit(CODE[r['decision']])

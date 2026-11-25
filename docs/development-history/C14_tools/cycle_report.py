#!/usr/bin/env python3
"""C14 — automatic development-cycle report. Reads ONLY saved records (workspace.json, the C10 plan,
the C9 inventory, C13_RESULTS.json, C13_TEST_REPORT.md) and re-verifies the stable tree live.
Invents nothing: every number and file name comes from those records. Writes nothing but the report.
Usage:  python3 -I cycle_report.py ROOT OUT_DIR          # writes CYCLE_REPORT_C14.md/.json
        python3 -I cycle_report.py --selftest"""
import hashlib, json, re, sys, tempfile, shutil
from pathlib import Path
LIB = 'android_app/lib/nasiyah/'
def sha(p): return hashlib.sha256(Path(p).read_bytes()).hexdigest()
def tree(d): return {p.relative_to(d).as_posix(): sha(p) for p in sorted(Path(d).rglob('*')) if p.is_file() and '__pycache__' not in p.parts}
class Missing(Exception): pass
def load(p):
    p = Path(p)
    if not p.is_file(): raise Missing(f'required record is missing: {p.name}')
    return json.loads(p.read_text(encoding='utf-8'))

def collect(root):
    root = Path(root); stable = root/'idrici-ai-agent-main'; wsd = root/'nasiyah_workspaces/c12-zip-reader'
    ws = load(wsd/'workspace.json'); plan = load(stable/'IDRICI_NASIYAH_PLAN_C10.json'); inv = load(stable/'IDRICI_NASIYAH_INVENTORY_C9.json')
    c13 = load(root/'C13_RESULTS.json')
    notes_src = root/'C13_TEST_REPORT.md'
    notes = []
    if notes_src.is_file():
        txt = notes_src.read_text(encoding='utf-8'); m = re.search(r'## ملاحظات لـ C14[^\n]*\n(.*)', txt, re.S)
        notes = [l.strip() for l in (m.group(1) if m else '').splitlines() if re.match(r'\d+\.', l.strip())]
    base, cur = ws['baseline'], ws['current']
    changed = [dict(path=k, change='added' if k not in base else ('removed' if k not in cur else 'modified'))
               for k in sorted(set(base) | set(cur)) if base.get(k) != cur.get(k)]
    # the report files this cycle adds to the workspace are listed separately, not as C12's work
    c12_files = [c for c in changed if not c['path'].endswith(('CYCLE_REPORT_C14.md', 'CYCLE_REPORT_C14.json', 'PACKAGE_C15.md', 'PACKAGE_C15.json'))]
    cycle_files = [c for c in changed if c not in c12_files]
    created = {c['path'] for c in c12_files if c['change'] == 'added'}
    step = next((s for s in plan['steps'] if created & set(s['files_create'])), None)
    # live integrity checks
    live_stable = tree(stable); live_ws = tree(wsd/'source') if (wsd/'source').is_dir() else {}
    checks = dict(
        stable_equals_baseline=live_stable == base,
        workspace_equals_recorded_current=live_ws == cur,
        original_zip_present=(root/'original/C11.zip').is_file(),
        patch_present=(root/'C12_CHANGES.patch').is_file())
    # why earlier steps were skipped (derived from the plan, not asserted)
    skipped = []
    if step:
        for s in plan['steps']:
            if s['order'] >= step['order']: break
            out = [f for f in s['files_modify'] + s['files_create'] if not f.startswith(LIB)]
            skipped.append(dict(order=s['order'], id=s['id'], files_outside_nasiyah=out,
                                depends_on=s['depends_on'], open_questions=len(s['open_questions'])))
    inv_item = None
    if step:
        for k in ('missing_or_incomplete', 'weaknesses'):
            for f in inv.get(k, []):
                if f['id'] == step['id']: inv_item = f
    res = c13['results']; summ = c13['summary']
    by_kind = {}
    for r in res: by_kind.setdefault(r['kind'], []).append(r)
    failed = [r for r in res if not r['passed'] and r['kind'] != 'NOT-RUN']
    notrun = [r for r in res if r['kind'] == 'NOT-RUN']
    # consistency between the summary and the per-test list
    consistent = all(summ[f'{k.lower()}_total'] == len(by_kind.get(k, [])) and
                     summ[f'{k.lower()}_passed'] == sum(r['passed'] for r in by_kind.get(k, [])) for k in ('REAL', 'MODEL'))
    # verdict rules (fail closed)
    reasons = []
    if not checks['stable_equals_baseline']: verdict, reasons = 'REJECTED', ['stable tree differs from the recorded baseline']
    elif not checks['workspace_equals_recorded_current']: verdict, reasons = 'REJECTED', ['workspace files do not match workspace.json']
    elif failed: verdict, reasons = 'REJECTED', [f"failed test: {r['group']}: {r['name']}" for r in failed]
    elif not consistent: verdict, reasons = 'NEEDS_REVIEW', ['C13 summary does not match its own result list']
    elif notrun or summ.get('dart_tests') != 'PASS': verdict, reasons = 'NEEDS_REVIEW', ['the real Dart tests were not run: ' + '; '.join(r['name'] for r in notrun)]
    else: verdict, reasons = 'SAFE', ['all recorded tests were executed and passed']
    return dict(step=step, inventory=inv_item, c12_files=c12_files, cycle_files=cycle_files, skipped=skipped, checks=checks,
                c13_summary=summ, c13_consistent=consistent, tests=res, failed=failed, notrun=notrun, notes=notes,
                verdict=verdict, verdict_reasons=reasons, workspace_id=ws['id'], source_label=ws['source']['label'])

VERDICT_AR = {'SAFE': 'آمن', 'REJECTED': 'مرفوض', 'NEEDS_REVIEW': 'يحتاج مراجعة'}
def render(d):
    L = []; a = L.append; s = d['step']
    a('# تقرير دورة التطوير الحالية (C12 ← C13 ← C14)'); a('')
    a(f"> يُولَّد آلياً من سجلات محفوظة فقط. نسخة العمل: `{d['workspace_id']}` — المصدر: {d['source_label']}"); a('')
    a(f"## الحكم: **{VERDICT_AR[d['verdict']]}** (`{d['verdict']}`)")
    for r in d['verdict_reasons']: a(f'- {r}')
    a(''); a('## 1. ماذا أضاف C12؟')
    if s:
        a(f"الخطوة {s['order']} من خطة C10: `{s['id']}` — {s['title']}."); a(f"- النتيجة المتوقعة: {s['expected_result']}")
        a('- الملفات المنشأة المخطط لها: ' + ', '.join(f'`{f}`' for f in s['files_create']))
    else: a('لم تُطابَق الملفات المتغيّرة مع أي خطوة في الخطة.')
    a(''); a('## 2. فائدة الإضافة')
    if d['inventory']: a(f"- الثغرة في جرد C9: {d['inventory']['title']} — الأثر: {d['inventory']['impact']}")
    if s: a(f"- {s['priority_reason']}")
    a(''); a('## 3. لماذا اختيرت؟')
    if s:
        a(f"- ترتيبها {s['order']} بدرجة {s['score']}؛ تبعياتها: {s['depends_on'] or 'لا شيء'}؛ أسئلتها المفتوحة: {len(s['open_questions'])}.")
        for k in d['skipped']:
            why = []
            if k['files_outside_nasiyah']: why.append('ملفات خارج `android_app/lib/nasiyah/`: ' + ', '.join(f'`{f}`' for f in k['files_outside_nasiyah']))
            if k['open_questions']: why.append(f"{k['open_questions']} سؤال مفتوح")
            a(f"- تُجُوّزت الخطوة {k['order']} `{k['id']}`: " + ('؛ '.join(why) or 'لا سبب مسجَّل'))
    a(''); a('## 4. الملفات التي تغيّرت')
    for c in d['c12_files']: a(f"- `{c['path']}` — {c['change']}")
    a(f"- النسخة المستقرة: {'لم تتغير' if d['checks']['stable_equals_baseline'] else '**تغيّرت**'} (مقارنة حيّة بالبصمات المسجّلة)")
    if d['cycle_files']: a('- ملفات هذه الدورة (التقرير نفسه، ليست من C12): ' + ', '.join(f"`{c['path']}`" for c in d['cycle_files']))
    a(''); a('## 5. اختبارات C13 ونتائجها الفعلية'); S = d['c13_summary']
    a('| النوع | نجح | الإجمالي | المعنى |'); a('|---|---|---|---|')
    a(f"| REAL | {S['real_passed']} | {S['real_total']} | نُفِّذ على الملفات الفعلية |")
    a(f"| MODEL | {S['model_passed']} | {S['model_total']} | محاكاة Python للمنطق، ليست كود Dart |")
    a(f"| Dart tests | — | — | **{S['dart_tests']}** |"); a('')
    a(f"اتساق ملخص C13 مع قائمة نتائجه: {'نعم' if d['c13_consistent'] else '**لا**'}"); a('')
    for kind in ('REAL', 'MODEL', 'NOT-RUN'):
        rows = [r for r in d['tests'] if r['kind'] == kind]
        if not rows: continue
        a(f'### {kind}')
        for r in rows: a(f"- {'✔' if r['passed'] else ('✘' if kind != 'NOT-RUN' else '⏸ لم يُشغَّل')} {r['group']}: {r['name']}" + (f" — {r['detail']}" if r['kind'] != 'MODEL' and r['detail'] else ''))
    a(''); a('## 6. الأخطاء والنقائص المتبقية')
    if d['failed']: [a(f"- فشل: {r['group']}: {r['name']}") for r in d['failed']]
    for r in d['notrun']: a(f"- لم يُشغَّل: {r['name']} — {r['detail']}")
    for n in d['notes']: a(f'- (ملاحظة C13) {n}')
    if not (d['failed'] or d['notrun'] or d['notes']): a('- لا شيء مسجَّل.')
    a(''); a('## 7. التحقق الحيّ وقت توليد التقرير')
    for k, v in d['checks'].items(): a(f"- {k}: {'نعم' if v else '**لا**'}")
    return '\n'.join(L) + '\n'

def write(root, out):
    d = collect(root); out = Path(out); out.mkdir(parents=True, exist_ok=True)
    (out/'CYCLE_REPORT_C14.md').write_text(render(d), encoding='utf-8')
    (out/'CYCLE_REPORT_C14.json').write_text(json.dumps(d, ensure_ascii=False, indent=1, sort_keys=True), encoding='utf-8')
    return d

def selftest():
    # synthetic mini-roots: the verdict must follow the records, and bad input must fail closed
    def mk(t, tests, dart='NOT RUN', change_stable=False):
        t = Path(t); st = t/'idrici-ai-agent-main'; w = t/'nasiyah_workspaces/c12-zip-reader'; (st).mkdir(parents=True); (w/'source').mkdir(parents=True)
        (st/'a.txt').write_text('a')
        (st/'IDRICI_NASIYAH_PLAN_C10.json').write_text(json.dumps(dict(steps=[dict(order=1, id='x', title='T', files_modify=[], files_create=['new.dart'], depends_on=[], open_questions=[], expected_result='E', priority_reason='P', score=1)])))
        (st/'IDRICI_NASIYAH_INVENTORY_C9.json').write_text(json.dumps(dict(missing_or_incomplete=[dict(id='x', title='T', impact='I')], weaknesses=[])))
        shutil.copytree(st, w/'source', dirs_exist_ok=True); (w/'source'/'new.dart').write_text('n')
        base = tree(st); cur = dict(base, **{'new.dart': sha(w/'source/new.dart')})
        (w/'workspace.json').write_text(json.dumps(dict(id='w', source=dict(label='L'), baseline=base, current=cur)))
        (t/'original').mkdir(); (t/'original/C11.zip').write_bytes(b'z'); (t/'C12_CHANGES.patch').write_text('p')
        if change_stable: (st/'a.txt').write_text('CHANGED')
        sm = dict(real_passed=sum(r['passed'] for r in tests if r['kind'] == 'REAL'), real_total=sum(r['kind'] == 'REAL' for r in tests),
                  model_passed=sum(r['passed'] for r in tests if r['kind'] == 'MODEL'), model_total=sum(r['kind'] == 'MODEL' for r in tests), dart_tests=dart)
        (t/'C13_RESULTS.json').write_text(json.dumps(dict(summary=sm, results=tests)))
    T = lambda k, ok: dict(group='g', name=f'{k}-{ok}', kind=k, passed=ok, detail='')
    cases = [('all real+model pass, dart not run', [T('REAL', True), T('MODEL', True), dict(group='dart', name='flutter test', kind='NOT-RUN', passed=False, detail='no sdk')], 'NOT RUN', False, 'NEEDS_REVIEW'),
             ('a real test failed', [T('REAL', False), T('MODEL', True)], 'NOT RUN', False, 'REJECTED'),
             ('stable changed', [T('REAL', True)], 'NOT RUN', True, 'REJECTED'),
             ('everything executed and passed', [T('REAL', True), T('MODEL', True)], 'PASS', False, 'SAFE')]
    ok = True
    for name, tests, dart, chg, want in cases:
        with tempfile.TemporaryDirectory() as t:
            mk(t, tests, dart, chg); got = collect(t)['verdict']; good = got == want; ok &= good; print('PASS' if good else 'FAIL', 'selftest:', name, '->', got)
    with tempfile.TemporaryDirectory() as t:
        mk(t, [T('REAL', True)]); (Path(t)/'C13_RESULTS.json').unlink()
        try: collect(t); good = False
        except Missing: good = True
        ok &= good; print('PASS' if good else 'FAIL', 'selftest: missing C13 results fails closed')
    with tempfile.TemporaryDirectory() as t:
        mk(t, [T('REAL', True)]); d = Path(t)/'o'; write(t, d); a = (d/'CYCLE_REPORT_C14.md').read_bytes(); write(t, d)
        good = a == (d/'CYCLE_REPORT_C14.md').read_bytes(); ok &= good; print('PASS' if good else 'FAIL', 'selftest: output is deterministic')
    sys.exit(0 if ok else 1)

if __name__ == '__main__':
    if sys.argv[1:] == ['--selftest']: selftest()
    d = write(sys.argv[1], sys.argv[2]); print('verdict:', d['verdict'])

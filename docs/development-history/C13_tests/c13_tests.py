#!/usr/bin/env python3
"""C13 — runnable checks of the C12 change. Dart tests CANNOT run here (no SDK); results are
labelled by kind: REAL (executed on the actual files) or MODEL (Python port of the Dart logic,
NOT the Dart code). Usage: python3 -I c13_tests.py <C12_ROOT> <ORIGINAL_C11_ZIP> <OUT_JSON>"""
import hashlib, io, json, re, shutil, struct, subprocess, sys, tempfile, zipfile, zlib
from pathlib import Path
ROOT, ORIG, OUT = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
STABLE = ROOT/'idrici-ai-agent-main'; WS = ROOT/'nasiyah_workspaces/c12-zip-reader'; PATCH = ROOT/'C12_CHANGES.patch'
R = []
def rec(group, name, kind, ok, detail=''):
    R.append(dict(group=group, name=name, kind=kind, passed=bool(ok), detail=detail))
    print(('PASS' if ok else 'FAIL'), f'[{kind}] {group}: {name}', detail)
def tree(d): return {p.relative_to(d).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(Path(d).rglob('*')) if p.is_file() and '__pycache__' not in p.parts}
def sh(*a, cwd=None, inp=None): return subprocess.run(a, cwd=cwd, input=inp, capture_output=True, text=True)

# ---------- A. stable untouched
oz = zipfile.ZipFile(ORIG); otree = {n.split('/',1)[1]: hashlib.sha256(oz.read(n)).hexdigest() for n in oz.namelist() if not n.endswith('/')}
st = tree(STABLE)
rec('stable','stable tree == original C11.zip (file set + SHA-256)','REAL', st==otree, f'{len(st)} files')
m = json.load(open(WS/'workspace.json'))
rec('stable','stable tree == workspace baseline','REAL', st==m['baseline'])
rec('stable','recorded source fingerprint matches stable','REAL', hashlib.sha256(''.join(f'{k}\0{st[k]}\n' for k in sorted(st)).encode()).hexdigest()==m['source']['fingerprint'])
rec('stable','original/C11.zip in C12 is the delivered original (sha256)','REAL', hashlib.sha256((ROOT/'original/C11.zip').read_bytes()).hexdigest()=='1e7ddd33e4427c18324bcea4c3018934a35ab18a2c2c43a2885477c4189f8787')
# ---------- B. workspace integrity + scope
ws = tree(WS/'source')
rec('workspace','workspace files == recorded current hashes','REAL', ws==m['current'])
ch = sorted(k for k in set(m['baseline'])|set(ws) if m['baseline'].get(k)!=ws.get(k))
exp = ['android_app/lib/nasiyah/release_zip_reader.dart','android_app/test/nasiyah/release_zip_reader_test.dart']
rec('workspace','changed files are exactly the two declared (no existing file modified, both added)','REAL', ch==exp and all(k not in m['baseline'] for k in ch), str(ch))
rec('workspace','no change outside the declared scope (pubspec, StoredZipReader untouched)','REAL', ws['android_app/pubspec.yaml']==st['android_app/pubspec.yaml'] and ws['android_app/lib/backup/backup_zip.dart']==st['android_app/lib/backup/backup_zip.dart'])
# ---------- C. patch / rollback
with tempfile.TemporaryDirectory() as t:
    t=Path(t); a=t/'a'; shutil.copytree(STABLE,a)
    r=sh('patch','-p1','--dry-run',cwd=a,inp=PATCH.read_text()); rec('rollback','patch applies cleanly (dry-run) on a copy of stable','REAL', r.returncode==0, r.stdout.strip()[-80:])
    r=sh('patch','-p1',cwd=a,inp=PATCH.read_text()); applied=tree(a)
    rec('rollback','patched copy == workspace source (patch faithful)','REAL', r.returncode==0 and applied==ws)
    r=sh('patch','-R','-p1',cwd=a,inp=PATCH.read_text()); back=tree(a)
    rec('rollback','reverse patch restores copy to original byte-for-byte','REAL', r.returncode==0 and back==st, f'{len(back)} files')
    # discard = delete workspace folder only
    w2=t/'ws'; shutil.copytree(WS,w2); s2=t/'stable'; shutil.copytree(STABLE,s2)
    shutil.rmtree(w2); rec('rollback','discarding workspace folder leaves stable identical to original','REAL', tree(s2)==otree and not w2.exists())
    # ---------- D. failure detection (replica of C11 inspect rules on a COPY of the workspace)
    def inspect(wsdir):
        mm=json.load(open(wsdir/'workspace.json')); now=tree(wsdir/'source')
        for k in mm['current']:
            if k not in now: return 'corrupt: missing '+k
            if now[k]!=mm['current'][k]: return 'corrupt: mismatch '+k
        for k in now:
            if k not in mm['current']: return 'corrupt: unrecorded '+k
        return 'ready'
    for label,mut in [('tampered new file',lambda d:(d/'source/android_app/lib/nasiyah/release_zip_reader.dart').write_text('// tampered')),
                      ('deleted new file',lambda d:(d/'source/android_app/lib/nasiyah/release_zip_reader.dart').unlink()),
                      ('unrecorded extra file',lambda d:(d/'source/extra.txt').write_text('x')),
                      ('tampered existing file',lambda d:(d/'source/android_app/pubspec.yaml').write_text('x'))]:
        d=t/('w_'+label.replace(' ','_')); shutil.copytree(WS,d)
        base=inspect(d); mut(d); res=inspect(d)
        rec('failure','workspace '+label+' is detected as corrupt (and untouched copy was ready)','MODEL', base=='ready' and res.startswith('corrupt'), res)
# ---------- E. static + regression on scratch copies (tools may write files)
with tempfile.TemporaryDirectory() as t:
    c=Path(t)/'c'; shutil.copytree(WS/'source',c)
    r=sh('python3','-I','tools/check_dart_static.py',cwd=c); rec('static','check_dart_static.py on workspace source (not a compiler)','REAL', r.returncode==0 and ' 0 problem' in r.stdout, r.stdout.strip().splitlines()[0])
    r=sh('python3','-I','tools/run_all_brain_checks.py',cwd=c)
    fails=sorted(re.findall(r'^FAIL (\S+?):',r.stdout,re.M)); tot=re.search(r'TOTAL: (\d+) PASS.*?(\d+) tool',r.stdout)
    rec('regression','python tool suite: same 6 pre-existing failures as C11 baseline, 4788 PASS','REAL', tot and tot.group(1)=='4788' and fails==sorted(['check_saf_dart.py','check_saf_native.py','check_backup_engine.py','check_backup_staging.py','check_activation_journal.py','check_activation_journal_store.py']), str(fails))
    r=sh('python3','-I','tools/build_nasiyah_plan_c10.py','--selftest',cwd=c); rec('regression','plan selftest','REAL', r.returncode==0, r.stdout.strip()[-40:])
# ---------- F. MODEL of the reader (python port of release_zip_reader.dart) on the C12 test cases
def safe(n):
    if not n or len(n.encode())>1024 or '\\' in n or '\0' in n or n.startswith('/') or re.match(r'^[A-Za-z]:',n): return False
    t=n[:-1] if n.endswith('/') else n
    return bool(t) and all(s not in ('','.','..') for s in t.split('/'))
class E(Exception): pass
def build(ents):
    out=bytearray(); cd=bytearray()
    for e in ents:
        name,data=e['name'],e.get('data',b''); meth=e.get('method',8)
        comp=e['raw'] if 'raw' in e else ((lambda c:(c.compress(data)+c.flush()))(zlib.compressobj(9,zlib.DEFLATED,-15)) if meth==8 else data)
        crc=e.get('crc',zlib.crc32(data)); us=e.get('usize',len(data)); fl=e.get('flags',0); nb=name.encode(); off=len(out)
        out+=struct.pack('<IHHHHHIIIHH',0x04034b50,20,fl,meth,0,0x21,crc,len(comp),us,len(nb),0)+nb+comp
        cd+=struct.pack('<IHHHHHHIIIHHHHHII',0x02014b50,20,20,fl,meth,0,0x21,crc,len(comp),us,len(nb),0,0,0,0,0,off)+nb
    s=len(out); out+=cd+struct.pack('<IHHHHIIH',0x06054b50,0,0,len(ents),len(ents),len(cd),s,0); return bytes(out)
def opn(b):
    if len(b)<22: raise E('small')
    tail=b[-65557:]; e=-1
    for i in range(len(tail)-22,-1,-1):
        if struct.unpack_from('<I',tail,i)[0]==0x06054b50 and i+22+struct.unpack_from('<H',tail,i+20)[0]==len(tail): e=i;break
    if e<0: raise E('no eocd')
    cnt,cds,cdo=struct.unpack_from('<HII',tail,e+10); cd=b[cdo:cdo+cds]; p=0; out=[]; seen=set()
    for _ in range(cnt):
        if p+46>len(cd) or struct.unpack_from('<I',cd,p)[0]!=0x02014b50: raise E('cd')
        fl,me=struct.unpack_from('<HH',cd,p+8); crc,cs,us=struct.unpack_from('<III',cd,p+16); nl,xl,cl=struct.unpack_from('<HHH',cd,p+28); off=struct.unpack_from('<I',cd,p+42)[0]
        name=cd[p+46:p+46+nl].decode()
        if not safe(name): raise E('unsafe '+name)
        if name in seen: raise E('dup')
        seen.add(name)
        if fl&1: raise E('enc')
        if me not in(0,8): raise E('method')
        if me==0 and cs!=us: raise E('stored sizes')
        if name.endswith('/') and us: raise E('dir data')
        if off>=cdo: raise E('offset')
        out.append(dict(name=name,m=me,crc=crc,cs=cs,us=us,off=off)); p+=46+nl+xl+cl
    return out,cdo
def rd(b,ent,cdo,maxb=8<<20):
    if ent['name'].endswith('/'): raise E('dir')
    if ent['us']>maxb: raise E('max')
    o=ent['off']; assert struct.unpack_from('<I',b,o)[0]==0x04034b50
    nl,xl=struct.unpack_from('<HH',b,o+26); s=o+30+nl+xl
    if s+ent['cs']>cdo: raise E('trunc')
    raw=b[s:s+ent['cs']]
    try: d=zlib.decompressobj(-15).decompress(raw,ent['us']+1) if ent['m']==8 else raw
    except zlib.error as x: raise E('corrupt')
    if len(d)>ent['us']: raise E('bigger')
    if len(d)!=ent['us']: raise E('shorter')
    if zlib.crc32(d)!=ent['crc']: raise E('crc')
    return d
def must_fail(f):
    try: f()
    except E: return True
    return False
big=bytes((i*7)%13 for i in range(100000)); text=b'name: idrici_ai\nversion: 0.3.0+3\n'
z=build([dict(name='o-r-abc/',method=0),dict(name='o-r-abc/pubspec.yaml',data=text),dict(name='o-r-abc/data.bin',data=big)]); ents,cdo=opn(z)
rec('model-reader','zipball layout listed; deflated entries read byte-exact; compressed < original','MODEL', [e['name'] for e in ents]==['o-r-abc/','o-r-abc/pubspec.yaml','o-r-abc/data.bin'] and rd(z,ents[1],cdo)==text and rd(z,ents[2],cdo)==big and ents[2]['cs']<len(big))
z=build([dict(name='a.txt',data=text,method=0)]); e,c=opn(z); rec('model-reader','stored entry read','MODEL', rd(z,e[0],c)==text)
z=build([dict(name='e.txt')]); e,c=opn(z); rec('model-reader','empty deflated file reads empty','MODEL', rd(z,e[0],c)==b'')
z=build([dict(name='bad.bin',data=big,raw=b'\xff'*50)]); e,c=opn(z); rec('model-reader','corrupt deflate fails','MODEL', must_fail(lambda:rd(z,e[0],c)))
z=build([dict(name='c.txt',data=text,crc=1)]); e,c=opn(z); rec('model-reader','CRC mismatch fails','MODEL', must_fail(lambda:rd(z,e[0],c)))
z=build([dict(name='b.bin',data=big,usize=10,crc=0)]); e,c=opn(z); rec('model-reader','declared size < real fails (bomb guard)','MODEL', must_fail(lambda:rd(z,e[0],c)))
z=build([dict(name='s.txt',data=text,usize=len(text)+5)]); e,c=opn(z); rec('model-reader','declared size > real fails','MODEL', must_fail(lambda:rd(z,e[0],c)))
z=build([dict(name='b.bin',data=big)]); e,c=opn(z); rec('model-reader','maxBytes enforced before decompress','MODEL', must_fail(lambda:rd(z,e[0],c,1000)))
rec('model-reader','truncated archive rejected','MODEL', must_fail(lambda:opn(build([dict(name='a.bin',data=big)])[:40])))
for n in ['../evil.txt','a/../../evil.txt','/abs.txt','C:/x.txt','a\\b.txt','./x','a//b']:
    rec('model-reader','unsafe name rejected: '+n,'MODEL', not safe(n) and must_fail(lambda:opn(build([dict(name=n,data=text)]))))
rec('model-reader','safe names accepted','MODEL', safe('repo-1/lib/main.dart') and safe('repo-1/lib/'))
rec('model-reader','duplicate names rejected','MODEL', must_fail(lambda:opn(build([dict(name='a.txt',data=text),dict(name='a.txt',data=text)]))))
rec('model-reader','encrypted rejected','MODEL', must_fail(lambda:opn(build([dict(name='a.txt',data=text,flags=1)]))))
rec('model-reader','unsupported method rejected','MODEL', must_fail(lambda:opn(build([dict(name='a.txt',data=text,method=12,raw=text)]))))
rec('model-reader','not a zip / tiny rejected','MODEL', must_fail(lambda:opn(b'\x07'*100)) and must_fail(lambda:opn(b'\x01\x02\x03')))
z=build([dict(name='d/',method=0)]); e,c=opn(z); rec('model-reader','reading a directory fails','MODEL', must_fail(lambda:rd(z,e[0],c)))
# interop: real zipfile-made zip (what GitHub produces)
buf=io.BytesIO()
with zipfile.ZipFile(buf,'w',zipfile.ZIP_DEFLATED) as zf: zf.writestr('o-r-abc/',''); zf.writestr('o-r-abc/big.bin',big); zf.writestr('o-r-abc/empty.txt','')
b=buf.getvalue(); e,c=opn(b); rec('model-reader','real deflated zip (zipfile) read byte-exact','MODEL', rd(b,e[1],c)==big and rd(b,e[2],c)==b'')
# ---------- G. the real Dart tests
rec('dart','flutter test test/nasiyah/release_zip_reader_test.dart','NOT-RUN', False, 'no Dart/Flutter SDK; SDK download blocked by proxy (403). NOT counted as passed.')
real=[r for r in R if r['kind']=='REAL']; model=[r for r in R if r['kind']=='MODEL']
summary=dict(real_passed=sum(r['passed'] for r in real),real_total=len(real),model_passed=sum(r['passed'] for r in model),model_total=len(model),dart_tests='NOT RUN')
json.dump(dict(summary=summary,results=R),open(OUT,'w'),indent=1,ensure_ascii=False); print(summary)

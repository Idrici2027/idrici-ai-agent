#!/usr/bin/env python3
"""C6 — تحقق سكربت installLocation (preferExternal) على مشاريع Android تجريبية.

ما يفحصه فعلاً:
  * مشروع Android «مولَّد تجريبياً» (بنية android/app/src/main + Manifest بقالب Flutter
    المعتاد بعدة صيغ) وليس ناتج `flutter create` حقيقياً: لا Flutter SDK هنا.
  * إضافة السمة مرة واحدة، وتكرار التشغيل لا يغيّر الملف (بايتات متطابقة، وتاريخ التعديل).
  * عدم تكرار السمة، وعدم المساس بأي سمة أو عنصر أو تعليق آخر (بصمة XML قبل/بعد).
  * الرفض الآمن (قيمة أخرى، XML تالف، بلا xmlns:android) دون تعديل الملف.
  * التوافق مع خطوة الأذونات في build-android.yml (تُستخرج من الـworkflow وتُشغَّل فعلاً)
    بالترتيبين، وإعادة تشغيل الاثنتين معاً.
  * بيانات التطبيق: ملفات تجريبية (قاعدة SQLite، ملفات عقل، نسخ احتياطية) في المشروع
    لا تتغير بايتاتها، والسكربت لا يفتحها أصلاً (فحص نصّي).
  * فحوص نصّية: لا مسار SD ثابت، لا SQLite، لا SAF في السكربت، والخطوة مسجَّلة في الـworkflow.

ما لا يفحصه: لا يبني APK، ولا يثبّت شيئاً على هاتف، ولا يجرّب النقل الفعلي إلى بطاقة SD.
قرار النقل النهائي بيد الهاتف وإصدار أندرويد.
"""
import hashlib
import os
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(HERE))
import patch_android_install_location as P  # noqa: E402

NS = "http://schemas.android.com/apk/res/android"
KEY = f"{{{NS}}}installLocation"
results = []


def check(name, ok, detail=""):
    results.append(ok)
    print(("PASS " if ok else "FAIL ") + name + (f" — {detail}" if detail and not ok else ""))


STOCK_BODY = """    <application
        android:label="idrici_ai"
        android:name="${applicationName}"
        android:icon="@mipmap/ic_launcher">
        <activity
            android:name=".MainActivity"
            android:exported="true"
            android:launchMode="singleTop"
            android:theme="@style/LaunchTheme"
            android:configChanges="orientation|keyboardHidden|keyboard|screenSize|smallestScreenSize|locale|layoutDirection|fontScale|screenLayout|density|uiMode"
            android:hardwareAccelerated="true"
            android:windowSoftInputMode="adjustResize">
            <meta-data
              android:name="io.flutter.embedding.android.NormalTheme"
              android:resource="@style/NormalTheme"
              />
            <intent-filter>
                <action android:name="android.intent.action.MAIN"/>
                <category android:name="android.intent.category.LAUNCHER"/>
            </intent-filter>
        </activity>
        <meta-data
            android:name="flutterEmbedding"
            android:value="2" />
    </application>
    <!-- Required to query activities that can process text, see:
         https://developer.android.com/training/package-visibility and
         https://developer.android.com/reference/android/content/Intent#ACTION_PROCESS_TEXT.

         In particular, this is used by the Flutter engine in io.flutter.plugin.text.ProcessTextPlugin. -->
    <queries>
        <intent>
            <action android:name="android.intent.action.PROCESS_TEXT"/>
            <data android:mimeType="text/plain"/>
        </intent>
    </queries>
</manifest>
"""

VARIANTS = {
    "stock (Flutter 3.x)": '<manifest xmlns:android="http://schemas.android.com/apk/res/android">\n' + STOCK_BODY,
    "with package attr (older template)": '<manifest xmlns:android="http://schemas.android.com/apk/res/android"\n    package="com.example.idrici_ai">\n' + STOCK_BODY,
    "xml declaration + leading comment mentioning <manifest>": '<?xml version="1.0" encoding="utf-8"?>\n<!-- generated; the <manifest ...> tag is below -->\n<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="a.b">\n' + STOCK_BODY,
    "multi-line start tag": '<manifest\n    xmlns:android="http://schemas.android.com/apk/res/android"\n    xmlns:tools="http://schemas.android.com/tools"\n    package="a.b">\n' + STOCK_BODY,
    "single quotes": "<manifest xmlns:android='http://schemas.android.com/apk/res/android'>\n" + STOCK_BODY,
}


def make_project(root: Path, manifest_text: str, crlf=False) -> Path:
    """مشروع Android تجريبي: بنية Flutter المعتادة + ملفات بيانات حراسة."""
    proj = root / "build_app"
    main = proj / "android/app/src/main"
    (main / "kotlin/com/example").mkdir(parents=True)
    (main / "res/mipmap-mdpi").mkdir(parents=True)
    data = manifest_text.replace("\n", "\r\n") if crlf else manifest_text
    (main / "AndroidManifest.xml").write_bytes(data.encode("utf-8"))
    (main / "kotlin/com/example/MainActivity.kt").write_text("package com.example\nclass MainActivity\n")
    (proj / "pubspec.yaml").write_text("name: idrici_ai\n")
    # ملفات «بيانات» حراسة: يجب ألا يمسّها السكربت
    d = proj / "sentinel_data"
    d.mkdir()
    (d / "idrici_brain.db").write_bytes(b"SQLite format 3\x00" + os.urandom(64))
    (d / "brain_memories.json").write_text('{"memories":[1,2,3]}')
    (d / "backup_2026.idb").write_bytes(os.urandom(128))
    return proj


def manifest_of(proj: Path) -> Path:
    return proj / "android/app/src/main/AndroidManifest.xml"


def sha(p: Path) -> str:
    return hashlib.sha256(p.read_bytes()).hexdigest()


def tree_hashes(base: Path, skip=()):
    out = {}
    for f in sorted(base.rglob("*")):
        if f.is_file() and f.name not in skip:
            out[str(f.relative_to(base))] = sha(f)
    return out


def run_script(proj: Path):
    return subprocess.run([sys.executable, str(HERE / "patch_android_install_location.py"), str(proj)],
                          capture_output=True, text=True)


def count_attr(p: Path) -> int:
    return p.read_text(encoding="utf-8").count("android:installLocation")


# --- 1) كل الصيغ: إضافة، تكرار، عدم المساس ------------------------------------
for name, text in VARIANTS.items():
    for crlf in (False, True):
        label = f"{name}{' [CRLF]' if crlf else ''}"
        with tempfile.TemporaryDirectory() as td:
            proj = make_project(Path(td), text, crlf)
            m = manifest_of(proj)
            before_xml = ET.fromstring(m.read_bytes())
            before_all = tree_hashes(proj)
            r1 = run_script(proj)
            check(f"{label}: first run exits 0", r1.returncode == 0, r1.stderr)
            root = ET.fromstring(m.read_bytes())
            check(f"{label}: installLocation == preferExternal", root.attrib.get(KEY) == "preferExternal")
            check(f"{label}: attribute appears exactly once", count_attr(m) == 1)
            check(f"{label}: structure/attributes/comments otherwise intact",
                  P._fingerprint(before_xml) == P._fingerprint(root))
            raw = m.read_bytes().decode("utf-8")
            if "<!-- generated" in text:
                check(f"{label}: leading comment preserved", "<!-- generated; the <manifest ...> tag is below -->" in raw)
            check(f"{label}: Flutter comment block preserved",
                  "ProcessTextPlugin. -->" in raw)
            if crlf:
                check(f"{label}: CRLF line endings preserved", "\r\n" in raw and "\n" not in raw.replace("\r\n", ""))
            after1 = sha(m)
            mtime1 = m.stat().st_mtime_ns
            r2 = run_script(proj)
            check(f"{label}: second run exits 0", r2.returncode == 0, r2.stderr)
            check(f"{label}: second run leaves bytes identical", sha(m) == after1)
            check(f"{label}: second run does not rewrite the file", m.stat().st_mtime_ns == mtime1)
            check(f"{label}: still exactly one attribute after 2 runs", count_attr(m) == 1)
            r3 = run_script(proj)
            check(f"{label}: third run identical too", r3.returncode == 0 and sha(m) == after1)
            after_all = tree_hashes(proj)
            changed = {k for k in after_all if before_all.get(k) != after_all[k]}
            check(f"{label}: only AndroidManifest.xml changed in the project",
                  changed == {"android/app/src/main/AndroidManifest.xml"}, str(changed))
            leftovers = [p.name for p in m.parent.iterdir() if p.name.startswith(".manifest-")]
            check(f"{label}: no temp files left behind", not leftovers, str(leftovers))
            # الأول لا يترك ملفات بيانات ناقصة
            for f in ("idrici_brain.db", "brain_memories.json", "backup_2026.idb"):
                check(f"{label}: sentinel data {f} untouched",
                      (proj / "sentinel_data" / f).exists() and after_all[f"sentinel_data/{f}"] == before_all[f"sentinel_data/{f}"])

# --- 2) الرفض الآمن (الملف لا يتغير) -------------------------------------------
REFUSALS = {
    "existing installLocation=auto": ('<manifest xmlns:android="http://schemas.android.com/apk/res/android" android:installLocation="auto">\n' + STOCK_BODY, "already"),
    "existing installLocation=internalOnly": ('<manifest xmlns:android="http://schemas.android.com/apk/res/android" android:installLocation="internalOnly">\n' + STOCK_BODY, "already"),
    "broken XML": ('<manifest xmlns:android="http://schemas.android.com/apk/res/android">\n<application>\n', "not valid XML"),
    "no xmlns:android (prefix used, unbound)": ('<manifest package="a.b">\n' + STOCK_BODY, "not valid XML"),
    "no xmlns:android (valid XML)": ('<manifest package="a.b">\n    <application android:label="x"/>\n</manifest>\n'.replace(' android:label="x"', ""), "xmlns"),
    "wrong namespace URI": ('<manifest xmlns:android="http://example.com/x">\n' + STOCK_BODY, "xmlns"),
    "root is not manifest": ('<resources/>\n', "expected <manifest>"),
}
for name, (text, needle) in REFUSALS.items():
    with tempfile.TemporaryDirectory() as td:
        proj = make_project(Path(td), text)
        m = manifest_of(proj)
        h = sha(m)
        r = run_script(proj)
        check(f"refuses: {name} (exit 1)", r.returncode == 1, r.stdout + r.stderr)
        check(f"refuses: {name} (clear message)", needle in r.stderr, r.stderr)
        check(f"refuses: {name} (file untouched)", sha(m) == h)

with tempfile.TemporaryDirectory() as td:
    r = run_script(Path(td) / "build_app")
    check("missing manifest: clear error, exit 1", r.returncode == 1 and "flutter create" in r.stderr, r.stderr)

# --- 3) سمة موجودة أصلاً بالقيمة المطلوبة: لا تغيير ----------------------------
with tempfile.TemporaryDirectory() as td:
    proj = make_project(Path(td), '<manifest xmlns:android="http://schemas.android.com/apk/res/android" android:installLocation="preferExternal">\n' + STOCK_BODY)
    m = manifest_of(proj)
    h, mt = sha(m), m.stat().st_mtime_ns
    r = run_script(proj)
    check("already preferExternal: exit 0, bytes + mtime unchanged", r.returncode == 0 and sha(m) == h and m.stat().st_mtime_ns == mt)

# --- 4) التوافق مع خطوة الأذونات في build-android.yml ------------------------------
wf = (ROOT / ".github/workflows/build-android.yml").read_text(encoding="utf-8")
step = re.search(r"- name: Add Android permissions and speech services\n\s+run: \|\n\s+python3 - <<'PY'\n(.*?)\n\s+PY\n", wf, re.S)
check("workflow permissions step found for reuse", step is not None)
if step:
    lines = step.group(1).split("\n")
    indent = min(len(l) - len(l.lstrip()) for l in lines if l.strip())
    perm_code = "\n".join(l[indent:] for l in lines)

    def run_perm(cwd: Path):
        return subprocess.run([sys.executable, "-c", perm_code], cwd=cwd, capture_output=True, text=True)

    for order in ("permissions->location", "location->permissions"):
        with tempfile.TemporaryDirectory() as td:
            proj = make_project(Path(td), VARIANTS["stock (Flutter 3.x)"])
            m = manifest_of(proj)
            seq = [run_perm, run_script] if order.startswith("perm") else [run_script, run_perm]
            for fn in seq:
                r = fn(Path(td)) if fn is run_perm else fn(proj)
                check(f"{order}: step exits 0", r.returncode == 0, r.stderr)
            root = ET.fromstring(m.read_bytes())
            perms = {e.attrib[f"{{{NS}}}name"] for e in root.findall("uses-permission")}
            check(f"{order}: permissions all present",
                  {"android.permission.INTERNET", "android.permission.RECORD_AUDIO", "android.permission.CAMERA",
                   "android.permission.MODIFY_AUDIO_SETTINGS"} <= perms, str(perms))
            check(f"{order}: installLocation present", root.attrib.get(KEY) == "preferExternal")
            check(f"{order}: speech queries present", "android.speech.RecognitionService" in m.read_text())
            h = sha(m)
            for fn in seq:  # إعادة تشغيل الخطوتين معاً
                r = fn(Path(td)) if fn is run_perm else fn(proj)
            check(f"{order}: re-running both steps changes nothing", sha(m) == h)
            check(f"{order}: attribute still once", count_attr(m) == 1)

# --- 5) فحوص نصّية: السكربت والـworkflow ------------------------------------------
src = (HERE / "patch_android_install_location.py").read_text(encoding="utf-8")
code = re.sub(r'""".*?"""', "", src, flags=re.S)
code = re.sub(r"#[^\n]*", "", code)
check("script has no hardcoded SD/storage path", not re.search(r"/storage/|/sdcard|/mnt/|externalstorage|getExternalFilesDir", code))
check("script never touches SQLite/brain/backup/SAF", not re.search(r"sqlite|\.db\b|brain|backup|SafChannel|ACTION_OPEN_DOCUMENT_TREE|DocumentsContract", code, re.I))
check("script writes only the manifest (temp file in its folder, then os.replace onto it)",
      not re.search(r"write_bytes|write_text|shutil|rmtree|unlink\((?!tmp)", code)
      and "os.replace(tmp, manifest)" in code and "dir=str(manifest.parent)" in code)
check("script value is exactly preferExternal", 'VALUE = "preferExternal"' in src)

idx_create = wf.find("flutter create")
idx_perm = wf.find("Add Android permissions and speech services")
idx_loc = wf.find("patch_android_install_location.py")
idx_build = wf.find("flutter build apk")
check("workflow runs the script", idx_loc > 0)
check("workflow order: create -> permissions -> installLocation -> build",
      0 < idx_create < idx_perm < idx_loc < idx_build, f"{idx_create},{idx_perm},{idx_loc},{idx_build}")
check("workflow calls the script once", wf.count("tools/patch_android_install_location.py build_app") == 1)
check("workflow step does not wipe/replace the manifest", not re.search(r"(cp|rm|mv)[^\n]*AndroidManifest", wf))
check("saf patch script still never touches the manifest",
      "never touches the manifest" in (HERE / "patch_android_saf.py").read_text(encoding="utf-8"))

fails = results.count(False)
print(f"\n{results.count(True)} PASS, {fails} FAIL")
print("NOT verified: real `flutter create` output, APK build, aapt2 dump, installation/move on a phone.")
sys.exit(1 if fails else 0)

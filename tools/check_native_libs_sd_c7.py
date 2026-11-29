#!/usr/bin/env python3
"""C7 — اختبار يمنع عودة خلل توقف التطبيق بعد النقل إلى SD (المكتبات الأصلية).

يفحص فعلاً (على مشاريع Android تجريبية مولَّدة، لا ناتج flutter create حقيقي):
  * Manifest: إضافة extractNativeLibs=true مرة واحدة، تكرار بلا أثر، رفض قيمة مخالفة، ثبات installLocation.
  * Gradle (Kotlin وGroovy، AGP 7 وAGP 8): كتلة packaging/packagingOptions الصحيحة مرة واحدة، تكرار بلا أثر.
  * رفض آمن بلا كتابة جزئية؛ بقاء ملفات بيانات حراسة (SQLite/عقل) بالبايتات نفسها.
  * الـworkflow: الخطوة موجودة بعد installLocation وقبل SAF وقبل البناء؛ والتوافق مع خطوة C6.
  * verify_apk.stored_native_libs تلتقط مكتبة مخزَّنة بلا ضغط ولا تلتقط المضغوطة.
  * فحوص نصية: لا مسار SD ثابت ولا SQLite ولا لمس لـDart.
لا يبني APK ولا يثبّت شيئاً ولا يجرّب النقل على هاتف.
"""
import hashlib
import io
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(HERE))
import patch_android_native_libs as P  # noqa: E402
import verify_apk  # noqa: E402

results = []


def check(name, ok, detail=""):
    results.append(ok)
    print(("PASS " if ok else "FAIL ") + name + (f" — {detail}" if detail and not ok else ""))


MANIFEST = """<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    android:installLocation="preferExternal">
    <uses-permission android:name="android.permission.INTERNET"/>
    <application
        android:label="idrici_ai"
        android:name="${applicationName}"
        android:icon="@mipmap/ic_launcher">
        <activity android:name=".MainActivity" android:exported="true"/>
    </application>
</manifest>
"""
KTS = 'plugins {\n    id("com.android.application")\n}\n\nandroid {\n    namespace = "x"\n    compileSdk = 34\n}\n\nflutter {\n    source = "../.."\n}\n'
GROOVY = "plugins {\n    id \"com.android.application\"\n}\n\nandroid {\n    namespace \"x\"\n}\n"
SETTINGS = {
    "kts8": ('settings.gradle.kts', 'plugins {\n    id("com.android.application") version "8.7.0" apply false\n}\n'),
    "groovy8": ('settings.gradle', 'plugins {\n    id "com.android.application" version "8.1.0" apply false\n}\n'),
    "agp7": ('build.gradle', "buildscript { dependencies { classpath 'com.android.tools.build:gradle:7.3.0' } }\n"),
}


def make(root, manifest=MANIFEST, gradle=("build.gradle.kts", KTS), settings="kts8", crlf=False):
    a = root / "android"
    (a / "app/src/main").mkdir(parents=True)
    mt = manifest.replace("\n", "\r\n") if crlf else manifest
    (a / "app/src/main/AndroidManifest.xml").write_bytes(mt.encode())
    (a / "app" / gradle[0]).write_text(gradle[1])
    if settings:
        n, c = SETTINGS[settings]
        (a / n).write_text(c)
    data = root / "data"
    data.mkdir()
    (data / "idrici_brain.db").write_bytes(b"SQLite format 3\x00" + b"\x01" * 200)
    (data / "brain_note.json").write_text('{"k": "ثابت"}')
    return a


def digest(root):
    return {str(p.relative_to(root)): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in sorted((root / "data").rglob("*")) if p.is_file()}


def mf(root):
    return (root / "android/app/src/main/AndroidManifest.xml").read_bytes()


# 1) Kotlin DSL + AGP 8
with tempfile.TemporaryDirectory() as d:
    r = Path(d)
    make(r)
    before_data = digest(r)
    rep = P.apply(r)
    check("manifest changed on first run", rep["manifest_changed"])
    check("gradle changed on first run (kts, AGP 8)", rep["gradle_changed"] and rep["agp_major"] == 8)
    m = mf(r).decode()
    check("extractNativeLibs=true added exactly once on <application>",
          m.count('android:extractNativeLibs="true"') == 1 and m.index("<application") < m.index("extractNativeLibs"))
    check("installLocation=preferExternal kept (move-to-SD feature intact)",
          'android:installLocation="preferExternal"' in m and m.count("installLocation") == 1)
    g = (r / "android/app/build.gradle.kts").read_text()
    check("packaging { jniLibs { useLegacyPackaging = true } } added once (AGP 8)",
          g.count("useLegacyPackaging = true") == 1 and "    packaging {" in g and "packagingOptions" not in g)
    check("gradle block sits inside android { }", g.index("android {") < g.index("packaging {") < g.index("flutter {"))
    snap = (mf(r), g)
    for i in range(3):
        rep2 = P.apply(r)
        check(f"re-run {i+1} changes nothing", not rep2["manifest_changed"] and not rep2["gradle_changed"])
    check("bytes identical after re-runs", snap == (mf(r), (r / "android/app/build.gradle.kts").read_text()))
    check("SQLite/brain data files byte-identical", digest(r) == before_data)

# 2) Groovy + AGP 8, 3) Groovy + AGP 7, 4) CRLF manifest
for label, kw, expect in [
    ("groovy AGP 8", dict(gradle=("build.gradle", GROOVY), settings="groovy8"), "    packaging {"),
    ("groovy AGP 7", dict(gradle=("build.gradle", GROOVY), settings="agp7"), "    packagingOptions {"),
]:
    with tempfile.TemporaryDirectory() as d:
        r = Path(d)
        make(r, **kw)
        P.apply(r)
        g = (r / "android/app/build.gradle").read_text()
        check(f"{label}: correct DSL block", expect in g and g.count("useLegacyPackaging") == 1)
        check(f"{label}: idempotent", not P.apply(r)["gradle_changed"])
with tempfile.TemporaryDirectory() as d:
    r = Path(d)
    make(r, crlf=True)
    P.apply(r)
    raw = mf(r)
    check("CRLF manifest keeps CRLF only", raw.count(b"\r\n") == raw.count(b"\n") and b'extractNativeLibs="true"' in raw)

# 5) unknown AGP -> manifest only + warning
with tempfile.TemporaryDirectory() as d:
    r = Path(d)
    make(r, settings=None)
    rep = P.apply(r)
    check("unknown AGP: manifest only, explicit warning, gradle untouched",
          rep["manifest_changed"] and not rep["gradle_changed"] and rep["warning"]
          and "useLegacyPackaging" not in (r / "android/app/build.gradle.kts").read_text())

# 6) safe refusals: nothing written (not even the other file)
def refuses(name, **kw):
    with tempfile.TemporaryDirectory() as d:
        r = Path(d)
        a = make(r, **{k: v for k, v in kw.items() if k in ("manifest", "gradle", "settings")})
        mp, gp = a / "app/src/main/AndroidManifest.xml", next((a / "app").glob("build.gradle*"))
        b = (mp.read_bytes(), gp.read_bytes())
        try:
            P.apply(r)
            ok = False
        except P.PatchError:
            ok = True
        check(f"refuses safely: {name}", ok and b == (mp.read_bytes(), gp.read_bytes()))

refuses("manifest has extractNativeLibs=false",
        manifest=MANIFEST.replace("<application", '<application android:extractNativeLibs="false"', 1))
refuses("gradle has useLegacyPackaging=false",
        gradle=("build.gradle.kts", KTS.replace("}\n\nflutter", "    packaging { jniLibs { useLegacyPackaging = false } }\n}\n\nflutter")))
refuses("existing packaging block without the flag",
        gradle=("build.gradle.kts", KTS.replace("}\n\nflutter", "    packaging { resources { excludes += \"x\" } }\n}\n\nflutter")))
refuses("broken manifest XML", manifest="<manifest><application>")
refuses("no android block", gradle=("build.gradle.kts", "plugins {}\n"))
refuses("manifest ok but gradle refuses -> manifest NOT modified",
        gradle=("build.gradle.kts", KTS.replace("}\n\nflutter", "    packaging { }\n}\n\nflutter")))

# 7) workflow wiring (read from the real file)
wf = (ROOT / ".github/workflows/build-android.yml").read_text()
i_sd = wf.find("python3 tools/patch_android_install_location.py")
i_c7 = wf.find("python3 tools/patch_android_native_libs.py build_app")
i_saf = wf.find("python3 tools/patch_android_saf.py")
i_build = wf.find("flutter build apk")
check("workflow: C7 step after installLocation step and before SAF + build", 0 <= i_sd < i_c7 < i_saf < i_build)
check("workflow: C7 step runs exactly once", wf.count("patch_android_native_libs.py") == 1)
check("workflow: move-to-SD step still present", "Allow moving the app to the SD card" in wf)

# 8) C6 and C7 patchers compose in either order on one project
with tempfile.TemporaryDirectory() as d:
    r = Path(d)
    make(r, manifest=MANIFEST.replace('\n    android:installLocation="preferExternal"', ""))
    py = sys.executable
    for _ in range(2):
        for s in ("patch_android_install_location.py", "patch_android_native_libs.py"):
            rc = subprocess.run([py, str(HERE / s), str(r)], capture_output=True).returncode
            check(f"composition: {s} exit 0", rc == 0)
    m = mf(r).decode()
    check("composition: both attributes present once", m.count("installLocation") == 1 and m.count("extractNativeLibs") == 1)

# 9) APK static check helper
def zinfos(entries):
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        for name, comp in entries:
            z.writestr(zipfile.ZipInfo(name), b"x" * 2000, compress_type=comp)
    return zipfile.ZipFile(io.BytesIO(buf.getvalue())).infolist()

bad = verify_apk.stored_native_libs(zinfos([("lib/arm64-v8a/libflutter.so", zipfile.ZIP_STORED),
                                              ("lib/arm64-v8a/libsqlite3.so", zipfile.ZIP_DEFLATED)]))
good = verify_apk.stored_native_libs(zinfos([("lib/arm64-v8a/libflutter.so", zipfile.ZIP_DEFLATED),
                                               ("assets/x.so", zipfile.ZIP_STORED),
                                               ("classes.dex", zipfile.ZIP_STORED)]))
check("verify_apk catches an uncompressed native lib", bad == ["lib/arm64-v8a/libflutter.so"])
check("verify_apk ignores compressed libs and non-lib entries", good == [])

# 10) scope guards (text)
src = (HERE / "patch_android_native_libs.py").read_text()
code = "\n".join(l for l in src.splitlines() if not l.lstrip().startswith(("#",)))
check("script has no hard-coded SD path", "/sdcard" not in code and "/mnt/" not in code and "storage/emulated" not in code)
check("script does not open any database", "sqlite" not in code.lower().split('"""')[-1])
check("no Dart file is modified by this change (script only patches generated android/)",
      "lib/" not in code.replace("android/app/src/main", ""))

print(f"\n{sum(results)} PASS, {len(results) - sum(results)} FAIL")
sys.exit(0 if all(results) else 1)

#!/usr/bin/env python3
"""C7 — يجعل المكتبات الأصلية تُستخرج عند التثبيت/النقل (إصلاح توقف التطبيق بعد النقل إلى SD).

السبب (من الكود، لم يُجرَّب على هاتف):
  C6 أضاف installLocation=preferExternal فقط. المشروع يُولَّد بـ `flutter create` ولا يحدد
  أي مكان `extractNativeLibs`/`useLegacyPackaging`؛ فتأخذ AGP القيمة الافتراضية
  (minSdk >= 23 => المكتبات الأصلية تُخزَّن بلا ضغط داخل APK ولا تُستخرج، وتُحمَّل مباشرة
  من مسار الـAPK). هذه المكتبات هي libflutter.so وlibapp.so وlibsqlite3.so (حزمة
  sqlite3_flutter_libs التي تفتحها حزمة sqlite3 بالاسم). بعد نقل التطبيق إلى SD ينتقل
  مسار الـAPK، فيتوقف التحميل المباشر منه على Android 8.1. استخراج المكتبات إلى مجلد
  المكتبات الأصلية للتطبيق يُبقي التحميل مستقلاً عن موضع الـAPK.

ما يفعله (تعديلان نصّيان فقط، متكرران بلا أثر):
  1) AndroidManifest.xml: android:extractNativeLibs="true" على وسم <application>.
  2) android/app/build.gradle(.kts): packaging { jniLibs { useLegacyPackaging = true } }
     (packagingOptions مع AGP < 8) — وهو الإعداد الذي تعتمده AGP فعلاً. القيمتان متطابقتان
     فلا تعارض بينهما. إن تعذّر تحديد نسخة AGP يُكتفى بالـManifest مع تحذير صريح.

الأمان: لا يلمس أي بيانات أو SQLite أو ملفات العقل، ولا مسار SD، ولا installLocation؛ لا يكتب
فوق قيمة مخالفة موجودة (يتوقف بخطأ)؛ الكتابة ذرّية؛ XML يُتحقق منه قبل/بعد.

الاستخدام:  python3 tools/patch_android_native_libs.py build_app
"""
import os
import re
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from patch_android_install_location import ANDROID_NS, _mask_comments  # noqa: E402

ATTR = "android:extractNativeLibs"
KEY = f"{{{ANDROID_NS}}}extractNativeLibs"
MANIFEST_REL = Path("android/app/src/main/AndroidManifest.xml")
_APP_TAG = re.compile(r"<application(?=[\s>/])(?:\"[^\"]*\"|'[^']*'|[^>\"'])*>")
_MANIFEST_TAG = re.compile(r"<manifest(?=[\s>/])(?:\"[^\"]*\"|'[^']*'|[^>\"'])*>")


class PatchError(Exception):
    pass


# ------------------------------------------------------------------ manifest
def _fingerprint(root):
    def node(e):
        attrs = {k: v for k, v in e.attrib.items() if k != KEY}
        return (e.tag, tuple(sorted(attrs.items())), (e.text or "").strip(), tuple(node(c) for c in e))
    return node(root)


def patch_manifest_text(text):
    """يعيد (النص الجديد، هل تغيّر)."""
    try:
        before = ET.fromstring(text.encode("utf-8"))
    except ET.ParseError as e:
        raise PatchError(f"AndroidManifest.xml is not valid XML: {e}")
    app = before.find("application")
    if app is None:
        raise PatchError("no <application> element in AndroidManifest.xml")
    current = app.attrib.get(KEY)
    if current == "true":
        return text, False
    if current is not None:
        raise PatchError(f'android:extractNativeLibs is already "{current}"; refusing to overwrite it.')
    masked = _mask_comments(text)
    mm = _MANIFEST_TAG.search(masked)
    if not mm or not re.search(r"""\bxmlns:android\s*=\s*["']""" + re.escape(ANDROID_NS) + r"""["']""",
                               text[mm.start():mm.end()]):
        raise PatchError("xmlns:android is not declared on <manifest>")
    matches = list(_APP_TAG.finditer(masked))
    if len(matches) != 1:
        raise PatchError(f"expected exactly one <application> start tag, found {len(matches)}")
    m = matches[0]
    tag = text[m.start():m.end()]
    tail = "/>" if tag.endswith("/>") else ">"
    body = tag[: -len(tail)].rstrip()
    if "\n" in tag:
        indents = re.findall(r"\n([ \t]+)\S", tag)
        indent = indents[-1] if indents else "        "
        new_tag = f'{body}\n{indent}{ATTR}="true"{tail}'
    else:
        new_tag = f'{body} {ATTR}="true"{tail}'
    new_text = text[: m.start()] + new_tag + text[m.end():]
    try:
        after = ET.fromstring(new_text.encode("utf-8"))
    except ET.ParseError as e:
        raise PatchError(f"patched manifest would be invalid XML ({e}); nothing written")
    if after.find("application").attrib.get(KEY) != "true" or new_text.count(ATTR) != 1:
        raise PatchError("patched manifest does not carry exactly one extractNativeLibs; nothing written")
    if _fingerprint(before) != _fingerprint(after):
        raise PatchError("patch would change something other than extractNativeLibs; nothing written")
    return new_text, True


# -------------------------------------------------------------------- gradle
def detect_agp_major(android_dir):
    """رقم AGP الرئيسي من ملفات Gradle الموجودة، أو None إن لم يُعثر عليه."""
    pats = [
        re.compile(r"""com\.android\.(?:application|library)["']\s*\)?\s*version\s*\(?\s*["'](\d+)\.\d+"""),
        re.compile(r"""com\.android\.tools\.build:gradle:(\d+)\.\d+"""),
    ]
    names = ("settings.gradle.kts", "settings.gradle", "build.gradle.kts", "build.gradle")
    for n in names:
        p = Path(android_dir) / n
        if p.is_file():
            t = p.read_text(encoding="utf-8", errors="replace")
            for pat in pats:
                m = pat.search(t)
                if m:
                    return int(m.group(1))
    return None


def _gradle_file(app_dir):
    return next((p for p in (app_dir / "build.gradle.kts", app_dir / "build.gradle") if p.is_file()), None)


def patch_gradle_text(text, agp_major):
    """يعيد (النص الجديد، هل تغيّر)."""
    masked = re.sub(r"/\*.*?\*/|//[^\n]*", lambda m: re.sub(r"[^\n]", " ", m.group(0)), text, flags=re.S)
    flag = re.search(r"useLegacyPackaging\s*(?:=\s*)?(true|false)", masked)
    if flag:
        if flag.group(1) == "true":
            return text, False
        raise PatchError("useLegacyPackaging is already false; refusing to overwrite it.")
    if re.search(r"^\s*packaging(?:Options)?\s*\{", masked, re.M):
        raise PatchError("a packaging/packagingOptions block already exists without useLegacyPackaging; "
                         "add `jniLibs { useLegacyPackaging = true }` to it by hand.")
    m = re.search(r"^android\s*\{[^\n]*\n", masked, re.M)
    if not m:
        raise PatchError("no top-level `android {` block found in build.gradle(.kts)")
    block = "packaging" if agp_major >= 8 else "packagingOptions"
    snippet = (f"    {block} {{\n        jniLibs {{\n            useLegacyPackaging = true\n"
               f"        }}\n    }}\n")
    nl = "\r\n" if "\r\n" in text else "\n"
    if nl == "\r\n":
        snippet = snippet.replace("\n", "\r\n")
    return text[: m.end()] + snippet + text[m.end():], True


# ------------------------------------------------------------------- driver
def _atomic_write(path, data):
    fd, tmp = tempfile.mkstemp(dir=str(path.parent), prefix=".c7-", suffix=".tmp")
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
        os.replace(tmp, path)
    except BaseException:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def apply(project):
    project = Path(project)
    manifest = project / MANIFEST_REL
    if not manifest.is_file():
        raise PatchError(f"{manifest} not found (run `flutter create` first)")
    app_dir = project / "android" / "app"
    gradle = _gradle_file(app_dir)
    if gradle is None:
        raise PatchError("android/app/build.gradle(.kts) not found")
    agp = detect_agp_major(project / "android")

    # كل التحقق قبل أي كتابة: فشل أحدهما لا يترك الآخر معدّلاً.
    raw = manifest.read_bytes().decode("utf-8")
    crlf = "\r\n" in raw
    new_manifest, m_changed = patch_manifest_text(raw.replace("\r\n", "\n") if crlf else raw)
    if crlf:
        new_manifest = new_manifest.replace("\n", "\r\n")
    g_changed, new_gradle, warning = False, None, None
    if agp is None:
        warning = ("AGP version not detected: Gradle packaging DSL NOT added; only the manifest attribute "
                   "was applied (verify the built APK with tools/verify_apk.py).")
    else:
        new_gradle, g_changed = patch_gradle_text(gradle.read_text(encoding="utf-8"), agp)
    if m_changed:
        _atomic_write(manifest, new_manifest.encode("utf-8"))
    if g_changed:
        _atomic_write(gradle, new_gradle.encode("utf-8"))
    return {"manifest_changed": m_changed, "gradle_changed": g_changed, "agp_major": agp,
            "gradle": gradle.name, "warning": warning}


def main(argv):
    args = [a for a in argv[1:] if not a.startswith("--")]
    if len(args) != 1:
        print(__doc__)
        return 2
    try:
        report = apply(args[0])
    except PatchError as e:
        print(f"ERROR: {e}", file=sys.stderr)
        return 1
    print("native libs extraction:", report)
    if report["warning"]:
        print("WARNING:", report["warning"], file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

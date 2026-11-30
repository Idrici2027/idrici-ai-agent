#!/usr/bin/env python3
"""فحص APK الناتج فعلياً قبل رفعه إلى المستخدم.

الاستعمال: python3 tools/verify_apk.py path/to/app-release.apk

هذا فحص ساكن للحزمة، ولا يثبت تثبيتها أو تشغيلها على هاتف فعلي.
"""
import glob
import os
import re
import shutil
import subprocess
import sys
import zipfile

MAX_MIN_SDK = 27  # Android 8.1
EXPECTED_PERMISSIONS = {
    "android.permission.INTERNET",
    "android.permission.RECORD_AUDIO",
    "android.permission.MODIFY_AUDIO_SETTINGS",
    "android.permission.CAMERA",
}
EXPECTED_ASSETS = (
    "assets/flutter_assets/assets/avatar/avatar.html",
    "assets/flutter_assets/assets/model/idrisi_lm.idrisi",
    "assets/flutter_assets/assets/model/idrisi_vocab.json",
    "assets/flutter_assets/assets/model/idrisi_template_words.json",
)

fails, skipped = [], []


def check(ok, msg):
    print(("PASS " if ok else "FAIL ") + msg)
    if not ok:
        fails.append(msg)


def find_sdk_tool(name):
    found = shutil.which(name)
    if found:
        return found
    roots = [os.environ.get("ANDROID_HOME"), os.environ.get("ANDROID_SDK_ROOT")]
    candidates = []
    for root in filter(None, roots):
        candidates.extend(glob.glob(os.path.join(root, "build-tools", "*", name)))
    if not candidates:
        return None

    def version_key(path):
        version = path.split(os.sep)[-2]
        return tuple(int(part) for part in re.findall(r"\d+", version)) or (0,)

    return max(candidates, key=version_key)


def parse_badging(text):
    """استخراج حقائق aapt2 مع قبول اختلافات المسافات وعلامات الاقتباس."""
    info = {"permissions": set(), "abis": set(), "icons": []}
    match = re.search(r"^\s*sdkVersion:\s*['\"]?(\d+)['\"]?\s*$", text, re.M)
    info["minSdk"] = int(match.group(1)) if match else None
    match = re.search(r"^\s*targetSdkVersion:\s*['\"]?(\d+)['\"]?\s*$", text, re.M)
    info["targetSdk"] = int(match.group(1)) if match else None
    match = re.search(
        r"^\s*package:\s*name=['\"]([^'\"]+)['\"]\s+versionCode=['\"]([^'\"]*)['\"]\s+versionName=['\"]([^'\"]*)['\"]",
        text,
        re.M,
    )
    info["package"] = match.groups() if match else None
    info["permissions"] = set(
        re.findall(r"^\s*uses-permission:\s*name=['\"]([^'\"]+)['\"]", text, re.M)
    )
    match = re.search(r"^\s*native-code:(.*)$", text, re.M)
    if match:
        info["abis"] = set(re.findall(r"['\"]([^'\"]+)['\"]", match.group(1)))
    info["icons"] = re.findall(
        r"^\s*application-icon(?:-\d+)?:\s*['\"]([^'\"]+)['\"]", text, re.M
    )
    return info


def parse_xmltree_sdk(text, attribute):
    """قراءة قيمة SDK من عقدة uses-sdk في Manifest المفكوك بواسطة aapt2."""
    pattern = (
        rf"\bandroid:{re.escape(attribute)}(?:\([^)]*\))?\s*=\s*"
        rf"(?:\(type\s+0x[0-9a-fA-F]+\)\s*)?"
        rf"(0x[0-9a-fA-F]+|\d+|['\"]\d+['\"])"
    )
    match = re.search(pattern, text)
    if not match:
        return None
    value = match.group(1).strip("'\"")
    return int(value, 16) if value.lower().startswith("0x") else int(value)


def stored_native_libs(infos):
    """المكتبات الأصلية المخزنة بلا ضغط داخل APK."""
    return sorted(
        item.filename
        for item in infos
        if item.filename.startswith("lib/")
        and item.filename.endswith(".so")
        and item.compress_type == zipfile.ZIP_STORED
    )


def main(argv):
    if len(argv) != 2:
        print(__doc__)
        return 2

    apk = argv[1]
    if not os.path.isfile(apk):
        print(f"ERROR: ملف APK غير موجود: {apk}", file=sys.stderr)
        return 2

    print(f"APK: {apk} ({os.path.getsize(apk)} bytes)")
    check(os.path.getsize(apk) > 1_000_000, "حجم APK أكبر من 1MB")

    try:
        archive = zipfile.ZipFile(apk)
    except zipfile.BadZipFile:
        check(False, "APK أرشيف ZIP صالح")
        return 1

    with archive:
        check(archive.testzip() is None, "سلامة جميع مدخلات APK")
        names = archive.namelist()
        check("classes.dex" in names, "classes.dex موجود")
        check("AndroidManifest.xml" in names, "AndroidManifest.xml موجود")
        check(any(name.endswith("/libflutter.so") for name in names), "libflutter.so موجود")
        check(any(name.endswith("/libapp.so") for name in names), "libapp.so موجود")

        for asset in EXPECTED_ASSETS:
            check(asset in names, f"أصل التطبيق موجود: {asset.rsplit('/', 1)[-1]}")

        dex_names = [name for name in names if name.endswith(".dex")]
        dex_data = [archive.read(name) for name in dex_names]
        dex_strings = b"\n".join(dex_data)
        # لا نفحص اسم الصنف؛ قد يعيد R8 تسميته. نفحص معرف القناة وثوابت واجهتها.
        saf_markers = (b"idrici/saf", b"pickFolder", b"pickZip")
        saf_present = all(marker in dex_strings for marker in saf_markers)
        check(saf_present, "قناة SAF الأصلية وعمليات اختيار الملفات مدمجة في DEX")

        sqlite_libs = [
            name for name in names
            if "sqlite" in name.lower() and name.endswith(".so")
        ]
        if sqlite_libs:
            print("INFO مكتبة SQLite الأصلية:", sqlite_libs)
        else:
            print("WARN لم يُعثر على اسم مكتبة SQLite واضح داخل APK.")

        stored = stored_native_libs(archive.infolist())
        check(
            not stored,
            "المكتبات الأصلية ليست مخزنة بلا ضغط"
            + (f" — أمثلة: {stored[:3]}" if stored else ""),
        )

        zip_abis = sorted({
            name.split("/")[1]
            for name in names
            if name.startswith("lib/") and name.count("/") >= 2
        })
        print("INFO معماريات المكتبات:", zip_abis)
        check("armeabi-v7a" in zip_abis, "معمارية armeabi-v7a موجودة داخل APK")

    aapt2 = find_sdk_tool("aapt2")
    if not aapt2:
        skipped.append("aapt2 غير متوفر")
        print("SKIP فحوص Manifest وlauncher icon: aapt2 غير متوفر.")
    else:
        badging = subprocess.run(
            [aapt2, "dump", "badging", apk],
            capture_output=True,
            text=True,
        )
        info = {"permissions": set(), "package": None, "icons": [], "minSdk": None, "targetSdk": None}
        if badging.returncode != 0:
            check(False, f"aapt2 dump badging: {badging.stderr.strip()[:240]}")
        else:
            info = parse_badging(badging.stdout)
            check(info["package"] is not None, "هوية الحزمة وإصدارها مقروءان")
            check(bool(info["icons"]), "أيقونة Launcher مسجلة داخل APK")

        # نفك Manifest مرة واحدة؛ نستخدمه أيضاً كمسار موثوق بديل لقيمة SDK.
        xmltree = subprocess.run(
            [aapt2, "dump", "xmltree", apk, "--file", "AndroidManifest.xml"],
            capture_output=True,
            text=True,
        )
        if xmltree.returncode != 0:
            check(False, f"aapt2 dump xmltree: {xmltree.stderr.strip()[:240]}")
            xmltree_text = ""
        else:
            xmltree_text = xmltree.stdout
            check(
                "android.speech.RecognitionService" in xmltree_text,
                "استعلام خدمة Android Speech Recognition موجود",
            )

        min_sdk = info["minSdk"]
        if min_sdk is None and xmltree_text:
            min_sdk = parse_xmltree_sdk(xmltree_text, "minSdkVersion")
            if min_sdk is not None:
                print("INFO تم استخراج minSdkVersion من Manifest المفكوك.")
        print(
            "INFO الحزمة:", info["package"],
            "| minSdk:", min_sdk,
            "| targetSdk:", info["targetSdk"],
        )
        check(min_sdk is not None, "minSdkVersion مقروء")
        if min_sdk is not None:
            check(
                min_sdk <= MAX_MIN_SDK,
                f"minSdkVersion={min_sdk} متوافق مع Android 8.1",
            )

        missing = EXPECTED_PERMISSIONS - info["permissions"]
        check(
            not missing,
            f"صلاحيات Android المطلوبة موجودة (الناقص: {sorted(missing)})",
        )

    apksigner = find_sdk_tool("apksigner")
    if not apksigner:
        skipped.append("apksigner غير متوفر")
        print("SKIP التحقق من التوقيع: apksigner غير متوفر.")
    else:
        signature = subprocess.run(
            [apksigner, "verify", "--verbose", apk],
            capture_output=True,
            text=True,
        )
        check(
            signature.returncode == 0,
            "توقيع APK صالح"
            + (f" — {signature.stderr.strip()[:200]}" if signature.returncode else ""),
        )

    print()
    if fails:
        print(f"RESULT: فشل {len(fails)} فحص")
    else:
        print(
            "RESULT: نجحت كل الفحوص المنفذة"
            + (f" (تخطّي: {', '.join(skipped)})" if skipped else "")
        )
    print("تنبيه: الفحص الساكن لا يغني عن تثبيت APK وتجربته على الهاتف.")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

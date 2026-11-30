#!/usr/bin/env python3
"""فحص APK الناتج فعلياً قبل رفعه إلى المستخدم.

الاستعمال: python3 tools/verify_apk.py path/to/app-release.apk

الفحوص:
  * سلامة APK ووجود Flutter/Dart runtime؛
  * وجود الأفاتار الحالي وملفات نموذج إدريسي المعلنة في pubspec.yaml؛
  * وجود طبقة Kotlin الأصلية لقناة SAF؛
  * ضغط المكتبات الأصلية حتى يستطيع Android استخراجها عند التثبيت/النقل؛
  * عبر aapt2: الأيقونة، minSdk، الصلاحيات، استعلام خدمة التعرف على الكلام،
    ومعمارية armeabi-v7a المتوافقة مع أجهزة Android 32-bit؛
  * عبر apksigner: التحقق من توقيع APK.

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
    """استخراج حقائق aapt2 من دون الاعتماد على ترتيب الأسطر."""
    info = {"permissions": set(), "abis": set(), "icons": []}
    match = re.search(r"^sdkVersion:'(\d+)'", text, re.M)
    info["minSdk"] = int(match.group(1)) if match else None
    match = re.search(r"^targetSdkVersion:'(\d+)'", text, re.M)
    info["targetSdk"] = int(match.group(1)) if match else None
    match = re.search(
        r"^package: name='([^']+)' versionCode='([^']*)' versionName='([^']*)'",
        text,
        re.M,
    )
    info["package"] = match.groups() if match else None
    info["permissions"] = set(
        re.findall(r"^uses-permission: name='([^']+)'", text, re.M)
    )
    match = re.search(r"^native-code:(.*)$", text, re.M)
    if match:
        info["abis"] = set(re.findall(r"'([^']+)'", match.group(1)))
    info["icons"] = re.findall(
        r"^application-icon(?:-\d+)?:\s*'([^']+)'", text, re.M
    )
    return info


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
        check(
            any(b"SafChannelHandler" in data for data in dex_data),
            "طبقة Kotlin الأصلية SAF مدمجة في DEX",
        )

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
        if badging.returncode != 0:
            check(False, f"aapt2 dump badging: {badging.stderr.strip()[:240]}")
        else:
            info = parse_badging(badging.stdout)
            print(
                "INFO الحزمة:", info["package"],
                "| minSdk:", info["minSdk"],
                "| targetSdk:", info["targetSdk"],
            )
            check(info["package"] is not None, "هوية الحزمة وإصدارها مقروءان")
            check(bool(info["icons"]), "أيقونة Launcher مسجلة داخل APK")
            check(info["minSdk"] is not None, "minSdkVersion مقروء")
            if info["minSdk"] is not None:
                check(
                    info["minSdk"] <= MAX_MIN_SDK,
                    f"minSdkVersion={info['minSdk']} متوافق مع Android 8.1",
                )

            missing = EXPECTED_PERMISSIONS - info["permissions"]
            check(
                not missing,
                f"صلاحيات Android المطلوبة موجودة (الناقص: {sorted(missing)})",
            )

        xmltree = subprocess.run(
            [aapt2, "dump", "xmltree", apk, "--file", "AndroidManifest.xml"],
            capture_output=True,
            text=True,
        )
        if xmltree.returncode != 0:
            check(False, f"aapt2 dump xmltree: {xmltree.stderr.strip()[:240]}")
        else:
            check(
                "android.speech.RecognitionService" in xmltree.stdout,
                "استعلام خدمة Android Speech Recognition موجود",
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

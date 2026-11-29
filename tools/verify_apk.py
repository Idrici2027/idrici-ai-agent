#!/usr/bin/env python3
"""B131: فحص ملف APK الناتج بعد بناء حقيقي (لا يبني ولا يثبّت شيئاً).

الاستعمال:  python3 tools/verify_apk.py path/to/app-release.apk

ما يفحصه (من ملف APK نفسه):
  * الملف zip سليم وغير تالف (testzip)؛
  * يحوي classes.dex وlibflutter.so وlibapp.so؛
  * يحوي أصول الأفاتار (avatar.html وavatar3d.bundle.js) داخل flutter_assets؛
  * تحذير (لا فشل) إن لم توجد مكتبة .so باسم sqlite؛
  * (C7) فشل إن وُجدت مكتبة أصلية مخزَّنة بلا ضغط (لن تُستخرج عند النقل إلى SD)؛
  * مع aapt2 (إن وُجد في Android SDK): minSdkVersion <= 27 (Android 8.1)،
    الأذونات المتوقعة، ومعماريات الشيفرة الأصلية.

حدود صريحة: هذا فحص ساكن لمحتوى الملف. نجاحه لا يعني أن التطبيق ثُبّت أو
عمل على أي هاتف. بلا aapt2 تُتخطّى فحوص الـmanifest ويُطبع ذلك بوضوح.
رمز الخروج: 0 كل الفحوص المنفّذة نجحت، 1 فشل فحص، 2 خطأ استعمال.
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

fails, skipped = [], []


def check(ok, msg):
    print(("PASS " if ok else "FAIL ") + msg)
    if not ok:
        fails.append(msg)


def find_aapt2():
    found = shutil.which("aapt2")
    if found:
        return found
    roots = [os.environ.get("ANDROID_HOME"), os.environ.get("ANDROID_SDK_ROOT")]
    for root in filter(None, roots):
        hits = sorted(glob.glob(os.path.join(root, "build-tools", "*", "aapt2")))
        if hits:
            return hits[-1]
    return None


def parse_badging(text):
    """Pure function (unit-testable): extracts the facts we check."""
    info = {"permissions": set(), "abis": set()}
    m = re.search(r"^sdkVersion:'(\d+)'", text, re.M)
    info["minSdk"] = int(m.group(1)) if m else None
    m = re.search(r"^targetSdkVersion:'(\d+)'", text, re.M)
    info["targetSdk"] = int(m.group(1)) if m else None
    m = re.search(r"^package: name='([^']+)' versionCode='([^']*)' versionName='([^']*)'", text, re.M)
    info["package"] = m.groups() if m else None
    info["permissions"] = set(re.findall(r"^uses-permission: name='([^']+)'", text, re.M))
    m = re.search(r"^native-code:(.*)$", text, re.M)
    if m:
        info["abis"] = set(re.findall(r"'([^']+)'", m.group(1)))
    return info


def stored_native_libs(infos):
    """Pure function (unit-testable): lib/*/*.so entries stored WITHOUT compression."""
    return sorted(
        i.filename for i in infos
        if i.filename.startswith("lib/") and i.filename.endswith(".so") and i.compress_type == zipfile.ZIP_STORED
    )


def main(argv):
    if len(argv) != 2:
        print(__doc__)
        return 2
    apk = argv[1]
    if not os.path.isfile(apk):
        print(f"ERROR: الملف غير موجود: {apk}", file=sys.stderr)
        return 2
    print(f"APK: {apk} ({os.path.getsize(apk)} bytes)")
    check(os.path.getsize(apk) > 1_000_000, "حجم الملف أكبر من 1MB (APK فارغ أو ناقص خلاف ذلك)")
    try:
        z = zipfile.ZipFile(apk)
    except zipfile.BadZipFile:
        check(False, "الملف zip صالح")
        return 1
    with z:
        check(z.testzip() is None, "كل مدخلات zip سليمة (testzip)")
        names = z.namelist()
        check("classes.dex" in names, "classes.dex موجود")
        check("AndroidManifest.xml" in names, "AndroidManifest.xml موجود")
        check(any(n.endswith("/libflutter.so") for n in names), "libflutter.so موجود")
        check(any(n.endswith("/libapp.so") for n in names), "libapp.so (شيفرة Dart المترجمة) موجود")
        # اسم مكتبة SQLite الأصلية لم يُتحقق منه ببناء حقيقي: تحذير فقط، لا فشل.
        if not any("sqlite" in n.lower() and n.endswith(".so") for n in names):
            print("WARN لا توجد مكتبة .so باسم sqlite في الحزمة؛ راجع يدوياً (اسمها لم يُتحقق منه)")
        check("assets/flutter_assets/assets/avatar/avatar.html" in names, "avatar.html داخل الحزمة")
        check(
            "assets/flutter_assets/assets/avatar/avatar3d.bundle.js" in names,
            "avatar3d.bundle.js داخل الحزمة (يُبنى بـnpm في CI)",
        )
        check(any(n.startswith("META-INF/") for n in names), "الحزمة موقَّعة (META-INF موجود)")
        # C7: المكتبات الأصلية يجب أن تكون مضغوطة (تُستخرج عند التثبيت/النقل إلى SD).
        # المخزَّنة بلا ضغط تُحمَّل مباشرة من مسار الـAPK، وهو ما يتعطّل بعد النقل إلى SD.
        stored = stored_native_libs(z.infolist())
        check(not stored, "المكتبات الأصلية مضغوطة/مستخرجة لا مخزَّنة داخل الـAPK (النقل إلى SD)"
              + (f" — المخزَّنة: {stored[:3]}" if stored else ""))
        zip_abis = sorted({n.split("/")[1] for n in names if n.startswith("lib/") and n.count("/") >= 2})
        print("INFO معماريات lib/ في الحزمة:", zip_abis)

    aapt2 = find_aapt2()
    if not aapt2:
        skipped.append("aapt2 غير متوفر")
        print("SKIP فحوص الـmanifest (minSdk والأذونات): aapt2 غير موجود. لم تُفحص.")
    else:
        r = subprocess.run([aapt2, "dump", "badging", apk], capture_output=True, text=True)
        if r.returncode != 0:
            check(False, f"aapt2 dump badging نجح: {r.stderr.strip()[:200]}")
        else:
            info = parse_badging(r.stdout)
            print("INFO الحزمة:", info["package"], "| minSdk:", info["minSdk"], "| targetSdk:", info["targetSdk"])
            check(info["minSdk"] is not None, "minSdkVersion مقروء")
            if info["minSdk"] is not None:
                check(info["minSdk"] <= MAX_MIN_SDK, f"minSdkVersion={info['minSdk']} ≤ {MAX_MIN_SDK} (Android 8.1)")
            missing = EXPECTED_PERMISSIONS - info["permissions"]
            check(not missing, f"الأذونات المتوقعة موجودة (الناقص: {sorted(missing)})")
            # armeabi-v7a: بعض هواتف Samsung J7 تعمل بنظام 32 بت؛ لم يُتحقق من هاتف المستخدم.
            if info["abis"]:
                print("INFO native-code:", sorted(info["abis"]))
                check("armeabi-v7a" in info["abis"], "armeabi-v7a ضمن المعماريات (هواتف 32 بت)")

    print()
    if fails:
        print(f"RESULT: فشل {len(fails)} فحص")
    else:
        print("RESULT: كل الفحوص المنفّذة نجحت" + (f" (تُخطّي: {', '.join(skipped)})" if skipped else ""))
    print("تنبيه: هذا لا يثبت أن التطبيق ثُبّت أو شُغّل على هاتف.")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

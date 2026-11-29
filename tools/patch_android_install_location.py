#!/usr/bin/env python3
"""C6 — يسمح لأندرويد بنقل التطبيق إلى بطاقة SD (android:installLocation="preferExternal").

لماذا هذا السكربت: المستودع لا يحوي مجلد android/؛ مسار البناء (build-android.yml)
يولّد المشروع بـ `flutter create` ثم يعدّل AndroidManifest.xml الناتج. هذا السكربت
هو خطوة البناء الإضافية التي تضيف السمة على وسم <manifest> الجذري.

الاستخدام:  python3 tools/patch_android_install_location.py build_app

الأمان:
  * متكرر (idempotent): تشغيله ثانية لا يغيّر الملف ولا يكتب فيه شيئاً؛
  * يضيف سمة واحدة فقط على وسم <manifest>؛ لا يلمس أي سمة أو عنصر أو تعليق آخر
    (التعديل نصّي في موضع واحد، لا إعادة تسلسل للملف)؛
  * إن وُجدت السمة بقيمة أخرى (auto/internalOnly) لا يكتب فوقها: يتوقف بخطأ واضح؛
  * يتحقق بعد التعديل أن الملف ما زال XML سليماً وأن كل ما كان فيه بقي كما هو؛
  * الكتابة ذرّية (ملف مؤقت ثم استبدال) فلا يبقى ملف نصف مكتوب؛
  * لا يلمس بيانات التطبيق ولا SQLite ولا ملفات العقل ولا النسخ الاحتياطية،
    ولا ينشئ أي مسار SD ثابت، ولا يستعمل SAF بديلاً عن نقل التطبيق.

ملاحظة: السمة تسمح فقط بالنقل؛ قرار النقل النهائي بيد الهاتف وإصدار أندرويد
(وقد لا يدعمه بعض الأجهزة أو الإصدارات). لم تُجرَّب على هاتف.
"""
import os
import re
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

ANDROID_NS = "http://schemas.android.com/apk/res/android"
ATTR = "android:installLocation"
VALUE = "preferExternal"
MANIFEST_REL = Path("android/app/src/main/AndroidManifest.xml")


class PatchError(Exception):
    pass


def _mask_comments(text: str) -> str:
    """يستبدل محتوى التعليقات والـCDATA بمسافات بنفس الأطوال (تبقى المواضع كما هي)."""
    def blank(m):
        return re.sub(r"[^\n]", " ", m.group(0))
    return re.sub(r"<!--.*?-->|<!\[CDATA\[.*?\]\]>", blank, text, flags=re.S)


_START_TAG = re.compile(r"<manifest(?=[\s>/])(?:\"[^\"]*\"|'[^']*'|[^>\"'])*>")


def _fingerprint(root: ET.Element):
    """بصمة بنيوية للتحقق أن التعديل لم يغيّر غير السمة المقصودة."""
    def node(e):
        attrs = {k: v for k, v in e.attrib.items() if k != f"{{{ANDROID_NS}}}installLocation"}
        return (e.tag, tuple(sorted(attrs.items())), (e.text or "").strip(),
                tuple(node(c) for c in e))
    return node(root)


def patch_manifest_text(text: str) -> tuple[str, bool]:
    """يعيد (النص الجديد، هل تغيّر). يرمي PatchError عند أي حالة غير آمنة."""
    try:
        before = ET.fromstring(text.encode("utf-8"))
    except ET.ParseError as e:
        raise PatchError(f"AndroidManifest.xml is not valid XML: {e}")
    if before.tag != "manifest":
        raise PatchError(f"root element is <{before.tag}>, expected <manifest>")

    key = f"{{{ANDROID_NS}}}installLocation"
    current = before.attrib.get(key)
    if current == VALUE:
        return text, False
    if current is not None:
        raise PatchError(
            f'android:installLocation is already "{current}"; refusing to overwrite it. '
            f'Change it by hand to "{VALUE}" if that is what you want.'
        )

    masked = _mask_comments(text)
    matches = list(_START_TAG.finditer(masked))
    if len(matches) != 1:
        raise PatchError(f"expected exactly one <manifest> start tag, found {len(matches)}")
    m = matches[0]
    start_tag = text[m.start():m.end()]
    if not re.search(r"""\bxmlns:android\s*=\s*["']""" + re.escape(ANDROID_NS) + r"""["']""", start_tag):
        raise PatchError('xmlns:android is not declared on <manifest>; cannot add "android:" attribute safely')

    # أدخل السمة قبل ">" (أو "/>") مباشرة، محافظاً على أسلوب الأسطر الموجود.
    tail = "/>" if start_tag.endswith("/>") else ">"
    body = start_tag[: -len(tail)].rstrip()
    if "\n" in start_tag:
        indents = re.findall(r"\n([ \t]+)\S", start_tag)
        indent = indents[-1] if indents else "    "
        new_tag = f'{body}\n{indent}{ATTR}="{VALUE}"{tail}'
    else:
        new_tag = f'{body} {ATTR}="{VALUE}"{tail}'
    new_text = text[: m.start()] + new_tag + text[m.end():]

    # تحقق بعد التعديل
    try:
        after = ET.fromstring(new_text.encode("utf-8"))
    except ET.ParseError as e:
        raise PatchError(f"patched manifest would be invalid XML ({e}); nothing written")
    if after.attrib.get(key) != VALUE:
        raise PatchError("patched manifest does not carry the expected attribute; nothing written")
    if _fingerprint(before) != _fingerprint(after):
        raise PatchError("patch would change something other than installLocation; nothing written")
    if new_text.count(ATTR) != 1:
        raise PatchError("attribute would be duplicated; nothing written")
    return new_text, True


def apply(project: Path) -> dict:
    manifest = Path(project) / MANIFEST_REL
    if not manifest.is_file():
        raise PatchError(f"{manifest} not found (run `flutter create` first)")
    raw = manifest.read_bytes()
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        raise PatchError("AndroidManifest.xml is not UTF-8")
    crlf = "\r\n" in text
    new_text, changed = patch_manifest_text(text.replace("\r\n", "\n") if crlf else text)
    if crlf:
        new_text = new_text.replace("\n", "\r\n")
    if changed:
        fd, tmp = tempfile.mkstemp(dir=str(manifest.parent), prefix=".manifest-", suffix=".tmp")
        try:
            with os.fdopen(fd, "wb") as f:
                f.write(new_text.encode("utf-8"))
            os.replace(tmp, manifest)
        except BaseException:
            if os.path.exists(tmp):
                os.unlink(tmp)
            raise
    return {"manifest": str(manifest), "changed": changed, "installLocation": VALUE}


def main(argv) -> int:
    args = [a for a in argv[1:] if not a.startswith("--")]
    if len(args) != 1:
        print(__doc__)
        return 2
    try:
        report = apply(Path(args[0]))
    except PatchError as e:
        print(f"ERROR: {e}", file=sys.stderr)
        return 1
    print("installLocation:", report)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

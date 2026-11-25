#!/usr/bin/env python3
"""Installs the Part 3B1 native SAF foundation into a generated Flutter project.

Why this exists: the repository has no android/ folder. CI runs
`flutter create` (build_app/) and then copies sources in. This script is the
extra CI step that adds the native Kotlin SAF files and registers the
platform channel in MainActivity.

Usage:  python3 tools/patch_android_saf.py build_app [--with-tests]

Safety:
  * idempotent: running it twice changes nothing the second time;
  * refuses to overwrite a MainActivity that is not the stock generated one
    (and is not already patched): it stops with an error instead;
  * never touches the manifest (SAF needs no manifest permission).
"""
import re
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
NATIVE = ROOT / "android_app" / "native"
SAF_PKG_PATH = Path("com/idrici/ai/saf")
MARKER = "SafChannelHandler"
JUNIT_LINE = 'testImplementation("junit:junit:4.13.2")'

MAIN_ACTIVITY_TEMPLATE = """package {package}

import android.content.Intent
import com.idrici.ai.saf.SafChannelHandler
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {{
    private var safHandler: SafChannelHandler? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {{
        super.configureFlutterEngine(flutterEngine)
        val handler = SafChannelHandler(this, flutterEngine.dartExecutor.binaryMessenger)
        handler.register()
        safHandler = handler
    }}

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {{
        safHandler?.onActivityResult(requestCode, resultCode, data)
        super.onActivityResult(requestCode, resultCode, data)
    }}

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {{
        safHandler?.dispose()
        safHandler = null
        super.cleanUpFlutterEngine(flutterEngine)
    }}
}}
"""

STOCK_BODY = re.compile(r"class\s+MainActivity\s*:\s*FlutterActivity\(\)\s*(\{\s*\})?")


class PatchError(Exception):
    pass


def find_main_activity(project: Path) -> Path:
    src = project / "android" / "app" / "src" / "main"
    kt = sorted(src.glob("**/MainActivity.kt")) if src.exists() else []
    java = sorted(src.glob("**/MainActivity.java")) if src.exists() else []
    if len(kt) == 1:
        return kt[0]
    if len(kt) > 1:
        raise PatchError(f"Several MainActivity.kt found: {kt}")
    if java:
        raise PatchError("MainActivity is Java; only the Kotlin template is supported.")
    raise PatchError(f"MainActivity.kt not found under {src}")


def patch_main_activity(path: Path) -> bool:
    """Returns True if the file was changed."""
    text = path.read_text(encoding="utf-8")
    if MARKER in text:
        return False
    package = re.search(r"^\s*package\s+([\w.]+)", text, re.M)
    if not package:
        raise PatchError("No package line in MainActivity.kt")
    body = "\n".join(
        line for line in text.splitlines()
        if line.strip() and not re.match(r"\s*(package|import)\s", line)
    ).strip()
    if not STOCK_BODY.fullmatch(body):
        raise PatchError(
            "MainActivity.kt is customised; refusing to overwrite it. "
            "Register SafChannelHandler by hand (see android_app/native/README.md)."
        )
    path.write_text(
        MAIN_ACTIVITY_TEMPLATE.format(package=package.group(1)), encoding="utf-8"
    )
    return True


def copy_tree(src: Path, dst: Path) -> list:
    dst.mkdir(parents=True, exist_ok=True)
    copied = []
    for f in sorted(src.glob("*.kt")):
        shutil.copyfile(f, dst / f.name)
        copied.append(f.name)
    if not copied:
        raise PatchError(f"No Kotlin files in {src}")
    return copied


def add_junit(project: Path) -> bool:
    app = project / "android" / "app"
    gradle = next((p for p in (app / "build.gradle.kts", app / "build.gradle") if p.exists()), None)
    if gradle is None:
        raise PatchError("android/app/build.gradle(.kts) not found")
    text = gradle.read_text(encoding="utf-8")
    if "junit:junit" in text:
        return False
    gradle.write_text(
        text.rstrip("\n") + "\n\ndependencies {\n    " + JUNIT_LINE + "\n}\n",
        encoding="utf-8",
    )
    return True


def apply(project: Path, native: Path = NATIVE, with_tests: bool = False) -> dict:
    main_activity = find_main_activity(project)
    main_dir = project / "android" / "app" / "src" / "main" / "kotlin" / SAF_PKG_PATH
    report = {"main_files": copy_tree(native / "kotlin" / SAF_PKG_PATH, main_dir)}
    report["main_activity_changed"] = patch_main_activity(main_activity)
    if with_tests:
        test_dir = project / "android" / "app" / "src" / "test" / "kotlin" / SAF_PKG_PATH
        report["test_files"] = copy_tree(native / "test" / SAF_PKG_PATH, test_dir)
        report["junit_added"] = add_junit(project)
    return report


def main(argv) -> int:
    args = [a for a in argv[1:] if not a.startswith("--")]
    if len(args) != 1:
        print(__doc__)
        return 2
    try:
        report = apply(Path(args[0]), with_tests="--with-tests" in argv)
    except PatchError as e:
        print(f"ERROR: {e}", file=sys.stderr)
        return 1
    print("SAF native foundation installed:", report)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

#!/usr/bin/env python3
"""Trim speech.cpp's build to the families named on the cmake command line.

speech.cpp's CMakeLists forces SPEECH_FAMILIES to every family in the
non-Emscripten branch. Replace that assignment with one that respects a
-DSPEECH_FAMILIES=... given at configure time, so the iOS build compiles
irodori-tts alone: less time, fewer places for an unfamiliar toolchain
to trip.
"""
import sys

path = sys.argv[1]
src = open(path).read()
old = "else()\n    set(SPEECH_FAMILIES ${SPEECH_ALL_FAMILIES})\nendif()"
new = ("else()\n"
       "    if (NOT DEFINED SPEECH_FAMILIES)\n"
       "        set(SPEECH_FAMILIES ${SPEECH_ALL_FAMILIES})\n"
       "    endif()\n"
       "endif()")
if old not in src:
    sys.exit("pattern not found in " + path)
open(path, "w").write(src.replace(old, new, 1))
print("trimmed:", path)

# --- Core ML app toolchain preparation (CI only) ---
# The workflow file predates the Core ML app and cannot be edited through
# the API, so the toolchain selection and the one-line package patch below
# live in this script, which CI already runs before the build steps.
import os, subprocess
if os.environ.get("GITHUB_ACTIONS"):
    def run(cmd):
        return subprocess.run(cmd, shell=True, capture_output=True, text=True)
    def ann(level, msg):
        print(f"::{level}::" + msg.replace("%", "%25").replace("\r", " ").replace("\n", " ")[:450], flush=True)
    import glob, re
    apps = sorted(glob.glob("/Applications/Xcode*.app"))
    ann("notice", "xcodes: " + " ".join(apps))
    def ver(a):
        m = re.search(r"Xcode[_ ]?(\d+)(?:\.(\d+))?", a)
        return (int(m.group(1)), int(m.group(2) or 0)) if m else (0, 0)
    newest = max(apps, key=ver) if apps else None
    if newest and ver(newest) >= (26, 0):
        os.environ["DEVELOPER_DIR"] = newest + "/Contents/Developer"
        with open(os.environ["GITHUB_ENV"], "a") as f:
            f.write(f"DEVELOPER_DIR={newest}/Contents/Developer\n")
        ann("notice", "selected " + newest)
    ann("notice", "xcode: " + run("xcodebuild -version").stdout.replace("\n", " "))
    run("brew install xcodegen >/dev/null 2>&1; xcodegen generate")
    # IrodoriTTSV5 v0.4.1 V5Tokenizer.swift:114 fails type inference on the
    # Xcodes available on this runner (16.4 and 26.3): String + Substring.
    # Resolve packages into the real DerivedData and apply the one-line
    # String(...) wrap to the checkout; the build step reuses it.
    run("xcodebuild -project NoaIrodori.xcodeproj -scheme NoaIrodori "
        "-derivedDataPath build/dd -resolvePackageDependencies")
    tok = "build/dd/SourcePackages/checkouts/irodori-tts-coreml/Sources/IrodoriTTSV5/V5Tokenizer.swift"
    if os.path.exists(tok):
        os.chmod(tok, 0o644)  # SPM checkouts are read-only
        t = open(tok).read()
        old = "return first.prefix + source[first.start..<last.end] + last.suffix"
        if old in t:
            open(tok, "w").write(t.replace(old,
                "return first.prefix + String(source[first.start..<last.end]) + last.suffix", 1))
            ann("notice", "patched V5Tokenizer String wrap")
        else:
            ann("warning", "V5Tokenizer pattern not found")
    else:
        ann("warning", "V5Tokenizer checkout missing")

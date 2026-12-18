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

# --- Temporary CI diagnostic (remove after the Core ML build is green) ---
# The workflow log is not readable without admin rights, so run the same
# XcodeGen + xcodebuild here once and surface the error lines as GitHub
# annotations. Always exits 0; the real build step still decides.
import os, subprocess
if os.environ.get("GITHUB_ACTIONS"):
    def run(cmd):
        return subprocess.run(cmd, shell=True, capture_output=True, text=True)
    def ann(level, msg):
        print(f"::{level}::" + msg.replace("%", "%25").replace("\r", " ").replace("\n", " ")[:450], flush=True)
    import glob, re
    apps = sorted(glob.glob("/Applications/Xcode*.app"))
    ann("notice", "diag xcodes: " + " ".join(apps))
    def ver(a):
        m = re.search(r"Xcode[_ ]?(\d+)(?:\.(\d+))?", a)
        return (int(m.group(1)), int(m.group(2) or 0)) if m else (0, 0)
    newest = max(apps, key=ver) if apps else None
    if newest and ver(newest) >= (26, 0):
        os.environ["DEVELOPER_DIR"] = newest + "/Contents/Developer"
        with open(os.environ["GITHUB_ENV"], "a") as f:
            f.write(f"DEVELOPER_DIR={newest}/Contents/Developer\n")
        ann("notice", "diag selected " + newest)
    ann("notice", "diag xcode: " + run("xcodebuild -version").stdout.replace("\n", " "))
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
    r = run("xcodebuild -project NoaIrodori.xcodeproj -scheme NoaIrodori "
            "-configuration Release -destination 'generic/platform=iOS' "
            "-derivedDataPath build/dd CODE_SIGNING_ALLOWED=NO "
            "CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= build")
    out = r.stdout + r.stderr
    ann("notice", f"diag xcodebuild exit={r.returncode} lines={len(out.splitlines())}")
    errs = [l.strip() for l in out.splitlines()
            if ("error:" in l or "Error:" in l or "BUILD FAILED" in l
                or "failed" in l.lower() and "resolve" in l.lower())]
    seen = []
    for e in errs:
        if e not in seen:
            seen.append(e)
    for e in seen[:8]:
        ann("error", e)
    if not seen:
        for l in out.splitlines()[-6:]:
            ann("warning", l.strip())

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

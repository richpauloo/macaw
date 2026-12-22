#!/bin/bash
# End-to-end checks: everything that doesn't need someone at the keyboard. Run it before
# opening a pull request, and after ./install.sh on a new macOS or chip.
#
#   scripts/smoke-test.sh              build build/Macaw.app and test it
#   scripts/smoke-test.sh --installed  test ~/Applications/Macaw.app and its running agent
#
# Needs the speech engine (scripts/setup-engine.sh). Speaks test sentences with `say`
# into files (nothing is played aloud). Takes a few minutes.
set -uo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO"
INSTALLED=0
[[ "${1:-}" == "--installed" ]] && INSTALLED=1
PY="$HOME/Library/Application Support/macaw/engine/venv/bin/python"
LOGS="$HOME/Library/Logs/macaw"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0
section() { printf '\n\033[1m%s\033[0m\n' "$*"; }
pass() { PASS=$((PASS + 1)); printf '  \033[32m✓\033[0m %s\n' "$*"; }
fail() { FAIL=$((FAIL + 1)); printf '  \033[31m✗ %s\033[0m\n' "$*"; }
check() { local what="$1"; shift; if "$@" >"$WORK/out" 2>&1; then pass "$what"; else fail "$what"; sed 's/^/      /' "$WORK/out" | tail -15; fi; }

[[ -x "$PY" ]] || { echo "The speech engine isn't set up: run scripts/setup-engine.sh first." >&2; exit 1; }

# Fraction of the expected words found in the heard text (order ignored).
recall() {
  "$PY" -I -c '
import re, sys
from collections import Counter
words = lambda s: re.findall(r"[a-z0-9]+", s.lower())
want, have = words(sys.argv[1]), Counter(words(sys.argv[2]))
found = 0
for w in want:
    if have[w] > 0:
        have[w] -= 1
        found += 1
print(f"{found / max(1, len(want)):.2f}")' "$1" "$2"
}
at_least() { "$PY" -I -c 'import sys; sys.exit(0 if float(sys.argv[1]) >= float(sys.argv[2]) else 1)' "$1" "$2"; }

# An English system voice for the test clips.
VOICES="$(say -v '?' 2>/dev/null | sed -E 's/^(.+[^ ]) +([a-z]{2}_[A-Z]{2,3}) +#.*/\1/')"
VOICE=""
for v in Samantha Alex Daniel Karen Moira Tessa Rishi Reed Eddy Flo Sandy Shelley; do
  grep -qx "$v" <<<"$VOICES" && { VOICE="$v"; break; }
done
speak() { say -v "$VOICE" -o "$1" --file-format=WAVE --data-format=LEI16@16000 "$2"; }

# ------------------------------------------------------------------------------
section "Unit and property tests"
check "swift test (DictateCore, including property tests)" swift test
check "Python engine protocol property tests" "$PY" -I Tests/engine/test_engine_protocol.py
check "shell scripts parse" bash -n install.sh uninstall.sh scripts/build.sh scripts/setup-engine.sh scripts/signing-identity.sh scripts/build-compact-model.sh

# ------------------------------------------------------------------------------
section "App bundle"
if (( INSTALLED )); then
  APP="$HOME/Applications/Macaw.app"
else
  # Signed ad hoc: a test build shouldn't ask for your signing key.
  check "scripts/build.sh" env CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}" scripts/build.sh
  APP="$REPO/build/Macaw.app"
fi
EXE="$APP/Contents/MacOS/macaw"
[[ -x "$EXE" ]] || { fail "no app at $APP"; exit 1; }
check "signature verifies (strict)" codesign --verify --strict --deep "$APP"
FLAGS="$(codesign -dv "$APP" 2>&1 | sed -n 's/^CodeDirectory.*flags=\(0x[0-9a-f]*\).*/\1/p')"
if (( (FLAGS & 0x10000) != 0 )); then pass "hardened runtime"; else fail "hardened runtime flag missing ($FLAGS)"; fi
ENT="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null | plutil -convert json -o - - 2>/dev/null)"
[[ "$ENT" == '{"com.apple.security.device.audio-input":true}' ]] && pass "only entitlement: microphone" || fail "entitlements: $ENT"
KB="$(/usr/libexec/PlistBuddy -c 'Print :MacawKernelBundle' "$APP/Contents/Info.plist" 2>/dev/null)"
OK=1
for f in Kernels.metal Alignment.metal Compact.metal; do
  WANT="$(/usr/libexec/PlistBuddy -c "Print :MacawKernelHashes:$f" "$APP/Contents/Info.plist" 2>/dev/null)"
  GOT="$(shasum -a 256 "$KB/$f" 2>/dev/null | cut -d' ' -f1)"
  [[ -n "$WANT" && "$WANT" == "$GOT" ]] || OK=0
done
(( OK )) && pass "Metal kernels match the hashes in Info.plist" || fail "Metal kernel hashes don't match ($KB)"
[[ -f "$APP/Contents/Resources/selftest.wav" ]] && pass "self-test clip bundled" || fail "no self-test clip"
check "macaw version" "$EXE" version
check "macaw doctor" "$EXE" doctor

# ------------------------------------------------------------------------------
section "Speech engine"
MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
if "$EXE" selftest >"$WORK/selftest" 2>&1; then pass "selftest (default engine)"; else fail "selftest (default engine)"; fi
sed 's/^/      /' "$WORK/selftest"
if [[ -x "$PY" ]]; then
  check "selftest --engine python (isolation and accuracy)" "$EXE" selftest --engine python
fi
if (( MAJOR >= 26 )); then
  check "selftest --engine metal" "$EXE" selftest --engine metal
else
  if "$EXE" selftest --engine metal >"$WORK/out" 2>&1; then fail "Metal engine should refuse macOS $MAJOR"
  elif grep -q "macOS 26" "$WORK/out"; then pass "Metal engine refuses macOS $MAJOR cleanly"
  else fail "Metal engine failed oddly on macOS $MAJOR"; sed 's/^/      /' "$WORK/out"; fi
fi

# The 132 MB model (opt-in, "model": "compact").
TINY="$HOME/.cache/cohere-metal/nano-tiny"
if (( MAJOR >= 26 )) && [[ -f "$TINY/weights.compact.bin" ]]; then
  check "selftest --engine compact (132 MB model)" "$EXE" selftest --engine compact
elif (( MAJOR >= 26 )); then
  pass "132 MB model not built (scripts/build-compact-model.sh); its own check skipped"
else
  if "$EXE" selftest --engine compact >"$WORK/out" 2>&1; then fail "the 132 MB model should refuse macOS $MAJOR"
  elif grep -q "macOS 26" "$WORK/out"; then pass "132 MB model refuses macOS $MAJOR cleanly"
  else fail "132 MB model failed oddly on macOS $MAJOR"; sed 's/^/      /' "$WORK/out"; fi
  if scripts/build-compact-model.sh >"$WORK/out" 2>&1; then fail "build-compact-model.sh should refuse macOS $MAJOR"
  elif grep -q "macOS 26" "$WORK/out" && [[ ! -d "$HOME/Library/Application Support/macaw/compact-build" ]]; then
    pass "build-compact-model.sh refuses macOS $MAJOR before downloading or building anything"
  else fail "build-compact-model.sh failed oddly on macOS $MAJOR"; sed 's/^/      /' "$WORK/out"; fi
fi

if [[ -z "$VOICE" ]]; then
  fail "no English system voice for the test clips (System Settings › Accessibility › Spoken Content)"
else
  SHORT="Please send the quarterly report to Maria before Thursday afternoon."
  LONG="Macaw is a small dictation tool for the Mac. You tap a key, say what you want to write, and tap the key again. The words appear wherever your cursor is, in any app. Everything happens on the computer itself: the recording is turned into text by a speech model running on the graphics chip, and the audio never leaves the machine. While you speak, a small window shows the words as they are recognised, a little behind your voice. Long dictations are split at natural pauses, so each update stays quick however long you talk. When you finish, only the last few seconds still need to be transcribed, which is why the final text arrives almost at once. If you change your mind, the escape key cancels everything and nothing is pasted. Your last few dictations stay in the menu for an hour, in memory only, in case you need one again."
  speak "$WORK/short.wav" "$SHORT"
  speak "$WORK/long.wav" "$LONG"
  "$PY" -I -c '
import struct, sys, random
r = random.Random(7)
def wav(path, samples):
    data = b"".join(struct.pack("<h", int(max(-1, min(1, s)) * 32767)) for s in samples)
    hdr = b"RIFF" + struct.pack("<I", 36 + len(data)) + b"WAVEfmt " + struct.pack("<IHHIIHH", 16, 1, 1, 16000, 32000, 2, 16) + b"data" + struct.pack("<I", len(data))
    open(path, "wb").write(hdr + data)
wav(sys.argv[1], [0.0] * 48000)
wav(sys.argv[2], [r.gauss(0, 0.05) for _ in range(48000)])
' "$WORK/silence.wav" "$WORK/noise.wav"

  for clip in short long; do
    EXPECT="$([[ $clip == short ]] && echo "$SHORT" || echo "$LONG")"
    if "$EXE" transcribe "$WORK/$clip.wav" >"$WORK/$clip.txt" 2>"$WORK/$clip.err"; then
      R="$(recall "$EXPECT" "$(cat "$WORK/$clip.txt")")"
      at_least "$R" 0.85 && pass "transcribe $clip clip: $R of words ($(grep -o '[0-9.]* s of audio in [0-9]* ms' "$WORK/$clip.err"))" \
                         || { fail "transcribe $clip clip: only $R of words"; sed 's/^/      /' "$WORK/$clip.txt"; }
    else
      fail "transcribe $clip clip"; sed 's/^/      /' "$WORK/$clip.err"
    fi
  done
  for clip in silence noise; do
    if "$EXE" transcribe "$WORK/$clip.wav" >"$WORK/$clip.txt" 2>"$WORK/$clip.err"; then
      N="$(wc -c <"$WORK/$clip.txt" | tr -d ' ')"
      (( N < 40 )) && pass "transcribe 3 s of $clip: (nearly) nothing ($N bytes)" || { fail "transcribe $clip produced $N bytes"; cat "$WORK/$clip.txt"; }
    else
      fail "transcribe $clip"; sed 's/^/      /' "$WORK/$clip.err"
    fi
  done

  # Asking for the 132 MB model must never cost a dictation: wherever it can't run,
  # the standard model transcribes instead.
  if "$EXE" transcribe "$WORK/short.wav" --model compact >"$WORK/compact.txt" 2>"$WORK/compact.err"; then
    R="$(recall "$SHORT" "$(cat "$WORK/compact.txt")")"
    at_least "$R" 0.85 && pass "transcribe --model compact: $R of words ($(sed -n 's/^engine: \(.*\) (loaded.*/\1/p' "$WORK/compact.err"))" \
                       || { fail "transcribe --model compact: only $R of words"; sed 's/^/      /' "$WORK/compact.txt"; }
  else
    fail "transcribe --model compact"; sed 's/^/      /' "$WORK/compact.err"
  fi

  if "$EXE" transcribe "$WORK/long.wav" --live --speed 2 >"$WORK/live.txt" 2>"$WORK/live.err"; then
    UPDATES="$(grep -c '^\[' "$WORK/live.txt")"
    FINAL="$(sed -n 's/^FINAL: //p' "$WORK/live.txt")"
    R="$(recall "$LONG" "$FINAL")"
    LAT="$(grep -o 'final text [0-9]* ms' "$WORK/live.err")"
    if (( UPDATES >= 10 )) && at_least "$R" 0.85; then pass "live text: $UPDATES updates, final $R of words, $LAT after the audio ended"
    else fail "live text: $UPDATES updates, final $R of words"; tail -5 "$WORK/live.txt" | sed 's/^/      /'; fi
  else
    fail "live transcription"; sed 's/^/      /' "$WORK/live.err"
  fi
fi

# ------------------------------------------------------------------------------
section "Helper robustness"
SCRIPT="$APP/Contents/Resources/macaw-engine.py"
# Garbage on stdin must end in one error line and a non-zero exit, not a hang or a traceback loop.
# (perl's alarm: macOS has no `timeout`.)
if out="$(printf '\xff\xff\xff\x7fgarbage' | env HOME="$HOME" HF_HUB_OFFLINE=1 perl -e 'alarm 180; exec @ARGV' "$PY" -I "$SCRIPT" 2>/dev/null)"; then
  fail "helper accepted a malformed request"
elif grep -q '"ready": true' <<<"$out" && grep -q '"error"' <<<"$out"; then
  pass "helper rejects a malformed request and exits"
else
  fail "helper on malformed input: $out"
fi

# ------------------------------------------------------------------------------
if (( INSTALLED )); then
  section "Running agent"
  AGENT_PID="$(pgrep -f "^$EXE\$" | head -1)"
  if [[ -z "$AGENT_PID" ]]; then
    fail "the agent isn't running"
  else
    pass "agent running (pid $AGENT_PID)"
    HELPER="$(pgrep -f "macaw-engine.py" | head -1)"
    if [[ -z "$HELPER" ]]; then
      pass "no Python helper (Metal engine, or not loaded yet)"
    else
      cat >"$WORK/inspect.swift" <<'SWIFT'
import Darwin
typealias R = @convention(c) (pid_t) -> pid_t
typealias S = @convention(c) (pid_t, UnsafePointer<CChar>?, Int32) -> Int32
let h = UnsafeMutableRawPointer(bitPattern: -2)
let pid = pid_t(CommandLine.arguments[1])!
let resp = unsafeBitCast(dlsym(h, "responsibility_get_pid_responsible_for_pid")!, to: R.self)(pid)
let sb = unsafeBitCast(dlsym(h, "sandbox_check")!, to: S.self)(pid, nil, 0)
print("\(resp == pid ? "own" : "shared") \(sb == 1 ? "sandboxed" : "unsandboxed")")
SWIFT
      if swiftc -O "$WORK/inspect.swift" -o "$WORK/inspect" 2>/dev/null; then
        [[ "$("$WORK/inspect" "$HELPER")" == "own sandboxed" ]] && pass "the agent's helper is sandboxed with its own privacy identity" \
          || fail "the agent's helper: $("$WORK/inspect" "$HELPER")"
      fi
      MARK="$(wc -l <"$LOGS/agent.log")"
      kill -9 "$HELPER"
      for _ in $(seq 1 60); do tail -n +"$((MARK + 1))" "$LOGS/agent.log" | grep -q "speech engine ready" && break; sleep 1; done
      tail -n +"$((MARK + 1))" "$LOGS/agent.log" | grep -q "speech engine ready" \
        && pass "the agent reloads its engine after the helper is killed" || fail "the agent didn't reload its engine"
    fi
  fi
fi

# ------------------------------------------------------------------------------
section "Privacy"
LEAK=0
for word in quarterly Thursday "graphics chip" "natural pauses"; do
  if grep -rqi "$word" "$LOGS" 2>/dev/null; then LEAK=1; fail "dictated words in the logs: \"$word\""; fi
done
(( LEAK )) || pass "no dictated text in $LOGS"
PERMS="$(find "$LOGS" "$HOME/Library/Application Support/macaw" -maxdepth 1 -perm -o=r 2>/dev/null | head -3)"
[[ -z "$PERMS" ]] && pass "logs and settings readable by you only" || fail "readable by others: $PERMS"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))

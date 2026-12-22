#!/bin/bash
# Optional: build cohere-metal's 132 MB version of Cohere Transcribe Nano for Macaw's
# Metal engine. It uses about a quarter of the GPU memory of the standard model (225 MB
# instead of 965 MB) at about the same speed, and makes about 1 more error in 1,000
# words on clean speech (about 3 more on noisy speech). It was tuned on English.
#
# Needs macOS 26 or later (the Metal engine; the build runs the model to calibrate it),
# scripts/setup-engine.sh done first, and Xcode's command line tools. Nobody publishes
# the 132 MB model ready-made, so it's built here from the standard one with cohere-metal's
# own tools (tools/build_compact.sh, then tools/build_tiny.sh) at the version Macaw pins:
#
#   1. Builds the cohere-metal command from a copy of the pinned checkout.
#   2. Downloads LibriSpeech dev-clean and dev-other (650 MB of read speech, CC BY 4.0)
#      to ~/.cache/librispeech for calibration, checked against pinned sizes and MD5s.
#   3. Builds the 200 MB model (~/.cache/cohere-metal/nano-compact), then the 132 MB one
#      (~/.cache/cohere-metal/nano-tiny). About 5 minutes after the downloads.
#
# Then set "model": "compact" in Macaw's settings (menu › Open Settings File) and
# restart Macaw. If the 132 MB model can't load or gets the self-test sentence wrong,
# Macaw uses the standard model instead.
#
#   --clean    delete this script's work folder and LibriSpeech afterwards (~2 GB)
set -euo pipefail
umask 077

REPO="$(cd "$(dirname "$0")/.." && pwd)"
SUPPORT="$HOME/Library/Application Support/macaw"
VENV="$SUPPORT/engine/venv"
SCRATCH="${MACAW_BUILD_DIR:-$SUPPORT/build}"
WORK="$SUPPORT/compact-build"
FULL="$HOME/.cache/cohere-metal/nano"
BASE="$HOME/.cache/cohere-metal/nano-compact"
TINY="$HOME/.cache/cohere-metal/nano-tiny"
LIBRI="$HOME/.cache/librispeech"

# LibriSpeech parts: name, bytes, MD5 (from https://www.openslr.org/resources/12/md5sum.txt).
PARTS=(
  "dev-clean 337926286 42e2234ba48799c1f50f24a7926300a1"
  "dev-other 314305928 c8d0bcc9cca99d4f8b62fcc847357931"
)

CLEAN=0
for arg in "$@"; do
  case "$arg" in
    --clean) CLEAN=1 ;;
    *) echo "usage: $0 [--clean]" >&2; exit 64 ;;
  esac
done

step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
note() { printf '    %s\n' "$*"; }
die() { printf '\033[31mbuild-compact-model.sh: %s\033[0m\n' "$*" >&2; exit 1; }

# Everything that can refuse does so before anything is downloaded or built.
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || die "this needs a Mac with Apple Silicon."
MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
(( MAJOR >= 26 )) || die "the 132 MB model runs on the Metal engine, which needs macOS 26 or later (this is macOS $MAJOR). Macaw uses the Python engine with the standard model here."
[[ -x "$VENV/bin/python" ]] || die "run scripts/setup-engine.sh first (no Python environment in $VENV)."
[[ -f "$FULL/weights.bin" ]] || die "run scripts/setup-engine.sh first (the standard model isn't exported to $FULL)."
xcrun --find cc >/dev/null 2>&1 || die "Xcode's command line tools are missing: run xcode-select --install"
FREE_GB=$(( $(df -k "$HOME" | awk 'NR==2 {print $4}') / 1024 / 1024 ))
(( FREE_GB >= 4 )) || die "only ${FREE_GB} GB free; this needs about 3 GB while it runs."

unset HF_HOME HF_HUB_CACHE HUGGINGFACE_HUB_CACHE HF_ENDPOINT HF_HUB_OFFLINE TRANSFORMERS_OFFLINE \
      TRANSFORMERS_CACHE PYTHONPATH PYTHONHOME PYTHONSTARTUP VIRTUAL_ENV CONDA_PREFIX XDG_CACHE_HOME \
      COHERE_METAL_DIR COHERE_METAL_COMPACT COHERE_METAL_TINY PYTHON

# ------------------------------------------------------------- cohere-metal
step "cohere-metal (pinned in Package.swift)"
OUT="$(cd "$REPO" && swift package resolve --scratch-path "$SCRATCH" 2>&1)" || { printf "%s\n" "$OUT" >&2; die "swift package resolve failed"; }
CM="$SCRATCH/checkouts/cohere-metal"
PIN="$(sed -n 's/.*revision: "\([0-9a-f]\{40\}\)".*/\1/p' "$REPO/Package.swift" | head -1)"
HEAD="$(git -C "$CM" rev-parse HEAD 2>/dev/null || true)"
[[ -n "$PIN" && "$HEAD" == "$PIN" ]] || die "the cohere-metal checkout ($HEAD) isn't the pinned revision ($PIN)"
[[ -f "$CM/tools/build_tiny.sh" && -f "$CM/tools/build_compact.sh" ]] || die "this cohere-metal has no tools/build_tiny.sh"
note "cohere-metal ${PIN:0:7}"

# A copy, so building in it never touches the checkout Macaw itself is built from.
mkdir -p "$WORK"
chmod 700 "$WORK"
rsync -a --delete --exclude .build --exclude .venv "$CM/" "$WORK/cohere-metal/"
ln -sfn "$VENV" "$WORK/cohere-metal/.venv"
note "building the cohere-metal command (a few minutes the first time)"
OUT="$(cd "$WORK/cohere-metal" && swift build -c release --product cohere-metal 2>&1)" || { printf "%s\n" "$OUT" | tail -30 >&2; die "building cohere-metal failed"; }

# ------------------------------------------------------------- LibriSpeech
step "Calibration speech (LibriSpeech)"
mkdir -p "$LIBRI"
for part in "${PARTS[@]}"; do
  read -r name bytes md5 <<<"$part"
  if [[ -d "$LIBRI/LibriSpeech/$name" ]]; then note "$name already here"; continue; fi
  TAR="$WORK/$name.tar.gz"
  if [[ ! -f "$TAR" || "$(stat -f %z "$TAR")" != "$bytes" ]]; then
    note "downloading $name ($(( bytes / 1000000 )) MB)"
    curl -fL --proto '=https' --tlsv1.2 --progress-bar -o "$TAR" "https://www.openslr.org/resources/12/$name.tar.gz" \
      || die "could not download LibriSpeech $name"
  fi
  [[ "$(stat -f %z "$TAR")" == "$bytes" ]] || { rm -f "$TAR"; die "LibriSpeech $name has the wrong size; not using it"; }
  [[ "$(md5 -q "$TAR")" == "$md5" ]] || { rm -f "$TAR"; die "LibriSpeech $name has the wrong checksum; not using it"; }
  tar -xzf "$TAR" -C "$LIBRI"
  [[ -d "$LIBRI/LibriSpeech/$name" ]] || die "LibriSpeech $name didn't unpack"
  rm -f "$TAR"
done

# ------------------------------------------------------------------- build
export TMPDIR="$WORK/tmp" PYTHON="$VENV/bin/python" COHERE_METAL_DIR="$FULL" COHERE_METAL_COMPACT="$BASE" COHERE_METAL_TINY="$TINY"
mkdir -p "$TMPDIR"
step "The 200 MB model (cohere-metal's tools/build_compact.sh)"
if [[ -f "$BASE/weights.compact.bin" && -f "$BASE/.macaw-pin" && "$(cat "$BASE/.macaw-pin")" == "$PIN" ]]; then
  note "already built in $BASE"
else
  (cd "$WORK/cohere-metal" && sh tools/build_compact.sh) || die "building the 200 MB model failed"
  echo "$PIN" >"$BASE/.macaw-pin"
fi
step "The 132 MB model (cohere-metal's tools/build_tiny.sh)"
(cd "$WORK/cohere-metal" && sh tools/build_tiny.sh) || die "building the 132 MB model failed"
[[ -f "$TINY/weights.compact.bin" && -f "$TINY/compact.json" ]] || die "the 132 MB model wasn't written to $TINY"
echo "$PIN" >"$TINY/.macaw-pin"
du -sh "$TINY" | awk '{print "    " $1 " in " $2}'

if (( CLEAN )); then
  step "Cleaning up"
  rm -rf "$WORK" "$LIBRI"
  note "deleted $WORK and $LIBRI"
fi

step "Done"
note "Use it: menu › Open Settings File, add  \"model\": \"compact\",  then menu › Restart Macaw."
note "Check it: ~/Applications/Macaw.app/Contents/MacOS/macaw selftest --engine compact"

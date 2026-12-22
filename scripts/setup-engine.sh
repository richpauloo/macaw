#!/bin/bash
# Set up Macaw's speech engine. Run once (install.sh does it for you); re-run to repair.
#
#   1. uv, a Python installer, at a pinned version (checksum-verified), unless it's
#      already in the engine folder.
#   2. A Python 3.12 environment with exactly the packages in
#      scripts/engine-requirements.lock: every version and file hash pinned.
#   3. Cohere Transcribe 2.0 Nano from Hugging Face (Apache-2.0, not gated) at a pinned
#      revision, exported to ~/.cache/cohere-metal/nano for the Metal engine.
#
# Downloads about 2.5 GB and needs about 3.5 GB of disk. After this, nothing Macaw does
# uses the network.
#
#   --force    re-export the model even if it's already there
#   --relock   (maintainers) regenerate engine-requirements.lock from .in
set -euo pipefail
umask 077

REPO="$(cd "$(dirname "$0")/.." && pwd)"
SUPPORT="$HOME/Library/Application Support/macaw"
ENGINE="$SUPPORT/engine"
VENV="$ENGINE/venv"
MODEL="$HOME/.cache/cohere-metal/nano"
SCRATCH="${MACAW_BUILD_DIR:-$SUPPORT/build}"
LOCK="$REPO/scripts/engine-requirements.lock"

MODEL_ID="CohereLabs/cohere-transcribe-2.0-nano"
MODEL_REVISION="d99838e261282b5198596c33d7a106ca66230ff0"
UV_VERSION="0.13.15"
UV_SHA256="fd5de59c5e2bb987ee79ecfc4176973a0ad0befa8a8833e2dbf09a17678a6c21"   # uv-aarch64-apple-darwin.tar.gz
UV="$ENGINE/uv-$UV_VERSION/uv"

FORCE=0
RELOCK=0
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    --relock) RELOCK=1 ;;
    *) echo "usage: $0 [--force] [--relock]" >&2; exit 64 ;;
  esac
done

step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
note() { printf '    %s\n' "$*"; }
warn() { printf '    \033[33m! %s\033[0m\n' "$*"; }
die() { printf '\033[31msetup-engine.sh: %s\033[0m\n' "$*" >&2; exit 1; }

[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || die "Macaw's speech engine needs a Mac with Apple Silicon."

# The model must land where Macaw reads it (the default Hugging Face cache), from the
# official hub. Packages may come from a mirror you configured: their hashes are pinned.
unset HF_HOME HF_HUB_CACHE HUGGINGFACE_HUB_CACHE HF_ENDPOINT HF_HUB_OFFLINE TRANSFORMERS_OFFLINE \
      TRANSFORMERS_CACHE PYTHONPATH PYTHONHOME PYTHONSTARTUP VIRTUAL_ENV CONDA_PREFIX XDG_CACHE_HOME

mkdir -p "$ENGINE"
chmod 700 "$SUPPORT" "$ENGINE"

# ------------------------------------------------------------------------ uv
step "Python installer (uv $UV_VERSION)"
if [[ ! -x "$UV" ]]; then
  TMP="$(mktemp -d)"
  trap 'rm -rf "$TMP"' EXIT
  note "downloading (~20 MB)"
  curl -fsSL --proto '=https' --tlsv1.2 -o "$TMP/uv.tar.gz" \
    "https://github.com/astral-sh/uv/releases/download/$UV_VERSION/uv-aarch64-apple-darwin.tar.gz" \
    || die "could not download uv; check your internet connection"
  GOT="$(shasum -a 256 "$TMP/uv.tar.gz" | cut -d' ' -f1)"
  [[ "$GOT" == "$UV_SHA256" ]] || die "uv's checksum is wrong ($GOT); not using it"
  tar -xzf "$TMP/uv.tar.gz" -C "$TMP"
  mkdir -p "$(dirname "$UV")"
  install -m 755 "$TMP/uv-aarch64-apple-darwin/uv" "$UV"
fi
note "$("$UV" --version)"

if (( RELOCK )); then
  step "Regenerating $(basename "$LOCK")"
  MACOSX_DEPLOYMENT_TARGET=15.0 "$UV" pip compile "$REPO/scripts/engine-requirements.in" -o "$LOCK" \
    --generate-hashes --python-version 3.12 --python-platform aarch64-apple-darwin --only-binary :all: --no-header --quiet
  note "done: review the diff, then run this script without --relock"
  exit 0
fi

# ------------------------------------------------------------- disk space
FREE_GB=$(( $(df -k "$HOME" | awk 'NR==2 {print $4}') / 1024 / 1024 ))
if [[ ! -x "$VENV/bin/python" ]] && (( FREE_GB < 5 )); then
  die "only ${FREE_GB} GB free; the speech engine needs about 3.5 GB (5 GB free to be safe)"
fi

# ------------------------------------------------------------- cohere-metal
step "Fetching cohere-metal (pinned in Package.swift)"
OUT="$(cd "$REPO" && swift package resolve --scratch-path "$SCRATCH" 2>&1)" || { printf "%s\n" "$OUT" >&2; die "swift package resolve failed"; }
CM="$SCRATCH/checkouts/cohere-metal"
[[ -f "$CM/tools/export.py" ]] || die "cohere-metal's export tool was not found in $CM"
note "cohere-metal $(git -C "$CM" rev-parse --short HEAD 2>/dev/null || echo "(checked out)")"

# --------------------------------------------------------------- Python
step "Python environment"
if [[ -x "$VENV/bin/python" ]] && ! file -L "$VENV/bin/python" | grep -q arm64; then
  note "replacing an environment that isn't arm64"
  rm -rf "$VENV"
fi
if [[ ! -x "$VENV/bin/python" ]]; then
  # uv's own CPython build (checksum-verified by uv), whatever Python you have or don't.
  "$UV" venv -q --managed-python --python cpython-3.12-macos-aarch64-none "$VENV"
fi
note "installing PyTorch, transformers and friends (first time: ~1 GB download, a few minutes)"
"$UV" pip install -q --python "$VENV/bin/python" --require-hashes --only-binary :all: -r "$LOCK" \
  || die "installing the engine's packages failed (see above)"
"$VENV/bin/python" -I -c '
import torch, transformers
print("    torch", torch.__version__, "· transformers", transformers.__version__,
      "· GPU (MPS):", "yes" if torch.backends.mps.is_available() else "NO")
'
chmod -R go-w "$VENV"

# ------------------------------------------------------------------ model
step "Speech model ($MODEL_ID)"
exported_revision() {
  "$VENV/bin/python" -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["config"].get("revision",""))' \
    "$MODEL/index.json" 2>/dev/null || true
}
if (( FORCE == 0 )) && [[ -f "$MODEL/weights.bin" && "$(exported_revision)" == "$MODEL_REVISION" ]]; then
  note "already exported in $MODEL (use --force to redo)"
else
  note "downloading revision ${MODEL_REVISION:0:12} (~1.7 GB) and exporting it (~0.9 GB)"
  SNAPSHOT="$(cd "$ENGINE" && "$VENV/bin/python" -I -c '
import sys
from huggingface_hub import snapshot_download
print(snapshot_download(sys.argv[1], revision=sys.argv[2], ignore_patterns=["tests/*"]))
' "$MODEL_ID" "$MODEL_REVISION" | tail -1)"
  [[ -d "$SNAPSHOT" && "$(basename "$SNAPSHOT")" == "$MODEL_REVISION" ]] || die "the model download failed"
  # From the engine folder, with -I, so nothing in this checkout is imported by accident.
  (cd "$ENGINE" && "$VENV/bin/python" -I "$CM/tools/export.py" --model-dir "$SNAPSHOT")
  [[ "$(exported_revision)" == "$MODEL_REVISION" ]] || die "the exported model isn't the pinned revision"
fi
du -sh "$MODEL" | awk '{print "    " $1 " in " $2}'

step "Done"
note "Check it with: ~/Applications/Macaw.app/Contents/MacOS/macaw selftest   (after ./install.sh)"

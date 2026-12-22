#!/bin/bash
# Remove Macaw and everything it created: the app, its LaunchAgent, settings, logs,
# build folder and Python environment. The speech model in ~/.cache (shared with the
# cohere-metal CLI and Hugging Face tools) is listed, not deleted.
set -uo pipefail

BUNDLE_ID="com.github.richpauloo.macaw"
LABEL="$BUNDLE_ID"
APP="$HOME/Applications/Macaw.app"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
SUPPORT="$HOME/Library/Application Support/macaw"
LOGS="$HOME/Library/Logs/macaw"

echo "Stopping Macaw…"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
EXE="$APP/Contents/MacOS/macaw"
for _ in $(seq 1 50); do pgrep -qf "^${EXE}\$" || break; sleep 0.1; done
pkill -TERM -f "^${EXE}\$" 2>/dev/null
sleep 1

# Only after it has stopped: revoking permissions from a running keyboard listener is
# what you should never do.
for service in Accessibility ListenEvent PostEvent Microphone; do
  tccutil reset "$service" "$BUNDLE_ID" >/dev/null 2>&1
done

rm -f "$PLIST"
rm -rf "$APP" "$SUPPORT" "$LOGS"
echo "Macaw has been removed."
# Shared caches: other tools may use them, so they're listed, not deleted.
for d in "$HOME/.cache/cohere-metal/nano" "$HOME/.cache/cohere-metal/nano-compact" "$HOME/.cache/cohere-metal/nano-tiny" \
         "$HOME/.cache/librispeech" "$HOME/.cache/huggingface/hub/models--CohereLabs--cohere-transcribe-2.0-nano"; do
  [[ -d "$d" ]] && echo "Still on disk (speech model or its calibration audio): $d ($(du -sh "$d" | cut -f1)); delete it if nothing else uses it."
done
for d in "$HOME/.cache/uv" "$HOME/.local/share/uv/python"; do
  [[ -d "$d" ]] && echo "uv's cache is in $d ($(du -sh "$d" | cut -f1)); delete it if you don't use uv otherwise."
done
if security find-certificate -c "macaw local signing" "$HOME/Library/Keychains/login.keychain-db" >/dev/null 2>&1; then
  echo "Its signing key is still in your keychain; delete it with: scripts/signing-identity.sh --remove"
fi

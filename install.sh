#!/bin/bash
# Install (or update) Macaw for the current user:
#   - sets up the local speech engine (scripts/setup-engine.sh; quick once it's done)
#   - builds Macaw.app from this checkout and installs it in ~/Applications
#   - starts it now and at every login (LaunchAgent)
# Re-run it after pulling changes. Nothing here needs sudo. Provided as is, without
# warranty (see LICENSE).
set -euo pipefail

REPO="$(cd "$(dirname "$0")" && pwd)"
BUNDLE_ID="com.github.richpauloo.macaw"
LABEL="$BUNDLE_ID"
APP_DIR="$HOME/Applications"
APP="$APP_DIR/Macaw.app"
EXE="$APP/Contents/MacOS/macaw"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

agent_running() { pgrep -qf "^${EXE}\$"; }   # the agent only; other roles have arguments
step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
note() { printf '    %s\n' "$*"; }
warn() { printf '    \033[33m! %s\033[0m\n' "$*"; }
die() { printf '\033[31minstall.sh: %s\033[0m\n' "$*" >&2; exit 1; }

[[ "$(uname -s)" == Darwin ]] || die "Macaw runs on macOS only."
(( $(sw_vers -productVersion | cut -d. -f1) >= 15 )) || die "macOS 15 (Sequoia) or later is required."
[[ "$(uname -m)" == arm64 ]] || die "Macaw transcribes on the Mac's GPU and needs Apple Silicon."
[[ $EUID -ne 0 ]] || die "Run this as yourself, not with sudo."

# ---------------------------------------------------------------- requirements
step "Checking requirements"
if ! xcrun --find swift >/dev/null 2>&1; then
  xcode-select --install >/dev/null 2>&1 || true
  die "Swift is missing. A window should have opened to install Apple's Command Line Tools: install them, then run ./install.sh again."
fi
# cohere-metal uses Metal 4, so building needs the macOS 26 SDK (Xcode 26 or Command
# Line Tools 26, which run on macOS 15.6 too). The app itself runs on macOS 15.
SDK="$(xcrun --show-sdk-version 2>/dev/null || echo 0)"
if (( ${SDK%%.*} < 26 )); then
  echo "The macOS SDK here is $SDK; building Macaw needs 26 or later. Update Apple's Command" >&2
  echo "Line Tools (System Settings › General › Software Update, or: softwareupdate --list)," >&2
  echo "or install Xcode 26+. Then run this again." >&2
  exit 1
fi
note "macOS $(sw_vers -productVersion), $(sysctl -n machdep.cpu.brand_string), Swift $(xcrun swift --version 2>/dev/null | head -1 | sed 's/^.*Swift version \([0-9.]*\).*$/\1/')"

# ------------------------------------------------------------- speech engine
if [[ -n "${MACAW_SKIP_ENGINE:-}" ]]; then
  warn "Speech engine skipped (MACAW_SKIP_ENGINE). Run scripts/setup-engine.sh before dictating."
else
  step "Speech engine (the first time: ~2.5 GB download, 5-15 minutes)"
  "$REPO/scripts/setup-engine.sh"
fi

# ---------------------------------------------------------------------- build
step "Building"
note "The first build downloads and compiles cohere-metal (a few minutes)."
"$REPO/scripts/build.sh"
NEW_APP="$REPO/build/Macaw.app"
# The designated requirement is what macOS checks permissions against: for an ad-hoc
# build it is the exact code, for a build signed with an identity it is that identity.
# codesign prints an implicit requirement, such as an ad-hoc build's, as a comment line
# ("# designated => cdhash H…"), so the "# " is optional.
designated() { codesign -d -r- "$1" 2>/dev/null | sed -n -E 's/^(# )?designated => //p'; }
NEW_REQ="$(designated "$NEW_APP")"
OLD_REQ=""
HAD_APP=0
if [[ -d "$APP" ]]; then
  HAD_APP=1
  OLD_REQ="$(designated "$APP" || true)"
fi

# ---------------------------------------------------------------------- stop
step "Stopping any running Macaw"
launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null && note "stopped the LaunchAgent" || true
for _ in $(seq 1 50); do agent_running || break; sleep 0.1; done
if agent_running; then
  # An agent the LaunchAgent didn't start (e.g. run by hand).
  pkill -TERM -f "^${EXE}\$" 2>/dev/null || true
  sleep 1
fi

# -------------------------------------------------------------------- install
step "Installing $APP"
mkdir -p "$APP_DIR"
rm -rf "$APP"
ditto "$NEW_APP" "$APP"
codesign --verify --strict "$APP"
"$LSREGISTER" -f "$APP" >/dev/null 2>&1 || true
if [[ -n "$NEW_REQ" && "$OLD_REQ" == "$NEW_REQ" ]]; then
  note "Same signing identity: the permissions you granted carry over."
else
  # Grants made to any other build (or to a copy deleted by hand) don't apply to this one,
  # yet System Settings would still show them switched on. Clear Macaw's entries
  # so macOS asks again instead of silently not working. On a first install, a no-op.
  for service in Accessibility ListenEvent PostEvent Microphone; do
    tccutil reset "$service" "$BUNDLE_ID" >/dev/null 2>&1 || true
  done
  if (( HAD_APP )); then
    note "This build is a new app to macOS, so it will ask for its permissions again."
    if [[ "$NEW_REQ" == cdhash* ]]; then
      note "(To keep them across updates: scripts/signing-identity.sh, then ./install.sh.)"
    fi
  fi
fi

# ---------------------------------------------------------------------- start
step "Starting Macaw (and at every login)"
mkdir -p "$(dirname "$PLIST")"
cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$EXE</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>ProcessType</key><string>Interactive</string>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>AssociatedBundleIdentifiers</key><array><string>$BUNDLE_ID</string></array>
</dict>
</plist>
PLIST
chmod 644 "$PLIST"
plutil -lint "$PLIST" >/dev/null
launchctl bootstrap "$DOMAIN" "$PLIST"
for _ in $(seq 1 50); do agent_running && break; sleep 0.1; done
agent_running && note "running" || warn "it did not start; see ~/Library/Logs/macaw/agent.log"

"$EXE" selftest | sed 's/^/    /' || warn "the self-test failed; see above, and run: $EXE doctor"

cat <<'MSG'

Almost done
  1. Allow Macaw when macOS asks:
       Microphone      at your first dictation (audio stays on this Mac)
       Accessibility   System Settings › Privacy & Security › Accessibility › Macaw
                       (so it can paste where your cursor is)
     For the fn double tap also turn on Input Monitoring for Macaw, and set
     System Settings › Keyboard › "Press 🌐 key to" › Do Nothing.
     Control+period works without either (change it in the menu: Change Shortcut…).
  2. Click in any text field, press Control+period (or double-tap fn), speak, and
     press it again. Esc cancels. Your last few dictations are in the menu-bar menu.

Not working? Run:  ~/Applications/Macaw.app/Contents/MacOS/macaw doctor
MSG

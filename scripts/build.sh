#!/bin/bash
# Build build/Macaw.app: a release build of the single Macaw binary in
# an app bundle, signed with the hardened runtime.
#
# Signing: macOS ties the Accessibility, Input Monitoring and Microphone grants to the
# app's signature.
#   - With "macaw local signing" in your keychain (scripts/signing-identity.sh),
#     builds are signed with it and keep their permissions across updates.
#   - Otherwise builds are signed ad hoc: each one is a new app to macOS, so after an
#     update you grant the permissions again (install.sh resets them for you).
#   - CODESIGN_IDENTITY="Some Identity" picks any other identity.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO"

BUNDLE_ID="com.github.richpauloo.macaw"
VERSION="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/DictateCore/Product.swift)"
DECLARED_ID="$(sed -n 's/.*static let bundleIdentifier = "\(.*\)".*/\1/p' Sources/DictateCore/Product.swift)"
if [[ "$DECLARED_ID" != "$BUNDLE_ID" ]]; then
  echo "build.sh: bundle id mismatch ($DECLARED_ID vs $BUNDLE_ID)" >&2
  exit 1
fi
LOCAL_IDENTITY="macaw local signing"
if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
  IDENTITY="$CODESIGN_IDENTITY"
elif security find-certificate -c "$LOCAL_IDENTITY" "$HOME/Library/Keychains/login.keychain-db" >/dev/null 2>&1; then
  IDENTITY="$LOCAL_IDENTITY"
else
  IDENTITY="-"
fi

if ! xcrun --find swift >/dev/null 2>&1; then
  echo "Swift is not installed. Install the Xcode Command Line Tools: xcode-select --install" >&2
  exit 1
fi

# The release build runs in Macaw's own folder, not in this checkout: cohere-metal finds
# its GPU kernels in the folder it was built in (SwiftPM's Bundle.module), so that must
# outlive the checkout. ./uninstall.sh removes it.
SUPPORT="$HOME/Library/Application Support/macaw"
SCRATCH="${MACAW_BUILD_DIR:-$SUPPORT/build}"
mkdir -p "$SCRATCH"
chmod 700 "$SUPPORT"

# cohere-metal uses Metal 4, so building needs the macOS 26 SDK (Xcode 26 or Command
# Line Tools 26, which run on macOS 15.6 too). The app itself runs on macOS 15.
SDK="$(xcrun --show-sdk-version 2>/dev/null || echo 0)"
if (( ${SDK%%.*} < 26 )); then
  echo "The macOS SDK here is $SDK; building Macaw needs 26 or later. Update Apple's Command" >&2
  echo "Line Tools (System Settings › General › Software Update, or: softwareupdate --list)," >&2
  echo "or install Xcode 26+. Then run this again." >&2
  exit 1
fi

echo "Building Macaw ${VERSION}…"
# The first build fetches cohere-metal, pinned in Package.swift.
set +e
OUT="$(swift build -c release --product macaw --scratch-path "$SCRATCH" 2>&1)"
STATUS=$?
set -e
if (( STATUS != 0 )); then
  printf '%s\n' "$OUT" >&2
  echo "build.sh: the build failed" >&2
  exit 1
fi
BIN_DIR="$(swift build -c release --scratch-path "$SCRATCH" --show-bin-path)"
BIN="$BIN_DIR/macaw"

APP="$REPO/build/Macaw.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/macaw"
chmod 755 "$APP/Contents/MacOS/macaw"
cp "$REPO/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"   # from scripts/make-icon.swift
# The Python fallback engine's helper (run by the venv from scripts/setup-engine.sh).
cp "$REPO/Resources/macaw-engine.py" "$APP/Contents/Resources/macaw-engine.py"
# cohere-metal's GPU kernels stay in the build folder (see above). Their SHA-256 goes in
# Info.plist, inside the signature: Macaw checks them before the Metal engine uses them.
KERNELS="$BIN_DIR/cohere-metal_CohereMetal.bundle"
xml_escape() { local s="${1//&/&amp;}"; s="${s//</&lt;}"; printf '%s' "${s//>/&gt;}"; }
KERNEL_HASHES=""
for f in Kernels.metal Alignment.metal Compact.metal; do
  [[ -f "$KERNELS/$f" ]] || { echo "build.sh: cohere-metal's $f is missing from $KERNELS" >&2; exit 1; }
  KERNEL_HASHES+="    <key>$f</key><string>$(shasum -a 256 "$KERNELS/$f" | cut -d' ' -f1)</string>"$'\n'
done

# The engine self-test: a known sentence, spoken by an English system voice. Without one,
# the app simply skips the self-test.
SELFTEST_TEXT="The quick brown fox jumps over the lazy dog."
VOICES="$(say -v '?' 2>/dev/null | sed -E 's/^(.+[^ ]) +([a-z]{2}_[A-Z]{2,3}) +#.*/\1/' || true)"
VOICE=""
for v in Samantha Alex Daniel Karen Moira Tessa Rishi Reed Eddy Flo Sandy Shelley; do
  if grep -qx "$v" <<<"$VOICES"; then VOICE="$v"; break; fi
done
if [[ -n "$VOICE" ]] && say -v "$VOICE" -o "$APP/Contents/Resources/selftest.wav" --file-format=WAVE \
     --data-format=LEI16@16000 "$SELFTEST_TEXT" 2>/dev/null; then
  :
else
  rm -f "$APP/Contents/Resources/selftest.wav"
  echo "build.sh: no English system voice; the engine self-test is skipped" >&2
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>Macaw</string>
  <key>CFBundleDisplayName</key><string>Macaw</string>
  <key>CFBundleExecutable</key><string>macaw</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHumanReadableCopyright</key><string>MIT License. Provided as is, without warranty.</string>
  <key>MacawKernelBundle</key><string>$(xml_escape "$KERNELS")</string>
  <key>MacawKernelHashes</key>
  <dict>
$KERNEL_HASHES  </dict>
  <key>MacawSelfTestText</key><string>$SELFTEST_TEXT</string>
  <key>NSMicrophoneUsageDescription</key><string>Macaw records while you dictate (from your shortcut until you press it again) and transcribes on this Mac. Audio never leaves your computer.</string>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# Hardened runtime: no injected libraries, no DYLD_* variables, no debugger attach.
# One entitlement: microphone input (see scripts/macaw.entitlements).
if [[ "$IDENTITY" != "-" ]]; then
  echo "Signing with \"$IDENTITY\". macOS asks to use its key: enter your login password"
  echo "and click Allow (not Always Allow)."
fi
if ! SIGN_OUT="$(codesign --force --sign "$IDENTITY" --options runtime --timestamp=none \
      --entitlements "$REPO/scripts/macaw.entitlements" \
      --identifier "$BUNDLE_ID" "$APP" 2>&1)"; then
  printf '%s\n' "$SIGN_OUT" >&2
  echo "build.sh: signing failed" >&2
  exit 1
fi
codesign --verify --strict "$APP"
ENTITLEMENTS="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null | plutil -convert json -o - - 2>/dev/null || true)"
if [[ "$ENTITLEMENTS" != '{"com.apple.security.device.audio-input":true}' ]]; then
  echo "build.sh: unexpected entitlements: $ENTITLEMENTS" >&2
  exit 1
fi

FLAGS="$(codesign -dv "$APP" 2>&1 | sed -n 's/^CodeDirectory.*flags=\(0x[0-9a-f]*\).*/\1/p')"
if (( (FLAGS & 0x10000) == 0 )); then
  echo "build.sh: the hardened runtime flag is missing" >&2
  exit 1
fi
CDHASH="$(codesign -dv --verbose=4 "$APP" 2>&1 | sed -n 's/^CDHash=//p' | cut -c1-16)"
echo "Built $APP (cdhash ${CDHASH}…, $([[ "$IDENTITY" == "-" ]] && echo "ad-hoc" || echo "signed with $IDENTITY"))"

#!/bin/bash
# Builds this checkout in Release, signs it with the local Apple Development certificate and
# replaces /Applications/Nook.app. The app being replaced is kept as a zip, and the tab state
# is copied aside, so one bad build can be undone by unzipping the previous app.
#
#   scripts/install-local.sh            build, sign, swap, relaunch
#   scripts/install-local.sh --build    build and sign only; leaves the installed app alone
set -euo pipefail

check_metal_toolchain() {
  if xcrun metal -v >/dev/null 2>&1 &&
    xcrun --find metallib >/dev/null 2>&1 &&
    xcrun --find metal-nm >/dev/null 2>&1; then
    return 0
  fi

  {
    echo "The Metal Toolchain is unavailable for the active Xcode:"
    xcodebuild -version || true
    xcodebuild -showComponent MetalToolchain || true
    echo "Install it with: xcodebuild -downloadComponent MetalToolchain"
  } >&2
  exit 1
}

verify_onboarding_metallib() {
  local metallib="$1/Contents/Resources/default.metallib"
  if [ ! -f "$metallib" ]; then
    echo "Missing onboarding shader library: $metallib" >&2
    exit 1
  fi

  if ! xcrun metal-nm "$metallib" | awk '$NF == "transitionReveal" { found = 1 } END { exit !found }'; then
    echo "Could not verify the transitionReveal shader in $metallib" >&2
    exit 1
  fi
}

if [ "${NOOK_INSTALL_LOCAL_SOURCE_ONLY:-}" = 1 ]; then
  return 0 2>/dev/null || exit 0
fi

cd "$(dirname "$0")/.."
REPO=$PWD
APP=/Applications/Nook.app
BUILT=$REPO/build/Build/Products/Release/Nook.app
STAGED=$REPO/build/staged/Nook.app
BACKUPS=$HOME/Applications/Backups
STATE="$HOME/Library/Application Support/com.gstudios.nook"

check_metal_toolchain

# The team id differs from upstream's, so the project's automatic signing cannot be used:
# build unsigned, then sign by hand with the entitlements the release ships with.
IDENTITY=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
[ -n "$IDENTITY" ] || { echo "No Apple Development signing identity in the keychain" >&2; exit 1; }

echo "Building $(git rev-parse --short HEAD)"
xcodebuild -scheme Nook -configuration Release -arch arm64 -derivedDataPath build \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO \
  >build/install-local.log 2>&1 || { grep -E "error:" build/install-local.log | tail -20 >&2; exit 1; }

rm -rf "$REPO/build/staged"
mkdir -p "$REPO/build/staged"
ditto "$BUILT" "$STAGED"
verify_onboarding_metallib "$STAGED"

# Nested code first, deepest first, then the app itself with its entitlements.
find "$STAGED/Contents" -depth \
  \( -name "*.xpc" -o -name "*.app" -o -name "*.framework" -o -name "*.dylib" -o -name "*.bundle" -o -name "Autoupdate" \) \
  -exec codesign --force --options runtime --sign "$IDENTITY" {} \; 2>/dev/null
codesign --force --options runtime --entitlements "$REPO/Nook/Nook-CI.entitlements" --sign "$IDENTITY" "$STAGED" 2>/dev/null
codesign --verify --deep --strict "$STAGED"
echo "Signed build at $STAGED"

[ "${1:-}" = "--build" ] && exit 0

# Only the installed app is quit. Other copies (an untouched release, a test build with its own
# state) share the name and bundle id, so the process is found by its path and quit by its pid.
# awk reads ps to the end: exiting early would kill ps with SIGPIPE and fail the script under pipefail.
installed_pid() { ps -axo pid=,comm= | awk -v bin="$APP/Contents/MacOS/Nook" '$2 == bin && !found {print $1; found = 1}'; }
PID=$(installed_pid)
if [ -n "$PID" ]; then
  osascript -l JavaScript -e "ObjC.import('AppKit'); \$.NSRunningApplication.runningApplicationWithProcessIdentifier($PID).terminate" >/dev/null
  for _ in $(seq 1 20); do [ -z "$(installed_pid)" ] && break; /bin/sleep 0.5; done
  [ -n "$(installed_pid)" ] && { echo "Nook did not quit; nothing was replaced" >&2; exit 1; }
fi

mkdir -p "$BACKUPS"
STAMP=$(date +%Y%m%d-%H%M%S)
ditto "$STATE/Tabs" "$BACKUPS/Nook-Tabs-$STAMP"
if [ -d "$APP" ]; then
  ditto -c -k --keepParent "$APP" "$BACKUPS/Nook-app-$STAMP.zip"
  rm -rf "$APP"
fi
ditto "$STAGED" "$APP"
codesign --verify --deep --strict "$APP"

# Keep only the three newest backups of each kind.
ls -dt "$BACKUPS"/Nook-app-*.zip 2>/dev/null | tail -n +4 | while read -r old; do rm -f "$old"; done
ls -dt "$BACKUPS"/Nook-Tabs-2* 2>/dev/null | tail -n +4 | while read -r old; do rm -rf "$old"; done

open "$APP"
echo "Installed $(git rev-parse --short HEAD); previous app saved as $BACKUPS/Nook-app-$STAMP.zip"

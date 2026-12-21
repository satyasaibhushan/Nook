#!/bin/bash
set -euo pipefail

scripts_dir=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/nook-install-metal.XXXXXX")
trap 'rm -rf "$work"' EXIT

cat >"$work/xcrun" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >>"$XCRUN_LOG"
case "$*" in
  'metal -v') [ "${MISSING_TOOL:-}" != metal ] ;;
  '--find metal') exit 0 ;;
  '--find metallib') [ "${MISSING_TOOL:-}" != metallib ] ;;
  '--find metal-nm') [ "${MISSING_TOOL:-}" != metal-nm ] ;;
  'metal-nm '*)
    [ "$#" -eq 2 ] && [ -f "$2" ] || exit 2
    printf '00000000 T %s\n' "$SHADER_SYMBOL"
    ;;
  *) exit 2 ;;
esac
STUB

cat >"$work/xcodebuild" <<'STUB'
#!/bin/bash
case "$*" in
  '-version') printf 'Xcode 26.2\nBuild version 17C52\n' ;;
  '-showComponent MetalToolchain')
    echo 'Metal Toolchain summary'
    exit "${COMPONENT_STATUS:-0}"
    ;;
  *) exit 2 ;;
esac
STUB
chmod +x "$work/xcrun" "$work/xcodebuild"

export PATH="$work:/usr/bin:/bin"
export XCRUN_LOG="$work/xcrun.log"
NOOK_INSTALL_LOCAL_SOURCE_ONLY=1 source "$scripts_dir/install-local.sh"

expect_failure() {
  local expected=$1 status=0
  shift
  ( "$@" ) >"$work/stdout" 2>"$work/stderr" || status=$?
  if [ "$status" -ne 1 ] || ! grep -Fq "$expected" "$work/stderr"; then
    printf 'Expected %s to exit 1 and report %s on stderr (exit %s)\n' "$*" "$expected" "$status" >&2
    cat "$work/stderr" >&2
    exit 1
  fi
}

MISSING_TOOL= check_metal_toolchain
if [ "$(cat "$XCRUN_LOG")" != $'metal -v\n--find metallib\n--find metal-nm' ]; then
  echo 'Expected the Metal compiler, linker and symbol tool to be checked' >&2
  exit 1
fi

: >"$XCRUN_LOG"
MISSING_TOOL=metal COMPONENT_STATUS=2 expect_failure 'xcodebuild -downloadComponent MetalToolchain' check_metal_toolchain
grep -Fq 'Xcode 26.2' "$work/stderr"
grep -Fq 'Build version 17C52' "$work/stderr"
grep -Fq 'Metal Toolchain summary' "$work/stderr"
if [ "$(cat "$XCRUN_LOG")" != 'metal -v' ]; then
  echo 'Expected preflight to stop when the Metal compiler failed' >&2
  exit 1
fi

for tool in metallib metal-nm; do
  MISSING_TOOL=$tool expect_failure 'xcodebuild -downloadComponent MetalToolchain' check_metal_toolchain
done

app="$work/Staged Nook.app"
mkdir -p "$app/Contents/Resources"
expect_failure 'Missing onboarding shader library' verify_onboarding_metallib "$app"
touch "$app/Contents/Resources/default.metallib"
SHADER_SYMBOL=transitionRevealExtra expect_failure 'Could not verify the transitionReveal shader' verify_onboarding_metallib "$app"
SHADER_SYMBOL=transitionReveal verify_onboarding_metallib "$app"

echo 'Metal installer checks passed'

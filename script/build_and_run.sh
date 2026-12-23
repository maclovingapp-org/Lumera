#!/bin/zsh
# Builds Lumera (Release, arm64), stages it into build/stage/Lumera.app, verifies the bundle
# and launches it. Builds sign with Apple Development. Nothing is uploaded or
# notarized here; Macloving releases use the shared release script.
#
# Usage: script/build_and_run.sh [--verify] [--ui-tests] [--no-launch] [--debug]
#   --verify     also run the engine tests (unit, golden-image, round-trip, malformed-input,
#                performance budgets, on-device model when available) before staging
#   --ui-tests   also run the XCUITest suite; macOS asks once to allow UI automation
#   --no-launch  build, stage and verify only
#   --debug      build the Debug configuration instead of Release
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

VERIFY=0; UITESTS=0; LAUNCH=1; CONFIG=Release
for arg in "$@"; do
  case "$arg" in
    --verify) VERIFY=1 ;;
    --ui-tests) UITESTS=1 ;;
    --no-launch) LAUNCH=0 ;;
    --debug) CONFIG=Debug ;;
    -h|--help) sed -n 2,12p "$0"; exit 0 ;;
    *) echo "error: unknown option $arg" >&2; exit 2 ;;
  esac
done

fail() { echo "error: $*" >&2; exit 1; }
step() { print -P "%F{cyan}==>%f $*"; }

# 1. Project detection.
[[ -f project.yml ]] || fail "project.yml not found in $ROOT"
[[ "$(uname -m)" == "arm64" ]] || fail "Lumera builds for Apple silicon (arm64) only"
command -v xcodebuild >/dev/null || fail "xcodebuild not found; install Xcode"
if command -v xcodegen >/dev/null; then
  step "Generating Lumera.xcodeproj from project.yml"
  xcodegen generate --quiet
elif [[ ! -d Lumera.xcodeproj ]]; then
  fail "Lumera.xcodeproj is missing and xcodegen is not installed (brew install xcodegen)"
fi

# 2. SDK: prefer the macOS 26 SDK; otherwise use the newest installed macOS SDK, which still
#    builds against the macOS 26.0 deployment target set in Config/Version.xcconfig.
SDK="$(xcodebuild -showsdks 2>/dev/null | awk '/-sdk macosx26/ {print $NF}' | tail -1)"
[[ -n "$SDK" ]] || SDK="$(xcodebuild -showsdks 2>/dev/null | awk '/-sdk macosx/ {print $NF}' | sort -V | tail -1)"
[[ -n "$SDK" ]] || fail "no macOS SDK found"
DEPLOY="$(awk -F' = ' '/^MACOSX_DEPLOYMENT_TARGET/ {print $2}' Config/Version.xcconfig)"
[[ "$DEPLOY" == 26.* ]] || fail "MACOSX_DEPLOYMENT_TARGET must be 26.x (found '$DEPLOY')"
step "SDK $SDK · deployment target macOS $DEPLOY · $CONFIG · arm64"

# 3. Stop any running instance so the fresh build is what launches.
if pgrep -x Lumera >/dev/null; then
  step "Stopping running Lumera"
  osascript -e 'tell application id "com.macloving.lumera" to quit' >/dev/null 2>&1 || true
  for _ in {1..20}; do pgrep -x Lumera >/dev/null || break; sleep 0.25; done
  pkill -x Lumera 2>/dev/null || true
fi

DD="$ROOT/build/DD"
LOG="$ROOT/build/logs"; mkdir -p "$LOG"
XCB=(xcodebuild -allowProvisioningUpdates -project Lumera.xcodeproj -sdk "$SDK" -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DD" ARCHS=arm64 ONLY_ACTIVE_ARCH=YES)

# 4. Optional verification.
if (( VERIFY )); then
  step "Running engine tests (log: build/logs/test.log)"
  if ! "${XCB[@]}" -scheme LumeraKit -configuration Debug test >"$LOG/test.log" 2>&1; then
    grep -E "error:|✘|encountered an error" "$LOG/test.log" | head -40 >&2 || true
    fail "tests failed; see build/logs/test.log"
  fi
  grep -E "Test run with [0-9]+ tests" "$LOG/test.log" | tail -1 || true
fi
if (( UITESTS )); then
  step "Running UI tests (log: build/logs/uitest.log)"
  if ! "${XCB[@]}" -scheme Lumera -configuration Debug test -only-testing:LumeraUITests >"$LOG/uitest.log" 2>&1; then
    grep -E "error:|failed|encountered an error" "$LOG/uitest.log" | head -20 >&2 || true
    fail "UI tests failed; see build/logs/uitest.log (allow UI automation when macOS asks)"
  fi
  grep -E "Executed [0-9]+ tests" "$LOG/uitest.log" | tail -1 || true
fi

# 5. Build.
step "Building ($CONFIG) (log: build/logs/build.log)"
if ! "${XCB[@]}" -scheme Lumera -configuration "$CONFIG" build >"$LOG/build.log" 2>&1; then
  grep -E "error:" "$LOG/build.log" | sort -u | head -40 >&2 || true
  fail "build failed; see build/logs/build.log"
fi
BUILT="$DD/Build/Products/$CONFIG/Lumera.app"
[[ -d "$BUILT" ]] || fail "build succeeded but $BUILT is missing"

# 6. Stage.
STAGE="$ROOT/build/stage"
APP="$STAGE/Lumera.app"
step "Staging to $APP"
mkdir -p "$STAGE"
[[ -d "$APP" ]] && rm -rf -- "$APP"
ditto "$BUILT" "$APP"

# 7. Verify the staged bundle.
step "Verifying bundle"
PL="$APP/Contents/Info.plist"
[[ -f "$PL" ]] || fail "Info.plist missing"
plutil -lint -s "$PL" || fail "Info.plist is not valid"
bid="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PL")"
ver="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PL")"
bld="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PL")"
exe="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$PL")"
minos="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PL" 2>/dev/null || echo '?')"
[[ "$bid" == "com.macloving.lumera" ]] || fail "unexpected bundle identifier '$bid'"
[[ -x "$APP/Contents/MacOS/$exe" ]] || fail "executable $exe missing"
lipo -archs "$APP/Contents/MacOS/$exe" | grep -q arm64 || fail "executable is not arm64"
[[ -d "$APP/Contents/Frameworks/LumeraKit.framework" ]] || fail "LumeraKit.framework not embedded"
[[ -f "$APP/Contents/Frameworks/LumeraKit.framework/Resources/LumeraKernels.cimetal" ]] || fail "Core Image kernel source missing"
for ext in LumeraQuickLook LumeraThumbnail; do
  [[ -d "$APP/Contents/PlugIns/$ext.appex" ]] || fail "$ext.appex not embedded"
done
codesign --verify --deep --strict "$APP" 2>"$LOG/codesign.txt" || fail "code signature invalid (see build/logs/codesign.txt)"
sig="$(codesign -dv "$APP" 2>&1 | awk -F= '/^Signature/ {print $2}')"
echo "   Lumera $ver · $bid · min macOS $minos · signature: ${sig:-unknown} (local build, not notarized)"

# 8. Startup smoke test: loads frameworks, compiles the Core Image kernels, renders a template, exits.
step "Smoke-testing startup"
SMOKE="$LOG/smoke.txt"
"$APP/Contents/MacOS/$exe" -LumeraSmokeTest YES -ApplePersistenceIgnoreState YES >"$SMOKE" 2>&1 &
spid=$!
for _ in {1..120}; do kill -0 $spid 2>/dev/null || break; sleep 0.25; done
if kill -0 $spid 2>/dev/null; then kill $spid 2>/dev/null; fail "startup smoke test timed out (see build/logs/smoke.txt)"; fi
wait $spid 2>/dev/null || true
grep -q "^LUMERA_SMOKE_OK" "$SMOKE" || { head -20 "$SMOKE" >&2; fail "startup smoke test failed (see build/logs/smoke.txt)"; }
echo "   $(grep '^LUMERA_SMOKE_OK' "$SMOKE")"

# 9. Launch.
if (( LAUNCH )); then
  step "Launching"
  /usr/bin/open -n "$APP" || fail "launch failed"
  for _ in {1..40}; do pgrep -x Lumera >/dev/null && break; sleep 0.25; done
  pgrep -x Lumera >/dev/null || fail "Lumera did not start"
fi
echo "$APP"

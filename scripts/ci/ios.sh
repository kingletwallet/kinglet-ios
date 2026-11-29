#!/bin/bash
# CI job "ios" (Mac): the whole app from a clean pin, as a new clone would build it.
# bootstrap.sh (forks -> bdk-swift), xcodegen, KingletKit's tests on CI's own simulator, a
# server that lies (hostile-server.py),
# the Licenses list against the build (licenses.py --check), the String Catalogs against the
# code (strings.sh --check), the app for the simulator and,
# in Release, for devices, and that Release binary against
# the privacy manifest (privacy.sh) and for Debug-only code (no-debug-faults.sh). Nothing is signed
# (CODE_SIGNING_ALLOWED=NO), so no certificate, profile or keychain is involved.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
# shellcheck source=lib.sh
source "$HERE/lib.sh"

SIM_NAME="kinglet-ci"
SIM_TYPE="com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro"
SIM_RUNTIME="com.apple.CoreSimulator.SimRuntime.iOS-26-3"
COMMON=(-scmProvider system -clonedSourcePackagesDirPath "$CI_HOME/spm" CODE_SIGNING_ALLOWED=NO)

cd "$REPO"
step bootstrap scripts/bootstrap.sh || exit 1
step xcodegen xcodegen generate || exit 1

# A simulator of CI's own, so the user's simulators are never touched.
SIM_ID="$(xcrun simctl list devices -j | /usr/bin/python3 -c '
import json, sys
for devs in json.load(sys.stdin)["devices"].values():
    for d in devs:
        if d["name"] == sys.argv[1] and d["isAvailable"]:
            print(d["udid"]); raise SystemExit' "$SIM_NAME")"
[ -n "$SIM_ID" ] || SIM_ID="$(xcrun simctl create "$SIM_NAME" "$SIM_TYPE" "$SIM_RUNTIME")" ||
    { echo "could not create simulator $SIM_NAME"; exit 1; }

(cd Packages/KingletKit && step kit-tests xcodebuild test -scheme KingletKit \
    -destination "platform=iOS Simulator,id=$SIM_ID" -derivedDataPath "$CI_HOME/dd-kit" "${COMMON[@]}") ||
    FAILED=1

# LiveServerTests against your own Electrum server: read-only requests, nothing runs on the
# server. Reported on its own line and never fails the job, since a failure here may be the
# server (down, restarted, new certificate) rather than the app. The server is
# KINGLET_LIVE_SERVER or the one line in $CI_HOME/live-server, e.g. ssl://192.168.1.10:50002.
LIVE_SERVER="${KINGLET_LIVE_SERVER:-$(cat "$CI_HOME/live-server" 2>/dev/null || true)}"
LIVE_ADDR="${LIVE_SERVER#ssl://}"
if [ -z "$LIVE_SERVER" ]; then
    echo "=== CI-RESULT live-server not set"
elif nc -z -G 5 "${LIVE_ADDR%:*}" "${LIVE_ADDR##*:}" >/dev/null 2>&1; then
    (cd Packages/KingletKit && TEST_RUNNER_KINGLET_LIVE_SERVER="$LIVE_SERVER" step live-server \
        xcodebuild test -scheme KingletKit -destination "platform=iOS Simulator,id=$SIM_ID" \
        -derivedDataPath "$CI_HOME/dd-kit" -only-testing:KingletKitTests/LiveServerTests "${COMMON[@]}") || true
else
    echo "=== CI-RESULT live-server down ($LIVE_ADDR not answering)"
fi

# HostileServerTests against scripts/hostile-server.py: a server with the right certificate
# that lies. Local and scripted, so unlike the live step a failure here is the app's.
HOSTILE_PORT=50311
python3 scripts/hostile-server.py "$HOSTILE_PORT" >/dev/null 2>&1 &
HOSTILE_PID=$!
sleep 2
(cd Packages/KingletKit && TEST_RUNNER_KINGLET_HOSTILE_SERVER="127.0.0.1:$HOSTILE_PORT" step hostile-server \
    xcodebuild test -scheme KingletKit -destination "platform=iOS Simulator,id=$SIM_ID" \
    -derivedDataPath "$CI_HOME/dd-kit" -only-testing:KingletKitTests/HostileServerTests "${COMMON[@]}") || FAILED=1
kill "$HOSTILE_PID" 2>/dev/null
xcrun simctl shutdown "$SIM_ID" >/dev/null 2>&1

# The Licenses screen's list against this build: a changed dependency needs a new
# Licenses.json (scripts/licenses.py). BlakeUR is where the package tests resolved it.
step licenses env BLAKEUR_CHECKOUT="$CI_HOME/spm/checkouts/blakeur" python3 scripts/licenses.py --check ||
    FAILED=1

# The String Catalogs against the code, and no text outside them (db-41).
step strings env DERIVED_DATA="$CI_HOME/dd-strings" scripts/strings.sh --check "${COMMON[@]}" || FAILED=1

step app-simulator xcodebuild build -project Kinglet.xcodeproj -scheme Kinglet \
    -destination "generic/platform=iOS Simulator" -derivedDataPath "$CI_HOME/dd-app" "${COMMON[@]}"
step app-device-release xcodebuild build -project Kinglet.xcodeproj -scheme Kinglet \
    -configuration Release -destination "generic/platform=iOS" -derivedDataPath "$CI_HOME/dd-app" "${COMMON[@]}" &&
    { step privacy-manifest "$HERE/privacy.sh" "$CI_HOME/dd-app/Build/Products/Release-iphoneos/Kinglet.app"
      step no-debug-faults "$HERE/no-debug-faults.sh" "$CI_HOME/dd-app/Build/Products/Release-iphoneos/Kinglet.app"; }

exit "$FAILED"

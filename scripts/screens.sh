#!/bin/bash
# screens.sh OUT SCREEN...: builds Debug for the simulator and screenshots each debug screen
# (App/Sources/DebugScreens.swift) in dark and light mode to OUT/<screen>-<mode>.png, with the
# status bar at 9:41, full bars and a full battery. "all" takes every screen. Amounts in XBT
# with a decimal point (en_GB), as on the App Store page. SIM picks the simulator; the default
# is the iPhone 17 Pro Max, whose 1320x2868 is the App Store's 6.9" size.
set -euo pipefail
OUT="$(mkdir -p "${1:?usage: screens.sh OUT SCREEN...}" && cd "$1" && pwd)"
shift
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode26.3.app/Contents/Developer}"
SIM="${SIM:-2EF24BFE-1DF2-4E9C-B338-B1E6CC5ACC98}"
BUNDLE=local.kinglet
SCREENS=("$@")
if [ "${SCREENS[0]:-}" = all ]; then
    SCREENS=($(sed -n '/^enum DebugScreen/,/static var current/p' App/Sources/DebugScreens.swift |
        grep -E '^    case ' | sed 's/^    case //; s/,//g'))
fi
xcrun simctl boot "$SIM" 2>/dev/null || true
xcrun simctl status_bar "$SIM" override --time 9:41 --dataNetwork wifi --wifiBars 3 \
    --cellularMode active --cellularBars 4 --batteryState discharging --batteryLevel 100
DEST="platform=iOS Simulator,id=$SIM"
xcodebuild -project Kinglet.xcodeproj -scheme Kinglet -destination "$DEST" -configuration Debug build \
    > "$OUT/build.log" 2>&1 || { grep error: "$OUT/build.log" | head; exit 1; }
APP="$(xcodebuild -project Kinglet.xcodeproj -scheme Kinglet -destination "$DEST" -configuration Debug \
    -showBuildSettings 2>/dev/null | awk -F' = ' '/ BUILT_PRODUCTS_DIR /{print $2}')/Kinglet.app"
xcrun simctl install "$SIM" "$APP"
xcrun simctl spawn "$SIM" defaults write "$BUNDLE" unit xbt
xcrun simctl spawn "$SIM" defaults write "$BUNDLE" AppleLocale en_GB
for mode in dark light; do
    xcrun simctl ui "$SIM" appearance "$mode"
    for screen in "${SCREENS[@]}"; do
        xcrun simctl launch --terminate-running-process "$SIM" "$BUNDLE" -screen "$screen" > /dev/null
        sleep 5
        xcrun simctl io "$SIM" screenshot "$OUT/$screen-$mode.png" > /dev/null 2>&1
    done
done
xcrun simctl ui "$SIM" appearance dark
xcrun simctl spawn "$SIM" defaults delete "$BUNDLE" AppleLocale
echo "${#SCREENS[@]} screens in $OUT"

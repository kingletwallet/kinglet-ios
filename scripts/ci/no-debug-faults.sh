#!/bin/bash
# no-debug-faults.sh APP: checks that the Release executable carries none of the Debug-only
# fault switches (App/Sources/BroadcastFault.swift). They make a real send report an unknown
# outcome; in a shipped app that would be a bug no user could explain. Also the preview
# wallets (App/Sources/PreviewSupport.swift) and the debug screens (App/Sources/DebugScreens.swift,
# a send shown as signed without a signer), which belong in Debug only.
set -uo pipefail
APP="${1:?usage: no-debug-faults.sh path/to/App.app}"
exe="$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$APP/Info.plist")" || exit 1
# A Debug build keeps its code in $exe.debug.dylib next to a stub; checked too, so the
# script can be shown to find the code where it is.
status=0
for bin in "$APP/$exe" "$APP"/*.dylib; do
    [ -f "$bin" ] || continue
    found="$(strings -a "$bin" | grep -E 'broadcastFault|FaultyBroadcast|broadcast fault|PreviewWallet|PreviewStorage|electrum\.example|DebugScreen|my-node\.local')"
    if [ -n "$found" ]; then
        echo "$(basename "$bin") contains Debug-only fault code:"
        echo "$found"
        status=1
    else
        echo "$(basename "$bin"): no Debug-only fault code"
    fi
done
exit "$status"
